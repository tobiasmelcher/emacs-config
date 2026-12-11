;;; rg-results-tests.el --- Streaming grouped-result regressions -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path (expand-file-name ".." (file-name-directory load-file-name)))
(require 'rg-results)

(defun my/rg-test-record (path line text &optional ranges)
  "Encode a streamed rg match for PATH, LINE, TEXT and byte RANGES."
  (concat
   (json-encode
    `((type . "match")
      (data . ((path . ((text . ,path))) (line_number . ,line)
               (lines . ((text . ,text)))
               (submatches . ,(vconcat
                               (mapcar (lambda (range)
                                         `((start . ,(car range)) (end . ,(cdr range))))
                                       (or ranges '((0 . 1))))))))))
   "\n"))

(defmacro my/rg-test-results (&rest body)
  "Run BODY in an initialized private results buffer."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (my/rg-results-mode)
     (setq my/rg-results--pattern "needle" my/rg-results--scope "Files: all")
     ,@body))

(defun my/rg-test-feed (chunk)
  "Queue CHUNK and render a single batch deterministically."
  (setq my/rg-results--pending (concat my/rg-results--pending chunk))
  (my/rg-results--flush (current-buffer)))

(ert-deftest my/rg-results-stream-partial-json-before-completion ()
  (my/rg-test-results
    (let* ((record (my/rg-test-record "src/First.java" 7 "needle\n" '((0 . 6))))
           (process (make-pipe-process :name "rg-test" :buffer (current-buffer) :noquery t)))
      (setq my/rg-results--process process)
      (my/rg-results--filter process (substring record 0 20))
      (my/rg-results--flush (current-buffer))
      (should (= my/rg-results--count 0))
      (should (equal my/rg-results--pending (substring record 0 20)))
      (my/rg-results--filter process (substring record 20))
      (my/rg-results--flush (current-buffer))
      (should (= my/rg-results--count 1))
      (should (process-live-p process))
      (should (equal my/rg-results--status "running"))
      (should (string-match-p "First.java" (buffer-string)))
      (should (string-match-p "7  needle" (buffer-string)))
      (should (string-empty-p my/rg-results--pending)))))

(ert-deftest my/rg-results-basename-first-counts-and-full-path ()
  (my/rg-test-results
    (let ((path "very/long/directory/tree/src/Same.java"))
      (my/rg-test-feed (my/rg-test-record path 1 "needle needle\n" '((0 . 6) (7 . 13))))
      (let* ((group (gethash path my/rg-results--groups))
             (heading (my/rg-group-heading group))
             (count (my/rg-group-count-overlay group)))
        (goto-char heading)
        (should (equal (buffer-substring-no-properties (line-beginning-position)
                                                       (line-end-position)) "▾ Same.java"))
        (should (= (overlay-start count) (line-end-position)))
        (should (equal (overlay-get count 'after-string) " — 2 matches"))
        (should (= my/rg-results--count 2))
        (should (equal (get-text-property (point) 'help-echo)
                       (expand-file-name path default-directory)))
        (my/rg-results-copy-path)
        (should (equal (current-kill 0) (my/rg-group-path group)))))
    (my/rg-test-feed (my/rg-test-record "other/Same.java" 2 "needle\n" '((0 . 6))))
    (should (= (hash-table-count my/rg-results--groups) 2))
    (should (= my/rg-results--count 3))))

(ert-deftest my/rg-results-unicode-highlighting-and-character-columns ()
  (my/rg-test-results
    (my/rg-test-feed (my/rg-test-record "α.java" 12 "α\tneedle needle\r\n" '((3 . 9) (10 . 16))))
    (goto-char (point-min))
    (my/rg-results-next)
    (let ((hit (get-text-property (point) 'my/rg-hit)))
      (should (= (my/rg-hit-column hit) 2))
      (should (= (my/rg-hit-line hit) 12)))
    (search-forward "needle")
    (should (eq 'match (get-text-property (1- (point)) 'face)))
    (search-forward "needle")
    (should (eq 'match (get-text-property (1- (point)) 'face)))
    (should-not (string-match-p "\r" (buffer-string)))))

(ert-deftest my/rg-results-folding-survives-interleaved-streaming ()
  (my/rg-test-results
    (my/rg-test-feed (concat (my/rg-test-record "one/A.java" 1 "a\n")
                            (my/rg-test-record "two/B.java" 2 "b\n")))
    (let ((first (gethash "one/A.java" my/rg-results--groups))
          (second (gethash "two/B.java" my/rg-results--groups)))
      (goto-char (my/rg-group-heading first))
      (my/rg-results-toggle-group)
      (let ((position (copy-marker (point))))
        (my/rg-test-feed (concat (my/rg-test-record "one/A.java" 3 "c\n")
                                (my/rg-test-record "two/B.java" 4 "d\n")))
        (should (= (point) position)))
      (should (overlay-get (my/rg-group-body first) 'invisible))
      (should (= (my/rg-group-count first) 2))
      (should (= (my/rg-group-count second) 2))
      (should (equal (overlay-get (my/rg-group-arrow first) 'display) "▸"))
      (my/rg-results-next)
      (should (= (my/rg-hit-line (get-text-property (point) 'my/rg-hit)) 2))
      (my/rg-results-next)
      (should (= (my/rg-hit-line (get-text-property (point) 'my/rg-hit)) 4))
      (my/rg-results-previous)
      (should (= (my/rg-hit-line (get-text-property (point) 'my/rg-hit)) 2))
      (should-error (my/rg-results-previous) :type 'user-error)
      (goto-char (my/rg-group-heading first))
      (my/rg-results-toggle-group)
      (my/rg-results-next)
      (should (= (my/rg-hit-line (get-text-property (point) 'my/rg-hit)) 1))
      (my/rg-results-next)
      (should (= (my/rg-hit-line (get-text-property (point) 'my/rg-hit)) 3)))))

(ert-deftest my/rg-results-yields-between-batches-and-finishes-after-rendering ()
  (my/rg-test-results
    (setq my/rg-results--pending
          (mapconcat (lambda (line) (my/rg-test-record "A.java" line "x\n"))
                     (number-sequence 1 205) "")
          my/rg-results--done '(0 "finished"))
    (my/rg-results--flush (current-buffer))
    (should (= my/rg-results--count 200))
    (should (equal my/rg-results--status "running"))
    (should (timerp my/rg-results--timer))
    (my/rg-results--flush (current-buffer))
    (should (= my/rg-results--count 205))
    (should (equal my/rg-results--status "finished"))
    (should-not my/rg-results--timer)
    (should (string-match-p "205 matches in 1 files" header-line-format))))

(ert-deftest my/rg-results-cancel-keeps-partial-results ()
  (my/rg-test-results
    (setq my/rg-results--process
          (make-pipe-process :name "rg-cancel-test" :buffer (current-buffer) :noquery t))
    (my/rg-test-feed (my/rg-test-record "A.java" 1 "x\n"))
    (setq my/rg-results--pending "{\"type\":\"match\"")
    (my/rg-results-cancel)
    (my/rg-results--flush (current-buffer))
    (should (equal my/rg-results--status "cancelled"))
    (should (= my/rg-results--count 1))
    (should (string-match-p "partial results retained" (buffer-string)))))

(ert-deftest my/rg-results-errors-and-trailing-record ()
  (my/rg-test-results
    (setq my/rg-results--done '(0 "finished"))
    (my/rg-test-feed (string-trim-right (my/rg-test-record "A.java" 1 "x\n")))
    (should (= my/rg-results--count 1))
    (should (equal my/rg-results--status "finished")))
  (my/rg-test-results
    (setq my/rg-results--done '(0 "finished"))
    (my/rg-test-feed "not json\n")
    (should (equal my/rg-results--status "failed"))
    (should (string-match-p "Ripgrep failed" (buffer-string)))))

(ert-deftest my/rg-results-stale-process-cannot-mutate-new-search ()
  (my/rg-test-results
    (let ((old (make-pipe-process :name "rg-old" :buffer (current-buffer) :noquery t))
          (new (make-pipe-process :name "rg-new" :buffer (current-buffer) :noquery t)))
      (unwind-protect
          (progn
            (setq my/rg-results--process new)
            (my/rg-results--filter old (my/rg-test-record "old.java" 1 "x\n"))
            (should (string-empty-p my/rg-results--pending))
            (my/rg-results--filter new (my/rg-test-record "new.java" 1 "x\n"))
            (my/rg-results--flush (current-buffer))
            (should (= my/rg-results--count 1))
            (should-not (gethash "old.java" my/rg-results--groups)))
        (delete-process old)))))

(ert-deftest my/rg-results-rerun-preserves-command-and-scope ()
  (my/rg-test-results
    (setq my/rg-results--command '("rg" "--json" "-e" "needle" "--" "."))
    (cl-letf (((symbol-function 'my/rg-results-start)
               (lambda (command directory pattern scope)
                 (should (equal command my/rg-results--command))
                 (should (equal directory default-directory))
                 (should (equal pattern "needle"))
                 (should (equal scope "Files: all"))
                 'started)))
      (should (eq (my/rg-results-rerun) 'started)))))

(ert-deftest my/rg-results-stream-preserves-point-and-window-start ()
  (save-window-excursion
    (my/rg-test-results
      (switch-to-buffer (current-buffer))
      (my/rg-test-feed (concat (my/rg-test-record "A.java" 1 "first\n")
                              (my/rg-test-record "B.java" 2 "second\n")))
      (let ((second (gethash "B.java" my/rg-results--groups)))
        (goto-char (my/rg-group-heading second))
        (my/rg-results-next)
        (set-window-start (selected-window) (my/rg-group-heading second) t)
        (let ((point-marker (copy-marker (point)))
              (start-marker (copy-marker (window-start) t)))
          (my/rg-test-feed (my/rg-test-record "A.java" 3 "inserted before B\n"))
          (should (= (point) point-marker))
          (should (= (window-start) start-marker))
          (should (= (my/rg-hit-line (get-text-property (point) 'my/rg-hit)) 2)))))))

(ert-deftest my/rg-results-restart-removes-old-overlays-and-process ()
  (save-window-excursion
    (let (results old)
      (unwind-protect
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest args)
                       (should (equal (plist-get args :command) '("fake-rg" "--json")))
                       (make-pipe-process :name "rg-restart-test"
                                          :buffer (plist-get args :buffer) :noquery t))))
            (setq results (my/rg-results-start '("fake-rg" "--json")
                                                default-directory "needle" "Files: all"))
            (with-current-buffer results
              (setq old my/rg-results--process)
              (my/rg-test-feed (my/rg-test-record "A.java" 1 "old\n"))
              (goto-char (my/rg-group-heading (gethash "A.java" my/rg-results--groups)))
              (my/rg-results-toggle-group)
              (my/rg-results-rerun)
              (should-not (process-live-p old))
              (should (process-live-p my/rg-results--process))
              (should (= (hash-table-count my/rg-results--groups) 0))
              (should-not (overlays-in (point-min) (point-max)))
              (should-not (string-match-p "old" (buffer-string)))
              (should (equal my/rg-results--status "running"))))
        (when (buffer-live-p results) (kill-buffer results))))))

(ert-deftest my/rg-results-live-process-renders-before-exit ()
  (save-window-excursion
    (let (results)
      (unwind-protect
          (progn
            ;; A producer emits a match, then blocks on stdin instead of sleeping.
            ;; This verifies real process filters and UI timers before completion.
            (setq results
                  (my/rg-results-start
                   (list shell-file-name shell-command-switch
                         "printf '%s' \"$1\"; read -r signal; printf '%s' \"$2\""
                         "rg-stream-test"
                         (my/rg-test-record "A.java" 1 "first\n")
                         (my/rg-test-record "A.java" 2 "second\n"))
                   default-directory "needle" "Files: all"))
            (with-current-buffer results
              (let ((process my/rg-results--process)
                    (deadline (+ (float-time) 5)))
                (while (and (= my/rg-results--count 0) (< (float-time) deadline))
                  (accept-process-output process 0.05))
                (should (= my/rg-results--count 1))
                (should (process-live-p process))
                (should (equal my/rg-results--status "running"))
                (goto-char (my/rg-group-heading (gethash "A.java" my/rg-results--groups)))
                (my/rg-results-toggle-group)
                (process-send-string process "continue\n")
                (while (and (equal my/rg-results--status "running")
                            (< (float-time) deadline))
                  (accept-process-output nil 0.05))
                (should (= my/rg-results--count 2))
                (should (equal my/rg-results--status "finished"))
                (should (overlay-get (my/rg-group-body (gethash "A.java" my/rg-results--groups))
                                     'invisible)))))
        (when (buffer-live-p results) (kill-buffer results))))))

;;; rg-results-tests.el ends here
