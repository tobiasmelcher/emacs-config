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
    (dolist (extension '("c" "cpp" "h" "hpp" "hxx"))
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

(ert-deftest my/nav-cpp-hxx-header-discovery-and-navigation ()
  (my/nav-cpp-test--workspace
    (let* ((header (my/nav-cpp-test--write root "vendor/args.hxx" "class HeaderType {};\n"))
           (client (my/nav-cpp-test--write root "client.cpp" "void f() { HeaderType* value; }\n"))
           (index (my/nav-cpp-build-index nil)))
      (should (member header (my/nav-cpp-index-files index)))
      (let ((locations (my/nav-cpp-test--resolve index client "HeaderType")))
        (should (= 1 (length locations)))
        (should (equal header (my/nav-location-file (car locations))))))))

(defun my/nav-cpp-test--local (text probe declaration &optional narrow)
  "Check navigation at PROBE in live TEXT against DECLARATION, or no target.
When NARROW is non-nil, hide the declarations before navigating."
  (my/nav-cpp-test--workspace
    (with-temp-buffer
      (setq buffer-file-name (expand-file-name "client.cpp" root))
      (c++-mode)
      (insert text)
      (let ((expected (when declaration
                        (goto-char (point-min))
                        (search-forward declaration)
                        (car (bounds-of-thing-at-point 'symbol)))))
        (goto-char (point-min))
        (search-forward probe)
        (backward-char)
        (when narrow (narrow-to-region (line-beginning-position) (point-max)))
        (let ((locations (my/nav-cpp-resolve-at-point (my/nav-cpp-build-index nil))))
          (if expected
              (progn
                (should (= 1 (length locations)))
                (should (= expected (my/nav-location-pos (car locations))))
                (should (equal buffer-file-name (my/nav-location-file (car locations)))))
            (should-not locations)))))))

(ert-deftest my/nav-cpp-local-declaration-styles ()
  (let ((text (concat "auto f(boost::optional<::cdsddl::ddic::DdlNameRef> ddlname,\n"
                      "       const DddrasField& field, SAP_INT count) -> void\n{\n"
                      "  sap_std::vector<DdlDependency> v{allocator};\n"
                      "  const auto *search = table.find(key);\n"
                      "  Foo<Bar<int>>::Iterator &it = source;\n"
                      "  Other local(count);\n"
                      "  SAP_INT values[4];\n"
                      "  use(ddlname, field, count, v, search, it, local, values);\n}\n")))
    (dolist (case '(("use(ddlname" "DdlNameRef> ddlname")
                    ("use(ddlname, field" "DddrasField& field")
                    ("use(ddlname, field, count" "SAP_INT count")
                    ("use(ddlname, field, count, v" "DdlDependency> v")
                    ("use(ddlname, field, count, v, search" "auto *search")
                    ("search, it" "Iterator &it")
                    ("it, local" "Other local")
                    ("local, values" "SAP_INT values")))
      (my/nav-cpp-test--local text (car case) (cadr case)))))

(ert-deftest my/nav-cpp-local-precedence-and-case-sensitivity ()
  (my/nav-cpp-test--local
   "void value() {}\nvoid f() { int value = 0; use(value); }\n"
   "use(value" "int value")
  (my/nav-cpp-test--local
   "void f(int value) { int Value = 2; use(value); }\n"
   "use(value" "int value"))

(ert-deftest my/nav-cpp-local-comma-declarators ()
  (let ((text "void f() { int first = 0, second = make(1, 2), *third = ptr; use(second, third); }\n"))
    (my/nav-cpp-test--local text "use(second" "second")
    (my/nav-cpp-test--local text "second, third" "*third")))

(ert-deftest my/nav-cpp-call-operator-parameters-and-locals ()
  (my/nav-cpp-test--local
   "void Visitor::operator()(Node& node) { auto* local = &node; use(node, local); }\n"
   "use(node" "Node& node"))

(ert-deftest my/nav-cpp-local-order-and-shadowing ()
  (let ((text (concat "void f(int value) {\n"
                      "  use(/*outer1*/ value);\n"
                      "  { use(/*before*/ value); int value = 2;\n"
                      "    use(/*inner*/ value); }\n"
                      "  { int value = 3; use(/*sibling*/ value); }\n"
                      "  use(/*outer2*/ value);\n}\n"
                      "void g() { use(/*other-function*/ value); }\n")))
    (dolist (probe '("/*outer1*/ value" "/*before*/ value" "/*outer2*/ value"))
      (my/nav-cpp-test--local text probe "int value"))
    (my/nav-cpp-test--local text "/*inner*/ value" "value); int value")
    (my/nav-cpp-test--local text "/*sibling*/ value" "{ int value")
    (my/nav-cpp-test--local text "/*other-function*/ value" nil)))

(ert-deftest my/nav-cpp-control-header-bindings ()
  (let ((text (concat "void f() {\n"
                      "  for (SAP_INT i = 0; i < 3; ++i) { use(/*loop*/ i); }\n"
                      "  use(/*after-loop*/ i);\n"
                      "  for (const auto& item : items) use(/*range*/ item);\n"
                      "  use(/*after-range*/ item);\n"
                      "  if (auto result = find()) { use(/*if*/ result); }\n"
                      "  else { use(/*else*/ result); }\n"
                      "  use(/*after-if*/ result);\n"
                      "  try {} catch (const Error& error) { use(/*catch*/ error); }\n"
                      "  use(/*after-catch*/ error);\n}\n")))
    (dolist (case '(("/*loop*/ i" "SAP_INT i")
                    ("/*range*/ item" "auto& item")
                    ("/*if*/ result" "auto result")
                    ("/*else*/ result" "auto result")
                    ("/*catch*/ error" "Error& error")))
      (my/nav-cpp-test--local text (car case) (cadr case)))
    (dolist (probe '("/*after-loop*/ i" "/*after-range*/ item"
                     "/*after-if*/ result" "/*after-catch*/ error"))
      (my/nav-cpp-test--local text probe nil))))

(ert-deftest my/nav-cpp-lambda-and-structured-bindings ()
  (let ((text (concat "void f(int value) {\n"
                      "  auto callback = [&](const DddrasField& value) {\n"
                      "    auto r = compare(value); use(/*lambda*/ value, r);\n"
                      "  };\n"
                      "  auto& [key, mapped] = entry;\n"
                      "  use(/*key*/ key, /*mapped*/ mapped);\n"
                      "  use(/*outer*/ value);\n}\n")))
    (my/nav-cpp-test--local text "/*lambda*/ value" "DddrasField& value")
    (my/nav-cpp-test--local text "value, r" "auto r")
    (my/nav-cpp-test--local text "/*key*/ key" "auto& [key")
    (my/nav-cpp-test--local text "/*mapped*/ mapped" "[key, mapped")
    (my/nav-cpp-test--local text "/*outer*/ value" "int value")))

(ert-deftest my/nav-cpp-local-ignores-expressions-comments-and-members ()
  (let ((text (concat "void f(int value) {\n"
                      "  // int value = 2;\n"
                      "  const char* text = \"int value = 3;\";\n"
                      "  object.value = value; object->value = value;\n"
                      "  other(value);\n"
                      "  return value;\n}\n")))
    (my/nav-cpp-test--local text "return value" "int value")
    (my/nav-cpp-test--local text "object.value" nil)
    (my/nav-cpp-test--local text "object->value" nil)))

(ert-deftest my/nav-cpp-local-live-narrowed-buffer ()
  (my/nav-cpp-test--local
   "void f() {\n  auto unsaved = source;\n  use(unsaved);\n}\n"
   "use(unsaved" "auto unsaved" t))

(ert-deftest my/nav-cpp-local-member-chain-lookup-is-bounded ()
  (let ((prefix-function (symbol-function 'my/nav-cpp--declaration-prefix))
        (calls 0)
        (text (concat "void f() {\n  TRACE_SCOPE(\"function\")\n"
                      "  DbQlAssociation * assoc = nullptr;\n"
                      "  if (assoc != nullptr &&\n"
                      (apply #'concat (make-list 200 "      assoc->getType() != Other &&\n"))
                      "      assoc->isValid()) { use(/*probe*/ assoc); }\n}\n")))
    (cl-letf (((symbol-function 'my/nav-cpp--declaration-prefix)
               (lambda (&rest args)
                 (cl-incf calls)
                 (apply prefix-function args))))
      (my/nav-cpp-test--local text "/*probe*/ assoc" "DbQlAssociation * assoc"))
    ;; Member uses are rejected without scanning their declaration prefixes.
    (should (= calls 1))))

(ert-deftest my/nav-cpp-declaration-prefix-does-not-cross-member-access ()
  (with-temp-buffer
    (insert (apply #'concat (make-list 10000 "// padding without template brackets\n")))
    (insert "void f() {\n  if (assoc->getType() != Other &&\n      assoc->isValid()) {}\n}\n")
    (c++-mode)
    (goto-char (point-max))
    (search-backward "assoc->isValid")
    (let* ((pos (point))
           (syntax-function (symbol-function 'syntax-ppss))
           (calls 0)
           prefix)
      (cl-letf (((symbol-function 'syntax-ppss)
                 (lambda (&rest args)
                   (cl-incf calls)
                   (apply syntax-function args))))
        (setq prefix (my/nav-cpp--declaration-prefix pos)))
      (should (< (length prefix) 80))
      (should (< calls 10)))))

(ert-deftest my/nav-cpp-real-cdssemantics-local-performance ()
  (let* ((root (getenv "CODE_NAV_CPP_TEST_ROOT"))
         (my/nav-cpp-root root)
         (my/nav--file-cache (make-hash-table :test 'equal)))
    (skip-unless (and root (file-directory-p root)))
    (with-temp-buffer
      (setq buffer-file-name (expand-file-name "cdssemantics.cpp" root))
      (insert-file-contents buffer-file-name)
      (c++-mode)
      (goto-char (point-min))
      (search-forward "DbQlAssociation * assoc")
      (let* ((expected (car (bounds-of-thing-at-point 'symbol)))
             ;; An empty candidate index also proves locals do not need to
             ;; parse unrelated files containing this very common name.
             (index (my/nav-cpp-index-create
                     :root root :by-name (make-hash-table :test 'equal)))
             (start (float-time)) cold warm)
        (goto-char (point-min))
        (forward-line 2704)
        (search-forward "assoc")
        (backward-char)
        (dotimes (_ 2)
          (let ((locations (my/nav-cpp-resolve-at-point index)))
            (should (= 1 (length locations)))
            (should (= expected (my/nav-location-pos (car locations)))))
          (if cold (setq warm (- (float-time) start))
            (setq cold (- (float-time) start)))
          (setq start (float-time)))
        (message "cdssemantics.cpp:2705 assoc lookup: cold %.3fs, warm %.3fs" cold warm)
        (should (< cold 3.0))
        (should (< warm 1.0))))))

(ert-deftest my/nav-cpp-real-source-locals ()
  (let* ((root (getenv "CODE_NAV_CPP_TEST_ROOT"))
         (my/nav-cpp-root root)
         (my/nav--file-cache (make-hash-table :test 'equal)))
    (skip-unless (and root (file-directory-p root)))
    (let ((index (my/nav-cpp-build-index nil)))
      (dolist (case '(("cds_metadata.cpp" "if(ddlname" "DdlNameRef> ddlname")
                      ("cds_metadata.cpp" "\n    v" "DdlDependency> v")
                      ("cds_metadata.cpp" "if (existing" "auto existing")
                      ("cds_metadata.cpp" "strncmpU(*a" "DddrasField& a")
                      ("semantics/v2_extend_checks.cpp" "return result"
                       "reference_wrapper<DbQlAssociationSelectListEntry>> result")
                      ("semantics/v2_extend_checks.cpp" "if (assoSl" "auto& assoSl")
                      ("semantics/view_name_in_source.cpp" "if (!vd" "auto* vd")
                      ("semantics/view_name_in_source.cpp" "DbQlDDLStmt::getName(&o" "DbQlDDLStmt& o")))
        ;; Probe the variable, not the member name following it.
        (let* ((file (expand-file-name (car case) root))
               (locations (my/nav-cpp-test--resolve index file (cadr case))))
          (should (= 1 (length locations)))
          (should (equal file (my/nav-location-file (car locations))))
          (with-temp-buffer
            (insert-file-contents file)
            (search-forward (nth 2 case))
            (should (= (car (bounds-of-thing-at-point 'symbol))
                       (my/nav-location-pos (car locations))))))))))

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
