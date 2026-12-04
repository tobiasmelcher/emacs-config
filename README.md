# emacs-config

A self-contained, Eclipse-style GNU Emacs configuration designed to work identically across:

- **Terminal Emacs (`emacs -nw`)** and **GUI Emacs** on Linux / ChromeOS
- **GUI Emacs (`Emacs.app`)** on macOS

## Features

- **Eclipse-inspired, terminal-safe shortcuts** — uses `Ctrl`, `Alt`, and `F`-keys so every binding works identically in terminals (`emacs -nw`) and GUI Emacs.
- **Command palette (`Alt+m`)** — live-filtered menu exposing all custom Git, `vdiff`, terminal, search, navigation, and editor commands; also works inside `vterm` and its copy mode.
- **Built-in Git + 2-way `vdiff` workflows**:
  - Repository status (`HEAD` vs. working tree)
  - Branch commit log -> commit details & changed files -> 2-way diff
  - Single-file Git history and per-commit diffs
- **Automatic package installation** — missing MELPA packages (`doom-themes`, `vdiff`, `vterm`, and their dependencies) are installed automatically on first startup (with graceful offline fallback).
- **AI Agent integration (`Alt+a` & Emacs server)** — `Alt+a` asks for a prompt, attaches your selected region (or current line + file/line range), and sends it directly to a live `vterm` TUI (queued via bracketed paste) or continues an `agy` / `codex` session asynchronously. Interactive sessions also start the Emacs server (`server-start`) so agents and CLI tools can inspect or control the running Emacs instance via `emacsclient --eval`.
- **Embedded terminal (`vterm` / `libvterm`)** — full C-backed terminal emulator for smooth TUI apps like `agy` and `codex`, with bare `ESC` forwarded straight to the terminal (even in `emacs -nw`), smart `Ctrl+v`/`Cmd+v` paste (text via `vterm-yank` or native image paste on macOS), drag-and-drop file path insertion, plus `Ctrl+e` buffer switching, `Ctrl+w` buffer closing, `F5`/`F6` tab switching, and `F2` explorer toggle working directly inside `vterm`.
- **Performance tuned** — adaptive GC (`128 MB` during startup & minibuffer filtering, `32 MB` steady state), `1 MB` subprocess I/O buffer (`read-process-output-max`), Git-only VC probing, and `global-so-long-mode`.
- **GUI theme & macOS tweaks**:
  - Uses the light `doom-one-light` theme (from `doom-themes`, falling back to built-in `modus-operandi-tinted`, or `modus-operandi` on Emacs 29, until installed) in both graphical Emacs and terminal Emacs (`emacs -nw`) across macOS and Linux/ChromeOS.
  - On macOS, Left `Option` acts as `Meta` (`Alt`); Right `Option` stays macOS default so international keyboard layouts can still type `@ [ ] { } \ | ~`.
  - On macOS, automatically adds Homebrew paths (`/opt/homebrew/bin`, `/usr/local/bin`) to `exec-path` and `PATH`, uses JetBrains Mono Medium at 12 pt in GUI editor buffers, and enables smooth trackpad scrolling (`pixel-scroll-precision-mode`) at 40% of native speed with unaccelerated one-line fallback wheel scrolling.
- **No toolbar** in either graphical or terminal Emacs.
- **Maximized startup** for graphical Emacs frames.
- **Clean separation of config vs. runtime state** — this repo stays in `~/git/emacs-config`, while Emacs runtime files (`elpa/`, `backups/`, `recentf`, `places`, `custom.el`, `local.el`) stay safely in `~/.emacs.d`.
- **No tilde backup files** — saving files does not create `filename~` backups (`make-backup-files` is disabled). Crash-recovery auto-saves remain enabled and are redirected to `~/.emacs.d/backups/`; lock files are disabled. Restart Emacs after updating to apply this setting. Existing backup files are not deleted.

---

## Requirements

- **GNU Emacs 30+** recommended (Emacs 29+ minimum, built with dynamic module support for `vterm`)
- **Git** (for Git history / status / `vdiff` workflows)
- Standard POSIX `find` (used by `Alt+o` outside Git repositories)
- **`vterm` (`libvterm`)** — prebuilt via `elpa-vterm` on Debian/ChromeOS, or built automatically from MELPA with `cmake` + `libvterm` on macOS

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
sudo apt update && sudo apt install emacs elpa-vterm git
```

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

On the first run, `my/ensure-packages` automatically refreshes ELPA/MELPA and installs missing packages (`doom-themes`, `vdiff`, `vterm`, and their dependencies). If you start Emacs offline, it skips installation cleanly and you can run `M-x my/ensure-packages` (or select it from `Alt+m`) once online.

To prevent automatic package installation while checking existing dependencies, add `(setq my/auto-install-packages nil)` before the `load` line in your `~/.emacs.d/init.el` loader. Missing packages will then remain uninstalled, including when opening a terminal; `M-x my/ensure-packages` remains available for explicit installation later. The macOS GUI font setting requires JetBrains Mono Medium to be installed separately.

To adjust macOS trackpad sensitivity, add `(setq my/macos-trackpad-scroll-factor 0.25)` to `~/.emacs.d/local.el` and restart Emacs. The default is `0.4`; smaller positive values scroll more slowly, and `1.0` restores native precision-scroll speed. Terminal scrolling is unchanged.

On **macOS**, install the build prerequisites for `vterm` so Emacs can compile `vterm-module` automatically on first launch:
```bash
brew install cmake libvterm
```
On **Linux / ChromeOS (Debian/Ubuntu)**, installing `elpa-vterm` via `apt` provides the precompiled module with no compilation needed.

---

## vterm Appearance (Light Theme & Readable Colors)

On macOS, graphical `vterm` buffers use Menlo while editor buffers keep their
configured font. This avoids the small vertical prompt/status-line jitter
observed with JetBrains Mono Medium while Codex updates its activity indicator.

`vterm` buffers use the same background and default foreground as normal editor
buffers in both graphical Emacs and terminal Emacs (`emacs -nw`). With the light
`doom-one-light` theme, both stay light. Low-contrast colored text is darkened
to reach a 4.5:1 contrast ratio against its light background, keeping pale
yellow/green TUI status text readable.

Vterm inherits default and basic ANSI colors from Emacs faces, but 256-color
and true-color output can supply its own colors. Changing only the theme's
yellow/green faces therefore may not fix a TUI's pale status text. The contrast
adjustment covers those explicit colors as vterm renders them, without changing
the terminal output, background colors, or other text attributes. Text on dark
backgrounds and inverse-video cells are unchanged.

After updating this configuration, restart Emacs and open a new `vterm` buffer
(`Alt+m` → **Terminal: Open terminal (vterm)**), then launch Codex again.
To disable the text contrast adjustment, add
`(setq my/vterm-readable-colors nil)` before the shared config's `load` line
in `~/.emacs.d/init.el` and restart Emacs. The previous dark-background override
has been removed; any old `my/vterm-dark-background` setting can be deleted.

## Git Commands from vterm

`Alt+m` → **Git (Repo): Changed files (status)** uses the live terminal shell's
working directory on macOS and Linux. This also works while Codex is running,
even without shell integration updating Emacs's `default-directory` after `cd`.
If the process directory cannot be read, the command falls back to vterm's
tracked directory and then the buffer's `default-directory`.

## Opening Files and Browsing Terminal Output

**F3** opens an `http://` or `https://` link under the cursor in your default
browser; otherwise, it opens the existing file named under the cursor without a
file-picker prompt, or runs **Go to definition** for the symbol at point.
In editor buffers, relative paths use the buffer's directory. In
`vterm`, they use the terminal's working directory; browsing/copy mode prefers
the directory recorded for the output line when shell integration provides it.
Missing files are not created. Go to definition also remains available directly
through `Alt+m` → **Navigation: Go to definition**.

In `vterm`, press **F7** to enter browsing/copy mode. Use arrow keys, Page Up/
Page Down, or click to place the cursor on a link or filename, then press **F3**
to open it. Terminal display updates pause while browsing, so the cursor stays
where you place it. Return to the terminal buffer and press **F7** again to
resume normal terminal input and display updates. Outside browsing mode, arrow
keys still go to the shell or running TUI as usual.

Copy mode defers incoming redraws in Emacs itself, including redraw timers
already queued before F7. This keeps mouse and arrow navigation stable on
macOS GUI Emacs even if the terminal process continues producing output.
It also shows a box cursor while browsing, even when Pi or another TUI hides
the live terminal cursor, and restores the terminal cursor setting on exit.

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
standard Dired instructions, not a claim that this configuration's `vterm`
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

;; Optional: skip the target picker in Alt+a (`terminal', `agy-latest', or `codex-latest')
;; (setq my/agent-default-target 'terminal)

;; Optional: override the default theme on this machine
;; (mapc #'disable-theme custom-enabled-themes)
;; (load-theme 'modus-vivendi t)
```

---

## Quick Shortcut Reference

| Category | Shortcut | Action |
|---|---|---|
| **Palette & Agent** | `Alt+m` | Open command palette (`my/commands`: Git, vdiff, terminal, agent, tools) |
| | `Alt+a` | Send prompt + selected region (or current line) to `agy`, `codex`, or live terminal (`C-u Alt+a` picks target) |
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
| | `Ctrl+/` | Toggle comment on line or region |
| | `Alt+f` | Format / indent entire buffer |
| **Search & Nav** | `Ctrl+p` | Live-filter all lines in current buffer |
| | `Ctrl+f` | Incremental search (`Ctrl+f` again for next match) |
| | `Ctrl+r` | Search & replace in current file |
| | `Alt+h` | Search across project (`project-find-regexp`) |
| | `Ctrl+l` | Go to line number |
| | `Ctrl+q` | Jump to last edit location across buffers (repeat for older edits) |
| | `F3` | Open HTTP(S) link in browser, existing file at point, or go to definition |
| **Terminal** | `F7` | Toggle vterm output browsing/copy mode; arrows/mouse navigate output |
| | `Alt+Left` / `Alt+Right` | Navigate back / forward |
| **vdiff** | `n` / `p` | Next / previous hunk |
| | `o` / `O` / `c` / `C` | Open / close folds |
| | `s` / `r` | Send / receive hunk |
| | `Q` / `F8` | Quit vdiff / Reopen vdiff Hydra menu |
