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

;;; code-nav-index-tests.el ends here
