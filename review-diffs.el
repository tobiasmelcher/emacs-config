;;; review-diffs.el --- Review arbitrary before/after pairs -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'tabulated-list)

(defun my/review-diff-source-buffer (source label side)
  "Copy SOURCE into a fresh read-only buffer for LABEL and SIDE.
SOURCE is a filename, a live buffer, (:text STRING), or nil (empty).
Neither visiting buffers nor source files are modified."
  (let ((buf (generate-new-buffer (format "*review:%s:%s*" side label))))
    (condition-case err
        (with-current-buffer buf
          (cond
           ((null source))
           ((bufferp source)
            (unless (buffer-live-p source) (error "Source buffer is no longer live"))
            (insert-buffer-substring source))
           ((stringp source) (insert-file-contents source))
           ((and (listp source) (stringp (plist-get source :text)))
            (insert (plist-get source :text)))
           (t (error "Invalid diff source: %S" source)))
          ;; Use the logical filename rather than a temporary snapshot's suffix.
          (let ((buffer-file-name label))
            (set-auto-mode))
          (goto-char (point-min))
          (set-buffer-modified-p nil)
          (read-only-mode 1)
          buf)
      (error (kill-buffer buf) (signal (car err) (cdr err))))))

(defun my/review-diff-open (entry)
  "Open arbitrary ENTRY's before and after sources in vdiff."
  (require 'vdiff)
  (let ((before nil) (after nil) (started nil)
        (label (plist-get entry :label)))
    (unwind-protect
        (progn
          (setq before (my/review-diff-source-buffer (plist-get entry :before) label "before")
                after (my/review-diff-source-buffer (plist-get entry :after) label "after"))
          (vdiff-buffers before after nil
                         (lambda (a b)
                           (when (buffer-live-p a) (kill-buffer a))
                           (when (buffer-live-p b) (kill-buffer b)))
                         t nil)
          (setq started t))
      (unless started
        (when (buffer-live-p before) (kill-buffer before))
        (when (buffer-live-p after) (kill-buffer after))))))

(defun my/review-diffs-at-point ()
  "Open the selected arbitrary comparison."
  (interactive)
  (let ((entry (tabulated-list-get-id)))
    (unless entry (user-error "No comparison on this line"))
    (my/review-diff-open entry)))

(defun my/review-diffs-mouse (event)
  "Open the comparison clicked in EVENT."
  (interactive "e")
  (mouse-set-point event)
  (when (tabulated-list-get-id) (my/review-diffs-at-point)))

(defvar-keymap my/review-diffs-mode-map
  :parent tabulated-list-mode-map
  "RET" #'my/review-diffs-at-point
  "<mouse-1>" #'my/review-diffs-mouse
  "n" #'next-line
  "p" #'previous-line)

(define-derived-mode my/review-diffs-mode tabulated-list-mode "Review-Diffs"
  "Browse arbitrary comparisons, independent of Git or repository boundaries."
  (setq tabulated-list-format [("Comparison" 0 t)]
        tabulated-list-padding 2
        header-line-format " RET/click: vdiff | Q in vdiff: return | n/p: navigate | q: close")
  (tabulated-list-init-header))

(defun my/agent-review-diffs (title entries)
  "Show ENTRIES as a persistent arbitrary-diff list named TITLE.
Each entry is (:label FILENAME :before SOURCE :after SOURCE).
SOURCE is a filename (use absolute paths from emacsclient), a live buffer,
(:text STRING), or nil for an empty side.  No Git repository is needed.
Use snapshots or inline text for session-specific or historical comparisons.
All comparisons are read-only copies; original files/buffers are untouched.
File sources are read when selected, so retain snapshots while reviewing."
  (dolist (entry entries)
    (unless (stringp (plist-get entry :label))
      (user-error "Each comparison needs a string :label")))
  (let ((buf (get-buffer-create (format "*review-diffs:%s*" title))))
    (with-current-buffer buf
      (my/review-diffs-mode)
      (setq tabulated-list-entries
            (mapcar (lambda (entry) (list entry (vector (plist-get entry :label)))) entries))
      (tabulated-list-print)
      (goto-char (point-min)))
    (switch-to-buffer buf)
    (when (display-graphic-p)
      (raise-frame)
      (select-frame-set-input-focus (selected-frame)))
    (buffer-name buf)))

(provide 'review-diffs)
;;; review-diffs.el ends here
