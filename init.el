;;; init.el --- Eclipse-style Emacs configuration (Terminal -nw & macOS GUI) -*- lexical-binding: t; -*-

;;; ============================================================================
;;; KEYBOARD SHORTCUTS OVERVIEW (Eclipse-style, Terminal -nw & macOS GUI)
;;; ============================================================================
;;; Note: In terminal emulators (e.g., ChromeOS Terminal), many Ctrl+Shift
;;; combinations cannot be distinguished or are intercepted by the terminal.
;;; This configuration therefore uses 100% terminal-safe Eclipse shortcuts
;;; (Ctrl, Alt, and F-keys) that work identically in macOS Emacs GUI.
;;;
;;; macOS keyboard note (e.g., German/European keyboard layout):
;;;   Left Option key   = Alt / Meta (for Alt+m, Alt+o, Alt+d, Alt+Up/Down)
;;;   Right Option key  = macOS default (for special characters like @[]{}\|~)
;;;
;;; --- Command Palette (all custom tools in one menu) -------------------------
;;;   Alt+m             Open `my/commands': live-filtered list of all tools &
;;;                     commands configured here (Git, vdiff, terminal, search,
;;;                     navigation, editor, packages)
;;;
;;; --- Files & Tabs -----------------------------------------------------------
;;;   Ctrl+o            Open file
;;;   Alt+o             Find file recursively in project/directory (Open Resource)
;;;                     (C-u Alt+o = choose starting directory first)
;;;   Ctrl+s            Save current file
;;;   Alt+s             Save all modified files
;;;   F4  (or Ctrl+w)   Close current tab / buffer
;;;   Ctrl+e            Switch between open buffers & recent files (Quick Switch)
;;;   F5 / F6           Previous / Next tab (mouse click also works)
;;;   F2                Toggle file explorer sidebar on the left
;;;
;;; --- Editing (CUA + Eclipse) ------------------------------------------------
;;;   Ctrl+c            Copy (when region active; copies via OSC 52 in terminal)
;;;   Ctrl+x            Cut (when region active)
;;;   Ctrl+v            Paste (within Emacs)
;;;   Ctrl+Shift+v      Paste from system clipboard into terminal
;;;   Ctrl+z            Undo (does NOT suspend Emacs in terminal)
;;;   Ctrl+y            Redo
;;;   Ctrl+a            Select all
;;;   Ctrl+d            Delete current line
;;;   Alt+Up            Move current line up
;;;   Alt+Down          Move current line down
;;;   Alt+d             Duplicate current line (Eclipse Duplicate Line)
;;;   Ctrl+/            Toggle comment on line/region (also Ctrl+7 on DE layout)
;;;   Alt+f             Format / indent entire buffer (Eclipse Format)
;;;   Ctrl+Space        Code completion (Content Assist)
;;;   Alt+/             Word completion from open buffers
;;;
;;; --- Search & Navigation ----------------------------------------------------
;;;   Ctrl+p            Live-filter all lines in current buffer (like Ctrl+e)
;;;   Ctrl+f            Incremental search in file (Ctrl+f again = next match,
;;;                     Enter = stay, Ctrl+g = cancel)
;;;   Ctrl+r            Search & replace in current file
;;;   Alt+h             Search across project (grep)
;;;   Ctrl+l            Go to line number
;;;   Ctrl+q            Jump to last edit location (across buffers, like Eclipse
;;;                     Last Edit Location; repeat to step through older edits)
;;;   F3                Open URL or file at point, otherwise go to definition
;;;   Alt+Left          Navigate back
;;;   Alt+Right         Navigate forward
;;;
;;; --- Git & vdiff (via Alt+m -> my/commands) ---------------------------------
;;;   All Git and vdiff tools are centralized in the command palette (Alt+m):
;;;     - Git (Repo): Changed files (status) -> HEAD vs. working tree
;;;     - Git (Branch): All commits -> details & files -> 2-way diff
;;;     - Git (File): Pick commit -> historical version vs. current file
;;;     - Git (File): Pick commit -> changes introduced by that commit
;;;     - vdiff: Compare two files / two open buffers
;;;
;;;   Key bindings INSIDE vdiff (menu opens automatically):
;;;     n / p           Next / previous difference (hunk)
;;;     o / O           Open fold / open all folds
;;;     c / C           Close fold / close all folds
;;;     s / r           Send / receive change
;;;     Q               Quit vdiff & restore windows
;;;     F8 (or C-c h)   Reopen vdiff menu (if dismissed)
;;;     C-c q           Quit vdiff directly (without menu)
;;;
;;; --- Terminal & AI Agents (vterm / agy / codex) -----------------------------
;;;   Alt+a             Send prompt + selected region (or current line) to a
;;;                     running agent (live vterm TUI, `agy', or `codex')
;;;                     (C-u Alt+a = always show target picker)
;;;   Alt+m             Choose "Terminal: Open terminal (vterm)" (always opens
;;;                     a new buffer when a vterm buffer is already open)
;;;
;;;   Using Emacs shortcuts inside vterm (libvterm):
;;;     Alt+m           Open the command palette directly from vterm.
;;;     F7              Toggle browsing/copy mode; navigate output with arrows/mouse.
;;;     F3              Open the URL or file at point (relative to terminal directory).
;;;     ESC             Sent straight to the terminal program (e.g., close agy popups),
;;;                     even in terminal Emacs (`-nw'), without opening a prefix menu.
;;;     Ctrl+v / Cmd+v  Smart paste: pastes text via `vterm-yank', or forwards Ctrl+v
;;;                     to `agy'/`codex' when the macOS clipboard holds an image.
;;;     Drag & Drop     Drop an image/file onto vterm (GUI) to insert its file path.
;;;     Ctrl+e          Switch open buffers & recent files directly from vterm.
;;;     Ctrl+w          Close the current vterm buffer.
;;;     F5 / F6         Switch tabs directly from vterm.
;;;     F2              Toggle file explorer directly from vterm.
;;;     Ctrl+c Ctrl+t   Toggle copy mode (freeze output to scroll/search/copy;
;;;                     press Enter or Ctrl+c Ctrl+t again to return).
;;;     Ctrl+c Ctrl+c   Send a literal Ctrl+C to the running program.
;;;
;;; --- Essential Emacs Basics -------------------------------------------------
;;;   Alt+x (M-x)       Run any Emacs command by name
;;;   Ctrl+g            Cancel current command / prompt (emergency stop)
;;;   F10               Open top menu bar (also clickable with mouse)
;;;   F1                Emacs help (e.g., F1 k shows what a key binding does)
;;;   Ctrl+x Ctrl+c     Quit Emacs (prompts for unsaved files)
;;; ============================================================================

(require 'cl-lib)
(require 'subr-x)

;;; ----------------------------------------------------------------------------
;;; 0. Performance & Garbage Collection
;;; ----------------------------------------------------------------------------

;; Default `gc-cons-threshold' is only 800 KB, which triggers frequent GC pauses.
;; Raise it during startup, then settle on a balanced 32 MB steady state so
;; interactive editing stays snappy without long stop-the-world pauses.
(defconst my/gc-cons-threshold-normal (* 32 1024 1024)
  "Steady-state garbage collection threshold (32 MB).")

(defconst my/gc-cons-threshold-high (* 128 1024 1024)
  "Temporary high GC threshold during startup and active minibuffer filtering.")

(setq gc-cons-threshold my/gc-cons-threshold-high
      gc-cons-percentage 0.2)

(add-hook 'emacs-startup-hook
          (lambda ()
            (setq gc-cons-threshold my/gc-cons-threshold-normal
                  gc-cons-percentage 0.2)))

;; Defer GC during live-filtered minibuffer prompts (Alt+m, Alt+o, Ctrl+p, Ctrl+e)
(add-hook 'minibuffer-setup-hook
          (lambda ()
            (setq gc-cons-threshold my/gc-cons-threshold-high)))
(add-hook 'minibuffer-exit-hook
          (lambda ()
            (when (<= (minibuffer-depth) 1)
              (setq gc-cons-threshold my/gc-cons-threshold-normal))))

;; Increase subprocess I/O buffer (default is 4 KB-64 KB); speeds up git, find, grep, vdiff, LSP
(setq read-process-output-max (* 1024 1024))

;; Only check Git in VC (avoid probing CVS, SVN, RCS, Hg, Bzr on every file open)
(setq vc-handled-backends '(Git))

;; Speed up long-line rendering and protect against minified files (e.g., JS/JSON)
(setq-default bidi-display-reordering 'left-to-right
              bidi-paragraph-direction 'left-to-right)
(setq bidi-inhibit-bpa t
      redisplay-skip-fontification-on-input t)
(when (fboundp 'global-so-long-mode)
  (global-so-long-mode 1))

;; GUI responsiveness: keep font caches across GC and avoid implied frame resizes
(setq inhibit-compacting-font-caches t
      frame-inhibit-implied-resize t)

;; Keep background native-compilation warnings from popping up windows (Emacs 29/30+)
(when (boundp 'native-comp-async-report-warnings-errors)
  (setq native-comp-async-report-warnings-errors 'silent))

;;; ----------------------------------------------------------------------------
;;; 1. Core Behavior & CUA Mode (Ctrl+C / Ctrl+X / Ctrl+V / Ctrl+Z)
;;; ----------------------------------------------------------------------------

;; Enable CUA mode: Copy/Cut/Paste/Undo like in Eclipse.
;; When NO region is active, standard Emacs prefixes (C-x, C-c) still work.
(cua-mode 1)
(setq cua-auto-tabify-rectangles nil
      cua-keep-region-after-copy t)

;; Overwrite active selection when typing
(delete-selection-mode 1)

;; Prevent accidental suspension of Emacs in terminal (Ctrl+Z / Ctrl+X Ctrl+Z)
(keymap-global-unset "C-x C-z")

;; Skip startup screen, short y/n prompts, silence bell
(setq inhibit-startup-screen t
      use-short-answers t
      ring-bell-function 'ignore)

;; Store Emacs Customize settings in a separate file inside ~/.emacs.d
(setq custom-file (expand-file-name "custom.el" user-emacs-directory))
(when (file-exists-p custom-file)
  (load custom-file nil 'nomessage))

;; Keep backup and auto-save files out of project directories
(let ((backup-dir (expand-file-name "backups/" user-emacs-directory)))
  (make-directory backup-dir t)
  (setq make-backup-files nil
        backup-directory-alist `(("." . ,backup-dir))
        auto-save-file-name-transforms `((".*" ,backup-dir t))
        create-lockfiles nil))

;; Automatically reload files when changed externally (e.g., by git or CLI tools)
(global-auto-revert-mode 1)
(setq global-auto-revert-non-file-buffers t)

;; Remember recently opened files (persisted across restarts) and cursor positions
(setq recentf-max-saved-items 200
      recentf-max-menu-items 50)
(recentf-mode 1)
(save-place-mode 1)

;;; ----------------------------------------------------------------------------
;;; 2. Platform Tweaks: macOS GUI vs. Terminal (-nw)
;;; ----------------------------------------------------------------------------

;; macOS: Left Option = Meta (Alt), Right Option kept as macOS default so
;; international layouts can still type @, [, ], {, }, \, |, ~.
;; Covers both GNU Emacs NS port (ns-*) and emacs-mac port (mac-*).
(when (eq system-type 'darwin)
  (setq ns-option-modifier 'meta
        ns-right-option-modifier 'none
        mac-option-modifier 'meta
        mac-right-option-modifier 'none)
  ;; GUI Emacs on macOS often does not inherit the shell PATH (e.g., Homebrew)
  (dolist (dir '("/opt/homebrew/bin"
                 "/opt/homebrew/sbin"
                 "/usr/local/bin"
                 "~/.local/bin"))
    (let ((expanded (expand-file-name dir)))
      (when (file-directory-p expanded)
        (add-to-list 'exec-path expanded)
        (unless (member expanded (split-string (or (getenv "PATH") "") path-separator t))
          (setenv "PATH" (concat expanded path-separator (or (getenv "PATH") ""))))))))

(when (fboundp 'tool-bar-mode)
  (tool-bar-mode -1))

;; GUI optimizations (macOS / Linux desktop)
(when (display-graphic-p)
  (add-to-list 'default-frame-alist '(fullscreen . maximized))
  (when (fboundp 'pixel-scroll-precision-mode)
    (pixel-scroll-precision-mode 1)))

;; Terminal optimizations (-nw): mouse clicks, wheel/touchpad, clipboard, borders
(unless (display-graphic-p)
  (xterm-mouse-mode 1)
  (mouse-wheel-mode 1))

;; OSC 52: Copying in terminal Emacs (Ctrl+C / Ctrl+X) also copies to the
;; host system clipboard (paste into terminal via Ctrl+Shift+V).
(defun my/osc52-copy (text)
  "Copy TEXT to the system clipboard using an OSC 52 escape sequence."
  (when (and (not (display-graphic-p))
             (not noninteractive)
             text
             (> (length text) 0))
    (let ((b64 (base64-encode-string (encode-coding-string text 'utf-8) t)))
      (send-string-to-terminal (concat "\e]52;c;" b64 "\a")))))

(unless (display-graphic-p)
  (setq interprogram-cut-function #'my/osc52-copy)
  ;; Clean thin Unicode vertical divider between split windows in terminal
  (unless standard-display-table
    (setq standard-display-table (make-display-table)))
  (set-display-table-slot standard-display-table 'vertical-border (make-glyph-code ?│)))

;;; ----------------------------------------------------------------------------
;;; 3. Smooth Scrolling (no jarring half-screen jumps)
;;; ----------------------------------------------------------------------------

;; Never recenter abruptly when the cursor moves past the viewport edge
(setq scroll-conservatively 101
      scroll-step 1
      scroll-margin 3
      scroll-preserve-screen-position t
      auto-window-vscroll nil
      fast-but-imprecise-scrolling t
      hscroll-step 1
      hscroll-margin 3)

(defcustom my/macos-trackpad-scroll-factor 0.4
  "Scale macOS precision scrolling; 1.0 is native speed, 0.4 is slower."
  :type 'float
  :group 'mouse)

(defvar my/macos-scroll-remainder 0.0
  "Fractional vertical pixels carried between precision-scroll events.")

(defun my/macos-scale-scroll-event (arguments)
  "Return ARGUMENTS with the vertical pixel delta scaled on macOS."
  (let* ((event (car arguments))
         (delta (nth 4 event)))
    (if (and (eq system-type 'darwin)
             (display-graphic-p)
             (consp delta)
             (numberp (cdr delta)))
        (let* ((scaled-event (copy-sequence event))
               (scaled-delta (+ my/macos-scroll-remainder
                                (* my/macos-trackpad-scroll-factor (cdr delta))))
               (pixel-delta (round scaled-delta)))
          (setq my/macos-scroll-remainder (- scaled-delta pixel-delta))
          (setf (nth 4 scaled-event)
                (cons (car delta)
                      pixel-delta))
          (cons scaled-event (cdr arguments)))
      arguments)))

(when (eq system-type 'darwin)
  (setq mouse-wheel-scroll-amount '(1 ((shift) . 1))
        mouse-wheel-progressive-speed nil)
  (with-eval-after-load 'pixel-scroll
    (advice-add 'pixel-scroll-precision :filter-args
                #'my/macos-scale-scroll-event)))

;; Calm touchpad / mouse wheel scrolling in terminal (3 lines per step, no acceleration)
(unless (display-graphic-p)
  (setq mouse-wheel-scroll-amount '(3 ((shift) . 1))
        mouse-wheel-progressive-speed nil
        mouse-wheel-follow-mouse t))

;;; ----------------------------------------------------------------------------
;;; 4. Eclipse-style Appearance & Editor Comfort
;;; ----------------------------------------------------------------------------

(defun my/apply-theme ()
  "Load `doom-one-light' in both GUI and terminal Emacs.
Falls back to built-in `modus-operandi-tinted' (or `modus-operandi'
on Emacs 29) if `doom-one-light' is not installed yet."
  (let* ((available (custom-available-themes))
         (target (cond ((memq 'doom-one-light available) 'doom-one-light)
                       ((memq 'modus-operandi-tinted available)
                        'modus-operandi-tinted)
                       (t 'modus-operandi))))
    (unless (equal custom-enabled-themes (list target))
      (mapc #'disable-theme custom-enabled-themes)
      (load-theme target t))))

(my/apply-theme)

(when (and (eq system-type 'darwin) (display-graphic-p))
  (set-face-attribute 'default nil :font "JetBrains Mono Medium" :height 120))

;; Menu bar (F10, mouse, or macOS menu bar) & clickable file tabs on top
(menu-bar-mode 1)
(when (fboundp 'global-tab-line-mode)
  (global-tab-line-mode 1))

;; Disable cursor blinking (saves idle full-frame repaints, especially on PGTK/Wayland)
(when (fboundp 'blink-cursor-mode)
  (blink-cursor-mode -1))

;; Line numbers & current-line highlight
(global-display-line-numbers-mode 1)
(global-hl-line-mode 1)
(line-number-mode 1)
(column-number-mode 1)

;; Hide current-line highlight and dim the current line number during
;; mouse/trackpad scrolling, keeping both hidden until the next non-scroll
;; interaction (click, keypress, or window switch) to prevent edge-line
;; distraction as Emacs keeps point inside the visible window.
(defconst my/scroll-highlight-commands
  '(mwheel-scroll
    pixel-scroll-precision
    pixel-scroll-start-momentum
    pixel-scroll-interpolate-up
    pixel-scroll-interpolate-down
    scroll-bar-toolkit-scroll
    scroll-bar-drag
    mac-mwheel-scroll)
  "Commands that should keep line-highlight suppression active while scrolling.")

(defvar my/scroll-hl-line-suppressed nil
  "Non-nil while `hl-line' and current line-number highlight are suppressed.")

(defvar my/scroll-dimmed-line-number-buffers nil
  "Buffers where `line-number-current-line' is temporarily remapped to `line-number'.")

(defun my/scroll-hl-line-allow-p (&rest _args)
  "Allow `hl-line' to draw only when not suppressed after scrolling."
  (not my/scroll-hl-line-suppressed))

(defun my/scroll-dim-line-number-in-buffer (buf)
  "Remap `line-number-current-line' to `line-number' in BUF while scrolling."
  (when (and (buffer-live-p buf)
             (not (memq buf my/scroll-dimmed-line-number-buffers)))
    (with-current-buffer buf
      (when (bound-and-true-p display-line-numbers-mode)
        (face-remap-set-base 'line-number-current-line 'line-number)
        (push buf my/scroll-dimmed-line-number-buffers)))))

(defun my/scroll-restore-highlights (&rest _args)
  "Re-enable `hl-line' and `line-number-current-line' after scrolling."
  (when (or my/scroll-hl-line-suppressed
            my/scroll-dimmed-line-number-buffers)
    (setq my/scroll-hl-line-suppressed nil)
    (dolist (buf my/scroll-dimmed-line-number-buffers)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (face-remap-reset-base 'line-number-current-line))))
    (setq my/scroll-dimmed-line-number-buffers nil)
    (when (and (bound-and-true-p global-hl-line-mode)
               (fboundp 'global-hl-line-highlight))
      (global-hl-line-highlight))
    (when (and (bound-and-true-p hl-line-mode)
               (fboundp 'hl-line-highlight))
      (hl-line-highlight))))

(defun my/scroll-hide-highlights (&rest args)
  "Hide `hl-line' and current line-number highlight until the next interaction."
  (setq my/scroll-hl-line-suppressed t)
  (when (fboundp 'global-hl-line-unhighlight-all)
    (global-hl-line-unhighlight-all))
  (when (fboundp 'global-hl-line-unhighlight)
    (global-hl-line-unhighlight))
  (when (fboundp 'hl-line-unhighlight)
    (hl-line-unhighlight))
  (my/scroll-dim-line-number-in-buffer (current-buffer))
  (let* ((event (car args))
         (win (and (consp event)
                   (fboundp 'mwheel-event-window)
                   (ignore-errors (mwheel-event-window event)))))
    (when (window-live-p win)
      (my/scroll-dim-line-number-in-buffer (window-buffer win)))))

(defun my/scroll-maybe-restore-highlights (&rest _args)
  "Restore line highlights immediately when any non-scroll command runs."
  (when (and (or my/scroll-hl-line-suppressed
                 my/scroll-dimmed-line-number-buffers)
             (not (memq this-command my/scroll-highlight-commands)))
    (my/scroll-restore-highlights)))

(with-eval-after-load 'hl-line
  (advice-add 'global-hl-line-highlight :before-while #'my/scroll-hl-line-allow-p)
  (advice-add 'hl-line-highlight :before-while #'my/scroll-hl-line-allow-p))

(with-eval-after-load 'mwheel
  (advice-add 'mwheel-scroll :before #'my/scroll-hide-highlights))

(with-eval-after-load 'pixel-scroll
  (advice-add 'pixel-scroll-precision :before #'my/scroll-hide-highlights)
  (advice-add 'pixel-scroll-start-momentum :before #'my/scroll-hide-highlights))

(add-hook 'pre-command-hook #'my/scroll-maybe-restore-highlights)
(add-hook 'window-selection-change-functions #'my/scroll-maybe-restore-highlights)

;; Highlight matching parentheses and auto-close pairs
(show-paren-mode 1)
(electric-pair-mode 1)

;; Indentation: 4 spaces instead of tabs (Eclipse default)
(setq-default indent-tabs-mode nil
              tab-width 4)

;; Disable soft line wrapping (scroll horizontally on long lines)
(setq-default truncate-lines t)
(setq truncate-partial-width-windows nil)

;; Syntax highlighting for .mjs and .cjs (ES/CommonJS modules)
(add-to-list 'auto-mode-alist '("\\.[mc]js\\'" . js-mode))

;; Vertical live-filtering completion for commands, buffers, and files
(fido-vertical-mode 1)
(setq completion-ignore-case t
      read-file-name-completion-ignore-case t
      read-buffer-completion-ignore-case t)

;; Show available follow-up keybindings automatically (built into Emacs 30+)
(when (fboundp 'which-key-mode)
  (which-key-mode 1))

;;; ----------------------------------------------------------------------------
;;; 5. Helper Functions for Eclipse Workflows & Terminal
;;; ----------------------------------------------------------------------------

(defun my/file-at-point ()
  "Return the existing file at point, using vterm's directory when applicable."
  (require 'ffap)
  (let* ((default-directory
          (if (derived-mode-p 'vterm-mode)
              (or (and (bound-and-true-p vterm-copy-mode)
                       (fboundp 'vterm--get-pwd)
                       (ignore-errors (vterm--get-pwd)))
                  (my/vterm-working-directory))
            default-directory))
         (file (ffap-file-at-point)))
    (when file
      (expand-file-name file))))

(defun my/find-file-at-point ()
  "Open the existing file named at point."
  (interactive)
  (let ((file (my/file-at-point)))
    (unless file
      (user-error "No existing file at point"))
    (find-file file)))

(defun my/http-url-at-point ()
  "Return the HTTP or HTTPS URL at point, or nil if none is present."
  (require 'thingatpt)
  (let ((url (thing-at-point 'url t))
        (case-fold-search t))
    (when (and url (string-match-p "\\`https?://" url))
      url)))

(defun my/open-file-or-definition ()
  "Open the HTTP(S) URL or existing file at point, or go to definition."
  (interactive)
  (let ((url (my/http-url-at-point)))
    (if url
        (browse-url url)
      (let ((file (my/file-at-point)))
        (if file
            (find-file file)
          (call-interactively #'xref-find-definitions))))))

(defun my/eclipse-delete-line ()
  "Delete the entire current line (like Ctrl+D in Eclipse)."
  (interactive)
  (delete-region (line-beginning-position)
                 (min (point-max) (1+ (line-end-position)))))

(defun my/move-line-up ()
  "Move the current line up by one line (like Alt+Up in Eclipse)."
  (interactive)
  (when (> (line-number-at-pos) 1)
    (let ((col (current-column)))
      (transpose-lines 1)
      (forward-line -2)
      (move-to-column col))))

(defun my/move-line-down ()
  "Move the current line down by one line (like Alt+Down in Eclipse)."
  (interactive)
  (let ((col (current-column))
        (orig (point)))
    (if (and (zerop (forward-line 1)) (not (eobp)))
        (progn
          (transpose-lines 1)
          (forward-line -1)
          (move-to-column col))
      (goto-char orig))))

(defun my/duplicate-line ()
  "Duplicate the current line below (Eclipse Duplicate Line)."
  (interactive)
  (let ((col (current-column))
        (line (buffer-substring (line-beginning-position) (line-end-position))))
    (end-of-line)
    (newline)
    (insert line)
    (move-to-column col)))

(defun my/eclipse-format-buffer ()
  "Indent the entire buffer cleanly (Eclipse Format)."
  (interactive)
  (save-excursion
    (indent-region (point-min) (point-max)))
  (message "Buffer formatted."))

(defvar my/open-resource-max-files 8000
  "Maximum number of files Alt+o collects outside of Git projects.")

(defvar my/open-resource-ignored-dirs
  '(".git" "node_modules" ".cache" ".local" ".npm" ".yarn" ".pnpm-store"
    ".cargo" ".rustup" ".venv" "venv" "dist" "build" "target" "out"
    "__pycache__" ".next" ".nuxt" ".gemini" ".config" ".mozilla" ".nvm"
    ".gradle" ".m2" "elpa" "backups" "coverage" "vendor" "Library")
  "Directory names skipped by Alt+o during recursive file search for speed.")

(defun my/find-files-recursive (dir max-depth max-files)
  "Find files under DIR up to MAX-DEPTH and MAX-FILES, pruning ignored dirs.
Returns (FILES . TRUNCATED-P)."
  (let* ((default-directory (file-name-as-directory (expand-file-name dir)))
         (prune-args
          (let ((acc '()))
            (dolist (d my/open-resource-ignored-dirs)
              (when acc (push "-o" acc))
              (push "-name" acc)
              (push d acc))
            (nreverse acc)))
         (args (append (list "." "-maxdepth" (number-to-string max-depth)
                             "(" "-type" "d" "(")
                       prune-args
                       (list ")" "-prune" ")" "-o" "-type" "f" "-print")))
         (files '())
         (count 0)
         (truncated nil))
    (with-temp-buffer
      (apply #'call-process "find" nil '(t nil) nil args)
      (goto-char (point-min))
      (while (and (not (eobp)) (< count max-files))
        (let ((line (buffer-substring-no-properties
                     (line-beginning-position)
                     (line-end-position))))
          (when (string-prefix-p "./" line)
            (setq line (substring line 2)))
          (when (> (length line) 0)
            (push line files)
            (setq count (1+ count))))
        (forward-line 1))
      (when (not (eobp))
        (setq truncated t)))
    (cons (nreverse files) truncated)))

(defun my/eclipse-open-resource (&optional choose-dir)
  "Quick recursive file finder (Alt+o, like Eclipse Open Resource).
Inside a Git project, delegates to `project-find-file'.
Outside a project (e.g., ~ or ~/git), recursively searches subdirectories
with depth and count limits. Pass prefix arg C-u Alt+o to pick the root dir."
  (interactive "P")
  (if (and (not choose-dir)
           (fboundp 'project-current)
           (project-current))
      (call-interactively #'project-find-file)
    (let* ((dir (if choose-dir
                    (read-directory-name "Search directory: " default-directory nil t)
                  default-directory))
           (expanded (directory-file-name (expand-file-name dir)))
           (home (directory-file-name (expand-file-name "~")))
           (max-depth (if (string= expanded home) 4 5))
           (res (my/find-files-recursive dir max-depth my/open-resource-max-files))
           (files (car res))
           (truncated (cdr res))
           (short-dir (abbreviate-file-name (file-name-as-directory dir)))
           (prompt (if truncated
                       (format "File in %s (first %d): " short-dir my/open-resource-max-files)
                     (format "File in %s (%d): " short-dir (length files)))))
      (if (null files)
          (call-interactively #'find-file)
        (let ((choice (completing-read prompt files nil t)))
          (find-file (expand-file-name choice dir)))))))

(defun my/default-shell ()
  "Return the system's default shell (e.g., /bin/zsh on macOS, /bin/bash on Linux)."
  (or (let ((sh (getenv "SHELL")))
        (and sh (file-executable-p sh) sh))
      (and (file-executable-p "/bin/zsh") "/bin/zsh")
      "/bin/bash"))

(declare-function vterm "vterm" (&optional arg))

(defun my/open-terminal (&optional arg)
  "Start a new `vterm' (`emacs-libvterm') buffer using the system default shell.
Always creates an additional `vterm' buffer when one is already open, unless
a numeric or string prefix ARG is passed directly to `vterm'."
  (interactive "P")
  (when (and my/auto-install-packages
             (not (or (fboundp 'vterm) (locate-library "vterm"))))
    (my/ensure-packages))
  (unless (or (fboundp 'vterm) (locate-library "vterm"))
    (user-error
     "Package `vterm' is not installed (Linux/ChromeOS: `sudo apt install elpa-vterm'; macOS: `brew install cmake libvterm' then M-x my/ensure-packages)"))
  (condition-case err
      (progn
        (require 'vterm)
        (vterm (or arg t)))
    (error
     (user-error
      "Failed to start `vterm': %s (Linux/ChromeOS: `sudo apt install elpa-vterm'; macOS: `brew install cmake libvterm')"
      (error-message-string err)))))

(defun my/search-lines-in-buffer ()
  "Live-filter all non-empty lines in the current buffer and jump to selection."
  (interactive)
  (let ((lines '())
        (line-num 1))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((text (buffer-substring-no-properties
                     (line-beginning-position)
                     (line-end-position))))
          (when (string-match-p "\\S-" text)
            (push (cons (format "%4d: %s" line-num text) line-num) lines)))
        (setq line-num (1+ line-num))
        (forward-line 1)))
    (setq lines (nreverse lines))
    (if (null lines)
        (message "Buffer contains no searchable lines.")
      (let* ((table (lambda (string pred action)
                      (if (eq action 'metadata)
                          '(metadata (display-sort-function . identity)
                                     (cycle-sort-function . identity))
                        (complete-with-action action lines string pred))))
             (choice (completing-read "Search line: " table nil t))
             (target (cdr (assoc choice lines))))
        (when target
          (push-mark)
          (goto-char (point-min))
          (forward-line (1- target))
          (recenter))))))

(defvar my/edit-history nil
  "List of markers recording recent edit locations (most recent first).")

(defvar my/edit-history-max 50
  "Maximum number of recorded edit locations.")

(defvar my/edit-history-index 0
  "Current index when stepping backward through edit history with Ctrl+q.")

(defun my/record-edit-location (_beg _end _len)
  "Record the current cursor location after an edit (across buffers)."
  (when (and (not (minibufferp))
             (eq (current-buffer) (window-buffer (selected-window)))
             (not (derived-mode-p 'vterm-mode 'comint-mode 'dired-mode 'special-mode))
             (or buffer-file-name
                 (not (string-match-p "^[ *]" (buffer-name)))))
    (setq my/edit-history
          (cl-remove-if-not #'marker-buffer my/edit-history))
    (let ((head (car my/edit-history)))
      (if (and head
               (eq (marker-buffer head) (current-buffer))
               (< (abs (- (point) (marker-position head))) 120))
          (set-marker head (point))
        (push (copy-marker (point)) my/edit-history)
        (when (> (length my/edit-history) my/edit-history-max)
          (let ((tail (nthcdr my/edit-history-max my/edit-history)))
            (dolist (m tail) (set-marker m nil))
            (setcdr (nthcdr (1- my/edit-history-max) my/edit-history) nil)))))))

(add-hook 'after-change-functions #'my/record-edit-location)

(defun my/goto-last-edit-location ()
  "Jump to the last edit location across buffers (like Ctrl+Q in Eclipse).
Repeating the command consecutively cycles through older edit locations."
  (interactive)
  (setq my/edit-history
        (cl-remove-if-not #'marker-buffer my/edit-history))
  (if (null my/edit-history)
      (message "No edit location recorded yet.")
    (let ((count (length my/edit-history)))
      (if (eq last-command 'my/goto-last-edit-location)
          (setq my/edit-history-index (mod (1+ my/edit-history-index) count))
        (let ((first (car my/edit-history)))
          (if (and (> count 1)
                   (eq (marker-buffer first) (current-buffer))
                   (< (abs (- (point) (marker-position first))) 40))
              (setq my/edit-history-index 1)
            (setq my/edit-history-index 0))))
      (let* ((target (nth my/edit-history-index my/edit-history))
             (buf (marker-buffer target))
             (pos (marker-position target)))
        (switch-to-buffer buf)
        (goto-char pos)
        (recenter)
        (message "Last edit %d/%d: %s (line %d)"
                 (1+ my/edit-history-index)
                 count
                 (buffer-name buf)
                 (line-number-at-pos))))))

(defun my/switch-buffer-primary-p (buf)
  "Return non-nil if BUF should appear ahead of recent files in `my/switch-buffer-or-recent'."
  (let ((name (buffer-name buf)))
    (or (buffer-file-name buf)
        (not (string-prefix-p "*" name))
        (with-current-buffer buf
          (derived-mode-p 'dired-mode
                          'vterm-mode
                          'my/agent-output-mode
                          'my/git-commit-view-mode
                          'grep-mode
                          'compilation-mode)))))

(defun my/switch-buffer-or-recent ()
  "Switch to an open buffer or reopen a recently visited file (Ctrl+e).
Shows active open file/tool buffers first (MRU order), then previously opened
files from `recentf-list' (so fresh Emacs startups immediately show your recent
files), and passive `*...*' system buffers last."
  (interactive)
  (let ((current (current-buffer))
        (open-files (make-hash-table :test 'equal))
        (open-entries '())
        (system-entries '())
        (recent-entries '()))
    ;; Collect currently open buffers in MRU order
    (dolist (buf (buffer-list))
      (let ((name (buffer-name buf))
            (file (buffer-file-name buf)))
        (when file
          (puthash (or (ignore-errors (file-truename file))
                       (expand-file-name file))
                   t open-files))
        (unless (or (eq buf current)
                    (string-prefix-p " " name))
          (let* ((dir (when file
                        (abbreviate-file-name (file-name-directory file))))
                 (label (if dir
                            (format "[open]    %s  (%s)" name dir)
                          (format "[open]    %s" name)))
                 (entry (cons label (cons 'buffer buf))))
            (if (my/switch-buffer-primary-p buf)
                (push entry open-entries)
              (push entry system-entries))))))
    ;; Collect recent files not currently open
    (when (bound-and-true-p recentf-list)
      (dolist (file recentf-list)
        (let* ((remote (file-remote-p file))
               (canonical (if remote
                              file
                            (or (ignore-errors (file-truename file))
                                (expand-file-name file)))))
          (when (and (not (gethash canonical open-files))
                     (or remote (file-exists-p file)))
            (puthash canonical t open-files)
            (let* ((base (file-name-nondirectory (directory-file-name file)))
                   (dir (abbreviate-file-name (or (file-name-directory file) "")))
                   (label (format "[recent]  %s  (%s)" base dir)))
              (push (cons label (cons 'file file)) recent-entries))))))
    (let ((candidates (append (nreverse open-entries)
                              (nreverse recent-entries)
                              (nreverse system-entries))))
      (if (null candidates)
          (call-interactively #'find-file)
        (let* ((table (lambda (string pred action)
                        (if (eq action 'metadata)
                            '(metadata (display-sort-function . identity)
                                       (cycle-sort-function . identity))
                          (complete-with-action action candidates string pred))))
               (choice (completing-read "Switch buffer or recent file: " table nil t))
               (target (cdr (assoc choice candidates))))
          (pcase (car target)
            ('buffer (switch-to-buffer (cdr target)))
            ('file   (find-file (cdr target)))))))))

(defun my/toggle-file-explorer ()
  "Toggle a left-side file explorer sidebar (similar to Eclipse Project Explorer)."
  (interactive)
  (let* ((dir default-directory)
         (win (cl-find-if
               (lambda (w) (window-parameter w 'my-explorer-window))
               (window-list))))
    (if win
        (delete-window win)
      (let* ((buf (dired-noselect dir))
             (new-win (display-buffer-in-side-window
                       buf '((side . left)
                             (slot . 0)
                             (window-width . 30)))))
        (set-window-parameter new-win 'my-explorer-window t)
        (with-current-buffer buf
          (dired-hide-details-mode 1))
        (select-window new-win)))))

;;; ----------------------------------------------------------------------------
;;; 6. Embedded Terminal Optimizations (vterm / libvterm)
;;; ----------------------------------------------------------------------------

;; Compile the C dynamic module automatically on platforms without a prebuilt
;; system package (e.g., macOS via MELPA); must be set before loading `vterm'.
(setq vterm-always-compile-module t
      vterm-max-scrollback 10000
      ;; Minimum interval (seconds) between coalesced redraws during bursts.
      ;; `my/vterm-invalidate-around' redraws inline on the leading edge so
      ;; 10 Hz TUI animations do not trigger a second timer redisplay cycle.
      vterm-timer-delay 0.05
      vterm-shell (my/default-shell))

;; Exclude `vterm-mode' from `global-font-lock-mode' so `jit-lock-mode',
;; `jit-lock-after-change', and `jit-lock-force-redisplay' are never enabled
;; in terminal buffers (vterm supplies explicit `font-lock-face' properties,
;; which we keep active via buffer-local `char-property-alias-alist').
(cond
 ((eq font-lock-global-modes t)
  (setq font-lock-global-modes '(not vterm-mode)))
 ((and (consp font-lock-global-modes)
       (eq (car font-lock-global-modes) 'not)
       (not (memq 'vterm-mode font-lock-global-modes)))
  (setq font-lock-global-modes
        (append font-lock-global-modes '(vterm-mode)))))

(defcustom my/vterm-readable-colors t
  "Darken low-contrast terminal text on light backgrounds (GUI and terminal).
Default colors and the background follow the editor theme.  This also
handles explicit 256-color and true-color text; dark backgrounds and
inverse-video cells are left unchanged."
  :type 'boolean
  :group 'vterm)

(defconst my/srgb-to-linear
  (let ((vec (make-vector 256 0.0)))
    (dotimes (i 256)
      (let ((c (/ i 255.0)))
        (aset vec i (if (<= c 0.04045)
                        (/ c 12.92)
                      (expt (/ (+ c 0.055) 1.055) 2.4)))))
    vec)
  "Precomputed sRGB byte (0..255) to linear luminance component lookup table.")

(defvar vterm-timer-delay)
(defvar vterm--redraw-timer)
(defvar vterm--redraw-immididately)

(defvar-local my/vterm-bg-cache-hex nil)
(defvar-local my/vterm-bg-cache-lum nil)
(defvar-local my/vterm-fg-cache nil)
(defvar-local my/vterm-color-cache nil)
(defvar-local my/vterm-pending-redraw nil)
(defvar-local my/vterm-last-redraw-time 0.0)

(defun my/hex-byte (str idx)
  "Parse two ASCII hex digits at IDX in STR into an integer 0..255."
  (let ((hi (aref str idx))
        (lo (aref str (1+ idx))))
    (+ (ash (cond ((<= hi ?9) (- hi ?0))
                  ((<= hi ?F) (- hi 55))
                  (t (- hi 87)))
            4)
       (cond ((<= lo ?9) (- lo ?0))
             ((<= lo ?F) (- lo 55))
             (t (- lo 87))))))

(defun my/vterm-parse-rgb255 (color)
  "Parse COLOR into a list `(R G B)' of 0..255 integers, or nil."
  (if (and (stringp color) (= (length color) 7) (= (aref color 0) ?#))
      (list (my/hex-byte color 1)
            (my/hex-byte color 3)
            (my/hex-byte color 5))
    (when (stringp color)
      (require 'color)
      (let ((rgb (color-name-to-rgb color)))
        (when rgb
          (list (round (* 255.0 (nth 0 rgb)))
                (round (* 255.0 (nth 1 rgb)))
                (round (* 255.0 (nth 2 rgb)))))))))

(defun my/vterm-luminance-255 (r g b)
  "Return WCAG relative luminance for 0..255 sRGB integers R, G, B."
  (+ (* 0.2126 (aref my/srgb-to-linear r))
     (* 0.7152 (aref my/srgb-to-linear g))
     (* 0.0722 (aref my/srgb-to-linear b))))

(defun my/vterm-darken-fg (fg bg-lum)
  "Return darkened `#rrggbb' for FG on light BG-LUM, or nil if already readable."
  (let ((rgb (my/vterm-parse-rgb255 fg)))
    (when rgb
      (let* ((r (nth 0 rgb))
             (g (nth 1 rgb))
             (b (nth 2 rgb))
             (lum (my/vterm-luminance-255 r g b))
             (max-lum (- (/ (+ bg-lum 0.05) 4.5) 0.05)))
        (when (and (> max-lum 0.0) (> lum max-lum))
          ;; Estimate gamma-adjusted scale directly, then refine in 0..2 steps.
          (let* ((scale (expt (/ max-lum (max lum 0.0001)) 0.45))
                 (nr (min 255 (max 0 (floor (* r scale)))))
                 (ng (min 255 (max 0 (floor (* g scale)))))
                 (nb (min 255 (max 0 (floor (* b scale))))))
            (while (and (> (my/vterm-luminance-255 nr ng nb) max-lum)
                        (> (+ nr ng nb) 0))
              (setq nr (floor (* nr 0.9))
                    ng (floor (* ng 0.9))
                    nb (floor (* nb 0.9))))
            (format "#%02x%02x%02x" nr ng nb)))))))

(defun my/vterm-refresh-bg-cache (&optional frame)
  "Refresh cached light-background state once per redraw for FRAME."
  (if (not my/vterm-readable-colors)
      (setq my/vterm-bg-cache-hex nil
            my/vterm-bg-cache-lum nil)
    (let ((bg (face-background 'default frame t)))
      (unless (equal bg my/vterm-bg-cache-hex)
        (setq my/vterm-bg-cache-hex bg)
        (let* ((rgb (and (stringp bg) (my/vterm-parse-rgb255 bg)))
               (lum (and rgb (my/vterm-luminance-255 (nth 0 rgb) (nth 1 rgb) (nth 2 rgb)))))
          (setq my/vterm-bg-cache-lum (and lum (> lum 0.5) lum)))
        (when my/vterm-fg-cache
          (clrhash my/vterm-fg-cache))))))

(defun my/vterm-readable-content (content)
  "Adjust low-contrast foreground faces in vterm's inserted CONTENT."
  (if (not my/vterm-bg-cache-lum)
      content
    (let ((bg-hex my/vterm-bg-cache-hex)
          (bg-lum my/vterm-bg-cache-lum)
          (fg-cache (or my/vterm-fg-cache
                        (setq my/vterm-fg-cache (make-hash-table :test #'equal)))))
      (dolist (text content)
        (when (stringp text)
          (let ((len (length text))
                (pos 0))
            (while (< pos len)
              (let* ((end (next-single-property-change pos 'font-lock-face text len))
                     (face (get-text-property pos 'font-lock-face text)))
                (when (consp face)
                  (let ((fg (plist-get face :foreground)))
                    (when (and (stringp fg)
                               (not (string= fg "unspecified-fg"))
                               (not (plist-get face :inverse-video)))
                      (let* ((bg (plist-get face :background))
                             (default-bg-p (or (null bg)
                                               (string= bg "unspecified-bg")
                                               (string= bg bg-hex)))
                             (dark
                              (if default-bg-p
                                  (let ((cached (gethash fg fg-cache :miss)))
                                    (if (not (eq cached :miss))
                                        cached
                                      (when (> (hash-table-count fg-cache) 4096)
                                        (clrhash fg-cache))
                                      (puthash fg (my/vterm-darken-fg fg bg-lum) fg-cache)))
                                (let* ((cc (or my/vterm-color-cache
                                               (setq my/vterm-color-cache
                                                     (make-hash-table :test #'equal))))
                                       (key (cons fg bg))
                                       (cached (gethash key cc :miss)))
                                  (if (not (eq cached :miss))
                                      cached
                                    (when (> (hash-table-count cc) 2048)
                                      (clrhash cc))
                                    (let* ((brgb (my/vterm-parse-rgb255 bg))
                                           (blum (and brgb (my/vterm-luminance-255
                                                            (nth 0 brgb) (nth 1 brgb) (nth 2 brgb)))))
                                      (puthash key
                                               (and blum (> blum 0.5)
                                                    (my/vterm-darken-fg fg blum))
                                               cc)))))))
                        (when dark
                          (put-text-property pos end 'font-lock-face
                                             (plist-put (copy-sequence face) :foreground dark)
                                             text))))))
                (setq pos end))))))
      content)))

(defun my/vterm-invalidate-around (_orig-fn)
  "Coalesce `vterm' redraws with leading-edge inline updates and hidden-buffer skipping.
When a visible `vterm' buffer has not redrawn within `vterm-timer-delay',
redraw inline inside `vterm--filter' instead of arming a separate timer.
This eliminates a redundant redisplay cycle per TUI animation tick while
still batching high-rate output bursts with a single trailing timer."
  (let ((windows (get-buffer-window-list (current-buffer) nil t)))
    (if (or (bound-and-true-p vterm-copy-mode) (null windows))
        (progn
          (when (timerp vterm--redraw-timer)
            (cancel-timer vterm--redraw-timer))
          (setq vterm--redraw-timer nil
                my/vterm-pending-redraw t))
      (let* ((now (float-time))
             (delay vterm-timer-delay)
             (elapsed (- now my/vterm-last-redraw-time)))
        (if (or vterm--redraw-immididately
                (null delay)
                (>= elapsed delay))
            (progn
              (when (timerp vterm--redraw-timer)
                (cancel-timer vterm--redraw-timer)
                (setq vterm--redraw-timer nil))
              (setq vterm--redraw-immididately nil
                    my/vterm-last-redraw-time now)
              (vterm--delayed-redraw (current-buffer)))
          (unless vterm--redraw-timer
            (setq vterm--redraw-timer
                  (run-with-timer (max 0.01 (- delay elapsed)) nil
                                  #'vterm--delayed-redraw (current-buffer)))))))))

(defun my/vterm-delayed-redraw-around (orig-fn buffer)
  "Defer redraws while copying or hidden; refresh light-bg cache before drawing."
  (when (buffer-live-p buffer)
    (let ((windows (get-buffer-window-list buffer nil t)))
      (with-current-buffer buffer
        (if (or (bound-and-true-p vterm-copy-mode) (null windows))
            (progn
              (when (timerp vterm--redraw-timer)
                (cancel-timer vterm--redraw-timer))
              (setq vterm--redraw-timer nil
                    my/vterm-pending-redraw t))
          (setq my/vterm-pending-redraw nil
                my/vterm-last-redraw-time (float-time))
          (my/vterm-refresh-bg-cache (window-frame (car windows)))
          (funcall orig-fn buffer))))))

(defun my/vterm-flush-visible-redraws (&optional frame)
  "Immediately redraw any newly visible `vterm' buffers that deferred redraws."
  (when (fboundp 'vterm--delayed-redraw)
    (dolist (win (window-list frame 'no-minibuf))
      (let ((buf (window-buffer win)))
        (when (and (buffer-live-p buf)
                   (buffer-local-value 'my/vterm-pending-redraw buf))
          (vterm--delayed-redraw buf))))))

(defun my/vterm-flush-before-copy-mode (&rest _args)
  "Flush pending output and cancel redraw timers before entering copy mode.
Do not redraw when leaving copy mode: its text and point must stay frozen
until vterm has restored its live terminal state."
  (unless (bound-and-true-p vterm-copy-mode)
    (when (timerp vterm--redraw-timer)
      (cancel-timer vterm--redraw-timer)
      (setq vterm--redraw-timer nil
            my/vterm-pending-redraw t))
    (when (and my/vterm-pending-redraw (fboundp 'vterm--delayed-redraw))
      (vterm--delayed-redraw (current-buffer)))))

(defvar-local my/vterm-copy-cursor-type nil)
(defvar-local my/vterm-copy-cursor-saved-p nil)

(defun my/vterm-flush-after-copy-mode ()
  "Show a browsing cursor in copy mode; restore it and flush output on exit.
TUIs such as Pi hide the terminal cursor.  GUI Emacs must show its own
cursor while browsing, otherwise point moves but navigation is invisible."
  (if (bound-and-true-p vterm-copy-mode)
      (progn
        (unless my/vterm-copy-cursor-saved-p
          (setq my/vterm-copy-cursor-type cursor-type
                my/vterm-copy-cursor-saved-p t))
        (setq-local cursor-type 'box))
    (when my/vterm-copy-cursor-saved-p
      (setq-local cursor-type my/vterm-copy-cursor-type)
      (setq my/vterm-copy-cursor-saved-p nil))
    (when (and my/vterm-pending-redraw
               (fboundp 'vterm--delayed-redraw))
      (vterm--delayed-redraw (current-buffer)))))

(defun my/vterm-byte-compile-helpers ()
  "Byte-compile `vterm' hot-path color and redraw helpers when `vterm' is loaded."
  (require 'bytecomp)
  (let ((byte-compile-warnings nil))
    (dolist (fn '(my/hex-byte
                  my/vterm-parse-rgb255
                  my/vterm-luminance-255
                  my/vterm-darken-fg
                  my/vterm-refresh-bg-cache
                  my/vterm-readable-content
                  my/vterm-invalidate-around
                  my/vterm-delayed-redraw-around))
      (unless (byte-code-function-p (symbol-function fn))
        (byte-compile fn)))))

;; Disable line numbers, line highlight, scroll margin, edit-history hooks,
;; mode-line line/col scanning, paren matching, and bidi scanning inside vterm
;; buffers so animated TUI applications (e.g., agy) stay fast and render cleanly.
;; Also intercept GUI drag-and-drop to insert file paths.
(defun my/vterm-dnd-file (uri _action)
  "Insert a dragged file's path into the current `vterm' buffer instead of opening it."
  (let ((file (dnd-get-local-file-name uri t)))
    (when (and file (derived-mode-p 'vterm-mode))
      (vterm-send-string (concat (shell-quote-argument file) " "))
      'private)))

(defun my/setup-vterm-buffer ()
  "Configure terminal font, editor overlays, and file drop in `vterm' buffers."
  (when (and (eq system-type 'darwin) (display-graphic-p))
    (buffer-face-set '(:family "Menlo")))
  (when (bound-and-true-p font-lock-mode)
    (font-lock-mode -1))
  (when (fboundp 'jit-lock-mode)
    (jit-lock-mode nil))
  ;; Keep vterm's `font-lock-face' text properties rendering with `font-lock-mode' off.
  (setq-local char-property-alias-alist '((face font-lock-face)))
  (display-line-numbers-mode -1)
  (setq-local global-hl-line-mode nil)
  (setq-local line-number-mode nil)
  (setq-local column-number-mode nil)
  (setq-local after-change-functions nil)
  (setq-local cursor-in-non-selected-windows nil)
  (when (fboundp 'show-paren-local-mode)
    (show-paren-local-mode -1))
  (setq-local scroll-margin 0)
  ;; `vterm' wraps lines itself via `vterm-line-wrap' fake newlines; keeping
  ;; `truncate-lines' non-nil avoids costly soft-wrap scans on every `recenter'.
  (setq-local truncate-lines t)
  (setq-local bidi-paragraph-direction 'left-to-right)
  (setq-local bidi-inhibit-bpa t)
  (setq-local dnd-protocol-alist
              (cons '("^file:" . my/vterm-dnd-file)
                    (bound-and-true-p dnd-protocol-alist))))

(add-hook 'vterm-mode-hook #'my/setup-vterm-buffer)
(add-hook 'window-buffer-change-functions #'my/vterm-flush-visible-redraws)

;; Smart clipboard paste for `vterm' (text + images for agy / codex):
;; Modern TUIs (`agy', `codex') read images directly from the system clipboard
;; when they receive literal Ctrl+v (`0x16'). Because `cua-mode' intercepts
;; `C-v' globally, remap `cua-paste' and `yank' inside `vterm-mode' to forward
;; literal Ctrl+v when the clipboard holds an image, and call `vterm-yank'
;; when it holds text.
(defun my/clipboard-has-image-p ()
  "Return non-nil if the system clipboard currently holds image data."
  (cond
   ((and (eq system-type 'darwin) (executable-find "osascript"))
    (with-temp-buffer
      (when (zerop (call-process "osascript" nil '(t nil) nil "-e" "clipboard info"))
        (let ((info (buffer-string)))
          (and (string-match-p "PNGf\\|TIFF picture\\|JPEG picture\\|GIF picture" info)
               (not (string-match-p "furl" info))
               (or (string-match-p "PNGf\\|JPEG picture\\|GIF picture" info)
                   (not (string-match-p "utf8\\|Unicode text" info))))))))
   ((and (display-graphic-p) (executable-find "wl-paste"))
    (with-temp-buffer
      (when (zerop (call-process "wl-paste" nil '(t nil) nil "--list-types"))
        (let ((types (buffer-string)))
          (and (string-match-p "^image/" types)
               (not (string-match-p "^text/plain" types)))))))
   (t nil)))

(defun my/vterm-smart-paste (&optional arg)
  "Paste into `vterm': forward Ctrl+v for clipboard images, else `vterm-yank' text."
  (interactive "P")
  (if (my/clipboard-has-image-p)
      (vterm-send-key "v" nil nil t)
    (vterm-yank arg)))

(defun my/cua-paste-in-vterm (original &rest args)
  "Route CUA paste to the terminal without inserting into its read-only buffer."
  (if (and (derived-mode-p 'vterm-mode)
           (not (bound-and-true-p vterm-copy-mode)))
      (apply #'my/vterm-smart-paste args)
    (apply original args)))

(with-eval-after-load 'cua-base
  (advice-add 'cua-paste :around #'my/cua-paste-in-vterm))

(defun my/vterm-paste-clipboard-image-path ()
  "Save the current clipboard image to a temporary PNG and insert its path into `vterm'."
  (interactive)
  (unless (derived-mode-p 'vterm-mode)
    (user-error "Switch to a `vterm' buffer first"))
  (let ((out-file (expand-file-name
                   (format "vterm-clipboard-%s.png"
                           (format-time-string "%Y%m%d-%H%M%S"))
                   temporary-file-directory)))
    (cond
     ((and (eq system-type 'darwin) (executable-find "osascript"))
      (let* ((jxa (concat
                   "ObjC.import('AppKit');"
                   "var pb = $.NSPasteboard.generalPasteboard;"
                   "var img = $.NSImage.alloc.initWithPasteboard(pb);"
                   "if (!img || img.isNil()) { throw new Error('No image on clipboard'); }"
                   "var rep = $.NSBitmapImageRep.imageRepWithData(img.TIFFRepresentation);"
                   "var png = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}));"
                   "if (!png || png.isNil()) { throw new Error('Failed to encode PNG'); }"
                   "png.writeToFileAtomically(" (json-encode out-file) ", true);"))
             (exit-code (call-process "osascript" nil nil nil "-l" "JavaScript" "-e" jxa)))
        (unless (and (zerop exit-code) (file-exists-p out-file))
          (user-error "No image found on macOS clipboard"))))
     ((executable-find "wl-paste")
      (let ((exit-code (call-process "wl-paste" nil `(:file ,out-file) nil "--type" "image/png")))
        (unless (and (zerop exit-code) (> (file-attribute-size (file-attributes out-file)) 0))
          (ignore-errors (delete-file out-file))
          (user-error "No PNG image found on Wayland clipboard"))))
     (t
      (user-error "Clipboard image export requires macOS (`osascript') or Wayland (`wl-paste')")))
    (vterm-send-string (concat (shell-quote-argument out-file) " "))
    (message "Inserted clipboard image path: %s" out-file)))

;; Terminal Emacs (`-nw') bare-ESC fix for `vterm':
;; In terminal Emacs, pressing ESC sends raw byte 0x1b (`\e'), which normally
;; triggers the Meta prefix map (and pops up `which-key') instead of sending
;; ESC to TUI apps like `agy'. Move `input-decode-map's `\e' map (arrows,
;; F-keys, mouse, bracketed paste) into `local-function-key-map' and decode a
;; lone ESC (no follow-up byte within 30ms) as `<escape>' inside `vterm-mode'.
(defun my/vterm-tty-esc-decode (_prompt)
  "Decode a lone ESC keypress in terminal Emacs as `<escape>' inside `vterm-mode'."
  (if (and (derived-mode-p 'vterm-mode)
           (not (bound-and-true-p vterm-copy-mode)))
      (let ((ev (read-event nil nil 0.03)))
        (if ev
            (progn
              (push ev unread-command-events)
              "\e")
          [escape]))
    "\e"))

(defun my/install-vterm-tty-esc-decoder (&optional frame)
  "Install bare-ESC decoding for `vterm' on terminal frames without breaking escape sequences."
  (with-selected-frame (or frame (selected-frame))
    (unless (display-graphic-p)
      (let ((orig-esc (lookup-key input-decode-map "\e")))
        (when (keymapp orig-esc)
          (let ((existing (lookup-key local-function-key-map "\e")))
            (define-key local-function-key-map "\e"
              (if (keymapp existing)
                  (make-composed-keymap (list orig-esc existing))
                orig-esc)))
          (define-key input-decode-map "\e" #'my/vterm-tty-esc-decode))))))

(add-hook 'tty-setup-hook #'my/install-vterm-tty-esc-decoder 90)
(add-hook 'emacs-startup-hook #'my/install-vterm-tty-esc-decoder 90)
(add-hook 'after-make-frame-functions #'my/install-vterm-tty-esc-decoder 90)

;; Allow direct buffer, tab, close, paste, and explorer shortcuts from inside vterm:
(with-eval-after-load 'vterm
  (my/vterm-byte-compile-helpers)
  (advice-add 'vterm--invalidate :around #'my/vterm-invalidate-around)
  (advice-add 'vterm--delayed-redraw :around #'my/vterm-delayed-redraw-around)
  (advice-add 'vterm-copy-mode :before #'my/vterm-flush-before-copy-mode)
  (add-hook 'vterm-copy-mode-hook #'my/vterm-flush-after-copy-mode)
  (advice-add 'vterm--insert :filter-args #'my/vterm-readable-content)
  (add-to-list 'vterm-keymap-exceptions "M-m")
  (add-to-list 'vterm-keymap-exceptions "C-e")
  (add-to-list 'vterm-keymap-exceptions "C-w")
  (keymap-set vterm-mode-map "<escape>" #'vterm-send-escape)
  (keymap-set vterm-mode-map "<remap> <cua-paste>" #'my/vterm-smart-paste)
  (keymap-set vterm-mode-map "<remap> <yank>" #'my/vterm-smart-paste)
  (when (eq system-type 'darwin)
    (keymap-set vterm-mode-map "s-v" #'my/vterm-smart-paste))
  (keymap-set vterm-mode-map "M-m" #'my/commands)
  (keymap-set vterm-copy-mode-map "M-m" #'my/commands)
  (keymap-set vterm-mode-map "C-e" #'my/switch-buffer-or-recent)
  (keymap-set vterm-copy-mode-map "C-e" #'my/switch-buffer-or-recent)
  (keymap-set vterm-mode-map "C-w" #'kill-current-buffer)
  (keymap-set vterm-copy-mode-map "C-w" #'kill-current-buffer)
  (keymap-set vterm-mode-map "<f2>" #'my/toggle-file-explorer)
  (keymap-set vterm-mode-map "<f3>" #'my/open-file-or-definition)
  (keymap-set vterm-copy-mode-map "<f3>" #'my/open-file-or-definition)
  (keymap-set vterm-mode-map "<f7>" #'vterm-copy-mode)
  (keymap-set vterm-copy-mode-map "<f7>" #'vterm-copy-mode)
  (keymap-set vterm-mode-map "<f5>" #'tab-line-switch-to-prev-tab)
  (keymap-set vterm-mode-map "<f6>" #'tab-line-switch-to-next-tab))

;;; ----------------------------------------------------------------------------
;;; 7. Eclipse Keyboard Shortcuts (terminal-safe & GUI-compatible)
;;; ----------------------------------------------------------------------------

;; Files & Tabs
(keymap-global-set "C-o"       #'find-file)
(keymap-global-set "M-o"       #'my/eclipse-open-resource)
(keymap-global-set "C-s"       #'save-buffer)
(keymap-global-set "M-s"       #'save-some-buffers)
(keymap-global-set "<f4>"      #'kill-current-buffer)
(keymap-global-set "C-w"       #'kill-current-buffer)
(keymap-global-set "C-e"       #'my/switch-buffer-or-recent)
(keymap-global-set "<f5>"      #'tab-line-switch-to-prev-tab)
(keymap-global-set "<f6>"      #'tab-line-switch-to-next-tab)
(keymap-global-set "<f2>"      #'my/toggle-file-explorer)

;; Editing
(keymap-global-set "C-y"       #'undo-redo)
(keymap-global-set "C-a"       #'mark-whole-buffer)
(keymap-global-set "C-d"       #'my/eclipse-delete-line)
(keymap-global-set "M-<up>"    #'my/move-line-up)
(keymap-global-set "M-<down>"  #'my/move-line-down)
(keymap-global-set "M-d"       #'my/duplicate-line)
(keymap-global-set "C-/"       #'comment-line)
(keymap-global-set "C-_"       #'comment-line) ; Ctrl+/ often sends C-_ in terminals
(keymap-global-set "M-f"       #'my/eclipse-format-buffer)
(keymap-global-set "C-SPC"     #'completion-at-point)

;; Search & Navigation
(keymap-global-set "C-p"       #'my/search-lines-in-buffer)
(keymap-global-set "C-f"       #'isearch-forward)
(keymap-set isearch-mode-map "C-f" #'isearch-repeat-forward)
(keymap-global-set "C-r"       #'query-replace) ; safer in terminal than C-h (Backspace)
(keymap-global-set "M-h"       #'project-find-regexp)
(keymap-global-set "C-l"       #'goto-line)
(keymap-global-set "C-q"       #'my/goto-last-edit-location)
(keymap-global-set "<f3>"      #'my/open-file-or-definition)
(keymap-global-set "M-<left>"  #'xref-go-back)
(keymap-global-set "M-<right>" #'xref-go-forward)

;;; ----------------------------------------------------------------------------
;;; 8. Package Management (MELPA Auto-Install) & vdiff (Git History Diffs)
;;; ----------------------------------------------------------------------------

(require 'package)
(add-to-list 'package-archives '("melpa" . "https://melpa.org/packages/") t)
(unless (bound-and-true-p package--initialized)
  (package-initialize)
  (my/apply-theme))

(defvar my/required-packages '(doom-themes vdiff vterm)
  "ELPA/MELPA packages installed automatically on new machines.")

(defcustom my/auto-install-packages t
  "Whether to install missing packages automatically at startup or when opening vterm."
  :type 'boolean
  :group 'package)

(defun my/ensure-packages ()
  "Automatically install any missing packages listed in `my/required-packages'.
Degrades gracefully without aborting startup if the machine is offline."
  (interactive)
  (let ((missing (cl-remove-if
                  (lambda (pkg)
                    (or (package-installed-p pkg)
                        (locate-library (symbol-name pkg))))
                  my/required-packages)))
    (when missing
      (condition-case err
          (progn
            (unless package-archive-contents
              (message "Refreshing package archives (ELPA/MELPA)...")
              (package-refresh-contents))
            (dolist (pkg missing)
              (message "Installing missing package: %s..." pkg)
              (package-install pkg))
            (when (memq 'doom-themes missing)
              (my/apply-theme))
            (message "All required packages installed."))
        (error
         (message "Auto-install failed (offline?): %s — retry later with M-x my/ensure-packages"
                  (error-message-string err)))))))

;; Auto-install missing packages on interactive startup
(when (and my/auto-install-packages (not noninteractive))
  (my/ensure-packages))

(defun my/vdiff-open-hydra (&rest _args)
  "Automatically open the vdiff Hydra menu (n/p/o/c/s/r/Q) when vdiff starts."
  (when (and (bound-and-true-p vdiff-mode)
             (fboundp 'vdiff-hydra/body))
    (vdiff-hydra/body)))

(with-eval-after-load 'vdiff
  (setq vdiff-diff-algorithm 'git-diff
        vdiff-disable-folding t
        vdiff-auto-refine t)            ; highlight word-level deltas inside changed lines
  (keymap-set vdiff-mode-map "C-c" vdiff-mode-prefix-map)
  (keymap-set vdiff-mode-map "<f8>" #'vdiff-hydra/body)
  (advice-add 'vdiff-buffers :after #'my/vdiff-open-hydra))

(defun my/git-pick-commit-for-file (repo-root relpath prompt)
  "Show Git history for RELPATH as a live-filtered list and return the commit hash."
  (let* ((default-directory repo-root)
         (commits (process-lines "git" "log"
                                 "--pretty=format:%h %ad  %s"
                                 "--date=short"
                                 "-n" "200"
                                 "--" relpath)))
    (unless commits
      (user-error "No Git history found for %s" relpath))
    (let* ((table (lambda (string pred action)
                    (if (eq action 'metadata)
                        '(metadata (display-sort-function . identity)
                                   (cycle-sort-function . identity))
                      (complete-with-action action commits string pred))))
           (choice (completing-read prompt table nil t)))
      (car (split-string choice " " t)))))

(defun my/git-buffer-for-revision (repo-root relpath rev &optional allow-empty)
  "Load RELPATH at Git revision REV into a read-only buffer."
  (let* ((default-directory repo-root)
         (buf-name (format "*git:%s:%s*" rev (file-name-nondirectory relpath)))
         (buf (get-buffer-create buf-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (let ((exit-code (call-process "git" nil t nil "show" (concat rev ":" relpath))))
          (unless (zerop exit-code)
            (if allow-empty
                (erase-buffer)
              (kill-buffer buf)
              (user-error "Could not load %s at revision %s from Git" relpath rev))))
        (goto-char (point-min)))
      (let ((buffer-file-name (expand-file-name relpath repo-root)))
        (ignore-errors (set-auto-mode)))
      (read-only-mode 1))
    buf))

(defun my/vdiff-git-history ()
  "Compare the current file against a selected commit from Git history via vdiff."
  (interactive)
  (unless buffer-file-name
    (user-error "Current buffer is not visiting a file"))
  (let ((repo-root (locate-dominating-file buffer-file-name ".git")))
    (unless repo-root
      (user-error "File is not inside a Git repository"))
    (let* ((relpath (file-relative-name (file-truename buffer-file-name)
                                        (file-truename repo-root)))
           (rev (my/git-pick-commit-for-file
                 repo-root relpath "Commit to compare with current file: "))
           (rev-buf (my/git-buffer-for-revision repo-root relpath rev))
           (cur-buf (current-buffer)))
      (require 'vdiff)
      (vdiff-buffers rev-buf cur-buf nil
                     (lambda (buf-a _buf-b)
                       (when (buffer-live-p buf-a)
                         (kill-buffer buf-a)))
                     t nil))))

(defun my/vdiff-git-commit ()
  "Show changes of a selected Git commit for the current file (parent vs. commit)."
  (interactive)
  (unless buffer-file-name
    (user-error "Current buffer is not visiting a file"))
  (let ((repo-root (locate-dominating-file buffer-file-name ".git")))
    (unless repo-root
      (user-error "File is not inside a Git repository"))
    (let* ((relpath (file-relative-name (file-truename buffer-file-name)
                                        (file-truename repo-root)))
           (rev (my/git-pick-commit-for-file
                 repo-root relpath "Show commit changes (parent vs. commit): "))
           (parent-buf (my/git-buffer-for-revision repo-root relpath (concat rev "~1") t))
           (commit-buf (my/git-buffer-for-revision repo-root relpath rev)))
      (require 'vdiff)
      (vdiff-buffers parent-buf commit-buf nil nil t t))))

(defun my/vterm-working-directory ()
  "Return the live terminal process directory, or its tracked directory."
  (let* ((process (get-buffer-process (current-buffer)))
         (pid (and process (process-live-p process) (process-id process)))
         (directory
          (and pid (not (file-remote-p default-directory))
               (ignore-errors
                 (cond
                  ((eq system-type 'gnu/linux)
                   (file-symlink-p (format "/proc/%d/cwd" pid)))
                  ((eq system-type 'darwin)
                   (with-temp-buffer
                     (when (zerop (call-process "lsof" nil t nil
                                               "-a" "-p" (number-to-string pid)
                                               "-d" "cwd" "-Fn"))
                       (goto-char (point-min))
                       (when (re-search-forward "^n\\(.+\\)$" nil t)
                         (match-string-no-properties 1))))))))))
    (or (and directory (file-directory-p directory)
             (file-name-as-directory directory))
        (and (fboundp 'vterm--get-pwd)
             (ignore-errors (vterm--get-pwd)))
        default-directory)))

(defun my/git-repo-root ()
  "Return the Git repository root for the current buffer (file, Dired, etc.)."
  (let* ((start-dir (cond
                     ((derived-mode-p 'vterm-mode)
                      (my/vterm-working-directory))
                     ((and (derived-mode-p 'dired-mode)
                           (fboundp 'dired-current-directory))
                      (dired-current-directory))
                     (buffer-file-name
                      (file-name-directory buffer-file-name))
                     (t default-directory)))
         (repo-root (and start-dir (locate-dominating-file start-dir ".git"))))
    (unless repo-root
      (user-error "Current directory is not inside a Git repository"))
    repo-root))

(defun my/git-current-branch (repo-root)
  "Return the current branch name (or HEAD when detached) in REPO-ROOT."
  (let ((default-directory repo-root))
    (with-temp-buffer
      (if (zerop (call-process "git" nil '(t nil) nil
                               "rev-parse" "--abbrev-ref" "HEAD"))
          (string-trim (buffer-string))
        "HEAD"))))

(defun my/git-empty-buffer (repo-root relpath label)
  "Create an empty read-only buffer (e.g., for newly added or deleted files)."
  (let* ((buf-name (format "*git:%s:%s*" label (file-name-nondirectory relpath)))
         (buf (get-buffer-create buf-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer))
      (let ((buffer-file-name (expand-file-name relpath repo-root)))
        (ignore-errors (set-auto-mode)))
      (read-only-mode 1))
    buf))

(defun my/git-status-entries (repo-root)
  "Return all modified/untracked files in REPO-ROOT as a list of plists.
Each entry contains :xy (2-char status), :path, and optional :orig-path."
  (let ((default-directory repo-root))
    (with-temp-buffer
      (let ((exit-code (call-process "git" nil '(t nil) nil
                                     "status" "--porcelain=v1" "-uall" "-z")))
        (unless (zerop exit-code)
          (user-error "git status failed in %s" repo-root))
        (let ((tokens (split-string (buffer-string) "\0"))
              (entries '()))
          (while tokens
            (let ((entry (pop tokens)))
              (when (>= (length entry) 4)
                (let* ((xy (substring entry 0 2))
                       (x (aref xy 0))
                       (y (aref xy 1))
                       (path (substring entry 3))
                       (orig-path (when (or (memq x '(?R ?C))
                                            (memq y '(?R ?C)))
                                    (pop tokens))))
                  (push (list :xy xy :path path :orig-path orig-path)
                        entries)))))
          (nreverse entries))))))

(defun my/vdiff-git-status ()
  "Show `git status' as a live-filtered list and open a 2-way vdiff (HEAD vs. working tree)."
  (interactive)
  (let* ((repo-root (my/git-repo-root))
         (entries (my/git-status-entries repo-root)))
    (if (null entries)
        (message "Git status: no changed files in %s."
                 (abbreviate-file-name repo-root))
      (let* ((candidates
              (mapcar (lambda (entry)
                        (let* ((xy (plist-get entry :xy))
                               (path (plist-get entry :path))
                               (orig-path (plist-get entry :orig-path))
                               (label (if orig-path
                                          (format "[%s]  %s -> %s" xy orig-path path)
                                        (format "[%s]  %s" xy path))))
                          (cons label entry)))
                      entries))
             (table (lambda (string pred action)
                      (if (eq action 'metadata)
                          '(metadata (display-sort-function . identity)
                                     (cycle-sort-function . identity))
                        (complete-with-action action candidates string pred))))
             (prompt (format "Git status (%d changed): " (length entries)))
             (choice (completing-read prompt table nil t))
             (entry (cdr (assoc choice candidates)))
             (path (plist-get entry :path))
             (orig-path (plist-get entry :orig-path))
             (abs-path (expand-file-name path repo-root)))
        (when (file-directory-p abs-path)
          (user-error "%s is a directory (e.g., submodule) and cannot be diffed directly" path))
        (let* ((head-relpath (or orig-path path))
               (head-buf (my/git-buffer-for-revision repo-root head-relpath "HEAD" t))
               (exists (file-exists-p abs-path))
               (work-buf (if exists
                             (find-file-noselect abs-path)
                           (my/git-empty-buffer repo-root path "deleted")))
               (kill-work-buf (not exists)))
          (require 'vdiff)
          (vdiff-buffers head-buf work-buf nil
                         (lambda (buf-a buf-b)
                           (when (buffer-live-p buf-a)
                             (kill-buffer buf-a))
                           (when (and kill-work-buf (buffer-live-p buf-b))
                             (kill-buffer buf-b)))
                         t nil))))))

(defun my/git-pick-branch-commit (repo-root)
  "Show Git history of the current branch as a live-filtered list and return the commit hash."
  (let* ((default-directory repo-root)
         (branch (my/git-current-branch repo-root))
         (commits
          (with-temp-buffer
            (let ((exit-code (call-process "git" nil '(t nil) nil
                                           "log"
                                           "--pretty=format:%h %ad  %s  (%an)"
                                           "--date=short"
                                           "-n" "300")))
              (when (zerop exit-code)
                (split-string (buffer-string) "\n" t))))))
    (unless commits
      (user-error "No commits found on current branch (%s)" branch))
    (let* ((table (lambda (string pred action)
                    (if (eq action 'metadata)
                        '(metadata (display-sort-function . identity)
                                   (cycle-sort-function . identity))
                      (complete-with-action action commits string pred))))
           (prompt (format "Git history [%s] (pick commit): " branch))
           (choice (completing-read prompt table nil t)))
      (car (split-string choice " " t)))))

(defun my/git-commit-description (repo-root rev)
  "Return metadata and full commit message for commit REV."
  (let ((default-directory repo-root))
    (with-temp-buffer
      (let ((exit-code
             (call-process "git" nil '(t nil) nil
                           "show" "--no-patch"
                           "--date=format:%Y-%m-%d %H:%M"
                           "--format=Commit:  %H%nAuthor:  %an <%ae>%nDate:    %ad (%ar)%n%n%B"
                           rev)))
        (unless (zerop exit-code)
          (user-error "Could not load commit details for %s" rev))
        (string-trim-right (buffer-string))))))

(defun my/git-commit-files (repo-root rev)
  "Return the files changed in commit REV as a list of plists.
Each entry contains :status (e.g., \"M\", \"A\", \"D\", \"R100\"), :path, and optional :orig-path."
  (let ((default-directory repo-root))
    (with-temp-buffer
      (let ((exit-code
             (call-process "git" nil '(t nil) nil
                           "diff-tree" "--no-commit-id" "--name-status"
                           "-r" "-M" "--root" "-m" "--first-parent" "-z" rev)))
        (unless (zerop exit-code)
          (user-error "Could not determine files changed in commit %s" rev))
        (let ((tokens (split-string (buffer-string) "\0"))
              (entries '()))
          (while tokens
            (let ((status (pop tokens)))
              (when (> (length status) 0)
                (let ((code (aref status 0)))
                  (if (memq code '(?R ?C))
                      (let ((orig-path (pop tokens))
                            (new-path (pop tokens)))
                        (when new-path
                          (push (list :status status :path new-path :orig-path orig-path)
                                entries)))
                    (let ((path (pop tokens)))
                      (when path
                        (push (list :status status :path path :orig-path nil)
                              entries))))))))
          (nreverse entries))))))

(defun my/vdiff-open-commit-file (repo-root rev entry)
  "Open a 2-way vdiff for ENTRY in commit REV (parent vs. commit)."
  (let* ((status (plist-get entry :status))
         (code (and (> (length status) 0) (aref status 0)))
         (path (plist-get entry :path))
         (orig-path (plist-get entry :orig-path))
         (parent-relpath (or orig-path path))
         (parent-buf (if (eq code ?A)
                         (my/git-empty-buffer repo-root path "new")
                       (my/git-buffer-for-revision
                        repo-root parent-relpath (concat rev "~1") t)))
         (commit-buf (if (eq code ?D)
                         (my/git-empty-buffer repo-root path "deleted")
                       (my/git-buffer-for-revision
                        repo-root path rev t))))
    (require 'vdiff)
    (vdiff-buffers parent-buf commit-buf nil nil t t)))

(defvar-local my/git-commit-view--repo-root nil)
(defvar-local my/git-commit-view--rev nil)
(defvar-local my/git-commit-view--files nil)

(defun my/git-commit-view-vdiff-at-point ()
  "Open a 2-way vdiff for the file on the current line."
  (interactive)
  (let ((entry (get-text-property (line-beginning-position) 'my-git-commit-file)))
    (unless entry
      (user-error "No file on this line (use n/p or arrow keys to move to a file)"))
    (my/vdiff-open-commit-file my/git-commit-view--repo-root
                               my/git-commit-view--rev
                               entry)))

(defun my/git-commit-view-vdiff-mouse (event)
  "Open a 2-way vdiff for the clicked file."
  (interactive "e")
  (mouse-set-point event)
  (when (get-text-property (line-beginning-position) 'my-git-commit-file)
    (my/git-commit-view-vdiff-at-point)))

(defun my/git-commit-view-next-file ()
  "Move to the next changed file in the commit view."
  (interactive)
  (let ((orig (point))
        (found nil))
    (forward-line 1)
    (while (and (not (eobp)) (not found))
      (if (get-text-property (line-beginning-position) 'my-git-commit-file)
          (setq found (line-beginning-position))
        (forward-line 1)))
    (if found
        (goto-char found)
      (goto-char orig)
      (message "Reached last file."))))

(defun my/git-commit-view-prev-file ()
  "Move to the previous changed file in the commit view."
  (interactive)
  (let ((orig (point))
        (found nil))
    (beginning-of-line)
    (while (and (> (point) (point-min)) (not found))
      (forward-line -1)
      (when (get-text-property (line-beginning-position) 'my-git-commit-file)
        (setq found (line-beginning-position))))
    (if found
        (goto-char found)
      (goto-char orig)
      (message "Reached first file."))))

(defun my/git-commit-view-pick-file ()
  "Pick a file from this commit via live-filter completion for 2-way vdiff."
  (interactive)
  (unless my/git-commit-view--files
    (user-error "No files in this commit"))
  (let* ((candidates
          (mapcar (lambda (entry)
                    (let* ((status (plist-get entry :status))
                           (code (substring status 0 1))
                           (path (plist-get entry :path))
                           (orig-path (plist-get entry :orig-path))
                           (label (if orig-path
                                      (format "[%s]  %s -> %s" code orig-path path)
                                    (format "[%s]  %s" code path))))
                      (cons label entry)))
                  my/git-commit-view--files))
         (table (lambda (string pred action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action candidates string pred))))
         (prompt (format "File in commit %s (%d): "
                         my/git-commit-view--rev
                         (length my/git-commit-view--files)))
         (choice (completing-read prompt table nil t))
         (entry (cdr (assoc choice candidates))))
    (my/vdiff-open-commit-file my/git-commit-view--repo-root
                               my/git-commit-view--rev
                               entry)))

(defvar-keymap my/git-commit-view-mode-map
  :parent special-mode-map
  "RET"       #'my/git-commit-view-vdiff-at-point
  "<mouse-1>" #'my/git-commit-view-vdiff-mouse
  "n"         #'my/git-commit-view-next-file
  "p"         #'my/git-commit-view-prev-file
  "f"         #'my/git-commit-view-pick-file
  "c"         #'my/vdiff-git-branch-history)

(define-derived-mode my/git-commit-view-mode special-mode "Git-Commit"
  "Major mode for viewing commit details and changed files with 2-way vdiff."
  (setq-local truncate-lines nil)
  (setq-local header-line-format
              (concat " "
                      (propertize "Enter/Click" 'face 'bold) ": vdiff │ "
                      (propertize "n/p" 'face 'bold) ": File │ "
                      (propertize "f" 'face 'bold) ": Filter │ "
                      (propertize "c" 'face 'bold) ": Commits │ "
                      (propertize "q" 'face 'bold) ": Close")))

(defun my/git-show-commit-view (repo-root rev)
  "Open a buffer displaying commit metadata and all changed files for REV."
  (let* ((branch (my/git-current-branch repo-root))
         (desc (my/git-commit-description repo-root rev))
         (files (my/git-commit-files repo-root rev))
         (buf-name (format "*git-commit:%s*" rev))
         (buf (get-buffer-create buf-name))
         (first-file-pos nil))
    (with-current-buffer buf
      (my/git-commit-view-mode)
      (setq default-directory repo-root
            my/git-commit-view--repo-root repo-root
            my/git-commit-view--rev rev
            my/git-commit-view--files files)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize (format "Branch:  %s\n" branch) 'face 'bold))
        (insert desc "\n\n")
        (insert (propertize (format "Changed files (%d)\n" (length files))
                            'face 'bold))
        (insert (make-string 78 ?─) "\n")
        (if (null files)
            (insert "  (No file changes in this commit)\n")
          (dolist (entry files)
            (let* ((start (point))
                   (status (plist-get entry :status))
                   (code (substring status 0 1))
                   (path (plist-get entry :path))
                   (orig-path (plist-get entry :orig-path))
                   (badge-face (pcase code
                                 ("A" 'success)
                                 ("D" 'error)
                                 ("R" 'font-lock-keyword-face)
                                 ("C" 'font-lock-keyword-face)
                                 (_   'warning)))
                   (text (if orig-path
                             (format "%s -> %s" orig-path path)
                           path)))
              (unless first-file-pos
                (setq first-file-pos start))
              (insert "  "
                      (propertize (format "[%s]" code) 'face badge-face)
                      "  "
                      text
                      "\n")
              (add-text-properties
               start (1- (point))
               (list 'my-git-commit-file entry
                     'mouse-face 'highlight
                     'help-echo "Enter or click: 2-way vdiff (parent vs. commit)"))))))
      (goto-char (or first-file-pos (point-min))))
    (switch-to-buffer buf)))

(defun my/vdiff-git-branch-history ()
  "Browse current branch commits -> commit details & files -> 2-way vdiff."
  (interactive)
  (let* ((repo-root (my/git-repo-root))
         (rev (my/git-pick-branch-commit repo-root)))
    (my/git-show-commit-view repo-root rev)))

;;; ----------------------------------------------------------------------------
;;; 9. AI Agent Integration (agy & codex)
;;; ----------------------------------------------------------------------------

;; Start the Emacs server so external CLI tools and AI agents (e.g. agy, codex)
;; can communicate with the running Emacs instance via `emacsclient --eval'.
(unless noninteractive
  (require 'server)
  (unless (server-running-p)
    (server-start)))

(defvar my/agent-prompt-history nil
  "Minibuffer history for prompts sent via `my/agent-send-prompt'.")

(defvar my/agent-default-target nil
  "Optional default target for `my/agent-send-prompt'.
Set to `terminal', `agy-latest', or `codex-latest' (e.g., in ~/.emacs.d/local.el)
to skip the target picker. Pass prefix arg C-u Alt+a to always choose.")

(defun my/agent-buffer-language ()
  "Return a Markdown code-fence language name derived from `major-mode'."
  (pcase major-mode
    ('emacs-lisp-mode "elisp")
    ((or 'js-mode 'js2-mode 'js-ts-mode) "javascript")
    ((or 'typescript-mode 'typescript-ts-mode) "typescript")
    ('tsx-ts-mode "tsx")
    ((or 'python-mode 'python-ts-mode) "python")
    ((or 'sh-mode 'bash-ts-mode) "bash")
    ((or 'c++-mode 'c++-ts-mode) "cpp")
    (_ (let ((name (symbol-name major-mode)))
         (replace-regexp-in-string "\\(?:-ts\\)?-mode\\'" "" name)))))

(defun my/agent-capture-context ()
  "Capture selected region (or current line) and metadata from the current buffer."
  (let* ((has-region (use-region-p))
         (beg (if has-region (region-beginning) (line-beginning-position)))
         (raw-end (if has-region (region-end) (line-end-position)))
         (end (if (and has-region
                       (> raw-end beg)
                       (save-excursion (goto-char raw-end) (bolp)))
                  (1- raw-end)
                raw-end))
         (start-line (line-number-at-pos beg))
         (end-line (line-number-at-pos end))
         (text (buffer-substring-no-properties beg end))
         (repo-root (when buffer-file-name
                      (locate-dominating-file buffer-file-name ".git")))
         (dir (or repo-root default-directory))
         (file (cond
                ((and buffer-file-name repo-root)
                 (file-relative-name (file-truename buffer-file-name)
                                     (file-truename repo-root)))
                (buffer-file-name
                 (abbreviate-file-name buffer-file-name))
                (t (buffer-name))))
         (range (if (= start-line end-line)
                    (format "%s:%d" file start-line)
                  (format "%s:%d-%d" file start-line end-line))))
    (list :file file
          :start-line start-line
          :end-line end-line
          :range range
          :lang (my/agent-buffer-language)
          :text text
          :dir (expand-file-name dir))))

(defun my/agent-format-prompt (instruction ctx)
  "Combine user INSTRUCTION with captured editor context CTX."
  (format "%s\n\nContext (`%s`):\n```%s\n%s\n```"
          (string-trim instruction)
          (plist-get ctx :range)
          (plist-get ctx :lang)
          (plist-get ctx :text)))

(defun my/agent-terminal-buffers ()
  "Return live `vterm' buffers with active processes."
  (cl-remove-if-not
   (lambda (buf)
     (and (buffer-live-p buf)
          (get-buffer-process buf)
          (with-current-buffer buf
            (derived-mode-p 'vterm-mode))))
   (buffer-list)))

(defun my/agent-send-to-terminal (buf text)
  "Inject TEXT into live `vterm' buffer BUF using bracketed paste and submit it."
  (unless (and (buffer-live-p buf) (get-buffer-process buf))
    (user-error "Terminal buffer %s is no longer running" (buffer-name buf)))
  (with-current-buffer buf
    (unless (derived-mode-p 'vterm-mode)
      (user-error "Unsupported terminal mode in %s" (buffer-name buf)))
    (vterm-send-string text t)
    (run-at-time 0.15 nil
                 (lambda (target-buf)
                   (when (and (buffer-live-p target-buf)
                              (get-buffer-process target-buf))
                     (with-current-buffer target-buf
                       (vterm-send-return))))
                 buf))
  (display-buffer buf)
  (message "Sent prompt to live terminal %s." (buffer-name buf)))

(defun my/agent-pick-agy-conversation ()
  "List saved `agy' conversations (newest first) and return the selected ID."
  (unless (executable-find "agy")
    (user-error "`agy' executable not found in PATH"))
  (let ((entries '()))
    (with-temp-buffer
      (let ((exit-code (call-process "agy" nil '(t nil) nil
                                     "conversations" "list" "--sort" "age" "--limit" "0")))
        (unless (zerop exit-code)
          (user-error "Failed to list agy conversations"))
        (goto-char (point-min))
        (while (not (eobp))
          (let ((line (buffer-substring-no-properties
                       (line-beginning-position)
                       (line-end-position))))
            (when (string-match
                   "^\\([0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{12\\}\\)[ \t]+\\([^ \t]+\\(?: [A-Za-z]+\\)?\\)[ \t]+\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\} [0-9]\\{2\\}:[0-9]\\{2\\}\\)[ \t]+\\([^ \t]+\\)[ \t]*\\(.*\\)$"
                   line)
              (let* ((id (match-string 1 line))
                     (date (match-string 3 line))
                     (status (match-string 4 line))
                     (title (string-trim (match-string 5 line)))
                     (label (format "%s  [%-7s]  %s  (%s)"
                                    date status
                                    (if (string-empty-p title) "(untitled)" title)
                                    (substring id 0 8))))
                (push (cons label id) entries))))
          (forward-line 1))))
    (unless entries
      (user-error "No saved agy conversations found"))
    ;; `agy conversations list --sort age' prints oldest first; `push' already reversed it to newest first.
    (let* ((table (lambda (string pred action)
                    (if (eq action 'metadata)
                        '(metadata (display-sort-function . identity)
                                   (cycle-sort-function . identity))
                      (complete-with-action action entries string pred))))
           (choice (completing-read "Select agy conversation: " table nil t)))
      (cdr (assoc choice entries)))))

(define-derived-mode my/agent-output-mode special-mode "Agent-Output"
  "Major mode for streaming asynchronous output from AI agent CLI runs."
  (setq-local truncate-lines nil)
  (setq-local header-line-format
              (concat " "
                      (propertize "Agent Output" 'face 'bold)
                      " │ "
                      (propertize "q" 'face 'bold) ": Close")))

(defun my/agent-run-cli (label dir command)
  "Run CLI COMMAND asynchronously in DIR and stream output to `*agent-output*'."
  (require 'ansi-color)
  (let* ((default-directory dir)
         (buf (get-buffer-create "*agent-output*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'my/agent-output-mode)
        (my/agent-output-mode))
      (let ((inhibit-read-only t))
        (goto-char (point-max))
        (unless (bobp)
          (insert "\n"))
        (insert (propertize (make-string 78 ?─) 'face 'shadow) "\n")
        (insert (propertize (format "[%s] %s (%s)\n"
                                    (format-time-string "%H:%M:%S")
                                    label
                                    (abbreviate-file-name dir))
                            'face 'bold))
        (insert (propertize (make-string 78 ?─) 'face 'shadow) "\n")))
    (display-buffer buf)
    (make-process
     :name (format "agent-%s" label)
     :buffer buf
     :command command
     :connection-type 'pipe
     :noquery t
     :filter (lambda (proc chunk)
               (let ((pbuf (process-buffer proc)))
                 (when (buffer-live-p pbuf)
                   (with-current-buffer pbuf
                     (let* ((win (get-buffer-window pbuf t))
                            (at-end (or (not win) (= (window-point win) (point-max))))
                            (inhibit-read-only t)
                            (start (point-max)))
                       (save-excursion
                         (goto-char start)
                         (insert chunk)
                         (ansi-color-apply-on-region start (point)))
                       (when (and win at-end)
                         (set-window-point win (point-max))))))))
     :sentinel (lambda (proc event)
                 (let ((pbuf (process-buffer proc))
                       (msg (string-trim event)))
                   (when (buffer-live-p pbuf)
                     (with-current-buffer pbuf
                       (let ((inhibit-read-only t))
                         (save-excursion
                           (goto-char (point-max))
                           (insert "\n"
                                   (propertize (format "[%s] Done (%s)\n"
                                                       (format-time-string "%H:%M:%S")
                                                       msg)
                                               'face 'shadow))))))
                   (message "Agent (%s): %s" label msg))))
    (message "Running %s asynchronously..." label)))

(defun my/agent-target-candidates ()
  "Build ordered list of (LABEL . SPEC) targets for `my/agent-send-prompt'."
  (let ((targets '()))
    (dolist (buf (my/agent-terminal-buffers))
      (push (cons (format "Live terminal: %s (queue into running TUI)" (buffer-name buf))
                  (list :kind 'terminal :buffer buf))
            targets))
    (when (executable-find "agy")
      (push (cons "agy: Continue latest session (agy --continue --print)"
                  (list :kind 'agy-latest))
            targets)
      (push (cons "agy: Pick conversation... (agy --conversation <id> --print)"
                  (list :kind 'agy-pick))
            targets))
    (when (executable-find "codex")
      (push (cons "codex: Resume latest session (codex exec resume --last)"
                  (list :kind 'codex-latest))
            targets)
      (push (cons "codex: Resume session by ID... (codex exec resume <id>)"
                  (list :kind 'codex-id))
            targets))
    (nreverse targets)))

(defun my/agent-send-prompt (&optional choose-target)
  "Ask for a prompt, attach the selected region (or current line), and send to an agent.
Supports injecting directly into a running `vterm' buffer or continuing a
session via `agy' or `codex' CLI.
Pass prefix arg C-u (CHOOSE-TARGET) to always open the target picker."
  (interactive "P")
  (let* ((ctx (my/agent-capture-context))
         (instruction (read-string
                       (format "Prompt for agent (%s): " (plist-get ctx :range))
                       nil 'my/agent-prompt-history)))
    (when (string-empty-p (string-trim instruction))
      (user-error "Prompt cannot be empty"))
    (let* ((full-prompt (my/agent-format-prompt instruction ctx))
           (targets (my/agent-target-candidates))
           (spec
            (cond
             ((null targets)
              (user-error "No live terminal buffer and neither `agy' nor `codex' found in PATH"))
             ((and (not choose-target) my/agent-default-target)
              (or (cl-some (lambda (item)
                             (when (eq (plist-get (cdr item) :kind) my/agent-default-target)
                               (cdr item)))
                           targets)
                  (cdr (car targets))))
             ((= (length targets) 1)
              (cdr (car targets)))
             (t
              (let* ((table (lambda (string pred action)
                              (if (eq action 'metadata)
                                  '(metadata (display-sort-function . identity)
                                             (cycle-sort-function . identity))
                                (complete-with-action action targets string pred))))
                     (choice (completing-read "Send prompt to: " table nil t)))
                (cdr (assoc choice targets)))))))
      (pcase (plist-get spec :kind)
        ('terminal
         (my/agent-send-to-terminal (plist-get spec :buffer) full-prompt))
        ('agy-latest
         (my/agent-run-cli "agy (latest)"
                           (plist-get ctx :dir)
                           (list "agy" "--continue" (concat "--print=" full-prompt))))
        ('agy-pick
         (let ((conv-id (my/agent-pick-agy-conversation)))
           (my/agent-run-cli (format "agy (%s)" (substring conv-id 0 8))
                             (plist-get ctx :dir)
                             (list "agy"
                                   (concat "--conversation=" conv-id)
                                   (concat "--print=" full-prompt)))))
        ('codex-latest
         (my/agent-run-cli "codex (latest)"
                           (plist-get ctx :dir)
                           (list "codex" "exec" "resume" "--last" full-prompt)))
        ('codex-id
         (let ((session-id (string-trim (read-string "Codex session ID: "))))
           (when (string-empty-p session-id)
             (user-error "Session ID cannot be empty"))
           (my/agent-run-cli (format "codex (%s)" session-id)
                             (plist-get ctx :dir)
                             (list "codex" "exec" "resume" session-id full-prompt))))))))

(keymap-global-set "M-a" #'my/agent-send-prompt)

;;; ----------------------------------------------------------------------------
;;; 10. Command Palette (Alt+m -> my/commands)
;;; ----------------------------------------------------------------------------

(defvar my/command-list
  '(;; AI Agents (agy / codex)
    ("Agent: Send prompt + selection/line (agy / codex / vterm)"   . my/agent-send-prompt)
    ;; Git & vdiff (centralized under Alt+m so no extra global shortcuts are needed)
    ("Git (Repo): Changed files (status) -> HEAD vs. working tree" . my/vdiff-git-status)
    ("Git (Branch): All commits -> details & files -> diff"        . my/vdiff-git-branch-history)
    ("Git (File): Pick commit -> historical vs. current file"      . my/vdiff-git-history)
    ("Git (File): Pick commit -> changes of that commit"           . my/vdiff-git-commit)
    ("vdiff: Compare two files"                                    . vdiff-files)
    ("vdiff: Compare two open buffers"                             . vdiff-buffers)
    ;; Terminal
    ("Terminal: Open terminal (vterm)"                             . my/open-terminal)
    ("Terminal: Toggle output browsing/copy mode (vterm)"          . vterm-copy-mode)
    ("Terminal: Paste clipboard image as temp file path (vterm)"   . my/vterm-paste-clipboard-image-path)
    ;; Files & Explorer
    ("Files: Toggle file explorer sidebar"                         . my/toggle-file-explorer)
    ("Files: Find resource in project/directory"                   . my/eclipse-open-resource)
    ("Files: Open file at point"                                   . my/find-file-at-point)
    ("Files: Save all modified buffers"                            . save-some-buffers)
    ;; Search & Navigation
    ("Search: Filter all lines in current buffer"                  . my/search-lines-in-buffer)
    ("Search: Search across project (grep)"                        . project-find-regexp)
    ("Search: Search & replace in current file"                    . query-replace)
    ("Navigation: Jump to last edit location"                      . my/goto-last-edit-location)
    ("Navigation: Open URL, file, or go to definition"             . my/open-file-or-definition)
    ("Navigation: Go to definition"                                . xref-find-definitions)
    ("Navigation: Go to line number"                               . goto-line)
    ;; Editor
    ("Editor: Format / indent entire buffer"                       . my/eclipse-format-buffer)
    ("Editor: Duplicate current line"                              . my/duplicate-line)
    ("Editor: Toggle comment on line/region"                       . comment-line)
    ;; Packages
    ("Packages: Install missing MELPA packages"                    . my/ensure-packages))
  "Commands exposed in `my/commands' (Alt+m).")

(defun my/format-shortcut (cmd)
  "Return a human-readable global shortcut string for CMD, or nil if unbound."
  (let ((keys (where-is-internal cmd (current-global-map) t)))
    (when keys
      (let ((desc (key-description keys)))
        (setq desc (replace-regexp-in-string "C-" "Ctrl+" desc t t))
        (setq desc (replace-regexp-in-string "M-" "Alt+" desc t t))
        (setq desc (replace-regexp-in-string "<f\\([0-9]+\\)>" "F\\1" desc))
        desc))))

(defun my/commands ()
  "Open a live-filtered palette of all tools and commands configured in init.el."
  (interactive)
  (let* ((candidates
          (mapcar (lambda (item)
                    (let* ((label (car item))
                           (cmd (cdr item))
                           (shortcut (my/format-shortcut cmd))
                           (display (if shortcut
                                        (format "%-58s [%s]" label shortcut)
                                      label)))
                      (cons display cmd)))
                  my/command-list))
         (table (lambda (string pred action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action candidates string pred))))
         (choice (completing-read "Run command (init.el): " table nil t))
         (cmd (cdr (assoc choice candidates))))
    (when cmd
      (when (and (memq cmd '(vdiff-files vdiff-buffers))
                 (not (fboundp cmd)))
        (require 'vdiff))
      (call-interactively cmd))))

(keymap-global-set "M-m" #'my/commands)

;;; ----------------------------------------------------------------------------
;;; 11. Machine-Local Overrides (~/.emacs.d/local.el, outside Git)
;;; ----------------------------------------------------------------------------

(let ((local-config (expand-file-name "local.el" user-emacs-directory)))
  (when (file-exists-p local-config)
    (load local-config nil 'nomessage)))

;;; init.el ends here
