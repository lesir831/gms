<div align="center">
  <img src="docs/assets/app-icon.png" alt="GMS App Icon" width="112" height="112" />
  <h1>GMS · Give Me Screen</h1>
  <p>Shared macOS virtual desktop & physical privacy curtain for SSH sessions, automation scripts, and AI agents</p>
  <p>
    <a href="https://github.com/lesir831/gms/releases/latest"><img src="https://img.shields.io/github/v/release/lesir831/gms?style=flat-square" alt="Release" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>
  <p><a href="README.md">中文</a> | English</p>
</div>

**GMS (Give Me Screen)** is a macOS shared-desktop and privacy-curtain utility for SSH sessions, automation scripts, and AI agents. It wakes and unlocks an already logged-in macOS graphical session on demand, creates an isolated HiDPI virtual display shared by remote GUI tasks, covers all physical monitors with a privacy curtain, and automatically tears down and locks the screen when tasks finish, watched processes exit, leases expire, or the Mac goes to sleep.

For full command flags, JSON schemas, multi-task workflows, privacy curtain behavior, and troubleshooting, see **[Full Usage Guide (English)](docs/USAGE.en.md)** | **[完整使用说明（中文）](docs/USAGE.zh-CN.md)**.

## Key Features

- **On-Demand Unlock & Virtual Display Isolation**: Unlocks the console session using the locally verified macOS login password stored in Keychain, and brings up an extended `1920 × 1080 @ 60Hz HiDPI` (`3840 × 2160 px`) virtual display without hardware mirroring.
- **Physical Privacy Curtain & Local Owner Takeover**: Covers every physical monitor with a full-screen black shielding window and blocks hardware input from reaching the virtual display during remote work. Moving the mouse, clicking, or pressing a key reveals the unlock panel; enter your macOS login password and press Return to reclaim the desktop immediately (stopping all remote desktop operations without locking the screen). Three consecutive wrong password attempts immediately lock the screen.
- **Headless Background Daemon + On-Demand Control Center GUI**: `GMSDaemon` runs silently as a per-user `Aqua` LaunchAgent (`net.lesir.gms`) with no Dock icon, no menu bar item, and no resident UI. Double-click `/Applications/gms.app` whenever you want to inspect status, grant permissions, save your Mac login password, customize privacy black-screen copy, install AI assistant Skills, or manage the service. **Closing the window terminates the GUI process immediately** without affecting the background daemon.
- **Multi-Task Shared Leases**: Up to **32** concurrent tasks can independently acquire, renew (`--ttl`, 5–1800 seconds), and release leases on the shared virtual display, with automatic cleanup when a watched PID (`--watch-pid`) exits. The virtual display is destroyed and the screen is locked only after the last task releases.
- **Built-In Agent Skill Management & CLI Console**: Install, update, sync, or remove the bundled `remote-mac-gui` Skill for Gemini / Antigravity, Codex, Claude Code, and generic Agents from either the Control Center GUI or `gms-cli`. Full terminal TUI and single-line JSON output (`-format json`) remain first-class citizens.
- **Local-Only Security & Fail-Safe Locking**: Communicates strictly over a per-user Unix domain socket (`0600` permissions + `LOCAL_PEERCRED` same-UID verification). Passwords never cross IPC, CLI arguments, environment variables, or JSON. Signal and sleep hooks trigger synchronous emergency screen locking before shutdown or sleep.

## Requirements

- **OS**: macOS 14.0 (Sonoma) or later (Apple Silicon)
- **Session Precondition**: The target macOS user must already be logged into the local console (locked screen is supported; FileVault pre-login and fast-user-switched inactive sessions are not)
- **Building from Source (Optional)**: Swift 6 toolchain (Xcode 16+ / Swift 6.0+)
- **Interactive TUI over SSH (Optional)**: Allocate a PTY when launching the interactive console over SSH, e.g. `ssh -t mac gms-cli`

## Installation (Recommended: macOS App DMG)

1. Download the signed & notarized **`GMS-1.0.2-arm64.dmg`** from **[GitHub Releases](https://github.com/lesir831/gms/releases/latest)**.
2. Open the DMG and drag **`gms.app`** into **`Applications`**.
3. Double-click **`/Applications/gms.app`** to open the Control Center.
4. To expose `gms-cli` on your shell path (`~/.local/bin/gms-cli`) and register the LaunchAgent from the bundle, you can optionally run:
   ```sh
   /Applications/gms.app/Contents/MacOS/gms-cli install
   ```

## First-Time Setup (Recommended: Control Center GUI)

Open `/Applications/gms.app` and walk through the tabs on the left. Once configured, simply close the window — the GUI process exits cleanly while the background daemon stays running:

1. **Start Background Service (*Status Overview* / *Background Service*)**: If the daemon is not running yet, click **Start Background Service** or **Enable Login Autostart** to register and start the silent LaunchAgent (`net.lesir.gms`).
2. **Grant System Permissions (*Permissions & Password*)**:
   - **Accessibility**: Click **Open Settings** and enable `GMS` under *System Settings → Privacy & Security → Accessibility* (required for auto-unlock, curtain event interception, and moving windows).
   - **Screen Recording**: Click **Open Settings** and enable `GMS` under *System Settings → Privacy & Security → Screen Recording* (required for on-demand virtual display screenshots and periodic `16×16` readability probes while the Control Center is open; probe samples are never stored or uploaded, and no continuous recording occurs).
   - If macOS does not reflect newly granted permissions immediately, click **Restart Background Service** right inside the Control Center (the window stays open).
3. **Save Mac Login Password (*Permissions & Password*)**: Enter your macOS account login password (not your Apple ID password) and click **Verify & Save**. GMS verifies it offline via OpenDirectory and stores an encrypted copy in your local macOS Keychain without modifying your system password.
4. **Integrate AI Assistants (*AI Assistant Integration*)**: Pick your AI tools (Gemini / Antigravity, Codex, Claude Code, or other generic Agents) and click **Install Guide** to write the Skill guide, helper script, and manifest. Start a new chat or restart the AI tool to load it.
5. **Customize Black-Screen Copy (*Privacy Screen Copy*, optional)**: Pick a preset or edit the primary/secondary monitor text with a live preview.

## CLI Direct Installation & Terminal Setup (SSH / Headless / Source)

GMS preserves full CLI installation, setup, and diagnostics for SSH workflows and building from source:

### Build & Install from Source

```sh
./scripts/build_bundle.sh
./scripts/install_local.sh
```

- `scripts/build_bundle.sh` builds release binaries and icon assets, and automatically signs with `Developer ID Application` (Hardened Runtime + secure timestamp) or `Apple Development` (override via `SIGN_IDENTITY`, or falls back to ad-hoc signing).
- `scripts/install_local.sh` verifies signatures, installs `/Applications/gms.app`, registers `~/Library/LaunchAgents/net.lesir.gms.plist`, creates `~/.local/bin/gms-cli`, and syncs recognized older Skills. Upgrades refuse to interrupt active desktop leases and automatically roll back on failure.
- To install or repair the LaunchAgent and CLI symlink directly from an already-copied `/Applications/gms.app`, run:
  ```sh
  /Applications/gms.app/Contents/MacOS/gms-cli install
  ```

### Configure Entirely via CLI

```sh
gms-cli setup                          # Open the interactive terminal console (use ssh -t over SSH)
gms-cli password                       # Verify and save/update Mac login password via hidden prompt
gms-cli skill list                     # List Skill installation states across all 4 targets
gms-cli skill install --target codex   # Install Skill for a target (gemini / codex / claude / agents)
gms-cli skill sync                     # Sync installed outdated Skills
gms-cli service restart                # Restart background daemon after granting permissions
gms-cli doctor                         # Full diagnostics (supports -format json)
gms-cli uninstall                      # Interactively uninstall app, CLI symlink, and service (keeps Keychain & Skills)
```

## Common CLI Commands

Run `gms-cli` on an interactive terminal to open the console (`↑`/`↓` or `j`/`k` or `1`–`9` to navigate, `Enter`/`Space` to confirm, `Esc`/`q` to go back).

### Desktop Task Commands

| Command | Purpose | Example |
| --- | --- | --- |
| `gms-cli status` | Show lock, sleep, window capture state, active tasks, and leases | `gms-cli status -format json` |
| `gms-cli acquire` | Acquire a shared desktop lease (`--task` required) | `gms-cli acquire --task "Verify Safari login state" --ttl 300 --make-virtual-main` |
| `gms-cli heartbeat` | Renew an active lease | `gms-cli heartbeat --lease-id <ID> --ttl 300` |
| `gms-cli move-window` | Move an app's windows onto the virtual display | `gms-cli move-window --app com.apple.finder --lease-id <ID>` |
| `gms-cli screenshot` | Capture the virtual display to a PNG file | `gms-cli screenshot --out ./desktop.png --lease-id <ID>` |
| `gms-cli release` | Release a lease; locks the screen when the last lease ends | `gms-cli release --lease-id <ID>` (or `--force` to end all tasks) |

### Global Options & Output Behavior

- `-format <text|json>` (also `--format`): Defaults to human-readable Chinese text wrapped to terminal width; with `json`, both successes and errors are emitted as single-line JSON on stdout.
- `--socket <path>`: Override the daemon Unix socket path (defaults to `$GMS_SOCKET`, otherwise `~/Library/Application Support/GMS/daemon.sock`).
- Color control: ANSI colors are disabled automatically when stdout/stderr is redirected, `TERM=dumb`, or `NO_COLOR=1`.
- Help & version: `gms-cli --help`, `gms-cli <command> --help`, `gms-cli help <command>`, `gms-cli --version`.

## Scripting & Agent Integration

Four optional Skill targets are supported independently (manageable via `gms.app` or `gms-cli skill`):

| `--target` | Agent | Default Path |
| --- | --- | --- |
| `gemini` | Gemini / Antigravity | `~/.gemini/config/skills/remote-mac-gui` |
| `codex` | Codex | `~/.codex/skills/remote-mac-gui` |
| `claude` | Claude Code | `~/.claude/skills/remote-mac-gui` |
| `agents` | Generic AI Assistants | `~/.agents/skills/remote-mac-gui` |

For commands finishing within 5 minutes, use [with-mac-gui.sh](SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh) bundled with the Skill. It acquires a lease, automatically identifies the calling agent (`Claude Code`, `Codex`, `agy`, `Gemini CLI`, etc.), exports `MAC_GUI_LEASE_ID` to the child command, and releases the lease automatically on exit or termination signals:

```sh
./SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh \
  --task "Verify Safari export page and capture screenshot" -- \
  gms-cli -format json screenshot --out /tmp/safari-check.png
```

See [SkillBundle/remote-mac-gui/SKILL.md](SkillBundle/remote-mac-gui/SKILL.md) and the [Full Usage Guide](docs/USAGE.en.md) for detailed agent conventions.

## Security Notes

- Grant access to this macOS user account only to trusted users, scripts, and agents. Concurrent tasks share the same virtual display, keyboard focus, mouse cursor, and full-screen screenshots.
- When active, the daemon synchronously triggers an emergency screen lock on `SIGTERM`/`SIGINT`/`SIGHUP` or `NSWorkspace.willSleepNotification`. Maintenance commands such as `gms-cli service stop` are rejected while the desktop is preparing, active, or cleaning up.
- If the local owner enters their macOS login password on the privacy curtain, all active leases are revoked immediately and agents receive `REVOKED_BY_LOCAL_USER` so they can stop desktop actions right away.

## Repository Layout & Verification

```text
Sources/
  GMSDaemon/                # Headless daemon entrypoint, ephemeral Control Center GUI client, IPC client, password helper
  GMSDaemonCore/            # Lease state machine, unlock engine, virtual display, privacy curtain, IPC server
  MacGUI/                   # gms-cli entrypoint, argument parser, text/JSON output, management commands
  GMSConsole/               # Width-adaptive terminal TUI renderer, menus, hidden password input
  GMSManagement/            # LaunchAgent & agent Skill manager
  SharedProtocol/           # IPC request/response DTOs, error codes, shared constants
  CPrivateBridge/           # CGVirtualDisplay, console session state, immediate screen lock bridge
  CTerminal/                # Raw terminal I/O, window size queries, secure memory erasure
Resources/                  # Info.plist, entitlements, LaunchAgent template, Liquid Glass & ICNS app icons
SkillBundle/remote-mac-gui/ # Bundled agent Skill and with-mac-gui.sh wrapper script
scripts/                    # Bundle build/sign, DMG notarization, local install, and PTY TUI test scripts
docs/                       # Detailed usage guides (Chinese & English)
```

Run unit tests and PTY console tests:

```sh
swift test
python3 scripts/test_tui.py
```

`scripts/test_tui.py` exercises terminal rendering, color handling, single-line JSON output, and the hidden password prompt (cancelling before submission) inside an isolated temporary home directory. Real TCC permission grants, Keychain writes, screen unlock, and local takeover should be verified manually in a live macOS desktop session.

## License

This project is licensed under the [MIT License](LICENSE).
