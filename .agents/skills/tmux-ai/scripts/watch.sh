#!/usr/bin/env bash
set -euo pipefail

MAIN_PANE=${1:?Usage: watch.sh <main_pane_id> <session_dir> [poll_interval]}
SESSION_DIR=${2:?Missing session directory}
INTERVAL=${3:-5}
TIMEOUT=${TMUX_AI_TIMEOUT:-3600}
[[ -d $SESSION_DIR && $TIMEOUT =~ ^[1-9][0-9]*$ && $INTERVAL =~ ^[1-9][0-9]*$ ]] || {
    echo 'Invalid session directory, timeout or interval' >&2
    exit 1
}

pane_alive() {
    [[ $(tmux display-message -p -t "$1" '#{pane_id}:#{pane_dead}') == "$1:0" ]]
}

# 超时只结束等待，不关闭 pane，也不把未完成的输出当作结果
while pane_alive "$MAIN_PANE"; do
    if [[ -f $SESSION_DIR/failed ]]; then
        notice=AI_FAILED
    elif [[ -f $SESSION_DIR/done ]]; then
        notice=AI_DONE
    elif [[ -n ${SUB_PANE:-} ]] && ! pane_alive "$SUB_PANE"; then
        notice=AI_FAILED
    elif (( SECONDS >= TIMEOUT )); then
        notice=AI_TIMEOUT
    else
        remaining=$((TIMEOUT - SECONDS))
        sleep "$((INTERVAL < remaining ? INTERVAL : remaining))"
        continue
    fi

    tmux send-keys -t "$MAIN_PANE" -l "[$notice] $SESSION_DIR"
    tmux send-keys -t "$MAIN_PANE" Enter
    exit 0
done
