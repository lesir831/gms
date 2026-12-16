#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法：with-mac-gui.sh --task <简短任务描述> [--agent <智能体名>] [--] 命令 [参数…]" >&2
}

task="${GMS_TASK:-${MAC_GUI_TASK:-}}"
agent="${GMS_AGENT:-${MAC_GUI_AGENT:-}}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --task|--agent)
      [[ $# -ge 2 && -n "$2" ]] || { usage; exit 2; }
      if [[ "$1" == --task ]]; then task="$2"; else agent="$2"; fi
      shift 2 ;;
    --) shift; break ;;
    -h|--help) usage; exit 0 ;;
    *) break ;;
  esac
done
[[ $# -gt 0 ]] || { usage; exit 2; }

if [[ -z "${task//[[:space:]]/}" ]]; then
  echo "错误：必须通过 --task <简短任务描述>（或 GMS_TASK / MAC_GUI_TASK）用一句话说明本次要做什么，将直接展示给机主查看。" >&2
  usage
  exit 2
fi

export PATH="$PATH:$HOME/.local/bin:/Applications/gms.app/Contents/MacOS"
options=(--task "$task" --ttl 300 --watch-pid "$$" --make-virtual-main)
if [[ -n "$agent" ]]; then options+=(--agent "$agent"); fi

lease_json="$(gms-cli -format json acquire "${options[@]}")" || {
  status=$?
  printf '%s\n' "$lease_json" >&2
  exit "$status"
}
lease_id="$(/usr/bin/plutil -extract leaseId raw -expect string -o - - <<<"$lease_json")"
export MAC_GUI_LEASE_ID="$lease_id"

child_pid=
cleanup() {
  local status=$? response
  trap - EXIT
  trap '' HUP INT TERM
  if [[ -n "$child_pid" ]]; then
    kill -TERM "$child_pid" 2>/dev/null || true
  fi
  if ! response="$(gms-cli -format json release --lease-id "$lease_id")" ||
     [[ "$(/usr/bin/plutil -extract released raw -expect bool -o - - <<<"$response")" != true ]]; then
    printf '释放桌面租约失败：%s\n' "$response" >&2
    if [[ "$status" -eq 0 ]]; then status=1; fi
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

"$@" <&0 &
child_pid=$!
status=0
wait "$child_pid" || status=$?
child_pid=
exit "$status"
