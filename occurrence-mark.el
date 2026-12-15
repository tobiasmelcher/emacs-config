;;; occurrence-mark.el --- Lightweight cursor occurrence marking -*- lexical-binding: t; -*-

(defgroup my/occurrence-mark nil
  "Highlight the word or identifier under the cursor."
  :group 'convenience)

(defcustom my/occurrence-mark-idle-delay 0.06
  "Idle seconds before updating occurrence highlights.
Set this before enabling `my/global-occurrence-mark-mode'."
  :type 'number)

(defface my/occurrence-mark-face
  '((t (:inherit lazy-highlight)))
  "Face for exact occurrences of the token under the cursor."
  :group 'my/occurrence-mark)

(defvar my/occurrence-mark--timer nil)
(defvar my/occurrence-mark-mode)
(defvar-local my/occurrence-mark--overlays nil)
(defvar-local my/occurrence-mark--state nil)

(defun my/occurrence-mark--clear ()
  "Remove this buffer's occurrence highlights and cached state."
  (mapc #'delete-overlay my/occurrence-mark--overlays)
  (setq my/occurrence-mark--overlays nil
        my/occurrence-mark--state nil))

(defun my/occurrence-mark--token ()
  "Return the syntax-table word or symbol strictly under point.
Whitespace, punctuation and end of buffer do not select the preceding word."
  (when (and (char-after) (memq (char-syntax (char-after)) '(?w ?_)))
    (save-excursion
      (skip-syntax-backward "w_")
      (let ((beg (point)))
        (skip-syntax-forward "w_")
        (buffer-substring-no-properties beg (point))))))

(defun my/occurrence-mark--update ()
  "Refresh occurrences in visible portions of the selected buffer.
Only visible text is searched, never the entire document.  All windows
showing the buffer are covered, and scrolling invalidates the cache."
  (unless (active-minibuffer-window)
    (let ((window (selected-window)))
      (with-current-buffer (window-buffer window)
        (when my/occurrence-mark-mode
          (save-excursion
            (goto-char (window-point window))
            (let* ((token (unless (or (use-region-p) (bound-and-true-p isearch-mode))
                            (my/occurrence-mark--token)))
                   (ranges (mapcar
                            (lambda (win)
                              (cons (max (point-min) (window-start win))
                                    (min (point-max) (window-end win t))))
                            (get-buffer-window-list (current-buffer) nil t)))
                   (state (list token (buffer-chars-modified-tick)
                                (syntax-table) ranges)))
              (unless (equal state my/occurrence-mark--state)
                (my/occurrence-mark--clear)
                (setq my/occurrence-mark--state state)
                (when token
                  (let ((regexp (concat "\\_<" (regexp-quote token) "\\_>"))
                        (case-fold-search nil)
                        (seen (make-hash-table :test 'eql)))
                    (save-match-data
                      (dolist (range ranges)
                        (goto-char (car range))
                        ;; Include a token crossing the top viewport edge.
                        (skip-syntax-backward "w_")
                        (let ((end (save-excursion
                                     (goto-char (cdr range))
                                     (skip-syntax-forward "w_")
                                     (point))))
                          (while (re-search-forward regexp end t)
                            (let ((beg (match-beginning 0)))
                              (unless (gethash beg seen)
                                (puthash beg t seen)
                                (let ((overlay (make-overlay beg (match-end 0))))
                                  (overlay-put overlay 'face 'my/occurrence-mark-face)
                                  (overlay-put overlay 'priority 1)
                                  (push overlay my/occurrence-mark--overlays))))))))))))))))))

(define-minor-mode my/occurrence-mark-mode
  "Mark exact occurrences of the word or identifier under the cursor.
Highlights are lazy: only visible portions of the document need overlays.
Disable this mode in a buffer to opt out."
  :lighter nil
  (if my/occurrence-mark-mode
      (add-hook 'change-major-mode-hook #'my/occurrence-mark--clear nil t)
    (remove-hook 'change-major-mode-hook #'my/occurrence-mark--clear t)
    (my/occurrence-mark--clear)))

(defun my/occurrence-mark--turn-on ()
  "Enable occurrence marking in source and text buffers, not terminals or menus."
  (when (and (not (minibufferp)) (derived-mode-p 'prog-mode 'text-mode))
    (my/occurrence-mark-mode 1)))

(define-globalized-minor-mode my/global-occurrence-mark-mode
  my/occurrence-mark-mode my/occurrence-mark--turn-on
  :group 'my/occurrence-mark
  (when (timerp my/occurrence-mark--timer)
    (cancel-timer my/occurrence-mark--timer))
  (setq my/occurrence-mark--timer
        (when my/global-occurrence-mark-mode
          (run-with-idle-timer my/occurrence-mark-idle-delay t
                               #'my/occurrence-mark--update))))

(provide 'occurrence-mark)
;;; occurrence-mark.el ends here
