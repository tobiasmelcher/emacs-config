;;; code-nav-open-type-tests.el --- Open Type completion regressions -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path
             (expand-file-name ".." (file-name-directory load-file-name)))
(require 'code-nav)

(ert-deftest my/nav-open-type-table-metadata-and-lookup ()
  (let* ((label "AbapSourcePage  ~/git/repo/AbapSourcePage.java")
         (loc (my/nav-location-create :file "/tmp/AbapSourcePage.java"))
         (table (my/nav--symbol-completion-table (list (cons label loc)))))
    (should (eq (completion-metadata-get (completion-metadata "" table nil)
                                        'category)
                'my-nav-symbol))
    (should (equal (all-completions "" table) (list label)))
    (should (equal (all-completions "A" table) (list label)))
    (should (equal (all-completions "Ab" table) (list label)))
    (should (test-completion label table))))

(ert-deftest my/nav-open-type-substring-overrides-fido-flex ()
  (let* ((label "AbapSourcePage  ~/git/repo/AbapSourcePage.java")
         (entries (list (cons label nil)
                        '("AxbxaxpxSxoxuxrxcxexPxaxgxe  ~/git/other.java" . nil)))
         (table (my/nav--symbol-completion-table entries))
         ;; Fido sets flex locally in the minibuffer.  The category override
         ;; must still select substring, including case-insensitive matching.
         (completion-styles '(flex))
         (completion-ignore-case t)
         (completion-category-overrides '((my-nav-symbol (styles substring))))
         (matches (completion-all-completions "sourcepage" table nil 10)))
    (should (equal (car matches) label))
    (should-not (consp (cdr matches)))))

(ert-deftest my/nav-open-type-command-binds-category-and-jumps ()
  (let* ((loc (my/nav-location-create :file "/tmp/AbapSourcePage.java"))
         (label "AbapSourcePage  ~/git/repo/AbapSourcePage.java")
         (backend (my/nav-backend-create
                   :name 'test :workspace-symbols
                   (lambda (_idx) (list (cons label loc)))))
         (completion-category-overrides '((file (styles basic))))
         jumped)
    (cl-letf (((symbol-function 'my/nav-backend-for-mode) (lambda (&rest _) backend))
              ((symbol-function 'my/nav-get-index) (lambda (&rest _) 'index))
              ((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (should (equal (cdr (assq 'my-nav-symbol completion-category-overrides))
                                '((styles substring))))
                 (should (equal (cdr (assq 'file completion-category-overrides))
                                '((styles basic))))
                 (let* ((completion-styles '(flex))
                        (matches (completion-all-completions "abapsourcepage" table nil 14)))
                   (should (equal (car matches) label)))
                 label))
              ((symbol-function 'my/nav-jump-to-location)
               (lambda (location) (setq jumped location))))
      (my/nav-find-type)
      (should (eq jumped loc))
      (should (equal completion-category-overrides '((file (styles basic))))))))

;;; code-nav-open-type-tests.el ends here
