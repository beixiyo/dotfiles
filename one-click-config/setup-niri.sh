#!/usr/bin/env bash
# 一键部署 Niri 桌面环境（Arch Linux / Fedora）
#
# 用法：
#   ./setup-niri.sh           # 安装全部
#   ./setup-niri.sh --deps    # 仅安装依赖包
#   ./setup-niri.sh --locale  # 仅生成 zh_CN locale
#
# 前提：
#   - Arch Linux（pacman / paru / yay）或 Fedora 44+（dnf）
#   - 已通过 setup-user.sh 部署 dotfiles 配置（或直接将仓库 clone 到 ~）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$SCRIPT_DIR/lib"
for lib_file in common packages; do
  # shellcheck disable=SC1090 # 文件名来自上方固定列表
  source "$LIB_DIR/${lib_file}.sh"
done

init_colors

# ── 发行版包映射（Bash 4+ 关联数组） ────────────────────────────

# 固定分组顺序（provider 必须先于 consumer）
readonly PACKAGE_GROUPS=(
  'core|核心（合成器 + Portal + XWayland）'
  'ui|Noctalia 桌面 Shell 与基础集成'
  'media|媒体控制（亮度 + Playerctl）'
  'keyring|密钥环（加密剪贴板历史）'
  'compat|旧托盘图标兼容桥'
)

# 按「发行版:组键」映射包列表；同组内顺序即安装顺序
# - Arch：先装 xdg-desktop-portal-gtk / pipewire-jack / qt6-multimedia-ffmpeg 固定 provider
# - Fedora：Everything 最小安装可能不含完整音频栈，显式装 PipeWire 及 JACK 兼容层
declare -rA DISTRO_PACKAGES=(
  [arch:core]='xdg-desktop-portal-gtk pipewire-jack niri xdg-desktop-portal-gnome xwayland-satellite'
  [arch:ui]='noctalia libnotify wl-clipboard xdg-user-dirs'
  [arch:media]='brightnessctl playerctl'
  [arch:keyring]='gnome-keyring'
  [arch:compat]='qt6-multimedia-ffmpeg plasma-workspace'
  [arch:screenshot]='mark-shot'

  [fedora:core]='xdg-desktop-portal-gtk pipewire wireplumber pipewire-pulseaudio pipewire-alsa pipewire-jack-audio-connection-kit niri xdg-desktop-portal-gnome xwayland-satellite'
  [fedora:ui]='noctalia libnotify wl-clipboard xdg-user-dirs breeze-cursor-theme kvantum plasma-integration'
  [fedora:media]='brightnessctl playerctl'
  [fedora:keyring]='gnome-keyring libsecret'
  [fedora:compat]='plasma-workspace'
  [fedora:screenshot]=''
)

declare -rA LOCALE_PACKAGE=(
  [arch]='glibc-locales'
  [fedora]='glibc-langpack-zh'
)

DISTRO=''

# ── 函数 ──────────────────────────────────────────────────────

init_distro() {
  if [ -z "$PKG_MANAGER" ]; then
    PKG_MANAGER="$(detect_package_manager)"
  fi

  case "$PKG_MANAGER" in
    paru|yay|pacman) DISTRO='arch' ;;
    dnf)             DISTRO='fedora' ;;
    *)
      log_err "Unsupported package manager for setup-niri.sh: ${PKG_MANAGER:-none} (supported: pacman / paru / yay / dnf)"
      exit 1
      ;;
  esac
}

install_packages() {
  local label="$1"
  shift

  local pkg
  log "Installing $label ..."
  for pkg in "$@"; do
    if is_package_installed "$pkg"; then
      log "  $pkg already installed, skipping"
    else
      log "  Installing $pkg ..."
      install_package "$pkg"
    fi
  done
  log_ok "$label done"
}

setup_deps() {
  init_distro
  log "Package manager: $PKG_MANAGER ($DISTRO)"

  local entry group label
  local -a pkgs=()
  for entry in "${PACKAGE_GROUPS[@]}"; do
    IFS='|' read -r group label <<< "$entry"
    read -r -a pkgs <<< "${DISTRO_PACKAGES[$DISTRO:$group]}"
    install_packages "$label" "${pkgs[@]}"
  done

  local -a screenshot_pkgs=()
  read -r -a screenshot_pkgs <<< "${DISTRO_PACKAGES[$DISTRO:screenshot]}"
  if [ "${#screenshot_pkgs[@]}" -eq 0 ]; then
    log_warn "mark-shot is not packaged for $PKG_MANAGER; install manually from https://github.com/jswysnemc/mark-shot if needed"
    return
  fi

  printf '\n' >&2
  printf '[%s] Install mark-shot (截图+标注)? [y/N] ' "$(date +'%F %T')" >&2
  read -r resp || resp=''
  if [[ "$resp" =~ ^[yY] ]]; then
    install_packages "截图标注工具" "${screenshot_pkgs[@]}"

    printf '[%s] Set up OCR backend (rapidocr via pip) for copy image text? [y/N] ' "$(date +'%F %T')" >&2
    read -r resp || resp=''
    if [[ "$resp" =~ ^[yY] ]]; then
      log "Setting up OCR Python venv ..."
      python3 -m venv ~/.local/share/mark-shot/ocr-venv
      ~/.local/share/mark-shot/ocr-venv/bin/pip install -U pip rapidocr onnxruntime
      log_ok "OCR backend installed"
    else
      log "Skipping OCR backend; mark-shot will use tesseract if available, or OCR will be unavailable"
    fi
  else
    log "Skipping mark-shot"
  fi
}

setup_noctalia_service() {
  local service_file="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/noctalia.service"

  if ! command -v systemctl >/dev/null 2>&1; then
    log_warn "systemctl not found; enable noctalia.service manually"
    return
  fi

  if [ ! -f "$service_file" ]; then
    log_warn "$service_file not found; deploy dotfiles before enabling Noctalia"
    return
  fi

  log "Enabling Noctalia user service ..."
  if systemctl --user daemon-reload && systemctl --user enable noctalia.service; then
    log_ok "Noctalia user service enabled"
  else
    log_warn "Could not enable noctalia.service; run systemctl --user enable noctalia.service after login"
  fi
}

has_zh_cn_locale() {
  grep -qiE '^zh_CN\.utf-?8$' <<< "$(locale -a 2>/dev/null || true)"
}

setup_locale() {
  init_distro
  log "Generating zh_CN.UTF-8 locale ..."
  if has_zh_cn_locale; then
    log "zh_CN.UTF-8 already generated, skipping"
    return
  fi

  local locale_pkg="${LOCALE_PACKAGE[$DISTRO]}"
  if ! is_package_installed "$locale_pkg"; then
    log "Installing $DISTRO locale data ($locale_pkg) ..."
    install_package "$locale_pkg"
  fi
  if has_zh_cn_locale; then
    log_ok "zh_CN.UTF-8 locale installed"
    return
  fi

  # 兼容仍由 /etc/locale.gen 管理 locale 的旧版 Arch
  if [ "$DISTRO" = 'arch' ]; then
    run_privileged cp /etc/locale.gen "/etc/locale.gen.bak.$(date +%s)" || log_warn 'could not back up /etc/locale.gen'
    run_privileged sed -i 's/^#zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen
    run_privileged locale-gen
    if has_zh_cn_locale; then
      log_ok "zh_CN.UTF-8 locale generated"
      return
    fi
  fi

  log_err "zh_CN.UTF-8 is still unavailable after locale setup"
  return 1
}

show_summary() {
  printf '\n' >&2
  log "═══════════════════════════════════════════"
  log "  Niri 部署完成"
  log "═══════════════════════════════════════════"
  log ""
  log "  配置文件已在 dotfiles 仓库中，无需额外操作："
  log "    ~/.config/niri/       合成器配置"
  log "    ~/.config/noctalia/   状态栏、通知、启动器、锁屏、壁纸与动态配色"
  log "    ~/.config/systemd/user/noctalia.service"
  log ""
  log "  启动方式（任选一种）："
  log "    - TTY 启动：niri-session"
  log "    - 显示管理器：装 greetd / SDDM 等，选 Niri 会话"
  log ""
  log "  Noctalia 会随图形会话启动，并从 ~/Pictures 选择壁纸和生成主题。"
  log ""
}

# ── 入口 ──────────────────────────────────────────────────────

case "${1:-all}" in
  --deps)   setup_deps ;;
  --locale) setup_locale ;;
  all)
    setup_deps
    setup_locale
    setup_noctalia_service
    show_summary
    ;;
  *)
    echo "Usage: $0 [--deps|--locale]" >&2
    exit 1
    ;;
esac
