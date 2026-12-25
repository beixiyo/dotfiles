#!/usr/bin/env bash
# 安装媒体播放全家桶（mpv、yt-dlp、ffmpeg；Linux 额外安装 mpv-mpris 对接全局媒体键）
#
# 用法：
#   ./setup-media.sh            # 安装 mpv / yt-dlp / ffmpeg，Linux 同时安装 mpv-mpris
#   ./setup-media.sh --no-mpris # 跳过 mpv-mpris

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for lib_file in common packages; do
  # shellcheck disable=SC1090 # 文件名来自上方固定列表
  source "$SCRIPT_DIR/lib/$lib_file.sh"
done

CORE_COMMANDS=(mpv yt-dlp ffmpeg)

current_os() {
  printf '%s\n' "${TEST_OS:-$(uname -s)}"
}

has_mpv_mpris() {
  local root="${TEST_ROOT:-}"
  local path
  for path in /etc/mpv/scripts/mpris.so /usr/lib/mpv-mpris/mpris.so /usr/lib/mpv/mpris.so; do
    if [ -e "${root}${path}" ]; then
      return 0
    fi
  done
  case "$PKG_MANAGER" in
    paru|yay|pacman) pacman -Qi mpv-mpris >/dev/null 2>&1 ;;
    apt|apt-get)     dpkg -s mpv-mpris >/dev/null 2>&1 ;;
    *)               return 1 ;;
  esac
}

install_core() {
  local cmd
  for cmd in "${CORE_COMMANDS[@]}"; do
    if command -v "$cmd" >/dev/null 2>&1; then
      log_ok "[skip] $cmd ($(command -v "$cmd"))"
      continue
    fi
    log "Installing $cmd ..."
    install_package "$cmd"
    if ! command -v "$cmd" >/dev/null 2>&1; then
      log_err "$cmd is still unavailable after installation; check package manager output and PATH"
      return 1
    fi
    log_ok "[installed] $cmd"
  done
}

install_mpris() {
  if [ "$(current_os)" != 'Linux' ]; then
    return 0
  fi
  if has_mpv_mpris; then
    log_ok '[skip] mpv-mpris already installed'
    return 0
  fi
  case "$PKG_MANAGER" in
    paru|yay|pacman|apt|apt-get)
      log 'Installing mpv-mpris ...'
      install_package mpv-mpris
      if ! has_mpv_mpris; then
        log_err 'mpv-mpris is still unavailable after installation'
        return 1
      fi
      log_ok '[installed] mpv-mpris'
      ;;
    *)
      log_warn "Automatic installation of mpv-mpris is not configured for $PKG_MANAGER; install it manually if you need MPRIS media keys"
      ;;
  esac
}

main() {
  init_colors

  local with_mpris=1
  case "${1:-}" in
    '') ;;
    --no-mpris) with_mpris=0 ;;
    -h|--help)
      printf 'Usage: %s [--no-mpris]\n' "$0"
      exit 0
      ;;
    *)
      printf 'Usage: %s [--no-mpris]\n' "$0" >&2
      exit 1
      ;;
  esac

  PKG_MANAGER="$(detect_package_manager)"
  if [ -z "$PKG_MANAGER" ]; then
    log_err 'No supported package manager found'
    exit 1
  fi
  log "Package manager: $PKG_MANAGER"

  install_core
  if [ "$with_mpris" -eq 1 ]; then
    install_mpris
  fi

  log_ok 'Media toolchain ready'
}

main "$@"
