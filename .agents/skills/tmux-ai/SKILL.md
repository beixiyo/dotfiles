---
name: tmux-ai
description: 使用 tmux 协调多个 AI 进程互相协作或 review，子 AI 工作时后台 bash 轮询完成状态，完成后通知主 agent。必须由用户自己调用
---

## 标准工作流

在 tmux 中运行，先确认目标项目目录和子 AI 命令可用。`spawn.sh` 创建子 pane，并自动启动 `watch.sh`，主 Agent 不需要自己轮询

```bash
set -euo pipefail
SCRIPTS="$HOME/.agents/skills/tmux-ai/scripts"
# 取主 Agent 自己的 pane，不跟随用户当前焦点
MAIN_PANE=${TMUX_PANE:?Run inside tmux}

# 默认右分屏，可追加 tmux split-window 参数
spawn_result=$("$SCRIPTS/spawn.sh" "$MAIN_PANE")
SUB_PANE=${spawn_result%%$'\n'*}
SESSION_DIR=${spawn_result#*$'\n'}
printf 'Session: %s\n' "$SESSION_DIR"

# 下面三步放在同一个 Bash 调用里，任一步失败都停止派发并通知监听脚本
trap 'touch "$SESSION_DIR/failed"' ERR
"$SCRIPTS/send.sh" "$SUB_PANE" "cd /path/to/project && opencode"
"$SCRIPTS/wait-ready.sh" "$SUB_PANE" "Ask anything" 30 1
"$SCRIPTS/send.sh" "$SUB_PANE" "请 review 项目代码，把结果写入 $SESSION_DIR/output.md，完成后执行 touch $SESSION_DIR/done"
trap - ERR
```

- 把示例目录、启动命令和任务替换成实际值。`send.sh` 按字面发送文本并回车；先进入目标项目再启动子 AI，只有就绪后才能发送任务
- `wait-ready.sh <pane_id> <keyword> [timeout] [poll_interval] [delay_after]` 默认等 30 秒，每秒检查一次，命中后再等 3 秒。OpenCode 可用 `Ask anything`，Claude Code 可用 `❯`。版本变化时先观察实际 TUI，选不会和 shell 提示符混淆的稳定文字
- 每个任务使用独立的 `/tmp/ai-collab/session.XXXXXXXX/`。给子 AI 的结果和完成标记必须用绝对路径，先写 `output.md` 再创建 `done`
- `watch.sh` 每 5 秒检查一次，默认最多等 3600 秒。需要更长时间时，在 `spawn.sh` 前设置 `export TMUX_AI_TIMEOUT=7200`（正整数秒）

## 收到通知后

按通知中的目录找到这次任务。新 Bash 调用中从本次 `spawn.sh` 返回的目录恢复变量：`source "$SESSION_DIR/session.env"`（先把 `SESSION_DIR` 设为该绝对路径）

| 通知或情况 | 处理方式 |
|---|---|
| `[AI_DONE]` | 仅 `done` 标记表示完成。优先读 `output.md`，缺失时用下方命令抓屏 |
| `[AI_FAILED]` | 启动、等待就绪、发送失败或子 pane 已退出。检查命令和 pane 状态，不继续发任务 |
| `[AI_TIMEOUT]` | 监听已结束，子 AI 可能仍在工作。先检查进度，不自动重派 |
| 主 pane 消失 | 监听自动退出，保留会话文件 |
| 创建 pane 失败 | `spawn.sh` 返回非零，不启动监听，不派发任务 |

```bash
# 抓取子 pane 的输出，受 tmux 滚动缓冲区限制
"$SCRIPTS/read.sh" "$SUB_PANE" 200
```

会话目录不自动清理，监听脚本的错误见 `watch.log`
