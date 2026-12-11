;;; code-nav.el --- Extensible semantic code navigation framework -*- lexical-binding: t; -*-

;;; Commentary:
;; Language-agnostic semantic code navigation engine without external Emacs
;; packages or TAGS files.
;;
;; Architecture:
;; - Backends register via `my/nav-register-backend' for specific major modes
;;   and file extensions (Java first; designed to extend cleanly to JS, TS, C++).
;; - Fast workspace file discovery (ripgrep / POSIX `find' with Elisp fallback) builds
;;   lightweight in-memory indexes across multiple project roots.
;; - On-demand AST / summary parsing is cached per file and automatically
;;   invalidated by file mtime (or live buffer modification tick for unsaved
;;   buffers).
;; - Integrates directly with Emacs built-in `xref' (`F3', `M-.', `Alt+Left',
;;   `Alt+Right') and `C-<mouse-1>' click navigation.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'xref)
(require 'project)

(declare-function my/find-ripgrep "rg-search" ())
(defvar my/rg-program)

;;; ----------------------------------------------------------------------------
;;; Customization
;;; ----------------------------------------------------------------------------

(defgroup my/nav nil
  "Built-in semantic code navigation without TAGS or external packages."
  :group 'programming)

(defun my/nav--default-workspace-roots ()
  "Return default workspace roots present on this machine."
  (cl-remove-if-not
   #'file-directory-p
   (mapcar #'expand-file-name
           '("~/git/eclipse.platform"
             "~/git/eclipse.platform.ui"))))

(defcustom my/nav-workspace-roots (my/nav--default-workspace-roots)
  "Additional workspace root directories indexed for cross-project navigation.
The current buffer's Git/project root is always included automatically."
  :type '(repeat directory)
  :group 'my/nav)

(defcustom my/nav-ignored-dirs
  '(".git" ".hg" ".svn" "target" "bin" "build" "out" "dist" "node_modules"
    ".gradle" ".m2" ".metadata" ".settings" ".idea" ".vscode"
    ".venv" "venv" "__pycache__" ".cache")
  "Directory names skipped while indexing workspace source files."
  :type '(repeat string)
  :group 'my/nav)

(defcustom my/nav-cache-dir
  (expand-file-name "nav-cache/" user-emacs-directory)
  "Directory used to cache downloaded external sources (such as JDK sources)."
  :type 'directory
  :group 'my/nav)

(defcustom my/nav-completion-ui 'vertical
  "UI style used for `Ctrl+Space' (`completion-at-point') in `code-nav' buffers.
- `vertical': Eclipse-like live-filtered single-column picker with kind badges,
  signatures, and return types (uses built-in `fido-vertical-mode', works
  identically in terminal `-nw' and macOS GUI).
- `completions-buffer': Emacs built-in `*Completions*' window configured in
  one-column detailed mode."
  :type '(choice (const :tag "Vertical live-filtered picker (Eclipse-style)" vertical)
                 (const :tag "Standard Emacs *Completions* buffer" completions-buffer))
  :group 'my/nav)

;;; ----------------------------------------------------------------------------
;;; Core Data Structures
;;; ----------------------------------------------------------------------------

(cl-defstruct (my/nav-backend (:constructor my/nav-backend-create))
  "Definition of a language navigation backend."
  name                 ; symbol, e.g. 'java, 'javascript, 'typescript, 'cpp
  modes                ; list of major-mode symbols
  extensions           ; list of lowercase file extensions without dot
  index-builder        ; (fn roots) -> backend-specific index object
  index-update-file    ; (fn index file) -> update index for FILE
  parse-file           ; (fn file-or-buffer) -> parsed summary/AST
  resolve-at-point     ; (fn index) -> list of `my/nav-location'
  complete-at-point    ; optional (fn index) -> completion plist
  identifier-at-point  ; optional (fn) -> string identifier at point
  workspace-symbols    ; optional (fn index) -> list of (LABEL . LOCATION)
  index-stats)         ; optional (fn index) -> human-readable stats string

(cl-defstruct (my/nav-completion (:constructor my/nav-completion-create))
  "A single semantic completion candidate."
  label                ; text to insert (e.g. "getActivePage")
  kind                 ; 'method, 'field, 'local, 'type, 'package, 'keyword
  detail               ; signature / return type (e.g. "(int i) : IEditorPart")
  source               ; declaring class or package (e.g. "IWorkbenchPage")
  priority             ; integer sort priority (lower = shown earlier, default 50)
  append-parens        ; nil, 'empty (insert `()|'), or 'args (insert `(|)')
  extra)               ; optional backend-specific plist (e.g. :auto-import)

(cl-defstruct (my/nav-location (:constructor my/nav-location-create))
  "Resolved navigation target."
  file                 ; absolute file path (string or nil)
  buffer               ; live buffer (buffer or nil)
  line                 ; 1-based line number (integer or nil)
  column               ; 0-based column number (integer, default 0)
  pos                  ; 1-based buffer position (integer or nil)
  summary              ; concise display label for xref / completion
  readonly)            ; non-nil if target should be opened read-only

;;; ----------------------------------------------------------------------------
;;; Backend Registry & Caches
;;; ----------------------------------------------------------------------------

(defvar my/nav--backends (make-hash-table :test 'eq)
  "Map from backend name symbol to `my/nav-backend'.")

(defvar my/nav--mode-to-backend (make-hash-table :test 'eq)
  "Map from major-mode symbol to `my/nav-backend'.")

(defvar my/nav--indexes (make-hash-table :test 'equal)
  "Map from (BACKEND-NAME . SORTED-CANONICAL-ROOTS) to backend index objects.")

(defvar my/nav--file-cache (make-hash-table :test 'equal)
  "Map from (BACKEND-NAME . FILE-OR-BUFFER-KEY) to (STAMP . PARSED-SUMMARY).")

(defun my/nav-backend-for-mode (&optional mode)
  "Return the registered `my/nav-backend' for MODE (defaults to `major-mode')."
  (let ((m (or mode major-mode))
        (found nil))
    (while (and m (not found))
      (setq found (gethash m my/nav--mode-to-backend))
      (unless found
        (setq m (get m 'derived-mode-parent))))
    found))

(defun my/nav-register-backend (backend)
  "Register `my/nav-backend' BACKEND and wire up mode hooks."
  (let ((name (my/nav-backend-name backend)))
    (puthash name backend my/nav--backends)
    (dolist (mode (my/nav-backend-modes backend))
      (puthash mode backend my/nav--mode-to-backend)
      (let ((hook (intern (format "%s-hook" mode))))
        (add-hook hook #'my/nav--setup-buffer))))
  ;; Also enable immediately in any already-open buffers of supported modes.
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (eq (my/nav-backend-for-mode major-mode) backend)
        (my/nav--setup-buffer))))
  backend)

;;; ----------------------------------------------------------------------------
;;; Fast Workspace Root & File Discovery
;;; ----------------------------------------------------------------------------

(defun my/nav--canonical-dir (dir)
  "Return canonical directory path for DIR, or nil if it does not exist."
  (when (and (stringp dir) (not (string-empty-p dir)))
    (let ((expanded (expand-file-name dir)))
      (when (file-directory-p expanded)
        (file-name-as-directory (or (ignore-errors (file-truename expanded))
                                    expanded))))))

(defun my/nav-current-project-root ()
  "Return the project/Git root for the current buffer, or nil."
  (let* ((start (cond
                 (buffer-file-name (file-name-directory buffer-file-name))
                 (default-directory default-directory)))
         (root (and start
                    (or (locate-dominating-file start ".git")
                        (when-let* ((proj (ignore-errors (project-current nil start))))
                          (project-root proj))))))
    (my/nav--canonical-dir root)))

(defun my/nav-effective-roots ()
  "Return a sorted, deduplicated list of canonical workspace roots.
Include the current project, but use a stable order so switching between
projects in the same workspace reuses one index instead of duplicating it."
  (let ((roots '())
        (seen (make-hash-table :test 'equal)))
    (dolist (raw (cons (my/nav-current-project-root) my/nav-workspace-roots))
      (let ((canon (my/nav--canonical-dir raw)))
        (when (and canon (not (gethash canon seen)))
          (puthash canon t seen)
          (push canon roots))))
    (when (and (null roots) default-directory)
      (when-let* ((canon (my/nav--canonical-dir default-directory)))
        (push canon roots)))
    (sort roots #'string<)))

(defun my/nav--discover-files-with-find (roots extensions)
  "Discover files with EXTENSIONS under ROOTS using POSIX `find'."
  (let ((prune-args '())
        (ext-args '())
        (files '()))
    (dolist (d my/nav-ignored-dirs)
      (when prune-args (push "-o" prune-args))
      (push "-name" prune-args)
      (push d prune-args))
    (setq prune-args (nreverse prune-args))
    (dolist (ext extensions)
      (when ext-args (push "-o" ext-args))
      (push "-name" ext-args)
      (push (concat "*." ext) ext-args))
    (setq ext-args (nreverse ext-args))
    (with-temp-buffer
      (let* ((dir-args (mapcar #'directory-file-name roots))
             (args (append dir-args
                           (list "(" "-type" "d" "(")
                           prune-args
                           (list ")" "-prune" ")" "-o" "-type" "f" "(")
                           ext-args
                           (list ")" "-print"))))
        (when (zerop (apply #'call-process "find" nil '(t nil) nil args))
          (goto-char (point-min))
          (while (not (eobp))
            (let ((line (buffer-substring-no-properties
                         (line-beginning-position)
                         (line-end-position))))
              (when (> (length line) 0)
                (push line files)))
            (forward-line 1)))))
    (nreverse files)))

(defun my/nav--discover-files-elisp (roots extensions)
  "Pure-Elisp fallback file discovery for EXTENSIONS under ROOTS."
  (let* ((ext-re (concat "\\.\\(?:"
                         (mapconcat #'regexp-quote extensions "\\|")
                         "\\)\\'"))
         (ignored (let ((tbl (make-hash-table :test 'equal)))
                    (dolist (d my/nav-ignored-dirs) (puthash d t tbl))
                    tbl))
         (files '()))
    (cl-labels ((walk (dir)
                  (dolist (entry (ignore-errors
                                   (directory-files-and-attributes dir t nil t)))
                    (let* ((path (car entry))
                           (base (file-name-nondirectory path))
                           (attrs (cdr entry))
                           (type (file-attribute-type attrs)))
                      (cond
                       ((member base '("." "..")))
                       ((eq type t)
                        (unless (gethash base ignored)
                          (walk path)))
                       ((null type)
                        (when (string-match-p ext-re base)
                          (push path files))))))))
      (dolist (root roots)
        (walk (directory-file-name root))))
    (nreverse files)))

(defun my/nav--rg-glob-quote (path)
  "Escape literal PATH for a ripgrep glob."
  (replace-regexp-in-string "[][?*{}\\\\]" "\\\\\\&" path))

(defun my/nav--discover-files-with-rg (program roots extensions)
  "Discover files with EXTENSIONS under ROOTS using ripgrep PROGRAM.
Include hidden and Git-ignored sources, just like the fallback walkers,
while pruning `my/nav-ignored-dirs'.  Signal errors rather than caching
an incomplete index when ripgrep fails."
  (with-temp-buffer
    (let* ((coding-system-for-read 'utf-8-unix)
           (paths (mapcar #'expand-file-name roots))
           (args (append '("--files" "--null" "--hidden" "--no-ignore"
                           "--no-config" "--path-separator" "/")
                         (cl-loop for ext in extensions
                                  append (list "--glob" (concat "*." ext)))
                         ;; Directory-only basename globs prune entries as they
                         ;; are visited, without matching the roots' ancestors.
                         ;; Exclusions must follow the positive extension globs.
                         (cl-loop for dir in my/nav-ignored-dirs
                                  append (list "--glob"
                                               (concat "!" (my/nav--rg-glob-quote dir) "/")))
                         '("--") paths))
           (status (apply #'call-process program nil '(t nil) nil args)))
      (unless (memq status '(0 1))
        (error "Code navigation file discovery failed (ripgrep exit %s)" status))
      (split-string (buffer-string) "\0" t))))

(defun my/nav-discover-files (roots extensions)
  "Discover all files matching EXTENSIONS under ROOTS.
Prefer native ripgrep (including Pi / VS Code bundles), then POSIX find,
then the pure-Elisp walker when no suitable native tool is installed."
  (let ((valid-roots (cl-remove-if-not #'file-directory-p roots)))
    (when (and valid-roots extensions)
      (let ((rg (when (require 'rg-search nil t)
                  (condition-case err
                      (my/find-ripgrep)
                    (user-error
                     ;; A missing optional tool is expected; an invalid explicit
                     ;; override is a configuration error and must remain visible.
                     (when my/rg-program (signal (car err) (cdr err))))))))
        (cond
         (rg (my/nav--discover-files-with-rg rg valid-roots extensions))
         ((and (not (eq system-type 'windows-nt)) (executable-find "find"))
          (my/nav--discover-files-with-find valid-roots extensions))
         (t (my/nav--discover-files-elisp valid-roots extensions)))))))

;;; ----------------------------------------------------------------------------
;;; Index & Parsed File Cache Management
;;; ----------------------------------------------------------------------------

(defun my/nav-get-index (backend &optional rebuild)
  "Return the workspace index for BACKEND, building it lazily if needed.
When REBUILD is non-nil, force a full index rebuild."
  (let* ((roots (my/nav-effective-roots))
         (key (cons (my/nav-backend-name backend) roots))
         (existing (and (not rebuild) (gethash key my/nav--indexes))))
    (or existing
        (let* ((start (float-time))
               (index (funcall (my/nav-backend-index-builder backend) roots)))
          (puthash key index my/nav--indexes)
          (when (not noninteractive)
            (let ((stats (when-let* ((fn (my/nav-backend-index-stats backend)))
                           (funcall fn index))))
              (message "Code nav (%s): indexed %s in %.2fs"
                       (my/nav-backend-name backend)
                       (or stats (format "%d roots" (length roots)))
                       (- (float-time) start))))
          index))))

(defun my/nav-get-parsed-file (backend file)
  "Return cached parsed summary for FILE using BACKEND.
If FILE is currently visited by a live buffer (even unsaved), parse that buffer
and key the cache by its modification tick."
  (when (and file (stringp file))
    (let* ((canon (or (ignore-errors (file-truename file))
                      (expand-file-name file)))
           (buf (or (get-file-buffer file) (get-file-buffer canon)))
           (key (cons (my/nav-backend-name backend) canon))
           (stamp (if (buffer-live-p buf)
                      (cons 'buf (buffer-chars-modified-tick buf))
                    (when-let* ((attrs (file-attributes canon)))
                      (cons 'mtime (file-attribute-modification-time attrs)))))
           (cached (and stamp (gethash key my/nav--file-cache))))
      (cond
       ((and cached (equal (car cached) stamp))
        (cdr cached))
       ((buffer-live-p buf)
        (let ((parsed (funcall (my/nav-backend-parse-file backend) buf)))
          (when parsed
            (puthash key (cons stamp parsed) my/nav--file-cache))
          parsed))
       ((file-readable-p canon)
        (let ((parsed (funcall (my/nav-backend-parse-file backend) canon)))
          (when parsed
            (puthash key (cons stamp parsed) my/nav--file-cache))
          parsed))))))

(defun my/nav-get-parsed-buffer (backend &optional buffer)
  "Return cached parsed summary for live BUFFER (defaults to current buffer)."
  (let* ((buf (or buffer (current-buffer)))
         (file (buffer-file-name buf)))
    (if file
        (my/nav-get-parsed-file backend file)
      (let* ((key (cons (my/nav-backend-name backend) buf))
             (stamp (cons 'buf (buffer-chars-modified-tick buf)))
             (cached (gethash key my/nav--file-cache)))
        (if (and cached (equal (car cached) stamp))
            (cdr cached)
          (let ((parsed (funcall (my/nav-backend-parse-file backend) buf)))
            (when parsed
              (puthash key (cons stamp parsed) my/nav--file-cache))
            parsed))))))

(defun my/nav--after-save-hook ()
  "Incrementally update navigation index and cache when saving a source file."
  (when-let* ((file buffer-file-name)
              (backend (my/nav-backend-for-mode major-mode)))
    (let* ((canon (or (ignore-errors (file-truename file))
                      (expand-file-name file)))
           (cache-key (cons (my/nav-backend-name backend) canon))
           (update-fn (my/nav-backend-index-update-file backend)))
      (remhash cache-key my/nav--file-cache)
      (when update-fn
        (maphash (lambda (k idx)
                   (when (eq (car k) (my/nav-backend-name backend))
                     (funcall update-fn idx canon)))
                 my/nav--indexes)))))

(defun my/nav--maybe-readonly-cached-file ()
  "Open downloaded external/JDK source files inside `my/nav-cache-dir' read-only."
  (when (and buffer-file-name
             my/nav-cache-dir
             (string-prefix-p
              (file-name-as-directory (expand-file-name my/nav-cache-dir))
              (expand-file-name buffer-file-name)))
    (read-only-mode 1)))

(add-hook 'find-file-hook #'my/nav--maybe-readonly-cached-file)

;;; ----------------------------------------------------------------------------
;;; Location Jumping & Emacs `xref' Integration
;;; ----------------------------------------------------------------------------

(defun my/nav--location-to-xref (loc)
  "Convert `my/nav-location' LOC into an `xref-item'."
  (let* ((file (my/nav-location-file loc))
         (buf (my/nav-location-buffer loc))
         (line (my/nav-location-line loc))
         (col (or (my/nav-location-column loc) 0))
         (pos (my/nav-location-pos loc))
         (summary (or (my/nav-location-summary loc)
                      (and file (file-name-nondirectory file))
                      "definition"))
         (xref-loc
          (cond
           ((and file (integerp line))
            (xref-make-file-location file line col))
           ((and file (integerp pos))
            ;; Compute line/col lazily when only pos was given.
            (let ((lc (my/nav--pos-to-line-col file pos)))
              (xref-make-file-location file (car lc) (cdr lc))))
           (file
            (xref-make-file-location file 1 0))
           ((and (buffer-live-p buf) (integerp pos))
            (xref-make-buffer-location buf pos))
           ((buffer-live-p buf)
            (xref-make-buffer-location buf 1)))))
    (when xref-loc
      (xref-make summary xref-loc))))

(defun my/nav--pos-to-line-col (file pos)
  "Return (LINE . COL) for 1-based char POS in FILE."
  (let ((buf (get-file-buffer file)))
    (if (buffer-live-p buf)
        (with-current-buffer buf
          (save-excursion
            (save-restriction
              (widen)
              (goto-char (min (max 1 pos) (point-max)))
              (cons (line-number-at-pos) (current-column)))))
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (min (max 1 pos) (point-max)))
        (cons (line-number-at-pos) (current-column))))))

(defun my/nav-jump-to-location (loc)
  "Jump directly to `my/nav-location' LOC, pushing the xref marker stack."
  (xref-push-marker-stack)
  (let ((file (my/nav-location-file loc))
        (buf (my/nav-location-buffer loc))
        (line (my/nav-location-line loc))
        (col (or (my/nav-location-column loc) 0))
        (pos (my/nav-location-pos loc)))
    (cond
     (file
      (find-file file)
      (when (my/nav-location-readonly loc)
        (read-only-mode 1)))
     ((buffer-live-p buf)
      (switch-to-buffer buf))
     (t
      (user-error "Navigation target has no file or buffer")))
    (widen)
    (cond
     ((integerp pos)
      (goto-char (min (max 1 pos) (point-max))))
     ((integerp line)
      (goto-char (point-min))
      (forward-line (max 0 (1- line)))
      (move-to-column col)))
    (recenter)))

(defun my/nav-xref-backend ()
  "Xref backend function for buffers supported by `code-nav'."
  (when (my/nav-backend-for-mode major-mode)
    'my-code-nav))

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql my-code-nav)))
  "Return identifier at point tagged with current buffer and point."
  (when-let* ((backend (my/nav-backend-for-mode major-mode)))
    (let* ((id-fn (my/nav-backend-identifier-at-point backend))
           (raw (or (and id-fn (funcall id-fn))
                    (thing-at-point 'symbol t))))
      (when (and raw (not (string-empty-p raw)))
        (propertize raw
                    'my/nav-context (list :buffer (current-buffer)
                                          :point (point)))))))

(cl-defmethod xref-backend-definitions ((_backend (eql my-code-nav)) identifier)
  "Resolve definitions for IDENTIFIER using the active `code-nav' backend."
  (let* ((ctx (and (stringp identifier)
                   (get-text-property 0 'my/nav-context identifier)))
         (buf (or (plist-get ctx :buffer) (current-buffer)))
         (pt (plist-get ctx :point)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when-let* ((backend (my/nav-backend-for-mode major-mode)))
          (save-excursion
            (when (integerp pt)
              (goto-char (min (max (point-min) pt) (point-max))))
            (let* ((index (my/nav-get-index backend))
                   (locs (funcall (my/nav-backend-resolve-at-point backend) index)))
              (delq nil (mapcar #'my/nav--location-to-xref locs)))))))))

(cl-defmethod xref-backend-apropos ((_backend (eql my-code-nav)) pattern)
  "Search workspace symbols matching PATTERN."
  (when-let* ((backend (my/nav-backend-for-mode major-mode))
              (sym-fn (my/nav-backend-workspace-symbols backend)))
    (let* ((index (my/nav-get-index backend))
           (all (funcall sym-fn index))
           (re (regexp-quote pattern))
           (matches '()))
      (dolist (entry all)
        (when (or (string-match-p re (car entry))
                  (when-let* ((file (my/nav-location-file (cdr entry))))
                    (string-match-p re file)))
          (when-let* ((item (my/nav--location-to-xref (cdr entry))))
            (push item matches))))
      (nreverse matches))))

;;; ----------------------------------------------------------------------------
;;; Interactive Commands & Buffer Setup
;;; ----------------------------------------------------------------------------

(defun my/nav-goto-definition ()
  "Jump to the semantic definition of the symbol or chained call at point.
Pushes to the `xref' navigation stack so `Alt+Left' / `Alt+Right' work."
  (interactive)
  (let ((backend (my/nav-backend-for-mode major-mode)))
    (unless backend
      (user-error "No code navigation backend registered for %s" major-mode))
    (let* ((index (my/nav-get-index backend))
           (locs (funcall (my/nav-backend-resolve-at-point backend) index)))
      (cond
       ((null locs)
        (user-error "Definition not found for symbol at point"))
       ((= (length locs) 1)
        (my/nav-jump-to-location (car locs)))
       (t
        (let ((xrefs (delq nil (mapcar #'my/nav--location-to-xref locs))))
          (if (null xrefs)
              (user-error "Definition not found for symbol at point")
            (xref-push-marker-stack)
            (xref--show-xrefs xrefs nil))))))))

(defun my/nav-goto-definition-mouse (event)
  "Move point to clicked location EVENT and jump to its semantic definition."
  (interactive "e")
  (mouse-set-point event)
  (my/nav-goto-definition))

(defun my/nav--rank-symbol-completions (completions query)
  "Rank filtered COMPLETIONS for QUERY in linear time.
Labels start with the type name.  Prefer exact names, then name prefixes,
then other substring matches.  Never sort or rescan the workspace."
  (let* ((query (string-trim query))
         (query-length (length query)))
    (if (zerop query-length)
        completions
      (let (exact prefix other)
        (dolist (candidate completions)
          (if (string-prefix-p query candidate t)
              (if (or (= query-length (length candidate))
                      (memq (aref candidate query-length) '(?\s ?\t)))
                  (push candidate exact)
                (push candidate prefix))
            (push candidate other)))
        (nconc (nreverse exact) (nreverse prefix) (nreverse other))))))

(defun my/nav--symbol-completion-table (entries)
  "Return a fast completion table for symbol ENTRIES.
Use a hash table for lookup and rank only filtered candidates.
The dedicated category avoids Fido's expensive flex matching."
  (let ((symbols (make-hash-table :test 'equal :size (max 1 (length entries)))))
    (dolist (entry entries)
      (puthash (car entry) (cdr entry) symbols))
    (lambda (string pred action)
      (cond
       ((eq action 'metadata)
        (let ((rank (lambda (candidates)
                      (my/nav--rank-symbol-completions candidates string))))
          `(metadata (category . my-nav-symbol)
                     (display-sort-function . ,rank)
                     (cycle-sort-function . ,rank)
                     (annotation-function
                      . ,(lambda (candidate)
                           (get-text-property 0 'my-nav-annotation candidate))))))
       (t
        (complete-with-action action symbols string pred))))))

(defun my/nav--setup-symbol-minibuffer ()
  "Keep each Open Type candidate on one screen line."
  (setq-local truncate-lines t))

(defun my/nav-find-type ()
  "Live-filter and open any indexed type/symbol across workspace roots (Open Type).
Matching is case-insensitive substring matching."
  (interactive)
  (let ((backend (or (my/nav-backend-for-mode major-mode)
                     (gethash 'java my/nav--backends))))
    (unless backend
      (user-error "No code navigation backend available"))
    (let ((sym-fn (my/nav-backend-workspace-symbols backend)))
      (unless sym-fn
        (user-error "Backend %s does not support workspace symbol search"
                    (my/nav-backend-name backend)))
      (let* ((index (my/nav-get-index backend))
             (entries (funcall sym-fn index)))
        (if (null entries)
            (user-error "No indexed symbols found in workspace roots")
          (let* ((table (my/nav--symbol-completion-table entries))
                 ;; Fido installs `flex' in the minibuffer, so binding
                 ;; `completion-styles' alone does not override it.  Category
                 ;; overrides take precedence even with Fido enabled.
                 (completion-category-overrides
                  (cons '(my-nav-symbol (styles substring))
                        (assq-delete-all 'my-nav-symbol
                                         (copy-tree completion-category-overrides))))
                 (completion-ignore-case t)
                 (prompt (format "Open type (%d indexed): " (length entries)))
                 (choice (minibuffer-with-setup-hook #'my/nav--setup-symbol-minibuffer
                           (completing-read prompt table nil t)))
                 (loc (cdr (assoc choice entries))))
            (when loc
              (my/nav-jump-to-location loc))))))))

(defun my/nav-rebuild-index ()
  "Rebuild the workspace navigation index and clear cached AST summaries."
  (interactive)
  (clrhash my/nav--file-cache)
  (let ((backend (or (my/nav-backend-for-mode major-mode)
                     (gethash 'java my/nav--backends))))
    (unless backend
      (user-error "No code navigation backend available"))
    (my/nav-get-index backend t)))

(defun my/nav-add-workspace-root (dir)
  "Add directory DIR to `my/nav-workspace-roots' and invalidate cached indexes."
  (interactive "DAdd workspace root directory: ")
  (let ((canon (my/nav--canonical-dir dir)))
    (unless canon
      (user-error "%s is not an existing directory" dir))
    (unless (member canon (mapcar #'my/nav--canonical-dir my/nav-workspace-roots))
      (setq my/nav-workspace-roots (append my/nav-workspace-roots (list canon))))
    (clrhash my/nav--indexes)
    (message "Added workspace root %s (index will refresh on next navigation)." canon)))

(defun my/nav-status ()
  "Display current code navigation workspace roots, index size, and cache stats."
  (interactive)
  (let* ((backend (or (my/nav-backend-for-mode major-mode)
                      (gethash 'java my/nav--backends)))
         (roots (my/nav-effective-roots))
         (idx (and backend (gethash (cons (my/nav-backend-name backend) roots)
                                    my/nav--indexes)))
         (stats (and backend idx (my/nav-backend-index-stats backend)
                     (funcall (my/nav-backend-index-stats backend) idx))))
    (message "Code nav [%s]: %s | %d parsed files cached | roots: %s"
             (if backend (my/nav-backend-name backend) "none")
             (or stats "index not built yet (lazy)")
             (hash-table-count my/nav--file-cache)
             (mapconcat #'abbreviate-file-name roots ", "))))

;;; ----------------------------------------------------------------------------
;;; Semantic Code Completion (`completion-at-point' / `Ctrl+Space')
;;; ----------------------------------------------------------------------------

(defun my/nav--completion-kind-badge (kind)
  "Return a propertized Eclipse-style kind badge for KIND."
  (pcase kind
    ('method  (propertize "[M] " 'face 'font-lock-function-name-face))
    ('field   (propertize "[F] " 'face 'font-lock-variable-name-face))
    ('local   (propertize "[L] " 'face 'font-lock-variable-name-face))
    ('type    (propertize "[C] " 'face 'font-lock-type-face))
    ('package (propertize "[P] " 'face 'font-lock-constant-face))
    ('keyword (propertize "[K] " 'face 'font-lock-keyword-face))
    (_        "    ")))

(defun my/nav--completion-suffix (item)
  "Return propertized signature/source suffix string for `my/nav-completion' ITEM."
  (let ((detail (my/nav-completion-detail item))
        (source (my/nav-completion-source item)))
    (cond
     ((and detail source)
      (concat (propertize (concat "  " detail) 'face 'completions-annotations)
              (propertize (concat "  — " source) 'face 'shadow)))
     (detail
      (propertize (concat "  " detail) 'face 'completions-annotations))
     (source
      (propertize (concat "  — " source) 'face 'shadow))
     (t ""))))

(defun my/nav--make-completion-table (candidates)
  "Build a completion table with Eclipse-style affixation and priority sorting."
  (let* ((sorted (sort (copy-sequence candidates)
                       (lambda (a b)
                         (let ((pa (or (my/nav-completion-priority a) 50))
                               (pb (or (my/nav-completion-priority b) 50)))
                           (if (/= pa pb)
                               (< pa pb)
                             (string< (my/nav-completion-label a)
                                      (my/nav-completion-label b)))))))
         (by-label (make-hash-table :test 'equal :size (max 16 (length sorted))))
         (strings '()))
    (dolist (item sorted)
      (let ((lbl (my/nav-completion-label item)))
        (unless (gethash lbl by-label)
          (puthash lbl item by-label)
          (push lbl strings))))
    (setq strings (nreverse strings))
    (cons
     by-label
     (lambda (string pred action)
       (if (eq action 'metadata)
           `(metadata
             (category . code-nav)
             (display-sort-function . identity)
             (cycle-sort-function . identity)
             (affixation-function
              . ,(lambda (cands)
                   (mapcar (lambda (c)
                             (let ((it (gethash c by-label)))
                               (list c
                                     (if it
                                         (my/nav--completion-kind-badge
                                          (my/nav-completion-kind it))
                                       "    ")
                                     (if it
                                         (my/nav--completion-suffix it)
                                       ""))))
                           cands))))
         (complete-with-action action strings string pred))))))

(defun my/nav-completion-at-point ()
  "Emacs `completion-at-point-functions' entry for `code-nav' backends."
  (when-let* ((backend (my/nav-backend-for-mode major-mode))
              (comp-fn (my/nav-backend-complete-at-point backend)))
    (let* ((index (my/nav-get-index backend))
           (spec (funcall comp-fn index)))
      (when (and spec (plist-get spec :candidates))
        (let* ((beg (plist-get spec :beg))
               (end (plist-get spec :end))
               (cands (plist-get spec :candidates))
               (backend-exit (plist-get spec :exit-fn))
               (pair (my/nav--make-completion-table cands))
               (by-label (car pair))
               (table (cdr pair)))
          (list
           beg end table
           :exclusive 'no
           :company-kind (lambda (c)
                           (when-let* ((it (gethash c by-label)))
                             (pcase (my/nav-completion-kind it)
                               ('type 'class)
                               ('local 'variable)
                               (k k))))
           :annotation-function (lambda (c)
                                  (if-let* ((it (gethash c by-label)))
                                      (my/nav--completion-suffix it)
                                    ""))
           :exit-function
           (lambda (chosen status)
             (when (memq status '(finished sole exact))
               (when-let* ((item (gethash chosen by-label)))
                 (pcase (my/nav-completion-append-parens item)
                   ('empty
                    (unless (eq (char-after) ?\()
                      (insert "()")))
                   ('args
                    (unless (eq (char-after) ?\()
                      (insert "()")
                      (backward-char 1))))
                 (when backend-exit
                   (funcall backend-exit item)))))))))))

(defun my/nav-completion-in-region (start end collection &optional predicate)
  "Completion-in-region UI for `code-nav' buffers.
Uses `fido-vertical-mode' / `completing-read' when `my/nav-completion-ui' is
`vertical', or delegates to Emacs's built-in `completion--in-region' otherwise."
  (if (not (eq my/nav-completion-ui 'vertical))
      (completion--in-region start end collection predicate)
    (let* ((prefix (buffer-substring-no-properties start end))
           (all (all-completions prefix collection predicate))
           (exit-fn (plist-get completion-extra-properties :exit-function)))
      (cond
       ((null all)
        ;; Try flex/substring match (e.g. camelCase `gAP' -> `getActivePage')
        (let* ((all-any (all-completions "" collection predicate))
               (case-fold-search t)
               (flex-re (mapconcat (lambda (ch) (regexp-quote (char-to-string ch)))
                                   prefix ".*"))
               (sub (and (> (length prefix) 0)
                         (cl-remove-if-not (lambda (s) (string-match-p flex-re s)) all-any))))
          (cond
           ((null sub)
            (message "No completions")
            nil)
           ((= (length sub) 1)
            (let ((only (car sub)))
              (delete-region start end)
              (insert only)
              (when exit-fn
                (funcall exit-fn only 'sole))
              t))
           (t
            (my/nav--complete-via-minibuffer start end prefix collection predicate exit-fn)))))
       ((and (= (length all) 1)
             (string= (car all) prefix))
        (when exit-fn
          (funcall exit-fn (car all) 'sole))
        t)
       ((= (length all) 1)
        (let ((only (car all)))
          (delete-region start end)
          (insert only)
          (when exit-fn
            (funcall exit-fn only 'sole))
          t))
       (t
        (my/nav--complete-via-minibuffer start end prefix collection predicate exit-fn))))))

(defun my/nav--complete-via-minibuffer (start end prefix collection predicate exit-fn)
  "Prompt for completion with `completing-read' and insert the selection."
  (let* ((completion-ignore-case t)
         ;; Clear `completion-extra-properties' while `completing-read' runs so
         ;; `minibuffer-complete-and-exit' / `fido-vertical-mode' does not run
         ;; `:exit-function' (e.g. inserting `()') inside the minibuffer itself.
         (choice (let ((completion-extra-properties nil))
                   (completing-read "Complete: " collection predicate t prefix))))
    (when (and (stringp choice) (not (string-empty-p choice)))
      (delete-region start end)
      (insert choice)
      (when exit-fn
        (funcall exit-fn choice 'finished))
      t)))

(defun my/nav-complete ()
  "Trigger semantic code completion at point (`Ctrl+Space')."
  (interactive)
  (let ((backend (my/nav-backend-for-mode major-mode)))
    (unless backend
      (user-error "No code navigation backend registered for %s" major-mode))
    (unless (my/nav-backend-complete-at-point backend)
      (user-error "Backend %s does not support code completion"
                  (my/nav-backend-name backend)))
    (completion-at-point)))

(defun my/nav--setup-buffer ()
  "Wire `code-nav' xref, completion, save hook, and Ctrl-click into current buffer."
  (add-hook 'xref-backend-functions #'my/nav-xref-backend -10 t)
  (add-hook 'completion-at-point-functions #'my/nav-completion-at-point -10 t)
  (add-hook 'after-save-hook #'my/nav--after-save-hook nil t)
  (setq-local completion-in-region-function #'my/nav-completion-in-region)
  (local-set-key (kbd "C-<mouse-1>") #'my/nav-goto-definition-mouse))

(provide 'code-nav)
;;; code-nav.el ends here
