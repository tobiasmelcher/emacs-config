;;; agent-changes-tests.el --- External-agent review regressions -*- lexical-binding: t; -*-
;; Run: emacs --batch -Q -l tests/agent-changes-tests.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)
(defvar my/auto-install-packages nil)
(load (expand-file-name "../init.el" (file-name-directory load-file-name)) nil 'nomessage)

(defmacro my/test-with-review-repo (&rest body)
  `(let* ((root (file-name-as-directory (file-truename (make-temp-file "agent-review-" t))))
          (default-directory root))
     (unwind-protect
         (progn
           (process-lines "git" "init" "-q")
           (write-region "before\n" nil (expand-file-name "tracked.txt" root) nil 'silent)
           (process-lines "git" "add" ".")
           (process-lines "git" "-c" "user.name=Test" "-c" "user.email=test@example.com"
                          "commit" "-qm" "Initial")
           ,@body)
       (dolist (buf (buffer-list))
         (with-current-buffer buf
           (when (or (and buffer-file-name (string-prefix-p root buffer-file-name))
                     (equal my/agent-changes--repo-root root))
             (set-buffer-modified-p nil)
             (kill-buffer buf))))
       (delete-directory root t))))

(ert-deftest my/agent-review-list-and-selection ()
  (my/test-with-review-repo
   (write-region "after\n" nil "tracked.txt" nil 'silent)
   (process-lines "git" "add" "tracked.txt")
   (write-region "new\n" nil "new file.txt" nil 'silent)
   (save-window-excursion
     (let ((name (my/agent-review-changes root)))
       (should (equal name (buffer-name)))
       (should (derived-mode-p 'my/agent-changes-mode))
       (should (= 2 (length tabulated-list-entries)))
       (let ((entry (tabulated-list-get-id)) (selected nil))
         (should entry)
         (cl-letf (((symbol-function 'my/vdiff-open-status-file)
                    (lambda (repo item) (setq selected (list repo item)))))
           (my/agent-changes-vdiff-at-point))
         (should (equal selected (list root entry))))
       (delete-file "new file.txt")
       (my/agent-changes-refresh)
       (should (= 1 (length tabulated-list-entries)))))))

(ert-deftest my/agent-review-clean-and-invalid-directory ()
  (my/test-with-review-repo
   (save-window-excursion
     (my/agent-review-changes root)
     (should-not tabulated-list-entries)
     (should-error (my/agent-changes-vdiff-at-point) :type 'user-error)))
  (let ((dir (make-temp-file "not-a-repo-" t)))
    (unwind-protect
        (should-error (my/agent-review-changes dir) :type 'user-error)
      (delete-directory dir))))

(ert-deftest my/agent-review-comparison-refreshes-but-preserves-unsaved-edits ()
  (my/test-with-review-repo
   (let ((work (find-file-noselect (expand-file-name "tracked.txt" root)))
         (features (cons 'vdiff features)))
     (write-region "after\n" nil "tracked.txt" nil 'silent)
     (set-file-times "tracked.txt" (time-add (current-time) 5))
     (cl-letf (((symbol-function 'vdiff-buffers)
                (lambda (before after _three cleanup &rest _args)
                  (should (equal (with-current-buffer before (buffer-string)) "before\n"))
                  (should (eq work after))
                  (funcall cleanup before after))))
       (my/vdiff-open-status-file root '(:path "tracked.txt"))
       (should (equal (with-current-buffer work (buffer-string)) "after\n"))
       (with-current-buffer work (insert "unsaved "))
       (write-region "external\n" nil "tracked.txt" nil 'silent)
       (my/vdiff-open-status-file root '(:path "tracked.txt"))
       (should (equal (with-current-buffer work (buffer-string)) "unsaved after\n"))
       (should (buffer-modified-p work))))))

(ert-deftest my/agent-review-new-deleted-and-renamed-files ()
  (my/test-with-review-repo
   (let ((features (cons 'vdiff features)))
     (cl-letf (((symbol-function 'vdiff-buffers)
                (lambda (before after _three cleanup &rest _args)
                  (should (buffer-live-p before))
                  (should (buffer-live-p after))
                  (funcall cleanup before after))))
       (write-region "new\n" nil "new.txt" nil 'silent)
       (my/vdiff-open-status-file root '(:path "new.txt" :xy "??"))
       (process-lines "git" "mv" "tracked.txt" "renamed.txt")
       (let ((entry (cl-find "renamed.txt" (my/git-status-entries root)
                             :key (lambda (item) (plist-get item :path)) :test #'equal)))
         (should (equal (plist-get entry :orig-path) "tracked.txt"))
         (my/vdiff-open-status-file root entry))
       (delete-file "renamed.txt")
       (my/vdiff-open-status-file root '(:path "renamed.txt" :orig-path "tracked.txt"))))))
