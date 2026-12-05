;;; ghostel-config-tests.el --- Ghostel configuration regressions -*- lexical-binding: t; -*-

;; Run: emacs --batch -Q --eval '(progn (require '\''package) (package-initialize))' \
;;        -l tests/ghostel-config-tests.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)

(defconst my/ghostel-test-init-file
  (expand-file-name "../init.el"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defvar my/auto-install-packages nil)
(load my/ghostel-test-init-file nil 'nomessage)

(require 'ghostel)

(ert-deftest my/ghostel-auto-install-and-packages ()
  (should (memq 'ghostel my/required-packages))
  (should-not (memq 'vterm my/required-packages))
  (should (eq ghostel-module-auto-install 'download))
  (should (equal ghostel-shell (my/default-shell))))

(ert-deftest my/ghostel-keybindings-configured ()
  (dolist (key '("M-m" "C-e" "C-w" "<f2>" "<f3>" "<f5>" "<f6>" "<f7>"))
    (should (member key ghostel-keymap-exceptions)))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "M-m") #'my/commands))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "C-e") #'my/switch-buffer-or-recent))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "C-w") #'kill-current-buffer))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "<f2>") #'my/toggle-file-explorer))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "<f3>") #'my/open-file-or-definition))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "<f5>") #'tab-line-switch-to-prev-tab))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "<f6>") #'tab-line-switch-to-next-tab))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "<f7>") #'ghostel-copy-mode))
  (should (eq (keymap-lookup ghostel-readonly-mode-map "C-e") #'my/switch-buffer-or-recent))
  (should (eq (keymap-lookup ghostel-readonly-mode-map "C-w") #'kill-current-buffer))
  (should (eq (keymap-lookup ghostel-readonly-mode-map "<f7>") #'ghostel-copy-mode))
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "<remap> <yank>") #'my/ghostel-smart-paste))
  (should (eq (keymap-lookup ghostel-readonly-mode-map "<remap> <yank>") #'my/ghostel-smart-paste)))

(ert-deftest my/ghostel-setup-preserves-after-change-hook ()
  (let ((buf (generate-new-buffer "*ghostel-test-setup*")))
    (unwind-protect
        (with-current-buffer buf
          (ghostel-mode)
          (should (memq #'ghostel--forward-inserts-after-change after-change-functions))
          (should-not display-line-numbers-mode)
          (should-not line-number-mode)
          (should-not column-number-mode)
          (should (my/switch-buffer-primary-p buf)))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(ert-deftest my/ghostel-working-directory-and-agent-send ()
  (let ((buf (generate-new-buffer "*ghostel-test-agent*"))
        (pasted nil)
        (sent-key nil))
    (unwind-protect
        (with-current-buffer buf
          (ghostel-mode)
          (setq-local ghostel--term 'fake-term)
          (setq-local ghostel--pid (emacs-pid))
          (let ((proc (make-pipe-process :name "ghostel-test-pipe" :buffer buf :noquery t)))
            (unwind-protect
                (progn
                  (setq-local ghostel--process proc)
                  (should (my/agent-terminal-live-p buf))
                  (should (memq buf (my/agent-terminal-buffers)))
                  (should (file-directory-p (my/ghostel-working-directory)))
                  (cl-letf (((symbol-function 'ghostel-paste-string)
                             (lambda (s) (setq pasted s)))
                            ((symbol-function 'ghostel-send-key)
                             (lambda (k &optional _m) (setq sent-key k)))
                            ((symbol-function 'display-buffer) #'ignore)
                            ((symbol-function 'run-at-time)
                             (lambda (_t _r fn &rest args) (apply fn args))))
                    (my/agent-send-to-terminal buf "hello agent")
                    (should (equal pasted "hello agent"))
                    (should (equal sent-key "return"))))
              (when (process-live-p proc)
                (delete-process proc)))))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(ert-deftest my/ghostel-working-directory-prefers-foreground-pid-for-macos-login ()
  (let ((buf (generate-new-buffer "*ghostel-test-macos-cwd*"))
        (queried '()))
    (unwind-protect
        (with-current-buffer buf
          (ghostel-mode)
          (setq-local ghostel--pid 100)
          (cl-letf (((symbol-function 'ghostel-foreground-pid) (lambda () 200))
                    ((symbol-function 'ghostel--shell-pgid) (lambda (_fg) 150))
                    ((symbol-function 'my/process-working-directory)
                     (lambda (pid)
                       (push pid queried)
                       (when (eql pid 200) "/tmp/"))))
            (should (equal (my/ghostel-working-directory) "/tmp/"))
            (should (equal (nreverse queried) '(200)))))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(ert-deftest my/ghostel-macos-clipboard-image-export-loads-json ()
  (let* ((tmp-dir (make-temp-file "ghostel-macos-clip-" t))
         (fake-osascript (expand-file-name "osascript" tmp-dir))
         (jxa-log (expand-file-name "jxa.txt" tmp-dir))
         (buf (generate-new-buffer "*ghostel-test-macos-clip*"))
         (pasted nil))
    (unwind-protect
        (progn
          (with-temp-file fake-osascript
            (insert "#!/bin/sh\n"
                    "printf '%s' \"$4\" > " (shell-quote-argument jxa-log) "\n"
                    "out=$(printf '%s' \"$4\" | sed -n 's/.*writeToFileAtomically(\"\\([^\"]*\\)\".*/\\1/p')\n"
                    "printf 'PNG' > \"$out\"\n"))
          (set-file-modes fake-osascript #o755)
          (with-current-buffer buf
            (ghostel-mode)
            (let ((system-type 'darwin)
                  (temporary-file-directory (file-name-as-directory tmp-dir))
                  (exec-path (cons tmp-dir exec-path)))
              (cl-letf (((symbol-function 'ghostel-paste-string)
                         (lambda (s) (setq pasted s))))
                (my/terminal-paste-clipboard-image-path)
                (should (file-exists-p jxa-log))
                (let ((jxa (with-temp-buffer
                             (insert-file-contents jxa-log)
                             (buffer-string))))
                  (should (string-match-p
                           "writeToFileAtomically(\".*terminal-clipboard-.*\\.png\", true)"
                           jxa)))
                (should (stringp pasted))
                (should (string-match-p "terminal-clipboard-.*\\.png $" pasted))))))
      (when (buffer-live-p buf)
        (kill-buffer buf))
      (when (file-directory-p tmp-dir)
        (delete-directory tmp-dir t)))))

(ert-deftest my/ghostel-live-redraw-without-advice ()
  (skip-unless (featurep 'ghostel-module))
  (should-not (advice-member-p #'my/ghostel-readable-redraw 'ghostel--redraw))
  (let ((buf (generate-new-buffer "*ghostel-test-live*")))
    (unwind-protect
        (with-current-buffer buf
          (ghostel--init-buffer buf 24 80 t)
          (ghostel--write-vt ghostel--term "\e[38;2;135;95;0mok\e[0m")
          (let ((inhibit-read-only t))
            (ghostel--redraw ghostel--term t t))
          (should (equal (plist-get (get-text-property (point-min) 'face) :foreground)
                         "#875f00")))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(ert-deftest my/insert-line-below-eclipse-shift-enter ()
  (should (eq (keymap-global-lookup "S-<return>") #'my/insert-line-below))
  (should (eq (keymap-global-lookup "S-RET") #'my/insert-line-below))
  (should (eq (keymap-global-lookup "M-<return>") #'my/insert-line-below))
  (should (eq (keymap-global-lookup "M-RET") #'my/insert-line-below))
  ;; Inside ghostel, Shift+Enter must still forward to the terminal (e.g., agy/codex).
  (should (eq (keymap-lookup ghostel-semi-char-mode-map "S-<return>")
              #'ghostel--send-event))
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(progn\n  (foo bar))")
    ;; Put point in the middle of the second line with an active region.
    (goto-char (point-min))
    (forward-line 1)
    (forward-char 4)
    (push-mark (point) t t)
    (forward-char 3)
    (my/insert-line-below)
    (should-not (use-region-p))
    (should (equal (buffer-string) "(progn\n  (foo bar))\n"))
    (should (= (line-number-at-pos) 3)))
  (with-temp-buffer
    (insert "hello world")
    (goto-char 4)
    (read-only-mode 1)
    (should-error (my/insert-line-below) :type 'buffer-read-only)
    (should (= (point) 4))))

(provide 'ghostel-config-tests)
;;; ghostel-config-tests.el ends here
