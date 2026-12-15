;;; code-nav-cpp-tests.el --- Scoped C/C++ navigation regressions -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path (expand-file-name ".." (file-name-directory load-file-name)))
(require 'code-nav-cpp)

(defun my/nav-cpp-test--parse (text)
  (with-temp-buffer (insert text) (my/nav-cpp-parse-file (current-buffer))))

(defun my/nav-cpp-test--write (root name text)
  (let ((file (expand-file-name name root)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert text))
    file))

(defmacro my/nav-cpp-test--workspace (&rest body)
  (declare (indent 0))
  `(let* ((root (make-temp-file "nav-cpp-" t))
          (my/nav-cpp-root root)
          (my/nav--indexes (make-hash-table :test 'equal))
          (my/nav--file-cache (make-hash-table :test 'equal)))
     (unwind-protect (progn ,@body)
       (dolist (buffer (buffer-list))
         (when (my/nav-cpp--in-root-p (buffer-file-name buffer) root)
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (delete-directory root t))))

(defun my/nav-cpp-test--resolve (index file probe)
  (with-temp-buffer
    (insert-file-contents file)
    (setq buffer-file-name file)
    (c++-mode)
    (goto-char (point-min))
    (search-forward probe)
    (backward-char)
    (my/nav-cpp-resolve-at-point index)))

(ert-deftest my/nav-cpp-types-aliases-macros-and-enumerators ()
  (let* ((entries (my/nav-cpp-test--parse
                   (concat "class Forward;\nclass Final final : public Base\n{\n};\n"
                           "template<class T> struct Box { T value; };\n"
                           "enum class Version : int { V781 = 781, V793 = 793 };\n"
                           "using Versions = sap_std::vector<Version>;\n"
                           "typedef unsigned long Count;\n#define CURRENT_VERSION 793\n"
                           "using namespace example;\n")))
         (names (mapcar #'car entries)))
    (dolist (name '("Final" "Box" "Version" "V781" "V793" "Versions" "Count" "CURRENT_VERSION"))
      (should (member name names)))
    (should-not (member "Forward" names))
    (should-not (member "namespace" names))))

(ert-deftest my/nav-cpp-signatures-bodies-and-declarations ()
  (let ((entries (my/nav-cpp-test--parse
                  (concat "class MetaData final {\npublic:\n"
                          "  MetaData();\n  ~MetaData();\n"
                          "  void insert(int n);\n"
                          "  int inlineMethod() const noexcept { return helper(); }\n};\n"
                          "auto MetaData::insert(\n boost::optional<int> n, int (*cb)(int)) -> void\n"
                          "{\n  unknown(n);\n  Other local(n);\n}\n"
                          "MetaData::MetaData() : m_value(0) {}\n"
                          "MetaData::~MetaData() {}\n"
                          "void freeFunction() { if (true) helper(); }\n"))))
    (dolist (name '("MetaData" "~MetaData" "insert" "inlineMethod" "MetaData::insert"
                    "MetaData::MetaData" "MetaData::~MetaData" "freeFunction"))
      (should (assoc name entries)))
    (should (equal (nth 1 (assoc "insert" entries)) "declaration"))
    (should (equal (nth 1 (assoc "MetaData::insert" entries)) "function"))
    (should-not (assoc "unknown" entries))
    (should-not (assoc "local" entries))
    (should-not (assoc "helper" entries))))

(ert-deftest my/nav-cpp-ignores-comments-and-strings ()
  (let ((names (mapcar #'car (my/nav-cpp-test--parse
                             (concat "/*\nclass Fake {};\nvoid fake() {}\n*/\n"
                                     "// using FakeAlias = int;\n"
                                     "const char* s = \"class StringFake {};\";\n"
                                     "class Real {};\nvoid real() {}\n")))))
    (should (equal names '("Real" "real")))))

(ert-deftest my/nav-cpp-index-is-scoped-and-incremental ()
  (my/nav-cpp-test--workspace
    (let* ((file (my/nav-cpp-test--write root "sub/defs.hpp" "class Thing {};\n"))
           (_ignored (my/nav-cpp-test--write root "irrelevant.java" "class Unrelated {}"))
           (index (my/nav-cpp-build-index (list (file-name-directory (directory-file-name root))))))
      (should (= (length (my/nav-cpp-index-files index)) 1))
      (should (gethash "Thing" (my/nav-cpp-index-by-name index)))
      (should (= (hash-table-count my/nav--file-cache) 0))
      (my/nav-cpp-test--write root "sub/defs.hpp" "class Replacement {};\n")
      (my/nav-cpp-update-index-file index file)
      (should-not (gethash "Thing" (my/nav-cpp-index-by-name index)))
      (should (gethash "Replacement" (my/nav-cpp-index-by-name index)))
      (should (= (length (my/nav-cpp-index-files index)) 1)))))

(ert-deftest my/nav-cpp-resolves-types-qualified-methods-and-ambiguity ()
  (my/nav-cpp-test--workspace
    (let* ((header (my/nav-cpp-test--write root "types.hpp" "class One {};\nclass Two {};\n"))
           (impl (my/nav-cpp-test--write root "impl.cpp"
                                         "void One::run() {}\nvoid Two::run() {}\n"))
           (client (my/nav-cpp-test--write root "client.cpp"
                                           "void client() { One* a; One::run(); a->run(); }\n"))
           (index (my/nav-cpp-build-index nil)))
      (should (equal (my/nav-location-file
                      (car (my/nav-cpp-test--resolve index client "One*"))) header))
      (let ((locs (my/nav-cpp-test--resolve index client "One::run")))
        (should (= 1 (length locs)))
        (should (equal (my/nav-location-file (car locs)) impl))
        (should (= 1 (my/nav-location-line (car locs)))))
      (should (= 2 (length (my/nav-cpp-test--resolve index client "a->run")))))))

(ert-deftest my/nav-cpp-cache-and-unsaved-targets ()
  (my/nav-cpp-test--workspace
    (let* ((target (my/nav-cpp-test--write root "target.hpp" "class Old {};\n"))
           (client (my/nav-cpp-test--write root "client.cpp" "void client() { New* value; }\n"))
           (index (my/nav-cpp-build-index nil))
           (buffer (find-file-noselect target)))
      (with-current-buffer buffer (erase-buffer) (insert "\nclass New {};\n"))
      (let ((locs (my/nav-cpp-test--resolve index client "New")))
        (should (= 1 (length locs)))
        (should (equal (my/nav-location-file (car locs)) target))
        (should (= 2 (my/nav-location-line (car locs)))))
      (let ((first (my/nav-get-parsed-file my/nav-cpp--backend target)))
        (should (eq first (my/nav-get-parsed-file my/nav-cpp--backend target)))
        (with-current-buffer buffer (goto-char (point-min)) (insert "\n"))
        (should-not (eq first (my/nav-get-parsed-file my/nav-cpp--backend target)))))))

(ert-deftest my/nav-cpp-mode-selection-and-framework-registration ()
  (my/nav-cpp-test--workspace
    (dolist (extension '("c" "cpp" "h" "hpp"))
      (let ((file (my/nav-cpp-test--write root (concat "test." extension) "")))
        (with-temp-buffer
          (setq buffer-file-name file)
          (my/nav-cpp--select-mode)
          (should (eq (my/nav-backend-for-mode) my/nav-cpp--backend))
          (should (memq #'my/nav-xref-backend xref-backend-functions))
          (should (eq (key-binding (kbd "C-<mouse-1>")) #'my/nav-goto-definition-mouse)))))
    (with-temp-buffer
      (setq buffer-file-name (expand-file-name "../outside.cpp" root))
      (c++-mode)
      (my/nav-cpp--select-mode)
      (should (eq major-mode 'c++-mode))
      (should-not (my/nav-backend-for-mode)))))

(ert-deftest my/nav-cpp-real-source-index-and-navigation ()
  (let* ((root (getenv "CODE_NAV_CPP_TEST_ROOT"))
         (my/nav-cpp-root root)
         (my/nav--file-cache (make-hash-table :test 'equal)))
    (skip-unless (and root (file-directory-p root)))
    (let* ((start (float-time))
           (index (my/nav-cpp-build-index nil))
           (client (expand-file-name "cds_metadata.cpp" root)))
      (message "C/C++ candidate index: %d files in %.3fs"
               (length (my/nav-cpp-index-files index)) (- (float-time) start))
      (should (> (length (my/nav-cpp-index-files index)) 1))
      (let ((locations (my/nav-cpp-test--resolve index client "MetaData::insertDdDdlSrc")))
        (should (= 1 (length locations)))
        (should (= 201 (my/nav-location-line (car locations)))))
      ;; Exercise every source summary, not only hand-picked examples.
      (dolist (file (my/nav-cpp-index-files index))
        (dolist (entry (my/nav-get-parsed-file my/nav-cpp--backend file))
          (should (stringp (car entry)))
          (should (> (my/nav-location-pos (nth 2 entry)) 0))))
      (message "C/C++ source-summary smoke check: %d files in %.3fs total"
               (length (my/nav-cpp-index-files index)) (- (float-time) start)))))

(ert-deftest my/nav-cpp-real-source-summaries ()
  (let ((root (getenv "CODE_NAV_CPP_TEST_ROOT")))
    (skip-unless (and root (file-directory-p root)))
    (let ((header (my/nav-cpp-parse-file (expand-file-name "base/cds_version.hpp" root)))
          (impl (my/nav-cpp-parse-file (expand-file-name "cds_metadata.cpp" root))))
      (dolist (name '("Version" "VersionContext" "V793" "isVersionValid" "KRN_VERSION_781"))
        (should (assoc name header)))
      (should (= 201 (my/nav-location-line (nth 2 (assoc "MetaData::insertDdDdlSrc" impl)))))
      (should (equal (nth 1 (assoc "MetaData::insertDdDdlSrc" impl)) "function")))))
