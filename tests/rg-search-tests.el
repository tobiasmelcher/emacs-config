;;; rg-search-tests.el --- Ripgrep search regressions -*- lexical-binding: t; -*-
;; Run: emacs --batch -Q -l tests/rg-search-tests.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path (expand-file-name ".." (file-name-directory load-file-name)))
(require 'rg-search)

(ert-deftest my/rg-resolver-override-and-path-precedence ()
  (let ((my/rg-program "/custom/rg"))
    (cl-letf (((symbol-function 'executable-find)
               (lambda (name) (and (equal name "/custom/rg") name)))
              ((symbol-function 'my/rg--application-paths)
               (lambda () (ert-fail "Should not discover bundled tools"))))
      (should (equal (my/find-ripgrep) "/custom/rg"))))
  (let ((my/rg-program nil))
    (cl-letf (((symbol-function 'executable-find) (lambda (_) "/path/rg"))
              ((symbol-function 'my/rg--application-paths)
               (lambda () (ert-fail "PATH should win"))))
      (should (equal (my/find-ripgrep) "/path/rg")))))

(ert-deftest my/rg-resolver-invalid-override-and-missing ()
  (cl-letf (((symbol-function 'executable-find) (lambda (_) nil))
            ((symbol-function 'my/rg--find-executable) (lambda (_) nil)))
    (let ((my/rg-program "/missing/rg"))
      (should-error (my/find-ripgrep) :type 'user-error))
    (let ((my/rg-program nil))
      (should-error (my/find-ripgrep) :type 'user-error))))

(ert-deftest my/rg-finder-expands-globs-and-rejects-nonexecutables ()
  (let* ((root (make-temp-file "rg-finder-" t))
         (rg (expand-file-name "tools/bin/rg" root)))
    (unwind-protect
        (progn
          (make-directory (file-name-directory rg) t)
          (write-region "" nil rg nil 'silent)
          (set-file-modes rg #o644)
          (should-not (my/rg--find-executable (list rg root)))
          (set-file-modes rg #o755)
          (should (equal (my/rg--find-executable
                          (list (concat root "/*/bin/rg"))) rg)))
      (delete-directory root t))))

(ert-deftest my/rg-resolver-finds-pi-without-path ()
  (let* ((root (make-temp-file "rg-home-" t))
         (process-environment (copy-sequence process-environment))
         (my/rg-program nil)
         (my/rg-extra-paths nil)
         (rg (expand-file-name ".pi/agent/bin/rg" root)))
    (unwind-protect
        (progn
          (setenv "HOME" root)
          (make-directory (file-name-directory rg) t)
          (write-region "" nil rg nil 'silent)
          (set-file-modes rg #o755)
          (cl-letf (((symbol-function 'executable-find) (lambda (_) nil)))
            (should (equal (my/find-ripgrep) rg))))
      (delete-directory root t))))

(ert-deftest my/rg-resolver-finds-custom-vscode-via-symlink ()
  (let* ((root (make-temp-file "rg-code-" t))
         (process-environment (copy-sequence process-environment))
         (script (expand-file-name "custom/app/bin/code" root))
         (launcher (expand-file-name "code" root))
         (rg (expand-file-name "custom/app/node_modules/@vscode/ripgrep/bin/rg" root)))
    (unwind-protect
        (progn
          (setenv "HOME" root)
          (make-directory (file-name-directory script) t)
          (make-directory (file-name-directory rg) t)
          (write-region "" nil script nil 'silent)
          (write-region "" nil rg nil 'silent)
          (set-file-modes rg #o755)
          (make-symbolic-link script launcher)
          (cl-letf (((symbol-function 'executable-find)
                     (lambda (name) (and (equal name "code") launcher))))
            (should (file-equal-p (my/rg--find-executable (my/rg--application-paths)) rg))))
      (delete-directory root t))))

(ert-deftest my/rg-resolver-finds-windows-bundles-without-home-or-path ()
  "Discover Pi and desktop VS Code even when HOME differs from USERPROFILE."
  (dolist (relative '("profile/.pi/agent/bin/rg.exe"
                      "appdata/npm/node_modules/@earendil-works/pi-coding-agent/node_modules/@vscode/ripgrep/bin/rg.exe"
                      "local/Programs/Microsoft VS Code/resources/app/node_modules/@vscode/ripgrep/bin/rg.exe"
                      "programs/Microsoft VS Code/version123/resources/app/node_modules.asar.unpacked/@vscode/ripgrep-universal/bin/win32-x64/rg.exe"))
    (let* ((root (make-temp-file "rg-windows-" t))
           (process-environment (copy-sequence process-environment))
           (my/rg-program nil)
           (my/rg-extra-paths nil)
           (finder (symbol-function 'my/rg--find-executable))
           (rg (expand-file-name relative root)))
      (unwind-protect
          (progn
            (setenv "HOME" (expand-file-name "home" root))
            (setenv "USERPROFILE" (expand-file-name "profile" root))
            (setenv "APPDATA" (expand-file-name "appdata" root))
            (setenv "LOCALAPPDATA" (expand-file-name "local" root))
            (setenv "ProgramFiles" (expand-file-name "programs" root))
            (setenv "ProgramFiles(x86)" nil)
            (make-directory (file-name-directory rg) t)
            (write-region "" nil rg nil 'silent)
            (set-file-modes rg #o755)
            (cl-letf (((symbol-function 'executable-find) (lambda (_) nil))
                      ((symbol-function 'my/rg--find-executable)
                       (lambda (patterns)
                         ;; Do not let real installed applications satisfy fixtures.
                         (funcall finder
                                  (cl-remove-if-not
                                   (lambda (path)
                                     (string-prefix-p root (expand-file-name path)))
                                   patterns)))))
              (should (file-equal-p (my/find-ripgrep) rg))))
        (delete-directory root t)))))

(ert-deftest my/rg-resolver-finds-versioned-windows-vscode-via-launcher ()
  (let* ((root (make-temp-file "rg-code-windows-" t))
         (launcher (expand-file-name "bin/code.cmd" root))
         (rg (expand-file-name "version123/resources/app/node_modules.asar.unpacked/@vscode/ripgrep-universal/bin/win32-x64/rg.exe" root)))
    (unwind-protect
        (progn
          (make-directory (file-name-directory launcher) t)
          (make-directory (file-name-directory rg) t)
          (write-region "" nil launcher nil 'silent)
          (write-region "" nil rg nil 'silent)
          (set-file-modes rg #o755)
          (cl-letf (((symbol-function 'executable-find)
                     (lambda (name) (and (equal name "code") launcher))))
            (should (cl-some
                     (lambda (pattern)
                       (member rg (file-expand-wildcards pattern t)))
                     (my/rg--application-paths)))))
      (delete-directory root t))))

(ert-deftest my/rg-search-unsaved-unicode-and-full-buffer ()
  (skip-unless (ignore-errors (my/find-ripgrep)))
  (with-temp-buffer
    (insert "α hello\nHELLO hello\nlast\n")
    (narrow-to-region 9 20)
    (let* ((matches (my/rg--buffer-matches (current-buffer) "hello"))
           (locations (mapcar #'xref-item-location matches)))
      (should (= (length matches) 3))
      (should (equal (mapcar #'xref-buffer-location-position locations) '(3 9 15)))
      (should (eq (xref-buffer-location-buffer (car locations)) (current-buffer)))
      (should (= (point-min) 9))
      (should (buffer-modified-p))
      (save-restriction
        (widen)
        (should (= (marker-position (xref-location-marker (car locations))) 3))))))

(ert-deftest my/rg-search-smart-case-regexp-and-leading-dash ()
  (skip-unless (ignore-errors (my/find-ripgrep)))
  (with-temp-buffer
    (insert "hello\nHELLO\n-foo\nfood\n")
    (should (= (length (my/rg--buffer-matches (current-buffer) "HELLO")) 1))
    (should (= (length (my/rg--buffer-matches (current-buffer) "^h.*o$")) 2))
    (should (= (length (my/rg--buffer-matches (current-buffer) "-foo")) 1))))

(ert-deftest my/rg-search-no-matches-and-invalid-pattern ()
  (skip-unless (ignore-errors (my/find-ripgrep)))
  (with-temp-buffer
    (insert "hello\n")
    (should-not (my/rg--buffer-matches (current-buffer) "absent"))
    (should-error (my/rg--buffer-matches (current-buffer) "[") :type 'user-error)
    (should-error (my/rg-find-in-buffer "absent") :type 'user-error)
    (should-error (my/rg-find-in-buffer "") :type 'user-error)))

(ert-deftest my/rg-search-command-shows-xrefs ()
  (let ((matches '(fake-xref)))
    (cl-letf (((symbol-function 'my/rg--buffer-matches)
               (lambda (buffer pattern)
                 (should (eq buffer (current-buffer)))
                 (should (equal pattern "needle"))
                 matches))
              ((symbol-function 'xref-show-xrefs)
               (lambda (fetcher display-action)
                 (should (equal (funcall fetcher) matches))
                 (should-not display-action))))
      (my/rg-find-in-buffer "needle"))))

(ert-deftest my/rg-file-search-prompts-for-scope ()
  (let ((my/rg-search-directory "/chosen/default/")
        (my/rg-file-globs '("*.java"))
        (current-prefix-arg '(4))
        (answers '("needle" "*.java \"dir with spaces/*.xml\""))
        (visibility '(t nil)))
    (cl-letf (((symbol-function 'read-directory-name)
               (lambda (prompt directory &rest _)
                 (should (string-match-p "directory" prompt))
                 (should (equal directory "/chosen/default/"))
                 "/chosen/search/"))
              ((symbol-function 'read-string)
               (lambda (&rest _) (pop answers)))
              ((symbol-function 'y-or-n-p)
               (lambda (&rest _) (pop visibility))))
      (should (equal (my/rg--read-file-search)
                     '("needle" "/chosen/search/" ("*.java" "dir with spaces/*.xml") t nil))))))

(ert-deftest my/rg-file-search-defaults-to-project-root ()
  (let ((my/rg-search-directory nil)
        (default-directory temporary-file-directory))
    (cl-letf (((symbol-function 'project-current) (lambda (&rest _) 'project))
              ((symbol-function 'project-root) (lambda (_) "/workspace/")))
      (should (equal (my/rg--default-directory) "/workspace/")))
    (cl-letf (((symbol-function 'project-current) (lambda (&rest _) nil)))
      (should (equal (my/rg--default-directory) default-directory)))))

(ert-deftest my/rg-file-search-starts-asynchronously-in-selected-directory ()
  (let ((root (make-temp-file "rg-scope-" t)))
    (unwind-protect
        (cl-letf (((symbol-function 'my/find-ripgrep) (lambda () "/tools/rg"))
                  ((symbol-function 'my/rg-results-start)
                   (lambda (command directory pattern scope)
                     (should (file-equal-p default-directory root))
                     (should (equal command
                                    (my/rg--file-search-command
                                     "/tools/rg" "needle" '("*.java") t nil)))
                     (should (file-equal-p directory root))
                     (should (equal pattern "needle"))
                     (should (string-match-p "Files: \\*.java" scope))
                     'started)))
          (should (eq (my/rg-find-in-file "needle" root '("*.java") t nil) 'started))
          (should-error (my/rg-find-in-file "" root) :type 'user-error)
          (should-error (my/rg-find-in-file "needle" (concat root "/missing"))
                        :type 'user-error)
          (should-error (my/rg-find-in-file "needle" "/ssh:host:/tmp/")
                        :type 'user-error))
      (delete-directory root t))))

(ert-deftest my/rg-file-search-real-command-scope-globs-and-ignore-settings ()
  (skip-unless (ignore-errors (my/find-ripgrep)))
  (let* ((root (make-temp-file "rg scope 'quote-" t))
         (default-directory (file-name-as-directory root))
         (needle "literal 'quote; $(not-a-command)"))
    (unwind-protect
        (progn
          (make-directory "nested")
          (make-directory ".git")
          (dolist (file '("nested/Main.java" "other.txt" ".hidden.java"
                          "ignored.java" ".git/metadata.java"))
            (write-region (concat needle "\n") nil file nil 'silent))
          (write-region "ignored.java\n" nil ".gitignore" nil 'silent)
          (cl-labels ((search (globs hidden ignored)
                        (with-temp-buffer
                          (let ((status (apply #'call-process
                                         (my/find-ripgrep) nil t nil
                                         (cdr (my/rg--file-search-command
                                               (my/find-ripgrep) "literal 'quote; \\$\\(not-a-command\\)"
                                               globs hidden ignored)))))
                            (cons status
                                  (mapconcat
                                   (lambda (record)
                                     (let* ((event (json-parse-string record :object-type 'alist))
                                            (data (alist-get 'data event)))
                                       (if (equal (alist-get 'type event) "match")
                                           (format "%s:%d:" (alist-get 'text (alist-get 'path data))
                                                   (alist-get 'line_number data))
                                         "")))
                                   (split-string (buffer-string) "\n" t) "\n"))))))
            ;; Scope is the chosen directory, not the current (empty) buffer.
            (let ((result (search nil nil nil)))
              (should (= (car result) 0))
              (should (string-match-p "Main.java:1:" (cdr result)))
              (should (string-match-p "other.txt:1:" (cdr result)))
              (should-not (string-match-p "hidden.java\\|ignored.java\\|metadata.java"
                                          (cdr result))))
            ;; Positive globs use rg's native semantics: explicit inclusions can
            ;; override hidden/ignore rules, but the final .git exclusion wins.
            (let ((result (search '("*.java") nil nil)))
              (should (= (car result) 0))
              (should (string-match-p "Main.java:1:" (cdr result)))
              (should-not (string-match-p "other.txt\\|metadata.java" (cdr result))))
            (let ((result (search nil t t)))
              (should (= (car result) 0))
              (should (string-match-p "hidden.java:1:" (cdr result)))
              (should (string-match-p "ignored.java:1:" (cdr result)))
              (should-not (string-match-p "metadata.java" (cdr result))))
            (should (= (car (search '("*.missing") nil nil)) 1))
            (let ((result (search '("other.txt") nil nil)))
              (should (string-match-p "other.txt:1:" (cdr result)))
              (should-not (string-match-p "Main.java" (cdr result))))))
      (delete-directory root t))))

(ert-deftest my/rg-file-search-results-navigate-to-file ()
  (skip-unless (ignore-errors (my/find-ripgrep)))
  (let* ((root (make-temp-file "rg navigation-" t))
         (file (expand-file-name "a file.el" root))
         results)
    (unwind-protect
        (save-window-excursion
          (write-region "first\nneedle\n" nil file nil 'silent)
          (setq results (my/rg-find-in-file "needle" root '("*.el")))
          (let ((process (get-buffer-process results))
                (deadline (+ (float-time) 5)))
            (while (and (process-live-p process) (< (float-time) deadline))
              (accept-process-output process 0.05))
            (should-not (process-live-p process))
            (should (= (process-exit-status process) 0)))
          (with-current-buffer results
            (my/rg-results--flush results)
            (should (derived-mode-p 'my/rg-results-mode))
            (should (file-equal-p default-directory root))
            (goto-char (point-min))
            (my/rg-results-next)
            (my/rg-results-open))
          (with-current-buffer (window-buffer (selected-window))
            (should (file-equal-p buffer-file-name file))
            (should (= (line-number-at-pos) 2))))
      (when (buffer-live-p results)
        (let ((process (get-buffer-process results)))
          (when (process-live-p process) (delete-process process)))
        (kill-buffer results))
      (when-let* ((buffer (get-file-buffer file))) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest my/rg-file-results-no-matches-is-not-a-process-error ()
  (with-temp-buffer
    (my/rg-results-mode)
    (setq my/rg-results--pattern "absent" my/rg-results--scope "all"
          my/rg-results--done '(1 "finished"))
    (my/rg-results--flush (current-buffer))
    (should (equal my/rg-results--status "no matches"))
    (should (string-match-p "No matches" (buffer-string))))
  (with-temp-buffer
    (my/rg-results-mode)
    (setq my/rg-results--pattern "[" my/rg-results--scope "all"
          my/rg-results--done '(2 "invalid regex"))
    (my/rg-results--flush (current-buffer))
    (should (equal my/rg-results--status "failed"))
    (should (string-match-p "invalid regex" (buffer-string)))))

;;; rg-search-tests.el ends here
