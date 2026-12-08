;;; code-nav-tests.el --- Tests for semantic code navigation (code-nav + Java) -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defvar my/auto-install-packages nil)
(load (expand-file-name "../init.el" (file-name-directory load-file-name)) nil 'nomessage)

;;; ----------------------------------------------------------------------------
;;; Helpers
;;; ----------------------------------------------------------------------------

(defun my/nav-test--write-file (root relpath content)
  "Write CONTENT to ROOT/RELPATH, creating parent directories."
  (let ((path (expand-file-name relpath root)))
    (make-directory (file-name-directory path) t)
    (with-temp-file path
      (insert content))
    path))

(defun my/nav-test--resolve-at (idx file probe &optional offset)
  "Open FILE in a temp buffer with `java-mode', place point on PROBE, and resolve."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((buffer-file-name file))
      (java-mode)
      (goto-char (point-min))
      (should (search-forward probe nil t))
      (backward-char (or offset 2))
      (my/nav-java-resolve-at-point idx))))

;;; ----------------------------------------------------------------------------
;;; 1. Lexer & Recursive-Descent Parser Tests
;;; ----------------------------------------------------------------------------

(ert-deftest my/nav-java-parser-complex-constructs ()
  "Parser handles comments, text blocks, nested generics, records, enums, and multi-fields."
  (let ((src (concat
              "package com.example.demo;\n"
              "import java.util.*;\n"
              "import static java.lang.Math.max;\n"
              "/* class FakeInBlockComment { void nope() {} } */\n"
              "// class FakeInLineComment { void nope2() {} }\n"
              "@SuppressWarnings({\"unchecked\", \"rawtypes\"})\n"
              "public class Complex<T extends Comparable<T>, U> extends Base<List<Map<String, T>>> implements IfaceA, IfaceB<U> {\n"
              "    private static final String TEXT = \"\"\"\n"
              "        class FakeInTextBlock { void nope3() {} }\n"
              "        \"\"\";\n"
              "    private int a = 1, b[] = new int[2];\n"
              "    public Complex(String name) {}\n"
              "    public <R> Map<String, List<R>> transform(List<@NonNull T> items, Object... rest) {\n"
              "        return null;\n"
              "    }\n"
              "    public enum Mode { FAST(1), SLOW(2); private final int speed; Mode(int s) { this.speed = s; } }\n"
              "    public record Pair<A, B>(A first, B second) {}\n"
              "}\n")))
    (with-temp-buffer
      (insert src)
      (let* ((unit (my/nav-java-parse-current-buffer nil))
             (top (car (my/nav-java-unit-types unit)))
             (fields (my/nav-java-type-fields top))
             (methods (my/nav-java-type-methods top))
             (nested (my/nav-java-type-nested-types top)))
        (should (equal (my/nav-java-unit-package unit) "com.example.demo"))
        (should (= 2 (length (my/nav-java-unit-imports unit))))
        (should (my/nav-java-import-wildcard (nth 0 (my/nav-java-unit-imports unit))))
        (should (my/nav-java-import-static (nth 1 (my/nav-java-unit-imports unit))))
        (should (equal (my/nav-java-type-fqn top) "com.example.demo.Complex"))
        (should (= 2 (length (my/nav-java-type-type-params top))))
        ;; Verify nested generics `Base<List<Map<String, T>>>' parsed intact
        (let* ((ext (car (my/nav-java-type-extends top)))
               (arg1 (car (my/nav-java-typeref-args ext)))
               (arg2 (car (my/nav-java-typeref-args arg1))))
          (should (equal (my/nav-java-typeref-name ext) "Base"))
          (should (equal (my/nav-java-typeref-name arg1) "List"))
          (should (equal (my/nav-java-typeref-name arg2) "Map"))
          (should (= 2 (length (my/nav-java-typeref-args arg2)))))
        ;; Verify fields including multi-declarator `a, b[]'
        (should (equal (mapcar #'my/nav-java-field-name fields) '("TEXT" "a" "b")))
        (should (= 1 (my/nav-java-typeref-array-dims
                      (my/nav-java-field-type (nth 2 fields)))))
        ;; Verify constructor and generic varargs method
        (should (= 2 (length methods)))
        (let ((ctor (nth 0 methods))
              (meth (nth 1 methods)))
          (should (my/nav-java-method-is-constructor ctor))
          (should (equal (my/nav-java-method-name meth) "transform"))
          (should (= 2 (length (my/nav-java-method-params meth))))
          (should (my/nav-java-param-varargs (nth 1 (my/nav-java-method-params meth)))))
        ;; Verify nested enum & record synthesis
        (should (= 2 (length nested)))
        (let ((enum-t (nth 0 nested))
              (rec-t (nth 1 nested)))
          (should (eq (my/nav-java-type-kind enum-t) 'enum))
          (should (cl-find "FAST" (my/nav-java-type-fields enum-t)
                           :key #'my/nav-java-field-name :test #'string=))
          (should (eq (my/nav-java-type-kind rec-t) 'record))
          (should (cl-find "first" (my/nav-java-type-methods rec-t)
                           :key #'my/nav-java-method-name :test #'string=))
          (should (cl-find "second" (my/nav-java-type-methods rec-t)
                           :key #'my/nav-java-method-name :test #'string=)))))))

;;; ----------------------------------------------------------------------------
;;; 2. Semantic Resolution: Chained Calls, Generics, Var, Lambdas, Overloads
;;; ----------------------------------------------------------------------------

(ert-deftest my/nav-java-semantic-chained-generics-var-overloads ()
  "End-to-end semantic resolution across multi-root workspace without network."
  (let* ((tmp (make-temp-file "code-nav-test-" t))
         (root-a (expand-file-name "repoA" tmp))
         (root-b (expand-file-name "repoB" tmp))
         (my/nav-java-jdk-fetch-online nil))
    (unwind-protect
        (let* ((_base
                (my/nav-test--write-file
                 root-a "bundles/core/src/acme/core/BasePart.java"
                 "package acme.core;\npublic interface BasePart {\n  Label getLabel();\n}\n"))
               (_label
                (my/nav-test--write-file
                 root-a "bundles/core/src/acme/core/Label.java"
                 "package acme.core;\npublic class Label {\n  public void render(String text) {}\n  public void render(int code) {}\n  public void render(String text, int flags) {}\n  public Label trim() { return this; }\n}\n"))
               (_widget
                (my/nav-test--write-file
                 root-a "bundles/core/src/acme/core/Widget.java"
                 "package acme.core;\npublic class Widget implements BasePart {\n  @Override public Label getLabel() { return new Label(); }\n  public void activate() {}\n}\n"))
               (_box
                (my/nav-test--write-file
                 root-a "bundles/core/src/acme/core/Box.java"
                 "package acme.core;\npublic class Box<E> {\n  public E get(int i) { return null; }\n  public <R> Box<R> map(Mapper<E, R> fn) { return null; }\n  public E first() { return null; }\n}\n"))
               (_mapper
                (my/nav-test--write-file
                 root-a "bundles/core/src/acme/core/Mapper.java"
                 "package acme.core;\npublic interface Mapper<T, R> { R apply(T in); }\n"))
               (_ctx
                (my/nav-test--write-file
                 root-a "bundles/core/src/acme/core/ServiceContext.java"
                 "package acme.core;\npublic interface ServiceContext {\n  <T> T getService(Class<T> cls);\n}\n"))
               (_svc
                (my/nav-test--write-file
                 root-b "eclipseui/acme/ui/EditorService.java"
                 "package acme.ui;\nimport acme.core.Box;\nimport acme.core.Widget;\npublic class EditorService {\n  public Box<Widget> getWidgets() { return new Box<>(); }\n  public static EditorService current() { return new EditorService(); }\n}\n"))
               (client
                (my/nav-test--write-file
                 root-b "eclipseui/acme/ui/Client.java"
                 (concat
                  "package acme.ui;\n"
                  "import acme.core.Label;\n"
                  "import acme.core.ServiceContext;\n"
                  "import acme.core.Widget;\n"
                  "import static acme.ui.EditorService.current;\n"
                  "public class Client {\n"
                  "  void run(ServiceContext ctx, Object raw, Widget[] arr) {\n"
                  "    EditorService.current().getWidgets().get(0).getLabel().trim().render(\"ok\");\n"
                  "    EditorService.current().getWidgets().get(0).getLabel().render(42);\n"
                  "    EditorService.current().getWidgets().get(0).getLabel().render(\"ok\", 1);\n"
                  "    var svc = ctx.getService(EditorService.class);\n"
                  "    svc.getWidgets().map(w -> w.getLabel()).first().trim();\n"
                  "    if (raw instanceof Widget pat) { pat.activate(); }\n"
                  "    ((Widget) raw).activate();\n"
                  "    arr[0].activate();\n"
                  "    current().getWidgets();\n"
                  "    { int x = 1; }\n"
                  "    Widget x = new Widget();\n"
                  "    x.activate();\n"
                  "  }\n"
                  "}\n")))
               (idx (my/nav-java-build-index (list root-a root-b))))
          ;; 1. Multi-hop chained call across repoB -> repoA with generics & inheritance
          (let ((l1 (my/nav-test--resolve-at idx client "current().getWidgets"))
                (l2 (my/nav-test--resolve-at idx client "get(0).getLabel"))
                (l3 (my/nav-test--resolve-at idx client "getLabel().trim"))
                (l4 (my/nav-test--resolve-at idx client "trim().render(\"ok\")" 7))
                (l5 (my/nav-test--resolve-at idx client "render(42)" 5))
                (l6 (my/nav-test--resolve-at idx client "render(\"ok\", 1)" 10)))
            (should (equal (my/nav-location-summary (car l1)) "acme.ui.EditorService.getWidgets()"))
            (should (equal (my/nav-location-summary (car l2)) "acme.core.Widget.getLabel()"))
            (should (equal (my/nav-location-summary (car l3)) "acme.core.Label.trim()"))
            ;; Overload disambiguation by argument type & arity!
            (should (equal (my/nav-location-summary (car l4)) "acme.core.Label.render(String text)"))
            (should (equal (my/nav-location-summary (car l5)) "acme.core.Label.render(int code)"))
            (should (equal (my/nav-location-summary (car l6)) "acme.core.Label.render(String text, int flags)")))
          ;; 2. `var' + `<T> T getService(Class<T>)' + untyped lambda param + lambda return type!
          (let ((lam-in (my/nav-test--resolve-at idx client "w.getLabel"))
                (lam-out (my/nav-test--resolve-at idx client "first().trim")))
            (should (equal (my/nav-location-summary (car lam-in)) "acme.core.Widget.getLabel()"))
            (should (equal (my/nav-location-summary (car lam-out)) "acme.core.Label.trim()")))
          ;; 3. `instanceof` pattern, cast, array indexing, static import, block scoping
          (dolist (probe '("pat.activate" "((Widget) raw).activate" "arr[0].activate" "x.activate"))
            (let ((res (my/nav-test--resolve-at idx client probe)))
              (should (equal (my/nav-location-summary (car res)) "acme.core.Widget.activate()"))))
          (let ((st (my/nav-test--resolve-at idx client "current().getWidgets();" 15)))
            (should (equal (my/nav-location-summary (car st)) "acme.ui.EditorService.current()")))
          ;; 4. Import navigation
          (let ((imp (my/nav-test--resolve-at idx client "import acme.core.Widget")))
            (should (equal (my/nav-location-summary (car imp)) "acme.core.Widget"))))
      (delete-directory tmp t))))

;;; ----------------------------------------------------------------------------
;;; 3. Online JDK Source Fetcher & Read-Only Cache Tests (Mocked HTTP)
;;; ----------------------------------------------------------------------------

(ert-deftest my/nav-java-jdk-module-mapping-and-cache ()
  "JDK sources are mapped to OpenJDK modules, fetched once, cached read-only, and parsed."
  (should (equal (my/nav-java-jdk-module-for-package "java.lang") "java.base"))
  (should (equal (my/nav-java-jdk-module-for-package "java.util.stream") "java.base"))
  (should (equal (my/nav-java-jdk-module-for-package "java.util.logging") "java.logging"))
  (should (equal (my/nav-java-jdk-module-for-package "java.net.http") "java.net.http"))
  (should (equal (my/nav-java-jdk-module-for-package "java.sql") "java.sql"))
  (should (equal (my/nav-java-jdk-module-for-package "javax.swing") "java.desktop"))
  (should-not (my/nav-java-jdk-module-for-package "org.eclipse.ui"))

  (let* ((tmp-cache (make-temp-file "code-nav-jdk-cache-" t))
         (my/nav-cache-dir (file-name-as-directory tmp-cache))
         (my/nav-java-jdk-fetch-online t)
         (my/nav-java--jdk-missing-cache (make-hash-table :test 'equal))
         (fetch-count 0)
         (fake-string-java
          "package java.lang;\npublic final class String {\n  public String toLowerCase() { return this; }\n}\n"))
    (unwind-protect
        (cl-letf (((symbol-function 'my/nav-java--http-fetch-text)
                   (lambda (url)
                     (cl-incf fetch-count)
                     (when (string-suffix-p "/java.base/share/classes/java/lang/String.java" url)
                       fake-string-java))))
          (let ((path1 (my/nav-java-fetch-jdk-source "java.lang.String"))
                (path2 (my/nav-java-fetch-jdk-source "java.lang.String")))
            (should (stringp path1))
            (should (equal path1 path2))
            (should (file-readable-p path1))
            ;; Second lookup must hit disk cache, not HTTP!
            (should (= fetch-count 1))
            ;; Resolve `"hello".toLowerCase()` into the cached read-only JDK file
            (let ((idx (my/nav-java-build-index nil)))
              (with-temp-buffer
                (insert "class T { void m() { \"hello\".toLowerCase(); } }\n")
                (java-mode)
                (goto-char (point-min))
                (search-forward "toLowerCase")
                (backward-char 2)
                (let ((locs (my/nav-java-resolve-at-point idx)))
                  (should (= 1 (length locs)))
                  (should (equal (my/nav-location-file (car locs)) path1))
                  (should (my/nav-location-readonly (car locs)))
                  (should (equal (my/nav-location-summary (car locs))
                                 "java.lang.String.toLowerCase()"))))))
          ;; 404 negative caching: missing JDK class only attempts network once
          (let ((before fetch-count))
            (should-not (my/nav-java-fetch-jdk-source "java.lang.DoesNotExistAtAll"))
            (let ((after-first fetch-count))
              (should (> after-first before))
              (should-not (my/nav-java-fetch-jdk-source "java.lang.DoesNotExistAtAll"))
              (should (= fetch-count after-first)))))
      (delete-directory tmp-cache t))))

;;; ----------------------------------------------------------------------------
;;; 4. F3 & Command Palette Integration Tests
;;; ----------------------------------------------------------------------------

(ert-deftest my/nav-f3-dispatches-to-code-nav-in-java-buffers ()
  "F3 calls `my/nav-goto-definition' in Java buffers, while preserving URL opening."
  (let ((nav-called 0)
        (browse-url-arg nil)
        (xref-called 0))
    (cl-letf (((symbol-function 'my/nav-goto-definition)
               (lambda () (cl-incf nav-called)))
              ((symbol-function 'browse-url)
               (lambda (u &rest _args) (setq browse-url-arg u)))
              ((symbol-function 'xref-find-definitions)
               (lambda (&rest _args) (interactive) (cl-incf xref-called))))
      (with-temp-buffer
        (insert "// See https://example.org/docs\nclass A { void foo() { foo(); } }\n")
        (java-mode)
        ;; On Java identifier -> invokes semantic navigation
        (goto-char (point-min))
        (search-forward "foo();")
        (backward-char 4)
        (my/open-file-or-definition)
        (should (= nav-called 1))
        (should (= xref-called 0))
        ;; On HTTPS URL in comment -> opens browser
        (goto-char (point-min))
        (search-forward "https://")
        (my/open-file-or-definition)
        (should (equal browse-url-arg "https://example.org/docs"))
        (should (= nav-called 1)))
      ;; Non-Java buffer -> falls back to normal behavior (not Java nav)
      (with-temp-buffer
        (insert "plainSymbol")
        (fundamental-mode)
        (goto-char (point-min))
        (cl-letf (((symbol-function 'my/file-at-point) (lambda () nil)))
          (my/open-file-or-definition))
        (should (= nav-called 1))
        (should (= xref-called 1))))))

(ert-deftest my/nav-commands-registered-in-palette-and-xref ()
  "Code navigation and completion commands are registered in palette, xref, and CAPF."
  (should (rassq 'my/nav-goto-definition my/command-list))
  (should (rassq 'my/nav-find-type my/command-list))
  (should (rassq 'my/nav-complete my/command-list))
  (should (rassq 'my/nav-rebuild-index my/command-list))
  (should (rassq 'my/nav-add-workspace-root my/command-list))
  (should (rassq 'my/nav-status my/command-list))
  (with-temp-buffer
    (java-mode)
    (should (eq (my/nav-xref-backend) 'my-code-nav))
    (should (memq 'my/nav-xref-backend xref-backend-functions))
    (should (memq 'my/nav-completion-at-point completion-at-point-functions))
    (should (eq completion-in-region-function #'my/nav-completion-in-region))
    (should (eq (key-binding (kbd "C-SPC")) #'completion-at-point))
    (should (eq (key-binding (kbd "C-@")) #'completion-at-point))))

;;; ----------------------------------------------------------------------------
;;; 5. Semantic Java Code Completion Tests (`Ctrl+Space' / CAPF)
;;; ----------------------------------------------------------------------------

(ert-deftest my/nav-java-completion-chains-generics-visibility-and-auto-import ()
  "Completion supports dot chains, generics, visibility, method refs, imports, parens, and auto-import."
  (let* ((tmp (make-temp-file "code-nav-comp-" t))
         (root (expand-file-name "proj" tmp))
         (my/nav-java-jdk-fetch-online nil)
         (my/nav-java-auto-import t))
    (unwind-protect
        (let* ((_widget
                (my/nav-test--write-file
                 root "src/acme/ui/Widget.java"
                 (concat "package acme.ui;\n"
                         "public class Widget {\n"
                         "  public static final String KIND = \"W\";\n"
                         "  private int secret;\n"
                         "  public String title;\n"
                         "  public void activate() {}\n"
                         "  public void resize(int w, int h) {}\n"
                         "  private void hiddenHelper() {}\n"
                         "  public static Widget create() { return new Widget(); }\n"
                         "}\n")))
               (_box
                (my/nav-test--write-file
                 root "src/acme/core/Box.java"
                 (concat "package acme.core;\n"
                         "public class Box<E> {\n"
                         "  public E get(int idx) { return null; }\n"
                         "}\n")))
               (_extra
                (my/nav-test--write-file
                 root "src/acme/extra/SpecialHelper.java"
                 "package acme.extra;\npublic class SpecialHelper {}\n"))
               (idx (my/nav-java-build-index (list root))))
          ;; 1. Chained dot completion with generics substitution & private filtering
          (with-temp-buffer
            (insert "package acme.app;\n"
                    "import acme.core.Box;\n"
                    "import acme.ui.Widget;\n"
                    "public class App {\n"
                    "  void run(Box<Widget> box) {\n"
                    "    box.get(0).\n"
                    "  }\n"
                    "}\n")
            (let ((buffer-file-name (expand-file-name "src/acme/app/App.java" root)))
              (java-mode)
              (goto-char (point-min))
              (search-forward "box.get(0).")
              (let* ((spec (my/nav-java-complete-at-point idx))
                     (cands (plist-get spec :candidates))
                     (by-lbl (let ((h (make-hash-table :test 'equal)))
                               (dolist (c cands) (puthash (my/nav-completion-label c) c h))
                               h)))
                (should (gethash "activate" by-lbl))
                (should (eq (my/nav-completion-append-parens (gethash "activate" by-lbl)) 'empty))
                (should (gethash "resize" by-lbl))
                (should (eq (my/nav-completion-append-parens (gethash "resize" by-lbl)) 'args))
                (should (gethash "title" by-lbl))
                ;; Private & static members must NOT appear on instance receiver of another class
                (should-not (gethash "secret" by-lbl))
                (should-not (gethash "hiddenHelper" by-lbl))
                (should-not (gethash "create" by-lbl)))))
          ;; 2. Static completion on type reference `Widget.' & method ref `Widget::'
          (with-temp-buffer
            (insert "package acme.app;\n"
                    "import acme.ui.Widget;\n"
                    "public class App2 {\n"
                    "  void run() {\n"
                    "    Widget.;\n"
                    "    var r = Widget::;\n"
                    "  }\n"
                    "}\n")
            (java-mode)
            (goto-char (point-min))
            (search-forward "Widget.")
            (let* ((spec (my/nav-java-complete-at-point idx))
                   (labels (mapcar #'my/nav-completion-label (plist-get spec :candidates))))
              (should (member "create" labels))
              (should (member "KIND" labels))
              (should (member "class" labels))
              (should-not (member "activate" labels)))
            (goto-char (point-min))
            (search-forward "Widget::")
            (let* ((spec (my/nav-java-complete-at-point idx))
                   (cands (plist-get spec :candidates))
                   (act (cl-find "activate" cands :key #'my/nav-completion-label :test #'string=)))
              (should act)
              (should-not (my/nav-completion-append-parens act))
              (should (cl-find "new" cands :key #'my/nav-completion-label :test #'string=))))
          ;; 3. Generic return type shown substituted on `box.get`
          (with-temp-buffer
            (insert "package acme.app;\n"
                    "import acme.core.Box;\n"
                    "import acme.ui.Widget;\n"
                    "public class App3 {\n"
                    "  void run(Box<Widget> box) {\n"
                    "    box.get\n"
                    "  }\n"
                    "}\n")
            (java-mode)
            (goto-char (point-min))
            (search-forward "box.get")
            (let* ((spec (my/nav-java-complete-at-point idx))
                   (get-c (cl-find "get" (plist-get spec :candidates)
                                   :key #'my/nav-completion-label :test #'string=)))
              (should get-c)
              (should (string-match-p ": Widget\\'" (my/nav-completion-detail get-c)))))
          ;; 4. Import line completion
          (with-temp-buffer
            (insert "package acme.app;\nimport acme.ui.\n")
            (java-mode)
            (goto-char (point-min))
            (search-forward "import acme.ui.")
            (let* ((spec (my/nav-java-complete-at-point idx))
                   (labels (mapcar #'my/nav-completion-label (plist-get spec :candidates))))
              (should (member "Widget" labels))))
          ;; 5. End-to-end CAPF insertion: parens placement + auto-import
          (with-temp-buffer
            (insert "package acme.app;\n\npublic class App4 {\n  void run() {\n    SpecialHel\n  }\n}\n")
            (java-mode)
            (let ((my/nav-workspace-roots (list root)))
              (clrhash my/nav--indexes)
              (goto-char (point-min))
              (search-forward "SpecialHel")
              (completion-at-point)
              (should (string-match-p "import acme\\.extra\\.SpecialHelper;" (buffer-string)))
              (should (string-match-p "SpecialHelper" (buffer-string)))))
          ;; 6. End-to-end CAPF method paren placement (0-arg vs multi-arg)
          (with-temp-buffer
            (insert "package acme.app;\nimport acme.ui.Widget;\n"
                    "public class App5 {\n  void run(Widget w) {\n"
                    "    w.act\n    w.res\n  }\n}\n")
            (java-mode)
            (let ((my/nav-workspace-roots (list root)))
              (clrhash my/nav--indexes)
              (goto-char (point-min))
              (search-forward "w.act")
              (completion-at-point)
              (should (looking-back "w\\.activate()" (line-beginning-position)))
              (goto-char (point-min))
              (search-forward "w.res")
              (completion-at-point)
              (should (looking-back "w\\.resize(" (line-beginning-position)))
              (should (eq (char-after) ?\)))))
          ;; 7. Regression: `completing-read' must NOT inherit outer `completion-extra-properties'
          (with-temp-buffer
            (insert "package acme.app;\nimport acme.ui.Widget;\n"
                    "public class App6 {\n  void run(Widget w) {\n"
                    "    w.\n  }\n}\n")
            (java-mode)
            (let ((my/nav-workspace-roots (list root))
                  (extra-props-during-read :unset))
              (clrhash my/nav--indexes)
              (goto-char (point-min))
              (search-forward "w.")
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (&rest _args)
                           (setq extra-props-during-read completion-extra-properties)
                           "resize")))
                (completion-at-point))
              (should-not extra-props-during-read)
              (should (looking-back "w\\.resize(" (line-beginning-position)))
              (should (eq (char-after) ?\))))))
      (clrhash my/nav--indexes)
      (delete-directory tmp t))))

(provide 'code-nav-tests)
;;; code-nav-tests.el ends here
