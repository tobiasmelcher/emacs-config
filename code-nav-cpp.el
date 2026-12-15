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
             (member (file-name-extension buffer-file-name) '("c" "cpp" "h" "hpp" "hxx")))
    (if (equal (file-name-extension buffer-file-name) "c")
        (unless (eq major-mode 'my/nav-c-mode) (my/nav-c-mode))
      (unless (eq major-mode 'my/nav-c++-mode) (my/nav-c++-mode)))))

(defun my/nav-cpp--code-p (pos)
  "Return non-nil if POS is outside comments and strings."
  (not (nth 8 (save-excursion (syntax-ppss pos)))))

(defun my/nav-cpp--scan (file buffer)
  "Return (NAME KIND LOCATION SCOPE) entries from the current buffer.
Function SCOPE is (PARAMETER-OPEN PARAMETER-END BODY-OPEN BODY-END).
FILE or BUFFER identifies the original source, not the temporary scan buffer."
  (let ((case-fold-search nil) entries types)
    (cl-labels
        ((record (name kind pos &optional scope)
           (push (list name kind
                       (my/nav-location-create
                        :file file :buffer buffer :pos pos
                        :line (line-number-at-pos pos)
                        :summary (format "%s %s — %s" kind name
                                         (or (and file (file-name-nondirectory file))
                                             (buffer-name buffer))))
                       scope)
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
                ;; operator() has an empty name-parenthesis pair before the
                ;; actual parameter list.  Retain the latter for local scope.
                (when (and (equal bare "operator") (= close (+ open 2))
                           (progn (forward-comment (point-max))
                                  (eq (char-after) ?\()))
                  (setq open (point)
                        close (condition-case nil (scan-sexps open 1)
                                (scan-error nil)))
                  (when close (goto-char close)))
                (when (and close (re-search-forward "[;{]" nil t))
                  (let ((delimiter (char-before)))
                    (let* ((body (and (= delimiter ?{) (1- (point))))
                           (end (and body (condition-case nil
                                              (scan-sexps body 1)
                                            (scan-error nil)))))
                      (record name (if body "function" "declaration") pos
                              (and end (list open close body end)))
                      ;; Locals are resolved only in their own live function,
                      ;; never exposed as project-wide name candidates.
                      (when end (goto-char end)))))))))))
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
             (member (file-name-extension file) '("c" "cpp" "h" "hpp" "hxx")))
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
    (dolist (file (my/nav-discover-files (list root) '("c" "cpp" "h" "hpp" "hxx")))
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

(defun my/nav-cpp--declaration-prefix (pos &optional initializer)
  "Return the lexical declaration prefix preceding POS.
Skip balanced initializers and template arguments when finding a boundary.
A declaration may start after a newline (including semicolon-free macros).
Never let a comparison or member-access operator start an unbounded scan.
INITIALIZER permits expressions when locating a previous comma declarator."
  (save-excursion
    (goto-char pos)
    (let ((end pos) (angles 0) done)
      (while (and (> (point) (point-min)) (not done))
        (let* ((char (char-before))
               ;; Ordinary type characters do not need a syntax query.  Calling
               ;; syntax-ppss at every backward character repeatedly reparses
               ;; large stretches of a live CC Mode buffer.
               (state (and (memq char '(?/ ?\" ?\'))
                           (save-excursion (syntax-ppss (1- (point)))))))
          (cond
           ((nth 8 state) (goto-char (nth 8 state)))
           ((memq char '(?\; ?{ ?})) (setq done t))
           ((and (eq char ?>) (> (point) (1+ (point-min)))
                 (eq (char-before (1- (point))) ?-))
            (if initializer (backward-char 2)
              (backward-char) (setq done t)))
           ((eq char ?>) (cl-incf angles) (backward-char))
           ((and (eq char ?<) (> angles 0)) (cl-decf angles) (backward-char))
           ((> angles 0) (backward-char))
           ((and (eq char ?\n)
                 (string-match-p "[A-Za-z_]"
                                 (buffer-substring-no-properties (point) end)))
            (setq done t))
           ((memq char '(?\( ?,)) (setq done t))
           ((and (not initializer) (memq char '(?= ?. ?+ ?! ?| ?^ ?% ??)))
            (backward-char) (setq done t))
           ((memq char '(?\) ?\]))
            (condition-case nil (backward-sexp) (scan-error (setq done t))))
           (t (backward-char)))))
      (buffer-substring-no-properties (point) end))))

(defun my/nav-cpp--previous-declarator-p (pos prefix)
  "Check whether POS with PREFIX continues a comma-separated declaration."
  (let ((start (- pos (length prefix))))
    (when (and (> start (point-min)) (eq (char-before start) ?,)
               (string-match-p "\\`[ \t\n*&]*\\'" prefix))
      (let* ((previous (my/nav-cpp--declaration-prefix (1- start) t))
             (head (substring previous 0 (string-match "[[=({]" previous))))
        (when (string-match "\\([A-Za-z_][A-Za-z_0-9]*\\)[ \t\n]*\\'" head)
          (my/nav-cpp--declaration-p
           (+ (- (1- start) (length previous)) (match-beginning 1))))))))

(defun my/nav-cpp--declaration-p (pos)
  "Whether POS follows a simple C++ type, rather than an expression.
This is lexical, not type inference; templates and SAP typedefs are allowed."
  (let* ((bracket (nth 1 (save-excursion (syntax-ppss pos))))
         (binding-list (and bracket (eq (char-after bracket) ?\[)
                            (condition-case nil (scan-sexps bracket 1)
                              (scan-error nil))))
         (structured (and binding-list
                          (string-match-p
                           "\\`[A-Za-z_0-9, \t\n]+\\'"
                           (buffer-substring-no-properties (1+ bracket) (1- binding-list)))
                          (string-match-p
                           "\\`[ \t\n]*auto[ \t\n]*[&]*[ \t\n]*\\'"
                           (my/nav-cpp--declaration-prefix bracket))))
         (prefix (my/nav-cpp--declaration-prefix pos))
         (plain (string-trim
                 (replace-regexp-in-string
                  "/\\*\\(?:.\\|\n\\)*?\\*/\\|//[^\n]*" " "
                  (replace-regexp-in-string "<[^;{}]*>" "" prefix)))))
    (or structured
        (my/nav-cpp--previous-declarator-p pos prefix)
        (and (string-match-p "[A-Za-z_]" plain)
             (not (string-match-p "::[ \t\n]*\\'" plain))
             (string-match-p
              "\\`[A-Za-z_:][A-Za-z_0-9: \t\n*&]*\\'" plain)
             (not (string-match-p
                   "\\_<\\(?:return\\|co_return\\|throw\\|delete\\|new\\|case\\|goto\\|else\\|using\\|typedef\\)\\_>"
                   plain))))))

(defun my/nav-cpp--statement-end (start)
  "Return the end of a statement or block at START, including else arms."
  (save-excursion
    (goto-char start)
    (forward-comment (point-max))
    (condition-case nil
        (cond
         ((eq (char-after) ?{) (scan-sexps (point) 1))
         ((looking-at "\\(if\\|for\\|while\\|switch\\)\\_>")
          (let ((keyword (match-string-no-properties 1)))
            (goto-char (match-end 0))
            (forward-comment (point-max))
            (when (eq (char-after) ?\()
              (forward-sexp)
              (let ((end (my/nav-cpp--statement-end (point))))
                (when (and end (equal keyword "if"))
                  (goto-char end)
                  (forward-comment (point-max))
                  (when (looking-at "else\\_>")
                    (setq end (my/nav-cpp--statement-end (match-end 0)))))
                end))))
         (t
          (while (and (< (point) (point-max)) (not (eq (char-after) ?\;)))
            (if (memq (char-after) '(?\( ?\[ ?{ ?\"))
                (forward-sexp)
              (forward-char))
            (forward-comment (point-max)))
          (and (eq (char-after) ?\;) (1+ (point)))))
      (scan-error nil))))

(defun my/nav-cpp--binding-end (pos scope)
  "Return the end of the local binding at POS in function SCOPE.
Control-header and lambda parameters belong to their following statement;
ordinary locals belong to the innermost brace block."
  (let* ((opens (reverse (nth 9 (save-excursion (syntax-ppss pos)))))
         (paren (cl-find-if (lambda (open) (eq (char-after open) ?\()) opens))
         (brace (cl-find-if (lambda (open) (eq (char-after open) ?{)) opens)))
    (cond
     ((and paren (= paren (nth 0 scope))) (nth 3 scope))
     ((and paren (> paren (nth 2 scope)))
      (save-excursion
        (goto-char paren)
        (skip-chars-backward " \t\n")
        (let* ((header-end (point))
               (keyword (progn (skip-syntax-backward "w_")
                               (buffer-substring-no-properties (point) header-end)))
               (close (condition-case nil (scan-sexps paren 1) (scan-error nil))))
          (when close
            (cond
             ((member keyword '("for" "if" "switch" "while" "catch"))
              (let ((end (my/nav-cpp--statement-end close)))
                (when (and end (equal keyword "if"))
                  (goto-char end)
                  (forward-comment (point-max))
                  (when (looking-at "else\\_>")
                    (setq end (my/nav-cpp--statement-end (match-end 0)))))
                end))
             ;; A lambda's capture list precedes its parameter parentheses.
             ((eq (char-before header-end) ?\])
              (goto-char close)
              (forward-comment (point-max))
              (when (looking-at "mutable\\_>")
                (goto-char (match-end 0)) (forward-comment (point-max)))
              (when (eq (char-after) ?{) (scan-sexps (point) 1))))))))
     (brace (condition-case nil (scan-sexps brace 1) (scan-error nil))))))

(defun my/nav-cpp--resolve-local (name entries)
  "Resolve NAME in the live enclosing function described by ENTRIES.
Honor declaration order and block scope; the nearest visible binding wins.
Do not intercept explicit member accesses or qualified names."
  (save-restriction
    (widen)
    (let* ((case-fold-search nil)
           (use (car (bounds-of-thing-at-point 'symbol)))
           (scope (cl-loop for entry in entries for scope = (nth 3 entry)
                           when (and scope (< (nth 0 scope) use)
                                     (< use (nth 3 scope))) return scope))
           found)
      (when (and scope
                 (not (save-excursion
                        (goto-char use) (skip-chars-backward " \t\n")
                        (or (eq (char-before) ?.)
                            (and (> (point) (1+ (point-min)))
                                 (member (buffer-substring-no-properties
                                          (- (point) 2) (point)) '("->" "::")))))))
        (save-excursion
          (goto-char use)
          (while (and (not found)
                      (re-search-backward (concat "\\_<" (regexp-quote name) "\\_>")
                                          (1+ (nth 0 scope)) t))
            (let ((pos (match-beginning 0))
                  (name-end (match-end 0)))
              (when (and (or (< pos (nth 1 scope)) (> pos (nth 2 scope)))
                         ;; A declaration cannot be followed by . or ->, nor
                         ;; by a comparison.  Reject uses before syntax work.
                         (save-excursion
                           (goto-char name-end)
                           (skip-chars-forward " \t\n")
                           (memq (char-after) '(?= ?, ?\; ?\( ?\) ?{ ?\[ ?\] ?:)))
                         (my/nav-cpp--code-p pos)
                         (my/nav-cpp--declaration-p pos))
                (let ((end (my/nav-cpp--binding-end pos scope)))
                  (when (and end (< use end)) (setq found pos)))))))
        (when found
          (list (my/nav-location-create
                 :file buffer-file-name :buffer (current-buffer) :pos found
                 :line (line-number-at-pos found)
                 :column (save-excursion (goto-char found) (current-column))
                 :summary (format "local %s — %s" name (buffer-name)))))))))

(cl-defun my/nav-cpp-resolve-at-point (index)
  "Return lexical targets for the identifier at point in INDEX.
Visible locals and parameters take precedence over project-wide candidates.
Explicit Class::member qualifiers narrow global matches when available.
Otherwise all same-named globals are offered, with bodies before declarations."
  (when-let* ((name (my/nav-cpp--identifier)))
    (let* ((qualified (save-excursion
                        (when-let* ((bounds (bounds-of-thing-at-point 'symbol)))
                          (goto-char (car bounds))
                          (skip-chars-backward "A-Za-z_0-9:~")
                          (buffer-substring-no-properties (point) (cdr bounds)))))
           (current (my/nav-get-parsed-buffer my/nav-cpp--backend))
           (entries (copy-sequence current)) matches)
      (when-let* ((local (my/nav-cpp--resolve-local name current)))
        (cl-return-from my/nav-cpp-resolve-at-point local))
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
        :extensions '("c" "cpp" "h" "hpp" "hxx")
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
