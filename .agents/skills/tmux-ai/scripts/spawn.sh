#!/usr/bin/env bash
# stdout 依次为子 pane ID 和会话目录，供调用方解析
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
MAIN_PANE=${1:?Usage: spawn.sh <main_pane_id> [tmux split-window args...]}
shift

[[ -x "$SCRIPT_DIR/watch.sh" ]] || { echo 'Missing executable watch.sh' >&2; exit 1; }
[[ ${TMUX_AI_TIMEOUT:-3600} =~ ^[1-9][0-9]*$ ]] || { echo 'Invalid TMUX_AI_TIMEOUT' >&2; exit 1; }
[[ $(tmux display-message -p -t "$MAIN_PANE" '#{pane_id}:#{pane_dead}') == "$MAIN_PANE:0" ]] || {
    echo "Main pane unavailable: $MAIN_PANE" >&2
    exit 1
}

mkdir -p /tmp/ai-collab
SESSION_DIR=$(mktemp -d /tmp/ai-collab/session.XXXXXXXX)
if ! PANE_ID=$(tmux split-window -t "$MAIN_PANE" -h -d -P -F '#{pane_id}' "$@") || [[ ! $PANE_ID =~ ^%[0-9]+$ ]]; then
    echo 'Failed to create child pane' >&2
    rmdir "$SESSION_DIR"
    exit 1
fi

printf 'MAIN_PANE=%q\nSUB_PANE=%q\nSESSION_DIR=%q\nSCRIPTS=%q\n' \
    "$MAIN_PANE" "$PANE_ID" "$SESSION_DIR" "$SCRIPT_DIR" > "$SESSION_DIR/session.env"

SUB_PANE="$PANE_ID" "$SCRIPT_DIR/watch.sh" "$MAIN_PANE" "$SESSION_DIR" \
    </dev/null >"$SESSION_DIR/watch.log" 2>&1 &
printf '%s\n%s\n' "$PANE_ID" "$SESSION_DIR"
