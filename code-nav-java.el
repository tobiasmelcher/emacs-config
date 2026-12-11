;;; code-nav-java.el --- Semantic Java navigation backend for code-nav -*- lexical-binding: t; -*-

;;; Commentary:
;; Pure-Elisp semantic Java navigation backend for `code-nav' with zero external
;; Emacs package dependencies and no TAGS files.
;;
;; Architecture:
;; 1. Fast Workspace Index:
;;    - Indexes all `.java' files across configured workspace roots (e.g.
;;      eclipse.platform and eclipse.platform.ui) in ~100ms using path-suffix
;;      FQN matching (source-root agnostic: works for src/, eclipseui/,
;;      projection/, newsearch/, src/main/java/, etc.).
;; 2. Online JDK Source Fetcher & Disk Cache:
;;    - Maps JDK packages to OpenJDK modules and downloads `.java' sources on
;;      demand from GitHub (`openjdk/jdk'), caching them read-only under
;;      `my/nav-cache-dir' and parsing them just like local workspace files.
;; 3. Streaming Pure-Elisp Lexer + Recursive-Descent Structural Parser:
;;    - Comment/string/text-block aware.
;;    - Parses packages, imports, annotations, generics, classes, interfaces,
;;      enums, records, nested types, fields, constructors, and methods.
;;    - Skips method bodies in O(1) allocations for referenced files; tokenizes
;;      only the enclosing method body around point for local scope analysis.
;; 4. Semantic Expression, Scope & Chain Resolver:
;;    - Resolves arbitrary chained calls (`a.b().c(x).d()`), generics
;;      substitution (`List<Foo>.get(0)` -> `Foo`), `Class<T>` generic method
;;      inference (`context.get(Service.class)` -> `Service`), `var` inference,
;;      enhanced-for, `instanceof` patterns, lambdas, casts, `new`, `this`,
;;      `super`, arrays, method references, inheritance hierarchies, static
;;      imports, and overload disambiguation.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'url)
(require 'url-http)
(require 'code-nav)

;;; ----------------------------------------------------------------------------
;;; Customization
;;; ----------------------------------------------------------------------------

(defgroup my/nav-java nil
  "Semantic Java navigation settings."
  :group 'my/nav)

(defcustom my/nav-java-jdk-release "jdk-21-ga"
  "OpenJDK Git tag or branch used when fetching JDK sources online.
Examples: \"jdk-21-ga\", \"jdk-25-ga\", \"jdk-17-ga\", \"master\"."
  :type 'string
  :group 'my/nav-java)

(defcustom my/nav-java-jdk-url-template
  "https://raw.githubusercontent.com/openjdk/jdk/%s/src/%s/%s/classes/%s.java"
  "URL template for fetching OpenJDK Java source files.
Format placeholders: RELEASE, MODULE, PLATFORM (share/unix), RELPATH."
  :type 'string
  :group 'my/nav-java)

(defcustom my/nav-java-jdk-fetch-online t
  "When non-nil, download missing JDK source files over HTTPS and cache them."
  :type 'boolean
  :group 'my/nav-java)

(defcustom my/nav-java-jdk-fetch-timeout 10
  "Timeout in seconds when downloading a JDK source file over HTTPS."
  :type 'integer
  :group 'my/nav-java)

(defcustom my/nav-java-auto-import t
  "When non-nil, auto-insert an `import' statement for completed workspace types."
  :type 'boolean
  :group 'my/nav-java)

;;; ----------------------------------------------------------------------------
;;; Data Structures (AST, Index & Resolved Types)
;;; ----------------------------------------------------------------------------

(cl-defstruct (my/nav-java-index (:constructor my/nav-java-index-create))
  roots          ; list of canonical root directories
  files          ; list of absolute .java file paths
  by-name        ; hash: SimpleName -> list of file paths
  by-dir         ; hash: dir -> list of file paths
  file-count)    ; integer

(cl-defstruct (my/nav-java-unit (:constructor my/nav-java-unit-create))
  file           ; absolute path or nil
  buffer         ; live buffer if not file-backed
  package        ; string or nil
  imports        ; list of `my/nav-java-import'
  types          ; list of top-level `my/nav-java-type'
  all-types)     ; flat list of all types (top-level + nested)

(cl-defstruct (my/nav-java-import (:constructor my/nav-java-import-create))
  fqn            ; e.g. "java.util.List" or "org.eclipse.ui" (if wildcard)
  wildcard       ; boolean
  static         ; boolean
  beg            ; char pos
  end)           ; char pos

(cl-defstruct (my/nav-java-typeref (:constructor my/nav-java-typeref-create))
  name           ; raw type name as written ("List", "Map.Entry", "int", "?")
  args           ; list of `my/nav-java-typeref'
  array-dims     ; integer >= 0
  wildcard-bound ; nil, ('extends . typeref), or ('super . typeref)
  pos)           ; char pos of type name

(cl-defstruct (my/nav-java-tparam (:constructor my/nav-java-tparam-create))
  name           ; string, e.g. "T"
  bounds         ; list of `my/nav-java-typeref'
  pos)           ; char pos

(cl-defstruct (my/nav-java-type (:constructor my/nav-java-type-create))
  name           ; simple name
  fqn            ; fully qualified name (with . for nested types)
  enclosing-fqn  ; parent type FQN or nil
  kind           ; 'class, 'interface, 'enum, 'record, 'annotation
  modifiers      ; list of modifier strings
  type-params    ; list of `my/nav-java-tparam'
  extends        ; list of `my/nav-java-typeref'
  implements     ; list of `my/nav-java-typeref'
  fields         ; list of `my/nav-java-field'
  methods        ; list of `my/nav-java-method' (includes constructors)
  initializers   ; list of (beg . end) for static/instance initializer blocks
  nested-types   ; list of `my/nav-java-type'
  file           ; source file path
  buffer         ; source buffer if unsaved/unbacked
  beg end        ; full declaration span
  name-pos       ; char pos of type name
  body-beg body-end) ; span of `{ ... }' body

(cl-defstruct (my/nav-java-field (:constructor my/nav-java-field-create))
  name
  type           ; `my/nav-java-typeref'
  modifiers
  init-beg       ; char pos of initializer expr start (after `=') or nil
  init-end       ; char pos of initializer expr end or nil
  beg end
  name-pos)

(cl-defstruct (my/nav-java-param (:constructor my/nav-java-param-create))
  name
  type           ; `my/nav-java-typeref'
  varargs        ; boolean
  pos)           ; char pos of param name

(cl-defstruct (my/nav-java-method (:constructor my/nav-java-method-create))
  name
  return-type    ; `my/nav-java-typeref' (nil for constructors)
  type-params    ; list of `my/nav-java-tparam'
  params         ; list of `my/nav-java-param'
  modifiers
  is-constructor ; boolean
  beg end
  name-pos
  body-beg body-end)

(cl-defstruct (my/nav-java-rtype (:constructor my/nav-java-rtype-create))
  "Semantically resolved Java type."
  fqn            ; canonical FQN ("java.util.List", "int", "void", etc.)
  type-args      ; list of `my/nav-java-rtype'
  array-dims     ; integer >= 0
  is-type-ref)   ; t when representing a class/type itself rather than instance

(cl-defstruct (my/nav-java-local (:constructor my/nav-java-local-create))
  "Local variable or parameter binding visible at point."
  name
  typeref        ; `my/nav-java-typeref' or nil (when `var')
  init-tokens    ; token vector slice for `var' initializer, or nil
  foreach-tokens ; token vector slice for `for (var x : ITER)', or nil
  resolved-type  ; optional pre-resolved `my/nav-java-rtype'
  pos)           ; declaration char pos

;;; ----------------------------------------------------------------------------
;;; Java Constants & JDK Module Mapping
;;; ----------------------------------------------------------------------------

(defconst my/nav-java--primitives
  '("boolean" "byte" "short" "char" "int" "long" "float" "double" "void")
  "Java primitive type names and void.")

(defconst my/nav-java--boxed-map
  '(("boolean" . "java.lang.Boolean")
    ("byte"    . "java.lang.Byte")
    ("short"   . "java.lang.Short")
    ("char"    . "java.lang.Character")
    ("int"     . "java.lang.Integer")
    ("long"    . "java.lang.Long")
    ("float"   . "java.lang.Float")
    ("double"  . "java.lang.Double"))
  "Map from primitive names to boxed `java.lang' wrapper FQNs.")

(defconst my/nav-java--modifiers
  (let ((tbl (make-hash-table :test 'equal)))
    (dolist (m '("public" "protected" "private" "static" "final" "abstract"
                 "synchronized" "native" "strictfp" "transient" "volatile"
                 "default" "sealed" "non-sealed"))
      (puthash m t tbl))
    tbl)
  "Java declaration modifier keywords.")

(defconst my/nav-java--control-keywords
  (let ((tbl (make-hash-table :test 'equal)))
    (dolist (k '("if" "else" "for" "while" "do" "switch" "case" "try" "catch"
                 "finally" "return" "throw" "throws" "assert" "break" "continue"
                 "yield" "new" "instanceof" "synchronized" "class" "interface"
                 "enum" "record" "extends" "implements" "package" "import"))
      (puthash k t tbl))
    tbl)
  "Java keywords that cannot be local variable or method names.")

(defconst my/nav-java--java-lang-classes
  (let ((tbl (make-hash-table :test 'equal)))
    (dolist (c '("Appendable" "AutoCloseable" "CharSequence" "Cloneable"
                 "Comparable" "Iterable" "ProcessHandle" "Readable" "Runnable"
                 "StackWalker" "System" "Thread" "AbstractMethodError"
                 "ArithmeticException" "ArrayIndexOutOfBoundsException"
                 "ArrayStoreException" "AssertionError" "Boolean" "BootstrapMethodError"
                 "Byte" "Character" "Class" "ClassCastException" "ClassCircularityError"
                 "ClassFormatError" "ClassLoader" "ClassNotFoundException"
                 "ClassValue" "CloneNotSupportedException" "Compiler" "Deprecated"
                 "Double" "Enum" "EnumConstantNotPresentException" "Error"
                 "Exception" "ExceptionInInitializerError" "Float"
                 "FunctionalInterface" "IllegalAccessError" "IllegalAccessException"
                 "IllegalArgumentException" "IllegalCallerException"
                 "IllegalMonitorStateException" "IllegalStateException"
                 "IllegalThreadStateException" "IncompatibleClassChangeError"
                 "IndexOutOfBoundsException" "InheritableThreadLocal"
                 "InstantiationError" "InstantiationException" "Integer"
                 "InternalError" "InterruptedException" "LayerInstantiationException"
                 "LinkageError" "Long" "MatchException" "Math" "Module" "ModuleLayer"
                 "NegativeArraySizeException" "NoClassDefFoundError" "NoSuchFieldError"
                 "NoSuchFieldException" "NoSuchMethodError" "NoSuchMethodException"
                 "NullPointerException" "Number" "NumberFormatException" "Object"
                 "OutOfMemoryError" "Override" "Package" "Process" "ProcessBuilder"
                 "Record" "ReflectiveOperationException" "Runtime" "RuntimeException"
                 "RuntimePermission" "SafeVarargs" "ScopedValue" "SecurityException"
                 "SecurityManager" "Short" "StackOverflowError" "StackTraceElement"
                 "StrictMath" "String" "StringBuffer" "StringBuilder"
                 "StringIndexOutOfBoundsException" "StringTemplate" "SuppressWarnings"
                 "ThreadDeath" "ThreadGroup" "ThreadLocal" "Throwable"
                 "TypeNotPresentException" "UnknownError" "UnsatisfiedLinkError"
                 "UnsupportedClassVersionError" "UnsupportedOperationException"
                 "VerifyError" "VirtualMachineError" "Void" "WrongThreadException"))
      (puthash c t tbl))
    tbl)
  "Standard top-level classes and interfaces in `java.lang'.")

(defconst my/nav-java--jdk-module-prefixes
  ;; Ordered longest/most-specific prefix first so prefix match is unambiguous.
  '(("java.util.logging"        . "java.logging")
    ("java.net.http"            . "java.net.http")
    ("javax.sql.rowset"         . "java.sql.rowset")
    ("javax.transaction.xa"     . "java.transaction.xa")
    ("javax.lang.model"         . "java.compiler")
    ("javax.annotation.processing" . "java.compiler")
    ("javax.tools"              . "java.compiler")
    ("java.compiler"            . "java.compiler")
    ("java.sql"                 . "java.sql")
    ("javax.sql"                . "java.sql")
    ("java.xml"                 . "java.xml")
    ("javax.xml"                . "java.xml")
    ("org.w3c.dom"              . "java.xml")
    ("org.xml.sax"              . "java.xml")
    ("java.awt.datatransfer"    . "java.datatransfer")
    ("java.datatransfer"        . "java.datatransfer")
    ("java.awt"                 . "java.desktop")
    ("java.applet"              . "java.desktop")
    ("java.beans"               . "java.desktop")
    ("javax.accessibility"      . "java.desktop")
    ("javax.imageio"            . "java.desktop")
    ("javax.print"              . "java.desktop")
    ("javax.sound"              . "java.desktop")
    ("javax.swing"              . "java.desktop")
    ("java.instrument"          . "java.instrument")
    ("java.management"          . "java.management")
    ("javax.management"         . "java.management")
    ("java.naming"              . "java.naming")
    ("javax.naming"             . "java.naming")
    ("java.prefs"               . "java.prefs")
    ("java.rmi"                 . "java.rmi")
    ("javax.rmi"                . "java.rmi")
    ("java.scripting"           . "java.scripting")
    ("javax.script"             . "java.scripting")
    ("java.lang"                . "java.base")
    ("java.util"                . "java.base")
    ("java.io"                  . "java.base")
    ("java.nio"                 . "java.base")
    ("java.net"                 . "java.base")
    ("java.math"                . "java.base")
    ("java.text"                . "java.base")
    ("java.time"                . "java.base")
    ("java.security"            . "java.base")
    ("javax.crypto"             . "java.base")
    ("javax.net"                . "java.base")
    ("javax.security"           . "java.base")
    ("jdk.jfr"                  . "jdk.jfr")
    ("com.sun.net.httpserver"   . "jdk.httpserver")
    ("com.sun.management"       . "jdk.management")
    ("com.sun.source"           . "jdk.compiler")
    ("com.sun.jdi"              . "jdk.jdi")
    ("sun.misc"                 . "jdk.unsupported"))
  "Mapping from JDK package prefixes to OpenJDK module names.")

;;; ----------------------------------------------------------------------------
;;; 1. Workspace Index
;;; ----------------------------------------------------------------------------

(defun my/nav-java--index-add-file (idx file)
  "Register .java FILE into `my/nav-java-index' IDX."
  (let* ((base (file-name-nondirectory file))
         (simple (file-name-sans-extension base))
         (dir (file-name-directory file))
         (existing (gethash simple (my/nav-java-index-by-name idx))))
    (unless (member file existing)
      (puthash simple (cons file existing) (my/nav-java-index-by-name idx))
      (push file (gethash dir (my/nav-java-index-by-dir idx)))
      (cl-incf (my/nav-java-index-file-count idx)))))

(defun my/nav-java-build-index (roots)
  "Build a `my/nav-java-index' across ROOTS."
  (let* ((files (my/nav-discover-files roots '("java")))
         (idx (my/nav-java-index-create
               :roots roots
               :files files
               :by-name (make-hash-table :test 'equal :size (max 256 (length files)))
               :by-dir (make-hash-table :test 'equal :size (max 64 (/ (max 1 (length files)) 8)))
               :file-count 0)))
    (dolist (f files)
      (my/nav-java--index-add-file idx f))
    idx))

(defun my/nav-java-update-index-file (idx file)
  "Incrementally add FILE to Java workspace index IDX if needed."
  (when (and idx (stringp file) (string-suffix-p ".java" file))
    (let ((before (my/nav-java-index-file-count idx)))
      (my/nav-java--index-add-file idx file)
      (when (> (my/nav-java-index-file-count idx) before)
        (push file (my/nav-java-index-files idx))))))

(defun my/nav-java-index-stats (idx)
  "Return human-readable stats string for Java index IDX."
  (format "%d Java files (%d unique names)"
          (my/nav-java-index-file-count idx)
          (hash-table-count (my/nav-java-index-by-name idx))))

(defun my/nav-java--common-prefix-len (a b)
  "Return length of common directory prefix between paths A and B."
  (if (and (stringp a) (stringp b))
      (let ((len (min (length a) (length b)))
            (i 0))
        (while (and (< i len) (= (aref a i) (aref b i)))
          (setq i (1+ i)))
        i)
    0))

(defun my/nav-java--rank-candidate-files (files origin-file)
  "Rank candidate FILES by proximity to ORIGIN-FILE and non-test preference."
  (let ((origin-is-test (and (stringp origin-file)
                             (string-match-p "/tests?/" origin-file))))
    (sort (copy-sequence files)
          (lambda (a b)
            (let ((a-test (and (not origin-is-test) (string-match-p "/tests?/" a)))
                  (b-test (and (not origin-is-test) (string-match-p "/tests?/" b))))
              (cond
               ((and (not a-test) b-test) t)
               ((and a-test (not b-test)) nil)
               (t (> (my/nav-java--common-prefix-len a origin-file)
                     (my/nav-java--common-prefix-len b origin-file)))))))))

;;; ----------------------------------------------------------------------------
;;; 2. Online JDK Source Resolver & Local Cache
;;; ----------------------------------------------------------------------------

(defvar my/nav-java--jdk-missing-cache (make-hash-table :test 'equal)
  "Session-local negative cache of JDK URLs/FQNs that returned 404.")

(defun my/nav-java-jdk-module-for-package (pkg)
  "Return OpenJDK module name for package PKG, or nil if not a JDK package."
  (when (and (stringp pkg) (not (string-empty-p pkg)))
    (cl-loop for (prefix . mod) in my/nav-java--jdk-module-prefixes
             when (or (string= pkg prefix)
                      (string-prefix-p (concat prefix ".") pkg))
             return mod)))

(defun my/nav-java--split-fqn-for-jdk (fqn)
  "Split JDK FQN into (PACKAGE TOP-CLASS NESTED-PATH-OR-NIL).
Uses Java naming convention (lowercase package segments, uppercase top class)."
  (when (and (stringp fqn) (not (string-empty-p fqn)))
    (let* ((parts (split-string fqn "\\." t))
           (pkg-parts '())
           (cls-parts '())
           (in-class nil))
      (dolist (p parts)
        (if (or in-class
                (and (> (length p) 0)
                     (let ((c (aref p 0)))
                       (and (>= c ?A) (<= c ?Z)))))
            (progn
              (setq in-class t)
              (push p cls-parts))
          (push p pkg-parts)))
      (setq pkg-parts (nreverse pkg-parts)
            cls-parts (nreverse cls-parts))
      (when (and pkg-parts cls-parts)
        (list (string-join pkg-parts ".")
              (car cls-parts)
              (cdr cls-parts))))))

(defun my/nav-java--jdk-cache-file (module pkg top-class)
  "Return local cache path for JDK source MODULE / PKG / TOP-CLASS."
  (expand-file-name
   (format "jdk/%s/%s/%s/%s.java"
           my/nav-java-jdk-release
           module
           (replace-regexp-in-string "\\." "/" pkg)
           top-class)
   my/nav-cache-dir))

(defun my/nav-java--http-fetch-text (url)
  "Download URL synchronously via built-in `url.el'.
Return UTF-8 text on HTTP 200, or nil on error / non-200 status."
  (let ((url-request-method "GET")
        (url-show-status nil)
        (buf nil))
    (unwind-protect
        (condition-case nil
            (progn
              (setq buf (url-retrieve-synchronously
                         url t t my/nav-java-jdk-fetch-timeout))
              (when (buffer-live-p buf)
                (with-current-buffer buf
                  (let ((status (and (boundp 'url-http-response-status)
                                     url-http-response-status)))
                    (when (eql status 200)
                      (goto-char (point-min))
                      (when (re-search-forward "\r?\n\r?\n" nil t)
                        (decode-coding-string
                         (buffer-substring-no-properties (point) (point-max))
                         'utf-8)))))))
          (error nil))
      (when (buffer-live-p buf)
        (kill-buffer buf)))))

(defun my/nav-java-fetch-jdk-source (fqn)
  "Return local cached `.java' file path for JDK FQN, downloading if needed.
Returns nil if FQN is not a recognized JDK type or cannot be fetched."
  (when-let* ((split (my/nav-java--split-fqn-for-jdk fqn))
              (pkg (nth 0 split))
              (top-class (nth 1 split))
              (module (my/nav-java-jdk-module-for-package pkg)))
    (let* ((cache-file (my/nav-java--jdk-cache-file module pkg top-class))
           (miss-key (cons my/nav-java-jdk-release (concat pkg "." top-class))))
      (cond
       ((file-readable-p cache-file)
        cache-file)
       ((gethash miss-key my/nav-java--jdk-missing-cache)
        nil)
       ((not my/nav-java-jdk-fetch-online)
        nil)
       (t
        (let* ((relpath (concat (replace-regexp-in-string "\\." "/" pkg)
                                "/" top-class))
               (text nil))
          (unless noninteractive
            (message "Fetching JDK source %s.%s (%s)..."
                     pkg top-class my/nav-java-jdk-release))
          (cl-loop for platform in '("share" "unix")
                   for url = (format my/nav-java-jdk-url-template
                                     my/nav-java-jdk-release
                                     module platform relpath)
                   do (setq text (my/nav-java--http-fetch-text url))
                   when text return nil)
          (if text
              (progn
                (make-directory (file-name-directory cache-file) t)
                (let ((coding-system-for-write 'utf-8-unix))
                  (with-temp-file cache-file
                    (insert text)))
                cache-file)
            (puthash miss-key t my/nav-java--jdk-missing-cache)
            nil)))))))

;;; ----------------------------------------------------------------------------
;;; 3. Pure-Elisp Streaming Java Lexer
;;; ----------------------------------------------------------------------------

;; Token representation: [TYPE VALUE BEG END]
;; TYPE is one of: 'ident, 'string, 'char, 'number, 'punct, 'eof

(defsubst my/nav-java--tok-type (tok) (aref tok 0))
(defsubst my/nav-java--tok-val  (tok) (aref tok 1))
(defsubst my/nav-java--tok-beg  (tok) (aref tok 2))
(defsubst my/nav-java--tok-end  (tok) (aref tok 3))

(defconst my/nav-java--eof-token [eof "" 0 0])

(defun my/nav-java--skip-ws-and-comments (limit)
  "Advance point past whitespace and Java comments up to LIMIT."
  (let ((loop t))
    (while (and loop (< (point) limit))
      (skip-chars-forward " \t\r\n\f" limit)
      (if (and (< (1+ (point)) limit)
               (= (char-after) ?/))
          (let ((next (char-after (1+ (point)))))
            (cond
             ((= next ?/)
              (forward-char 2)
              (if (search-forward "\n" limit 'move)
                  nil
                (goto-char limit)))
             ((= next ?*)
              (forward-char 2)
              (unless (search-forward "*/" limit 'move)
                (goto-char limit)))
             (t (setq loop nil))))
        (setq loop nil)))))

(defun my/nav-java--skip-string-or-char (quote-char limit)
  "Skip a Java string, text block, or char literal starting at point up to LIMIT."
  (cond
   ;; Text block """..."""
   ((and (= quote-char ?\")
         (<= (+ (point) 3) limit)
         (= (char-after (1+ (point))) ?\")
         (= (char-after (+ (point) 2)) ?\"))
    (forward-char 3)
    (let ((done nil))
      (while (and (not done) (< (point) limit))
        (if (search-forward "\"\"\"" limit 'move)
            ;; Check if preceded by odd number of backslashes.
            (let ((p (- (point) 4))
                  (bs 0))
              (while (and (>= p (point-min)) (= (char-after p) ?\\))
                (setq bs (1+ bs) p (1- p)))
              (when (= (mod bs 2) 0)
                (setq done t)))
          (setq done t)))))
   ;; Regular string "..." or char '...'
   (t
    (forward-char 1)
    (let ((skip-set (if (= quote-char ?\") "^\"\\\\\n" "^'\\\\\n"))
          (done nil))
      (while (and (not done) (< (point) limit))
        (skip-chars-forward skip-set limit)
        (if (>= (point) limit)
            (setq done t)
          (let ((c (char-after)))
            (cond
             ((= c ?\\)
              (forward-char (min 2 (- limit (point)))))
             ((= c quote-char)
              (forward-char 1)
              (setq done t))
             (t
              ;; Unterminated literal on line; stop cleanly.
              (setq done t))))))))))

(defun my/nav-java--read-token (limit)
  "Read the next Java token before LIMIT and advance point.
Returns a vector [TYPE VALUE BEG END], or `my/nav-java--eof-token'."
  (my/nav-java--skip-ws-and-comments limit)
  (if (>= (point) limit)
      my/nav-java--eof-token
    (let ((beg (point))
          (ch (char-after)))
      (cond
       ;; Identifier / keyword
       ((or (and (>= ch ?a) (<= ch ?z))
            (and (>= ch ?A) (<= ch ?Z))
            (= ch ?_)
            (= ch ?$)
            (>= ch 128))
        (skip-chars-forward "[:alnum:]_$" limit)
        (vector 'ident (buffer-substring-no-properties beg (point)) beg (point)))
       ;; String or text block
       ((= ch ?\")
        (my/nav-java--skip-string-or-char ?\" limit)
        (vector 'string (buffer-substring-no-properties beg (point)) beg (point)))
       ;; Char literal
       ((= ch ?')
        (my/nav-java--skip-string-or-char ?' limit)
        (vector 'char (buffer-substring-no-properties beg (point)) beg (point)))
       ;; Number literal (including .5)
       ((or (and (>= ch ?0) (<= ch ?9))
            (and (= ch ?.)
                 (< (1+ beg) limit)
                 (let ((c2 (char-after (1+ beg))))
                   (and (>= c2 ?0) (<= c2 ?9)))))
        (skip-chars-forward "0-9a-fA-FxXbB_pPlLfFdD" limit)
        (when (and (< (point) limit) (= (char-after) ?.)
                   (not (and (< (1+ (point)) limit)
                             (let ((c2 (char-after (1+ (point)))))
                               (or (and (>= c2 ?a) (<= c2 ?z))
                                   (and (>= c2 ?A) (<= c2 ?Z))
                                   (= c2 ?_) (= c2 ?$))))))
          (forward-char 1)
          (skip-chars-forward "0-9a-fA-F_pPlLfFdD" limit))
        ;; Handle exponent sign e+5 / e-5
        (when (and (< (1+ (point)) limit)
                   (memq (char-before) '(?e ?E ?p ?P))
                   (memq (char-after) '(?+ ?-)))
          (forward-char 1)
          (skip-chars-forward "0-9_lLfFdD" limit))
        (vector 'number (buffer-substring-no-properties beg (point)) beg (point)))
       ;; Multi-char and single-char punctuation.
       ;; IMPORTANT: Keep `<' and `>' single-char so nested generics like
       ;; `List<Map<String, List<Integer>>>' always tokenize cleanly!
       (t
        (let ((c2 (and (< (1+ beg) limit) (char-after (1+ beg))))
              (c3 (and (< (+ 2 beg) limit) (char-after (+ 2 beg)))))
          (cond
           ((and (= ch ?.) (eql c2 ?.) (eql c3 ?.))
            (forward-char 3) (vector 'punct "..." beg (point)))
           ((and (= ch ?:) (eql c2 ?:))
            (forward-char 2) (vector 'punct "::" beg (point)))
           ((and (= ch ?-) (eql c2 ?>))
            (forward-char 2) (vector 'punct "->" beg (point)))
           ((and (= ch ?=) (eql c2 ?=))
            (forward-char 2) (vector 'punct "==" beg (point)))
           ((and (= ch ?!) (eql c2 ?=))
            (forward-char 2) (vector 'punct "!=" beg (point)))
           ((and (= ch ?&) (eql c2 ?&))
            (forward-char 2) (vector 'punct "&&" beg (point)))
           ((and (= ch ?|) (eql c2 ?|))
            (forward-char 2) (vector 'punct "||" beg (point)))
           ((and (= ch ?+) (eql c2 ?+))
            (forward-char 2) (vector 'punct "++" beg (point)))
           ((and (= ch ?-) (eql c2 ?-))
            (forward-char 2) (vector 'punct "--" beg (point)))
           ((and (memq ch '(?+ ?- ?* ?/ ?% ?& ?| ?^)) (eql c2 ?=))
            (forward-char 2)
            (vector 'punct (buffer-substring-no-properties beg (point)) beg (point)))
           (t
            (forward-char 1)
            (vector 'punct (char-to-string ch) beg (point))))))))))

(defun my/nav-java--skip-balanced (open-ch close-ch limit)
  "Skip from just after OPEN-CH to just after its matching CLOSE-CH before LIMIT.
Respects comments, strings, text blocks, and char literals.
Returns the position right after CLOSE-CH (or LIMIT if unclosed)."
  (let ((depth 1)
        (interesting (format "^%c%c/\"'" open-ch close-ch)))
    (while (and (> depth 0) (< (point) limit))
      (skip-chars-forward interesting limit)
      (when (< (point) limit)
        (let ((ch (char-after)))
          (cond
           ((= ch open-ch)
            (setq depth (1+ depth))
            (forward-char 1))
           ((= ch close-ch)
            (setq depth (1- depth))
            (forward-char 1))
           ((= ch ?/)
            (let ((next (and (< (1+ (point)) limit) (char-after (1+ (point))))))
              (cond
               ((eql next ?/)
                (forward-char 2)
                (unless (search-forward "\n" limit 'move) (goto-char limit)))
               ((eql next ?*)
                (forward-char 2)
                (unless (search-forward "*/" limit 'move) (goto-char limit)))
               (t (forward-char 1)))))
           ((or (= ch ?\") (= ch ?'))
            (my/nav-java--skip-string-or-char ch limit))
           (t (forward-char 1))))))
    (point)))

(defun my/nav-java--lex-region (beg end)
  "Lex Java source in current buffer between BEG and END into a vector of tokens."
  (save-excursion
    (goto-char beg)
    (let ((toks '())
          (tok nil))
      (while (not (eq (my/nav-java--tok-type
                       (setq tok (my/nav-java--read-token end)))
                      'eof))
        (push tok toks))
      (vconcat (nreverse toks)))))

;;; ----------------------------------------------------------------------------
;;; 4. Recursive-Descent Structural Java Parser (Outline + Spans)
;;; ----------------------------------------------------------------------------

;; Parser state: operates on current buffer up to `limit' with a 1-token
;; lookahead buffer so we can skip method bodies at C speed with zero token
;; allocation inside bodies!

(cl-defstruct (my/nav-java--pstate (:constructor my/nav-java--pstate-create))
  limit
  cur       ; current lookahead token
  next-pos) ; buffer pos right after `cur'

(defun my/nav-java--p-init (beg limit)
  "Initialize parser state at BEG up to LIMIT."
  (goto-char beg)
  (let ((tok (my/nav-java--read-token limit)))
    (my/nav-java--pstate-create :limit limit :cur tok :next-pos (point))))

(defsubst my/nav-java--p-tok (ps) (my/nav-java--pstate-cur ps))

(defsubst my/nav-java--p-eof-p (ps)
  (eq (my/nav-java--tok-type (my/nav-java--pstate-cur ps)) 'eof))

(defsubst my/nav-java--p-at-p (ps val)
  (let ((tok (my/nav-java--pstate-cur ps)))
    (and (not (eq (my/nav-java--tok-type tok) 'eof))
         (string= (my/nav-java--tok-val tok) val))))

(defsubst my/nav-java--p-ident-p (ps)
  (eq (my/nav-java--tok-type (my/nav-java--pstate-cur ps)) 'ident))

(defun my/nav-java--p-advance (ps)
  "Consume and return current token in PS, loading the next lookahead token."
  (let ((old (my/nav-java--pstate-cur ps)))
    (goto-char (my/nav-java--pstate-next-pos ps))
    (setf (my/nav-java--pstate-cur ps)
          (my/nav-java--read-token (my/nav-java--pstate-limit ps)))
    (setf (my/nav-java--pstate-next-pos ps) (point))
    old))

(defun my/nav-java--p-reset-at (ps pos)
  "Reposition parser PS to buffer position POS."
  (goto-char pos)
  (setf (my/nav-java--pstate-cur ps)
        (my/nav-java--read-token (my/nav-java--pstate-limit ps)))
  (setf (my/nav-java--pstate-next-pos ps) (point)))

(defun my/nav-java--p-skip-balanced (ps open-str open-ch close-ch)
  "If PS is at OPEN-STR, skip to matching CLOSE-CH and return (BEG . END)."
  (when (my/nav-java--p-at-p ps open-str)
    (let* ((beg (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
           (after-open (my/nav-java--tok-end (my/nav-java--p-tok ps))))
      (goto-char after-open)
      (let ((end (my/nav-java--skip-balanced open-ch close-ch
                                             (my/nav-java--pstate-limit ps))))
        (my/nav-java--p-reset-at ps end)
        (cons beg end)))))

(defun my/nav-java--p-parse-qualified-name (ps)
  "Parse a dotted identifier `a.b.c' and return (NAME . BEG-POS) or nil."
  (when (my/nav-java--p-ident-p ps)
    (let* ((first (my/nav-java--p-advance ps))
           (beg (my/nav-java--tok-beg first))
           (parts (list (my/nav-java--tok-val first)))
           (loop t))
      (while (and loop (my/nav-java--p-at-p ps "."))
        (let ((dot-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
          (my/nav-java--p-advance ps)
          (if (my/nav-java--p-ident-p ps)
              (push (my/nav-java--tok-val (my/nav-java--p-advance ps)) parts)
            ;; Put back dot if not followed by ident (e.g. `.*' or `.class')
            (my/nav-java--p-reset-at ps dot-pos)
            (setq loop nil))))
      (cons (string-join (nreverse parts) ".") beg))))

(defun my/nav-java--p-skip-annotations (ps)
  "Skip zero or more Java annotations (`@Name', `@pkg.Name(...)') in PS.
Does NOT consume `@interface'."
  (let ((loop t))
    (while (and loop (my/nav-java--p-at-p ps "@"))
      (let ((at-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
        (my/nav-java--p-advance ps)
        (if (my/nav-java--p-at-p ps "interface")
            (progn
              ;; This is `@interface' declaration, not an annotation!
              (my/nav-java--p-reset-at ps at-pos)
              (setq loop nil))
          (my/nav-java--p-parse-qualified-name ps)
          (when (my/nav-java--p-at-p ps "(")
            (my/nav-java--p-skip-balanced ps "(" ?\( ?\))))))))

(defun my/nav-java--p-parse-modifiers (ps)
  "Parse interleaved annotations and modifier keywords; return modifier list."
  (let ((mods '())
        (loop t))
    (while loop
      (my/nav-java--p-skip-annotations ps)
      (if (and (my/nav-java--p-ident-p ps)
               (gethash (my/nav-java--tok-val (my/nav-java--p-tok ps))
                        my/nav-java--modifiers))
          (push (my/nav-java--tok-val (my/nav-java--p-advance ps)) mods)
        (setq loop nil)))
    (nreverse mods)))

(defun my/nav-java--p-parse-type-args (ps)
  "Parse generic type argument list `<Arg1, Arg2, ...>' from PS."
  (when (my/nav-java--p-at-p ps "<")
    (my/nav-java--p-advance ps)
    (let ((args '()))
      (while (and (not (my/nav-java--p-eof-p ps))
                  (not (my/nav-java--p-at-p ps ">")))
        (my/nav-java--p-skip-annotations ps)
        (let ((arg
               (if (my/nav-java--p-at-p ps "?")
                   (let ((qpos (my/nav-java--tok-beg (my/nav-java--p-advance ps)))
                         (bound nil))
                     (cond
                      ((my/nav-java--p-at-p ps "extends")
                       (my/nav-java--p-advance ps)
                       (setq bound (cons 'extends (my/nav-java--p-parse-typeref ps))))
                      ((my/nav-java--p-at-p ps "super")
                       (my/nav-java--p-advance ps)
                       (setq bound (cons 'super (my/nav-java--p-parse-typeref ps)))))
                     (my/nav-java-typeref-create
                      :name "?" :args nil :array-dims 0
                      :wildcard-bound bound :pos qpos))
                 (my/nav-java--p-parse-typeref ps))))
          (if arg
              (push arg args)
            ;; Recovery: advance past unexpected token
            (my/nav-java--p-advance ps)))
        (when (my/nav-java--p-at-p ps ",")
          (my/nav-java--p-advance ps)))
      (when (my/nav-java--p-at-p ps ">")
        (my/nav-java--p-advance ps))
      (nreverse args))))

(defun my/nav-java--p-parse-typeref (ps)
  "Parse a Java type reference (with generics, nested types, arrays) from PS."
  (my/nav-java--p-skip-annotations ps)
  (when (my/nav-java--p-ident-p ps)
    (let* ((first (my/nav-java--p-advance ps))
           (pos (my/nav-java--tok-beg first))
           (parts (list (my/nav-java--tok-val first)))
           (args nil)
           (dims 0))
      (when (my/nav-java--p-at-p ps "<")
        (setq args (my/nav-java--p-parse-type-args ps)))
      ;; Handle qualified / nested types like `java.util.Map.Entry<K, V>'
      ;; or `Outer<A>.@Anno Inner<B>'.
      (let ((dot-loop t))
        (while (and dot-loop (my/nav-java--p-at-p ps "."))
          (let ((dot-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
            (my/nav-java--p-advance ps)
            (my/nav-java--p-skip-annotations ps)
            (if (my/nav-java--p-ident-p ps)
                (let ((seg (my/nav-java--p-advance ps)))
                  (push (my/nav-java--tok-val seg) parts)
                  (setq pos (my/nav-java--tok-beg seg))
                  (when (my/nav-java--p-at-p ps "<")
                    (setq args (my/nav-java--p-parse-type-args ps))))
              (my/nav-java--p-reset-at ps dot-pos)
              (setq dot-loop nil)))))
      ;; Array brackets `[]' (possibly annotated `String @NonNull []')
      (let ((arr-loop t))
        (while arr-loop
          (let ((save-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
            (my/nav-java--p-skip-annotations ps)
            (if (my/nav-java--p-at-p ps "[")
                (progn
                  (my/nav-java--p-advance ps)
                  (when (my/nav-java--p-at-p ps "]")
                    (my/nav-java--p-advance ps))
                  (setq dims (1+ dims)))
              (my/nav-java--p-reset-at ps save-pos)
              (setq arr-loop nil)))))
      (my/nav-java-typeref-create
       :name (string-join (nreverse parts) ".")
       :args args
       :array-dims dims
       :pos pos))))

(defun my/nav-java--p-parse-type-params (ps)
  "Parse declaration type parameter list `<T extends A & B, U>' from PS."
  (when (my/nav-java--p-at-p ps "<")
    (my/nav-java--p-advance ps)
    (let ((params '()))
      (while (and (not (my/nav-java--p-eof-p ps))
                  (not (my/nav-java--p-at-p ps ">")))
        (my/nav-java--p-skip-annotations ps)
        (if (my/nav-java--p-ident-p ps)
            (let* ((tok (my/nav-java--p-advance ps))
                   (name (my/nav-java--tok-val tok))
                   (pos (my/nav-java--tok-beg tok))
                   (bounds '()))
              (when (my/nav-java--p-at-p ps "extends")
                (my/nav-java--p-advance ps)
                (let ((b (my/nav-java--p-parse-typeref ps)))
                  (when b (push b bounds)))
                (while (my/nav-java--p-at-p ps "&")
                  (my/nav-java--p-advance ps)
                  (let ((b (my/nav-java--p-parse-typeref ps)))
                    (when b (push b bounds)))))
              (push (my/nav-java-tparam-create
                     :name name :bounds (nreverse bounds) :pos pos)
                    params))
          (my/nav-java--p-advance ps))
        (when (my/nav-java--p-at-p ps ",")
          (my/nav-java--p-advance ps)))
      (when (my/nav-java--p-at-p ps ">")
        (my/nav-java--p-advance ps))
      (nreverse params))))

(defun my/nav-java--p-parse-params (ps)
  "Parse formal parameter list `(Type1 a, final Type2... b)' from PS."
  (when (my/nav-java--p-at-p ps "(")
    (my/nav-java--p-advance ps)
    (let ((params '()))
      (while (and (not (my/nav-java--p-eof-p ps))
                  (not (my/nav-java--p-at-p ps ")")))
        (my/nav-java--p-parse-modifiers ps)
        (let ((type (my/nav-java--p-parse-typeref ps))
              (varargs nil))
          (my/nav-java--p-skip-annotations ps)
          (when (my/nav-java--p-at-p ps "...")
            (my/nav-java--p-advance ps)
            (setq varargs t)
            (when type
              (cl-incf (my/nav-java-typeref-array-dims type))))
          (cond
           ;; Receiver parameter `MyClass.this' — skip it
           ((and type (my/nav-java--p-at-p ps "this"))
            (my/nav-java--p-advance ps))
           ((and type (my/nav-java--p-ident-p ps))
            (let* ((ntok (my/nav-java--p-advance ps))
                   (name (my/nav-java--tok-val ntok))
                   (npos (my/nav-java--tok-beg ntok)))
              ;; Handle qualified receiver parameter `Outer.this'
              (if (my/nav-java--p-at-p ps ".")
                  (progn
                    (while (and (not (my/nav-java--p-eof-p ps))
                                (not (my/nav-java--p-at-p ps ","))
                                (not (my/nav-java--p-at-p ps ")")))
                      (my/nav-java--p-advance ps)))
                ;; C-style array brackets after param name: `String args[]'
                (while (my/nav-java--p-at-p ps "[")
                  (my/nav-java--p-advance ps)
                  (when (my/nav-java--p-at-p ps "]")
                    (my/nav-java--p-advance ps))
                  (cl-incf (my/nav-java-typeref-array-dims type)))
                (push (my/nav-java-param-create
                       :name name :type type :varargs varargs :pos npos)
                      params))))
           (t
            ;; Recovery
            (unless (or (my/nav-java--p-at-p ps ",")
                        (my/nav-java--p-at-p ps ")"))
              (my/nav-java--p-advance ps)))))
        (when (my/nav-java--p-at-p ps ",")
          (my/nav-java--p-advance ps)))
      (when (my/nav-java--p-at-p ps ")")
        (my/nav-java--p-advance ps))
      (nreverse params))))

(defun my/nav-java--p-skip-until-delim (ps stop-set)
  "Skip balanced expressions in PS until one of STOP-SET at depth 0."
  (while (and (not (my/nav-java--p-eof-p ps))
              (not (member (my/nav-java--tok-val (my/nav-java--p-tok ps)) stop-set)))
    (let ((val (my/nav-java--tok-val (my/nav-java--p-tok ps))))
      (cond
       ((string= val "(") (my/nav-java--p-skip-balanced ps "(" ?\( ?\)))
       ((string= val "{") (my/nav-java--p-skip-balanced ps "{" ?\{ ?\}))
       ((string= val "[") (my/nav-java--p-skip-balanced ps "[" ?\[ ?\]))
       (t (my/nav-java--p-advance ps))))))

(defun my/nav-java--p-parse-enum-constants (ps type-obj)
  "Parse enum constants at the beginning of TYPE-OBJ's body."
  (let ((enum-typeref (my/nav-java-typeref-create
                       :name (my/nav-java-type-name type-obj)
                       :args nil :array-dims 0
                       :pos (my/nav-java-type-name-pos type-obj)))
        (done nil))
    (while (and (not done)
                (not (my/nav-java--p-eof-p ps))
                (not (my/nav-java--p-at-p ps "}"))
                (not (my/nav-java--p-at-p ps ";")))
      (my/nav-java--p-skip-annotations ps)
      (if (my/nav-java--p-ident-p ps)
          (let* ((tok (my/nav-java--p-advance ps))
                 (name (my/nav-java--tok-val tok))
                 (pos (my/nav-java--tok-beg tok)))
            (when (my/nav-java--p-at-p ps "(")
              (my/nav-java--p-skip-balanced ps "(" ?\( ?\)))
            (when (my/nav-java--p-at-p ps "{")
              (my/nav-java--p-skip-balanced ps "{" ?\{ ?\}))
            (push (my/nav-java-field-create
                   :name name :type enum-typeref
                   :modifiers '("public" "static" "final")
                   :beg pos :end (my/nav-java--tok-beg (my/nav-java--p-tok ps))
                   :name-pos pos)
                  (my/nav-java-type-fields type-obj))
            (cond
             ((my/nav-java--p-at-p ps ",")
              (my/nav-java--p-advance ps))
             ((my/nav-java--p-at-p ps ";")
              (my/nav-java--p-advance ps)
              (setq done t))
             (t (setq done t))))
        (setq done t)))
    (when (my/nav-java--p-at-p ps ";")
      (my/nav-java--p-advance ps))
    ;; Synthesize implicit enum static methods `values()' and `valueOf(String)'.
    (let ((arr-type (my/nav-java-typeref-create
                     :name (my/nav-java-type-name type-obj)
                     :array-dims 1 :pos (my/nav-java-type-name-pos type-obj)))
          (str-type (my/nav-java-typeref-create
                     :name "String" :array-dims 0 :pos (my/nav-java-type-name-pos type-obj))))
      (push (my/nav-java-method-create
             :name "values" :return-type arr-type :params nil
             :modifiers '("public" "static")
             :name-pos (my/nav-java-type-name-pos type-obj))
            (my/nav-java-type-methods type-obj))
      (push (my/nav-java-method-create
             :name "valueOf" :return-type enum-typeref
             :params (list (my/nav-java-param-create :name "name" :type str-type))
             :modifiers '("public" "static")
             :name-pos (my/nav-java-type-name-pos type-obj))
            (my/nav-java-type-methods type-obj)))))

(defun my/nav-java--p-parse-type-decl (ps pkg enclosing-fqn mods file buf all-types-cell)
  "Parse a class/interface/enum/record/@interface declaration from PS.
Appends all parsed types (including nested) to ALL-TYPES-CELL."
  (let* ((decl-beg (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
         (kind
          (cond
           ((my/nav-java--p-at-p ps "class")     (my/nav-java--p-advance ps) 'class)
           ((my/nav-java--p-at-p ps "interface") (my/nav-java--p-advance ps) 'interface)
           ((my/nav-java--p-at-p ps "enum")      (my/nav-java--p-advance ps) 'enum)
           ((my/nav-java--p-at-p ps "record")    (my/nav-java--p-advance ps) 'record)
           ((my/nav-java--p-at-p ps "@")
            (my/nav-java--p-advance ps)
            (when (my/nav-java--p-at-p ps "interface")
              (my/nav-java--p-advance ps))
            'annotation))))
    (when (and kind (my/nav-java--p-ident-p ps))
      (let* ((ntok (my/nav-java--p-advance ps))
             (name (my/nav-java--tok-val ntok))
             (npos (my/nav-java--tok-beg ntok))
             (fqn (cond
                   (enclosing-fqn (concat enclosing-fqn "." name))
                   ((and pkg (not (string-empty-p pkg))) (concat pkg "." name))
                   (t name)))
             (tparams (my/nav-java--p-parse-type-params ps))
             (record-params (when (eq kind 'record)
                              (my/nav-java--p-parse-params ps)))
             (extends-list '())
             (implements-list '()))
        ;; Parse `extends', `implements', `permits' clauses before `{'.
        (while (and (not (my/nav-java--p-eof-p ps))
                    (not (my/nav-java--p-at-p ps "{"))
                    (not (my/nav-java--p-at-p ps ";")))
          (cond
           ((my/nav-java--p-at-p ps "extends")
            (my/nav-java--p-advance ps)
            (let ((tr (my/nav-java--p-parse-typeref ps)))
              (when tr (push tr extends-list)))
            (while (my/nav-java--p-at-p ps ",")
              (my/nav-java--p-advance ps)
              (let ((tr (my/nav-java--p-parse-typeref ps)))
                (when tr (push tr extends-list)))))
           ((my/nav-java--p-at-p ps "implements")
            (my/nav-java--p-advance ps)
            (let ((tr (my/nav-java--p-parse-typeref ps)))
              (when tr (push tr implements-list)))
            (while (my/nav-java--p-at-p ps ",")
              (my/nav-java--p-advance ps)
              (let ((tr (my/nav-java--p-parse-typeref ps)))
                (when tr (push tr implements-list)))))
           ((my/nav-java--p-at-p ps "permits")
            (my/nav-java--p-advance ps)
            (my/nav-java--p-parse-typeref ps)
            (while (my/nav-java--p-at-p ps ",")
              (my/nav-java--p-advance ps)
              (my/nav-java--p-parse-typeref ps)))
           (t (my/nav-java--p-advance ps))))
        (let ((type-obj (my/nav-java-type-create
                         :name name
                         :fqn fqn
                         :enclosing-fqn enclosing-fqn
                         :kind kind
                         :modifiers mods
                         :type-params tparams
                         :extends (nreverse extends-list)
                         :implements (nreverse implements-list)
                         :file file
                         :buffer buf
                         :beg decl-beg
                         :name-pos npos)))
          ;; Synthesize record component fields, accessor methods, and canonical ctor.
          (when (and (eq kind 'record) record-params)
            (dolist (rp record-params)
              (push (my/nav-java-field-create
                     :name (my/nav-java-param-name rp)
                     :type (my/nav-java-param-type rp)
                     :modifiers '("private" "final")
                     :beg (my/nav-java-param-pos rp)
                     :end (my/nav-java-param-pos rp)
                     :name-pos (my/nav-java-param-pos rp))
                    (my/nav-java-type-fields type-obj))
              (push (my/nav-java-method-create
                     :name (my/nav-java-param-name rp)
                     :return-type (my/nav-java-param-type rp)
                     :params nil
                     :modifiers '("public")
                     :name-pos (my/nav-java-param-pos rp))
                    (my/nav-java-type-methods type-obj)))
            (push (my/nav-java-method-create
                   :name name :return-type nil :params record-params
                   :modifiers '("public") :is-constructor t
                   :name-pos npos)
                  (my/nav-java-type-methods type-obj)))
          (push type-obj (car all-types-cell))
          (when (my/nav-java--p-at-p ps "{")
            (let ((body-beg (my/nav-java--tok-beg (my/nav-java--p-advance ps))))
              (setf (my/nav-java-type-body-beg type-obj) body-beg)
              (when (eq kind 'enum)
                (my/nav-java--p-parse-enum-constants ps type-obj))
              (my/nav-java--p-parse-type-body ps pkg type-obj file buf all-types-cell)
              (when (my/nav-java--p-at-p ps "}")
                (let ((end (my/nav-java--tok-end (my/nav-java--p-advance ps))))
                  (setf (my/nav-java-type-body-end type-obj) end
                        (my/nav-java-type-end type-obj) end)))))
          (setf (my/nav-java-type-fields type-obj)
                (nreverse (my/nav-java-type-fields type-obj))
                (my/nav-java-type-methods type-obj)
                (nreverse (my/nav-java-type-methods type-obj))
                (my/nav-java-type-nested-types type-obj)
                (nreverse (my/nav-java-type-nested-types type-obj)))
          type-obj)))))

(defun my/nav-java--p-parse-type-body (ps pkg type-obj file buf all-types-cell)
  "Parse members inside TYPE-OBJ's `{ ... }' body until matching `}'."
  (let ((type-name (my/nav-java-type-name type-obj))
        (type-fqn (my/nav-java-type-fqn type-obj)))
    (while (and (not (my/nav-java--p-eof-p ps))
                (not (my/nav-java--p-at-p ps "}")))
      (cond
       ((my/nav-java--p-at-p ps ";")
        (my/nav-java--p-advance ps))
       (t
        (let* ((member-beg (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
               (mods (my/nav-java--p-parse-modifiers ps)))
          (cond
           ((or (my/nav-java--p-eof-p ps) (my/nav-java--p-at-p ps "}"))
            nil)
           ;; Static or instance initializer block `{ ... }'
           ((my/nav-java--p-at-p ps "{")
            (when-let* ((span (my/nav-java--p-skip-balanced ps "{" ?\{ ?\})))
              (push span (my/nav-java-type-initializers type-obj))))
           ;; Nested type declaration
           ((or (my/nav-java--p-at-p ps "class")
                (my/nav-java--p-at-p ps "interface")
                (my/nav-java--p-at-p ps "enum")
                (my/nav-java--p-at-p ps "record")
                (my/nav-java--p-at-p ps "@"))
            (let ((nested (my/nav-java--p-parse-type-decl
                           ps pkg type-fqn mods file buf all-types-cell)))
              (when nested
                (push nested (my/nav-java-type-nested-types type-obj)))))
           (t
            ;; Method, constructor, or field declaration.
            (let ((mtparams (my/nav-java--p-parse-type-params ps)))
              ;; Check for constructor: `TypeName(' or compact record ctor `TypeName {'
              (let ((is-ctor nil)
                    (ctor-pos nil))
                (when (and (my/nav-java--p-ident-p ps)
                           (string= (my/nav-java--tok-val (my/nav-java--p-tok ps))
                                    type-name))
                  (let ((save-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
                    (my/nav-java--p-advance ps)
                    (if (or (my/nav-java--p-at-p ps "(")
                            (and (eq (my/nav-java-type-kind type-obj) 'record)
                                 (my/nav-java--p-at-p ps "{")))
                        (setq is-ctor t ctor-pos save-pos)
                      (my/nav-java--p-reset-at ps save-pos))))
                (cond
                 ;; Constructor
                 (is-ctor
                  (let ((params (when (my/nav-java--p-at-p ps "(")
                                  (my/nav-java--p-parse-params ps)))
                        (body-span nil))
                    (when (my/nav-java--p-at-p ps "throws")
                      (my/nav-java--p-skip-until-delim ps '("{" ";" "}")))
                    (when (my/nav-java--p-at-p ps "{")
                      (setq body-span (my/nav-java--p-skip-balanced ps "{" ?\{ ?\})))
                    (when (my/nav-java--p-at-p ps ";")
                      (my/nav-java--p-advance ps))
                    (push (my/nav-java-method-create
                           :name type-name
                           :return-type nil
                           :type-params mtparams
                           :params params
                           :modifiers mods
                           :is-constructor t
                           :beg member-beg
                           :end (or (cdr body-span)
                                    (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
                           :name-pos ctor-pos
                           :body-beg (car body-span)
                           :body-end (cdr body-span))
                          (my/nav-java-type-methods type-obj))))
                 ;; Method or Field
                 (t
                  (let ((ret-or-field-type (my/nav-java--p-parse-typeref ps)))
                    (if (and ret-or-field-type (my/nav-java--p-ident-p ps))
                        (let* ((ntok (my/nav-java--p-advance ps))
                               (mname (my/nav-java--tok-val ntok))
                               (mpos (my/nav-java--tok-beg ntok)))
                          (if (my/nav-java--p-at-p ps "(")
                              ;; Method declaration
                              (let ((params (my/nav-java--p-parse-params ps))
                                    (body-span nil))
                                ;; C-style trailing array dims on return type: `int foo()[]'
                                (while (my/nav-java--p-at-p ps "[")
                                  (my/nav-java--p-advance ps)
                                  (when (my/nav-java--p-at-p ps "]")
                                    (my/nav-java--p-advance ps))
                                  (cl-incf (my/nav-java-typeref-array-dims ret-or-field-type)))
                                ;; Optional `throws ...' or annotation `default ...'
                                (when (or (my/nav-java--p-at-p ps "throws")
                                          (my/nav-java--p-at-p ps "default"))
                                  (my/nav-java--p-skip-until-delim ps '("{" ";" "}")))
                                (cond
                                 ((my/nav-java--p-at-p ps "{")
                                  (setq body-span
                                        (my/nav-java--p-skip-balanced ps "{" ?\{ ?\})))
                                 ((my/nav-java--p-at-p ps ";")
                                  (my/nav-java--p-advance ps)))
                                (push (my/nav-java-method-create
                                       :name mname
                                       :return-type ret-or-field-type
                                       :type-params mtparams
                                       :params params
                                       :modifiers mods
                                       :is-constructor nil
                                       :beg member-beg
                                       :end (or (cdr body-span)
                                                (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
                                       :name-pos mpos
                                       :body-beg (car body-span)
                                       :body-end (cdr body-span))
                                      (my/nav-java-type-methods type-obj)))
                            ;; Field declaration (possibly multi-declarator `int a = 1, b[], c;')
                            (let ((continue-decls t)
                                  (cur-name mname)
                                  (cur-pos mpos))
                              (while continue-decls
                                (let ((ftype (copy-my/nav-java-typeref ret-or-field-type))
                                      (ibeg nil)
                                      (iend nil))
                                  (while (my/nav-java--p-at-p ps "[")
                                    (my/nav-java--p-advance ps)
                                    (when (my/nav-java--p-at-p ps "]")
                                      (my/nav-java--p-advance ps))
                                    (cl-incf (my/nav-java-typeref-array-dims ftype)))
                                  (when (my/nav-java--p-at-p ps "=")
                                    (my/nav-java--p-advance ps)
                                    (setq ibeg (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
                                    (my/nav-java--p-skip-until-delim ps '("," ";" "}"))
                                    (setq iend (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
                                  (push (my/nav-java-field-create
                                         :name cur-name
                                         :type ftype
                                         :modifiers mods
                                         :init-beg ibeg
                                         :init-end iend
                                         :beg member-beg
                                         :end (my/nav-java--tok-beg (my/nav-java--p-tok ps))
                                         :name-pos cur-pos)
                                        (my/nav-java-type-fields type-obj)))
                                (if (my/nav-java--p-at-p ps ",")
                                    (progn
                                      (my/nav-java--p-advance ps)
                                      (if (my/nav-java--p-ident-p ps)
                                          (let ((next-tok (my/nav-java--p-advance ps)))
                                            (setq cur-name (my/nav-java--tok-val next-tok)
                                                  cur-pos (my/nav-java--tok-beg next-tok)))
                                        (setq continue-decls nil)))
                                  (setq continue-decls nil)))
                              (when (my/nav-java--p-at-p ps ";")
                                (my/nav-java--p-advance ps)))))
                      ;; Recovery if unexpected token inside type body
                      (unless (or (my/nav-java--p-eof-p ps)
                                  (my/nav-java--p-at-p ps "}"))
                        (let ((before-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
                          (my/nav-java--p-skip-until-delim ps '(";" "}"))
                          (when (my/nav-java--p-at-p ps ";")
                            (my/nav-java--p-advance ps))
                          (when (and (not (my/nav-java--p-eof-p ps))
                                     (not (my/nav-java--p-at-p ps "}"))
                                     (= before-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
                            (my/nav-java--p-advance ps))))))))))))))))))

(defun my/nav-java-parse-current-buffer (&optional file)
  "Parse the current buffer as a Java compilation unit (`my/nav-java-unit')."
  (save-excursion
    (save-restriction
      (widen)
      (let* ((ps (my/nav-java--p-init (point-min) (point-max)))
             (pkg nil)
             (imports '())
             (top-types '())
             (all-types-cell (list nil))
             (buf (unless file (current-buffer))))
        (while (not (my/nav-java--p-eof-p ps))
          (let ((before-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps)))
                (mods (my/nav-java--p-parse-modifiers ps)))
            (cond
             ((my/nav-java--p-eof-p ps) nil)
             ((my/nav-java--p-at-p ps ";")
              (my/nav-java--p-advance ps))
             ;; package declaration
             ((my/nav-java--p-at-p ps "package")
              (my/nav-java--p-advance ps)
              (when-let* ((qn (my/nav-java--p-parse-qualified-name ps)))
                (setq pkg (car qn)))
              (when (my/nav-java--p-at-p ps ";")
                (my/nav-java--p-advance ps)))
             ;; import declaration
             ((my/nav-java--p-at-p ps "import")
              (let ((ibeg (my/nav-java--tok-beg (my/nav-java--p-advance ps)))
                    (is-static nil)
                    (is-wild nil)
                    (fqn nil))
                (when (my/nav-java--p-at-p ps "static")
                  (my/nav-java--p-advance ps)
                  (setq is-static t))
                (when-let* ((qn (my/nav-java--p-parse-qualified-name ps)))
                  (setq fqn (car qn)))
                (when (my/nav-java--p-at-p ps ".")
                  (my/nav-java--p-advance ps)
                  (when (my/nav-java--p-at-p ps "*")
                    (my/nav-java--p-advance ps)
                    (setq is-wild t)))
                (let ((iend (my/nav-java--tok-end (my/nav-java--p-tok ps))))
                  (when (my/nav-java--p-at-p ps ";")
                    (my/nav-java--p-advance ps))
                  (when fqn
                    (push (my/nav-java-import-create
                           :fqn fqn :wildcard is-wild :static is-static
                           :beg ibeg :end iend)
                          imports)))))
             ;; Top-level type declaration
             ((or (my/nav-java--p-at-p ps "class")
                  (my/nav-java--p-at-p ps "interface")
                  (my/nav-java--p-at-p ps "enum")
                  (my/nav-java--p-at-p ps "record")
                  (my/nav-java--p-at-p ps "@"))
              (let ((td (my/nav-java--p-parse-type-decl
                         ps pkg nil mods file buf all-types-cell)))
                (when td (push td top-types))))
             ;; module-info.java: skip module { ... }
             ((or (my/nav-java--p-at-p ps "module")
                  (my/nav-java--p-at-p ps "open"))
              (my/nav-java--p-skip-until-delim ps '("{" ";"))
              (when (my/nav-java--p-at-p ps "{")
                (my/nav-java--p-skip-balanced ps "{" ?\{ ?\}))
              (when (my/nav-java--p-at-p ps ";")
                (my/nav-java--p-advance ps)))
             (t
              ;; Recovery: guarantee forward progress
              (when (and (not (my/nav-java--p-eof-p ps))
                         (= before-pos (my/nav-java--tok-beg (my/nav-java--p-tok ps))))
                (my/nav-java--p-advance ps))))))
        (my/nav-java-unit-create
         :file file
         :buffer buf
         :package pkg
         :imports (nreverse imports)
         :types (nreverse top-types)
         :all-types (nreverse (car all-types-cell)))))))

(defun my/nav-java-parse-file-or-buffer (file-or-buf)
  "Parse FILE-OR-BUF into a `my/nav-java-unit'."
  (cond
   ((bufferp file-or-buf)
    (when (buffer-live-p file-or-buf)
      (with-current-buffer file-or-buf
        (my/nav-java-parse-current-buffer (buffer-file-name file-or-buf)))))
   ((and (stringp file-or-buf) (file-readable-p file-or-buf))
    (with-temp-buffer
      (insert-file-contents file-or-buf)
      (my/nav-java-parse-current-buffer file-or-buf)))))

;;; ----------------------------------------------------------------------------
;;; 5. Type Lookup (Local Workspace Index + Nested Types + Online JDK)
;;; ----------------------------------------------------------------------------

(defvar my/nav-java--backend nil
  "Registered `my/nav-backend' instance for Java.")

(defun my/nav-java--get-unit (file)
  "Return cached `my/nav-java-unit' for FILE."
  (my/nav-get-parsed-file my/nav-java--backend file))

(defun my/nav-java--find-type-in-unit (unit fqn)
  "Find `my/nav-java-type' with exact FQN inside UNIT, or nil."
  (cl-find fqn (my/nav-java-unit-all-types unit)
           :key #'my/nav-java-type-fqn :test #'string=))

(defun my/nav-java--lookup-fqn-in-workspace (idx fqn &optional origin-file)
  "Locate (TYPE-OBJ . UNIT) for FQN in local workspace index IDX."
  (when (and idx fqn (not (string-empty-p fqn)))
    ;; Try exact top-level file first, then peel off nested class suffixes:
    ;; e.g. `org.eclipse.ui.Outer.Inner' -> `org/eclipse/ui/Outer.java'.
    (let* ((parts (split-string fqn "\\." t))
           (n (length parts))
           (result nil))
      (cl-loop for k from n downto 1
               for prefix = (cl-subseq parts 0 k)
               for simple = (car (last prefix))
               for suffix = (concat "/" (string-join prefix "/") ".java")
               for candidates = (gethash simple (my/nav-java-index-by-name idx))
               when candidates do
               (let* ((matching
                       (cl-remove-if-not
                        (lambda (path)
                          (or (string-suffix-p suffix path)
                              (and (= k 1)
                                   (string= (file-name-nondirectory path)
                                            (concat simple ".java")))))
                        candidates))
                      (ranked (my/nav-java--rank-candidate-files matching origin-file)))
                 (cl-loop for file in ranked
                          for unit = (my/nav-java--get-unit file)
                          for found = (and unit (my/nav-java--find-type-in-unit unit fqn))
                          when found do
                          (setq result (cons found unit))
                          (cl-return)))
               when result return result)
      ;; Fallback: non-public secondary top-level class in the same directory as ORIGIN-FILE.
      (when (and (null result) (stringp origin-file))
        (let ((dir (file-name-directory origin-file)))
          (cl-loop for file in (gethash dir (my/nav-java-index-by-dir idx))
                   for unit = (my/nav-java--get-unit file)
                   for found = (and unit (my/nav-java--find-type-in-unit unit fqn))
                   when found do
                   (setq result (cons found unit))
                   (cl-return))))
      result)))

(defun my/nav-java-load-type (idx fqn &optional origin-file origin-unit)
  "Load (TYPE-OBJ . UNIT) for FQN from ORIGIN-UNIT, workspace IDX, or JDK online."
  (when (and fqn (not (member fqn my/nav-java--primitives)))
    (or
     ;; 1. Already in ORIGIN-UNIT (handles unsaved / current buffer types first!)
     (when origin-unit
       (when-let* ((found (my/nav-java--find-type-in-unit origin-unit fqn)))
         (cons found origin-unit)))
     ;; 2. Local workspace index (eclipse.platform, eclipse.platform.ui, etc.)
     (my/nav-java--lookup-fqn-in-workspace idx fqn origin-file)
     ;; 3. Online JDK source cache / fetcher
     (when-let* ((jdk-file (my/nav-java-fetch-jdk-source fqn))
                 (unit (my/nav-java--get-unit jdk-file))
                 (found (my/nav-java--find-type-in-unit unit fqn)))
       (cons found unit)))))

(defun my/nav-java--type-exists-p (idx fqn &optional origin-file origin-unit allow-jdk)
  "Return non-nil if FQN exists in ORIGIN-UNIT, workspace IDX, or JDK.
JDK lookup is performed only when ALLOW-JDK is non-nil."
  (when (and (stringp fqn) (not (string-empty-p fqn)))
    (or (and origin-unit (my/nav-java--find-type-in-unit origin-unit fqn))
        (my/nav-java--lookup-fqn-in-workspace idx fqn origin-file)
        (and allow-jdk (my/nav-java-fetch-jdk-source fqn)))))

(defun my/nav-java-resolve-type-name (idx raw-name unit enclosing-types &optional tparam-env)
  "Resolve RAW-NAME written inside UNIT / ENCLOSING-TYPES via IDX.
Returns a `my/nav-java-rtype' (if substituted from TPARAM-ENV) or canonical FQN."
  (when (and raw-name (not (string-empty-p raw-name)))
    (cond
     ;; Primitives and void
     ((member raw-name my/nav-java--primitives) raw-name)
     ;; Wildcard
     ((string= raw-name "?") "java.lang.Object")
     ;; Type parameter substitution from active env (e.g. `E' -> `IEditorPart')
     ((and tparam-env (cdr (assoc raw-name tparam-env)))
      (cdr (assoc raw-name tparam-env)))
     ;; Type parameter declared on an enclosing type (resolve to its upper bound)
     ((cl-loop for et in enclosing-types
               for tp = (cl-find raw-name (my/nav-java-type-type-params et)
                                 :key #'my/nav-java-tparam-name :test #'string=)
               when tp return
               (if-let* ((first-bound (car (my/nav-java-tparam-bounds tp))))
                   (my/nav-java-resolve-typeref idx first-bound unit enclosing-types tparam-env)
                 "java.lang.Object")))
     ;; Qualified name (contains `.')
     ((string-match-p "\\." raw-name)
      (let* ((parts (split-string raw-name "\\." t))
             (head (car parts))
             (tail (string-join (cdr parts) "."))
             (origin-file (my/nav-java-unit-file unit)))
        (cond
         ;; Already a full FQN?
         ((my/nav-java--type-exists-p idx raw-name origin-file unit
                                      (my/nav-java-jdk-module-for-package
                                       (car (my/nav-java--split-fqn-for-jdk raw-name))))
          raw-name)
         ;; Relative to an imported/local/enclosing outer type: e.g. `Map.Entry'
         (t
          (let ((resolved-head (my/nav-java-resolve-type-name
                                idx head unit enclosing-types tparam-env)))
            (if (and (stringp resolved-head) (not (string= resolved-head head)))
                (concat resolved-head "." tail)
              raw-name))))))
     ;; Simple name (no `.')
     (t
      (let ((origin-file (my/nav-java-unit-file unit))
            (pkg (my/nav-java-unit-package unit)))
        (or
         ;; 1. Nested type inside enclosing types (or their supertypes)
         (cl-loop for et in enclosing-types
                  for cand = (concat (my/nav-java-type-fqn et) "." raw-name)
                  when (my/nav-java--find-type-in-unit unit cand)
                  return cand)
         ;; 2. Enclosing type itself
         (cl-loop for et in enclosing-types
                  when (string= (my/nav-java-type-name et) raw-name)
                  return (my/nav-java-type-fqn et))
         ;; 3. Another top-level type in the same file
         (cl-loop for tp in (my/nav-java-unit-types unit)
                  when (string= (my/nav-java-type-name tp) raw-name)
                  return (my/nav-java-type-fqn tp))
         ;; 4. Explicit non-static imports: `import a.b.Foo;'
         (cl-loop for imp in (my/nav-java-unit-imports unit)
                  when (and (not (my/nav-java-import-wildcard imp))
                            (not (my/nav-java-import-static imp))
                            (string-suffix-p (concat "." raw-name)
                                             (my/nav-java-import-fqn imp)))
                  return (my/nav-java-import-fqn imp))
         ;; 5. Explicit static type import: `import static a.b.Outer.Inner;'
         (cl-loop for imp in (my/nav-java-unit-imports unit)
                  when (and (not (my/nav-java-import-wildcard imp))
                            (my/nav-java-import-static imp)
                            (string-suffix-p (concat "." raw-name)
                                             (my/nav-java-import-fqn imp)))
                  return (my/nav-java-import-fqn imp))
         ;; 6. Same package in workspace (or JDK if current file is JDK)
         (when (and pkg (not (string-empty-p pkg)))
           (let ((cand (concat pkg "." raw-name)))
             (when (my/nav-java--type-exists-p
                    idx cand origin-file unit
                    (and (my/nav-java-jdk-module-for-package pkg) t))
               cand)))
         ;; 7. Wildcard imports: `import a.b.*;'
         (cl-loop for imp in (my/nav-java-unit-imports unit)
                  when (and (my/nav-java-import-wildcard imp)
                            (not (my/nav-java-import-static imp)))
                  for cand = (concat (my/nav-java-import-fqn imp) "." raw-name)
                  when (my/nav-java--type-exists-p
                        idx cand origin-file unit
                        (and (my/nav-java-jdk-module-for-package
                              (my/nav-java-import-fqn imp))
                             t))
                  return cand)
         ;; 8. Implicit `java.lang.*' (guarded by known java.lang class set)
         (when (gethash raw-name my/nav-java--java-lang-classes)
           (concat "java.lang." raw-name))
         ;; 9. Nested type inherited from superclass / interface of enclosing type
         (cl-loop for et in enclosing-types
                  for found = (my/nav-java--find-inherited-nested-type idx et unit raw-name)
                  when found return found)
         ;; 10. Default package fallback
         (when (or (null pkg) (string-empty-p pkg))
           (when (my/nav-java--lookup-fqn-in-workspace idx raw-name origin-file)
             raw-name))))))))

(defun my/nav-java--find-inherited-nested-type (idx type-obj unit simple-name)
  "Search supertypes of TYPE-OBJ for a nested type named SIMPLE-NAME."
  (let ((visited (make-hash-table :test 'equal))
        (queue (list (cons type-obj unit)))
        (found nil))
    (puthash (my/nav-java-type-fqn type-obj) t visited)
    (while (and queue (not found))
      (let* ((item (pop queue))
             (cur-t (car item))
             (cur-u (cdr item)))
        (dolist (sup-ref (append (my/nav-java-type-extends cur-t)
                                 (my/nav-java-type-implements cur-t)))
          (let ((sup-fqn (my/nav-java-resolve-type-name
                          idx (my/nav-java-typeref-name sup-ref) cur-u (list cur-t))))
            (when (and (stringp sup-fqn) (not (gethash sup-fqn visited)))
              (puthash sup-fqn t visited)
              (when-let* ((loaded (my/nav-java-load-type
                                   idx sup-fqn (my/nav-java-unit-file cur-u) cur-u)))
                (let* ((st (car loaded))
                       (su (cdr loaded))
                       (cand (concat (my/nav-java-type-fqn st) "." simple-name)))
                  (if (my/nav-java--find-type-in-unit su cand)
                      (setq found cand)
                    (setq queue (append queue (list loaded)))))))))))
    found))

(defun my/nav-java-resolve-typeref (idx typeref unit enclosing-types &optional tparam-env)
  "Resolve AST `my/nav-java-typeref' TYPEREF into a `my/nav-java-rtype'."
  (when typeref
    (let* ((raw (my/nav-java-typeref-name typeref))
           (dims (my/nav-java-typeref-array-dims typeref))
           (wbound (my/nav-java-typeref-wildcard-bound typeref)))
      (cond
       ;; Wildcard `? extends Foo' / `? super Bar' / `?'
       ((string= raw "?")
        (if (and wbound (eq (car wbound) 'extends) (cdr wbound))
            (my/nav-java-resolve-typeref idx (cdr wbound) unit enclosing-types tparam-env)
          (my/nav-java-rtype-create :fqn "java.lang.Object" :array-dims dims)))
       (t
        (let ((base (my/nav-java-resolve-type-name
                     idx raw unit enclosing-types tparam-env)))
          (cond
           ((my/nav-java-rtype-p base)
            (my/nav-java-rtype-create
             :fqn (my/nav-java-rtype-fqn base)
             :type-args (my/nav-java-rtype-type-args base)
             :array-dims (+ dims (or (my/nav-java-rtype-array-dims base) 0))
             :is-type-ref nil))
           ((stringp base)
            (let ((resolved-args
                   (mapcar (lambda (a)
                             (or (my/nav-java-resolve-typeref
                                  idx a unit enclosing-types tparam-env)
                                 (my/nav-java-rtype-create :fqn "java.lang.Object")))
                           (my/nav-java-typeref-args typeref))))
              (my/nav-java-rtype-create
               :fqn base :type-args resolved-args :array-dims dims)))
           (t
            (my/nav-java-rtype-create :fqn raw :array-dims dims)))))))))

;;; ----------------------------------------------------------------------------
;;; 6. Inheritance Hierarchy & Generic Type-Parameter Substitution
;;; ----------------------------------------------------------------------------

(defun my/nav-java--build-tparam-env (type-obj type-args)
  "Map TYPE-OBJ's type parameter names to resolved `my/nav-java-rtype' TYPE-ARGS."
  (let ((params (my/nav-java-type-type-params type-obj))
        (env '())
        (i 0))
    (dolist (tp params)
      (let ((arg (nth i type-args)))
        (when arg
          (push (cons (my/nav-java-tparam-name tp) arg) env)))
      (setq i (1+ i)))
    (nreverse env)))

(defun my/nav-java--enclosing-stack-for-type (type-obj unit)
  "Return enclosing type stack (innermost first) for TYPE-OBJ inside UNIT."
  (let ((stack (list type-obj))
        (enc-fqn (my/nav-java-type-enclosing-fqn type-obj)))
    (while enc-fqn
      (let ((parent (my/nav-java--find-type-in-unit unit enc-fqn)))
        (if parent
            (progn
              (push parent stack)
              (setq enc-fqn (my/nav-java-type-enclosing-fqn parent)))
          (setq enc-fqn nil))))
    (nreverse stack)))

(defun my/nav-java--hierarchy-walk (idx rtype visit-fn &optional origin-file origin-unit)
  "Walk RTYPE and its supertypes lazily in BFS order, calling VISIT-FN.
VISIT-FN receives (TYPE-OBJ UNIT TPARAM-ENV DEPTH).  If VISIT-FN returns
non-nil, stop walking immediately (avoiding unnecessary file parses or JDK
network downloads)."
  (when (and rtype (my/nav-java-rtype-fqn rtype))
    (let* ((start-fqn (if (> (or (my/nav-java-rtype-array-dims rtype) 0) 0)
                          "java.lang.Object"
                        (my/nav-java-rtype-fqn rtype)))
           (visited (make-hash-table :test 'equal))
           (queue (list (list start-fqn (my/nav-java-rtype-type-args rtype) 0)))
           (saw-object nil)
           (stop nil))
      (while (and queue (not stop))
        (let* ((item (pop queue))
               (fqn (nth 0 item))
               (targs (nth 1 item))
               (depth (nth 2 item)))
          (when (and (stringp fqn) (not (gethash fqn visited)))
            (puthash fqn t visited)
            (when (string= fqn "java.lang.Object")
              (setq saw-object t))
            (when-let* ((loaded (my/nav-java-load-type idx fqn origin-file origin-unit)))
              (let* ((t-obj (car loaded))
                     (u-obj (cdr loaded))
                     (env (my/nav-java--build-tparam-env t-obj targs))
                     (enc-stack (my/nav-java--enclosing-stack-for-type t-obj u-obj)))
                (if (funcall visit-fn t-obj u-obj env depth)
                    (setq stop t)
                  (dolist (sup-ref (append (my/nav-java-type-extends t-obj)
                                           (my/nav-java-type-implements t-obj)))
                    (let ((sup-rt (my/nav-java-resolve-typeref
                                   idx sup-ref u-obj enc-stack env)))
                      (when (and sup-rt (my/nav-java-rtype-fqn sup-rt)
                                 (not (gethash (my/nav-java-rtype-fqn sup-rt) visited)))
                        (setq queue
                              (append queue
                                      (list (list (my/nav-java-rtype-fqn sup-rt)
                                                  (my/nav-java-rtype-type-args sup-rt)
                                                  (1+ depth))))))))
                  (when (eq (my/nav-java-type-kind t-obj) 'enum)
                    (unless (gethash "java.lang.Enum" visited)
                      (setq queue
                            (append queue
                                    (list (list "java.lang.Enum"
                                                (list (my/nav-java-rtype-create :fqn fqn))
                                                (1+ depth)))))))
                  (when (eq (my/nav-java-type-kind t-obj) 'record)
                    (unless (gethash "java.lang.Record" visited)
                      (setq queue
                            (append queue
                                    (list (list "java.lang.Record" nil (1+ depth))))))))))))
        (when (and (not stop) (null queue) (not saw-object)
                   (not (member start-fqn my/nav-java--primitives)))
          (setq saw-object t)
          (setq queue (list (list "java.lang.Object" nil 99))))))))

(defun my/nav-java-hierarchy (idx rtype &optional origin-file origin-unit)
  "Return BFS list of (TYPE-OBJ UNIT TPARAM-ENV) for RTYPE and all supertypes."
  (let ((result '()))
    (my/nav-java--hierarchy-walk
     idx rtype
     (lambda (t-obj u-obj env _depth)
       (push (list t-obj u-obj env) result)
       nil)
     origin-file origin-unit)
    (nreverse result)))

;;; ----------------------------------------------------------------------------
;;; 7. Method Overload Scoring & Method-Level Generic Inference
;;; ----------------------------------------------------------------------------

(defun my/nav-java--type-compat-score (arg-rt param-rt)
  "Score compatibility between argument type ARG-RT and parameter type PARAM-RT."
  (cond
   ((or (null arg-rt) (null param-rt)) 1)
   (t
    (let ((af (my/nav-java-rtype-fqn arg-rt))
          (pf (my/nav-java-rtype-fqn param-rt))
          (ad (or (my/nav-java-rtype-array-dims arg-rt) 0))
          (pd (or (my/nav-java-rtype-array-dims param-rt) 0)))
      (cond
       ((string= af "null") (if (and (= pd 0) (member pf my/nav-java--primitives)) -5 3))
       ((and (string= af pf) (= ad pd)) 10)
       ;; Boxed <-> primitive match
       ((and (= ad 0) (= pd 0)
             (or (equal (cdr (assoc af my/nav-java--boxed-map)) pf)
                 (equal (cdr (assoc pf my/nav-java--boxed-map)) af)))
        8)
       ;; Numeric primitive widening
       ((and (= ad 0) (= pd 0)
             (member af '("byte" "short" "char" "int" "long" "float"))
             (member pf '("short" "int" "long" "float" "double")))
        6)
       ;; Object accepts anything
       ((and (string= pf "java.lang.Object") (= pd 0)) 2)
       (t 0))))))

(defun my/nav-java--infer-method-tparams (idx method decl-unit decl-enc decl-env arg-rtypes explicit-targs)
  "Infer method-level type parameter bindings for METHOD.
Handles explicit `.<T>foo()', direct param matches `T', and `Class<T>' patterns
such as `context.get(Service.class)' or `adaptable.getAdapter(IResource.class)'."
  (let ((mtparams (my/nav-java-type-params-names (my/nav-java-method-type-params method)))
        (env (copy-alist decl-env)))
    (when mtparams
      ;; 1. Explicit type arguments `obj.<Foo>bar(...)'
      (cl-loop for tp in mtparams
               for i from 0
               for targ = (nth i explicit-targs)
               when targ do (push (cons tp targ) env))
      ;; 2. Infer from argument types vs parameter types
      (cl-loop for param in (my/nav-java-method-params method)
               for arg-rt in arg-rtypes
               when arg-rt do
               (let* ((ptref (my/nav-java-param-type param))
                      (pname (and ptref (my/nav-java-typeref-name ptref))))
                 (cond
                  ;; Direct parameter of type `T' (e.g. `Optional.of(T value)')
                  ((and (member pname mtparams) (not (assoc pname env)))
                   (push (cons pname arg-rt) env))
                  ;; Parameter of type `Class<T>', `Supplier<T>', `Function<A, R>', etc.
                  ((and ptref (my/nav-java-typeref-args ptref)
                        (my/nav-java-rtype-type-args arg-rt))
                   (if (string= (my/nav-java-rtype-fqn arg-rt) "<lambda>")
                       ;; Lambda return type binds the last type arg of functional interface
                       ;; (e.g. `R' in `Function<? super T, ? extends R>' or `Supplier<R>',
                       ;; and unwraps 1 level for `flatMap': `Stream<? extends R>').
                       (let* ((ret-rt (car (my/nav-java-rtype-type-args arg-rt)))
                              (last-pt (car (last (my/nav-java-typeref-args ptref))))
                              (wb (and last-pt (my/nav-java-typeref-wildcard-bound last-pt)))
                              (unwrapped (if (and wb (cdr wb)) (cdr wb) last-pt))
                              (uname (and unwrapped (my/nav-java-typeref-name unwrapped))))
                         (cond
                          ((and uname (member uname mtparams) (not (assoc uname env)))
                           (push (cons uname ret-rt) env))
                          ((and unwrapped (my/nav-java-typeref-args unwrapped)
                                (my/nav-java-rtype-type-args ret-rt))
                           (let* ((inner-pt (car (my/nav-java-typeref-args unwrapped)))
                                  (iwb (and inner-pt (my/nav-java-typeref-wildcard-bound inner-pt)))
                                  (iu (if (and iwb (cdr iwb)) (cdr iwb) inner-pt))
                                  (iname (and iu (my/nav-java-typeref-name iu))))
                             (when (and iname (member iname mtparams) (not (assoc iname env)))
                               (push (cons iname (car (my/nav-java-rtype-type-args ret-rt))) env))))))
                     (cl-loop for pt-arg in (my/nav-java-typeref-args ptref)
                              for at-arg in (my/nav-java-rtype-type-args arg-rt)
                              for pt-arg-name = (my/nav-java-typeref-name pt-arg)
                              when (and (member pt-arg-name mtparams)
                                        (not (assoc pt-arg-name env)))
                              do (push (cons pt-arg-name at-arg) env))
                     ;; Also unwrap wildcard `? extends T' / `? super T'
                     (cl-loop for pt-arg in (my/nav-java-typeref-args ptref)
                              for at-arg in (my/nav-java-rtype-type-args arg-rt)
                              for wb = (my/nav-java-typeref-wildcard-bound pt-arg)
                              for inner = (and wb (cdr wb))
                              for inner-name = (and inner (my/nav-java-typeref-name inner))
                              when (and inner-name (member inner-name mtparams)
                                        (not (assoc inner-name env)))
                              do (push (cons inner-name at-arg) env))))))))
    ;; Suppress unused warning while preserving signature extensibility
    (ignore idx decl-unit decl-enc)
    env))

(defun my/nav-java-type-params-names (tparams)
  "Return list of parameter name strings from TPARAMS."
  (mapcar #'my/nav-java-tparam-name tparams))

(defun my/nav-java-find-methods (idx receiver-rt method-name arg-count arg-rtypes
                                     &optional origin-file origin-unit is-ctor)
  "Find matching methods named METHOD-NAME on RECEIVER-RT lazily up the hierarchy.
Returns list of (SCORE METHOD TYPE-OBJ UNIT TPARAM-ENV) sorted best-first."
  (let ((candidates '())
        (best-exact-score nil))
    (my/nav-java--hierarchy-walk
     idx receiver-rt
     (lambda (t-obj u-obj env depth)
       (let ((enc-stack (my/nav-java--enclosing-stack-for-type t-obj u-obj))
             (found-exact-here nil))
         (when (or (not is-ctor) (= depth 0))
           (dolist (m (my/nav-java-type-methods t-obj))
             (when (and (eq (not (null (my/nav-java-method-is-constructor m)))
                            (not (null is-ctor)))
                        (string= (my/nav-java-method-name m) method-name))
               (let* ((params (my/nav-java-method-params m))
                      (pcount (length params))
                      (has-varargs (and params
                                        (my/nav-java-param-varargs (car (last params)))))
                      (score 0)
                      (any-mismatch nil))
                 (cond
                  ((null arg-count)
                   (setq score 50))
                  ((and (= arg-count pcount) (not has-varargs))
                   (setq score 100))
                  ((and has-varargs (>= arg-count (1- pcount)))
                   (setq score 80))
                  (t
                   (setq score (- 20 (* 10 (abs (- arg-count pcount)))))))
                 (when (and arg-count arg-rtypes (> score 30))
                   (cl-loop for i from 0 below (min (length arg-rtypes) pcount)
                            for arg-rt = (nth i arg-rtypes)
                            for param = (nth i params)
                            for param-rt = (my/nav-java-resolve-typeref
                                            idx (my/nav-java-param-type param)
                                            u-obj enc-stack env)
                            for cs = (my/nav-java--type-compat-score arg-rt param-rt)
                            do (setq score (+ score cs))
                            when (<= cs 0) do (setq any-mismatch t)))
                 (setq score (- score (* depth 2)))
                 (when (and (>= score (- 100 (* depth 2))) (not any-mismatch))
                   (setq found-exact-here t)
                   (when (or (null best-exact-score) (> score best-exact-score))
                     (setq best-exact-score score)))
                 (push (list score m t-obj u-obj env) candidates)))))
         ;; Stop walking as soon as constructors are checked or a strong exact
         ;; match is found directly on the target type / closer ancestor.
         (or is-ctor found-exact-here)))
     origin-file origin-unit)
    (sort candidates (lambda (a b) (> (car a) (car b))))))

(defun my/nav-java-find-field (idx receiver-rt field-name &optional origin-file origin-unit)
  "Find field FIELD-NAME on RECEIVER-RT or its supertypes lazily.
Returns (FIELD TYPE-OBJ UNIT TPARAM-ENV) or nil."
  (let ((found nil))
    (my/nav-java--hierarchy-walk
     idx receiver-rt
     (lambda (t-obj u-obj env _depth)
       (when-let* ((field (cl-find field-name (my/nav-java-type-fields t-obj)
                                   :key #'my/nav-java-field-name :test #'string=)))
         (setq found (list field t-obj u-obj env))
         t))
     origin-file origin-unit)
    found))

;;; ----------------------------------------------------------------------------
;;; 8. Local Scope Extraction & Expression Chain Parser (at Point)
;;; ----------------------------------------------------------------------------

(defun my/nav-java--find-enclosing-types (unit pos)
  "Return list of `my/nav-java-type' containing POS, innermost first."
  (let ((matches '()))
    (dolist (t-obj (my/nav-java-unit-all-types unit))
      (let ((beg (my/nav-java-type-beg t-obj))
            (end (my/nav-java-type-end t-obj)))
        (when (and beg end (<= beg pos) (<= pos end))
          (push t-obj matches))))
    ;; Sort innermost (largest beg / smallest span) first
    (sort matches (lambda (a b)
                    (< (- (my/nav-java-type-end a) (my/nav-java-type-beg a))
                       (- (my/nav-java-type-end b) (my/nav-java-type-beg b)))))))

(defun my/nav-java--find-enclosing-method (type-obj pos)
  "Return `my/nav-java-method' in TYPE-OBJ whose body contains POS, or nil."
  (when type-obj
    (cl-find-if
     (lambda (m)
       (let ((bb (my/nav-java-method-body-beg m))
             (be (my/nav-java-method-body-end m)))
         (and bb be (<= bb pos) (<= pos be))))
     (my/nav-java-type-methods type-obj))))

(defun my/nav-java--find-enclosing-body-span (type-obj pos)
  "Return (BEG . END) of method, initializer, or field init containing POS."
  (when type-obj
    (or
     (when-let* ((m (my/nav-java--find-enclosing-method type-obj pos)))
       (cons (my/nav-java-method-body-beg m) (my/nav-java-method-body-end m)))
     (cl-find-if (lambda (sp) (and (<= (car sp) pos) (<= pos (cdr sp))))
                 (my/nav-java-type-initializers type-obj))
     (cl-loop for f in (my/nav-java-type-fields type-obj)
              for ib = (my/nav-java-field-init-beg f)
              for ie = (my/nav-java-field-init-end f)
              when (and ib ie (<= ib pos) (<= pos ie))
              return (cons ib ie)))))

;; Token-vector helper primitives for local scope & chain parsing

(defsubst my/nav-java--tv-val (tv i)
  (and (>= i 0) (< i (length tv)) (my/nav-java--tok-val (aref tv i))))

(defsubst my/nav-java--tv-type (tv i)
  (and (>= i 0) (< i (length tv)) (my/nav-java--tok-type (aref tv i))))

(defun my/nav-java--tv-match-forward (tv i open close)
  "Given TV[I] == OPEN, return index of matching CLOSE or nil."
  (let ((depth 0)
        (len (length tv))
        (j i)
        (found nil))
    (while (and (< j len) (not found))
      (let ((v (my/nav-java--tok-val (aref tv j))))
        (cond
         ((string= v open) (setq depth (1+ depth)))
         ((string= v close)
          (setq depth (1- depth))
          (when (= depth 0) (setq found j)))))
      (setq j (1+ j)))
    found))

(defun my/nav-java--tv-match-backward (tv i open close)
  "Given TV[I] == CLOSE, return index of matching OPEN or nil."
  (let ((depth 0)
        (j i)
        (found nil))
    (while (and (>= j 0) (not found))
      (let ((v (my/nav-java--tok-val (aref tv j))))
        (cond
         ((string= v close) (setq depth (1+ depth)))
         ((string= v open)
          (setq depth (1- depth))
          (when (= depth 0) (setq found j)))))
      (setq j (1- j)))
    found))

(defun my/nav-java--tv-parse-typeref-at (tv i)
  "Try parsing a Java typeref starting at index I in token vector TV.
Returns (TYPEREF . NEXT-INDEX) or nil."
  (let ((len (length tv)))
    ;; Skip leading annotations
    (while (and (< i len) (equal (my/nav-java--tv-val tv i) "@"))
      (setq i (1+ i))
      (while (and (< i len) (eq (my/nav-java--tv-type tv i) 'ident))
        (setq i (1+ i))
        (when (and (< i len) (equal (my/nav-java--tv-val tv i) "."))
          (setq i (1+ i))))
      (when (and (< i len) (equal (my/nav-java--tv-val tv i) "("))
        (let ((c (my/nav-java--tv-match-forward tv i "(" ")")))
          (setq i (if c (1+ c) len)))))
    (when (and (< i len)
               (eq (my/nav-java--tv-type tv i) 'ident)
               (not (gethash (my/nav-java--tv-val tv i) my/nav-java--control-keywords)))
      (let* ((start-tok (aref tv i))
             (parts (list (my/nav-java--tok-val start-tok)))
             (pos (my/nav-java--tok-beg start-tok))
             (args nil)
             (dims 0))
        (setq i (1+ i))
        ;; Optional generic args `<...>'
        (when (and (< i len) (equal (my/nav-java--tv-val tv i) "<"))
          (let ((parsed-args (my/nav-java--tv-parse-type-args tv i)))
            (when parsed-args
              (setq args (car parsed-args)
                    i (cdr parsed-args)))))
        ;; Qualified `.Inner<...>'
        (while (and (< (1+ i) len)
                    (equal (my/nav-java--tv-val tv i) ".")
                    (eq (my/nav-java--tv-type tv (1+ i)) 'ident))
          (setq i (1+ i))
          (push (my/nav-java--tv-val tv i) parts)
          (setq pos (my/nav-java--tok-beg (aref tv i)))
          (setq i (1+ i))
          (when (and (< i len) (equal (my/nav-java--tv-val tv i) "<"))
            (let ((parsed-args (my/nav-java--tv-parse-type-args tv i)))
              (when parsed-args
                (setq args (car parsed-args)
                      i (cdr parsed-args))))))
        ;; Array dims `[]'
        (while (and (< (1+ i) len)
                    (equal (my/nav-java--tv-val tv i) "[")
                    (equal (my/nav-java--tv-val tv (1+ i)) "]"))
          (setq dims (1+ dims)
                i (+ i 2)))
        (cons (my/nav-java-typeref-create
               :name (string-join (nreverse parts) ".")
               :args args :array-dims dims :pos pos)
              i)))))

(defun my/nav-java--tv-parse-type-args (tv i)
  "Parse `<Arg1, Arg2>' at index I in TV. Returns (ARGS . NEXT-INDEX) or nil."
  (let ((len (length tv))
        (args '())
        (ok t))
    (when (and (< i len) (equal (my/nav-java--tv-val tv i) "<"))
      (setq i (1+ i))
      ;; Diamond operator `<>'
      (if (and (< i len) (equal (my/nav-java--tv-val tv i) ">"))
          (cons nil (1+ i))
        (while (and ok (< i len) (not (equal (my/nav-java--tv-val tv i) ">")))
          (cond
           ((equal (my/nav-java--tv-val tv i) "?")
            (let ((qpos (my/nav-java--tok-beg (aref tv i)))
                  (bound nil))
              (setq i (1+ i))
              (when (and (< i len)
                         (member (my/nav-java--tv-val tv i) '("extends" "super")))
                (let* ((bk (intern (my/nav-java--tv-val tv i)))
                       (bt (my/nav-java--tv-parse-typeref-at tv (1+ i))))
                  (if bt
                      (setq bound (cons bk (car bt)) i (cdr bt))
                    (setq ok nil))))
              (push (my/nav-java-typeref-create
                     :name "?" :wildcard-bound bound :pos qpos)
                    args)))
           (t
            (let ((tr (my/nav-java--tv-parse-typeref-at tv i)))
              (if tr
                  (progn (push (car tr) args) (setq i (cdr tr)))
                (setq ok nil)))))
          (when ok
            (cond
             ((and (< i len) (equal (my/nav-java--tv-val tv i) ","))
              (setq i (1+ i)))
             ((and (< i len) (equal (my/nav-java--tv-val tv i) ">"))
              nil)
             (t (setq ok nil)))))
        (when (and ok (< i len) (equal (my/nav-java--tv-val tv i) ">"))
          (cons (nreverse args) (1+ i)))))))

(defun my/nav-java--extract-locals-from-tokens (tv target-pos)
  "Extract `my/nav-java-local' bindings visible at TARGET-POS from token vector TV.
Respects lexical `{ ... }' block nesting so sibling blocks do not leak."
  (let ((scopes (list nil)) ; stack of alists; car = innermost scope
        (len (length tv))
        (i 0))
    (cl-labels
        ((add-local (loc)
           (push loc (car scopes)))
         (skip-stmt-expr (idx)
           "Return index of `,', `;', or `)' at depth 0 starting at IDX."
           (let ((d 0) (j idx))
             (while (and (< j len)
                         (or (> d 0)
                             (not (member (my/nav-java--tv-val tv j) '("," ";" ")" ":")))))
               (let ((v (my/nav-java--tv-val tv j)))
                 (cond
                  ((member v '("(" "{" "[")) (setq d (1+ d)))
                  ((member v '(")" "}" "]")) (setq d (max 0 (1- d))))))
               (setq j (1+ j)))
             j))
         (try-parse-decl-at (idx allow-foreach)
           "Try parsing a local variable declaration at IDX. Return next index or nil."
           (let ((j idx))
             ;; Skip `final' / annotations
             (while (and (< j len)
                         (or (equal (my/nav-java--tv-val tv j) "final")
                             (equal (my/nav-java--tv-val tv j) "@")))
               (if (equal (my/nav-java--tv-val tv j) "final")
                   (setq j (1+ j))
                 (setq j (1+ j))
                 (while (and (< j len) (eq (my/nav-java--tv-type tv j) 'ident))
                   (setq j (1+ j))
                   (when (and (< j len) (equal (my/nav-java--tv-val tv j) "."))
                     (setq j (1+ j))))
                 (when (and (< j len) (equal (my/nav-java--tv-val tv j) "("))
                   (let ((c (my/nav-java--tv-match-forward tv j "(" ")")))
                     (setq j (if c (1+ c) len))))))
             (when-let* ((tr-pair (my/nav-java--tv-parse-typeref-at tv j)))
               (let* ((base-tr (car tr-pair))
                      (k (cdr tr-pair))
                      (is-var (string= (my/nav-java-typeref-name base-tr) "var")))
                 (when (and (< k len)
                            (eq (my/nav-java--tv-type tv k) 'ident)
                            (not (gethash (my/nav-java--tv-val tv k)
                                          my/nav-java--control-keywords)))
                   (let* ((vtok (aref tv k))
                          (vname (my/nav-java--tok-val vtok))
                          (vpos (my/nav-java--tok-beg vtok))
                          (after (1+ k)))
                     ;; C-style array dims `int x[]'
                     (let ((tr (copy-my/nav-java-typeref base-tr)))
                       (while (and (< (1+ after) len)
                                   (equal (my/nav-java--tv-val tv after) "[")
                                   (equal (my/nav-java--tv-val tv (1+ after)) "]"))
                         (cl-incf (my/nav-java-typeref-array-dims tr))
                         (setq after (+ after 2)))
                       (let ((next-v (my/nav-java--tv-val tv after)))
                         (cond
                          ;; Enhanced for: `for (Type x : iterable)'
                          ((and allow-foreach (equal next-v ":"))
                           (let* ((iter-start (1+ after))
                                  (iter-end (skip-stmt-expr iter-start)))
                             (add-local
                              (my/nav-java-local-create
                               :name vname
                               :typeref (unless is-var tr)
                               :foreach-tokens (when is-var
                                                 (cl-subseq tv iter-start iter-end))
                               :pos vpos))
                             iter-end))
                          ;; Normal declaration: `Type x = expr, y = expr;'
                          ((member next-v '("=" ";" "," ")"))
                           (let ((cur-name vname)
                                 (cur-pos vpos)
                                 (cur-tr tr)
                                 (cur-after after)
                                 (more t))
                             (while more
                               (let ((init-slice nil))
                                 (when (equal (my/nav-java--tv-val tv cur-after) "=")
                                   (let* ((ib (1+ cur-after))
                                          (ie (skip-stmt-expr ib)))
                                     (when is-var
                                       (setq init-slice (cl-subseq tv ib ie)))
                                     (setq cur-after ie)))
                                 (add-local
                                  (my/nav-java-local-create
                                   :name cur-name
                                   :typeref (unless is-var cur-tr)
                                   :init-tokens init-slice
                                   :pos cur-pos)))
                               (if (and (equal (my/nav-java--tv-val tv cur-after) ",")
                                        (< (1+ cur-after) len)
                                        (eq (my/nav-java--tv-type tv (1+ cur-after)) 'ident))
                                   (let ((nt (aref tv (1+ cur-after))))
                                     (setq cur-name (my/nav-java--tok-val nt)
                                           cur-pos (my/nav-java--tok-beg nt)
                                           cur-tr (copy-my/nav-java-typeref base-tr)
                                           cur-after (+ cur-after 2))
                                     (while (and (< (1+ cur-after) len)
                                                 (equal (my/nav-java--tv-val tv cur-after) "[")
                                                 (equal (my/nav-java--tv-val tv (1+ cur-after)) "]"))
                                       (cl-incf (my/nav-java-typeref-array-dims cur-tr))
                                       (setq cur-after (+ cur-after 2))))
                                 (setq more nil)))
                             cur-after))))))))))))
      ;; Walk tokens up to TARGET-POS
      (let ((at-stmt-start t))
        (while (and (< i len)
                    (<= (my/nav-java--tok-beg (aref tv i)) target-pos))
          (let ((val (my/nav-java--tv-val tv i)))
            (cond
             ;; Block open: push lexical scope; skip entire block if it closes before TARGET-POS!
             ((string= val "{")
              (let ((close-idx (my/nav-java--tv-match-forward tv i "{" "}")))
                (if (and close-idx
                         (< (my/nav-java--tok-end (aref tv close-idx)) target-pos))
                    (setq i (1+ close-idx) at-stmt-start t)
                  (push nil scopes)
                  (setq i (1+ i) at-stmt-start t))))
             ((string= val "}")
              (when (> (length scopes) 1) (pop scopes))
              (setq i (1+ i) at-stmt-start t))
             ((string= val ";")
              (setq i (1+ i) at-stmt-start t))
             ;; `for (...)' or `try (...)' — only enter if body covers TARGET-POS
             ((and (member val '("for" "try"))
                   (< (1+ i) len)
                   (equal (my/nav-java--tv-val tv (1+ i)) "("))
              (let ((close-p (my/nav-java--tv-match-forward tv (1+ i) "(" ")")))
                (when close-p
                  (let ((next-tok-idx (1+ close-p))
                        (relevant t))
                    ;; Check if the following `{ ... }' block ends before TARGET-POS
                    (when (and (< next-tok-idx len)
                               (equal (my/nav-java--tv-val tv next-tok-idx) "{"))
                      (let ((close-b (my/nav-java--tv-match-forward tv next-tok-idx "{" "}")))
                        (when (and close-b
                                   (< (my/nav-java--tok-end (aref tv close-b)) target-pos))
                          (setq relevant nil
                                i (1+ close-b)
                                at-stmt-start t))))
                    (when relevant
                      (let ((p (+ i 2)))
                        (while (< p close-p)
                          (let ((next-p (try-parse-decl-at p (string= val "for"))))
                            (setq p (if next-p (1+ next-p) (1+ p))))))
                      (setq i (1+ close-p) at-stmt-start t))))))
             ;; `catch (ExA | ExB e)'
             ((and (string= val "catch")
                   (< (1+ i) len)
                   (equal (my/nav-java--tv-val tv (1+ i)) "("))
              (let ((close-p (my/nav-java--tv-match-forward tv (1+ i) "(" ")")))
                (when close-p
                  (let ((next-tok-idx (1+ close-p))
                        (relevant t))
                    (when (and (< next-tok-idx len)
                               (equal (my/nav-java--tv-val tv next-tok-idx) "{"))
                      (let ((close-b (my/nav-java--tv-match-forward tv next-tok-idx "{" "}")))
                        (when (and close-b
                                   (< (my/nav-java--tok-end (aref tv close-b)) target-pos))
                          (setq relevant nil
                                i (1+ close-b)
                                at-stmt-start t))))
                    (when relevant
                      (let* ((tr-pair (my/nav-java--tv-parse-typeref-at tv (+ i 2)))
                             (name-idx (1- close-p)))
                        (when (and tr-pair
                                   (> name-idx (+ i 1))
                                   (eq (my/nav-java--tv-type tv name-idx) 'ident))
                          (add-local (my/nav-java-local-create
                                      :name (my/nav-java--tv-val tv name-idx)
                                      :typeref (car tr-pair)
                                      :pos (my/nav-java--tok-beg (aref tv name-idx))))))
                      (setq i (1+ close-p) at-stmt-start t))))))
             ;; `instanceof Type varName' pattern variable (Java 16+)
             ((string= val "instanceof")
              (let ((tr-pair (my/nav-java--tv-parse-typeref-at tv (1+ i))))
                (if (and tr-pair
                         (< (cdr tr-pair) len)
                         (eq (my/nav-java--tv-type tv (cdr tr-pair)) 'ident)
                         (not (gethash (my/nav-java--tv-val tv (cdr tr-pair))
                                       my/nav-java--control-keywords)))
                    (let ((vtok (aref tv (cdr tr-pair))))
                      (add-local (my/nav-java-local-create
                                  :name (my/nav-java--tok-val vtok)
                                  :typeref (car tr-pair)
                                  :pos (my/nav-java--tok-beg vtok)))
                      (setq i (1+ (cdr tr-pair)) at-stmt-start nil))
                  (setq i (1+ i) at-stmt-start nil))))
             ;; Typed lambda parameters `(String a, int b) -> ...'
             ((and (string= val "(")
                   (when-let* ((cp (my/nav-java--tv-match-forward tv i "(" ")")))
                     (and (< (1+ cp) len)
                          (equal (my/nav-java--tv-val tv (1+ cp)) "->"))))
              (let* ((cp (my/nav-java--tv-match-forward tv i "(" ")"))
                     (p (1+ i)))
                (while (< p cp)
                  (let ((tr-pair (my/nav-java--tv-parse-typeref-at tv p)))
                    (if (and tr-pair (< (cdr tr-pair) cp)
                             (eq (my/nav-java--tv-type tv (cdr tr-pair)) 'ident))
                        (let ((vtok (aref tv (cdr tr-pair))))
                          (add-local (my/nav-java-local-create
                                      :name (my/nav-java--tok-val vtok)
                                      :typeref (car tr-pair)
                                      :pos (my/nav-java--tok-beg vtok)))
                          (setq p (1+ (cdr tr-pair))))
                      (setq p (1+ p))))
                  (when (and (< p cp) (equal (my/nav-java--tv-val tv p) ","))
                    (setq p (1+ p))))
                (setq i (+ cp 2) at-stmt-start nil)))
             ;; Statement-start local variable declaration
             (at-stmt-start
              (let ((next-i (try-parse-decl-at i nil)))
                (if next-i
                    (setq i next-i at-stmt-start nil)
                  (setq i (1+ i)
                        at-stmt-start (member val '(":" "else" "do"))))))
             (t
              (setq i (1+ i)
                    at-stmt-start (member val '(":" "else" "do"))))))))
      ;; Flatten scopes innermost-first
      (apply #'append scopes))))

;;; ----------------------------------------------------------------------------
;;; 9. Expression Chain Parsing & Evaluation
;;; ----------------------------------------------------------------------------

(defun my/nav-java--tv-split-args (tv open-paren close-paren)
  "Split argument list between OPEN-PAREN and CLOSE-PAREN in TV into slices."
  (let ((args '())
        (start (1+ open-paren))
        (depth 0)
        (j (1+ open-paren)))
    (while (< j close-paren)
      (let ((v (my/nav-java--tv-val tv j)))
        (cond
         ((member v '("(" "{" "[")) (setq depth (1+ depth)))
         ((member v '(")" "}" "]")) (setq depth (max 0 (1- depth))))
         ((and (= depth 0) (string= v ","))
          (push (cl-subseq tv start j) args)
          (setq start (1+ j)))))
      (setq j (1+ j)))
    (when (< start close-paren)
      (push (cl-subseq tv start close-paren) args))
    (nreverse args)))

(defun my/nav-java--tv-find-token-at-pos (tv pos)
  "Find index of token in TV covering POS (or immediately adjacent on left)."
  (let ((len (length tv))
        (found nil))
    (cl-loop for i from 0 below len
             for tok = (aref tv i)
             for b = (my/nav-java--tok-beg tok)
             for e = (my/nav-java--tok-end tok)
             when (and (<= b pos) (< pos e))
             do (setq found i) (cl-return))
    (unless found
      ;; Point right at the end of an identifier (e.g. `foo|()')
      (cl-loop for i from 0 below len
               for tok = (aref tv i)
               when (and (eq (my/nav-java--tok-type tok) 'ident)
                         (= (my/nav-java--tok-end tok) pos))
               do (setq found i) (cl-return)))
    found))

(defun my/nav-java--tv-parse-chain-ending-at (tv end-idx)
  "Parse the member/call chain ending at token END-IDX in TV.
Returns a list of chain step plists from root (leftmost) to target (rightmost)."
  (let ((steps '())
        (cur end-idx)
        (len (length tv))
        (done nil))
    ;; Helper: check if TV[IDX] is followed by call args `( ... )'
    (cl-labels
        ((call-args-after (idx)
           (when (and (< (1+ idx) len)
                      (equal (my/nav-java--tv-val tv (1+ idx)) "("))
             (when-let* ((cp (my/nav-java--tv-match-forward tv (1+ idx) "(" ")")))
               (list (my/nav-java--tv-split-args tv (1+ idx) cp)
                     cp))))
         (skip-explicit-type-args-before (idx)
           "If TV[IDX-1] is `>', try matching `<...>' before a generic call `. <T>foo()'.
Returns (TYPE-ARG-TYPEREFS . INDEX-BEFORE-<) or (nil . IDX)."
           (if (and (> idx 0) (equal (my/nav-java--tv-val tv (1- idx)) ">"))
               (let ((open-lt (my/nav-java--tv-match-backward tv (1- idx) "<" ">")))
                 (if (and open-lt (> open-lt 0)
                          (member (my/nav-java--tv-val tv (1- open-lt)) '("." "::")))
                     (let ((parsed (my/nav-java--tv-parse-type-args tv open-lt)))
                       (if parsed
                           (cons (car parsed) open-lt)
                         (cons nil idx)))
                   (cons nil idx)))
             (cons nil idx))))
      (while (and (not done) (>= cur 0))
        (let* ((tok (aref tv cur))
               (ttype (my/nav-java--tok-type tok))
               (tval (my/nav-java--tok-val tok))
               (tpos (my/nav-java--tok-beg tok)))
          (cond
           ;; Array indexing `[expr]'
           ((string= tval "]")
            (let ((open-b (my/nav-java--tv-match-backward tv cur "[" "]")))
              (if (and open-b (> open-b 0))
                  (progn
                    (push (list :kind 'index :pos tpos) steps)
                    (setq cur (1- open-b)))
                (setq done t))))
           ;; Closing paren `)' — could be call `foo(...)', `new Foo(...)', cast `(Type) x', or `(expr)'
           ((string= tval ")")
            (let ((open-p (my/nav-java--tv-match-backward tv cur "(" ")")))
              (if (null open-p)
                  (setq done t)
                (let ((before-p (1- open-p)))
                  (cond
                   ;; Call `name(...)' or `new Type<...>(...)'
                   ((and (>= before-p 0)
                         (or (eq (my/nav-java--tv-type tv before-p) 'ident)
                             (equal (my/nav-java--tv-val tv before-p) ">")
                             (equal (my/nav-java--tv-val tv before-p) "]")))
                    ;; Check if this is `new Type<...>(...)'
                    (let ((new-idx (my/nav-java--tv-find-new-before tv before-p)))
                      (if new-idx
                          (let ((tr-pair (my/nav-java--tv-parse-typeref-at tv (1+ new-idx))))
                            (push (list :kind 'new
                                        :typeref (car tr-pair)
                                        :args (my/nav-java--tv-split-args tv open-p cur)
                                        :pos (my/nav-java--tok-beg (aref tv new-idx)))
                                  steps)
                            (setq done t))
                        ;; Regular method call `ident(...)'
                        (if (eq (my/nav-java--tv-type tv before-p) 'ident)
                            (let* ((cname (my/nav-java--tv-val tv before-p))
                                   (cpos (my/nav-java--tok-beg (aref tv before-p)))
                                   (args (my/nav-java--tv-split-args tv open-p cur))
                                   (ta-res (skip-explicit-type-args-before before-p))
                                   (targs (car ta-res))
                                   (before-name (1- (cdr ta-res)))
                                   (prev-v (and (>= before-name 0)
                                                (my/nav-java--tv-val tv before-name))))
                              (cond
                               ((equal prev-v ".")
                                (push (list :kind 'member-call :name cname
                                            :args args :type-args targs :pos cpos)
                                      steps)
                                (setq cur (1- before-name)))
                               (t
                                (push (list :kind 'call :name cname
                                            :args args :type-args targs :pos cpos)
                                      steps)
                                (setq done t))))
                          (setq done t)))))
                   ;; Parenthesized expression `(expr)' or cast `((Type) expr)'
                   (t
                    (let ((inner (cl-subseq tv (1+ open-p) cur)))
                      (push (list :kind 'paren :tokens inner :pos (my/nav-java--tok-beg (aref tv open-p)))
                            steps)
                      (setq done t))))))))
           ;; Anonymous class `new Foo(...) { ... }' followed by `.bar()'
           ((string= tval "}")
            (let ((open-c (my/nav-java--tv-match-backward tv cur "{" "}")))
              (if (and open-c (> open-c 0)
                       (equal (my/nav-java--tv-val tv (1- open-c)) ")"))
                  (setq cur (1- open-c))
                (setq done t))))
           ;; Literals at root of chain (e.g. `"hello".toLowerCase()')
           ((eq ttype 'string)
            (push (list :kind 'literal :fqn "java.lang.String" :pos tpos) steps)
            (setq done t))
           ((eq ttype 'char)
            (push (list :kind 'literal :fqn "char" :pos tpos) steps)
            (setq done t))
           ((eq ttype 'number)
            (let ((fqn (cond
                        ((string-match-p "[dD]\\|\\." tval) "double")
                        ((string-match-p "[fF]" tval) "float")
                        ((string-match-p "[lL]" tval) "long")
                        (t "int"))))
              (push (list :kind 'literal :fqn fqn :pos tpos) steps)
              (setq done t)))
           ;; Identifier (method call, field, class name, `this', `super', `new Foo')
           ((eq ttype 'ident)
            (let* ((ta-res (skip-explicit-type-args-before cur))
                   (targs (car ta-res))
                   (before-idx (1- (cdr ta-res)))
                   (prev-v (and (>= before-idx 0) (my/nav-java--tv-val tv before-idx)))
                   (call-info (call-args-after cur)))
              (cond
               ;; `new Foo(...)' when point is directly on `Foo'
               ((equal prev-v "new")
                (let ((tr-pair (my/nav-java--tv-parse-typeref-at tv cur)))
                  (let* ((after-tr (or (cdr tr-pair) (1+ cur)))
                         (ctor-args
                          (when (and (< after-tr len)
                                     (equal (my/nav-java--tv-val tv after-tr) "("))
                            (when-let* ((cp (my/nav-java--tv-match-forward tv after-tr "(" ")")))
                              (my/nav-java--tv-split-args tv after-tr cp)))))
                    (push (list :kind 'new :typeref (car tr-pair)
                                :args ctor-args :pos tpos)
                          steps))
                  (setq done t)))
               ;; Method reference `receiver::method'
               ((equal prev-v "::")
                (push (list :kind 'method-ref :name tval :pos tpos) steps)
                (setq cur (1- before-idx)))
               ;; Member access `receiver.method(...)' or `receiver.field'
               ((equal prev-v ".")
                (if call-info
                    (push (list :kind 'member-call :name tval
                                :args (car call-info) :type-args targs :pos tpos)
                          steps)
                  (push (list :kind 'field :name tval :pos tpos) steps))
                (setq cur (1- before-idx)))
               ;; `this' / `super' / `true' / `false' / `null'
               ((string= tval "this")
                (push (list :kind 'this :pos tpos) steps)
                (setq done t))
               ((string= tval "super")
                (push (list :kind 'super :pos tpos) steps)
                (setq done t))
               ((member tval '("true" "false"))
                (push (list :kind 'literal :fqn "boolean" :pos tpos) steps)
                (setq done t))
               ((string= tval "null")
                (push (list :kind 'literal :fqn "null" :pos tpos) steps)
                (setq done t))
               ;; Unqualified call `foo(...)'
               (call-info
                (push (list :kind 'call :name tval
                            :args (car call-info) :type-args targs :pos tpos)
                      steps)
                (setq done t))
               ;; Unqualified identifier `x' / `PlatformUI'
               (t
                (push (list :kind 'ident :name tval :pos tpos) steps)
                (setq done t)))))
           (t (setq done t))))))
    steps))

(defun my/nav-java--tv-find-new-before (tv idx)
  "If TV[0..IDX] ends with `new Type<...>', return the index of `new'."
  (let ((j idx))
    ;; Skip optional generic args `<...>'
    (when (and (>= j 0) (equal (my/nav-java--tv-val tv j) ">"))
      (let ((open-lt (my/nav-java--tv-match-backward tv j "<" ">")))
        (setq j (if open-lt (1- open-lt) -1))))
    ;; Walk backward over qualified type name `a.b.C'
    (while (and (>= j 0) (eq (my/nav-java--tv-type tv j) 'ident))
      (setq j (1- j))
      (when (and (>= j 0) (equal (my/nav-java--tv-val tv j) "."))
        (setq j (1- j))))
    (when (and (>= j 0) (equal (my/nav-java--tv-val tv j) "new"))
      j)))

(defun my/nav-java--make-location (file buf pos summary &optional readonly)
  "Construct a `my/nav-location' from FILE/BUF and char POS."
  (let ((is-ro (or readonly
                   (and (stringp file)
                        (string-prefix-p
                         (file-name-as-directory (expand-file-name my/nav-cache-dir))
                         (expand-file-name file))))))
    (my/nav-location-create
     :file file
     :buffer (unless file buf)
     :pos pos
     :summary summary
     :readonly is-ro)))

(defun my/nav-java--eval-expr-slice (idx tv unit enclosing-types locals depth &optional lambda-elem-rt)
  "Infer `my/nav-java-rtype' of token slice TV with recursion guard DEPTH.
Optional LAMBDA-ELEM-RT supplies the receiver element type for untyped lambdas."
  (when (and tv (> (length tv) 0) (< depth 6))
    (let* ((len (length tv))
           (first-val (my/nav-java--tv-val tv 0))
           (arrow-idx
            (let ((d 0) (found nil))
              (cl-loop for k from 0 below len
                       for v = (my/nav-java--tv-val tv k)
                       do (cond
                           ((member v '("(" "{" "[")) (setq d (1+ d)))
                           ((member v '(")" "}" "]")) (setq d (max 0 (1- d))))
                           ((and (= d 0) (string= v "->"))
                            (setq found k) (cl-return))))
              found)))
      (cond
       ;; Lambda `x -> body' or `(Type x) -> body'
       (arrow-idx
        (let* ((extra-locals locals)
               (pidx (1- arrow-idx)))
          (when (and (>= pidx 0) (equal (my/nav-java--tv-val tv pidx) ")"))
            (setq pidx (1- pidx)))
          (when (and (>= pidx 0) (eq (my/nav-java--tv-type tv pidx) 'ident))
            (let ((pname (my/nav-java--tv-val tv pidx))
                  (ppos (my/nav-java--tok-beg (aref tv pidx))))
              (cond
               ;; Typed `(Type x) ->'
               ((and (= arrow-idx (1+ (+ pidx 1)))
                     (string= first-val "(")
                     (> pidx 1))
                (when-let* ((tr (my/nav-java--tv-parse-typeref-at tv 1)))
                  (push (my/nav-java-local-create :name pname :typeref (car tr) :pos ppos)
                        extra-locals)))
               ;; Untyped `x ->' or `(x) ->'
               (lambda-elem-rt
                (push (my/nav-java-local-create
                       :name pname :resolved-type lambda-elem-rt :pos ppos)
                      extra-locals)))))
          (let ((body-slice (when (< (1+ arrow-idx) len)
                              (cl-subseq tv (1+ arrow-idx) len))))
            (when (and body-slice (> (length body-slice) 0)
                       (not (equal (my/nav-java--tv-val body-slice 0) "{")))
              (when-let* ((body-rt (my/nav-java--eval-expr-slice
                                    idx body-slice unit enclosing-types extra-locals (1+ depth))))
                (my/nav-java-rtype-create :fqn "<lambda>" :type-args (list body-rt)))))))
       ;; Cast expression `(Type) expr'
       ((and (string= first-val "(")
             (when-let* ((cp (my/nav-java--tv-match-forward tv 0 "(" ")")))
               (and (< (1+ cp) len)
                    (let ((tr-pair (my/nav-java--tv-parse-typeref-at tv 1)))
                      (and tr-pair (= (cdr tr-pair) cp))))))
        (let ((tr-pair (my/nav-java--tv-parse-typeref-at tv 1)))
          (my/nav-java-resolve-typeref idx (car tr-pair) unit enclosing-types)))
       ;; Parenthesized `(expr)'
       ((and (string= first-val "(")
             (eql (my/nav-java--tv-match-forward tv 0 "(" ")") (1- len)))
        (my/nav-java--eval-expr-slice
         idx (cl-subseq tv 1 (1- len)) unit enclosing-types locals (1+ depth)))
       ;; General expression: parse chain ending at last token of TV
       (t
        (let* ((steps (my/nav-java--tv-parse-chain-ending-at tv (1- len)))
               (res (my/nav-java--eval-chain
                     idx steps unit enclosing-types locals (1+ depth))))
          (plist-get res :rtype)))))))

(defun my/nav-java--resolve-local-rtype (idx loc unit enclosing-types locals depth)
  "Resolve `my/nav-java-rtype' of local variable LOC (handles `var' and for-each)."
  (cond
   ((my/nav-java-local-resolved-type loc)
    (my/nav-java-local-resolved-type loc))
   ((my/nav-java-local-typeref loc)
    (my/nav-java-resolve-typeref
     idx (my/nav-java-local-typeref loc) unit enclosing-types))
   ((and (my/nav-java-local-init-tokens loc) (< depth 6))
    (my/nav-java--eval-expr-slice
     idx (my/nav-java-local-init-tokens loc) unit enclosing-types locals (1+ depth)))
   ((and (my/nav-java-local-foreach-tokens loc) (< depth 6))
    (when-let* ((iter-rt (my/nav-java--eval-expr-slice
                          idx (my/nav-java-local-foreach-tokens loc)
                          unit enclosing-types locals (1+ depth))))
      (my/nav-java--iterable-element-type idx iter-rt unit)))))

(defun my/nav-java--iterable-element-type (idx iter-rt unit)
  "Return element `my/nav-java-rtype' for an array or `Iterable<T>' type ITER-RT."
  (cond
   ((> (or (my/nav-java-rtype-array-dims iter-rt) 0) 0)
    (my/nav-java-rtype-create
     :fqn (my/nav-java-rtype-fqn iter-rt)
     :type-args (my/nav-java-rtype-type-args iter-rt)
     :array-dims (1- (my/nav-java-rtype-array-dims iter-rt))))
   (t
    ;; Look up `java.lang.Iterable<T>' in ITER-RT's hierarchy and read `T'
    (or (cl-loop for entry in (my/nav-java-hierarchy idx iter-rt
                                                     (my/nav-java-unit-file unit) unit)
                 for t-obj = (nth 0 entry)
                 for env = (nth 2 entry)
                 when (string= (my/nav-java-type-fqn t-obj) "java.lang.Iterable")
                 return (cdr (car env)))
        (car (my/nav-java-rtype-type-args iter-rt))
        (my/nav-java-rtype-create :fqn "java.lang.Object")))))

(defun my/nav-java--eval-static-import-member (idx name is-call args targs unit enclosing-types locals depth)
  "Resolve static-imported member NAME (method or field) inside UNIT.
Returns plist (:rtype RTYPE :locations LOCS) or nil."
  (let ((origin-file (my/nav-java-unit-file unit))
        (result nil))
    (dolist (imp (my/nav-java-unit-imports unit))
      (when (and (null result) (my/nav-java-import-static imp))
        (let* ((ifqn (my/nav-java-import-fqn imp))
               (owner-fqn
                (cond
                 ((my/nav-java-import-wildcard imp) ifqn)
                 ((string-suffix-p (concat "." name) ifqn)
                  (substring ifqn 0 (- (length ifqn) (1+ (length name))))))))
          (when owner-fqn
            (let ((owner-rt (my/nav-java-rtype-create :fqn owner-fqn :is-type-ref t)))
              (if is-call
                  (let* ((arg-rtypes (mapcar (lambda (a)
                                               (my/nav-java--eval-expr-slice
                                                idx a unit enclosing-types locals (1+ depth)))
                                             args))
                         (matches (my/nav-java-find-methods
                                   idx owner-rt name (length args) arg-rtypes origin-file unit)))
                    (when matches
                      (setq result (my/nav-java--method-matches-result
                                    idx matches arg-rtypes targs unit enclosing-types))))
                (when-let* ((fres (my/nav-java-find-field idx owner-rt name origin-file unit)))
                  (let* ((field (nth 0 fres))
                         (ft (nth 1 fres))
                         (fu (nth 2 fres))
                         (fenv (nth 3 fres))
                         (f-enc (my/nav-java--enclosing-stack-for-type ft fu))
                         (rt (my/nav-java-resolve-typeref
                              idx (my/nav-java-field-type field) fu f-enc fenv)))
                    (setq result
                          (list :rtype rt
                                :locations
                                (list (my/nav-java--make-location
                                       (my/nav-java-type-file ft)
                                       (my/nav-java-type-buffer ft)
                                       (my/nav-java-field-name-pos field)
                                       (format "%s.%s" (my/nav-java-type-fqn ft) name)))))))))))))
    result))

(defun my/nav-java--method-matches-result (idx matches arg-rtypes explicit-targs-refs unit enclosing-types)
  "Convert sorted MATCHES into a plist (:rtype RT :locations LOCS)."
  (let* ((best (car matches))
         (best-score (nth 0 best))
         (bm (nth 1 best))
         (bt (nth 2 best))
         (bu (nth 3 best))
         (benv (nth 4 best))
         (benc (my/nav-java--enclosing-stack-for-type bt bu))
         (explicit-targs (mapcar (lambda (tr)
                                   (my/nav-java-resolve-typeref idx tr unit enclosing-types))
                                 explicit-targs-refs))
         (full-env (my/nav-java--infer-method-tparams
                    idx bm bu benc benv arg-rtypes explicit-targs))
         (ret-rt (if (my/nav-java-method-is-constructor bm)
                     (my/nav-java-rtype-create :fqn (my/nav-java-type-fqn bt))
                   (my/nav-java-resolve-typeref
                    idx (my/nav-java-method-return-type bm) bu benc full-env)))
         ;; Collect best-scoring methods (all ties when overloaded ambiguously)
         (top-matches (cl-remove-if-not (lambda (m) (= (car m) best-score)) matches))
         (locs (mapcar
                (lambda (entry)
                  (let* ((m (nth 1 entry))
                         (t-obj (nth 2 entry))
                         (sig (format "%s.%s(%s)"
                                      (my/nav-java-type-fqn t-obj)
                                      (my/nav-java-method-name m)
                                      (mapconcat
                                       (lambda (p)
                                         (concat (my/nav-java-typeref-name
                                                  (my/nav-java-param-type p))
                                                 (if (my/nav-java-param-varargs p) "..." "")
                                                 " "
                                                 (my/nav-java-param-name p)))
                                       (my/nav-java-method-params m)
                                       ", "))))
                    (my/nav-java--make-location
                     (my/nav-java-type-file t-obj)
                     (my/nav-java-type-buffer t-obj)
                     (my/nav-java-method-name-pos m)
                     sig)))
                top-matches)))
    (list :rtype ret-rt :locations locs)))

(defun my/nav-java--eval-chain (idx steps unit enclosing-types locals &optional depth)
  "Evaluate parsed chain STEPS left-to-right.
Returns plist (:rtype FINAL-RTYPE :locations TARGET-LOCATIONS)."
  (let ((cur-rt nil)
        (cur-locs nil)
        (pkg-prefix nil)
        (depth (or depth 0))
        (origin-file (my/nav-java-unit-file unit))
        (origin-buf (or (my/nav-java-unit-buffer unit) (current-buffer))))
    (dolist (step steps)
      (setq cur-locs nil)
      (let ((kind (plist-get step :kind)))
        (cond
         ;; ----- ROOT STEPS -----
         ((eq kind 'this)
          (when-let* ((et (car enclosing-types)))
            (setq cur-rt (my/nav-java-rtype-create :fqn (my/nav-java-type-fqn et))
                  cur-locs (list (my/nav-java--make-location
                                  (my/nav-java-type-file et)
                                  (my/nav-java-type-buffer et)
                                  (my/nav-java-type-name-pos et)
                                  (my/nav-java-type-fqn et))))))

         ((eq kind 'super)
          (when-let* ((et (car enclosing-types)))
            (let* ((sup-ref (car (my/nav-java-type-extends et)))
                   (sup-rt (if sup-ref
                               (my/nav-java-resolve-typeref idx sup-ref unit enclosing-types)
                             (my/nav-java-rtype-create :fqn "java.lang.Object"))))
              (setq cur-rt sup-rt)
              (when-let* ((loaded (my/nav-java-load-type
                                   idx (my/nav-java-rtype-fqn sup-rt) origin-file unit)))
                (let ((st (car loaded)))
                  (setq cur-locs (list (my/nav-java--make-location
                                        (my/nav-java-type-file st)
                                        (my/nav-java-type-buffer st)
                                        (my/nav-java-type-name-pos st)
                                        (my/nav-java-type-fqn st)))))))))

         ((eq kind 'literal)
          (setq cur-rt (my/nav-java-rtype-create :fqn (plist-get step :fqn))))

         ((eq kind 'paren)
          (let ((inner (plist-get step :tokens)))
            (setq cur-rt (my/nav-java--eval-expr-slice
                          idx inner unit enclosing-types locals (1+ depth)))))

         ((eq kind 'new)
          (let* ((tref (plist-get step :typeref))
                 (args (plist-get step :args))
                 (rt (my/nav-java-resolve-typeref idx tref unit enclosing-types)))
            (setq cur-rt rt)
            (when (and rt (my/nav-java-rtype-fqn rt))
              (let* ((arg-rtypes (mapcar (lambda (a)
                                           (my/nav-java--eval-expr-slice
                                            idx a unit enclosing-types locals (1+ depth)))
                                         args))
                     (loaded (my/nav-java-load-type
                              idx (my/nav-java-rtype-fqn rt) origin-file unit)))
                (when loaded
                  (let* ((t-obj (car loaded))
                         (ctors (when args
                                  (my/nav-java-find-methods
                                   idx rt (my/nav-java-type-name t-obj)
                                   (length args) arg-rtypes origin-file unit t))))
                    (setq cur-locs
                          (if ctors
                              (plist-get (my/nav-java--method-matches-result
                                          idx ctors arg-rtypes nil unit enclosing-types)
                                         :locations)
                            (list (my/nav-java--make-location
                                   (my/nav-java-type-file t-obj)
                                   (my/nav-java-type-buffer t-obj)
                                   (my/nav-java-type-name-pos t-obj)
                                   (my/nav-java-type-fqn t-obj)))))))))))

         ((eq kind 'ident)
          (let ((name (plist-get step :name)))
            (cond
             ;; 1. Local variable / parameter
             ((when-let* ((loc (cl-find name locals
                                        :key #'my/nav-java-local-name :test #'string=)))
                (setq cur-rt (my/nav-java--resolve-local-rtype
                              idx loc unit enclosing-types locals depth)
                      cur-locs (list (my/nav-java--make-location
                                      origin-file origin-buf
                                      (my/nav-java-local-pos loc)
                                      (format "local %s" name))))
                t))
             ;; 2. Field in enclosing type(s) or their supertypes
             ((cl-loop for et in enclosing-types
                       for et-rt = (my/nav-java-rtype-create :fqn (my/nav-java-type-fqn et))
                       for fres = (my/nav-java-find-field idx et-rt name origin-file unit)
                       when fres return
                       (let* ((field (nth 0 fres))
                              (ft (nth 1 fres))
                              (fu (nth 2 fres))
                              (fenv (nth 3 fres))
                              (fenc (my/nav-java--enclosing-stack-for-type ft fu)))
                         (setq cur-rt (my/nav-java-resolve-typeref
                                       idx (my/nav-java-field-type field) fu fenc fenv)
                               cur-locs (list (my/nav-java--make-location
                                               (my/nav-java-type-file ft)
                                               (my/nav-java-type-buffer ft)
                                               (my/nav-java-field-name-pos field)
                                               (format "%s.%s" (my/nav-java-type-fqn ft) name))))
                         t)))
             ;; 3. Static-imported field
             ((when-let* ((sres (my/nav-java--eval-static-import-member
                                 idx name nil nil nil unit enclosing-types locals depth)))
                (setq cur-rt (plist-get sres :rtype)
                      cur-locs (plist-get sres :locations))
                t))
             ;; 4. Type parameter `<T>' on enclosing type
             ((cl-loop for et in enclosing-types
                       for tp = (cl-find name (my/nav-java-type-type-params et)
                                         :key #'my/nav-java-tparam-name :test #'string=)
                       when tp return
                       (progn
                         (setq cur-rt (if-let* ((b (car (my/nav-java-tparam-bounds tp))))
                                          (my/nav-java-resolve-typeref idx b unit enclosing-types)
                                        (my/nav-java-rtype-create :fqn "java.lang.Object"))
                               cur-locs (list (my/nav-java--make-location
                                               (my/nav-java-type-file et)
                                               (my/nav-java-type-buffer et)
                                               (my/nav-java-tparam-pos tp)
                                               (format "type parameter %s" name))))
                         t)))
             ;; 5. Class / interface / enum / record name
             ((when-let* ((fqn (my/nav-java-resolve-type-name idx name unit enclosing-types)))
                (when (stringp fqn)
                  (setq cur-rt (my/nav-java-rtype-create :fqn fqn :is-type-ref t))
                  (when-let* ((loaded (my/nav-java-load-type idx fqn origin-file unit)))
                    (let ((t-obj (car loaded)))
                      (setq cur-locs (list (my/nav-java--make-location
                                            (my/nav-java-type-file t-obj)
                                            (my/nav-java-type-buffer t-obj)
                                            (my/nav-java-type-name-pos t-obj)
                                            (my/nav-java-type-fqn t-obj)))))))
                cur-rt))
             ;; 6. Start of qualified package name (`org.eclipse.ui.PlatformUI')
             (t
              (setq pkg-prefix name)))))

         ((eq kind 'call)
          (let* ((name (plist-get step :name))
                 (args (plist-get step :args))
                 (targs (plist-get step :type-args))
                 (arg-rtypes (mapcar (lambda (a)
                                       (my/nav-java--eval-expr-slice
                                        idx a unit enclosing-types locals (1+ depth)))
                                     args)))
            (or
             ;; 1. Method on enclosing type(s) & supertypes
             (cl-loop for et in enclosing-types
                      for et-rt = (my/nav-java-rtype-create :fqn (my/nav-java-type-fqn et))
                      for matches = (my/nav-java-find-methods
                                     idx et-rt name (length args) arg-rtypes origin-file unit)
                      when matches return
                      (let ((mres (my/nav-java--method-matches-result
                                   idx matches arg-rtypes targs unit enclosing-types)))
                        (setq cur-rt (plist-get mres :rtype)
                              cur-locs (plist-get mres :locations))
                        t))
             ;; 2. Static-imported method
             (when-let* ((sres (my/nav-java--eval-static-import-member
                                idx name t args targs unit enclosing-types locals depth)))
               (setq cur-rt (plist-get sres :rtype)
                     cur-locs (plist-get sres :locations))
               t))))

         ;; ----- CHAINED STEPS -----
         ((eq kind 'field)
          (let ((name (plist-get step :name)))
            (cond
             ;; Accumulating qualified package name (`org.eclipse.ui.PlatformUI')
             (pkg-prefix
              (let ((cand (concat pkg-prefix "." name)))
                (if-let* ((loaded (my/nav-java-load-type idx cand origin-file unit)))
                    (let ((t-obj (car loaded)))
                      (setq pkg-prefix nil
                            cur-rt (my/nav-java-rtype-create :fqn cand :is-type-ref t)
                            cur-locs (list (my/nav-java--make-location
                                            (my/nav-java-type-file t-obj)
                                            (my/nav-java-type-buffer t-obj)
                                            (my/nav-java-type-name-pos t-obj)
                                            (my/nav-java-type-fqn t-obj)))))
                  (setq pkg-prefix cand))))
             ((null cur-rt) nil)
             ;; `Foo.class' -> `java.lang.Class<Foo>'
             ((string= name "class")
              (setq cur-rt (my/nav-java-rtype-create
                            :fqn "java.lang.Class"
                            :type-args (list (my/nav-java-rtype-create
                                              :fqn (my/nav-java-rtype-fqn cur-rt)
                                              :type-args (my/nav-java-rtype-type-args cur-rt))))))
             ;; `Outer.this' -> instance of `Outer'
             ((string= name "this")
              (setq cur-rt (my/nav-java-rtype-create
                            :fqn (my/nav-java-rtype-fqn cur-rt)
                            :type-args (my/nav-java-rtype-type-args cur-rt))))
             ;; `array.length' -> `int'
             ((and (string= name "length")
                   (> (or (my/nav-java-rtype-array-dims cur-rt) 0) 0))
              (setq cur-rt (my/nav-java-rtype-create :fqn "int")))
             ;; Field or nested type on `cur-rt'
             (t
              (let ((fres (my/nav-java-find-field idx cur-rt name origin-file unit)))
                (if fres
                    (let* ((field (nth 0 fres))
                           (ft (nth 1 fres))
                           (fu (nth 2 fres))
                           (fenv (nth 3 fres))
                           (fenc (my/nav-java--enclosing-stack-for-type ft fu)))
                      (setq cur-rt (my/nav-java-resolve-typeref
                                    idx (my/nav-java-field-type field) fu fenc fenv)
                            cur-locs (list (my/nav-java--make-location
                                            (my/nav-java-type-file ft)
                                            (my/nav-java-type-buffer ft)
                                            (my/nav-java-field-name-pos field)
                                            (format "%s.%s" (my/nav-java-type-fqn ft) name)))))
                  ;; Try nested type `Outer.Inner'
                  (let* ((nested-fqn (concat (my/nav-java-rtype-fqn cur-rt) "." name))
                         (loaded (my/nav-java-load-type idx nested-fqn origin-file unit)))
                    (if loaded
                        (let ((nt (car loaded)))
                          (setq cur-rt (my/nav-java-rtype-create :fqn nested-fqn :is-type-ref t)
                                cur-locs (list (my/nav-java--make-location
                                                (my/nav-java-type-file nt)
                                                (my/nav-java-type-buffer nt)
                                                (my/nav-java-type-name-pos nt)
                                                nested-fqn))))
                      (setq cur-rt nil)))))))))

         ((eq kind 'member-call)
          (when cur-rt
            (let* ((name (plist-get step :name))
                   (args (plist-get step :args))
                   (targs (plist-get step :type-args))
                   (elem-rt (car (my/nav-java-rtype-type-args cur-rt)))
                   (arg-rtypes (mapcar (lambda (a)
                                         (my/nav-java--eval-expr-slice
                                          idx a unit enclosing-types locals (1+ depth) elem-rt))
                                       args))
                   (matches (my/nav-java-find-methods
                             idx cur-rt name (length args) arg-rtypes origin-file unit)))
              (if matches
                  (let ((mres (my/nav-java--method-matches-result
                               idx matches arg-rtypes targs unit enclosing-types)))
                    (setq cur-rt (plist-get mres :rtype)
                          cur-locs (plist-get mres :locations)))
                (setq cur-rt nil)))))

         ((eq kind 'method-ref)
          (when cur-rt
            (let ((name (plist-get step :name)))
              (if (string= name "new")
                  (when-let* ((loaded (my/nav-java-load-type
                                       idx (my/nav-java-rtype-fqn cur-rt) origin-file unit)))
                    (let ((t-obj (car loaded)))
                      (setq cur-locs (list (my/nav-java--make-location
                                            (my/nav-java-type-file t-obj)
                                            (my/nav-java-type-buffer t-obj)
                                            (my/nav-java-type-name-pos t-obj)
                                            (my/nav-java-type-fqn t-obj))))))
                (let ((matches (my/nav-java-find-methods
                                idx cur-rt name nil nil origin-file unit)))
                  (when matches
                    (let ((mres (my/nav-java--method-matches-result
                                 idx matches nil nil unit enclosing-types)))
                      (setq cur-rt (plist-get mres :rtype)
                            cur-locs (plist-get mres :locations)))))))))

         ((eq kind 'index)
          (when (and cur-rt (> (or (my/nav-java-rtype-array-dims cur-rt) 0) 0))
            (setq cur-rt (my/nav-java-rtype-create
                          :fqn (my/nav-java-rtype-fqn cur-rt)
                          :type-args (my/nav-java-rtype-type-args cur-rt)
                          :array-dims (1- (my/nav-java-rtype-array-dims cur-rt)))))))))
    (list :rtype cur-rt :locations cur-locs)))

;;; ----------------------------------------------------------------------------
;;; 10. Top-Level Resolution Entry Point (`resolve-at-point')
;;; ----------------------------------------------------------------------------

(defun my/nav-java--resolve-import-at-point (idx unit pos)
  "If POS is inside an import statement in UNIT, resolve the imported target."
  (when-let* ((imp (cl-find-if
                    (lambda (im)
                      (and (<= (my/nav-java-import-beg im) pos)
                           (<= pos (my/nav-java-import-end im))))
                    (my/nav-java-unit-imports unit))))
    (let* ((fqn (my/nav-java-import-fqn imp))
           (origin-file (my/nav-java-unit-file unit)))
      (cond
       ;; Normal type import or static type import
       ((when-let* ((loaded (my/nav-java-load-type idx fqn origin-file unit)))
          (let ((t-obj (car loaded)))
            (list (my/nav-java--make-location
                   (my/nav-java-type-file t-obj)
                   (my/nav-java-type-buffer t-obj)
                   (my/nav-java-type-name-pos t-obj)
                   (my/nav-java-type-fqn t-obj))))))
       ;; Static member import `import static pkg.Cls.member;'
       ((and (my/nav-java-import-static imp)
             (not (my/nav-java-import-wildcard imp))
             (string-match "\\`\\(.+\\)\\.\\([^.]+\\)\\'" fqn))
        (let* ((owner-fqn (match-string 1 fqn))
               (member-name (match-string 2 fqn))
               (owner-rt (my/nav-java-rtype-create :fqn owner-fqn :is-type-ref t)))
          (or (when-let* ((matches (my/nav-java-find-methods
                                    idx owner-rt member-name nil nil origin-file unit)))
                (plist-get (my/nav-java--method-matches-result
                            idx matches nil nil unit nil)
                           :locations))
              (when-let* ((fres (my/nav-java-find-field idx owner-rt member-name origin-file unit)))
                (let ((field (nth 0 fres))
                      (ft (nth 1 fres)))
                  (list (my/nav-java--make-location
                         (my/nav-java-type-file ft)
                         (my/nav-java-type-buffer ft)
                         (my/nav-java-field-name-pos field)
                         fqn)))))))))))

(defun my/nav-java--infer-untyped-lambda-locals (idx tv target-idx unit enclosing-types locals)
  "Infer types of untyped single-param lambdas enclosing TARGET-IDX in TV.
Handles e.g. `list.stream().map(item -> item.getName())'."
  (let ((extra '())
        (j target-idx)
        (depth 0))
    ;; Walk backward from TARGET-IDX looking for an enclosing `ident ->'
    (while (>= j 1)
      (let ((v (my/nav-java--tv-val tv j)))
        (cond
         ((member v '(")" "}" "]")) (setq depth (1+ depth)))
         ((member v '("(" "{" "["))
          (if (> depth 0)
              (setq depth (1- depth))
            ;; Check if this `(' is a call argument containing an untyped lambda
            (when (string= v "(")
              (when-let* ((arrow-idx
                           (cl-loop for k from (1+ j) below target-idx
                                    when (equal (my/nav-java--tv-val tv k) "->")
                                    return k)))
                (let ((param-idx (1- arrow-idx)))
                  ;; Single untyped param `item -> ...' or `(item) -> ...'
                  (when (equal (my/nav-java--tv-val tv param-idx) ")")
                    (setq param-idx (1- param-idx)))
                  (when (and (>= param-idx (1+ j))
                             (eq (my/nav-java--tv-type tv param-idx) 'ident)
                             (not (cl-find (my/nav-java--tv-val tv param-idx) locals
                                           :key #'my/nav-java-local-name :test #'string=)))
                    ;; Resolve the receiver of the enclosing call `receiver.map(...)'!
                    (let ((call-name-idx (1- j)))
                      (when (and (> call-name-idx 1)
                                 (equal (my/nav-java--tv-val tv (1- call-name-idx)) "."))
                        (let* ((recv-steps (my/nav-java--tv-parse-chain-ending-at
                                            tv (- call-name-idx 2)))
                               (recv-res (my/nav-java--eval-chain
                                          idx recv-steps unit enclosing-types locals 1))
                               (recv-rt (plist-get recv-res :rtype))
                               (elem-rt (and recv-rt
                                             (or (car (my/nav-java-rtype-type-args recv-rt))
                                                 (my/nav-java--iterable-element-type
                                                  idx recv-rt unit)))))
                          (when elem-rt
                            (push (my/nav-java-local-create
                                   :name (my/nav-java--tv-val tv param-idx)
                                   :resolved-type elem-rt
                                   :pos (my/nav-java--tok-beg (aref tv param-idx)))
                                  extra)))))))))))))
      (setq j (1- j)))
    (append extra locals)))

(defun my/nav-java--resolve-type-at-point (idx unit enclosing-types pos)
  "Fallback resolver when POS is on a type name in declarations, annotations, etc."
  (let* ((line-beg (max (point-min) (- pos 256)))
         (line-end (min (point-max) (+ pos 256)))
         (tv (my/nav-java--lex-region line-beg line-end))
         (tidx (my/nav-java--tv-find-token-at-pos tv pos)))
    (when (and tidx (eq (my/nav-java--tv-type tv tidx) 'ident))
      ;; Reconstruct dotted name around tidx (e.g. `Map.Entry' or `org.eclipse.ui.PlatformUI')
      (let ((start tidx)
            (end tidx))
        (while (and (>= (- start 2) 0)
                    (equal (my/nav-java--tv-val tv (1- start)) ".")
                    (eq (my/nav-java--tv-type tv (- start 2)) 'ident))
          (setq start (- start 2)))
        (let* ((raw (mapconcat (lambda (k) (my/nav-java--tv-val tv k))
                               (number-sequence start end) ""))
               (origin-file (my/nav-java-unit-file unit))
               (fqn (my/nav-java-resolve-type-name idx raw unit enclosing-types)))
          (when (stringp fqn)
            (when-let* ((loaded (my/nav-java-load-type idx fqn origin-file unit)))
              (let ((t-obj (car loaded)))
                (list (my/nav-java--make-location
                       (my/nav-java-type-file t-obj)
                       (my/nav-java-type-buffer t-obj)
                       (my/nav-java-type-name-pos t-obj)
                       (my/nav-java-type-fqn t-obj)))))))))))

(defun my/nav-java-resolve-at-point (idx)
  "Resolve semantic navigation target(s) at `(point)' in current Java buffer."
  (let* ((pos (point))
         (unit (my/nav-get-parsed-buffer my/nav-java--backend (current-buffer))))
    (when unit
      (or
       ;; 1. Inside an import statement
       (my/nav-java--resolve-import-at-point idx unit pos)
       ;; 2. Inside a method/constructor/initializer/field-init body: full scope + chain analysis
       (let* ((enclosing-types (my/nav-java--find-enclosing-types unit pos))
              (innermost-type (car enclosing-types))
              (enclosing-method (my/nav-java--find-enclosing-method innermost-type pos))
              (body-span (my/nav-java--find-enclosing-body-span innermost-type pos)))
         (or
          (when body-span
            (let* ((tv (my/nav-java--lex-region (car body-span) (cdr body-span)))
                   (tidx (my/nav-java--tv-find-token-at-pos tv pos)))
              (when tidx
                (let* ((param-locals
                        (when enclosing-method
                          (mapcar (lambda (p)
                                    (my/nav-java-local-create
                                     :name (my/nav-java-param-name p)
                                     :typeref (my/nav-java-param-type p)
                                     :pos (my/nav-java-param-pos p)))
                                  (my/nav-java-method-params enclosing-method))))
                       (body-locals (my/nav-java--extract-locals-from-tokens tv pos))
                       (locals (my/nav-java--infer-untyped-lambda-locals
                                idx tv tidx unit enclosing-types
                                (append body-locals param-locals)))
                       (steps (my/nav-java--tv-parse-chain-ending-at tv tidx))
                       (res (when steps
                              (my/nav-java--eval-chain
                               idx steps unit enclosing-types locals 0))))
                  (plist-get res :locations)))))
          ;; 3. Type name anywhere in headers / signatures / annotations / fields
          (my/nav-java--resolve-type-at-point idx unit enclosing-types pos)))))))

(defun my/nav-java-identifier-at-point ()
  "Return the Java identifier at point for `xref'."
  (save-excursion
    (let ((p (point)))
      (skip-chars-backward "[:alnum:]_$")
      (let ((beg (point)))
        (goto-char p)
        (skip-chars-forward "[:alnum:]_$")
        (when (< beg (point))
          (buffer-substring-no-properties beg (point)))))))

(defun my/nav-java-workspace-symbols (idx)
  "Return compact (LABEL . LOCATION) pairs for indexed Java types in IDX.
Repository/directory context is display-only, so filtering scans short type
names rather than paths.  Number duplicate names to keep each file selectable.
Do not read or parse source files."
  (let* ((roots (mapcar #'file-name-as-directory (my/nav-java-index-roots idx)))
         (root-names (make-hash-table :test 'equal))
         (directories (make-hash-table :test 'equal))
         (ordinals (make-hash-table :test 'equal))
         (duplicate-labels (make-hash-table :test 'equal))
         entries)
    (dolist (root roots)
      (let ((name (file-name-nondirectory (directory-file-name root))))
        (puthash name (1+ (gethash name root-names 0)) root-names)))
    ;; Prefer the innermost root when workspace roots overlap.
    (setq roots (sort roots (lambda (a b) (> (length a) (length b)))))
    (dolist (file (my/nav-java-index-files idx))
      (let* ((simple (file-name-sans-extension (file-name-nondirectory file)))
             (dir (or (file-name-directory file) ""))
             (context
              (or (gethash dir directories)
                  (let* ((root (cl-find-if (lambda (root) (string-prefix-p root dir)) roots))
                         (name (and root (file-name-nondirectory (directory-file-name root))))
                         (context
                          (if root
                              (format "[%s] %s"
                                      (if (= (gethash name root-names) 1)
                                          name
                                        (directory-file-name root))
                                      (directory-file-name (substring dir (length root))))
                            (abbreviate-file-name dir))))
                    (puthash dir context directories)
                    context)))
             (label
              (propertize
               (if (cdr (gethash simple (my/nav-java-index-by-name idx)))
                   (or (gethash file duplicate-labels)
                       (let* ((ordinal (1+ (gethash simple ordinals 0)))
                              (label (format "%s  [%d]" simple ordinal)))
                         (puthash simple ordinal ordinals)
                         (puthash file label duplicate-labels)
                         label))
                 simple)
               'my-nav-annotation (concat "  " context))))
        (push (cons label
                    (my/nav-location-create
                     :file file :line 1 :column 0 :summary simple))
              entries)))
    (nreverse entries)))

;;; ----------------------------------------------------------------------------
;;; 11. Semantic Code Completion (`Ctrl+Space' / `completion-at-point')
;;; ----------------------------------------------------------------------------

(defun my/nav-java--simple-fqn (fqn)
  "Return the short simple type name of FQN."
  (if (and (stringp fqn) (string-match "\\.\\([^.]+\\)\\'" fqn))
      (match-string 1 fqn)
    (or fqn "")))

(defun my/nav-java--format-rtype (rt)
  "Format resolved `my/nav-java-rtype' RT concisely for completion annotations."
  (if (null rt)
      "?"
    (let* ((base (my/nav-java--simple-fqn (my/nav-java-rtype-fqn rt)))
           (args (my/nav-java-rtype-type-args rt))
           (dims (or (my/nav-java-rtype-array-dims rt) 0)))
      (concat base
              (if args
                  (concat "<" (mapconcat #'my/nav-java--format-rtype args ", ") ">")
                "")
              (if (> dims 0)
                  (apply #'concat (make-list dims "[]"))
                "")))))

(defun my/nav-java--format-method-sig (idx method decl-unit decl-enc decl-env)
  "Format parameter list + return type for METHOD with generics substituted."
  (let* ((params (my/nav-java-method-params method))
         (param-str
          (mapconcat
           (lambda (p)
             (let* ((pt (my/nav-java-resolve-typeref
                         idx (my/nav-java-param-type p) decl-unit decl-enc decl-env))
                    (tstr (if pt (my/nav-java--format-rtype pt)
                            (my/nav-java-typeref-name (my/nav-java-param-type p)))))
               (concat (if (and (my/nav-java-param-varargs p)
                                (string-suffix-p "[]" tstr))
                           (concat (substring tstr 0 -2) "...")
                         tstr)
                       " "
                       (my/nav-java-param-name p))))
           params ", "))
         (ret-rt (when (my/nav-java-method-return-type method)
                   (my/nav-java-resolve-typeref
                    idx (my/nav-java-method-return-type method)
                    decl-unit decl-enc decl-env)))
         (ret-str (if ret-rt (my/nav-java--format-rtype ret-rt) "void")))
    (cons (format "(%s)" param-str) ret-str)))

(defun my/nav-java--collect-type-members (idx receiver-rt enclosing-types
                                              origin-file origin-unit
                                              &optional is-method-ref)
  "Collect `my/nav-completion' candidates for members of RECEIVER-RT."
  (when (and receiver-rt (my/nav-java-rtype-fqn receiver-rt))
    (let* ((is-type-ref (my/nav-java-rtype-is-type-ref receiver-rt))
           (array-dims (or (my/nav-java-rtype-array-dims receiver-rt) 0))
           (enclosing-fqns (mapcar #'my/nav-java-type-fqn enclosing-types))
           (cands '())
           (seen-fields (make-hash-table :test 'equal))
           ;; name -> list of (param-count sig-str ret-str owner-name priority)
           (method-groups (make-hash-table :test 'equal))
           (seen-method-arities (make-hash-table :test 'equal)))
      ;; Special array `.length'
      (when (and (> array-dims 0) (not is-method-ref))
        (puthash "length" t seen-fields)
        (push (my/nav-completion-create
               :label "length" :kind 'field :detail ": int"
               :source "array" :priority 5)
              cands))
      ;; Special `Type.class', `Outer.this', and `Type::new'
      (when is-type-ref
        (if is-method-ref
            (push (my/nav-completion-create
                   :label "new" :kind 'method
                   :detail (format "() : %s" (my/nav-java--simple-fqn
                                              (my/nav-java-rtype-fqn receiver-rt)))
                   :source (my/nav-java--simple-fqn (my/nav-java-rtype-fqn receiver-rt))
                   :priority 5)
                  cands)
          (push (my/nav-completion-create
                 :label "class" :kind 'field
                 :detail (format ": Class<%s>" (my/nav-java--simple-fqn
                                                (my/nav-java-rtype-fqn receiver-rt)))
                 :source (my/nav-java--simple-fqn (my/nav-java-rtype-fqn receiver-rt))
                 :priority 85)
                cands)
          (when (member (my/nav-java-rtype-fqn receiver-rt) enclosing-fqns)
            (push (my/nav-completion-create
                   :label "this" :kind 'keyword
                   :detail (format ": %s" (my/nav-java--simple-fqn
                                           (my/nav-java-rtype-fqn receiver-rt)))
                   :priority 86)
                  cands))))
      ;; Walk full type hierarchy lazily with generic substitution
      (my/nav-java--hierarchy-walk
       idx receiver-rt
       (lambda (t-obj u-obj env depth)
         (let* ((tfqn (my/nav-java-type-fqn t-obj))
                (tname (my/nav-java-type-name t-obj))
                (is-object (string= tfqn "java.lang.Object"))
                (same-class (member tfqn enclosing-fqns))
                (enc-stack (my/nav-java--enclosing-stack-for-type t-obj u-obj))
                (base-prio (if is-object 90 (+ 10 (* depth 5)))))
           ;; Nested types (when completing on a type ref `Outer.')
           (when (and is-type-ref (not is-method-ref))
             (dolist (nt (my/nav-java-type-nested-types t-obj))
               (let ((nname (my/nav-java-type-name nt))
                     (mods (my/nav-java-type-modifiers nt)))
                 (when (and (or same-class (not (member "private" mods)))
                            (not (gethash nname seen-fields)))
                   (puthash nname t seen-fields)
                   (push (my/nav-completion-create
                          :label nname :kind 'type
                          :detail (symbol-name (my/nav-java-type-kind nt))
                          :source tname :priority (+ base-prio 3))
                         cands)))))
           ;; Fields (skip for `::' method references)
           (unless is-method-ref
             (dolist (f (my/nav-java-type-fields t-obj))
               (let* ((fname (my/nav-java-field-name f))
                      (mods (my/nav-java-field-modifiers f))
                      (is-static (or (member "static" mods)
                                     (eq (my/nav-java-type-kind t-obj) 'interface)))
                      (visible (or same-class (not (member "private" mods)))))
                 (when (and visible
                            (if is-type-ref is-static (not is-static))
                            (not (gethash fname seen-fields)))
                   (puthash fname t seen-fields)
                   (let* ((frt (my/nav-java-resolve-typeref
                                idx (my/nav-java-field-type f) u-obj enc-stack env))
                          (fstr (if frt (my/nav-java--format-rtype frt)
                                  (my/nav-java-typeref-name (my/nav-java-field-type f)))))
                     (push (my/nav-completion-create
                            :label fname :kind 'field
                            :detail (concat ": " fstr)
                            :source tname :priority base-prio)
                           cands))))))
           ;; Methods (excluding constructors)
           (dolist (m (my/nav-java-type-methods t-obj))
             (unless (my/nav-java-method-is-constructor m)
               (let* ((mname (my/nav-java-method-name m))
                      (mods (my/nav-java-method-modifiers m))
                      (is-static (member "static" mods))
                      (visible (or same-class (not (member "private" mods))))
                      (pcount (length (my/nav-java-method-params m)))
                      (arity-key (cons mname pcount)))
                 (when (and visible
                            (or is-method-ref
                                (if is-type-ref is-static (not is-static)))
                            (not (gethash arity-key seen-method-arities)))
                   (puthash arity-key t seen-method-arities)
                   (let* ((sig-pair (my/nav-java--format-method-sig
                                     idx m u-obj enc-stack env))
                          (entry (list pcount (car sig-pair) (cdr sig-pair)
                                       tname (+ base-prio 2))))
                     (puthash mname (cons entry (gethash mname method-groups))
                              method-groups)))))))
         nil)
       origin-file origin-unit)
      ;; Convert grouped methods into concise CAPF candidates
      (maphash
       (lambda (mname entries)
         (let* ((ordered (sort (copy-sequence entries)
                               (lambda (a b) (< (nth 0 a) (nth 0 b)))))
                (first-e (car ordered))
                (any-args (cl-some (lambda (e) (> (nth 0 e) 0)) ordered))
                (min-prio (apply #'min (mapcar (lambda (e) (nth 4 e)) ordered)))
                (shown (cl-subseq ordered 0 (min 3 (length ordered))))
                (extra-n (- (length ordered) (length shown)))
                (sigs (mapconcat (lambda (e) (nth 1 e)) shown " / "))
                (detail (format "%s%s : %s"
                                sigs
                                (if (> extra-n 0) (format " (+%d)" extra-n) "")
                                (nth 2 first-e))))
           (push (my/nav-completion-create
                  :label mname
                  :kind 'method
                  :detail detail
                  :source (nth 3 first-e)
                  :priority min-prio
                  :append-parens (cond
                                  (is-method-ref nil)
                                  (any-args 'args)
                                  (t 'empty)))
                 cands)))
       method-groups)
      cands)))

(defun my/nav-java--complete-package-prefix (idx pkg-prefix &optional include-subpkgs)
  "Collect classes and optional subpackages directly under PKG-PREFIX."
  (let* ((slash-prefix (concat "/" (replace-regexp-in-string "\\." "/" pkg-prefix) "/"))
         (slen (length slash-prefix))
         (seen (make-hash-table :test 'equal))
         (cands '()))
    ;; 1. Scan workspace index files
    (when idx
      (dolist (file (my/nav-java-index-files idx))
        (let ((pos (string-search slash-prefix file)))
          (when pos
            (let* ((rest (substring file (+ pos slen)))
                   (slash (string-search "/" rest)))
              (cond
               ((and (null slash) (string-suffix-p ".java" rest))
                (let ((cls (substring rest 0 -5)))
                  (unless (gethash cls seen)
                    (puthash cls t seen)
                    (push (my/nav-completion-create
                           :label cls :kind 'type
                           :source pkg-prefix :priority 20)
                          cands))))
               ((and include-subpkgs slash (> slash 0))
                (let ((sub (substring rest 0 slash)))
                  (unless (gethash sub seen)
                    (puthash sub t seen)
                    (push (my/nav-completion-create
                           :label sub :kind 'package
                           :detail "package" :source pkg-prefix :priority 15)
                          cands))))))))))
    ;; 2. Include standard JDK subpackages and java.lang classes
    (when include-subpkgs
      (let ((dot-prefix (concat pkg-prefix ".")))
        (dolist (pair my/nav-java--jdk-module-prefixes)
          (let ((p (car pair)))
            (when (string-prefix-p dot-prefix p)
              (let* ((rest (substring p (length dot-prefix)))
                     (sub (car (split-string rest "\\." t))))
                (when (and sub (not (gethash sub seen)))
                  (puthash sub t seen)
                  (push (my/nav-completion-create
                         :label sub :kind 'package
                         :detail (format "JDK (%s)" (cdr pair))
                         :source pkg-prefix :priority 18)
                        cands))))))))
    (when (string= pkg-prefix "java.lang")
      (maphash (lambda (cls _)
                 (unless (gethash cls seen)
                   (puthash cls t seen)
                   (push (my/nav-completion-create
                          :label cls :kind 'type
                          :source "java.lang" :priority 22)
                         cands)))
               my/nav-java--java-lang-classes))
    cands))

(defun my/nav-java--complete-import-line (idx pos)
  "If POS is on an `import' line, return a completion spec plist, else nil."
  (save-excursion
    (goto-char pos)
    (let ((line-beg (line-beginning-position)))
      (when (looking-back
             "^[ \t]*import[ \t]+\\(static[ \t]+\\)?\\([[:alnum:]_$.]*\\)"
             line-beg)
        (let* ((is-static (match-beginning 1))
               (typed (match-string-no-properties 2))
               (typed-beg (match-beginning 2))
               (last-dot (cl-position ?. typed :from-end t)))
          (when last-dot
            (let* ((prefix-pkg (substring typed 0 last-dot))
                   (cand-beg (+ typed-beg last-dot 1))
                   (cands
                    (if is-static
                        (let ((loaded (my/nav-java-load-type idx prefix-pkg buffer-file-name nil)))
                          (if loaded
                              (my/nav-java--collect-type-members
                               idx (my/nav-java-rtype-create :fqn prefix-pkg :is-type-ref t)
                               nil buffer-file-name nil t)
                            (my/nav-java--complete-package-prefix idx prefix-pkg t)))
                      (my/nav-java--complete-package-prefix idx prefix-pkg t))))
              (when cands
                (list :beg cand-beg :end pos :candidates cands)))))))))

(defun my/nav-java--find-enclosing-body-for-completion (type-obj pos)
  "Find enclosing body (BEG . END) for POS, resilient to mid-edit unclosed braces."
  (or (my/nav-java--find-enclosing-body-span type-obj pos)
      (when type-obj
        (let ((best-beg nil)
              (best-method nil))
          (dolist (m (my/nav-java-type-methods type-obj))
            (let ((bb (my/nav-java-method-body-beg m)))
              (when (and bb (< bb pos) (or (null best-beg) (> bb best-beg)))
                (setq best-beg bb best-method m))))
          (when best-beg
            (cons best-beg (max pos (or (my/nav-java-method-body-end best-method) pos))))))))

(defun my/nav-java--find-enclosing-method-for-completion (type-obj pos)
  "Find enclosing method for POS, falling back to nearest preceding method."
  (or (my/nav-java--find-enclosing-method type-obj pos)
      (when type-obj
        (let ((best-beg nil) (best-m nil))
          (dolist (m (my/nav-java-type-methods type-obj))
            (let ((bb (my/nav-java-method-body-beg m)))
              (when (and bb (< bb pos) (or (null best-beg) (> bb best-beg)))
                (setq best-beg bb best-m m))))
          best-m))))

(defun my/nav-java--package-from-file (file)
  "Guess Java package name from FILE path (fast, without reading disk)."
  (when (and (stringp file)
             (string-match "/\\(\\(?:org\\|com\\|net\\|io\\|edu\\|gov\\|de\\|java\\|javax\\|jakarta\\|acme\\)/.+\\)/[^/]+\\.java\\'" file))
    (replace-regexp-in-string "/" "." (match-string 1 file))))

(defun my/nav-java--maybe-auto-import (item)
  "Insert `import <fqn>;' in current buffer if ITEM requests `:auto-import'."
  (when-let* ((fqn (and my/nav-java-auto-import
                        (plist-get (my/nav-completion-extra item) :auto-import))))
    (let* ((unit (my/nav-get-parsed-buffer my/nav-java--backend (current-buffer)))
           (pkg (and unit (my/nav-java-unit-package unit)))
           (imports (and unit (my/nav-java-unit-imports unit)))
           (fqn-pkg (when (string-match "\\`\\(.+\\)\\.[^.]+\\'" fqn)
                      (match-string 1 fqn)))
           (already
            (or (null fqn-pkg)
                (string= fqn-pkg "java.lang")
                (and pkg (string= pkg fqn-pkg))
                (cl-some (lambda (imp)
                           (and (not (my/nav-java-import-static imp))
                                (or (string= (my/nav-java-import-fqn imp) fqn)
                                    (and (my/nav-java-import-wildcard imp)
                                         (string= (my/nav-java-import-fqn imp) fqn-pkg)))))
                         imports))))
      (unless already
        (save-excursion
          (save-restriction
            (widen)
            (cond
             (imports
              (let ((last-imp (car (last imports))))
                (goto-char (my/nav-java-import-end last-imp))
                (end-of-line)
                (insert "\nimport " fqn ";")))
             ((progn
                (goto-char (point-min))
                (re-search-forward "^[ \t]*package[ \t]+[^;]+;" nil t))
              (end-of-line)
              (insert "\n\nimport " fqn ";"))
             (t
              (goto-char (point-min))
              (insert "import " fqn ";\n\n")))))))))

(defun my/nav-java--complete-lexical (idx unit enclosing-types locals prefix)
  "Collect unqualified in-scope completion candidates matching PREFIX."
  (let ((cands '())
        (seen (make-hash-table :test 'equal))
        (origin-file (my/nav-java-unit-file unit))
        (pkg (my/nav-java-unit-package unit)))
    ;; 1. Local variables & parameters (innermost first)
    (dolist (loc locals)
      (let ((name (my/nav-java-local-name loc)))
        (unless (gethash name seen)
          (puthash name t seen)
          (let* ((rt (my/nav-java--resolve-local-rtype
                      idx loc unit enclosing-types locals 0))
                 (tstr (if rt (my/nav-java--format-rtype rt) "var")))
            (push (my/nav-completion-create
                   :label name :kind 'local
                   :detail (concat ": " tstr) :priority 5)
                  cands)))))
    ;; 2. Fields & methods of enclosing type(s) and their supertypes
    (let ((enc-depth 0))
      (dolist (et enclosing-types)
        (let* ((et-rt (my/nav-java-rtype-create :fqn (my/nav-java-type-fqn et)))
               (members (my/nav-java--collect-type-members
                         idx et-rt enclosing-types origin-file unit nil))
               (static-members (my/nav-java--collect-type-members
                                idx (my/nav-java-rtype-create
                                     :fqn (my/nav-java-type-fqn et) :is-type-ref t)
                                enclosing-types origin-file unit nil)))
          (dolist (m (append members static-members))
            (let ((lbl (my/nav-completion-label m)))
              (unless (or (member lbl '("class" "this")) (gethash lbl seen))
                (puthash lbl t seen)
                (setf (my/nav-completion-priority m)
                      (+ (or (my/nav-completion-priority m) 20) (* enc-depth 5)))
                (push m cands)))))
        (setq enc-depth (1+ enc-depth))))
    ;; 3. Static imports
    (dolist (imp (my/nav-java-unit-imports unit))
      (when (my/nav-java-import-static imp)
        (let ((ifqn (my/nav-java-import-fqn imp)))
          (cond
           ((my/nav-java-import-wildcard imp)
            (dolist (m (my/nav-java--collect-type-members
                        idx (my/nav-java-rtype-create :fqn ifqn :is-type-ref t)
                        enclosing-types origin-file unit nil))
              (let ((lbl (my/nav-completion-label m)))
                (unless (or (member lbl '("class" "this")) (gethash lbl seen))
                  (puthash lbl t seen)
                  (setf (my/nav-completion-priority m) 25)
                  (push m cands)))))
           ((string-match "\\`\\(.+\\)\\.\\([^.]+\\)\\'" ifqn)
            (let ((mname (match-string 2 ifqn))
                  (owner (match-string 1 ifqn)))
              (unless (gethash mname seen)
                (puthash mname t seen)
                (push (my/nav-completion-create
                       :label mname :kind 'method
                       :source (my/nav-java--simple-fqn owner)
                       :priority 25)
                      cands))))))))
    ;; 4. Type parameters on enclosing types
    (dolist (et enclosing-types)
      (dolist (tp (my/nav-java-type-type-params et))
        (let ((tname (my/nav-java-tparam-name tp)))
          (unless (gethash tname seen)
            (puthash tname t seen)
            (push (my/nav-completion-create
                   :label tname :kind 'type :detail "type param" :priority 30)
                  cands)))))
    ;; 5. Explicitly imported types, same-file types, same-package types
    (dolist (tp (my/nav-java-unit-all-types unit))
      (let ((tname (my/nav-java-type-name tp)))
        (unless (gethash tname seen)
          (puthash tname t seen)
          (push (my/nav-completion-create
                 :label tname :kind 'type :source pkg :priority 32)
                cands))))
    (dolist (imp (my/nav-java-unit-imports unit))
      (when (and (not (my/nav-java-import-static imp))
                 (not (my/nav-java-import-wildcard imp)))
        (let* ((ifqn (my/nav-java-import-fqn imp))
               (simple (my/nav-java--simple-fqn ifqn))
               (ipkg (when (string-match "\\`\\(.+\\)\\.[^.]+\\'" ifqn)
                       (match-string 1 ifqn))))
          (unless (gethash simple seen)
            (puthash simple t seen)
            (push (my/nav-completion-create
                   :label simple :kind 'type :source ipkg :priority 35)
                  cands)))))
    (when (and pkg (not (string-empty-p pkg)))
      (dolist (c (my/nav-java--complete-package-prefix idx pkg nil))
        (let ((lbl (my/nav-completion-label c)))
          (unless (gethash lbl seen)
            (puthash lbl t seen)
            (setf (my/nav-completion-priority c) 38)
            (push c cands)))))
    ;; 6. Standard `java.lang.*' classes
    (maphash (lambda (cls _)
               (unless (gethash cls seen)
                 (puthash cls t seen)
                 (push (my/nav-completion-create
                        :label cls :kind 'type :source "java.lang" :priority 45)
                       cands)))
             my/nav-java--java-lang-classes)
    ;; 7. Workspace types matching prefix (with auto-import!) when prefix >= 2 chars
    ;;    or starts with an uppercase letter.
    (when (and idx
               (or (>= (length prefix) 2)
                   (and (= (length prefix) 1)
                        (let ((c (aref prefix 0))) (and (>= c ?A) (<= c ?Z))))))
      (let ((case-fold-search t)
            (re (regexp-quote prefix))
            (added 0))
        (maphash
         (lambda (simple files)
           (when (and (< added 250)
                      (not (gethash simple seen))
                      (string-match-p re simple))
             (let* ((ranked (my/nav-java--rank-candidate-files files origin-file))
                    (best-file (car ranked))
                    (guess-pkg (or (my/nav-java--package-from-file best-file)
                                   (when-let* ((u (my/nav-java--get-unit best-file)))
                                     (my/nav-java-unit-package u))))
                    (fqn (if guess-pkg (concat guess-pkg "." simple) simple)))
               (puthash simple t seen)
               (setq added (1+ added))
               (push (my/nav-completion-create
                      :label simple :kind 'type
                      :source guess-pkg :priority 60
                      :extra (when guess-pkg (list :auto-import fqn)))
                     cands))))
         (my/nav-java-index-by-name idx))))
    cands))

(defun my/nav-java-complete-at-point (idx)
  "Compute semantic Java completion candidates at `(point)' using workspace IDX.
Returns plist (:beg BEG :end END :candidates LIST :exit-fn FN) or nil."
  (let ((pos (point)))
    ;; 1. Import line completion
    (or (my/nav-java--complete-import-line idx pos)
        ;; 2. Code completion inside buffer
        (let* ((unit (my/nav-get-parsed-buffer my/nav-java--backend (current-buffer)))
               (ident-beg (save-excursion
                            (skip-chars-backward "[:alnum:]_$")
                            (point)))
               (prefix (buffer-substring-no-properties ident-beg pos))
               ;; Inspect punctuation immediately before IDENT-BEG (skipping whitespace)
               (sep-info (save-excursion
                           (goto-char ident-beg)
                           (skip-chars-backward " \t\r\n")
                           (cond
                            ((and (>= (- (point) 2) (point-min))
                                  (string= (buffer-substring-no-properties (- (point) 2) (point)) "::"))
                             (cons 'method-ref (- (point) 2)))
                            ((and (> (point) (point-min))
                                  (= (char-before) ?.))
                             (cons 'dot (1- (point))))
                            (t nil)))))
          (when unit
            (let* ((enclosing-types (my/nav-java--find-enclosing-types unit pos))
                   (innermost-type (car enclosing-types))
                   (enclosing-method (my/nav-java--find-enclosing-method-for-completion
                                      innermost-type pos))
                   (body-span (my/nav-java--find-enclosing-body-for-completion
                               innermost-type pos))
                   (param-locals
                    (when enclosing-method
                      (mapcar (lambda (p)
                                (my/nav-java-local-create
                                 :name (my/nav-java-param-name p)
                                 :typeref (my/nav-java-param-type p)
                                 :pos (my/nav-java-param-pos p)))
                              (my/nav-java-method-params enclosing-method))))
                   (lex-end (if sep-info (cdr sep-info) ident-beg))
                   (tv (when (and body-span (< (car body-span) lex-end))
                         (my/nav-java--lex-region (car body-span) lex-end)))
                   (body-locals (when tv
                                  (my/nav-java--extract-locals-from-tokens tv lex-end)))
                   (locals (if (and tv (> (length tv) 0))
                               (my/nav-java--infer-untyped-lambda-locals
                                idx tv (1- (length tv)) unit enclosing-types
                                (append body-locals param-locals))
                             (append body-locals param-locals)))
                   (origin-file (my/nav-java-unit-file unit)))
              (cond
               ;; A. Member completion (`receiver.<prefix>') or method ref (`receiver::<prefix>')
               (sep-info
                (let* ((is-mref (eq (car sep-info) 'method-ref))
                       (sep-pos (cdr sep-info))
                       (expr-tv (or tv
                                    (my/nav-java--lex-region
                                     (max (point-min) (- sep-pos 512)) sep-pos)))
                       (steps (when (and expr-tv (> (length expr-tv) 0))
                                (my/nav-java--tv-parse-chain-ending-at
                                 expr-tv (1- (length expr-tv)))))
                       (eval-res (when steps
                                   (my/nav-java--eval-chain
                                    idx steps unit enclosing-types locals 0)))
                       (recv-rt (plist-get eval-res :rtype))
                       (cands
                        (cond
                         (recv-rt
                          (my/nav-java--collect-type-members
                           idx recv-rt enclosing-types origin-file unit is-mref))
                         ;; Package prefix (e.g. `org.eclipse.ui.<Ctrl+Space>')
                         ((and (not is-mref) steps)
                          (let ((pkg-parts
                                 (cl-loop for st in steps
                                          for k = (plist-get st :kind)
                                          if (memq k '(ident field))
                                          collect (plist-get st :name)
                                          else return nil)))
                            (when pkg-parts
                              (my/nav-java--complete-package-prefix
                               idx (string-join pkg-parts ".") t)))))))
                  (when cands
                    (list :beg ident-beg :end pos :candidates cands))))
               ;; B. Unqualified / lexical scope completion
               (t
                (let ((cands (my/nav-java--complete-lexical
                              idx unit enclosing-types locals prefix)))
                  (when cands
                    (list :beg ident-beg :end pos :candidates cands
                          :exit-fn #'my/nav-java--maybe-auto-import)))))))))))

;;; ----------------------------------------------------------------------------
;;; 12. Backend Registration
;;; ----------------------------------------------------------------------------

(setq my/nav-java--backend
      (my/nav-register-backend
       (my/nav-backend-create
        :name 'java
        :modes '(java-mode java-ts-mode)
        :extensions '("java")
        :index-builder #'my/nav-java-build-index
        :index-update-file #'my/nav-java-update-index-file
        :parse-file #'my/nav-java-parse-file-or-buffer
        :resolve-at-point #'my/nav-java-resolve-at-point
        :complete-at-point #'my/nav-java-complete-at-point
        :identifier-at-point #'my/nav-java-identifier-at-point
        :workspace-symbols #'my/nav-java-workspace-symbols
        :index-stats #'my/nav-java-index-stats)))

(provide 'code-nav-java)
;;; code-nav-java.el ends here
