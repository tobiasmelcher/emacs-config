;;; rg-results.el --- Streaming, grouped ripgrep results -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'xref)

(cl-defstruct (my/rg-group (:constructor my/rg-group-create))
  path heading arrow count-overlay body tail (count 0))
(cl-defstruct (my/rg-hit (:constructor my/rg-hit-create))
  path line column)

(defvar-local my/rg-results--groups nil)
(defvar-local my/rg-results--pending "")
(defvar-local my/rg-results--timer nil)
(defvar-local my/rg-results--process nil)
(defvar-local my/rg-results--stderr nil)
(defvar-local my/rg-results--command nil)
(defvar-local my/rg-results--pattern nil)
(defvar-local my/rg-results--scope nil)
(defvar-local my/rg-results--count 0)
(defvar-local my/rg-results--done nil)
(defvar-local my/rg-results--error nil)
(defvar-local my/rg-results--status "running")

(defvar my/rg-results-mode-map nil)
;; Rebuild on reload as well, including upgrades from the former grep-mode UI.
(setq my/rg-results-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "RET") #'my/rg-results-open)
    (define-key map [mouse-2] #'my/rg-results-mouse-open)
    (define-key map [follow-link] 'mouse-face)
    (define-key map (kbd "TAB") #'my/rg-results-toggle-group)
    (define-key map (kbd "n") #'my/rg-results-next)
    (define-key map (kbd "p") #'my/rg-results-previous)
    (define-key map (kbd "g") #'my/rg-results-rerun)
    (define-key map (kbd "C-c C-k") #'my/rg-results-cancel)
    (define-key map (kbd "w") #'my/rg-results-copy-path)
    map))

(define-derived-mode my/rg-results-mode special-mode "Ripgrep"
  "Grouped ripgrep results, updated incrementally while searching.
RET opens a match (or toggles a heading), TAB folds a group, n/p move
between visible results, w copies the full path, g reruns, C-c C-k cancels."
  (setq-local truncate-lines t)
  (setq-local next-error-function #'my/rg-results-next-error)
  (setq-local my/rg-results--groups (make-hash-table :test #'equal))
  (add-to-invisibility-spec '(my/rg-results))
  (when (fboundp 'display-line-numbers-mode) (display-line-numbers-mode -1))
  (add-hook 'kill-buffer-hook #'my/rg-results--dispose nil t))

(defun my/rg-results--dispose ()
  "Release timers, processes and private stderr buffers for this search."
  (when (timerp my/rg-results--timer) (cancel-timer my/rg-results--timer))
  (setq my/rg-results--timer nil)
  (when (processp my/rg-results--process)
    (set-process-filter my/rg-results--process #'ignore)
    (set-process-sentinel my/rg-results--process #'ignore)
    (when (process-live-p my/rg-results--process)
      (delete-process my/rg-results--process)))
  (when (buffer-live-p my/rg-results--stderr)
    (let ((process (get-buffer-process my/rg-results--stderr)))
      (when (process-live-p process) (delete-process process)))
    (kill-buffer my/rg-results--stderr))
  (setq my/rg-results--stderr nil))

(defun my/rg-results--header ()
  "Refresh live counts without modifying any result text."
  (setq header-line-format
        (propertize
         (format " %s | %d matches in %d files | %s | %s"
                 (truncate-string-to-width my/rg-results--pattern 40 nil nil "…")
                 my/rg-results--count (hash-table-count my/rg-results--groups)
                 my/rg-results--status
                 (truncate-string-to-width (abbreviate-file-name default-directory)
                                           40 nil nil "…"))
         'help-echo (format "Pattern: %s\nRoot: %s\n%s"
                            my/rg-results--pattern default-directory my/rg-results--scope))))

(defun my/rg-results--json-text (value &optional filename)
  "Decode an rg JSON text-or-bytes VALUE, including non-UTF-8 FILENAMEs."
  (or (alist-get 'text value)
      (decode-coding-string (base64-decode-string (alist-get 'bytes value))
                            (if filename file-name-coding-system 'utf-8-unix))))

(defun my/rg-results--column (text byte)
  "Convert ripgrep's UTF-8 BYTE offset into a character offset in TEXT."
  (length (decode-coding-string
           (substring (encode-coding-string text 'utf-8-unix) 0 byte) 'utf-8-unix)))

(defun my/rg-results--short-directory (directory)
  "Shorten DIRECTORY in the middle, retaining root and trailing components."
  (if (<= (string-width directory) 80) directory
    (concat (truncate-string-to-width directory 25) "…/"
            (substring directory (max 25 (- (length directory) 50))))))

(defun my/rg-results--group (path)
  "Find or append a group for PATH, keeping the basename visible first."
  (or (gethash path my/rg-results--groups)
      (let* ((full (expand-file-name path default-directory))
             (group (my/rg-group-create :path full))
             (directory (or (file-name-directory path) "./")))
        (goto-char (point-max))
        (insert "\n")
        (setf (my/rg-group-heading group) (copy-marker (point)))
        (insert (propertize (concat "▾ " (file-name-nondirectory path))
                            'face 'font-lock-function-name-face))
        (let ((count-position (point)))
          (insert "\n  " (propertize (my/rg-results--short-directory directory)
                                      'face 'shadow) "\n")
          (setf (my/rg-group-arrow group)
                (make-overlay (my/rg-group-heading group)
                              (1+ (my/rg-group-heading group)))
                (my/rg-group-count-overlay group) (make-overlay count-position count-position)))
        (add-text-properties (my/rg-group-heading group) (point)
                             (list 'my/rg-group group 'help-echo full
                                   'mouse-face 'highlight))
        (set-marker-insertion-type (my/rg-group-heading group) t)
        (setf (my/rg-group-body group) (make-overlay (point) (point))
              (my/rg-group-tail group) (copy-marker (point)))
        (puthash path group my/rg-results--groups)
        group)))

(defun my/rg-results--match (data)
  "Insert one JSON match DATA into its group, highlighting all submatches."
  (let* ((path (my/rg-results--json-text (alist-get 'path data) t))
         (group (my/rg-results--group path))
         (raw (my/rg-results--json-text (alist-get 'lines data)))
         (text (string-trim-right raw "[\r\n]+"))
         (submatches (alist-get 'submatches data))
         (line (alist-get 'line_number data))
         (hit (my/rg-hit-create :path (my/rg-group-path group) :line line
                                :column (my/rg-results--column
                                         raw (alist-get 'start (car submatches)))))
         (body (my/rg-group-body group))
         (body-start (overlay-start body)))
    (goto-char (my/rg-group-tail group))
    (let ((start (point)))
      (insert (propertize (format "%6d  " line) 'face 'shadow))
      (let ((code-start (point)))
        (insert text)
        (dolist (match submatches)
          (let ((from (min (length text)
                           (my/rg-results--column raw (alist-get 'start match))))
                (to (min (length text)
                         (my/rg-results--column raw (alist-get 'end match)))))
            (add-face-text-property (+ code-start from) (+ code-start to) 'match))))
      (insert "\n")
      (add-text-properties start (point)
                           (list 'my/rg-hit hit 'my/rg-group group
                                 'help-echo (format "%s:%d" (my/rg-group-path group) line)
                                 'mouse-face 'highlight)))
    (set-marker (my/rg-group-tail group) (point))
    (move-overlay body body-start (point))
    (cl-incf (my/rg-group-count group) (length submatches))
    (cl-incf my/rg-results--count (length submatches))
    (overlay-put (my/rg-group-count-overlay group) 'after-string
                 (propertize (format " — %d matches" (my/rg-group-count group)) 'face 'shadow))))

(defun my/rg-results--record (record)
  "Consume a complete JSON RECORD; retain parse errors for the status area."
  (condition-case error
      (let ((event (json-parse-string record :object-type 'alist :array-type 'list)))
        (when (equal (alist-get 'type event) "match")
          (my/rg-results--match (alist-get 'data event))))
    (error (setq my/rg-results--error (error-message-string error)))))

(defun my/rg-results--schedule ()
  "Schedule a small UI batch, without waiting for process completion."
  (unless (timerp my/rg-results--timer)
    (setq my/rg-results--timer
          (run-at-time 0.03 nil #'my/rg-results--flush (current-buffer)))))

(defun my/rg-results--filter (process chunk)
  "Queue a streamed CHUNK from PROCESS; partial JSON records stay buffered."
  (when (buffer-live-p (process-buffer process))
    (with-current-buffer (process-buffer process)
      (when (eq process my/rg-results--process)
        (setq my/rg-results--pending (concat my/rg-results--pending chunk))
        (my/rg-results--schedule)))))

(defun my/rg-results--sentinel (process event)
  "Record PROCESS completion EVENT; finish only after queued records render."
  (when (and (memq (process-status process) '(exit signal))
             (buffer-live-p (process-buffer process)))
    (with-current-buffer (process-buffer process)
      (when (eq process my/rg-results--process)
        (setq my/rg-results--done
              (list (if (eq (process-status process) 'exit)
                        (process-exit-status process) 'signal)
                    event))
        (my/rg-results--schedule)))))

(defun my/rg-results--finish ()
  "Show completion/no-match/error status after all available records render."
  (let* ((code (car my/rg-results--done))
         (stderr (when (buffer-live-p my/rg-results--stderr)
                   (with-current-buffer my/rg-results--stderr (buffer-string))))
         (error (or my/rg-results--error
                    (and (not (memq code '(0 1 cancelled)))
                         (if (string-empty-p (or stderr ""))
                             (cadr my/rg-results--done) stderr)))))
    (setq my/rg-results--status
          (cond (error "failed") ((eq code 'cancelled) "cancelled")
                ((zerop my/rg-results--count) "no matches") (t "finished")))
    (goto-char (point-max))
    (insert (propertize
             (concat "\n" (cond (error (concat "Ripgrep failed: " (string-trim error)))
                                  ((eq code 'cancelled) "Search cancelled; partial results retained.")
                                  ((zerop my/rg-results--count)
                                   "No matches. Check the directory, file globs and ignore settings.")
                                  (t "Search finished.")) "\n")
             'face (if error 'error 'shadow)))
    (my/rg-results--dispose)))

(defun my/rg-results--flush (buffer)
  "Render at most 200 queued records in BUFFER, then yield to Emacs.
Only append to groups; never rebuild the list or reset folding/scroll state."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (timerp my/rg-results--timer) (cancel-timer my/rg-results--timer))
      (setq my/rg-results--timer nil)
      (let ((inhibit-read-only t)
            (windows (mapcar (lambda (window)
                               (cons window (copy-marker (window-start window) t)))
                             (get-buffer-window-list buffer nil t)))
            (consumed 0) (count 0) newline)
        (unwind-protect
            (save-excursion
              (while (and (< count 200)
                          (setq newline (string-match "\n" my/rg-results--pending consumed)))
                (my/rg-results--record (substring my/rg-results--pending consumed newline))
                (setq consumed (1+ newline) count (1+ count)))
              (setq my/rg-results--pending (substring my/rg-results--pending consumed))
              (cond
               ((string-match-p "\n" my/rg-results--pending) (my/rg-results--schedule))
               ((and my/rg-results--done (equal my/rg-results--status "running"))
                (unless (string-empty-p my/rg-results--pending)
                  ;; Cancellation may cut a JSON record in half; keep complete
                  ;; matches, but do not report that expected truncation as error.
                  (unless (eq (car my/rg-results--done) 'cancelled)
                    (my/rg-results--record my/rg-results--pending))
                  (setq my/rg-results--pending ""))
                (my/rg-results--finish)))
              (my/rg-results--header))
          (dolist (entry windows)
            (when (window-live-p (car entry))
              (set-window-start (car entry) (cdr entry) t))
            (set-marker (cdr entry) nil)))))))

(defun my/rg-results-start (command directory pattern scope)
  "Start streaming COMMAND in DIRECTORY, describing PATTERN and SCOPE.
COMMAND is an argv list, never interpreted by a shell. Return the result buffer."
  (let ((buffer (get-buffer-create "*ripgrep*")))
    (with-current-buffer buffer
      (when (derived-mode-p 'my/rg-results-mode) (my/rg-results--dispose))
      (let ((inhibit-read-only t))
        (remove-overlays)
        (erase-buffer))
      (my/rg-results-mode)
      (setq default-directory directory
            my/rg-results--command command my/rg-results--pattern pattern
            my/rg-results--scope scope)
      (let ((inhibit-read-only t))
        (insert (propertize (concat "Root: " directory "\n" scope "\n") 'face 'shadow)))
      (goto-char (point-min))
      (my/rg-results--header)
      (setq my/rg-results--stderr (generate-new-buffer " *ripgrep stderr*"))
      (condition-case error
          (setq my/rg-results--process
                (make-process :name "ripgrep" :buffer buffer :command command
                              :connection-type 'pipe :coding 'utf-8-unix :noquery t
                              :stderr my/rg-results--stderr
                              :filter #'my/rg-results--filter
                              :sentinel #'my/rg-results--sentinel))
        (error (setq my/rg-results--error (error-message-string error)
                     my/rg-results--done '(2 "Unable to start ripgrep"))
               (my/rg-results--flush buffer))))
    (setq next-error-last-buffer buffer)
    (pop-to-buffer buffer)
    buffer))

(defun my/rg-results--group-at-point ()
  "Return the group at point, or signal a helpful error."
  (or (get-text-property (point) 'my/rg-group)
      (user-error "Move to a file heading or a match first")))

(defun my/rg-results-toggle-group ()
  "Collapse or expand the current file group without stopping streaming."
  (interactive)
  (let* ((group (my/rg-results--group-at-point))
         (body (my/rg-group-body group))
         (hide (not (overlay-get body 'invisible))))
    (overlay-put body 'invisible (and hide 'my/rg-results))
    (overlay-put (my/rg-group-arrow group) 'display (if hide "▸" "▾"))
    (when hide (goto-char (my/rg-group-heading group)))))

(defun my/rg-results-open ()
  "Open the match at point, or fold/unfold its file heading."
  (interactive)
  (let ((hit (get-text-property (point) 'my/rg-hit)))
    (if (not hit) (my/rg-results-toggle-group)
      (xref-push-marker-stack)
      (find-file-other-window (my/rg-hit-path hit))
      (widen)
      (goto-char (point-min))
      (forward-line (1- (my/rg-hit-line hit)))
      (forward-char (min (my/rg-hit-column hit) (- (line-end-position) (point)))))))

(defun my/rg-results-mouse-open (event)
  "Open or toggle the result clicked with mouse EVENT."
  (interactive "e")
  (mouse-set-point event)
  (my/rg-results-open))

(defun my/rg-results-copy-path ()
  "Copy the current group's full path and display it in the minibuffer."
  (interactive)
  (let ((path (my/rg-group-path (my/rg-results--group-at-point))))
    (kill-new path)
    (message "%s" path)))

(defun my/rg-results--move (n)
  "Move N matches, skipping headings and collapsed groups."
  (let ((direction (if (< n 0) -1 1)))
    (dotimes (_ (abs n))
      (let ((position (if (< direction 0)
                          (min (point-max) (1+ (line-beginning-position)))
                        (point)))
            found)
        (while (and (not found)
                    (setq position
                          (if (> direction 0)
                              (next-single-property-change position 'my/rg-hit)
                            (previous-single-property-change position 'my/rg-hit))))
          (let ((candidate (if (> direction 0) position (max (point-min) (1- position)))))
            (when (and (get-text-property candidate 'my/rg-hit) (not (invisible-p candidate)))
              (goto-char candidate)
              (beginning-of-line)
              (setq found t))))
        (unless found (user-error "No more visible ripgrep matches"))))))

(defun my/rg-results-next ()
  "Move to the next visible match."
  (interactive) (my/rg-results--move 1))
(defun my/rg-results-previous ()
  "Move to the previous visible match."
  (interactive) (my/rg-results--move -1))

(defun my/rg-results-next-error (n reset)
  "Visit the Nth next result; RESET starts at the beginning of the list."
  (when reset (goto-char (point-min)))
  (my/rg-results--move n)
  (my/rg-results-open))

(defun my/rg-results-cancel ()
  "Cancel the current process, retaining matches already received."
  (interactive)
  (unless (equal my/rg-results--status "running") (user-error "Search is not running"))
  (when (processp my/rg-results--process)
    (set-process-filter my/rg-results--process #'ignore)
    (set-process-sentinel my/rg-results--process #'ignore)
    (when (process-live-p my/rg-results--process) (delete-process my/rg-results--process)))
  (setq my/rg-results--done '(cancelled "cancelled"))
  (my/rg-results--schedule))

(defun my/rg-results-rerun ()
  "Rerun this search with exactly the same directory and options."
  (interactive)
  (my/rg-results-start my/rg-results--command default-directory
                       my/rg-results--pattern my/rg-results--scope))

(provide 'rg-results)
;;; rg-results.el ends here
