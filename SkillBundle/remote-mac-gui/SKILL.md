---
name: remote-mac-gui
description: 通过 gms-cli 为 SSH、自动化任务和智能体唤醒并解锁本机 macOS 桌面。适用于需要检查 GUI 可观测性、操作应用或模拟器、截图验证、与其他任务共享虚拟显示器的场景。
---

# 使用远程 Mac 桌面

运行 `gms-cli status` 查看中文摘要。智能体和脚本使用 `gms-cli -format json status`，检查退出码和 JSON 的 `ok` 字段。CLI 安装在 `~/.local/bin/gms-cli`，应用内副本在 `/Applications/gms.app/Contents/MacOS/gms-cli`。

`systemAsleep` 表示查询时的系统休眠状态，能响应的服务处于唤醒状态。显示器可以单独休眠，见 `displaysAsleep`。整机休眠时服务无法响应。`sessionOnConsole` 和 `screenLocked` 分别表示当前用户是否在控制台及屏幕是否已锁定。`windowCaptureState` 为 `available` 表示服务成功采样了可见应用窗口。结果取决于当前窗口、会话和服务的录屏权限。`activeLeases` 列出每项任务的名称、智能体、租约 ID、受监控进程和到期时间。桌面已解锁时仍应为自己的工作申请租约。空数组表示当前没有登记任务。

若服务离线或权限不齐，运行 `gms-cli -format json doctor` 检查状态。需要密码时请用户在终端运行 `gms-cli password`，不要收集、代填或记录密码。

## 任务描述与智能体身份约束

每次申请共享桌面时，都必须遵守以下两条约束（将直接展示在 GMS 控制中心与使用记录中给机主审阅）：

- **`--task` 必填**：用一句简明的单行自然语言描述本次任务目标（建议 6–30 字，如 `"核对 Safari 导出页面"`、`"验证 Xcode 模拟器登录状态"`）。**禁止**省略、留空或填写命令名（如 `gms-cli`、`bash`）与无意义编号。
- **`--agent` 默认省略（自动识别）**：`gms-cli` 会自动识别当前智能体名称（如 `Claude Code`、`Codex`、`agy`、`Gemini CLI`、`Cursor` 等）。如确需显式传入，请填写规范的智能体产品名（如 `Claude Code`、`Codex`、`agy`），**不要**编造 `browser-worker-7` 这类内部代号，也不要拼接随机会话 ID 或 PID。

## 执行短任务

对五分钟内完成的命令，运行本 skill 目录下的脚本（先将工作目录切到当前智能体加载的 `remote-mac-gui` 目录）。必须通过 `--task`（或 `GMS_TASK` / `MAC_GUI_TASK`）传入简短任务描述；通常省略 `--agent`，由 `gms-cli` 自动识别当前智能体：

```bash
./scripts/with-mac-gui.sh \
  --task "核对 Safari 导出页面并截图" -- \
  gms-cli -format json screenshot --out /tmp/safari-check.png
```

脚本持有租约直到命令退出，并向子进程传入 `MAC_GUI_LEASE_ID`。也可通过环境变量 `GMS_TASK` / `MAC_GUI_TASK` 与 `GMS_AGENT` / `MAC_GUI_AGENT` 指定任务描述与智能体名称；省略 `--agent` 时自动识别当前运行环境与父进程树中的智能体，无智能体环境时记为 `本地终端` 或 `SSH 终端`。

最多 32 个任务可共用同一虚拟屏幕，各自申请、续期和释放租约。创建虚拟屏时，首个任务决定是否将它设为主屏，后加入的任务沿用其布局。按应用或窗口定位操作目标。鼠标、键盘焦点及整屏截图由所有任务共享。

## 运行交互式或长任务

在持续运行的 shell 中申请租约，保存本次返回的 `leaseId`。受监控的进程要覆盖整个任务生命周期。

```bash
lease=$(gms-cli -format json acquire --task "在 Finder 中核对导出目录" \
  --watch-pid "$$" --ttl 300 --make-virtual-main) || { printf '%s\n' "$lease" >&2; exit 1; }
lease_id=$(/usr/bin/plutil -extract leaseId raw -o - - <<<"$lease")
gms-cli -format json move-window --lease-id "$lease_id" --app com.apple.finder
gms-cli -format json screenshot --lease-id "$lease_id" --out /tmp/finder-check.png
```

在到期前执行 `gms-cli -format json heartbeat --lease-id "$lease_id" --ttl 300`，并检查返回的新到期时间。任务结束时执行 `gms-cli -format json release --lease-id "$lease_id"`。`released: true` 表示自己的租约已经释放。还有其他任务时，桌面继续可用；最后一项任务结束后，服务清理虚拟屏幕并锁屏。`--force` 会终止所有任务，仅用于有意接管整台 Mac 时。

收到 `REVOKED_BY_LOCAL_USER` 时立即停止 GUI 操作，将控制权交还本地用户。`ERR_NOT_ON_CONSOLE` 表示当前账号需要登录本机控制台。`ERR_NO_ACTIVE_LEASE` 或 `ERR_LEASE_MISMATCH` 时检查自己的租约是否已到期、被释放或填错。

查询最近一小时的申请记录（包含任务、智能体和申请结果）：

```bash
/usr/bin/log show --last 1h --style compact --predicate 'subsystem == "net.lesir.gms" AND category == "leases"'
```
