#!/bin/sh
# 仅另一格时直接投递；多格时只投递到同窗所有前台 AI CLI
# 从 nvd 拉起的 Neovide 调用时，优先投递回启动它的那个 tmux window
#
# 「哪个 pane 是 nvim」的判定在 lib/nvim-detect.sh。只读真实前台进程，避免
# nvim 被 kill、崩溃或挂起后留下历史状态，让整个 window 找不到投递目标

set -eu

. "$(dirname "$0")/lib/nvim-detect.sh"

# $TMUX_PANE 是 tmux 注入给 pane 内进程的自身 id，比 display-message 更准：
# 后者不带 -t 时取的是「当前活动 pane」，nvim 不在活动 pane 时会认错自己
current="${NVD_TMUX_ORIGIN_PANE:-${TMUX_PANE:-$(tmux display-message -p '#{pane_id}')}}"
target_window="${NVD_TMUX_ORIGIN_WINDOW:-}"

if [ -n "$target_window" ]; then
  tmux display-message -p -t "$target_window" '#{window_id}' >/dev/null 2>&1 || target_window=""
fi

panes=$(tmux list-panes -t "${target_window:-$current}" \
  -F '#{pane_id}|#{pane_pid}|#{pane_current_command}|#{pane_tty}|#{pane_dead}')

is_ai() {
  case ${1##*/} in
    pi|codex|claude|grok|opencode|agy|gemini|aider|copilot|cursor-agent) return 0 ;;
    *) return 1 ;;
  esac
}

# Node/Bun 启动的 CLI 有时只显示运行时名称。只看前台进程组的入口，
# 不在任意参数或窗口标题中搜索，避免把文件名、提示词当成命令
pane_runs_ai() {
  is_ai "$1" && return 0
  while read -r ai_state ai_group ai_front ai_exe ai_entry ai_rest; do
    [ "$ai_group" = "$ai_front" ] || continue
    case $ai_state in *[TXZ]*) continue ;; esac
    is_ai "$ai_exe" && return 0
    case ${ai_exe##*/} in
      node|bun|deno) is_ai "${ai_entry%.js}" && return 0 ;;
    esac
  done <<EOF
$(ps -ww -t "${2#/dev/}" -o state=,pgid=,tpgid=,args= 2>/dev/null || true)
EOF
  return 1
}

# 按实际分屏数判断，不能把「多格中只有一个 shell」当成双分屏
ai_count=0
while IFS='|' read -r ai_id ai_pid ai_cmd ai_tty ai_dead; do
  [ "$ai_id" = "$current" ] || ai_count=$((ai_count + 1))
done <<EOF
$panes
EOF

set --
while IFS='|' read -r ai_id ai_pid ai_cmd ai_tty ai_dead; do
  [ "$ai_id" != "$current" ] && [ "$ai_dead" = 0 ] || continue
  if [ "$ai_count" -eq 1 ]; then
    pane_runs_nvim "$ai_pid" "$ai_cmd" && continue
  else
    is_nvim_name "$ai_cmd" && continue
    pane_runs_ai "$ai_cmd" "$ai_tty" || continue
  fi
  set -- "$@" "$ai_id"
done <<EOF
$panes
EOF

if [ "$#" -eq 0 ]; then
  [ "$ai_count" -gt 1 ] && exit 2
  exit 1
fi
ai_buffer="nvim-send-$$"
tmux load-buffer -b "$ai_buffer" -
trap 'tmux delete-buffer -b "$ai_buffer"' EXIT
ai_result=0
for ai_target do
  tmux paste-buffer -b "$ai_buffer" -t "$ai_target" -p || ai_result=1
done
exit "$ai_result"
