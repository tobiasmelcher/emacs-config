# emacs-config

A self-contained, Eclipse-style GNU Emacs configuration designed to work identically across:

- **Terminal Emacs (`emacs -nw`)** and **GUI Emacs** on Linux / ChromeOS
- **GUI Emacs (`Emacs.app`)** on macOS

## Features

- **Eclipse-inspired, terminal-safe shortcuts** — uses `Ctrl`, `Alt`, and `F`-keys so every binding works identically in terminals (`emacs -nw`) and GUI Emacs.
- **Built-in semantic code navigation & completion (`code-nav.el` + `code-nav-java.el`)** — zero-dependency, TAGS-free semantic navigation (`F3` / `Ctrl+Click`, back/forward with `Alt+Left`/`Alt+Right`) and Eclipse-style Content Assist (`Ctrl+Space`) for Java. Indexes multi-root workspaces (e.g. `eclipse.platform` + `eclipse.platform.ui`) in milliseconds, parses Java with a pure-Elisp lexer + recursive-descent parser, resolves chained calls, generics, `var`, lambdas, and inheritance hierarchies, and automatically downloads & caches OpenJDK sources on demand. Extensible backend architecture for future JS/TS/C++ support.
- **Initial C/C++ navigation (`code-nav-cpp.el`)** — uses the same `code-nav` backend, cached source summaries, incremental save updates, and F3 / Ctrl+Click / xref history as Java. Restricted to `.c`, `.cpp`, `.h`, `.hpp`, and `.hxx` under the configured source root, including subfolders; other C/C++ buffers are unchanged. A lightweight name-to-file index limits parsing to candidate files. Supports class/struct/enum definitions, simple enum values, `using`/`typedef` aliases, macros, functions/methods, constructors/destructors, inline bodies, and trailing return types. Qualified `Class::method` names narrow matches; ambiguous names show the existing xref chooser. Live unsaved target buffers are included. Local variables and parameters are resolved in the live enclosing function before project-wide lookup, respecting declaration order, nested-block shadowing, control-header scope and lambda parameters. Handles qualified/template types, SAP typedefs, pointer/reference and comma-separated declarations, direct/braced initialization, arrays and simple `auto` structured bindings; includes function bodies and parameters in `operator()` implementations. Deliberately not a full C++ parser: no receiver-type inference, overload selection, macro expansion, conditional-compilation evaluation, general operator syntax, field resolution, or arbitrary C++ declarators. Lexically ambiguous declarations versus expressions cannot always be distinguished. No compiler, external tags or language server required.
- **Command palette (`Alt+m`)** — live-filtered menu exposing all custom Git, `vdiff`, terminal, search, navigation, and editor commands; also works inside `ghostel` and its copy mode.
- **Find in files with ripgrep** — choose a directory and file patterns for recursive, asynchronous search with navigable matches; separate current-buffer search includes unsaved edits. Automatically discovers `rg` on `PATH` or bundled with Pi / VS Code.
- **Built-in Git + 2-way `vdiff` workflows**:
  - Repository status (`HEAD` vs. working tree)
  - Branch commit log -> commit details & changed files -> 2-way diff
  - Single-file Git history and per-commit diffs
- **Automatic package installation** — missing MELPA packages (`vdiff`, `ghostel`, and their dependencies) are installed automatically on first startup (with graceful offline fallback).
- **AI Agent integration (`Alt+a` & Emacs server)** — `Alt+a` asks for a prompt, attaches your selected region (or current line + file/line range), and sends it directly to a live `ghostel` TUI (queued via bracketed paste and automatically submitted). The clipboard command supports manual pasting into external agents; there are no agy/codex CLI continuation targets. Interactive sessions also start the Emacs server (`server-start`) so agents and CLI tools can inspect or control the running Emacs instance via `emacsclient --eval`.
- **Embedded terminal (`ghostel` / `libghostty`)** — configured for TUI apps like `agy`, `pi`, `codex`, and `claude`: bare `ESC` forwarded straight to the terminal (even in `emacs -nw`), smart `Ctrl+v`/`Cmd+v` paste (text via bracketed paste or native image paste on macOS/Wayland), drag-and-drop file path insertion, native light-theme OSC 10/11 color reporting, `F7` copy mode, `F3` URL/file-at-point, plus `Ctrl+e` buffer switching, `Ctrl+w` buffer closing, `F5`/`F6` tab switching, and `F2` explorer toggle working directly inside the terminal.
- **Automatic occurrence marking** — pause the cursor over a word or identifier to highlight its exact, case-sensitive occurrences, including in comments and strings. Uses the mode's syntax rules (so `foo` does not match `foo_bar` in programming modes). A single 60 ms idle timer updates only visible text, caches unchanged results, and refreshes as you scroll through the document; no package, language server, or full-document scan is needed. Moving onto whitespace or punctuation clears the marks. Toggle with `M-x my/occurrence-mark-mode` for one buffer or `M-x my/global-occurrence-mark-mode` globally; enabled by default in source and text buffers, not terminals or menus.
- **Performance tuned** — adaptive GC (`128 MB` during startup & minibuffer filtering, `32 MB` steady state), `1 MB` subprocess I/O buffer (`read-process-output-max`), Git-only VC probing, and `global-so-long-mode`.
- **GUI theme & macOS tweaks**:
  - Uses built-in `modus-operandi` with a subdued warm cream background (`#f3ede3`) and the theme's own diff colors in both graphical Emacs and terminal Emacs (`emacs -nw`) across macOS and Linux/ChromeOS.
  - On macOS, Left `Option` acts as `Meta` (`Alt`); Right `Option` stays macOS default so international keyboard layouts can still type `@ [ ] { } \ | ~`.
  - On macOS, automatically adds Homebrew paths (`/opt/homebrew/bin`, `/usr/local/bin`) to `exec-path` and `PATH`, uses JetBrains Mono Medium at 12 pt in GUI editor buffers, and enables smooth trackpad scrolling (`pixel-scroll-precision-mode`) at 40% of native speed with unaccelerated one-line fallback wheel scrolling.
- **No toolbar** in either graphical or terminal Emacs.
- **Maximized startup** for graphical Emacs frames.
- **Clean separation of config vs. runtime state** — this repo stays in `~/git/emacs-config`, while Emacs runtime files (`elpa/`, `backups/`, `recentf`, `places`, `custom.el`, `local.el`) stay safely in `~/.emacs.d`.
- **No tilde backup files** — saving files does not create `filename~` backups (`make-backup-files` is disabled). Crash-recovery auto-saves remain enabled and are redirected to `~/.emacs.d/backups/`; lock files are disabled. Restart Emacs after updating to apply this setting. Existing backup files are not deleted.

---

## Requirements

- **GNU Emacs 30+** recommended (Emacs 29+ minimum, built with dynamic module support for `ghostel`)
- **Git** (for Git history / status / `vdiff` workflows)
- Standard POSIX `find` (used by `Alt+o` outside Git repositories)
- **`ghostel` (`libghostty`)** — installed from MELPA; automatically downloads its prebuilt native module (`.so` on Linux/ChromeOS, `.dylib` on macOS Apple Silicon/Intel) on first launch (`ghostel-module-auto-install` is set to `'download`) with no local compiler required

---

## Setup Instructions

### 1. Install Emacs

**macOS (GUI via Homebrew):**
```bash
# Official GNU Emacs 30 GUI cask:
brew install --cask emacs

# Or emacs-plus (popular macOS build with optional native features):
# brew tap d12frosted/emacs-plus
# brew install emacs-plus@30
```

**Linux / ChromeOS (Debian/Ubuntu):**
```bash
sudo apt update && sudo apt install emacs git
```

*(Tip for ChromeOS Terminal / `emacs -nw`: export `COLORTERM=truecolor` in `~/.bashrc` so Emacs uses 24-bit colors and `modus-operandi` renders its full GUI palette, including the subtle current-line highlight.)*

### 2. Clone This Repository

```bash
mkdir -p ~/git
git clone https://github.com/tobiasmelcher/emacs-config.git ~/git/emacs-config
```

*(If you use SSH keys on GitHub, replace the URL with `git@github.com:tobiasmelcher/emacs-config.git`.)*

### 3. Point `~/.emacs.d/init.el` to the Shared Config

Create `~/.emacs.d/init.el` with this loader:

```bash
mkdir -p ~/.emacs.d
cat <<'EOF' > ~/.emacs.d/init.el
;;; init.el --- Load shared Emacs configuration from ~/git/emacs-config -*- lexical-binding: t; -*-

;; Prefer byte code when current, but use source after edits or Git updates.
(let ((load-prefer-newer t))
  (load (expand-file-name "~/git/emacs-config/init")))
EOF
```

### Optional: Byte-Compile the Shared Configuration

Byte compilation creates `init.elc`, avoiding repeated parsing of the large
source file and compiling custom functions to byte code. It does not eliminate
startup work such as package initialization or theme loading.

After changing `init.el` or pulling updates, compile it using your installed Emacs:

```bash
cd ~/git/emacs-config
emacs --batch -Q --eval '(progn (require (quote package)) (package-initialize) (require (quote bytecomp)) (unless (byte-compile-file "init.el") (kill-emacs 1)))'
```

If `emacs` is not on your macOS `PATH`, substitute the executable inside your
app bundle (for example, `~/Downloads/Emacs.app/Contents/MacOS/Emacs`). Compile
separately on each machine using its own Emacs version. `*.elc` files are already
ignored by Git.

The loader above uses `init.elc` when current and falls back to `init.el` when
the source is newer or no compiled file exists. Restart Emacs to use the updated
configuration. Loading the explicit name `init.el` would bypass the byte code.

### 4. First Launch

Start Emacs (`emacs -nw` in terminal or open `Emacs.app` on macOS).

On the first run, `my/ensure-packages` automatically refreshes ELPA/MELPA and installs missing packages (`vdiff`, `ghostel`, and their dependencies). If you start Emacs offline, it skips installation cleanly and you can run `M-x my/ensure-packages` (or select it from `Alt+m`) once online.

To prevent automatic package installation while checking existing dependencies, add `(setq my/auto-install-packages nil)` before the `load` line in your `~/.emacs.d/init.el` loader. Missing packages will then remain uninstalled, including when opening a terminal; `M-x my/ensure-packages` remains available for explicit installation later. The macOS GUI font setting requires JetBrains Mono Medium to be installed separately.

To adjust macOS trackpad sensitivity, add `(setq my/macos-trackpad-scroll-factor 0.25)` to `~/.emacs.d/local.el` and restart Emacs. The default is `0.4`; smaller positive values scroll more slowly, and `1.0` restores native precision-scroll speed. Terminal scrolling is unchanged.

On both **macOS** and **Linux / ChromeOS (Debian/Ubuntu)**, `ghostel` requires no extra build tools — it automatically downloads the matching prebuilt native module (`.dylib` on macOS, `.so` on Linux/ChromeOS) on first launch.

---

## C/C++ Navigation

Open a C/C++ source or header beneath your configured source root and press
**F3** or **Ctrl+Click** over a type, function, alias, macro, or enum value.
**Alt+Left / Alt+Right** use the same navigation history as Java. A chooser appears
when lexical matching cannot select one definition; implementations precede
method declarations in the list. Headers in this folder use a C++-derived mode.

Enable navigation by setting a source root **before** loading the shared config
(for example, in your machine-local init loader):

```elisp
(setq my/nav-cpp-root "/path/to/cpp/sources/")
```

The default is nil (disabled), so unrelated projects are not indexed.

The first navigation builds a small candidate-name index. File summaries are
parsed on demand and cached; saves update the index. After external edits introduce
new names, or files are added/renamed, use `M-x my/nav-rebuild-index` from a supported buffer. Changing the root
also requires restarting/reloading the module and rebuilding the index.
This first version does not navigate outside the configured root or provide C++ completion.

## Light Theme & Diff Colors

The default is built-in **Modus Operandi**, with a warm cream background
(`#f3ede3`) rather than bright white. No external theme package is required.
The palette configuration supports both the older Modus bundled with Emacs 29
and the newer palette API. Vdiff inherits the theme's own addition/change/removal
and word-level faces; the previous Doom-specific color overrides are removed.
On Emacs 29, Modus's `bg-only` diff option preserves syntax foreground colors.

For a different background, set this **before** loading the shared config:

```elisp
(setq my/light-theme-background "#eee8de") ; slightly darker warm background
```

Or set it in `~/.emacs.d/local.el` followed by `(my/apply-theme)`.
Existing `doom-themes` installations are not uninstalled; they simply aren't
required or selected anymore. Restart Emacs to apply changes on other machines.

## Terminal Appearance (`ghostel`: Light Theme & Readable Colors)

On macOS, graphical `ghostel` buffers (via `ghostel-default`) use Menlo while editor buffers keep their
configured font. This avoids the small vertical prompt/status-line jitter
observed with JetBrains Mono Medium while Codex updates its activity indicator.

`ghostel` buffers use the same background and default foreground as normal editor
buffers in both graphical Emacs and terminal Emacs (`emacs -nw`). With the warm light
`modus-operandi` theme, `ghostel` stays light and natively reports the light color
scheme and palette via OSC 10/11 so modern TUIs (`agy`, `codex`, `pi`, `claude`) select
their light palette automatically with no redraw hooks.

## Copy a Prompt and Selection for Manual Pasting

Select text, press **Alt+m**, and choose
**Agent: Copy prompt + selection/line to clipboard** (`M-x my/agent-copy-prompt`).
Enter your instruction; the command
copies the instruction, file/line context, and selected text in a code block to
the clipboard and Emacs kill ring. With no selection, it uses the current line.
Then paste manually into Pi in Ghostty or any other application. It does not
send or submit anything to an agent, and no embedded terminal is required.

GUI Emacs uses the system clipboard; terminal Emacs uses this configuration's
OSC 52 integration (the terminal must allow clipboard writes). Prompt history
is shared with the existing send command. Empty instructions are rejected.

## Review External-Agent Changes in Emacs

Run Pi (or another agent) in normal Ghostty and use Emacs just for reviewing.
With Emacs already running, this call opens a persistent changed-files list:

```bash
emacsclient --eval '(my/agent-review-changes "/absolute/path/to/repository/")'
```

On this Mac, if `emacsclient` is not on `PATH`, use:

```bash
~/Downloads/Emacs.app/Contents/MacOS/bin/emacsclient --eval \
  '(my/agent-review-changes "/Users/D031119/git/emacs-config/")'
```

The command uses the client's selected frame and focuses it when graphical.
To open a dedicated graphical review frame instead, add `--create-frame`:

```bash
emacsclient --create-frame --eval \
  '(my/agent-review-changes "/absolute/path/to/repository/")'
```

- **Enter / click** a file to open a two-way `vdiff`: HEAD on the left,
  current working file on the right.
- **Q** in the vdiff menu restores the changed-files list.
- **g** refreshes the list; **n/p** or arrows navigate; **q** closes it.
- The status columns are Git's index/work-tree status, including staged,
  unstaged, untracked, renamed and deleted files. A clean repository shows an
  empty list. Directories/submodules cannot be compared as individual files.
- This lists **all current Git changes**, not only this agent session's edits;
  committed changes are not listed. Untracked files compare against an empty
  buffer. Already-open, unmodified files are refreshed from disk; unsaved Emacs
  edits are preserved and shown on the working side instead of disk contents.

Restart Emacs after updating the configuration to define the new command.
It is also available via `M-x my/agent-review-changes` or the command palette.
The Emacs server is already started automatically by this configuration.
For a general diff request, use the arbitrary-comparison interface below;
use the Git-status command only when all current repository changes are wanted.

### Arbitrary comparisons (including this agent session)

`review-diffs.el` provides a Git-independent interface:

```bash
emacsclient --eval '(my/agent-review-diffs "My review"
  (quote ((:label "example.el"
           :before "/absolute/path/to/before.el"
           :after "/absolute/path/to/after.el")
          (:label "new-file.txt"
           :before nil
           :after (:text "New contents\n")))))'
```

Each entry has a display filename (`:label`) and two sources (`:before`,
`:after`). Sources may be file paths, live Emacs buffers, `(:text "contents")`,
or `nil` for an empty side. Enter/click opens read-only copies in vdiff; **Q**
returns to the list. Original files and unsaved visiting buffers are untouched.
This supports any pair of text versions: session snapshots, commits, branches,
files outside Git, or unrelated files. It does not depend on `git status`.

For **this session's changes**, the agent must supply the actual pre-edit and
post-edit versions, not blindly compare against HEAD (which could include
pre-existing changes). Keep file snapshots available until review is finished;
file sources are read when selected. Inline text is also suitable for snapshots.
The command lives in a standalone module, so a running Emacs can load just
`review-diffs.el` without reloading the whole configuration.

## Git Commands from `ghostel`

`Alt+m` → **Git (Repo): Changed files (status)** uses the live terminal shell's
working directory on macOS and Linux. This also works while Codex is running,
even without shell integration updating Emacs's `default-directory` after `cd`.
If the process directory cannot be read, the command falls back to the buffer's
OSC 7 / `default-directory`.

## Semantic Code Navigation & Completion (`code-nav.el` & `code-nav-java.el`)

This configuration includes a self-contained, TAGS-free semantic navigation and code-completion engine with zero external Emacs package dependencies:

- **Jump to definition**: press **`F3`** (or **`Ctrl+Click`**) on any type, field, local variable, import, constructor, method, or any segment of a chained method call (e.g., `PlatformUI.getWorkbench().getActiveWorkbenchWindow().getActivePage().getActiveEditor().getTitle().toLowerCase()`).
- **Semantic code completion (Content Assist)**: press **`Ctrl+Space`** after `.` (including chained calls & generics), after `::` (method references), inside `import` statements, or on any identifier prefix in scope. Opens a live-filtered single-column picker (`fido-vertical-mode`) with kind badges (`[M]`, `[F]`, `[L]`, `[C]`, `[P]`), parameter signatures, substituted return types, automatic `()` insertion for methods, and automatic `import` insertion for workspace types (`my/nav-java-auto-import`). Set `(setq my/nav-completion-ui 'completions-buffer)` in `~/.emacs.d/local.el` to use Emacs's built-in `*Completions*` window instead, or enable Emacs 30's `completion-preview-mode` for inline ghost text.
- **Navigate back / forward**: **`Alt+Left`** / **`Alt+Right`** (`xref-go-back` / `xref-go-forward`).
- **Workspace-wide Open Type**: `Alt+m` → **Navigation: Open type across workspace (code-nav)**. Uses case-insensitive substring matching (e.g. `SourcePage` matches `AbapSourcePage`), ranking exact type names first, then prefixes, then other matches. Repository and relative-directory annotations are displayed on one line but excluded from filtering; duplicate names are numbered so each source file remains selectable. Avoids Fido's fuzzy/flex matching to stay responsive with large multi-repository indexes.
- **Multi-root workspace indexing**: indexes the current Git/project root plus `my/nav-workspace-roots` (defaults to existing `~/git/eclipse.platform` and `~/git/eclipse.platform.ui` directories; add more via `Alt+m` → **Navigation: Add workspace root to code index** or in `~/.emacs.d/local.el`). Roots are canonicalized, deduplicated, and sorted so switching between projects in the same workspace reuses one cached index.
- **Online JDK source resolution**: when navigating into standard JDK classes (`java.lang.*`, `java.util.*`, `java.nio.*`, etc.), the corresponding OpenJDK `.java` source is downloaded on demand over HTTPS, cached read-only under `~/.emacs.d/nav-cache/jdk/`, and parsed like any local file. Customize the release tag via `(setq my/nav-java-jdk-release "jdk-25-ga")` in `~/.emacs.d/local.el` (default: `"jdk-21-ga"`), or disable online fetching with `(setq my/nav-java-jdk-fetch-online nil)`.
- **Extensible for other languages**: `code-nav.el` provides the language-agnostic framework (`my/nav-register-backend`, file discovery, AST cache, `xref` integration); language backends such as `code-nav-java.el` (and future JS/TS/C++ backends) plug into it cleanly.

## Find in Files with Ripgrep

Choose **Alt+m → Search: Find in files (ripgrep; choose directory)**, or run
**`M-x my/rg-find-in-file`**. You are always prompted for:

1. **Search directory** — defaults to the current project root (or current
   directory outside a project), but you can choose any local directory.
2. **Search pattern** — a ripgrep regular expression, using smart-case matching
   (case-insensitive unless it contains uppercase letters).
3. **File globs** — leave blank for all file types, or enter e.g. `*.java *.xml`.
   To search one file, enter its relative path. Use `!*.min.js` to exclude files;
   quote a glob containing spaces, e.g. `"dir with spaces/*.txt"`.

Search runs recursively and asynchronously over **saved files**. Results stream
into `*ripgrep*` while ripgrep is still running, grouped by file:

```text
▾ UnifiedDiffComputer.java — 23 matches
  eclipse.platform/…/compare/internal/
    84  public class UnifiedDiffComputer {
   127      compare(oldLines, newLines);
```

The **filename appears first**, once per file; the directory is shown separately
and shortened in the middle if necessary. Source line numbers and highlighted
matching text remain visible without repeating a long path on every row. The
header shows live match/file counts and search status; scope and visibility
options are shown at the top of the buffer and in the header's tooltip.

- **Enter / click** opens a match at its line and column; on a heading, it folds
  or unfolds the file's matches.
- **Tab** folds/unfolds the current file. New results keep arriving into collapsed
  groups without reopening them.
- **n/p** moves between visible matching lines; standard next/previous-error
  commands open results. Multiple matches on one line share a highlighted row.
- **w** copies the full file path; hover over a heading or result to inspect it.
- **g** reruns with the same directory/options; **Ctrl+c Ctrl+k** cancels and
  retains partial results; **q** closes the view.

Small UI batches preserve your cursor, scroll position, and collapsed groups.
No-match and error results stay visible with their scope, rather than only
showing a minibuffer error. No editor-style buffer line numbers are displayed.
The renderer lives in `rg-results.el` and consumes ripgrep's streamed JSON; actual
paths are kept separate from display labels, so identical basenames remain distinct.

With no file globs, hidden and ignored files are excluded by default. Explicit
positive globs follow ripgrep's native rules and can override those exclusions.
Run **`C-u M-x my/rg-find-in-file`** to also choose whether to include hidden files
and bypass ignore rules generally. `.git` metadata remains excluded. You can configure defaults in
`~/.emacs.d/local.el`:

```elisp
(setq my/rg-search-directory "~/git/") ; nil = project/current directory
(setq my/rg-file-globs '("*.java" "*.xml")) ; nil = all file types
(setq my/rg-include-hidden t)
(setq my/rg-include-ignored nil)
```

For unsaved text, choose **Search: Find in current buffer (ripgrep)** or run
**`M-x my/rg-find-in-buffer`**. This separate command searches the full current
buffer (even when narrowed) and uses an xref results list. Both searches leave
existing `Ctrl+f`, `Ctrl+p`, and `Alt+h` commands unchanged. Patterns use ripgrep,
not Emacs, regular-expression syntax; rerun after editing to refresh matches.

The standalone `rg-search.el` module exposes the reusable `my/find-ripgrep`
resolver. It checks an explicit override, then `PATH`, extra paths, and known
Pi / VS Code bundled locations. It resolves launcher symlinks and checks common
npm, macOS app, Linux, and VS Code server installations without a recursive disk
scan. No new Emacs package or automatic tool download is required.

For a custom installation, set this in `~/.emacs.d/local.el`:

```elisp
(setq my/rg-program "/path/to/rg")
;; Or add fallback paths / wildcard patterns while retaining PATH discovery:
(setq my/rg-extra-paths '("~/tools/*/bin/rg"))
```

If no executable is found, the command explains how to install `rg` or configure
its location. Discovery runs on demand, so newly installed tools are picked up
without restarting Emacs. Restart Emacs once after updating this configuration
(or load `rg-results.el`, then `rg-search.el`, directly to update the commands
in a running Emacs).

## Opening Files and Browsing Terminal Output

**F3** opens an OSC 8 hyperlink or `http://` / `https://` link under the cursor in your default
browser; in Java (and other `code-nav`-enabled) buffers it jumps directly to the semantic
definition via `my/nav-goto-definition`; otherwise, it opens the existing file named under the cursor without a
file-picker prompt, or runs **Go to definition** for the symbol at point.
In editor buffers, relative paths use the buffer's directory. In
`ghostel`, they use the terminal's working directory.
Missing files are not created. Go to definition also remains available directly
through `Alt+m` → **Navigation: Go to definition**.

In `ghostel`, press **F7** to enter browsing/copy mode. Use arrow keys, Page Up/
Page Down, or click to place the cursor on a link or filename, then press **F3**
to open it. Terminal display updates pause while browsing, so the cursor stays
where you place it. Return to the terminal buffer and press **F7** again to
resume normal terminal input and display updates. Outside browsing mode, arrow
keys still go to the shell or running TUI as usual.

## Launching Applications from Dired

Dired opens files in Emacs and browses directories with **Enter**; it does not
launch applications like Finder or a desktop file manager. **Space** moves down
in standard Dired. On macOS, `.app` bundles are directories, so Enter on
`Eclipse.app` browses the bundle's contents instead of starting Eclipse.

To launch Eclipse on macOS:

1. Focus the Dired pane and place the cursor on `Eclipse.app`.
2. Press **`&`** (`Shift+7` on a German keyboard) to run an asynchronous shell
   command (`dired-do-async-shell-command`).
3. Replace the suggested command with `open` and press **Enter**.

Dired appends the selected filename, effectively running `open Eclipse.app`.
If files are marked, the command uses those files instead; unmark them first
with **`U`** when you only want to launch the application under the cursor.

The Dired **`&`** workflow is the same on other platforms, but the command is not:

| Platform | Command at the Dired `&` prompt | Purpose |
|---|---|---|
| macOS | `open` | Launch a selected `.app`, or open a file in its associated application. |
| Linux desktop | `xdg-open` | Open a selected document or directory in its associated application; requires a graphical desktop session. |
| Windows with `cmd.exe` as Emacs's shell | `cmd /c start ""` | Launch a selected `.exe`, or open a file in its associated application; the empty quotes supply the window title. |

On Linux, Eclipse normally provides an executable named `eclipse`, not a
macOS `.app` bundle. Place the cursor on that executable and enter `?` at the
Dired **`&`** prompt: Dired substitutes the selected filename into the command
and executes it. The file must have execute permission. `xdg-open` is not a
general-purpose executable launcher. Windows commands depend on the shell
configured in Emacs; the `cmd.exe` example is not PowerShell syntax. These are
standard Dired instructions, not a claim that this configuration's `ghostel`
integration supports native Windows.

---

## Syncing Across Machines

Edit `~/git/emacs-config/init.el` on either machine, then sync with standard Git commands:

```bash
cd ~/git/emacs-config
git pull --rebase   # fetch updates from your other machine
git add init.el
git commit -m "Describe your change"
git push
```

---

## Machine-Local Overrides (Not Tracked in Git)

If you want per-machine or private settings (GUI font size, light theme, local paths, etc.), put them in `~/.emacs.d/local.el`. It is loaded automatically at the end of `init.el` if present and is never committed to Git.

Example `~/.emacs.d/local.el` for macOS GUI:

```elisp
;; Larger font in macOS GUI
(when (display-graphic-p)
  (set-face-attribute 'default nil :family "Menlo" :height 140))

;; Optional: override the default theme on this machine
;; (mapc #'disable-theme custom-enabled-themes)
;; (load-theme 'modus-vivendi t)
```

---

## Quick Shortcut Reference

| Category | Shortcut | Action |
|---|---|---|
| **Palette & Agent** | `Alt+m` | Open command palette (`my/commands`: Git, vdiff, terminal, agent, tools) |
| | `Alt+a` | Send prompt + selected region (or current line) to live ghostel (`C-u Alt+a` picks terminal) |
| **Files & Tabs** | `Ctrl+o` | Open file |
| | `Alt+o` | Open Resource (recursive project/directory search; `C-u Alt+o` picks root dir) |
| | `Ctrl+s` / `Alt+s` | Save current file / Save all modified files |
| | `Ctrl+e` | Quick switch between open buffers & recently opened files |
| | `F5` / `F6` | Previous / Next tab |
| | `F4` or `Ctrl+w` | Close current buffer |
| | `F2` | Toggle file explorer sidebar |
| **Editing** | `Ctrl+c` / `Ctrl+x` / `Ctrl+v` | Copy / Cut / Paste (CUA mode; OSC 52 clipboard in terminal) |
| | `Ctrl+z` / `Ctrl+y` | Undo / Redo |
| | `Ctrl+d` | Delete current line |
| | `Alt+Up` / `Alt+Down` | Move current line up / down |
| | `Alt+d` | Duplicate current line |
| | `Shift+Enter` (`Alt+Enter` in terminals) | Insert new indented line below current line without splitting it |
| | `Ctrl+/` | Toggle comment on line or region |
| | `Alt+f` | Format / indent entire buffer |
| **Search & Nav** | `Ctrl+p` | Live-filter all lines in current buffer |
| | `Ctrl+f` | Incremental search (`Ctrl+f` again for next match) |
| | `Ctrl+r` | Search & replace in current file |
| | `Alt+h` | Search across project (`project-find-regexp`) |
| | `Ctrl+l` | Go to line number |
| | `Ctrl+q` | Jump to last edit location across buffers (repeat for older edits) |
| | `F3` | Open HTTP(S) link; in Java buffers jump to semantic definition (`Ctrl+Click` also works); else file at point / xref |
| **Terminal** | `F7` | Toggle terminal output browsing/copy mode (`ghostel`); arrows/mouse navigate output |
| | `Alt+Left` / `Alt+Right` | Navigate back / forward |
| **vdiff** | `n` / `p` | Next / previous hunk |
| | `o` / `O` / `c` / `C` | Open / close folds |
| | `s` / `r` | Send / receive hunk |
| | `Q` / `F8` | Quit vdiff / Reopen vdiff Hydra menu |
