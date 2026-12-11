;;; code-nav-index-tests.el --- Workspace index regressions -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path
             (expand-file-name ".." (file-name-directory load-file-name)))
(require 'code-nav)

(ert-deftest my/nav-index-reused-when-current-project-changes ()
  "The same root set shares an index regardless of project or config order."
  (let* ((tmp (make-temp-file "code-nav-roots-" t))
         (a (expand-file-name "a" tmp))
         (b (expand-file-name "b" tmp))
         (my/nav-workspace-roots (list b a))
         (my/nav--indexes (make-hash-table :test 'equal))
         (current a)
         (builds 0)
         (backend (my/nav-backend-create
                   :name 'test
                   :index-builder (lambda (roots)
                                    (cl-incf builds)
                                    (vector roots builds)))))
    (unwind-protect
        (progn
          (make-directory a)
          (make-directory b)
          (cl-letf (((symbol-function 'my/nav-current-project-root)
                     (lambda () (my/nav--canonical-dir current))))
            (let ((first (my/nav-get-index backend)))
              (should (equal (aref first 0)
                             (list (my/nav--canonical-dir a)
                                   (my/nav--canonical-dir b))))
              (setq current b)
              (should (eq first (my/nav-get-index backend)))
              (setq my/nav-workspace-roots (list a b))
              (should (eq first (my/nav-get-index backend)))
              (should (= builds 1))
              (should (= (hash-table-count my/nav--indexes) 1))
              ;; Explicit rebuild replaces this entry, not the workspace key.
              (should-not (eq first (my/nav-get-index backend t)))
              (should (= builds 2))
              (should (= (hash-table-count my/nav--indexes) 1)))))
      (delete-directory tmp t))))

(ert-deftest my/nav-index-distinct-root-sets-stay-distinct ()
  "An additional current project must not reuse an incomplete index."
  (let* ((tmp (make-temp-file "code-nav-roots-" t))
         (a (expand-file-name "a" tmp))
         (b (expand-file-name "b" tmp))
         (my/nav-workspace-roots (list a))
         (my/nav--indexes (make-hash-table :test 'equal))
         (current a)
         (backend (my/nav-backend-create :name 'test :index-builder #'vector)))
    (unwind-protect
        (progn
          (make-directory a)
          (make-directory b)
          (cl-letf (((symbol-function 'my/nav-current-project-root)
                     (lambda () (my/nav--canonical-dir current))))
            (let ((first (my/nav-get-index backend)))
              (setq current b)
              (should-not (eq first (my/nav-get-index backend)))
              (should (= (hash-table-count my/nav--indexes) 2))
              (setq current a)
              (should (eq first (my/nav-get-index backend))))))
      (delete-directory tmp t))))

(ert-deftest my/nav-effective-roots-canonicalize-and-fallback ()
  "Path aliases and missing roots cannot produce duplicate workspace entries."
  (let* ((tmp (make-temp-file "code-nav-roots-" t))
         (my/nav-workspace-roots
          (list tmp (file-name-as-directory tmp)
                (concat tmp "/./") (expand-file-name "missing" tmp))))
    (unwind-protect
        (cl-letf (((symbol-function 'my/nav-current-project-root) (lambda () nil)))
          (should (equal (my/nav-effective-roots)
                         (list (my/nav--canonical-dir tmp))))
          (let ((my/nav-workspace-roots nil)
                (default-directory (file-name-as-directory tmp)))
            (should (equal (my/nav-effective-roots)
                           (list (my/nav--canonical-dir tmp))))))
      (delete-directory tmp t))))

(ert-deftest my/nav-native-discovery-matches-elisp-walker ()
  "Native listing preserves hidden/ignored files, pruning and path spelling."
  (require 'rg-search)
  (let ((rg (ignore-errors (my/find-ripgrep))))
    (skip-unless rg)
    (let* ((tmp (make-temp-file "code nav discovery-" t))
           ;; Ignored ancestor names must not exclude the workspace itself.
           (root (expand-file-name "target/project [with brackets]" tmp))
           (roots (list (file-name-as-directory root)))
           (my/nav-ignored-dirs '(".git" "target" "bin" "node_modules" "skip.java"))
           (sources '("src/Main.java" "src/space name.java" "src/Unicode λ.java"
                      ".hidden/Hidden.java" "ignored/Ignored.java" "src/Other.kt"
                      "src/skip.java" "skip.java/Excluded.java"
                      "target/Skip.java" "nested/bin/Skip.java"
                      ".git/Skip.java" "node_modules/Skip.java" "src/notes.txt")))
      (unwind-protect
          (progn
            (dolist (relative sources)
              (let ((file (expand-file-name relative root)))
                (make-directory (file-name-directory file) t)
                (write-region "" nil file nil 'silent)))
            (write-region "ignored/\n" nil (expand-file-name ".gitignore" root) nil 'silent)
            (let ((expected (my/nav--discover-files-elisp roots '("java" "kt")))
                  (actual (my/nav--discover-files-with-rg rg roots '("java" "kt"))))
              (should (= (length actual) 7))
              (should (equal (sort actual #'string<) (sort expected #'string<)))
              ;; Exercise BSD/GNU find parity when run on macOS or Linux too.
              (when (and (not (eq system-type 'windows-nt)) (executable-find "find"))
                (should (equal (sort (my/nav--discover-files-with-find roots '("java" "kt")) #'string<)
                               (sort expected #'string<)))))
            (should-not (my/nav--discover-files-with-rg rg roots '("cpp"))))
        (delete-directory tmp t)))))

(ert-deftest my/nav-discovery-prefers-native-ripgrep ()
  (require 'rg-search)
  (dolist (platform '(windows-nt darwin gnu/linux))
    (let ((system-type platform)
          (root temporary-file-directory))
      (cl-letf (((symbol-function 'my/find-ripgrep) (lambda () "native-rg"))
                ((symbol-function 'my/nav--discover-files-with-rg)
                 (lambda (program roots extensions)
                   (should (equal program "native-rg"))
                   (should (equal roots (list root)))
                   (should (equal extensions '("java")))
                   '("Main.java")))
                ((symbol-function 'my/nav--discover-files-elisp)
                 (lambda (&rest _) (ert-fail "Should use native discovery")))
                ((symbol-function 'my/nav--discover-files-with-find)
                 (lambda (&rest _) (ert-fail "Should use native discovery"))))
        (should (equal (my/nav-discover-files (list root) '("java")) '("Main.java")))))))

(ert-deftest my/nav-discovery-falls-back-without-native-tool ()
  (require 'rg-search)
  (let ((my/rg-program nil)
        (root temporary-file-directory))
    (cl-letf (((symbol-function 'my/find-ripgrep) (lambda () (user-error "Not installed")))
              ((symbol-function 'executable-find) (lambda (_) nil))
              ((symbol-function 'my/nav--discover-files-elisp)
               (lambda (roots extensions)
                 (should (equal roots (list root)))
                 (should (equal extensions '("java")))
                 '("Main.java"))))
      (should (equal (my/nav-discover-files (list root) '("java")) '("Main.java")))
      (let ((my/rg-program "invalid-override"))
        (should-error (my/nav-discover-files (list root) '("java")) :type 'user-error)))))

(ert-deftest my/nav-discovery-selects-posix-find-only-on-unix ()
  (require 'rg-search)
  (dolist (platform '(windows-nt darwin gnu/linux))
    (let ((system-type platform)
          (my/rg-program nil)
          (root temporary-file-directory))
      (cl-letf (((symbol-function 'my/find-ripgrep) (lambda () (user-error "Not installed")))
                ((symbol-function 'executable-find) (lambda (name) (and (equal name "find") "find")))
                ((symbol-function 'my/nav--discover-files-with-find)
                 (lambda (&rest _) '("posix.java")))
                ((symbol-function 'my/nav--discover-files-elisp)
                 (lambda (&rest _) '("elisp.java"))))
        (should (equal (my/nav-discover-files (list root) '("java"))
                       (if (eq platform 'windows-nt) '("elisp.java") '("posix.java"))))))))

(ert-deftest my/nav-native-discovery-does-not-hide-process-failures ()
  (require 'rg-search)
  (let ((rg (ignore-errors (my/find-ripgrep)))
        (root (make-temp-file "code-nav-missing-" t)))
    (skip-unless rg)
    (unwind-protect
        (should-error (my/nav--discover-files-with-rg
                       rg (list (expand-file-name "missing" root)) '("java")))
      (delete-directory root t))))

;;; code-nav-index-tests.el ends here
