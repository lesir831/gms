# GMS (Give Me Screen) Full Usage Guide

[中文](USAGE.zh-CN.md) | English · [Back to README](../README.en.md)

This guide is based on GMS `v1.0.0` and covers architecture, DMG/source installation and signing, Control Center GUI & interactive terminal console (TUI) setup, complete CLI reference, multi-agent task workflows, physical privacy curtain and local owner takeover, JSON protocol & error codes, environment variables, and troubleshooting.

---

## Contents

1. [Architecture & How It Works](#1-architecture--how-it-works)
2. [Building, Signing, Installing & Upgrading](#2-building-signing-installing--upgrading)
3. [Initial Setup, Control Center GUI & Interactive Console (TUI)](#3-initial-setup-control-center-gui--interactive-console-tui)
4. [CLI Reference](#4-cli-reference)
5. [Desktop Workflows & Multi-Agent Concurrency](#5-desktop-workflows--multi-agent-concurrency)
6. [Privacy Curtain & Local Owner Takeover](#6-privacy-curtain--local-owner-takeover)
7. [JSON Protocol, Exit Codes & Error Codes](#7-json-protocol-exit-codes--error-codes)
8. [Environment Variables](#8-environment-variables)
9. [Logging & Troubleshooting](#9-logging--troubleshooting)

---

## 1. Architecture & How It Works

GMS consists of two binaries packaged inside `/Applications/gms.app`:

- **Headless Background Daemon & Ephemeral Control Center (`GMSDaemon`)**: The background daemon runs silently as a per-user `Aqua` LaunchAgent (`net.lesir.gms`) with no Dock icon, no menu bar icon, and no Control Center views loaded. It checks TCC permissions, wakes and unlocks the session, creates the virtual display, mounts the physical privacy curtain, manages the lease state machine, runs `caffeinate` while active, and performs window movement and screenshots. Opening `/Applications/gms.app` launches a separate, ephemeral Control Center GUI process that connects to the daemon over `daemon.sock`; closing the window terminates the GUI process cleanly without affecting the background daemon (and active remote leases automatically close and exit the GUI process before mounting the privacy curtain).
- **CLI Tool (`gms-cli`)**: Symlinked at `~/.local/bin/gms-cli`. Communicates with the daemon over a per-user Unix domain socket (default `~/Library/Application Support/GMS/daemon.sock`, parent directory `0700`, socket `0600`, same-UID verified via `LOCAL_PEERCRED`) using newline-delimited (`\n`) UTF-8 JSON frames (64 KiB max message size).

### Lease Lifecycle State Machine

```text
idle ──(acquire)──▶ unlocking ──(unlock + curtain + virtual display)──▶ active
  ▲                                                                        │
  └─────(destroy display + lock screen + hide curtain)◀── locking ◀──(release / TTL / PID exit)
```

- **Single-Instance Guard**: The daemon acquires an exclusive file lock (`daemon.sock.lock`) per socket path to prevent duplicate instances.
- **Default Virtual Display Spec**: Named `GMS Virtual Display`, logical resolution `1920 × 1080` points at `60 Hz`, HiDPI enabled (`3840 × 2160 px` native screenshot resolution), with hardware mirroring explicitly disabled for dual-plane isolation.

---

## 2. Building, Signing, Installing & Upgrading

### 2.1 Building & Code Signing

From the repository root:

```sh
./scripts/build_bundle.sh
```

This builds release binaries via `swift build -c release`, assembles `build/gms.app` (daemon, `gms-cli`, `Info.plist`, LaunchAgent plist template, embedded installer, and `SkillBundle/remote-mac-gui`), and verifies the signature with `codesign --verify --deep --strict`.

Build environment variables:

| Variable | Description | Default |
| --- | --- | --- |
| `BUILD_DIR` | Output directory for `gms.app` | `<repo>/build` |
| `SIGN_IDENTITY` | Code signing identity (SHA-1 or name); set `-` to force ad-hoc | Auto-detects `Developer ID Application:`, then `Apple Development:`, otherwise `-` |
| `PROVISIONING_PROFILE` | Path to a `.provisionprofile` to embed | None |
| `KEYCHAIN_ACCESS_GROUP` | Keychain access group merged into entitlements (requires `PROVISIONING_PROFILE` to avoid macOS AMFI SIGKILL) | None |

> **Tip**: Signing with a stable developer certificate helps macOS TCC keep Accessibility and Screen Recording grants across upgrades. With ad-hoc signing, rebuilding may require re-granting permissions in System Settings.

### 2.2 Installing & Upgrading

```sh
./scripts/install_local.sh
```

The installer performs the following steps:

1. Verifies the source bundle's `CFBundleIdentifier` (`net.lesir.gms`) and deep strict code signature.
2. If an existing daemon is loaded, stops it safely via `gms-cli service stop` (refuses to interrupt active desktop tasks).
3. Copies the bundle to `/Applications/gms.app`, creates `~/.local/bin/gms-cli`, and writes/validates `~/Library/LaunchAgents/net.lesir.gms.plist`.
4. Bootstraps the LaunchAgent and polls `gms-cli -format json status` until online. If any step fails, automatically rolls back the app bundle, plist, symlink, and service state.
5. Automatically runs `gms-cli skill sync` to update recognized older Skill copies (without overwriting user edits or installing new targets).
6. Removes `~/.local/bin/mac-gui` only if it is a legacy symlink pointing to a `net.lesir.gms` bundle's old `mac-gui` binary.

Installer environment variables:

| Variable | Description | Default |
| --- | --- | --- |
| `APP_SRC` | Source `gms.app` path | `build/gms.app` |
| `APP_DEST` | Destination app bundle path | `/Applications/gms.app` |
| `BIN_DIR` | Directory for the `gms-cli` symlink | `$HOME/.local/bin` |
| `LAUNCH_AGENTS_DIR` | Directory for the LaunchAgent plist | `$HOME/Library/LaunchAgents` |
| `SKIP_LAUNCHCTL` | Set to `1` to write files/plist without calling `launchctl` | `0` |

If `~/.local/bin` is not on your `PATH`, add it to your shell profile (e.g. `~/.zshrc`):

```sh
export PATH="$HOME/.local/bin:$PATH"
```

### 2.3 In-Bundle Repair & Uninstall

- **Install or repair from inside a signed bundle**:
  ```sh
  /Applications/gms.app/Contents/MacOS/gms-cli install
  ```
- **Uninstall GMS**: Run from the installed `gms-cli` in an interactive terminal:
  ```sh
  gms-cli uninstall
  ```
  After confirmation, this stops and removes the LaunchAgent, moves `/Applications/gms.app` to Trash, and removes the `~/.local/bin/gms-cli` symlink if it points to the app. Keychain credentials and installed Skills are **preserved**.

---

## 3. Initial Setup, Control Center GUI & Interactive Console (TUI)

Two equivalent interactive setup surfaces are available:
- **Control Center GUI (Recommended locally)**: Double-click `/Applications/gms.app` (or launch GMS from Spotlight). Closing the window exits the GUI process immediately. The window provides five tabs:
  1. **Status Overview**: Live readiness summary, screen/session/display/capture status, active AI tasks with countdown timers, per-task stop, and stop-all-and-lock controls.
  2. **Privacy Screen Copy**: Customize the primary title, unlock instructions, and secondary-display message shown on physical monitors during AI work, with a live multi-mode display preview and quick presets.
  3. **Permissions & Password**: Live Accessibility and Screen Recording checks with one-click System Settings jump, plus secure input to verify, save/update, or remove the macOS login password in Keychain.
  4. **AI Assistant Integration**: One-click install, update, sync, or remove `remote-mac-gui` across all 4 agent targets, with copy-path and reveal-in-Finder actions.
  5. **Background Service**: Manage login autostart, restart or temporarily stop the service, inspect runtime paths, and copy OSLog audit commands.
- **Interactive Terminal Console (Recommended over SSH)**: Run `gms-cli` (no arguments on a TTY) or `gms-cli setup` to launch the Chinese TUI console (`ssh -t mac gms-cli` over SSH).

### 3.1 Keyboard Navigation

| Key | Action |
| --- | --- |
| `↑` / `↓`, `k` / `j`, `Tab` | Move selection (`↑` / `↓` scroll long pages) |
| `1` – `9` | Jump directly to numbered menu items |
| `Enter` / `Space` / `→` | Confirm / open item |
| `Esc` / `q` / `←` | Go back / exit |
| `Ctrl+C` / `Ctrl+D` | Interrupt and exit |

### 3.2 Dashboard Sections

The dashboard highlights the next pending requirement automatically:

- **Local Setup (`本机设置`)**
  1. **Background Service (`后台服务`)**: Start, stop, restart, install/uninstall login autostart, and inspect connectivity.
  2. **Accessibility (`辅助功能`)**: Check grant status or open *System Settings → Privacy & Security → Accessibility*.
  3. **Screen Recording (`屏幕录制`)**: Check grant status or open *System Settings → Privacy & Security → Screen Recording*.
  4. **Login Password (`登录密码`)**: Launch the hidden password prompt to verify and store your macOS login password.
- **Tasks & Tools (`任务与工具`)**
  5. **Agent Skills (`智能体 Skill`)**: Install, update, or remove `remote-mac-gui` per agent target.
  6. **Desktop & Tasks (`桌面与任务`)**: Inspect lock/sleep/capture status and active leases, with an option to force-stop all tasks and lock the screen.
  7. **Diagnostics (`环境诊断`)**: Full view of daemon health, autostart, socket path, local setup checks, and Skills.

### 3.3 Storing the Local Login Password

`gms-cli password` (or the Login Password entry in the console) runs the signed `GMSDaemon --configure-password` helper in the foreground:

- **Interactive TTY only**: Refuses non-TTY or `-format json` invocations so passwords never flow through pipes, CLI arguments, environment variables, or JSON.
- **Fixed-length mask**: Displays only `••••••••` regardless of actual length (up to 1024 UTF-8 bytes). Supports UTF-8 backspace, `Ctrl+U` to clear, and `Esc` to cancel.
- **Offline verification & Keychain persistence**: Verifies the password locally via OpenDirectory (`ODNode`) against your macOS account (not your Apple ID), then stores it in the Data Protection Keychain (falling back to the Login Keychain if the entitlement is absent) under service `net.lesir.gms`, current username, with accessibility `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Password byte buffers are zeroized in place using `memset_s` / `gms_erase`.

> **After granting permissions**: If `gms-cli doctor` still reports Accessibility or Screen Recording as pending right after toggling them in System Settings, run `gms-cli service restart` and re-check.

---

## 4. CLI Reference

General syntax:

```sh
gms-cli [global-options] <command> [command-options]
```

> Value options accept both `--flag value` and `--flag=value` (including `-format=json`). Boolean flags (`--make-virtual-main`, `--force`) reject `=value`.

### 4.1 Global Options

| Option | Description |
| --- | --- |
| `-format <text\|json>` / `--format <text\|json>` | Output format; defaults to width-adaptive Chinese `text`. With `json`, both successes and errors print single-line JSON to `stdout`. |
| `--socket <path>` | Override daemon Unix socket path (takes precedence over `$GMS_SOCKET`). |
| `-h`, `--help` | Show overview or subcommand help (also `gms-cli help [command]`). |
| `-v`, `--version` | Show CLI version (only when no subcommand is specified). |

### 4.2 Desktop Task Commands

#### `gms-cli status`

Inspect desktop lock/sleep/capture status, local setup state, and active leases.

```sh
gms-cli status
gms-cli status -format json
```

In text mode, leases with ≤ 60 seconds remaining are highlighted with a warning tone.

#### `gms-cli acquire`

Acquire a shared desktop lease. When idle, this wakes the display, unlocks the screen, mounts the physical privacy curtain, creates the virtual display, and starts `caffeinate`. If another task already holds an active virtual display, this joins the shared display with its own lease.

| Option | Description | Default |
| --- | --- | --- |
| `--task <description>` | **Required**. Concise one-line task description shown to the Mac owner (1–120 chars, ≤256 UTF-8 bytes, no control chars or newlines) | Reads `$GMS_TASK` / `$MAC_GUI_TASK`; fails with exit `2` if omitted |
| `--agent <name>` | Optional canonical agent name (e.g. `Claude Code`, `Codex`, `agy`); aliases and session suffixes are normalized automatically | Reads `$GMS_AGENT` / `$MAC_GUI_AGENT`, else auto-detected from environment & ancestor process tree (`Claude Code`, `Codex`, `agy`, `Gemini CLI`, `Cursor`, etc.), else `SSH 终端` / `本地终端` |
| `--ttl <seconds>` | Lease TTL in seconds (`5`–`1800`) | `300` |
| `--watch-pid <PID>` | Positive integer PID monitored via kqueue; lease auto-releases when this process exits | Parent PID (`getppid()`) |
| `--make-virtual-main` | Make the virtual display the main display when creating it (effective for the first task; subsequent tasks inherit the layout) | Off |

Example:

```sh
gms-cli -format json acquire \
  --task "Verify Safari export page" \
  --watch-pid "$$" \
  --ttl 300 \
  --make-virtual-main
```

> **Note**: When idle, if any of the 3 local requirements (Accessibility, Screen Recording, Login Password) is missing, `acquire` returns `ERR_PERMISSION_DENIED`.

#### `gms-cli heartbeat`

Extend an existing lease's expiration time.

| Option | Description | Default |
| --- | --- | --- |
| `--lease-id <ID>` | **Required**. Lease ID returned by `acquire` | None (does not read `$MAC_GUI_LEASE_ID`) |
| `--ttl <seconds>` | New TTL in seconds (`5`–`1800`) | `300` |

Example:

```sh
gms-cli -format json heartbeat --lease-id "$lease_id" --ttl 300
```

#### `gms-cli move-window`

Move all movable windows of a running application onto the virtual display via Accessibility APIs. Oversized windows are clamped to the virtual display bounds, and multiple windows are cascaded by 24pt offsets.

| Option | Description | Default |
| --- | --- | --- |
| `--app <app>` | **Required**. Bundle ID (e.g. `com.apple.finder`), localized app name, or executable name (case-insensitive) | None |
| `--lease-id <ID>` | Optional lease ID for validation and cancellation tracking | `$MAC_GUI_LEASE_ID` |

Example:

```sh
gms-cli -format json move-window --app com.apple.finder --lease-id "$lease_id"
```

#### `gms-cli screenshot`

Capture the virtual display via ScreenCaptureKit (with cursor, no audio) and write it atomically as a PNG. Relative paths resolve against the current working directory, `~` is expanded, and parent directories are created automatically.

| Option | Description | Default |
| --- | --- | --- |
| `--out <path>` | **Required**. Output PNG file path (cannot be a directory or end with `/`) | None |
| `--lease-id <ID>` | Optional lease ID for validation and cancellation tracking | `$MAC_GUI_LEASE_ID` |

Example:

```sh
gms-cli -format json screenshot --out /tmp/virtual-desktop.png --lease-id "$lease_id"
```

#### `gms-cli release`

Release a task's lease, or forcibly terminate all tasks.

| Option | Description |
| --- | --- |
| `--lease-id <ID>` | Releases only this task's lease. Keeps the virtual display active if other leases remain (`remainingLeases > 0`); destroys the display, stops `caffeinate`, locks the screen, and hides the curtain when the last lease ends. |
| `--force` | Ends **all** active tasks (or aborts an in-progress acquisition) and locks the screen. Interrupts any other concurrent agents. |

Examples:

```sh
gms-cli -format json release --lease-id "$lease_id"
gms-cli -format json release --force
```

### 4.3 Setup & Management Commands

#### `gms-cli setup`

- Opens the interactive TUI dashboard on a TTY.
- With `-format json`, runs non-interactively and returns the same diagnostic JSON as `doctor -format json`.

#### `gms-cli doctor`

Checks daemon connectivity, LaunchAgent install/load state, all 3 local setup requirements (Accessibility, Screen Recording, Login Password), and all 4 agent Skill targets. Exits `0` only when the daemon is online and all 3 local setup items are ready; exits `1` otherwise.

```sh
NO_COLOR=1 gms-cli doctor
gms-cli doctor -format json
```

#### `gms-cli password`

Verifies and saves/updates the macOS login password in Keychain via the hidden interactive prompt.

#### `gms-cli skill`

Manages the bundled `remote-mac-gui` Skill (`SKILL.md`, `scripts/with-mac-gui.sh`, and SHA-256 receipt `.gms-checksums.json`):

| Command | Description |
| --- | --- |
| `gms-cli skill` | Opens interactive menu on a TTY; acts like `skill list` when non-interactive or `-format json` |
| `gms-cli skill list` | Lists state (`installed` / `absent` / `outdated` / `modified`), symlink status (`linked`), and path for all 4 targets |
| `gms-cli skill install --target <target>` (alias `add`) | Installs or updates a target; refuses to overwrite `modified` directories |
| `gms-cli skill uninstall --target <target>` (alias `remove`) | Removes a target; for symlinks, unlinks only the symlink and preserves the source directory; preserves extra user files in non-empty folders |
| `gms-cli skill sync` | Updates only existing recognized `outdated` copies (including unmodified v0.1 originals), skipping `absent` and preserving `modified` |

Supported `--target` values:
- `gemini` → `~/.gemini/config/skills/remote-mac-gui`
- `codex` → `~/.codex/skills/remote-mac-gui`
- `claude` → `~/.claude/skills/remote-mac-gui`
- `agents` → `~/.agents/skills/remote-mac-gui`

#### `gms-cli service`

Manages the current user's LaunchAgent (requires default socket path):

| Command | Description |
| --- | --- |
| `gms-cli service` | Opens interactive service menu on a TTY; acts like `service status` with `-format json` |
| `gms-cli service status` | Checks daemon connectivity and LaunchAgent status (ignores pending permissions/password) |
| `gms-cli service start` | Starts the registered LaunchAgent (`kickstart` if loaded, else `bootstrap`) and waits until responsive |
| `gms-cli service stop` | Stops the daemon for this login session while keeping login autostart; rejected if desktop work is active/preparing/cleaning up |
| `gms-cli service restart` | Stops and restarts the daemon (recommended after changing TCC permissions) |
| `gms-cli service install` | Registers `~/Library/LaunchAgents/net.lesir.gms.plist` and starts the daemon |
| `gms-cli service uninstall` | Stops the daemon (when idle) and removes the LaunchAgent plist; preserves app, CLI symlink, Keychain password, and Skills |

#### `gms-cli install` / `gms-cli uninstall`

- `gms-cli install`: Runs the bundled `install_local.sh` inside a signed `gms.app` to install or repair the app, CLI symlink, and LaunchAgent.
- `gms-cli uninstall`: Interactive confirmation required; must be run from `/Applications/gms.app/Contents/MacOS/gms-cli` (including via `~/.local/bin/gms-cli`). Unregisters the service, moves the app to Trash, removes the CLI symlink if owned, and preserves Keychain credentials and Skills.

> **Daemon binary flags**: `GMSDaemon` accepts `--socket <path>` (or `--socket=<path>`), `--open-ui`, `--version` / `-v`, and `--help` / `-h` for debugging or isolated testing.

---

## 5. Desktop Workflows & Multi-Agent Concurrency

### 5.1 Short Tasks (Under 5 Minutes)

Use the wrapper script [with-mac-gui.sh](../SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh):

```sh
./SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh \
  --task "Verify Safari export page and capture screenshot" -- \
  gms-cli -format json screenshot --out /tmp/safari-check.png
```

The wrapper requires `--task` (or `$GMS_TASK` / `$MAC_GUI_TASK`), acquires a lease (`--ttl 300 --watch-pid "$$" --make-virtual-main`, auto-detecting the calling agent when `--agent` is omitted), exports `MAC_GUI_LEASE_ID` to the child process, and automatically releases the lease when the command exits or receives `HUP` / `INT` / `TERM`.

### 5.2 Long or Interactive Tasks

Manage the lease explicitly in a persistent shell or orchestrator:

```sh
# 1. Acquire a lease (--task required; --watch-pid covers the task's lifetime)
lease=$(gms-cli -format json acquire \
  --task "Inspect exported files in Finder" \
  --watch-pid "$$" \
  --ttl 300 \
  --make-virtual-main) || { printf '%s\n' "$lease" >&2; exit 1; }

lease_id=$(/usr/bin/plutil -extract leaseId raw -o - - <<<"$lease")

# 2. Move windows and capture screenshots
gms-cli -format json move-window --lease-id "$lease_id" --app com.apple.finder
gms-cli -format json screenshot --lease-id "$lease_id" --out /tmp/finder-check.png

# 3. Renew before TTL expires
gms-cli -format json heartbeat --lease-id "$lease_id" --ttl 300

# 4. Release only your own lease when done
gms-cli -format json release --lease-id "$lease_id"
```

### 5.3 Multi-Task Sharing Rules

- **Concurrency limit**: Up to **32** concurrent leases share one virtual display; exceeding the limit returns `ERR_INVALID_REQUEST` (`Too many active desktop tasks`).
- **Always acquire your own lease**: Even if the desktop is already unlocked, each task should acquire and hold its own lease so another task's release does not lock the screen mid-work.
- **Shared surface**: All concurrent tasks share the same virtual display, cursor, keyboard focus, and full-screen screenshots. The first task creating the display decides `--make-virtual-main`; subsequent tasks inherit that arrangement.
- **Independent lifecycle**: Each lease has its own TTL and `--watch-pid` monitor. Expiring, releasing, or losing a watched PID removes only that lease; teardown and screen lock happen only when the final lease ends.

---

## 6. Privacy Curtain & Local Owner Takeover

### 6.1 Physical Screen Protection

Immediately after unlocking and before exposing remote work, GMS mounts full-screen black borderless windows above the shielding window level on every physical display and installs a `CGEventTap`:

- Physical mouse movement is clamped to the primary physical monitor and cannot cross onto the virtual display.
- Physical keyboard, click, drag, and scroll events are intercepted and never delivered to virtual-display apps.
- Synthetic events tagged with GMS's `MRGU` userData marker, or synthetic events from non-zero PIDs targeting the virtual display, pass through normally.

### 6.2 Reclaiming the Mac Locally

At any time, moving the mouse, clicking the screen, or pressing a key on the physical Mac reveals the unlock panel:

- **Mac Login Password**: Type your macOS login password and press Return (`Backspace` deletes, first `Esc` clears typed input, second `Esc` collapses the panel; `Cmd`/`Ctrl` shortcuts are ignored).
- **On success**: GMS immediately revokes all remote leases, destroys the virtual display, stops `caffeinate`, and hides the curtain **without locking the screen**, handing the unlocked desktop straight back to the owner. Affected agents receive `REVOKED_BY_LOCAL_USER` on subsequent calls.
- **Brute-force protection**: After **3** consecutive wrong password attempts on the curtain, GMS immediately tears down the virtual display and locks the screen.

### 6.3 Automatic Fail-Safe Locking

GMS tears down the virtual display and locks the screen (via `SACLockScreenImmediate`, with `Ctrl+Cmd+Q` + `pmset displaysleepnow` fallback) whenever:

- The last lease is released, or `release --force` is called;
- All active leases expire;
- All monitored `--watch-pid` processes exit;
- macOS announces sleep (`NSWorkspace.willSleepNotification`);
- The daemon receives `SIGTERM`, `SIGINT`, or `SIGHUP`;
- 3 consecutive wrong passwords are entered on the privacy curtain.

If screen lock confirmation is delayed, the privacy curtain remains mounted until lock is confirmed.

---

## 7. JSON Protocol, Exit Codes & Error Codes

### 7.1 Exit Codes

| Exit Code | Meaning |
| --- | --- |
| `0` | Success (including clean exit or `Ctrl+C` cancellation in interactive mode) |
| `1` | Runtime error (daemon offline, IPC/permission/unlock failure, `doctor` not ready, etc.) |
| `2` | Usage or argument error (unknown command/flag, invalid TTL, missing required option, interactive command on non-TTY, etc.) |

### 7.2 JSON Response Shapes

With `-format json`, responses are single-line UTF-8 JSON with sorted keys, unescaped `/`, and UTC ISO 8601 timestamps:

- **`status`**
  ```json
  {"activeLease":null,"activeLeases":[],"displaysAsleep":false,"ok":true,"screenLocked":true,"sessionOnConsole":true,"setup":{"accessibilityGranted":true,"credentialStored":true,"screenRecordingGranted":true},"systemAsleep":false,"windowCaptureState":"screenLocked"}
  ```
  `windowCaptureState` values:

  | Value | Meaning |
  | --- | --- |
  | `available` | ScreenCaptureKit successfully sampled a visible app window |
  | `screenLocked` | Screen is locked; windows cannot be captured |
  | `offConsole` | User session is not active on the local console |
  | `permissionRequired` | Screen Recording permission is missing |
  | `noWindows` | No visible non-desktop app windows exist |
  | `unavailable` | Window capture currently unavailable |
  | `unknown` | Unknown state (e.g. WindowServer probe timed out after 2s) |

- **`acquire`**
  ```json
  {"agentId":"browser-worker-1","bounds":{"height":1080,"width":1920,"x":0,"y":0},"expiresAt":"2026-12-15T09:30:00Z","leaseId":"...","ok":true,"taskName":"Verify Safari page","virtualDisplayId":4}
  ```
- **`heartbeat`**
  ```json
  {"expiresAt":"2026-12-15T09:35:00Z","leaseId":"...","ok":true}
  ```
- **`move-window`**
  ```json
  {"displayId":4,"movedWindows":1,"ok":true}
  ```
- **`screenshot`**
  ```json
  {"height":2160,"ok":true,"path":"/tmp/virtual-desktop.png","width":3840}
  ```
- **`release`**
  ```json
  {"ok":true,"released":true,"remainingLeases":0,"screenLocked":true}
  ```
- **`doctor` / `skill` / `service`**
  ```json
  {"launchAgentInstalled":true,"launchAgentLoaded":true,"message":"桌面服务在线","ok":true,"ready":true,"serviceOnline":true,"setup":{"accessibilityGranted":true,"credentialStored":true,"screenRecordingGranted":true},"skills":[...],"socket":"/Users/you/Library/Application Support/GMS/daemon.sock","tasks":0,"version":"1.0.0"}
  ```
- **Error response**
  ```json
  {"errorCode":"ERR_DAEMON_UNAVAILABLE","message":"...","ok":false}
  ```

### 7.3 Error Codes

| Error Code | Meaning | Recommended Action |
| --- | --- | --- |
| `ERR_NOT_ON_CONSOLE` | User session is not active on the local console (FileVault pre-login or switched user) | Log in at the console or switch back to this user |
| `REVOKED_BY_LOCAL_USER` | The local owner authenticated on the curtain and reclaimed the Mac | **Stop all GUI actions immediately** and yield control |
| `ERR_UNLOCK_FAILED` | Display wake, secure login field detection, or unlock timed out / failed | Check lock screen state and verify the stored Keychain password matches the current macOS login password |
| `ERR_PERMISSION_DENIED` | Missing Accessibility/Screen Recording permission, unset password, or locked/denied Keychain | Run `gms-cli doctor` and `gms-cli setup`, unlock Login Keychain, and restart the service if needed |
| `ERR_NO_ACTIVE_LEASE` | No active lease, or lease expired / releasing / still acquiring | Inspect `gms-cli status` and call `acquire` again |
| `ERR_LEASE_MISMATCH` | Provided `--lease-id` does not match any active lease | Check for typos or whether your lease already expired/released |
| `ERR_INVALID_REQUEST` | Invalid arguments, missing required parameter, daemon in maintenance, or 32-lease limit reached | Fix command parameters or retry once tasks finish |
| `ERR_INVALID_TTL` | `--ttl` is not an integer within `5`–`1800` seconds | Pass a valid integer such as `--ttl 300` |
| `ERR_VIRTUAL_DISPLAY_FAILED` | Failed to create, bring online, or arrange `CGVirtualDisplay` | Check the local graphical session and retry |
| `ERR_SCREENSHOT_FAILED` | ScreenCaptureKit capture or PNG file write failed | Check output path permissions, disk space, and virtual display state |
| `ERR_WINDOW_MOVE_FAILED` | No matching running app or no movable windows found | Verify the app is running with at least one standard window and check its name or Bundle ID |
| `ERR_DAEMON_UNAVAILABLE` | Cannot connect to daemon, socket missing/unauthorized, or request timed out (20s default) | Run `gms-cli service start` or `gms-cli doctor` and confirm same macOS user |
| `ERR_INTERNAL` | Internal daemon error, unconfirmed screen lock, or malformed IPC response | Verify `gms-cli` and `gms.app` versions match and inspect daemon logs |

---

## 8. Environment Variables

### Runtime Variables

| Variable | Scope | Description |
| --- | --- | --- |
| `GMS_SOCKET` | `gms-cli`, `GMSDaemon` | Custom Unix socket path (overridden by `--socket`) |
| `MAC_GUI_LEASE_ID` | `move-window`, `screenshot`, `with-mac-gui.sh` | Default lease ID; automatically exported by `with-mac-gui.sh` to child processes |
| `GMS_TASK` / `MAC_GUI_TASK` | `acquire`, `with-mac-gui.sh` | Task description (overridden by `--task`; required when `--task` is omitted) |
| `GMS_AGENT` / `MAC_GUI_AGENT` | `acquire`, `with-mac-gui.sh` | Explicit agent name override (overridden by `--agent`) |
| `ANTIGRAVITY_*` / `AGY_*` | `acquire` | Auto-identifies agent as `agy` when unset |
| `CLAUDECODE` / `CLAUDE_CODE_*` | `acquire` | Auto-identifies agent as `Claude Code` when unset |
| `CODEX_THREAD_ID` / `CODEX_SESSION_ID` / `CODEX_SANDBOX` | `acquire` | Auto-identifies agent as `Codex` when unset |
| `GEMINI_CLI` / `GEMINI_SESSION_ID` | `acquire` | Auto-identifies agent as `Gemini CLI` when unset |
| `CURSOR_AGENT` / `CURSOR_TRACE_ID` | `acquire` | Auto-identifies agent as `Cursor` when unset |
| `NO_COLOR` | `gms-cli` | Disables ANSI colors whenever set |
| `TERM` | `gms-cli` | Setting `TERM=dumb` disables ANSI escape sequences and colors |

> Build and install environment variables (`BUILD_DIR`, `SIGN_IDENTITY`, `PROVISIONING_PROFILE`, `KEYCHAIN_ACCESS_GROUP`, `APP_SRC`, `APP_DEST`, `BIN_DIR`, `LAUNCH_AGENTS_DIR`, `SKIP_LAUNCHCTL`) are documented in [Section 2](#2-building-signing-installing--upgrading).

---

## 9. Logging & Troubleshooting

### 9.1 Logs & Lease Audit Trail

- **Lease audit log (OSLog)**: Every `acquire` request (task name, agent ID, watched PID, granted lease ID or error code) is logged under `subsystem == "net.lesir.gms"` and `category == "leases"`:
  ```sh
  /usr/bin/log show --last 1h --style compact \
    --predicate 'subsystem == "net.lesir.gms" AND category == "leases"'
  ```
- **LaunchAgent stdout/stderr logs**:
  - `/tmp/net.lesir.gms.out.log`
  - `/tmp/net.lesir.gms.err.log`

### 9.2 Common Issues

1. **Accessibility or Screen Recording was enabled in System Settings, but `gms-cli doctor` still reports pending**
   - Run `gms-cli service restart` and re-run `gms-cli doctor`.
   - If you rebuilt with ad-hoc signing, remove the old `GMS` entry in System Settings and add it again.
2. **Interactive commands fail over SSH**
   - `setup`, `password`, and bare `gms-cli` require a real PTY. Connect with `ssh -t <host> gms-cli`, or use non-interactive subcommands with `-format json` in scripts.
3. **`gms-cli service stop` or upgrade fails saying desktop is busy**
   - The daemon rejects maintenance stops while leases are active, acquiring, or tearing down. Inspect `gms-cli status` and wait for tasks to finish, or explicitly clear all leases with `gms-cli release --force`.
4. **`ERR_NOT_ON_CONSOLE`**
   - The Mac is still at the FileVault pre-login screen after reboot, or another macOS user is currently active on the physical console. Log into the target user session locally first.
5. **Keychain locked or unlock fails after changing your macOS login password**
   - Unlock the `login` keychain in Keychain Access, and re-run `gms-cli password` whenever you change your macOS login password.
6. **`gms-cli status` does not respond when the Mac is asleep**
   - A fully sleeping Mac suspends user-space daemons (responses only work when awake or in dark wake). Adjust macOS Energy/Battery settings (e.g., prevent automatic sleep on power adapter or Wake for network access) if you need unattended remote availability.
