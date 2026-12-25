#!/usr/bin/env bash
# Niri 安装行为回归，由 tests/run.sh 在一次性 Arch 容器中调用
#
# 使用命令替身运行真实 setup-niri.sh，分别验证 Arch（pacman）与 Fedora（dnf/rpm）
# 下的 provider 安装顺序、幂等跳过、locale 安装读回契约与不支持包管理器的拒绝行为

set -euo pipefail

SOURCE_DIR='/workspace'
FIXTURE_DIR='/tmp/one-click-config-niri-fixture'
STATE_DIR="$FIXTURE_DIR/state"
BIN_DIR="$FIXTURE_DIR/bin"
PACKAGE_LOG="$FIXTURE_DIR/packages.log"

cleanup() {
  rm -rf "$FIXTURE_DIR"
  rm -f /tmp/niri-deps.out /tmp/niri-locale.out /tmp/niri-fedora-deps.out \
    /tmp/niri-fedora-rerun.out /tmp/niri-fedora-locale.out /tmp/niri-unsupported.out
}

trap cleanup EXIT
cleanup
mkdir -p "$STATE_DIR" "$BIN_DIR"

TEST_HOME="$FIXTURE_DIR/home"
mkdir -p "$TEST_HOME"

# ── 1. Arch（pacman）回归 ────────────────────────────────────

cat > "$BIN_DIR/pacman" <<'EOF'
#!/usr/bin/env bash
state_dir="${NIRI_TEST_STATE_DIR:?}"
package_log="${NIRI_TEST_PACKAGE_LOG:?}"

case "${1:-}" in
  -Qi)
    [ -e "$state_dir/package-${2:?}" ]
    ;;
  -Syu)
    exit 0
    ;;
  -S)
    package="${*: -1}"
    printf '%s\n' "$package" >> "$package_log"
    touch "$state_dir/package-$package"
    ;;
  *)
    exit 1
    ;;
esac
EOF

cat > "$BIN_DIR/locale" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = '-a' ] && [ -e "${NIRI_TEST_STATE_DIR:?}/package-glibc-locales" ]; then
  printf 'C\nzh_CN.utf8\n'
else
  printf 'C\n'
fi
EOF

chmod +x "$BIN_DIR/pacman" "$BIN_DIR/locale"

export NIRI_TEST_STATE_DIR="$STATE_DIR"
export NIRI_TEST_PACKAGE_LOG="$PACKAGE_LOG"
export PATH="$BIN_DIR:/usr/local/sbin:/usr/local/bin:/usr/bin"
export HOME="$TEST_HOME"
unset XDG_CONFIG_HOME XDG_STATE_HOME

printf 'n\n' | bash "$SOURCE_DIR/setup-niri.sh" --deps >/tmp/niri-deps.out 2>&1

gtk_line="$(grep -nFx 'xdg-desktop-portal-gtk' "$PACKAGE_LOG" | cut -d: -f1)"
jack_line="$(grep -nFx 'pipewire-jack' "$PACKAGE_LOG" | cut -d: -f1)"
niri_line="$(grep -nFx 'niri' "$PACKAGE_LOG" | cut -d: -f1)"
gnome_line="$(grep -nFx 'xdg-desktop-portal-gnome' "$PACKAGE_LOG" | cut -d: -f1)"
qt_backend_line="$(grep -nFx 'qt6-multimedia-ffmpeg' "$PACKAGE_LOG" | cut -d: -f1)"
plasma_line="$(grep -nFx 'plasma-workspace' "$PACKAGE_LOG" | cut -d: -f1)"

[ "$gtk_line" -lt "$niri_line" ]
[ "$jack_line" -lt "$gnome_line" ]
[ "$qt_backend_line" -lt "$plasma_line" ]
printf 'PASS: Arch explicit Portal, JACK and Qt providers are installed before consumers\n'

if grep -Fxq 'mpd' "$PACKAGE_LOG" || grep -Fxq 'mpd-mpris' "$PACKAGE_LOG"; then
  printf 'FAIL: Niri must not install music packages\n' >&2
  exit 1
fi

: > "$PACKAGE_LOG"
bash "$SOURCE_DIR/setup-niri.sh" --locale >/tmp/niri-locale.out 2>&1

grep -Fxq 'glibc-locales' "$PACKAGE_LOG"
grep -qx 'zh_CN.utf8' <<< "$(PATH="$BIN_DIR:/usr/local/sbin:/usr/local/bin:/usr/bin" locale -a)"
grep -Fq 'zh_CN.UTF-8 locale installed' /tmp/niri-locale.out
printf 'PASS: Arch missing zh_CN locale installs glibc-locales and verifies the result\n'

# ── 2. Fedora（dnf + rpm）回归 ────────────────────────────────

FEDORA_BIN="$FIXTURE_DIR/fedora-bin"
FEDORA_STATE="$FIXTURE_DIR/fedora-state"
FEDORA_LOG="$FIXTURE_DIR/fedora-packages.log"
mkdir -p "$FEDORA_BIN" "$FEDORA_STATE"

# 构造屏蔽容器内 pacman 的最小隔离 PATH，让 detect_package_manager 命中 dnf
for tool in bash cat chmod cp cut date dirname env grep id mkdir mktemp mv printf rm sed touch tr uname; do
  target="$(command -v "$tool" || true)"
  if [ -n "$target" ]; then
    ln -sf "$target" "$FEDORA_BIN/$tool"
  fi
done

cat > "$FEDORA_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
state_dir="${NIRI_TEST_STATE_DIR:?}"
package_log="${NIRI_TEST_PACKAGE_LOG:?}"

case "${1:-}" in
  makecache)
    printf 'makecache\n' >> "$package_log"
    exit 0
    ;;
  install)
    package="${*: -1}"
    printf '%s\n' "$package" >> "$package_log"
    touch "$state_dir/package-$package"
    ;;
  *)
    exit 1
    ;;
esac
EOF

cat > "$FEDORA_BIN/rpm" <<'EOF'
#!/usr/bin/env bash
state_dir="${NIRI_TEST_STATE_DIR:?}"
if [ "${1:-}" = '-q' ]; then
  [ -e "$state_dir/package-${2:?}" ]
  exit $?
fi
exit 1
EOF

cat > "$FEDORA_BIN/locale" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = '-a' ] && [ -e "${NIRI_TEST_STATE_DIR:?}/package-glibc-langpack-zh" ]; then
  printf 'C\nzh_CN.utf8\n'
else
  printf 'C\n'
fi
EOF

chmod +x "$FEDORA_BIN/dnf" "$FEDORA_BIN/rpm" "$FEDORA_BIN/locale"

: > "$FEDORA_LOG"
env -i PATH="$FEDORA_BIN" HOME="$TEST_HOME" \
  NIRI_TEST_STATE_DIR="$FEDORA_STATE" \
  NIRI_TEST_PACKAGE_LOG="$FEDORA_LOG" \
  bash "$SOURCE_DIR/setup-niri.sh" --deps >/tmp/niri-fedora-deps.out 2>&1

[ "$(grep -cFx 'makecache' "$FEDORA_LOG")" -eq 1 ]
f_gtk_line="$(grep -nFx 'xdg-desktop-portal-gtk' "$FEDORA_LOG" | cut -d: -f1)"
f_jack_line="$(grep -nFx 'pipewire-jack-audio-connection-kit' "$FEDORA_LOG" | cut -d: -f1)"
f_niri_line="$(grep -nFx 'niri' "$FEDORA_LOG" | cut -d: -f1)"
f_gnome_line="$(grep -nFx 'xdg-desktop-portal-gnome' "$FEDORA_LOG" | cut -d: -f1)"

[ "$f_gtk_line" -lt "$f_niri_line" ]
[ "$f_jack_line" -lt "$f_gnome_line" ]
for pkg in pipewire wireplumber pipewire-pulseaudio pipewire-alsa noctalia libsecret breeze-cursor-theme kvantum plasma-integration plasma-workspace; do
  grep -Fxq "$pkg" "$FEDORA_LOG"
done
if grep -Fxq 'mark-shot' "$FEDORA_LOG" || grep -Fxq 'qt6-multimedia-ffmpeg' "$FEDORA_LOG"; then
  printf 'FAIL: Fedora must not install Arch-only packages\n' >&2
  exit 1
fi
printf 'PASS: Fedora installs dnf packages in provider order via lib/packages.sh\n'

# 幂等重跑：rpm -q 命中后不再触发 dnf makecache 或安装
: > "$FEDORA_LOG"
env -i PATH="$FEDORA_BIN" HOME="$TEST_HOME" \
  NIRI_TEST_STATE_DIR="$FEDORA_STATE" \
  NIRI_TEST_PACKAGE_LOG="$FEDORA_LOG" \
  bash "$SOURCE_DIR/setup-niri.sh" --deps >/tmp/niri-fedora-rerun.out 2>&1
[ ! -s "$FEDORA_LOG" ]
printf 'PASS: Fedora rerun skips already installed packages via rpm -q\n'

# Fedora locale 使用 glibc-langpack-zh
: > "$FEDORA_LOG"
env -i PATH="$FEDORA_BIN" HOME="$TEST_HOME" \
  NIRI_TEST_STATE_DIR="$FEDORA_STATE" \
  NIRI_TEST_PACKAGE_LOG="$FEDORA_LOG" \
  bash "$SOURCE_DIR/setup-niri.sh" --locale >/tmp/niri-fedora-locale.out 2>&1
grep -Fxq 'glibc-langpack-zh' "$FEDORA_LOG"
grep -Fq 'zh_CN.UTF-8 locale installed' /tmp/niri-fedora-locale.out
printf 'PASS: Fedora missing zh_CN locale installs glibc-langpack-zh and verifies the result\n'

# ── 3. 不支持的包管理器应明确报错退出 ────────────────────────

rm -f "$FEDORA_BIN/dnf" "$FEDORA_BIN/rpm"
cat > "$FEDORA_BIN/brew" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$FEDORA_BIN/brew"

if env -i PATH="$FEDORA_BIN" HOME="$TEST_HOME" \
  bash "$SOURCE_DIR/setup-niri.sh" --deps >/tmp/niri-unsupported.out 2>&1; then
  printf 'FAIL: unsupported package manager must fail cleanly\n' >&2
  exit 1
fi
grep -Fq 'Unsupported package manager for setup-niri.sh' /tmp/niri-unsupported.out
printf 'PASS: unsupported package manager fails with clear error\n'
