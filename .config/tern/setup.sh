#!/usr/bin/env bash
# Tern 环境初始化脚本（声明式清单 + 通用引擎，兼容 macOS Bash 3.2+ 与 Linux）
#
# 用法：
#   bash ~/.config/tern/setup.sh            # 幂等建立配置软链，链接本地插件或安装缺失的远端插件
#   bash ~/.config/tern/setup.sh --update   # 额外刷新已通过远端安装的插件副本
#
# Windows 客户端（PowerShell）
#   $dst = "$env:APPDATA\Tern"
#   New-Item -ItemType Directory -Force "$dst\plugins" | Out-Null
#   Copy-Item .\settings.json "$dst\settings.json" -Force
#   tern plugin install github.com/beixiyo/vv-splits.nvim/tern
#   Copy-Item -Recurse -Force .\plugins\tern-tools "$dst\plugins\tern-tools"

set -euo pipefail

# ── 声明式配置清单（以后增删配置或插件只改这两块）────────────────────

declare_files() {
  link_config "settings.json"
}

declare_plugins() {
  plugin vv-splits \
    --remote "github.com/beixiyo/vv-splits.nvim/tern" \
    --local  "$HOME/.config/nvim/vendors/vv-splits.nvim/tern" \
    --local  "${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site/pack/core/opt/vv-splits.nvim/tern"

  # 纯远端插件示例（支持 GitHub 仓库或子目录）：
  # plugin jsonx --remote "github.com/stencil-hq/tern/sdk/plugins/examples/jsonx"

  # 纯本地插件示例：
  # plugin my-tool --local "$HOME/code/tern-my-tool"
}

# ── 参数解析与平台路径 ───────────────────────────────────────────────

tern_update=0
for tern_arg in "$@"; do
  case "$tern_arg" in
    --update)
      tern_update=1
      ;;
    -h|--help)
      printf 'Usage: %s [--update]\n' "$0"
      printf '  --update  Refresh already-installed remote Tern plugins (--force)\n'
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n' "$tern_arg" >&2
      exit 1
      ;;
  esac
done

tern_src_dir=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
tern_os=$(uname -s)

case "$tern_os" in
  Darwin)
    tern_target_dir="$HOME/Library/Application Support/Tern"
    ;;
  Linux)
    tern_target_dir="${XDG_CONFIG_HOME:-$HOME/.config}/tern"
    ;;
  *)
    printf 'Unsupported OS: %s\n' "$tern_os" >&2
    exit 1
    ;;
esac

tern_plugins_dst="$tern_target_dir/plugins"

# ── 通用引擎（不含具体插件名）────────────────────────────────────────

run_tern() {
  if [[ "$tern_os" == "Darwin" ]]; then
    # macOS 上去掉 shell 里的 TERN_CONFIG_DIR，确保操作指向 GUI 使用的 Application Support 目录
    env -u TERN_CONFIG_DIR tern "$@"
  else
    tern "$@"
  fi
}

link_file_idempotent() {
  local tern_src=$1
  local tern_dst=$2

  if [[ -L "$tern_dst" ]]; then
    local tern_cur
    tern_cur=$(readlink "$tern_dst")
    if [[ "$tern_cur" == "$tern_src" ]]; then
      printf 'ok: %s -> %s (already linked)\n' "$tern_dst" "$tern_src"
      return 0
    fi
  fi

  if [[ -e "$tern_dst" || -L "$tern_dst" ]]; then
    local tern_bak="${tern_dst}.bak.$(date '+%Y%m%d-%H%M%S')"
    mv -- "$tern_dst" "$tern_bak"
    printf 'backup: %s -> %s\n' "$tern_dst" "$tern_bak"
  fi

  mkdir -p -- "$(dirname -- "$tern_dst")"
  ln -s -- "$tern_src" "$tern_dst"
  printf 'linked: %s -> %s\n' "$tern_dst" "$tern_src"
}

link_config() {
  local tern_rel=$1
  local tern_src="$tern_src_dir/$tern_rel"
  local tern_dst="$tern_target_dir/$tern_rel"

  if [[ "$tern_src_dir" == "$tern_target_dir" ]]; then
    printf 'ok: %s (default config dir; no symlink needed)\n' "$tern_dst"
    return 0
  fi

  link_file_idempotent "$tern_src" "$tern_dst"
}

resolve_local_dir() {
  local tern_cand
  for tern_cand in "$@"; do
    if [[ -d "$tern_cand" && -f "$tern_cand/plugin.toml" ]]; then
      (cd -P -- "$tern_cand" && pwd -P)
      return 0
    fi
  done
  return 1
}

link_local_plugin() {
  local tern_id=$1
  local tern_dir=$2

  if command -v tern >/dev/null 2>&1; then
    # 若此前通过远端安装了静态副本，切回本地源码链接前先移除旧副本，避免 tern plugin link 报已存在
    if [[ -d "$tern_plugins_dst/$tern_id" && ! -f "$tern_plugins_dst/${tern_id}.path" ]]; then
      run_tern plugin remove "$tern_id"
    fi
    run_tern plugin link "$tern_dir"
  else
    mkdir -p -- "$tern_plugins_dst"
    printf '%s\n' "$tern_dir" > "$tern_plugins_dst/${tern_id}.path"
    printf 'linked plugin path: %s/%s.path -> %s\n' "$tern_plugins_dst" "$tern_id" "$tern_dir"
  fi
}

# 用法: plugin <id> [--remote <src>] [--local <dir>]...
plugin() {
  local tern_id=${1:-}
  if [[ -z "$tern_id" ]]; then
    printf 'plugin: missing plugin id\n' >&2
    return 1
  fi
  shift

  local tern_remote=""
  local tern_locals=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --remote)
        tern_remote=${2:-}
        shift 2
        ;;
      --local)
        tern_locals+=("${2:-}")
        shift 2
        ;;
      *)
        printf 'plugin %s: unknown option %s\n' "$tern_id" "$1" >&2
        return 1
        ;;
    esac
  done

  # 1. 命中任一本地源码目录：优先走 link
  local tern_local_dir=""
  if [[ ${#tern_locals[@]} -gt 0 ]] && tern_local_dir=$(resolve_local_dir "${tern_locals[@]}"); then
    link_local_plugin "$tern_id" "$tern_local_dir"
    return 0
  fi

  # 2. 已有有效 .path 链接：保持幂等
  local tern_path_file="$tern_plugins_dst/${tern_id}.path"
  if [[ -f "$tern_path_file" ]]; then
    local tern_existing_link
    tern_existing_link=$(head -n 1 "$tern_path_file")
    if [[ -n "$tern_existing_link" && -f "$tern_existing_link/plugin.toml" ]]; then
      printf 'ok: %s already linked (%s)\n' "$tern_id" "$tern_existing_link"
      return 0
    fi
  fi

  # 3. 无远端源可回退
  if [[ -z "$tern_remote" ]]; then
    printf 'skip: %s (no local plugin directory found)\n' "$tern_id"
    return 0
  fi

  # 4. 已有远端安装副本：默认跳过联网，显式 --update 才刷新
  if [[ -f "$tern_plugins_dst/$tern_id/plugin.toml" && "$tern_update" -eq 0 ]]; then
    printf 'ok: %s already installed (pass --update to refresh)\n' "$tern_id"
    return 0
  fi

  # 5. 回退从远端安装（若存在失效的 .path 先清理）
  if command -v tern >/dev/null 2>&1; then
    if [[ -f "$tern_path_file" ]]; then
      run_tern plugin unlink "$tern_id"
    fi
    printf 'installing %s from %s ...\n' "$tern_id" "$tern_remote"
    if [[ "$tern_update" -eq 1 ]]; then
      run_tern plugin install "$tern_remote" --force
    else
      run_tern plugin install "$tern_remote"
    fi
  else
    printf 'skip: %s (tern not found; run: tern plugin install %s)\n' "$tern_id" "$tern_remote"
  fi
}

link_extra_local_plugins() {
  # 自动发现 ~/.config/tern/plugins/* 下的额外自定义插件（Linux 下与目标重合时不重复链接）
  if [[ ! -d "$tern_src_dir/plugins" || "$tern_src_dir/plugins" == "$tern_plugins_dst" ]]; then
    return 0
  fi

  local tern_dir tern_name
  for tern_dir in "$tern_src_dir"/plugins/*; do
    [[ -d "$tern_dir" && -f "$tern_dir/plugin.toml" ]] || continue
    tern_name=$(basename -- "$tern_dir")
    plugin "$tern_name" --local "$tern_dir"
  done
}

# ── 主流程 ───────────────────────────────────────────────────────────

mkdir -p -- "$tern_target_dir" "$tern_plugins_dst"
declare_files
declare_plugins
link_extra_local_plugins

if [[ "$tern_os" == "Darwin" && -n "${TERN_CONFIG_DIR:-}" && "${TERN_CONFIG_DIR%/}" != "$tern_target_dir" ]]; then
  printf '\nNote: TERN_CONFIG_DIR is currently set to %s.\n' "$TERN_CONFIG_DIR"
  printf 'macOS GUI Tern.app ignores shell rc and uses %s.\n' "$tern_target_dir"
  printf 'Consider removing `export TERN_CONFIG_DIR=...` from ~/.zsh/env.zsh so CLI and GUI stay aligned.\n'
fi
