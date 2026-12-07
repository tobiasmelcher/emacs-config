;;; review-diffs-tests.el --- Arbitrary comparison tests -*- lexical-binding: t; -*-
(require 'ert)
(load (expand-file-name "../review-diffs.el" (file-name-directory load-file-name)) nil 'nomessage)

(ert-deftest my/review-diffs-inline-and-empty ()
  (dolist (source '(nil (:text "hello\n")))
    (let ((buf (my/review-diff-source-buffer source "example.el" "before")))
      (unwind-protect
          (with-current-buffer buf
            (should buffer-read-only)
            (should-not buffer-file-name)
            (should-not (buffer-modified-p))
            (should (eq major-mode 'emacs-lisp-mode))
            (should (equal (buffer-string) (or (plist-get source :text) ""))))
        (kill-buffer buf)))))

(ert-deftest my/review-diffs-copies-files-and-unsaved-buffers ()
  (let ((file (make-temp-file "review-source-" nil nil "disk\n"))
        (source (generate-new-buffer "*source*")))
    (unwind-protect
        (progn
          (with-current-buffer source (insert "unsaved\n"))
          (dolist (pair (list (cons file "disk\n") (cons source "unsaved\n")))
            (let ((copy (my/review-diff-source-buffer (car pair) "file.txt" "after")))
              (unwind-protect
                  (should (equal (with-current-buffer copy (buffer-string)) (cdr pair)))
                (kill-buffer copy))))
          (should (buffer-modified-p source))
          (should (equal (with-current-buffer source (buffer-string)) "unsaved\n")))
      (kill-buffer source)
      (delete-file file))))

(ert-deftest my/review-diffs-list-dispatch-and-cleanup ()
  (let ((entry '(:label "outside-git.txt" :before (:text "old") :after (:text "new")))
        (features (cons 'vdiff features)))
    (save-window-excursion
      (unwind-protect
          (progn
            (my/agent-review-diffs "Test" (list entry))
            (should (derived-mode-p 'my/review-diffs-mode))
            (should (= 1 (length tabulated-list-entries)))
            (cl-letf (((symbol-function 'vdiff-buffers)
                       (lambda (a b _rotate cleanup restore kill)
                         (should restore)
                         (should-not kill)
                         (should (equal (with-current-buffer a (buffer-string)) "old"))
                         (should (equal (with-current-buffer b (buffer-string)) "new"))
                         (funcall cleanup a b)
                         (should-not (buffer-live-p a))
                         (should-not (buffer-live-p b)))))
              (my/review-diffs-at-point)))
        (when (get-buffer "*review-diffs:Test*") (kill-buffer "*review-diffs:Test*"))))))

(ert-deftest my/review-diffs-failure-cleans-up ()
  (let ((features (cons 'vdiff features))
        (initial-buffers (buffer-list)))
    (should-error (my/review-diff-open '(:label "bad.txt" :before (:text "old") :after 42)))
    (should (equal initial-buffers (buffer-list))))
  (should-error (my/agent-review-diffs "Invalid" '((:before nil))) :type 'user-error))
