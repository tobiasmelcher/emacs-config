;;; vterm-copy-mode-tests.el --- Copy-mode redraw regressions -*- lexical-binding: t; -*-

;; Run: Emacs --batch -Q -l tests/vterm-copy-mode-tests.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)

;; Load only the redraw helpers, without starting the user's full configuration
;; or requiring a compiled vterm module. Stub the actual terminal redraw below.
(defvar vterm-copy-mode nil)
(defvar vterm--redraw-timer nil)
(defvar vterm--redraw-immididately nil)
(defvar vterm-timer-delay 0.05)
(defvar-local my/vterm-pending-redraw nil)
(defvar-local my/vterm-last-redraw-time 0.0)
(defvar-local my/vterm-copy-cursor-type nil)
(defvar-local my/vterm-copy-cursor-saved-p nil)

(let ((source (expand-file-name "../init.el"
                                (file-name-directory (or load-file-name buffer-file-name))))
      (helpers '(my/vterm-invalidate-around
                 my/vterm-delayed-redraw-around
                 my/vterm-flush-before-copy-mode
                 my/vterm-flush-after-copy-mode)))
  (with-temp-buffer
    (insert-file-contents source)
    (goto-char (point-min))
    (condition-case nil
        (while t
          (let ((form (read (current-buffer))))
            (when (and (eq (car-safe form) 'defun)
                       (memq (cadr form) helpers))
              (eval form t))))
      (end-of-file nil))))

(defmacro my/test-with-visible-vterm (&rest body)
  `(with-temp-buffer
     (let ((vterm-copy-mode nil)
           (vterm--redraw-timer nil)
           (vterm--redraw-immididately nil)
           (draws 0))
       (insert "first line\nfile.el\nterminal prompt\n")
       (goto-char (point-min))
       (cl-letf (((symbol-function 'get-buffer-window-list)
                  (lambda (&rest _) (list (selected-window))))
                 ((symbol-function 'my/vterm-refresh-bg-cache) #'ignore)
                 ((symbol-function 'vterm--delayed-redraw)
                  (lambda (buffer)
                    (my/vterm-delayed-redraw-around
                     (lambda (_buffer)
                       (cl-incf draws)
                       (goto-char (point-max)))
                     buffer))))
         ,@body))))

(ert-deftest my/vterm-copy-invalidation-does-not-move-point ()
  (my/test-with-visible-vterm
   (setq vterm-copy-mode t)
   (forward-line 1)
   (let ((position (point)))
     (my/vterm-invalidate-around nil)
     (should (= draws 0))
     (should (= (point) position))
     (should my/vterm-pending-redraw)
     (should-not vterm--redraw-timer))))

(ert-deftest my/vterm-copy-late-timer-does-not-redraw ()
  (my/test-with-visible-vterm
   (setq vterm-copy-mode t)
   (let ((position (point)))
     (vterm--delayed-redraw (current-buffer))
     (should (= draws 0))
     (should (= (point) position))
     (should my/vterm-pending-redraw))))

(ert-deftest my/vterm-copy-invalidation-cancels-timer ()
  (my/test-with-visible-vterm
   (setq vterm-copy-mode t
         vterm--redraw-timer (run-with-timer 3600 nil #'ignore))
   (unwind-protect
       (progn
         (my/vterm-invalidate-around nil)
         (should-not vterm--redraw-timer)
         (should (= draws 0)))
     (when (timerp vterm--redraw-timer)
       (cancel-timer vterm--redraw-timer)))))

(ert-deftest my/vterm-copy-entry-flushes-and-cancels-timer ()
  (my/test-with-visible-vterm
   (setq vterm--redraw-timer (run-with-timer 3600 nil #'ignore))
   (unwind-protect
       (progn
         (my/vterm-flush-before-copy-mode)
         (should (= draws 1))
         (should-not vterm--redraw-timer)
         (should-not my/vterm-pending-redraw))
     (when (timerp vterm--redraw-timer)
       (cancel-timer vterm--redraw-timer)))))

(ert-deftest my/vterm-copy-exit-flushes-only-after-mode-is-disabled ()
  (my/test-with-visible-vterm
   (setq vterm-copy-mode t
         my/vterm-pending-redraw t)
   (my/vterm-flush-before-copy-mode)
   (my/vterm-flush-after-copy-mode)
   (should (= draws 0))
   (setq vterm-copy-mode nil)
   (my/vterm-flush-after-copy-mode)
   (should (= draws 1))
   (should-not my/vterm-pending-redraw)))

(ert-deftest my/vterm-copy-shows-hidden-cursor-and-restores-it ()
  (my/test-with-visible-vterm
   (setq-local cursor-type nil)
   (setq vterm-copy-mode t)
   (my/vterm-flush-after-copy-mode)
   (should (eq cursor-type 'box))
   ;; Enabling an already enabled mode must not overwrite the saved nil.
   (my/vterm-flush-after-copy-mode)
   (setq vterm-copy-mode nil)
   (my/vterm-flush-after-copy-mode)
   (should-not cursor-type)
   (should-not my/vterm-copy-cursor-saved-p)))

(ert-deftest my/vterm-copy-restores-visible-cursor-shape ()
  (my/test-with-visible-vterm
   (setq-local cursor-type 'bar)
   (setq vterm-copy-mode t)
   (my/vterm-flush-after-copy-mode)
   (should (eq cursor-type 'box))
   (setq vterm-copy-mode nil)
   (my/vterm-flush-after-copy-mode)
   (should (eq cursor-type 'bar))))

(ert-deftest my/vterm-live-output-still-redraws ()
  (my/test-with-visible-vterm
   (my/vterm-invalidate-around nil)
   (should (= draws 1))
   (should-not my/vterm-pending-redraw)))

(ert-deftest my/vterm-hidden-output-remains-deferred ()
  (my/test-with-visible-vterm
   (cl-letf (((symbol-function 'get-buffer-window-list)
              (lambda (&rest _) nil)))
     (my/vterm-invalidate-around nil)
     (vterm--delayed-redraw (current-buffer))
     (should (= draws 0))
     (should my/vterm-pending-redraw))))
