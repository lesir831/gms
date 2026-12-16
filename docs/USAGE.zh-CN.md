# GMS（Give Me Screen）完整使用说明

中文 | [English](USAGE.en.md) · [返回 README](../README.md)

本文档基于 GMS `v1.0.0` 代码编写，涵盖工作原理、应用安装与构建签名、图形控制中心与终端控制台配置、全部 CLI 命令与参数、多任务共享工作流、隐私遮罩与机主接管、JSON 协议与错误码、环境变量及常见排障方法。

---

## 目录

1. [工作原理与架构](#1-工作原理与架构)
2. [构建、签名、安装与升级](#2-构建签名安装与升级)
3. [首次配置、图形控制中心与终端控制台（TUI）](#3-首次配置图形控制中心与终端控制台tui)
4. [CLI 命令参考](#4-cli-命令参考)
5. [桌面任务工作流与多智能体并发](#5-桌面任务工作流与多智能体并发)
6. [物理屏隐私遮罩与机主接管](#6-物理屏隐私遮罩与机主接管)
7. [JSON 协议、退出码与错误码](#7-json-协议退出码与错误码)
8. [环境变量参考](#8-环境变量参考)
9. [日志审计与常见问题排查](#9-日志审计与常见问题排查)

---

## 1. 工作原理与架构

GMS 由两个核心二进制组成，均封装在 `/Applications/gms.app` 内：

- **后台守护进程与按需控制中心（`GMSDaemon`）**：后台服务作为当前用户的 `Aqua` 图形会话 LaunchAgent（`net.lesir.gms`）静默常驻运行（无 Dock 图标、无菜单栏图标、不加载控制中心视图），核心负责权限检测、自动解锁、创建虚拟屏、挂载物理屏隐私遮罩、维护租约状态机、防止系统休眠（`caffeinate`）以及执行窗口移动与截图。双击 `/Applications/gms.app` 会拉起一个独立的按需控制中心界面进程（通过 Unix Socket 连接后台服务）；关闭窗口即直接退出界面进程，不影响后台服务运行；远程任务启动时也会自动退出界面进程，避免干扰隐私遮罩。
- **命令行工具（`gms-cli`）**：通过 `~/.local/bin/gms-cli` 软链接提供，使用仅当前用户可访问的本地 Unix Domain Socket（默认 `~/Library/Application Support/GMS/daemon.sock`，目录 `0700`、套接字 `0600`、`LOCAL_PEERCRED` 同 UID 校验）与守护进程通信，采用单行 `\n` 分隔的 UTF-8 JSON 协议（单条消息上限 64 KiB）。

### 生命周期状态机

守护进程维护四态租约状态机：

```text
idle ──(acquire)──▶ unlocking ──(解锁 + 挂载遮罩 + 创建虚拟屏)──▶ active
  ▲                                                                │
  └──────────(销毁虚拟屏 + 锁屏 + 撤下遮罩)◀── locking ◀──(release / 到期 / 进程退出)
```

- **单实例保护**：守护进程通过 `daemon.sock.lock` 排他锁防止同一通信路径下重复启动。
- **默认虚拟屏规格**：名称为 `GMS Virtual Display`，默认逻辑分辨率 `1920 × 1080` 点、`60 Hz`、开启 HiDPI（实际截图分辨率 `3840 × 2160 px`），并显式关闭硬件镜像以保证与物理屏隔离。

---

## 2. 构建、签名、安装与升级

### 2.1 构建与代码签名

在仓库根目录执行：

```sh
./scripts/build_bundle.sh
```

脚本会执行 `swift build -c release`，组装 `build/gms.app`（包含守护进程、`gms-cli`、`Info.plist`、LaunchAgent 模板、内嵌安装脚本与 `SkillBundle/remote-mac-gui`）并完成深度严格签名校验（`codesign --verify --deep --strict`）。

支持的构建环境变量：

| 环境变量 | 说明 | 默认值 |
| --- | --- | --- |
| `BUILD_DIR` | 应用包输出目录 | `<仓库根目录>/build` |
| `SIGN_IDENTITY` | 指定代码签名证书 SHA-1 或名称；设为 `-` 强制 ad-hoc | 自动优先匹配 `Developer ID Application:`，其次 `Apple Development:`，否则回退为 `-` |
| `PROVISIONING_PROFILE` | 嵌入的 `.provisionprofile` 路径 | 不嵌入 |
| `KEYCHAIN_ACCESS_GROUP` | 合并到 entitlements 的钥匙串访问组（必须同时提供 `PROVISIONING_PROFILE`，否则 macOS AMFI 会终止进程） | 不设置 |

> **提示**：使用稳定的开发者证书签名可让 macOS TCC 在升级后持续信任同一个应用身份；若使用 ad-hoc 签名，每次重新构建后可能需要重新在系统设置中勾选「辅助功能」和「屏幕录制」。

### 2.2 安装与升级

```sh
./scripts/install_local.sh
```

安装脚本会完成以下操作：

1. 校验源应用包的 `CFBundleIdentifier`（`net.lesir.gms`）和完整签名。
2. 若已有服务在运行，先调用 `gms-cli service stop`（若存在活动桌面任务会拒绝停服并终止升级，保护正在进行的任务）。
3. 将应用复制到 `/Applications/gms.app`，创建 `~/.local/bin/gms-cli` 软链接，写入并校验 `~/Library/LaunchAgents/net.lesir.gms.plist`。
4. 启动 LaunchAgent 并轮询 `gms-cli -format json status` 确认服务在线；若任一步失败，自动回滚至升级前的应用、plist 与服务状态。
5. 自动执行 `gms-cli skill sync` 升级可识别的旧版 Skill 副本（不会覆盖用户自定义内容，也不会为未安装的目标新建 Skill）。
6. 仅当 `~/.local/bin/mac-gui` 是指向旧版 `net.lesir.gms` 应用包内 `mac-gui` 的软链接时才将其清理。

支持的安装环境变量：

| 环境变量 | 说明 | 默认值 |
| --- | --- | --- |
| `APP_SRC` | 源 `gms.app` 路径 | `build/gms.app` |
| `APP_DEST` | 安装目标路径 | `/Applications/gms.app` |
| `BIN_DIR` | `gms-cli` 软链接所在目录 | `$HOME/.local/bin` |
| `LAUNCH_AGENTS_DIR` | LaunchAgent plist 目录 | `$HOME/Library/LaunchAgents` |
| `SKIP_LAUNCHCTL` | 设为 `1` 时仅复制文件与写入 plist，不调用 `launchctl` | `0` |

如果 `~/.local/bin` 不在 `PATH` 中，请将其加入 shell 配置（例如 `~/.zshrc`）：

```sh
export PATH="$HOME/.local/bin:$PATH"
```

### 2.3 应用内修复与卸载

- **修复或重装服务**：从签名应用包内直接运行：
  ```sh
  /Applications/gms.app/Contents/MacOS/gms-cli install
  ```
- **卸载 GMS**：在交互式终端中运行已安装的 `gms-cli`：
  ```sh
  gms-cli uninstall
  ```
  二次确认后会：停止并移除 LaunchAgent、将 `/Applications/gms.app` 移到废纸篓、删除指向该应用的 `~/.local/bin/gms-cli` 软链接；**不会**删除系统钥匙串中的解锁密码或已安装的智能体 Skill。

---

## 3. 首次配置、图形控制中心与终端控制台（TUI）

支持两种等价的交互配置方式：
- **图形控制中心（本机桌面推荐）**：直接双击 `/Applications/gms.app`（或通过聚焦搜索打开 GMS）启动按需控制中心窗口，关闭窗口即退出界面进程，包含五个分组页面：
  1. **状态总览**：实时查看桌面就绪度、屏幕/登录/显示器/画面读取状态及所有活动 AI 任务，支持单项停止或全部停止并锁屏。
  2. **黑屏文案**：自定义 AI 操作时主屏幕与外接副屏幕黑屏保护上的提示标题与说明文字，提供实时黑屏预览（主屏/解锁界面/副屏）与多套快捷风格预设。
  3. **权限与密码**：检查并一键跳转「辅助功能」与「屏幕录制」系统设置；安全录入、更新或移除系统钥匙串中的 Mac 登录密码副本。
  4. **AI 助手接入**：一键接入、更新、同步或移除 4 个智能体目标的 `remote-mac-gui` Skill，支持复制路径与在访达中显示。
  5. **后台服务**：管理开机自启、重启或暂时停止服务，查看进程信息、通信路径并复制 OSLog 审计命令。
- **终端控制台（SSH / 命令行推荐）**：在交互式终端直接运行 `gms-cli` 或 `gms-cli setup` 打开中文 TUI 控制台（SSH 需加 `-t`，如 `ssh -t mac gms-cli`）。

### 3.1 键盘操作

| 按键 | 作用 |
| --- | --- |
| `↑` / `↓`、`k` / `j`、`Tab` | 上下移动选中项（长内容页中 `↑` / `↓` 用于滚动） |
| `1` – `9` | 快捷跳转到对应菜单项 |
| `Enter` / `Space` / `→` | 确认 / 进入子菜单 |
| `Esc` / `q` / `←` | 返回上一级 / 退出 |
| `Ctrl+C` / `Ctrl+D` | 中断并退出 |

### 3.2 控制台主菜单

控制台主界面分为两个分组，并自动将光标定位到第一个待完成的配置项：

- **本机设置**
  1. **后台服务**：启动、停止、重启、启用/停用登录自启、刷新连接诊断。
  2. **辅助功能**：检查授权状态；未授权时可在本机弹出系统授权提示并打开「系统设置 → 隐私与安全性 → 辅助功能」。
  3. **屏幕录制**：检查授权状态；未授权时可请求授权并打开「系统设置 → 隐私与安全性 → 屏幕录制」。
  4. **登录密码**：进入隐藏输入框验证并保存本机密码。
- **任务与工具**
  5. **智能体 Skill**：按智能体查看、安装、更新或移除 `remote-mac-gui` Skill。
  6. **桌面与任务**：查看当前锁屏/休眠/窗口捕捉状态与所有活动租约；当有活动任务时，可进一步选择强制结束全部任务并锁屏。
  7. **环境诊断**：完整查看服务、登录自启、通信路径、三项本机配置与全部 Skill 状态。

### 3.3 配置本机登录密码

运行 `gms-cli password`（或在控制台选择「登录密码」）会在前台调用签名后的 `GMSDaemon --configure-password`：

- **强制交互终端**：拒绝在非 TTY 或 `-format json` 模式下运行，避免密码通过管道、参数、环境变量或聊天记录泄露。
- **固定掩码**：输入后仅显示固定长度的 `••••••••`，不暴露密码长度；最长支持 1024 字节 UTF-8；支持退格逐字符删除、`Ctrl+U` 清空、`Esc` 取消。
- **本地验证与加密存储**：先通过 macOS 本地 OpenDirectory（`ODNode`）离线校验当前用户密码（不是 Apple ID 密码），验证通过后优先存入数据保护钥匙串（缺少对应 entitlement 时回退至登录钥匙串），条目服务名为 `net.lesir.gms`、账号为当前用户名、访问策略为 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`。密码缓冲区在离开作用域时通过 `memset_s` / `gms_erase` 原地清零。

> **权限更新提示**：在「系统设置」中首次勾选辅助功能或屏幕录制后，若 `gms-cli doctor` 仍显示待授权，请执行 `gms-cli service restart` 重启守护进程后再检测。

---

## 4. CLI 命令参考

通用调用格式：

```sh
gms-cli [全局选项] <命令> [命令选项]
```

> 选项同时支持 `--key value` 与 `--key=value` 写法（如 `-format=json`、`--ttl=600`）；开关类选项（`--make-virtual-main`、`--force`）不接受值。

### 4.1 全局选项

| 选项 | 说明 |
| --- | --- |
| `-format <text\|json>` / `--format <text\|json>` | 输出格式，默认 `text`（自适应终端宽度的中文界面）；`json` 模式下成功与失败都以单行 JSON 写入 `stdout` |
| `--socket <路径>` | 指定守护进程 Unix Socket 路径（覆盖 `$GMS_SOCKET`） |
| `-h`, `--help` | 显示总览或当前子命令的帮助信息；亦可用 `gms-cli help [命令]` |
| `-v`, `--version` | 输出当前版本号（仅在未指定子命令时生效） |

### 4.2 桌面任务命令

#### `gms-cli status`

查询当前 Mac 桌面与活动任务状态。

```sh
gms-cli status
gms-cli status -format json
```

返回信息包括：系统休眠状态（`systemAsleep`）、显示器休眠状态（`displaysAsleep`）、本机控制台会话状态（`sessionOnConsole`）、锁屏状态（`screenLocked`）、GUI 窗口捕捉状态（`windowCaptureState`）、三项本机配置状态（`setup`）以及所有活动租约列表（`activeLeases`）。文本模式下，剩余有效期不足 60 秒的租约会高亮警示。

#### `gms-cli acquire`

为当前任务申请共享桌面租约。若当前处于空闲状态，会自动唤醒显示器、解锁屏幕、挂载物理屏隐私遮罩、创建虚拟屏并启动 `caffeinate`；若桌面已被其他任务开启，则会直接加入共享虚拟屏并签发独立租约。

| 选项 | 说明 | 默认值 |
| --- | --- | --- |
| `--task <简短描述>` | **必填**；用一句话说明本次要做什么（1–120 字、256 字节以内单行文本），将直接展示在控制中心给机主查看 | 读取 `$GMS_TASK` / `$MAC_GUI_TASK`；均未提供时拒绝申请（退出码 `2`） |
| `--agent <智能体>` | 可选；规范智能体名称（如 `Claude Code`、`Codex`、`agy`），会自动归一化别名并剥离会话后缀 | 读取 `$GMS_AGENT` / `$MAC_GUI_AGENT`，否则自动从运行环境与父进程树识别（`Claude Code`、`Codex`、`agy`、`Gemini CLI`、`Cursor` 等），最终回退为 `SSH 终端` 或 `本地终端` |
| `--ttl <秒>` | 租约有效期，允许范围 `5`–`1800` 秒 | `300` |
| `--watch-pid <PID>` | 监控的目标进程号（正整数）；该进程退出时自动释放此租约 | 当前 CLI 的父进程号（`getppid()`） |
| `--make-virtual-main` | 创建虚拟屏时将其设为主显示器（仅首位创建虚拟屏的任务生效，后续并发任务沿用同一布局） | 关闭（不设为主屏） |

示例：

```sh
gms-cli -format json acquire \
  --task "检查 Safari 导出页面" \
  --watch-pid "$$" \
  --ttl 300 \
  --make-virtual-main
```

> **注意**：首次申请前，若三项本机配置（辅助功能、屏幕录制、登录密码）任一项未就绪，守护进程会直接返回 `ERR_PERMISSION_DENIED` 并提示运行 `gms-cli setup`。

#### `gms-cli heartbeat`

为指定租约续期，延长到期时间。

| 选项 | 说明 | 默认值 |
| --- | --- | --- |
| `--lease-id <ID>` | **必填**，申请时取得的租约 ID | 无（不读取 `$MAC_GUI_LEASE_ID`） |
| `--ttl <秒>` | 新的有效期，允许范围 `5`–`1800` 秒 | `300` |

示例：

```sh
gms-cli -format json heartbeat --lease-id "$lease_id" --ttl 300
```

#### `gms-cli move-window`

通过 macOS 辅助功能 API 将目标正在运行应用的全部可移动窗口移至共享虚拟屏。若窗口尺寸超出虚拟屏范围会自动裁剪尺寸，多个窗口会自动按 24pt 错开排列。

| 选项 | 说明 | 默认值 |
| --- | --- | --- |
| `--app <应用>` | **必填**，应用 Bundle ID（如 `com.apple.finder`）、本地化应用名或可执行文件名（均不区分大小写） | 无 |
| `--lease-id <ID>` | 可选，关联当前任务租约 ID（校验租约有效性，租约撤销时自动取消） | `$MAC_GUI_LEASE_ID` |

示例：

```sh
gms-cli -format json move-window --app com.apple.finder --lease-id "$lease_id"
```

#### `gms-cli screenshot`

通过 ScreenCaptureKit 仅截取共享虚拟屏画面（包含鼠标光标、不录音频）并原子写入为 PNG 文件；相对路径按当前工作目录解析，自动展开 `~` 并递归创建父目录。

| 选项 | 说明 | 默认值 |
| --- | --- | --- |
| `--out <路径>` | **必填**，PNG 输出文件路径（不能以 `/` 结尾或指向目录） | 无 |
| `--lease-id <ID>` | 可选，关联当前任务租约 ID | `$MAC_GUI_LEASE_ID` |

示例：

```sh
gms-cli -format json screenshot --out /tmp/virtual-desktop.png --lease-id "$lease_id"
```

#### `gms-cli release`

释放指定任务租约，或强制结束全部任务。

| 选项 | 说明 | 说明详情 |
| --- | --- | --- |
| `--lease-id <ID>` | 释放本任务的租约 | 若还有其他活动任务，桌面保持开启并返回 `remainingLeases`；若为最后一项任务，则销毁虚拟屏、停止 `caffeinate`、锁定屏幕并撤下隐私遮罩 |
| `--force` | 结束全部活动任务（或中止进行中的解锁）并锁屏 | **会中断其他并发智能体**，仅用于主动收回或紧急清理 |

示例：

```sh
gms-cli -format json release --lease-id "$lease_id"
gms-cli -format json release --force
```

### 4.3 配置与管理命令

#### `gms-cli setup`

- 在交互式终端运行时打开中文控制台。
- 附加 `-format json` 时以非交互模式输出与 `doctor -format json` 一致的诊断 JSON。

#### `gms-cli doctor`

全面诊断后台服务在线状态、LaunchAgent 注册与加载状态、三项本机配置（辅助功能、屏幕录制、登录密码）以及全部 4 个智能体 Skill 的状态。当服务在线且三项本机配置均完成时返回退出码 `0`，否则返回 `1`。

```sh
NO_COLOR=1 gms-cli doctor
gms-cli doctor -format json
```

#### `gms-cli password`

在交互式终端的隐藏输入框中验证并写入/更新钥匙串中的本机登录密码。

#### `gms-cli skill`

管理内置的 `remote-mac-gui` 智能体 Skill（文件包括 `SKILL.md`、`scripts/with-mac-gui.sh` 及校验清单 `.gms-checksums.json`）：

| 用法 | 说明 |
| --- | --- |
| `gms-cli skill` | 交互终端下打开管理菜单；非交互或 `-format json` 下等同于 `skill list` |
| `gms-cli skill list` | 列出 4 个目标的状态（`installed` / `absent` / `outdated` / `modified`）、是否软链接（`linked`）与完整路径 |
| `gms-cli skill install --target <目标>`（别名 `add`） | 安装或更新指定目标；若检测到本地修改或链接异常（`modified`），拒绝覆盖 |
| `gms-cli skill uninstall --target <目标>`（别名 `remove`） | 移除指定目标；若为软链接仅断开链接并保留源目录；若目录含其他自定义文件则仅删除托管文件并保留用户文件 |
| `gms-cli skill sync` | 仅更新现有且可识别的旧版副本（含无校验清单的 v0.1 原版），不新建、不覆盖本地修改 |

可选 `--target` 值：`gemini`（`~/.gemini/config/skills/remote-mac-gui`）、`codex`（`~/.codex/skills/remote-mac-gui`）、`claude`（`~/.claude/skills/remote-mac-gui`）、`agents`（`~/.agents/skills/remote-mac-gui`）。

#### `gms-cli service`

管理当前用户登录会话的 LaunchAgent 服务（仅限默认通信路径）：

| 用法 | 说明 |
| --- | --- |
| `gms-cli service` | 交互终端下打开服务菜单；`-format json` 下等同于 `service status` |
| `gms-cli service status` | 仅检查服务在线与 LaunchAgent 状态（不因未配置权限而报错） |
| `gms-cli service start` | 启动已注册的 LaunchAgent（已加载时使用 `kickstart`，未加载时使用 `bootstrap`）并等待服务响应 |
| `gms-cli service stop` | 停止当前登录会话的服务，保留登录自启配置；若桌面正在准备、使用或清理，会拒绝停服 |
| `gms-cli service restart` | 先 `stop` 再 `start`，适合系统权限调整后重启服务 |
| `gms-cli service install` | 写入 `~/Library/LaunchAgents/net.lesir.gms.plist` 并启动服务 |
| `gms-cli service uninstall` | 停止服务（空闲时）并移除登录自启 plist，保留应用、命令、密码与 Skill |

#### `gms-cli install` / `gms-cli uninstall`

- `gms-cli install`：从已打包的 `gms.app/Contents/MacOS/gms-cli` 调用内置 `install_local.sh` 安装或修复应用、命令与服务。
- `gms-cli uninstall`：需由 `/Applications/gms.app/Contents/MacOS/gms-cli`（含 `~/.local/bin/gms-cli`）在交互终端确认后执行，卸载服务、应用与命令链接，保留钥匙串与 Skill。

> **守护进程调试选项**：`GMSDaemon` 支持 `--socket <路径>`（或 `--socket=<路径>`）、`--open-ui`、`--version`、`-v`、`--help`、`-h`，日常使用无需手动运行。

---

## 5. 桌面任务工作流与多智能体并发

### 5.1 短任务（推荐 5 分钟以内）

使用 Skill 附带的封装脚本 [with-mac-gui.sh](../SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh)：

```sh
./SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh \
  --task "核对 Safari 导出页面并截图" -- \
  gms-cli -format json screenshot --out /tmp/safari-check.png
```

脚本内部会：
1. 校验 `--task`（或 `$GMS_TASK` / `$MAC_GUI_TASK`）非空，并以 `--ttl 300 --watch-pid "$$" --make-virtual-main` 调用 `gms-cli -format json acquire`（省略 `--agent` 时自动识别当前智能体）。
2. 解析返回的 `leaseId` 并导出为环境变量 `MAC_GUI_LEASE_ID` 供子命令继承。
3. 在命令正常结束或收到 `HUP` / `INT` / `TERM` 信号时自动终止子进程并释放对应租约。

### 5.2 长任务或交互式任务

在持久 shell 或自动化驱动中自行管理租约生命周期：

```sh
# 1. 申请租约（--task 必填；--watch-pid 指向覆盖整个任务生命周期的进程）
lease=$(gms-cli -format json acquire \
  --task "在 Finder 中检查导出目录" \
  --watch-pid "$$" \
  --ttl 300 \
  --make-virtual-main) || { printf '%s\n' "$lease" >&2; exit 1; }

lease_id=$(/usr/bin/plutil -extract leaseId raw -o - - <<<"$lease")

# 2. 移动窗口并截图
gms-cli -format json move-window --lease-id "$lease_id" --app com.apple.finder
gms-cli -format json screenshot --lease-id "$lease_id" --out /tmp/finder-check.png

# 3. 到期前续期
gms-cli -format json heartbeat --lease-id "$lease_id" --ttl 300

# 4. 任务完成后释放自己的租约
gms-cli -format json release --lease-id "$lease_id"
```

### 5.3 多任务共享规则

- **并发上限**：同一共享虚拟屏最多同时容纳 **32** 项活动租约；超出时返回 `ERR_INVALID_REQUEST`（`Too many active desktop tasks`）。
- **即使桌面已解锁也要申请租约**：每个独立任务都应持有自己的租约 ID，避免先结束的任务提前销毁虚拟屏或锁屏。
- **共享资源边界**：所有并发任务共用同一虚拟屏画面、鼠标光标、键盘焦点与整屏截图；首位创建虚拟屏的任务决定是否设为主屏（`--make-virtual-main`），后加入的任务沿用该布局。
- **独立回收**：各租约独立计时（`--ttl`）且独立监控进程（`--watch-pid`）；单个租约到期、其监控进程退出或主动 `release` 时仅移除自身，直到最后一项租约结束才会销毁虚拟屏并锁屏。

---

## 6. 物理屏隐私遮罩与机主接管

### 6.1 远程任务期间的物理屏保护

当桌面进入解锁并准备虚拟屏阶段时，GMS 会立刻在所有物理显示器上覆盖高于屏蔽层级的全屏黑色无边框窗口，并启用 `CGEventTap` 拦截本地硬件事件：

- 物理鼠标被限制在主物理显示器范围内，无法进入虚拟屏或点击远程应用窗口。
- 物理键盘、点击、拖拽、滚轮均被拦截，不会传递给后台虚拟屏。
- 由守护进程/CLI 注入（带 `MRGU` 标记）或其他本地可信自动化进程（`eventSourceUnixProcessID != 0`）发往虚拟屏的合成输入事件会正常放行。

### 6.2 机主随时接管桌面

机主回到 Mac 前时，移动鼠标、点击屏幕或按任意键可唤出遮罩上的解锁面板：

- **输入 Mac 登录密码**：直接键入当前 Mac 登录密码并回车验证（支持 `Backspace`、`Esc` 清空输入 / 再次 `Esc` 收起面板；忽略 `Cmd`/`Ctrl` 组合键）。
- **验证成功后**：立即撤销所有远程租约、销毁虚拟屏、停止 `caffeinate` 并撤下隐私遮罩，**直接把已解锁的桌面交还给机主（不锁屏）**。所有受影响的远程任务后续调用会收到 `REVOKED_BY_LOCAL_USER`。
- **防暴力尝试**：连续输错 **3** 次密码后，GMS 会立即清理远程桌面并安全锁定屏幕。

### 6.3 自动安全锁屏机制

以下任一情形发生时，GMS 会自动清理并锁屏（优先调用 `SACLockScreenImmediate`，必要时回退至 `Ctrl+Cmd+Q` 与 `pmset displaysleepnow`）：

- 最后一项任务执行 `release`，或任意调用执行 `release --force`；
- 所有活动租约的 TTL 全部到期；
- 所有被监控的 `--watch-pid` 进程均已退出；
- Mac 即将进入休眠（`NSWorkspace.willSleepNotification`）；
- 守护进程收到 `SIGTERM`、`SIGINT`、`SIGHUP` 或退出；
- 隐私遮罩连续输错 3 次密码。

若在极少数情况下系统锁屏未立即生效，隐私遮罩会保持覆盖直至确认锁屏，避免桌面画面意外暴露。

---

## 7. JSON 协议、退出码与错误码

### 7.1 CLI 退出码

| 退出码 | 含义 |
| --- | --- |
| `0` | 成功（交互界面正常返回或按 `Ctrl+C` 取消亦返回 `0`） |
| `1` | 运行时错误（服务离线、IPC 错误、权限不足、解锁失败、`doctor` 检测到未就绪等） |
| `2` | 用法或参数错误（未知命令/选项、非法 TTL、缺少必填参数、非交互终端执行交互命令等） |

### 7.2 典型 JSON 响应格式

使用 `-format json` 时，所有响应均为键名排序、不转义 `/` 的单行 UTF-8 JSON，时间统一采用 UTC ISO 8601 格式：

- **`status`**
  ```json
  {"activeLease":null,"activeLeases":[],"displaysAsleep":false,"ok":true,"screenLocked":true,"sessionOnConsole":true,"setup":{"accessibilityGranted":true,"credentialStored":true,"screenRecordingGranted":true},"systemAsleep":false,"windowCaptureState":"screenLocked"}
  ```
  其中 `windowCaptureState` 取值说明：

  | 值 | 含义 |
  | --- | --- |
  | `available` | 成功通过 ScreenCaptureKit 采样到可见应用窗口 |
  | `screenLocked` | 当前已锁屏，无法捕捉窗口 |
  | `offConsole` | 当前用户会话未处于本机控制台 |
  | `permissionRequired` | 缺少屏幕录制权限 |
  | `noWindows` | 当前桌面没有可见应用窗口 |
  | `unavailable` | 当前无法捕捉窗口 |
  | `unknown` | 状态未知（例如 WindowServer 探测在 2 秒内超时） |

- **`acquire`**
  ```json
  {"agentId":"browser-worker-1","bounds":{"height":1080,"width":1920,"x":0,"y":0},"expiresAt":"2026-12-15T09:30:00Z","leaseId":"...","ok":true,"taskName":"检查 Safari 页面","virtualDisplayId":4}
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
- **错误响应**
  ```json
  {"errorCode":"ERR_DAEMON_UNAVAILABLE","message":"...","ok":false}
  ```

### 7.3 错误码列表

| 错误码 | 含义 | 建议处理方式 |
| --- | --- | --- |
| `ERR_NOT_ON_CONSOLE` | 当前账号未在本机控制台激活（如 FileVault 预登录或已快速切换至其他用户） | 在本机完成登录或切回当前账号后再重试 |
| `REVOKED_BY_LOCAL_USER` | 本机用户已通过隐私遮罩验证身份并收回桌面 | **立即停止所有 GUI 操作**，将控制权交还机主 |
| `ERR_UNLOCK_FAILED` | 唤醒显示器、定位安全密码输入框或自动解锁失败/超时 | 检查 Mac 锁屏与登录状态，确认钥匙串中的密码与当前系统登录密码一致 |
| `ERR_PERMISSION_DENIED` | 缺少辅助功能/屏幕录制权限、未保存密码或钥匙串访问被拒/锁定 | 运行 `gms-cli doctor` 与 `gms-cli setup` 完成授权、解锁钥匙串并按需重启服务 |
| `ERR_NO_ACTIVE_LEASE` | 当前没有活动租约，或租约已到期/正在释放/尚未准备就绪 | 运行 `gms-cli status` 查看状态并重新 `acquire` |
| `ERR_LEASE_MISMATCH` | 传入的 `--lease-id` 与任何活动租约不匹配 | 核对租约 ID 是否拼错、已过期或已释放 |
| `ERR_INVALID_REQUEST` | 参数非法、缺少必填项、服务正在维护或已达 32 项并发上限 | 检查命令参数，或稍后重试 |
| `ERR_INVALID_TTL` | `--ttl` 超出 `5`–`1800` 秒范围或不是整数 | 修改为有效整数（如 `--ttl 300`） |
| `ERR_VIRTUAL_DISPLAY_FAILED` | 创建、激活或排列 `CGVirtualDisplay` 失败 | 检查本机图形会话状态后重试 |
| `ERR_SCREENSHOT_FAILED` | ScreenCaptureKit 截图或 PNG 写入失败 | 检查输出路径权限、磁盘空间及虚拟屏状态 |
| `ERR_WINDOW_MOVE_FAILED` | 未找到匹配应用或目标应用没有可移动窗口 | 确认目标应用已启动且至少有一个普通窗口，核对名称或 Bundle ID |
| `ERR_DAEMON_UNAVAILABLE` | 无法连接后台服务、套接字不存在、无权访问或请求超时（默认 20 秒） | 运行 `gms-cli service start` 或 `gms-cli doctor` 检查服务与用户身份 |
| `ERR_INTERNAL` | 守护进程内部错误、锁屏未确认或 JSON 协议解析异常 | 检查 `gms-cli` 与应用版本是否一致，并查看服务日志 |

---

## 8. 环境变量参考

### 运行时环境变量

| 环境变量 | 适用范围 | 说明 |
| --- | --- | --- |
| `GMS_SOCKET` | `gms-cli`、`GMSDaemon` | 自定义 Unix Socket 路径（优先级低于 `--socket`） |
| `MAC_GUI_LEASE_ID` | `move-window`、`screenshot`、`with-mac-gui.sh` | 默认租约 ID；`with-mac-gui.sh` 会自动导出供子命令使用 |
| `GMS_TASK` / `MAC_GUI_TASK` | `acquire`、`with-mac-gui.sh` | 任务描述（优先级低于 `--task`，未传 `--task` 时必填） |
| `GMS_AGENT` / `MAC_GUI_AGENT` | `acquire`、`with-mac-gui.sh` | 显式智能体名称（优先级低于 `--agent`） |
| `ANTIGRAVITY_*` / `AGY_*` | `acquire` | 未显式指定智能体时自动识别为 `agy` |
| `CLAUDECODE` / `CLAUDE_CODE_*` | `acquire` | 未显式指定智能体时自动识别为 `Claude Code` |
| `CODEX_THREAD_ID` / `CODEX_SESSION_ID` / `CODEX_SANDBOX` | `acquire` | 未显式指定智能体时自动识别为 `Codex` |
| `GEMINI_CLI` / `GEMINI_SESSION_ID` | `acquire` | 未显式指定智能体时自动识别为 `Gemini CLI` |
| `CURSOR_AGENT` / `CURSOR_TRACE_ID` | `acquire` | 未显式指定智能体时自动识别为 `Cursor` |
| `NO_COLOR` | `gms-cli` | 只要设置了该变量即关闭 ANSI 颜色输出 |
| `TERM` | `gms-cli` | 设为 `dumb` 时禁用 ANSI 控制序列与颜色 |

> 构建与安装阶段的环境变量（`BUILD_DIR`、`SIGN_IDENTITY`、`PROVISIONING_PROFILE`、`KEYCHAIN_ACCESS_GROUP`、`APP_SRC`、`APP_DEST`、`BIN_DIR`、`LAUNCH_AGENTS_DIR`、`SKIP_LAUNCHCTL`）详见[第 2 节](#2-构建签名安装与升级)。

---

## 9. 日志审计与常见问题排查

### 9.1 查看日志

- **查询租约申请审计记录（OSLog）**：每次 `acquire` 的请求任务名、智能体、监控 PID、结果或错误码都会记录在统一日志系统（`subsystem = net.lesir.gms`，`category = leases`）：
  ```sh
  /usr/bin/log show --last 1h --style compact \
    --predicate 'subsystem == "net.lesir.gms" AND category == "leases"'
  ```
- **LaunchAgent 标准输出与错误日志**：
  - `/tmp/net.lesir.gms.out.log`
  - `/tmp/net.lesir.gms.err.log`

### 9.2 常见问题

1. **在系统设置中勾选了辅助功能或屏幕录制，但 `gms-cli doctor` 仍提示待授权**
   - 执行 `gms-cli service restart` 重启守护进程后再检测。
   - 若使用了 ad-hoc 签名并重新构建安装，请在系统设置中先移除旧的 `GMS` 勾选条目，再重新添加。
2. **SSH 执行 `gms-cli` 提示需要交互式终端**
   - 交互界面（`setup`、`password`、无参数 `gms-cli`）需要真实 TTY，请使用 `ssh -t <host> gms-cli`；在无 TTY 脚本中请使用非交互子命令与 `-format json`。
3. **执行 `gms-cli service stop` 或升级脚本被拒绝**
   - 当有活动任务或桌面正在解锁/清理时，守护进程会通过 `prepare-stop` 拒绝停服以防桌面失控。可先运行 `gms-cli status` 查看任务，待其结束或确认后用 `gms-cli release --force` 清理再操作。
4. **提示 `ERR_NOT_ON_CONSOLE`**
   - Mac 刚重启停留在 FileVault 预登录界面，或当前图形屏幕已切换到其他 macOS 账号。请在本机完成一次登录并切回对应账号。
5. **提示钥匙串已锁定或无法读取密码**
   - 在本机打开「钥匙串访问」解锁「登录」钥匙串，或重新运行 `gms-cli password` 更新已保存密码；若修改过 macOS 系统登录密码，也需重新运行 `gms-cli password`。
6. **整机休眠后 `gms-cli status` 无响应**
   - 整机完全休眠时用户态守护进程无法响应（仅在唤醒或暗唤醒状态下可响应）。如需在无显示器/远程办公时保持可连接，请在 macOS 节能/电源设置中合理配置「防止自动进入睡眠」或局域网唤醒。
