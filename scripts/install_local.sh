#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="net.lesir.gms"
APP_SRC="${APP_SRC:-$SCRIPT_DIR/../build/gms.app}"
APP_DEST="${APP_DEST:-/Applications/gms.app}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
LAUNCH_AGENTS_DIR="${LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
SKIP_LAUNCHCTL="${SKIP_LAUNCHCTL:-0}"
PLIST_DEST="$LAUNCH_AGENTS_DIR/$LABEL.plist"
DOMAIN="gui/$(id -u)"
JOB="$DOMAIN/$LABEL"
CLI="$APP_DEST/Contents/MacOS/gms-cli"
OLD_CLI="$APP_DEST/Contents/MacOS/mac-gui"
DAEMON="$APP_DEST/Contents/MacOS/GMSDaemon"
unset GMS_SOCKET

fail() { printf '安装未完成 · %s\n' "$*" >&2; exit 1; }
is_gms_bundle_exe() {
  local exe="$1" bundle_dir
  bundle_dir="$(dirname "$exe")/.."
  [[ -f "$bundle_dir/Info.plist" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$bundle_dir/Info.plist" 2>/dev/null)" == "$LABEL" ]]
}

[[ -x "$APP_SRC/Contents/MacOS/GMSDaemon" && -x "$APP_SRC/Contents/MacOS/gms-cli" ]] ||
  fail "请先运行 scripts/build_bundle.sh 生成完整的应用程序包。"
[[ "$(plutil -extract CFBundleIdentifier raw -o - "$APP_SRC/Contents/Info.plist")" == "$LABEL" ]] ||
  fail "源程序包标识不匹配。"
codesign --verify --deep --strict "$APP_SRC"
if [[ -e "$APP_DEST" || -L "$APP_DEST" ]]; then
  [[ ! -L "$APP_DEST" && "$(plutil -extract CFBundleIdentifier raw -o - "$APP_DEST/Contents/Info.plist" 2>/dev/null)" == "$LABEL" ]] ||
    fail "已保留其他应用或链接 $APP_DEST"
fi
prev_link=""
if [[ -e "$BIN_DIR/gms-cli" || -L "$BIN_DIR/gms-cli" ]]; then
  if [[ -L "$BIN_DIR/gms-cli" ]]; then
    link_target="$(readlink "$BIN_DIR/gms-cli")"
    if [[ "$link_target" == "$CLI" ]] || is_gms_bundle_exe "$link_target"; then
      prev_link="$link_target"
    else
      fail "已保留现有命令 $BIN_DIR/gms-cli"
    fi
  else
    fail "已保留现有命令 $BIN_DIR/gms-cli"
  fi
fi
if [[ -e "$PLIST_DEST" || -L "$PLIST_DEST" ]]; then
  [[ ! -L "$PLIST_DEST" && "$(plutil -extract Label raw -o - "$PLIST_DEST" 2>/dev/null)" == "$LABEL" ]] ||
    fail "已保留其他服务配置 $PLIST_DEST"
fi

printf 'GMS  /  安装共享桌面\n'
mkdir -p "$(dirname "$APP_DEST")" "$BIN_DIR" "$LAUNCH_AGENTS_DIR"
stage="$(mktemp -d "$(dirname "$APP_DEST")/.gms-install.XXXXXXXX")"
loaded=0
changed=0
replaced=0
link_changed=0
started=0
migrated_app=""

bootstrap() {
  local status=0 pause
  for pause in 0 .25 .5 1; do
    sleep "$pause"
    launchctl bootstrap "$DOMAIN" "$PLIST_DEST" && return 0
    status=$?
    [[ "$status" == 5 || "$status" == 37 ]] || return "$status"
  done
  return "$status"
}

finish() {
  local status=$?
  trap - EXIT
  if [[ "$status" != 0 && "$changed" == 1 ]]; then
    printf '正在还原之前的安装…\n' >&2
    if [[ "$started" == 1 ]]; then launchctl bootout "$JOB" >/dev/null 2>&1 || true; fi
    if [[ "$replaced" == 1 && -d "$APP_DEST" ]]; then mv "$APP_DEST" "$stage/failed"; fi
    if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$APP_DEST"; fi
    if [[ -f "$stage/previous.plist" ]]; then
      cp -p "$stage/previous.plist" "$PLIST_DEST"
    elif [[ -f "$PLIST_DEST" ]]; then
      unlink "$PLIST_DEST"
    fi
    if [[ "$link_changed" == 1 ]]; then
      if [[ -n "$prev_link" ]]; then
        ln -sfn "$prev_link" "$BIN_DIR/gms-cli"
      elif [[ -L "$BIN_DIR/gms-cli" ]]; then
        unlink "$BIN_DIR/gms-cli"
      fi
    fi
    if [[ "$loaded" == 1 ]]; then bootstrap || printf '请检查登录服务 %s\n' "$LABEL" >&2; fi
  fi
  rm -r "$stage"
  exit "$status"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ! "$APP_SRC" -ef "$APP_DEST" ]]; then
  ditto "$APP_SRC" "$stage/gms.app"
  codesign --verify --deep --strict "$stage/gms.app"
fi
if [[ -f "$PLIST_DEST" ]]; then cp -p "$PLIST_DEST" "$stage/previous.plist"; fi
cp "$APP_SRC/Contents/Resources/$LABEL.plist" "$stage/agent.plist"
plutil -remove ProgramArguments.0 "$stage/agent.plist"
plutil -insert ProgramArguments.0 -string "$DAEMON" "$stage/agent.plist"
plutil -lint "$stage/agent.plist" >/dev/null

if [[ "$SKIP_LAUNCHCTL" != 1 ]] && launchctl print "$JOB" >/dev/null 2>&1; then
  current_daemon="$(plutil -extract ProgramArguments.0 raw -o - "$PLIST_DEST" 2>/dev/null || true)"
  if [[ "$current_daemon" == "$DAEMON" ]]; then
    current_bin_dir="$(dirname "$DAEMON")"
  elif [[ -n "$current_daemon" ]] && is_gms_bundle_exe "$current_daemon"; then
    current_bin_dir="$(dirname "$current_daemon")"
    migrated_app="$(cd "$current_bin_dir/../.." && pwd)"
  else
    fail "后台服务路径与安装目标不同，已保留当前服务。"
  fi
  loaded=1
  if [[ -x "$current_bin_dir/gms-cli" ]]; then
    "$current_bin_dir/gms-cli" service stop >/dev/null
  elif [[ -x "$current_bin_dir/mac-gui" ]]; then
    state="$("$current_bin_dir/mac-gui" -format json status)" || fail "旧服务无响应，无法确认任务状态。"
    [[ "$(plutil -extract activeLeases json -o - - <<<"$state")" == "[]" ]] ||
      fail "仍有桌面任务运行，已保留现有服务。"
    launchctl bootout "$JOB"
  else
    fail "未找到旧命令，无法确认任务状态。"
  fi
fi
changed=1
if [[ -d "$stage/gms.app" ]]; then
  if [[ -d "$APP_DEST" ]]; then mv "$APP_DEST" "$stage/previous"; fi
  mv "$stage/gms.app" "$APP_DEST"
  replaced=1
fi
if [[ "$prev_link" != "$CLI" ]]; then
  ln -sfn "$CLI" "$BIN_DIR/gms-cli"
  link_changed=1
fi
cp "$stage/agent.plist" "$PLIST_DEST"
printf '  ✓  命令      %s/gms-cli\n' "$BIN_DIR"
if [[ "$SKIP_LAUNCHCTL" != 1 ]]; then
  bootstrap || fail "后台服务启动失败。"
  started=1
  online=0
  for ((attempt=0; attempt<40; attempt++)); do
    if "$CLI" -format json status >/dev/null; then online=1; break; fi
    sleep .2
  done
  [[ "$online" == 1 ]] || fail "服务未响应。"
  printf '  ✓  服务      已启动并验证连接\n'
else
  printf '  ·  服务      已写入配置，跳过启动\n'
fi

# Fresh installs leave Skill selection to the TUI. Only migrate recognized copies.
if [[ "$SKIP_LAUNCHCTL" != 1 ]]; then
  if sync_result="$("$CLI" skill sync -format json)" &&
     sync_summary="$(plutil -extract message raw -o - - <<<"$sync_result")"; then
    printf '  ✓  Skill     %s\n' "$sync_summary"
  else
    echo '原 Skill 已保留，请运行 gms-cli skill 检查。' >&2
  fi
fi
if [[ -L "$BIN_DIR/mac-gui" ]]; then
  old_target="$(readlink "$BIN_DIR/mac-gui")"
  if [[ "$old_target" == "$OLD_CLI" ]] || is_gms_bundle_exe "$old_target"; then
    unlink "$BIN_DIR/mac-gui"
  fi
fi
if [[ -n "$migrated_app" && "$migrated_app" != "$APP_DEST" ]]; then
  printf '  ·  旧版应用  已切换至 %s，确认正常后可移除旧包 %s\n' "$APP_DEST" "$migrated_app"
fi
printf '\n运行 gms-cli setup 管理授权、密码与智能体 Skill。\n'
case ":${PATH}:" in
  *":${BIN_DIR}:"*) ;;
  *) printf '请将 %s 加入 PATH，或使用上述完整路径。\n' "$BIN_DIR" ;;
esac
