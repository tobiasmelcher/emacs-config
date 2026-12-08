# Plan: Indexing & Navigating Eclipse / Maven JAR Sources (and Binary JARs)

> **Status:** Planned (not yet implemented)  
> **Scope:** Extend `code-nav.el` and `code-nav-java.el` to index, navigate (`F3` / `Ctrl+Click`), and complete (`Ctrl+Space`) types and members packaged inside JAR archives — prioritizing Eclipse OSGi source JARs and Maven `*-sources.jar`, with an optional Phase 2 fallback for binary `.class`-only JARs.

---

## 1. Motivation & Goals

In Eclipse development (e.g. `eclipse.platform`, `eclipse.platform.ui`), many referenced types live outside the locally checked-out Git repositories — for example SWT (`org.eclipse.swt.*`), OSGi (`org.osgi.framework.*`), EMF, Jakarta annotations, or other target-platform bundles installed in an Eclipse installation or p2 bundle pool.

Eclipse typically distributes each plugin as a pair of JARs:
1. **Binary bundle JAR:** `org.eclipse.osgi_3.21.0.v20240717-2103.jar` (contains `.class` files)
2. **Source bundle JAR:** `org.eclipse.osgi.source_3.21.0.v20240717-2103.jar` (contains matching `.java` files)

### Goals
- **Zero external Emacs packages** and **no `TAGS` files** (consistent with `code-nav.el` and `code-nav-java.el`).
- **Fast indexing** across hundreds or thousands of JARs (e.g. an entire Eclipse `plugins/` or `~/.p2/pool/plugins/` directory) with persistent on-disk index caching.
- **Full semantic navigation & completion into source JARs**: chained calls, generics, `var`, lambdas, overloads, `import` completion, `Open Type`, and navigating *from* a source-JAR file into other JARs, workspace files, or JDK sources.
- **Read-only presentation** of extracted JAR sources, reusing the existing `~/.emacs.d/nav-cache/` read-only hook.
- **Graceful Phase 2 fallback** for binary-only JARs (when no matching source JAR is installed) so chained calls across binary dependencies do not break.

### Non-Goals
- Full bytecode decompilation of method bodies (signatures/declarations via `javap` are sufficient for binary-only JARs).
- Full OSGi/Maven dependency-graph resolution (`Require-Bundle` / `Import-Package` version ranges); lightweight deterministic ranking (workspace > highest matching bundle version) is sufficient and fast.

---

## 2. Eclipse & Maven JAR Conventions to Support

| Format | Typical Filename | Entry Layout | Notes |
|---|---|---|---|
| **Eclipse OSGi source bundle** | `<bsn>.source_<version>.jar` | `org/eclipse/.../Foo.java` or `<root>/org/eclipse/.../Foo.java` | `META-INF/MANIFEST.MF` contains `Eclipse-SourceBundle: <bsn>;version="...";roots:="..."`. Default root is `.`; if `roots:=` lists subdirectories (e.g. `src,lib/`), strip those prefixes when computing FQNs. |
| **Maven / Gradle source JAR** | `<artifact>-<version>-sources.jar` | `org/example/Foo.java` | Common in `~/.m2/repository/` and `~/.gradle/caches/`. |
| **Combined JAR** | `<name>.jar` | Both `.java` and `.class` entries | Treat `.java` entries as source entries automatically. |
| **Binary-only JAR (Phase 2)** | `<bsn>_<version>.jar` or `<artifact>-<version>.jar` | `org/eclipse/.../Foo.class` | Paired with matching source JAR when present; otherwise indexed as binary fallback. |

### Configuration Interface
Add user-customizable variables (overridable in `~/.emacs.d/local.el` or via interactive commands):

```elisp
(defcustom my/nav-java-jar-roots nil
  "Directories scanned recursively for JAR files (e.g. Eclipse plugins/,
~/.p2/pool/plugins/, or target-platform directories)."
  :type '(repeat directory)
  :group 'my/nav-java)

(defcustom my/nav-java-jar-files nil
  "Explicit list of individual .jar files to index in addition to `my/nav-java-jar-roots'."
  :type '(repeat file)
  :group 'my/nav-java)

(defcustom my/nav-java-jar-index-binary t
  "When non-nil (Phase 2), index `.class' entries from JARs that lack a source JAR."
  :type 'boolean
  :group 'my/nav-java)
```

Example `~/.emacs.d/local.el` configuration:
```elisp
(setq my/nav-java-jar-roots
      '("~/eclipse/plugins"
        "~/.p2/pool/plugins"))
```

---

## 3. Architecture & Technical Design

### 3.1 Pure-Elisp ZIP Central Directory Reader (Zero Subprocesses)

JAR files are standard ZIP archives, and GNU Emacs 29/30 includes **C-level `zlib-decompress-region`** (`(zlib-available-p)` is `t`). Instead of spawning hundreds of `jar tf` / `unzip` subprocesses:

1. **Central Directory Scanner (`my/nav-java--zip-list-entries`):**
   - Read only the tail of each `.jar` file (last 64 KB via `insert-file-contents-literally` with `BEG`/`END` byte offsets) to locate the ZIP End-of-Central-Directory record (`PK\x05\x06`).
   - Read the Central Directory (`PK\x01\x02` records) in a single literal read.
   - Extract per entry:
     - `name` (UTF-8 path inside archive)
     - `method` (`0` = stored, `8` = deflate)
     - `comp-size`, `uncomp-size`
     - `local-header-offset` (enables O(1) direct random-access extraction later!)
   - Only keep entries relevant for Java: `*.java`, `META-INF/MANIFEST.MF`, and (in Phase 2) non-anonymous `*.class`.
   - Fallback to `jar tf` / `unzip` only if a JAR uses ZIP64 or an unsupported compression method.

2. **On-Demand Single-Entry Extractor (`my/nav-java--zip-extract-entry`):**
   - Seek directly to `local-header-offset` in the `.jar` using `insert-file-contents-literally`, parse the 30-byte local file header (`PK\x03\x04` + filename/extra lengths), read the exact `comp-size` payload, and decompress in-memory with `zlib-decompress-region` (raw deflate; or copy directly if `method = 0`).
   - Write the extracted `.java` source atomically to:
     `~/.emacs.d/nav-cache/jars/<jar-hash>/<entry-path>`
   - Extraction of a single `.java` file takes **< 1 ms** with no external tools required on Linux, ChromeOS, macOS, or Windows.

### 3.2 Persistent JAR Index Cache

Scanning 500–1,500 JARs from an Eclipse p2 pool even with a pure-Elisp Central Directory reader takes a few hundred milliseconds; persisting the scanned metadata avoids repeating that work across Emacs sessions:

- Cache file: `~/.emacs.d/nav-cache/jar-index.eld` (plain Emacs Lisp `read`/`prin1` format, version-tagged).
- Per-JAR cache key: `(jar-truename mtime-sec size-bytes)` -> cached `(kind source-roots java-entries class-entries)`.
- On index build:
  - Discover `.jar` files under `my/nav-java-jar-roots` + `my/nav-java-jar-files`.
  - Reuse cached entry lists for unchanged JARs (`mtime` + `size` match); scan only new or modified JARs; drop deleted JARs.
  - Save updated cache only when dirty.
- Expected cold scan (500 JARs): ~0.3–0.6 s. Expected warm restart load: **< 0.05 s**.

### 3.3 `Eclipse-SourceBundle` Manifest Handling & FQN Derivation

For each JAR containing `.java` entries:
1. If `META-INF/MANIFEST.MF` is present, extract and inspect it for `Eclipse-SourceBundle:` (handling RFC-822 / OSGi line continuations where continuation lines start with a single space).
2. Extract optional `roots:="..."` list (e.g. `roots:="src,src_ant"`).
3. For every `.java` entry path in the JAR:
   - Strip matching `roots:=` prefix (or common fallback prefixes like `src/` if no `roots:=` is declared and the first segment is `src/`).
   - Convert `org/eclipse/swt/widgets/Control.java` -> FQN `org.eclipse.swt.widgets.Control`, simple name `Control`.
   - Record entry descriptor `(jar-path entry-path local-offset comp-size method version-rank)`.

### 3.4 Multi-Version & Precedence Rules

Eclipse p2 pools (`~/.p2/pool/plugins/`) often contain multiple versions of the same bundle side by side (e.g. `3.126.0` and `3.127.0`).

- **Source precedence (highest to lowest):**
  1. Current buffer (`origin-unit`, including unsaved edits)
  2. Local workspace `.java` files (`my/nav-workspace-roots` + current project root)
  3. **Source JARs** (`.java` entries from Eclipse `.source_*.jar` / `*-sources.jar` / combined JARs)
  4. **Online JDK sources** (`~/.emacs.d/nav-cache/jdk/`)
  5. **Binary `.class` JARs** (Phase 2 fallback via `javap` stubs)
- **Within Source JARs (tie-breaking when multiple JARs contain the same FQN):**
  - Parse OSGi/Maven version segments from JAR filename (`_<major>.<minor>.<micro>...`) and prefer the **highest version** by default (or the version matching the current workspace/target platform if configured).

### 3.5 Index Data Structures (`my/nav-java-index`)

Extend `my/nav-java-index` in `code-nav-java.el` with:
- `jar-sources-by-fqn`: hash table `FQN -> sorted list of jar-entry structs` (O(1) exact lookup!)
- `jar-sources-by-name`: hash table `SimpleName -> list of (FQN . jar-entry)` (for `Open Type`, wildcard/package completion, and auto-import!)
- `jar-packages`: hash table `pkg -> list of (SimpleName . kind)` and `parent-pkg -> subpackages` (makes `import org.eclipse.swt.|` instant!)
- `jar-classes-by-fqn`: (Phase 2) hash table `FQN -> jar-entry` for binary-only types not covered by any source JAR.
- `jar-count`: integer (for `my/nav-status` reporting).

### 3.6 Seamless Integration with Existing Parser, Resolver & Completion

Because extracted JAR `.java` files are materialized into `~/.emacs.d/nav-cache/jars/<jar-hash>/<entry-path>`:
- **Zero parser changes needed:** `my/nav-java--get-unit` parses extracted JAR `.java` files identically to local workspace files and caches their ASTs in `my/nav--file-cache`.
- **Automatic read-only protection:** `my/nav--maybe-readonly-cached-file` already puts any file under `my/nav-cache-dir` into `read-only-mode`.
- **Nested classes in source JARs:** `my/nav-java-load-type` peels off nested suffixes (`org.eclipse.swt.widgets.Outer.Inner` -> lookup `org.eclipse.swt.widgets.Outer` in `jar-sources-by-fqn`), extracts `Outer.java`, parses it, and locates `Inner`.
- **Transitive navigation inside JAR files:** When you open `Control.java` from an SWT source JAR and press `F3` on `Widget` or `Display` or `java.lang.String`, `my/nav-java-resolve-at-point` runs in that cached buffer and jumps smoothly into the next JAR source, workspace file, or JDK source — with full `Alt+Left` / `Alt+Right` history!
- **Completion (`Ctrl+Space`):**
  - Chained dot completion works automatically whenever a type resolves to a source JAR (e.g. `shell.getDisplay().|` resolves `Display` from the SWT source JAR!).
  - `import` completion (`import org.eclipse.swt.widgets.|`) queries `jar-packages`.
  - Unqualified lexical completion & `my/nav-find-type` (Open Type) include `jar-sources-by-name` with automatic `import` insertion.

---

## 4. Phase 2: Binary `.class` JAR Fallback (No Matching Source JAR)

When a dependency JAR has no accompanying `.source_*.jar` / `*-sources.jar`:

1. **Indexing `.class` entries:**
   - Skip `module-info.class`, `package-info.class`, and anonymous/local classes matching `\\$[0-9]+\\.class\\'`.
   - Convert `org/osgi/framework/BundleContext.class` -> FQN `org.osgi.framework.BundleContext`.
   - Convert named inner classes `Outer$Inner.class` -> FQN `org.example.Outer.Inner` (keeping binary name `org.example.Outer$Inner` for `javap`).
   - Only index into `jar-classes-by-fqn` if not already present in workspace or `jar-sources-by-fqn`.

2. **On-Demand Stub Generation (`my/nav-java--generate-class-stub`):**
   - Cache path: `~/.emacs.d/nav-cache/stubs/<jar-hash>/<pkg>/<Class>.java`.
   - Run `javap -p -constants -cp <jar> <binary-fqn>` (using installed JDK `javap`, once per class, cached on disk).
   - Post-process `javap` output into clean, valid Java stub syntax (add `package ...;`, header comment noting source JAR path & that this is a generated binary stub, terminate method declarations with `;`, handle static/instance fields, generic signatures, and nested classes).
   - Parse the generated stub with the existing `my/nav-java-parse-file-or-buffer`!
   - Result:
     - Chained method calls and `Ctrl+Space` completion continue seamlessly *through* binary-only classes (e.g. `bundle.getBundleContext().getServiceReference(...)` -> resolves generics and return types!).
     - Pressing `F3` on a binary-only class or method opens the read-only stub directly at that method's signature.

---

## 5. Phased Implementation Roadmap

### Phase 1 — Source JAR Support (Core Value)
1. Add pure-Elisp ZIP Central Directory reader & `zlib-decompress-region` extractor (`code-nav-java-jar.el` or dedicated section in `code-nav-java.el` — keeping a separate `code-nav-java-jar.el` keeps `code-nav-java.el` clean and modular).
2. Implement `Eclipse-SourceBundle` (`META-INF/MANIFEST.MF` `roots:=`) parsing, Maven `*-sources.jar` support, and OSGi/Maven version ranking.
3. Implement persistent JAR index cache (`~/.emacs.d/nav-cache/jar-index.eld`) with `(mtime . size)` invalidation.
4. Wire `jar-sources-by-fqn`, `jar-sources-by-name`, and `jar-packages` into:
   - `my/nav-java-build-index`
   - `my/nav-java-load-type` & `my/nav-java--type-exists-p`
   - `my/nav-java--complete-package-prefix` & `my/nav-java--complete-lexical`
   - `my/nav-java-workspace-symbols` (`Open Type`)
5. Add interactive commands and `Alt+m` palette entries:
   - `my/nav-java-add-jar-root` ("Navigation: Add JAR directory to Java index")
   - `my/nav-java-clear-jar-cache` ("Navigation: Clear extracted JAR/JDK cache")
   - Extend `my/nav-status` to report indexed JAR count & source/binary type counts.
6. Write comprehensive ERT tests in `tests/code-nav-jar-tests.el`.

### Phase 2 — Binary `.class` JAR Fallback
1. Index `.class` entries for JARs without matching source JARs.
2. Implement `javap`-based Java stub generator + disk cache (`~/.emacs.d/nav-cache/stubs/`).
3. Wire binary fallback at lowest precedence in `my/nav-java-load-type` and completion.
4. Add ERT tests compiling temporary `.java` -> `.class` -> `.jar` with `javac`/`jar` (guarded by `executable-find`) and verifying chained navigation & completion through binary JARs.

### Phase 3 — Polish & Documentation
1. Document `my/nav-java-jar-roots`, `my/nav-java-jar-files`, Eclipse p2 pool setup, and cache management in `README.md`.
2. Benchmark on a real Eclipse installation / `~/.p2/pool/plugins` directory (indexing latency, memory footprint, warm cache load time).

---

## 6. Verification & Test Plan

- **Unit & Integration Tests (`tests/code-nav-jar-tests.el`):**
  1. Pure-Elisp ZIP reader & extractor on both stored (`method 0`) and deflated (`method 8`) entries, including UTF-8 filenames and large Central Directories.
  2. Eclipse OSGi source JAR (`org.example.ui.source_1.2.0.jar`) with `META-INF/MANIFEST.MF` `Eclipse-SourceBundle` and custom `roots:="src_custom"`.
  3. Maven `*-sources.jar` indexing and resolution.
  4. Multi-version JAR conflict resolution (verifying `1.3.0` wins over `1.2.0` and local workspace `.java` wins over both).
  5. Chained semantic navigation & `Ctrl+Space` completion crossing: **Workspace `.java` -> Source JAR `.java` (with generics) -> Cached JDK `.java`**.
  6. Nested class lookup (`Outer.Inner`) inside a source JAR.
  7. Transitive navigation from inside an extracted read-only JAR buffer to another class in the same or different JAR.
  8. Persistent cache hit vs. invalidation when a JAR is modified or added.
  9. *(Phase 2)* Binary-only `.class` JAR stub generation via `javap`, verifying chained calls & completion traverse binary types without breaking.
- **Strict Byte-Compilation:** Verify 0 warnings and 0 errors with `byte-compile-error-on-warn t`.
