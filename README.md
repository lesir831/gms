<div align="center">
  <img src="docs/assets/app-icon.png" alt="GMS App Icon" width="112" height="112" />
  <h1>GMS · Give Me Screen</h1>
  <p>面向 SSH、自动化脚本与 AI 智能体的 macOS 共享虚拟桌面与物理屏黑屏隐私保护工具</p>
  <p>
    <a href="https://github.com/lesir831/gms/releases/latest"><img src="https://img.shields.io/github/v/release/lesir831/gms?style=flat-square" alt="Release" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>
  <p>中文 | <a href="README.en.md">English</a></p>
</div>

**GMS（Give Me Screen）** 是一款面向 macOS 的共享桌面与隐私保护工具，适用于 SSH 远程会话、自动化脚本与 AI 智能体。它可以在本机物理屏幕保持黑屏隐私保护的前提下，按需唤醒并解锁当前已登录的 macOS 图形会话，创建独立的 HiDPI 虚拟显示器供远程 GUI 任务共享使用，并在任务结束、进程退出、租约到期或本机休眠时自动清理并锁屏。

详细命令参数、JSON 协议、多任务协作、隐私遮罩机制与排障指南，请参阅 **[完整使用说明（中文）](docs/USAGE.zh-CN.md)** | **[Full Usage Guide (English)](docs/USAGE.en.md)**。

## 核心特性

- **按需远程解锁与虚拟屏隔离**：通过系统钥匙串中已验证的 Mac 登录密码自动解锁桌面，并创建独立的 `1920 × 1080 @ 60Hz HiDPI`（`3840 × 2160 px`）扩展虚拟显示器，不开启硬件镜像。
- **物理屏黑屏隐私保护与机主接管**：远程任务期间在所有物理显示器上覆盖全屏黑色保护遮罩，拦截本地硬件输入，防止误操作和画面泄露。机主可随时移动鼠标、点击屏幕或按键唤出解锁面板，输入 Mac 登录密码按回车即可接管桌面（立即停止所有远程任务对本机桌面的操作并撤下遮罩，不锁屏）；连续输错 3 次密码则立即锁屏。
- **静默后台守护进程 + 按需图形控制中心**：`GMSDaemon` 作为用户级 LaunchAgent（`net.lesir.gms`）在 `Aqua` 会话中静默常驻运行（无 Dock 图标、无菜单栏图标、不加载界面）。双击打开 `/Applications/gms.app` 时会拉起独立的控制中心窗口，完成权限授权、密码录入、黑屏文案自定义、AI 助手 Skill 安装与后台服务管理；**关闭窗口即直接退出界面进程**，不影响后台服务运行。
- **多任务共享租约**：同一虚拟屏支持最多 **32** 个并发任务各自申请、续期与释放租约，按监控进程（`--watch-pid`）与有效期（`--ttl`，5–1800 秒）自动回收；仅在最后一项任务结束后才销毁虚拟屏并锁屏。
- **内置 AI 助手 Skill 与 CLI 控制台**：图形界面与命令行均支持一键安装、同步或移除 `remote-mac-gui` Skill（支持 Gemini / Antigravity、Codex、Claude Code 与其他通用 AI 工具），并完整保留 `gms-cli` 终端控制台（TUI）与单行 JSON 接口（`-format json`）。
- **本地安全与故障保护**：仅通过当前用户私有的 Unix Domain Socket（`0600` 权限 + `LOCAL_PEERCRED` 同 UID 校验）通信；密码不经过 IPC、命令行参数、环境变量或 JSON；监听系统休眠与终止信号，在异常退出或合盖休眠前同步紧急锁屏。

## 运行要求

- **操作系统**：macOS 14.0（Sonoma）或更高版本（Apple Silicon）
- **会话前提**：目标 macOS 账号已完成开机/FileVault 登录并位于本机图形控制台（支持锁屏状态，不支持 FileVault 预登录或已切换至其他用户会话）
- **源码构建（可选）**：如需自行从源码编译，需要支持 Swift 6 的工具链（Xcode 16+ / Swift 6.0+）
- **SSH 终端控制台（可选）**：通过 SSH 使用交互界面时需分配伪终端，例如 `ssh -t mac gms-cli`

## 安装（推荐：通过应用安装包）

1. 前往 **[GitHub Releases](https://github.com/lesir831/gms/releases/latest)** 下载最新签名并公证的 **`GMS-1.0.0-arm64.dmg`**。
2. 打开 DMG，将 **`gms.app`** 拖入 **`Applications`（应用程序）** 文件夹。
3. 双击打开 **`/Applications/gms.app`** 启动控制中心。
4. 如需在终端直接使用 `gms-cli` 命令，可执行一次包内安装命令建立 `~/.local/bin/gms-cli` 软链接并注册后台服务：
   ```sh
   /Applications/gms.app/Contents/MacOS/gms-cli install
   ```

## 首次配置（推荐：在 `gms.app` 图形界面完成）

双击打开 `/Applications/gms.app` 后，按左侧导航依次完成配置，完成后直接关闭窗口即可（关闭窗口会退出 GUI 进程，后台服务继续静默运行）：

1. **启动后台服务（状态总览 / 后台服务）**：若首次打开提示后台服务未运行，点击「**启动后台服务**」或「**开启开机自启**」，GMS 会自动注册并启动静默后台守护进程（`net.lesir.gms`）。
2. **系统权限授权（权限与密码）**：
   - **辅助功能**：点击「前往开启」，在「系统设置 → 隐私与安全性 → 辅助功能」中打开 `GMS`（用于自动解锁、黑屏保护期间拦截本地误触与移动窗口）。
   - **屏幕录制**：点击「前往开启」，在「系统设置 → 隐私与安全性 → 屏幕录制」中打开 `GMS`（用于 AI 任务按需保存虚拟屏截图，以及控制中心打开时定期做 16×16 微型窗口可读性采样；检测用小图不保留、不上传，也不持续录屏）。
   - 勾选后若状态未立即刷新，点击「**重启后台服务**」即可生效（窗口不会关闭）。
3. **录入 Mac 登录密码（权限与密码）**：在「Mac 登录密码」卡片中直接输入当前 Mac 登录密码（不是 Apple ID 密码）并点击「**验证并保存**」。GMS 会离线校验并将副本加密保存在本机系统钥匙串中，不会修改系统密码，也不会上传网络。
4. **接入 AI 助手（AI 助手接入）**：选择你常用的 AI 工具（Gemini / Antigravity、Codex、Claude Code 或其他通用 AI 助手），点击「**安装指南**」一键写入使用说明、辅助脚本与校验文件；随后新建或重启该 AI 对话即可生效。
5. **自定义黑屏文案（黑屏文案，可选）**：在「黑屏文案」页可选择快捷预设（默认说明 / 极简防窥 / 办公勿动）或自定义主屏/副屏提示，并实时预览黑屏与解锁界面效果。

## CLI 直装与终端配置（SSH / 无桌面 / 源码开发）

GMS 完整保留了命令行直接安装、配置与排障能力，适合通过 SSH 运维或在本地从源码构建：

### 从源码构建与安装

```sh
./scripts/build_bundle.sh
./scripts/install_local.sh
```

- `scripts/build_bundle.sh` 会自动编译 Release 二进制与图标资产，并优先使用钥匙串中的 `Developer ID Application` 或 `Apple Development` 证书签名（启用 Hardened Runtime；可通过 `SIGN_IDENTITY` 指定，无证书时回退 ad-hoc 签名）。
- `scripts/install_local.sh` 会校验签名、安装到 `/Applications/gms.app`、注册用户级 LaunchAgent `net.lesir.gms`、创建 `~/.local/bin/gms-cli` 软链接并自动同步旧版 Skill；升级遇到活动任务时会自动中止以防误中断，失败时自动回滚。
- 如仅从已拷贝到 `/Applications/gms.app` 的应用包中初始化或修复服务与命令行链接，可直接执行：
  ```sh
  /Applications/gms.app/Contents/MacOS/gms-cli install
  ```

### 通过 CLI 完成全部配置

```sh
gms-cli setup                          # 打开交互式中文终端控制台（SSH 需 ssh -t）
gms-cli password                       # 在隐藏输入框中验证并保存/更新 Mac 登录密码（切勿在命令行参数中传密码）
gms-cli skill list                     # 查看各 AI 助手 Skill 安装状态
gms-cli skill install --target codex   # 为指定助手安装 Skill（支持 gemini / codex / claude / agents）
gms-cli skill sync                     # 同步更新已安装的旧版 Skill
gms-cli service restart                # 授权权限后重启后台服务
gms-cli doctor                         # 诊断服务、权限、密码与 Skill 完整状态（支持 -format json）
gms-cli uninstall                      # 交互确认后卸载应用、命令与服务（保留钥匙串密码与 Skill）
```

## 常用 CLI 命令

直接运行 `gms-cli` 可打开中文控制台，使用 `↑`/`↓`（或 `j`/`k`、`1`–`9`）选择，`Enter`/`Space` 确认，`Esc`/`q` 返回。

### 桌面任务命令

| 命令 | 用途 | 常用示例 |
| --- | --- | --- |
| `gms-cli status` | 查看锁屏、休眠、窗口捕捉状态、活动任务与租约 | `gms-cli status -format json` |
| `gms-cli acquire` | 为当前任务申请共享桌面租约（`--task` 必填） | `gms-cli acquire --task "检查 Safari 登录状态" --ttl 300 --make-virtual-main` |
| `gms-cli heartbeat` | 为指定租约续期 | `gms-cli heartbeat --lease-id <ID> --ttl 300` |
| `gms-cli move-window` | 将指定应用窗口移至共享虚拟屏 | `gms-cli move-window --app com.apple.finder --lease-id <ID>` |
| `gms-cli screenshot` | 截取共享虚拟屏并保存为 PNG | `gms-cli screenshot --out ./desktop.png --lease-id <ID>` |
| `gms-cli release` | 释放当前任务租约；全部释放后自动锁屏 | `gms-cli release --lease-id <ID>`（或 `--force` 结束全部任务） |

### 全局选项与输出约定

- `-format <text|json>`（亦支持 `--format`）：默认输出自适应列宽的中文文本；指定 `json` 时，无论成功或失败均在标准输出写入单行 JSON。
- `--socket <路径>`：指定后台服务通信路径（默认读取 `$GMS_SOCKET`，否则为 `~/Library/Application Support/GMS/daemon.sock`）。
- 颜色控制：输出重定向到文件/管道、设置 `TERM=dumb` 或 `NO_COLOR=1` 时自动关闭 ANSI 颜色。
- 帮助与版本：`gms-cli --help`、`gms-cli <命令> --help`、`gms-cli help <命令>`、`gms-cli --version`。

## 脚本与智能体集成

支持以下四个可选 Skill 目标（可在 `gms.app` 的「AI 助手接入」页或 `gms-cli skill` 中独立管理）：

| `--target` | 智能体 | 默认路径 |
| --- | --- | --- |
| `gemini` | Gemini / Antigravity | `~/.gemini/config/skills/remote-mac-gui` |
| `codex` | Codex | `~/.codex/skills/remote-mac-gui` |
| `claude` | Claude Code | `~/.claude/skills/remote-mac-gui` |
| `agents` | 其他通用 AI 助手 | `~/.agents/skills/remote-mac-gui` |

对于 5 分钟内完成的短任务，可使用随 Skill 分发的 [with-mac-gui.sh](SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh)，它会自动申请租约、自动识别当前智能体（`Claude Code` / `Codex` / `agy` / `Gemini CLI` 等）、向子进程注入 `MAC_GUI_LEASE_ID`，并在命令结束或收到中断信号时自动释放：

```sh
./SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh \
  --task "核对 Safari 导出页面并截图" -- \
  gms-cli -format json screenshot --out /tmp/safari-check.png
```

具体智能体工作流与约定另见 [SkillBundle/remote-mac-gui/SKILL.md](SkillBundle/remote-mac-gui/SKILL.md) 及 [完整使用说明](docs/USAGE.zh-CN.md)。

## 安全说明

- 仅向可信的用户、脚本和智能体开放当前 macOS 账号访问权；多个并发任务共享同一虚拟屏、输入焦点、鼠标与整屏截图。
- 后台服务在租约期间若收到 `SIGTERM`/`SIGINT`/`SIGHUP` 或系统即将休眠，会同步执行紧急锁屏；若正在准备、使用或清理桌面，`gms-cli service stop` 等维护操作会被拒绝。
- 本机用户通过黑屏解锁面板输入 Mac 登录密码完成验证后，所有远程任务将立即收到 `REVOKED_BY_LOCAL_USER`，应马上停止对本机桌面的操作。

## 项目结构与验证

```text
Sources/
  GMSDaemon/                # 静默守护进程入口、独立按需控制中心 GUI 进程、Unix Socket 客户端、前台密码助手
  GMSDaemonCore/            # 租约状态机、自动解锁、虚拟显示器、隐私遮罩、Unix Socket 服务
  MacGUI/                   # gms-cli 入口、参数解析、中文/JSON 渲染与管理流程
  GMSConsole/               # 自适应终端 TUI 布局、交互菜单与隐藏密码输入
  GMSManagement/            # LaunchAgent 与智能体 Skill 管理器
  SharedProtocol/           # IPC 请求/响应模型、错误码与常量定义
  CPrivateBridge/           # CGVirtualDisplay、会话状态与立即锁屏桥接
  CTerminal/                # 终端原始模式、窗口尺寸与安全内存擦除
Resources/                  # Info.plist、Entitlements、LaunchAgent 模板与 Liquid Glass/ICNS 图标
SkillBundle/remote-mac-gui/ # 内置智能体 Skill 与 with-mac-gui.sh 封装脚本
scripts/                    # 打包签名、DMG 发布/公证、本地安装与 PTY 端到端测试脚本
docs/                       # 中英文详细使用说明
```

运行单元测试与终端交互测试：

```sh
swift test
python3 scripts/test_tui.py
```

`scripts/test_tui.py` 在隔离的临时主目录与真实 PTY 中验证终端渲染、颜色策略、JSON 输出及隐藏密码输入（在提交前取消）。真实系统授权、钥匙串写入、自动解锁与物理屏接管需在本机图形会话中单独验证。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
