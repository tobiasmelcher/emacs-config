;;; occurrence-mark-tests.el --- Cursor occurrence regressions -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(load (expand-file-name "../occurrence-mark.el"
                        (file-name-directory load-file-name)) nil 'nomessage)

(defmacro my/occurrence-mark-test-buffer (text &rest body)
  (declare (indent 1))
  `(save-window-excursion
     (with-temp-buffer
       (emacs-lisp-mode)
       (insert ,text)
       (switch-to-buffer (current-buffer))
       (goto-char (point-min))
       (my/occurrence-mark-mode 1)
       ,@body)))

(defun my/occurrence-mark-test-positions ()
  (sort (mapcar #'overlay-start my/occurrence-mark--overlays) #'<))

(ert-deftest my/occurrence-mark-exact-symbols-comments-and-strings ()
  (my/occurrence-mark-test-buffer "foo foo_bar foobar Foo foo\n;; foo\n\"foo\""
    (my/occurrence-mark--update)
    (should (equal (my/occurrence-mark-test-positions) '(1 24 31 36)))
    (dolist (overlay my/occurrence-mark--overlays)
      (should (eq (overlay-get overlay 'face) 'my/occurrence-mark-face)))))

(ert-deftest my/occurrence-mark-caches-movement-within-token ()
  (my/occurrence-mark-test-buffer "hello hello"
    (my/occurrence-mark--update)
    (let ((overlays my/occurrence-mark--overlays))
      (forward-char 2)
      (my/occurrence-mark--update)
      (should (eq overlays my/occurrence-mark--overlays)))))

(ert-deftest my/occurrence-mark-clears-at-whitespace-punctuation-and-eob ()
  (my/occurrence-mark-test-buffer "foo foo("
    (dolist (position '(4 8 9))
      (goto-char 1)
      (my/occurrence-mark--update)
      (should my/occurrence-mark--overlays)
      (goto-char position)
      (my/occurrence-mark--update)
      (should-not my/occurrence-mark--overlays))))

(ert-deftest my/occurrence-mark-updates-after-edits-and-disable ()
  (my/occurrence-mark-test-buffer "foo foo"
    (my/occurrence-mark--update)
    (should (= 2 (length my/occurrence-mark--overlays)))
    (save-excursion (goto-char (point-max)) (insert "bar"))
    (my/occurrence-mark--update)
    (should (= 1 (length my/occurrence-mark--overlays)))
    (let ((overlay (car my/occurrence-mark--overlays)))
      (my/occurrence-mark-mode -1)
      (should-not (overlay-buffer overlay))
      (should-not my/occurrence-mark--state))))

(ert-deftest my/occurrence-mark-cleans-up-on-major-mode-change ()
  (my/occurrence-mark-test-buffer "foo foo"
    (my/occurrence-mark--update)
    (let ((overlays my/occurrence-mark--overlays))
      (fundamental-mode)
      (should-not my/occurrence-mark-mode)
      (should-not (seq-some #'overlay-buffer overlays)))))

(ert-deftest my/occurrence-mark-quotes-regexp-and-uses-mode-syntax ()
  (my/occurrence-mark-test-buffer "foo+bar foo+bar foo-bar"
    ;; Lisp identifiers may contain regexp metacharacters.
    (my/occurrence-mark--update)
    (should (equal (my/occurrence-mark-test-positions) '(1 9)))))

(ert-deftest my/occurrence-mark-scroll-refresh-is-bounded ()
  (my/occurrence-mark-test-buffer (concat "foo\n" (make-string 200000 ?\s) "\nfoo foo\n")
    (let ((window (selected-window))
          (search-count 0)
          (original-search (symbol-function 're-search-forward)))
      (cl-letf (((symbol-function 'window-end)
                 (lambda (&rest _) 5))
                ((symbol-function 're-search-forward)
                 (lambda (regexp limit &optional noerror count)
                   (setq search-count (1+ search-count))
                   (should (<= limit 5))
                   (funcall original-search regexp limit noerror count))))
        (my/occurrence-mark--update))
      (should (= search-count 2))
      (should (equal (my/occurrence-mark-test-positions) '(1)))
      (goto-char 200006)
      (set-window-start window 200006)
      (cl-letf (((symbol-function 'window-end)
                 (lambda (&rest _) (point-max))))
        (my/occurrence-mark--update))
      (should (equal (my/occurrence-mark-test-positions) '(200006 200010))))))

(ert-deftest my/occurrence-mark-global-timer-and-eligible-modes ()
  (unwind-protect
      (progn
        (my/global-occurrence-mark-mode 1)
        (should (timerp my/occurrence-mark--timer))
        (with-temp-buffer
          (text-mode)
          (my/occurrence-mark--turn-on)
          (should my/occurrence-mark-mode))
        (with-temp-buffer
          (special-mode)
          (my/occurrence-mark--turn-on)
          (should-not my/occurrence-mark-mode)))
    (my/global-occurrence-mark-mode -1))
  (should-not my/occurrence-mark--timer))
