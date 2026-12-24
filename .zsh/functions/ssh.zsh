#!/usr/bin/env zsh

# SSH interactive tools: fssh / fscp
# fzf UI & logic live in bun/src/ssh/, zsh stays thin glue (no resident bun process during ssh)

() {
  local dir="${${(%):-%x}:A:h}"
  _SSH_BUN="$dir/bun/src/ssh/index.ts"
}

# 从 ~/.ssh/config(含 Include) 选择主机，或直接输入未收录主机快速连接
# 用法：fssh [初始查询]
fssh() {
  require bun || return 1

  local selected_host
  selected_host=$(bun run "$_SSH_BUN" pick-host "${1:-}") || return $?
  [[ -z "$selected_host" ]] && return 0

  if [[ "$TERM" == "xterm-kitty" ]]; then
    kitten ssh "$selected_host"
  else
    ssh "$selected_host"
  fi
}

# 交互式上传或下载文件；目录(或同名冲突多文件)使用 tar 流式传输，普通文件使用 scp
# 用法：fscp [本地基准目录]
fscp() {
  require bun || return 1
  bun run "$_SSH_BUN" fscp "$@"
}
