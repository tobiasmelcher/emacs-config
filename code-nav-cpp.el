;;; code-nav-cpp.el --- Small scoped C/C++ navigation backend -*- lexical-binding: t; -*-

;;; Commentary:
;; A deliberately lexical index, not a C++ parser.  Recognizes the declaration
;; styles in the configured source tree; does not infer receiver types, expand
;; macros, or resolve overloads.  Ambiguous names are returned to the existing xref chooser.

;;; Code:
(require 'code-nav)
(require 'cc-mode)

(defcustom my/nav-cpp-root nil
  "Only directory indexed by the initial C/C++ navigation backend.
Set before loading the shared config or this module.  Nil disables activation."
  :type '(choice (const :tag "Disabled" nil) directory)
  :group 'my/nav)

(cl-defstruct (my/nav-cpp-index (:constructor my/nav-cpp-index-create))
  root files by-name by-file)

(defvar my/nav-cpp--backend nil)

(define-derived-mode my/nav-c-mode c-mode "C Nav"
  "C mode with the scoped navigation backend.")
(define-derived-mode my/nav-c++-mode c++-mode "C++ Nav"
  "C++ mode with the scoped navigation backend.")

(defun my/nav-cpp--in-root-p (file root)
  "Return non-nil if FILE is within ROOT."
  (and file root (file-in-directory-p file root)))

(defun my/nav-cpp--select-mode ()
  "Select a navigation mode only for supported files in the configured root."
  (when (and (my/nav-cpp--in-root-p buffer-file-name my/nav-cpp-root)
             (member (file-name-extension buffer-file-name) '("c" "cpp" "h" "hpp")))
    (if (equal (file-name-extension buffer-file-name) "c")
        (unless (eq major-mode 'my/nav-c-mode) (my/nav-c-mode))
      (unless (eq major-mode 'my/nav-c++-mode) (my/nav-c++-mode)))))

(defun my/nav-cpp--code-p (pos)
  "Return non-nil if POS is outside comments and strings."
  (not (nth 8 (save-excursion (syntax-ppss pos)))))

(defun my/nav-cpp--scan (file buffer)
  "Return (NAME KIND LOCATION) entries from the current buffer.
FILE or BUFFER identifies the original source, not the temporary scan buffer."
  (let ((case-fold-search nil) entries types)
    (cl-labels
        ((record (name kind pos)
           (push (list name kind
                       (my/nav-location-create
                        :file file :buffer buffer :pos pos
                        :line (line-number-at-pos pos)
                        :summary (format "%s %s — %s" kind name
                                         (or (and file (file-name-nondirectory file))
                                             (buffer-name buffer)))))
                 entries)))
      ;; Types, including final classes and enums with an underlying type.
      (goto-char (point-min))
      (while (re-search-forward
              "^[ \t]*\\(?:template[ \t]*<[^\n]+>[ \t]*\\)?\\(class\\|struct\\|enum\\)[ \t]+\\(?:class[ \t]+\\|struct[ \t]+\\)?\\([A-Za-z_][A-Za-z_0-9]*\\)\\_>" nil t)
        (let ((name (match-string-no-properties 2))
              (kind (match-string-no-properties 1))
              (pos (match-beginning 2)))
          (when (and (my/nav-cpp--code-p pos)
                     (progn
                       (forward-comment (point-max))
                       (and (looking-at "\\(?:final\\_>\\|[:<{]\\)")
                            (re-search-forward "[;{]" nil t)
                            (= (char-before) ?{))))
            (push name types)
            (record name kind pos)
            (when (equal kind "enum")
              (let ((end (condition-case nil
                             (scan-sexps (1- (point)) 1)
                           (scan-error nil))))
                (when end
                  (save-excursion
                    (while (and (< (point) (1- end))
                                (progn (forward-comment (point-max))
                                       (looking-at "\\([A-Za-z_][A-Za-z_0-9]*\\)")))
                      (record (match-string-no-properties 1) "enumerator" (point))
                      (unless (re-search-forward "," (1- end) t)
                        (goto-char end))))))))))
      ;; Aliases and defines, without treating using-directives as definitions.
      (goto-char (point-min))
      (while (re-search-forward
              "^[ \t]*\\(?:using[ \t]+\\([A-Za-z_][A-Za-z_0-9]*\\)[ \t\n]*=\\|#[ \t]*define[ \t]+\\([A-Za-z_][A-Za-z_0-9]*\\)\\|typedef[ \t]+[^;{}\n]+[ \t*&]\\([A-Za-z_][A-Za-z_0-9]*\\)[ \t]*;\\)" nil t)
        (let* ((group (cond ((match-beginning 1) 1) ((match-beginning 2) 2) (t 3)))
               (name (match-string-no-properties group))
               (pos (match-beginning group)))
          (when (my/nav-cpp--code-p pos)
            (record name (if (= group 2) "macro" "alias") pos))))
      ;; Signatures are recognized at line starts.  Emacs's syntax scanner skips
      ;; nested parameter parentheses; the tail admits const/noexcept/override,
      ;; trailing return types, and constructor initializer lists.
      (goto-char (point-min))
      (while (re-search-forward
              "^[ \t]*\\([^()\n;{}=]*?\\)\\([~A-Za-z_][A-Za-z_0-9:~]*\\)[ \t\n]*(" nil t)
        (let* ((prefix (string-trim (match-string-no-properties 1)))
               (name (match-string-no-properties 2))
               (pos (match-beginning 2))
               (open (1- (point)))
               (bare (car (last (split-string name "::" t)))))
          (when (and (my/nav-cpp--code-p pos)
                     (not (string-match-p "\\`\\(?:return\\|if\\|else\\|while\\|for\\|switch\\|catch\\|throw\\|new\\|delete\\|typedef\\|using\\|#\\)\\_>" prefix))
                     (not (string-match-p "[.{}#]\\|->" prefix))
                     (not (member name '("if" "while" "for" "switch" "catch" "sizeof" "static_assert")))
                     (or (not (string-empty-p prefix))
                         (string-match-p "::" name)
                         (member (string-remove-prefix "~" bare) types)))
            (let ((close (condition-case nil (scan-sexps open 1) (scan-error nil))))
              (when close
                (goto-char close)
                (when (re-search-forward "[;{]" nil t)
                  (let ((delimiter (char-before)))
                    (record name (if (= delimiter ?{) "function" "declaration") pos)
                    ;; Never index calls or local constructions inside a body.
                    (when (= delimiter ?{)
                      (when-let* ((end (condition-case nil
                                          (scan-sexps (1- (point)) 1)
                                        (scan-error nil))))
                        (goto-char end)))))))))))
    (nreverse entries)))

(defun my/nav-cpp-parse-file (source)
  "Extract a small lexical summary from file or live buffer SOURCE."
  (let* ((buffer (and (bufferp source) source))
         (file (if buffer (buffer-file-name buffer) source)))
    (with-temp-buffer
      (if buffer
          (insert (with-current-buffer buffer
                    (save-restriction (widen) (buffer-substring-no-properties (point-min) (point-max)))))
        (insert-file-contents file))
      ;; Use Emacs's existing comment/string syntax, not a custom C++ lexer.
      (delay-mode-hooks (c++-mode))
      (my/nav-cpp--scan file buffer))))

(defun my/nav-cpp-update-index-file (index file)
  "Refresh FILE's candidate names in INDEX, without parsing the file.
Like Java's name-to-file index, this narrows on-demand parsing to candidates.
C++ types need not share their filename, so index all identifier spellings."
  (when (and (my/nav-cpp--in-root-p file (my/nav-cpp-index-root index))
             (member (file-name-extension file) '("c" "cpp" "h" "hpp")))
    (dolist (name (gethash file (my/nav-cpp-index-by-file index)))
      (let ((remaining (delete file (gethash name (my/nav-cpp-index-by-name index)))))
        (if remaining (puthash name remaining (my/nav-cpp-index-by-name index))
          (remhash name (my/nav-cpp-index-by-name index)))))
    (let ((names (make-hash-table :test 'equal)) list)
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (while (re-search-forward "[A-Za-z_][A-Za-z_0-9]*" nil t)
          (puthash (match-string-no-properties 0) t names)))
      (maphash (lambda (name _)
                 (push name list)
                 (push file (gethash name (my/nav-cpp-index-by-name index)))) names)
      (puthash file list (my/nav-cpp-index-by-file index)))
    (cl-pushnew file (my/nav-cpp-index-files index) :test #'equal)))

(defun my/nav-cpp-build-index (_roots)
  "Build a lightweight name-to-file index only within the configured root.
Do not scan the enclosing project or the Java workspace roots."
  (let* ((root (my/nav--canonical-dir my/nav-cpp-root))
         (index (my/nav-cpp-index-create
                 :root root :by-name (make-hash-table :test 'equal)
                 :by-file (make-hash-table :test 'equal))))
    (unless root (user-error "C/C++ source directory is unavailable: %s" my/nav-cpp-root))
    (dolist (file (my/nav-discover-files (list root) '("c" "cpp" "h" "hpp")))
      (my/nav-cpp-update-index-file index file))
    (setf (my/nav-cpp-index-files index) (sort (my/nav-cpp-index-files index) #'string<))
    index))

(defun my/nav-cpp--identifier ()
  "Return a plain identifier at point, including a destructor's tilde."
  (when-let* ((bounds (bounds-of-thing-at-point 'symbol)))
    (buffer-substring-no-properties
     (if (and (> (car bounds) (point-min)) (= (char-before (car bounds)) ?~))
         (1- (car bounds)) (car bounds))
     (cdr bounds))))

(defun my/nav-cpp-resolve-at-point (index)
  "Return lexical targets for the identifier at point in INDEX.
Explicit Class::member qualifiers narrow matches when available.  Otherwise
all same-named candidates are offered, with implementations before declarations."
  (when-let* ((name (my/nav-cpp--identifier)))
    (let* ((qualified (save-excursion
                        (when-let* ((bounds (bounds-of-thing-at-point 'symbol)))
                          (goto-char (car bounds))
                          (skip-chars-backward "A-Za-z_0-9:~")
                          (buffer-substring-no-properties (point) (cdr bounds)))))
           (current (my/nav-get-parsed-buffer my/nav-cpp--backend))
           (entries (copy-sequence current)) matches)
      ;; Include unsaved target buffers even if their new names are not yet in
      ;; the disk index.  The shared parsed-file cache uses modification ticks.
      (let ((files (copy-sequence
                    (gethash (string-remove-prefix "~" name) (my/nav-cpp-index-by-name index)))))
        (dolist (buffer (buffer-list))
          (with-current-buffer buffer
            (when (and (buffer-modified-p)
                       (my/nav-cpp--in-root-p buffer-file-name (my/nav-cpp-index-root index)))
              (cl-pushnew buffer-file-name files :test #'equal))))
        (dolist (file (sort files #'string<))
          (unless (and buffer-file-name (file-equal-p file buffer-file-name))
            (when (file-readable-p file)
              (setq entries (nconc entries (copy-sequence
                                           (my/nav-get-parsed-file my/nav-cpp--backend file))))))))
      (setq matches (cl-remove-if-not
                     (lambda (entry)
                       (equal name (car (last (split-string (car entry) "::" t)))))
                     entries))
      (when (and qualified (string-match-p "::" qualified))
        (let ((exact (cl-remove-if-not
                      (lambda (entry)
                        (or (equal qualified (car entry))
                            (string-suffix-p (concat "::" qualified) (car entry))))
                      matches)))
          (when exact (setq matches exact))))
      ;; Keep ambiguity explicit, but prefer bodies over header declarations.
      (mapcar (lambda (entry) (nth 2 entry))
              (append (cl-remove-if (lambda (entry) (equal (nth 1 entry) "declaration")) matches)
                      (cl-remove-if-not (lambda (entry) (equal (nth 1 entry) "declaration")) matches))))))

(setq my/nav-cpp--backend
      (my/nav-register-backend
       (my/nav-backend-create
        :name 'cpp :modes '(my/nav-c-mode my/nav-c++-mode)
        :extensions '("c" "cpp" "h" "hpp")
        :index-builder #'my/nav-cpp-build-index
        :index-update-file #'my/nav-cpp-update-index-file
        :parse-file #'my/nav-cpp-parse-file
        :resolve-at-point #'my/nav-cpp-resolve-at-point
        :identifier-at-point #'my/nav-cpp--identifier
        :index-stats (lambda (index) (format "%d C/C++ files" (length (my/nav-cpp-index-files index)))))))

(add-hook 'find-file-hook #'my/nav-cpp--select-mode)
(dolist (buffer (buffer-list))
  (with-current-buffer buffer (my/nav-cpp--select-mode)))

(provide 'code-nav-cpp)
;;; code-nav-cpp.el ends here
