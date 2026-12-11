;;; rg-search.el --- Dependency-free ripgrep buffer search -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'xref)
(require 'project)
(require 'rg-results)

(defgroup my/rg-search nil
  "Search with a locally installed or application-bundled ripgrep."
  :group 'tools)

(defcustom my/rg-program nil
  "Ripgrep executable name or absolute path, or nil for automatic discovery."
  :type '(choice (const :tag "Discover automatically" nil) string)
  :group 'my/rg-search)

(defcustom my/rg-extra-paths nil
  "Additional executable paths or wildcard patterns to check after PATH.
These take precedence over the built-in Pi and VS Code locations."
  :type '(repeat string)
  :group 'my/rg-search)

(defun my/rg--find-executable (patterns)
  "Return the first executable regular file matching PATTERNS.
Expand home directories and wildcards without recursively scanning disks."
  (cl-loop for pattern in patterns
           thereis (cl-find-if
                    (lambda (file)
                      (and (file-regular-p file) (file-executable-p file)))
                    (file-expand-wildcards (expand-file-name pattern) t))))

(defun my/rg--bundled-paths (root)
  "Return bounded bundled ripgrep patterns beneath ROOT."
  (cl-loop for suffix in '("bin/rg" "bin/rg.exe"
                           "node_modules/@vscode/ripgrep/bin/rg"
                           "node_modules/@vscode/ripgrep/bin/rg.exe"
                           "node_modules/@vscode/ripgrep-universal/bin/*/rg"
                           "node_modules/@vscode/ripgrep-universal/bin/*/rg.exe"
                           "node_modules.asar.unpacked/@vscode/ripgrep/bin/rg"
                           "node_modules.asar.unpacked/@vscode/ripgrep/bin/rg.exe"
                           "node_modules.asar.unpacked/@vscode/ripgrep-universal/bin/*/rg"
                           "node_modules.asar.unpacked/@vscode/ripgrep-universal/bin/*/rg.exe")
           collect (concat (file-name-as-directory root) suffix)))

(defun my/rg--application-paths ()
  "Return bounded candidate patterns for Pi and VS Code bundled ripgrep."
  (let ((pi (executable-find "pi"))
        (code (or (executable-find "code") (executable-find "code-insiders")))
        paths)
    ;; Resolve launcher symlinks so npm prefixes and custom app locations work.
    ;; Pi may install ripgrep in its package or depend on @vscode/ripgrep.
    (dolist (launcher (list pi code))
      (when launcher
        (let ((dir (file-name-directory (file-truename launcher))))
          (dotimes (_ 5)
            (dolist (root (list dir
                                (expand-file-name "resources/app" dir)
                                (expand-file-name "*/resources/app" dir)))
              (dolist (path (my/rg--bundled-paths root))
                (push path paths)))
            (setq dir (file-name-directory (directory-file-name dir)))))))
    (append
     '("~/.pi/agent/bin/rg" "~/.pi/agent/bin/rg.exe")
     ;; Windows GUI Emacs may use APPDATA as HOME rather than USERPROFILE.
     (when-let* ((profile (getenv "USERPROFILE")))
       (list (expand-file-name ".pi/agent/bin/rg.exe" profile)))
     (nreverse paths)
     (when-let* ((appdata (getenv "APPDATA")))
       (my/rg--bundled-paths
        (expand-file-name "npm/node_modules/@earendil-works/pi-coding-agent" appdata)))
     ;; Common npm layouts when GUI Emacs has no Node/Pi in PATH.
     (cl-loop for prefix in '("/usr/local/lib/node_modules"
                              "/opt/homebrew/lib/node_modules"
                              "~/.local/lib/node_modules"
                              "~/.npm-global/lib/node_modules"
                              "~/.nvm/versions/node/*/lib/node_modules")
              append (my/rg--bundled-paths
                      (concat prefix "/@earendil-works/pi-coding-agent")))
     ;; Standard desktop installations and remote VS Code server layouts.
     (cl-loop for app in (append
                         (cl-loop for env in '("LOCALAPPDATA" "ProgramFiles" "ProgramFiles(x86)")
                                  for base = (getenv env)
                                  when base
                                  append (cl-loop for edition in '("Microsoft VS Code" "Microsoft VS Code Insiders")
                                                  for install = (expand-file-name
                                                                 (if (equal env "LOCALAPPDATA")
                                                                     (concat "Programs/" edition)
                                                                   edition)
                                                                 base)
                                                  append (list (concat install "/resources/app")
                                                               (concat install "/*/resources/app"))))
                         '("/Applications/Visual Studio Code*.app/Contents/Resources/app"
                           "~/Applications/Visual Studio Code*.app/Contents/Resources/app"
                           "~/Downloads/Visual Studio Code*.app/Contents/Resources/app"
                           "/usr/share/code" "/usr/share/code-insiders"
                           "/usr/lib/code" "/opt/visual-studio-code/resources/app"
                           "/snap/code/current/usr/share/code"
                           "~/.vscode-server/bin/*"
                           "~/.vscode-server/cli/servers/*/server"))
              append (my/rg--bundled-paths app)))))

(defun my/find-ripgrep ()
  "Find ripgrep via override, PATH, additional paths, Pi, then VS Code.
Return an absolute executable path or signal an actionable user error.
Discovery is lazy and not cached, so installing a tool needs no restart."
  (or (if my/rg-program
          (or (executable-find my/rg-program)
              (user-error "Ripgrep override is not executable: %s" my/rg-program))
        (or (executable-find "rg")
            (my/rg--find-executable my/rg-extra-paths)
            (my/rg--find-executable (my/rg--application-paths))))
      (user-error "Ripgrep not found; install rg, Pi or VS Code, or set my/rg-program")))

(defvar my/rg-search-history nil
  "History of ripgrep search patterns.")

(defcustom my/rg-search-directory nil
  "Default directory offered for file searches, or nil for project/context root.
The directory can always be changed at the search prompt."
  :type '(choice (const :tag "Project or current directory" nil) directory)
  :group 'my/rg-search)

(defcustom my/rg-file-globs nil
  "Default file globs offered at the search prompt; nil searches all file types.
For example, (\"*.java\" \"*.xml\").  Prefix a glob with ! to exclude it."
  :type '(repeat string)
  :group 'my/rg-search)

(defcustom my/rg-include-hidden nil
  "Whether file searches include hidden files and directories by default."
  :type 'boolean
  :group 'my/rg-search)

(defcustom my/rg-include-ignored nil
  "Whether file searches bypass ignore files such as .gitignore by default."
  :type 'boolean
  :group 'my/rg-search)

(defvar my/rg-glob-history nil
  "History of file glob selections.")

(defun my/rg--default-directory ()
  "Return the configured search directory or the current project/context root."
  (or my/rg-search-directory
      (let* ((default-directory
              (or (and (derived-mode-p 'ghostel-mode)
                       (fboundp 'my/ghostel-working-directory)
                       (my/ghostel-working-directory))
                  default-directory))
             (project (project-current nil)))
        (if project (project-root project) default-directory))))

(defun my/rg--read-file-search ()
  "Read search directory, pattern, globs and optional visibility settings."
  (let* ((directory (read-directory-name "Search in directory: "
                                         (my/rg--default-directory) nil t))
         (pattern (read-string "Find in files (rg regexp): " nil 'my/rg-search-history))
         (globs (split-string-and-unquote
                 (read-string "File globs (blank = all; e.g. *.java *.xml): "
                              nil 'my/rg-glob-history
                              (mapconcat #'prin1-to-string my/rg-file-globs " "))))
         (hidden (if current-prefix-arg
                     (y-or-n-p "Include hidden files/directories? ")
                   my/rg-include-hidden))
         (ignored (if current-prefix-arg
                      (y-or-n-p "Include files excluded by ignore rules? ")
                    my/rg-include-ignored)))
    (list pattern directory globs hidden ignored)))

(defun my/rg--file-search-command (program pattern globs hidden ignored)
  "Build a streamed JSON argv list for PATTERN and file GLOBS.
HIDDEN and IGNORED control hidden files and ignore rules.  No shell is used."
  (append (list program "--no-config" "--json" "--color=never" "--smart-case")
          (when hidden '("--hidden"))
          (when ignored '("--no-ignore"))
          (cl-loop for glob in globs append (list "--glob" glob))
          ;; Never traverse repository metadata, even with hidden/ignored enabled.
          '("--glob" "!.git/**")
          (list "-e" pattern "--" ".")))

(defun my/rg--buffer-location (buffer line column cursor)
  "Make an xref location in BUFFER at one-based LINE and character COLUMN.
CURSOR holds the previous line and its start position to avoid rescanning
from the beginning of the buffer for each ordered ripgrep match."
  (with-current-buffer buffer
    (save-restriction
      (widen)
      (save-excursion
        (goto-char (cdr cursor))
        (forward-line (- line (car cursor)))
        (setcar cursor line)
        (setcdr cursor (point))
        (forward-char column)
        (xref-make-buffer-location buffer (point))))))

(defun my/rg--buffer-matches (buffer pattern)
  "Return xrefs for PATTERN in BUFFER using ripgrep's JSON output.
Search the full buffer, including unsaved edits, without writing it to disk."
  (let ((program (my/find-ripgrep))
        (output (generate-new-buffer " *rg output*"))
        (stderr (make-temp-file "emacs-rg-stderr-"))
        (coding-system-for-write 'utf-8-unix)
        (coding-system-for-read 'utf-8-unix)
        (cursor (cons 1 1))
        matches)
    (unwind-protect
        (let ((status (with-current-buffer buffer
                        (save-restriction
                          (widen)
                          (call-process-region
                           (point-min) (point-max) program nil (list output stderr) nil
                           "--no-config" "--json" "--text" "--color=never"
                           "--smart-case" "-e" pattern "-")))))
          ;; rg returns 1 for a successful search with no matches, 2 for errors.
          (unless (member status '(0 1))
            (user-error "Ripgrep failed: %s"
                        (with-temp-buffer
                          (insert-file-contents stderr)
                          (string-trim (buffer-string)))))
          (with-current-buffer output
            (goto-char (point-min))
            (while (< (point) (point-max))
              (let* ((event (json-parse-string
                             (buffer-substring-no-properties
                              (line-beginning-position) (line-end-position))
                             :object-type 'alist :array-type 'list))
                     (data (alist-get 'data event)))
                (when (equal (alist-get 'type event) "match")
                  (let* ((line (alist-get 'line_number data))
                         (text (alist-get 'text (alist-get 'lines data)))
                         (bytes (encode-coding-string text 'utf-8-unix)))
                    (dolist (match (alist-get 'submatches data))
                      ;; rg offsets count UTF-8 bytes, xref columns count characters.
                      (let ((column (length (decode-coding-string
                                             (substring bytes 0 (alist-get 'start match))
                                             'utf-8-unix))))
                        (push (xref-make
                               (string-trim-right text "[\r\n]+")
                               (my/rg--buffer-location buffer line column cursor))
                              matches))))))
              (forward-line 1)))
          (nreverse matches))
      (kill-buffer output)
      (delete-file stderr))))

;;;###autoload
(defun my/rg-find-in-buffer (pattern)
  "Find PATTERN in the current buffer with ripgrep and show navigable results.
PATTERN is a ripgrep regular expression, with smart-case matching.
The full buffer is searched, even when narrowed; unsaved edits are included."
  (interactive (list (read-string "Find in buffer (rg regexp): " nil 'my/rg-search-history)))
  (when (string-empty-p pattern)
    (user-error "Enter a non-empty search pattern"))
  (let ((matches (my/rg--buffer-matches (current-buffer) pattern)))
    (unless matches
      (user-error "No ripgrep matches for %s" pattern))
    (xref-show-xrefs (lambda () matches) nil)))

;;;###autoload
(defun my/rg-find-in-file (pattern directory &optional globs hidden ignored)
  "Search files recursively in DIRECTORY for ripgrep regexp PATTERN.
Always prompt for the search directory and optional file GLOBS interactively.
With a prefix argument, also prompt to include HIDDEN and IGNORED files.
Search saved files asynchronously and stream highlighted, grouped results.
Use `my/rg-find-in-buffer' to search unsaved text in the current buffer."
  (interactive (my/rg--read-file-search))
  (when (string-empty-p pattern)
    (user-error "Enter a non-empty search pattern"))
  (when (file-remote-p directory)
    (user-error "Ripgrep file search currently requires a local directory"))
  (unless (and (file-directory-p directory) (file-readable-p directory))
    (user-error "Search directory is not readable: %s" directory))
  (let ((default-directory (file-name-as-directory (expand-file-name directory))))
    (my/rg-results-start
     (my/rg--file-search-command (my/find-ripgrep) pattern globs hidden ignored)
     default-directory pattern
     (format "Files: %s | Hidden: %s | Ignore rules: %s"
             (if globs (mapconcat #'identity globs ", ") "all")
             (if hidden "included" "default")
             (if ignored "bypassed" "default")))))

(provide 'rg-search)
;;; rg-search.el ends here
