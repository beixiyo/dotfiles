#!/usr/bin/env bash
# 媒体全家桶安装脚本回归测试，由 tests/run.sh 在一次性 Arch 容器中调用
#
# 使用命令替身运行真实 setup-media.sh，验证：
#   1. Arch Linux 安装 mpv / yt-dlp / ffmpeg 及 mpv-mpris
#   2. 已安装时重复运行幂等跳过
#   3. --no-mpris 跳过 mpv-mpris
#   4. 非 Linux（Darwin + brew）只装核心包，不装 mpv-mpris

set -euo pipefail

SOURCE_DIR="${1:-/workspace}"
FIXTURE_DIR='/tmp/one-click-config-media-fixture'
STATE_DIR="$FIXTURE_DIR/state"
BIN_DIR="$FIXTURE_DIR/bin"
PACKAGE_LOG="$FIXTURE_DIR/packages.log"
OUTPUT_FILE="$FIXTURE_DIR/out.log"

cleanup() {
  rm -rf "$FIXTURE_DIR"
}

trap cleanup EXIT
cleanup
mkdir -p "$STATE_DIR" "$BIN_DIR"

# 构造最小隔离 PATH（屏蔽宿主机已安装的 mpv/yt-dlp/ffmpeg）
for tool in bash cat chmod cp cut date dirname env grep id mkdir mktemp mv printf rm sed touch tr uname which; do
  target="$(command -v "$tool" || true)"
  if [ -n "$target" ]; then
    ln -sf "$target" "$BIN_DIR/$tool"
  fi
done

cat > "$BIN_DIR/sudo" <<'STUB'
#!/usr/bin/env bash
exec "$@"
STUB
chmod +x "$BIN_DIR/sudo"

cat > "$BIN_DIR/pacman" <<'STUB'
#!/usr/bin/env bash
state_dir="${MEDIA_TEST_STATE_DIR:?}"
bin_dir="${MEDIA_TEST_BIN_DIR:?}"
package_log="${MEDIA_TEST_PACKAGE_LOG:?}"

case "${1:-}" in
  -Qi)
    [ -e "$state_dir/package-${2:?}" ]
    ;;
  -Syu)
    exit 0
    ;;
  -S)
    pkg="${*: -1}"
    printf '%s\n' "$pkg" >> "$package_log"
    touch "$state_dir/package-$pkg"
    case "$pkg" in
      mpv|yt-dlp|ffmpeg)
        printf '#!/usr/bin/env bash\nexit 0\n' > "$bin_dir/$pkg"
        chmod +x "$bin_dir/$pkg"
        ;;
    esac
    ;;
  *)
    exit 1
    ;;
esac
STUB
chmod +x "$BIN_DIR/pacman"

run_media() {
  if ! env -i PATH="$BIN_DIR" HOME="$FIXTURE_DIR" \
    MEDIA_TEST_STATE_DIR="$STATE_DIR" \
    MEDIA_TEST_BIN_DIR="$BIN_DIR" \
    MEDIA_TEST_PACKAGE_LOG="$PACKAGE_LOG" \
    TEST_OS="${TEST_OS:-Linux}" \
    TEST_ROOT="$FIXTURE_DIR/root" \
    bash "$SOURCE_DIR/setup-media.sh" "$@" >"$OUTPUT_FILE" 2>&1; then
    cat "$OUTPUT_FILE" >&2
    return 1
  fi
}

# 1. Arch Linux 默认安装全家桶 + mpv-mpris
: > "$PACKAGE_LOG"
run_media
for pkg in mpv yt-dlp ffmpeg mpv-mpris; do
  grep -Fxq "$pkg" "$PACKAGE_LOG"
done
printf 'PASS: Arch installs mpv, yt-dlp, ffmpeg and mpv-mpris\n'

# 2. 再次运行全部跳过（幂等）
: > "$PACKAGE_LOG"
run_media
[ ! -s "$PACKAGE_LOG" ]
printf 'PASS: rerun skips already installed media packages\n'

# 3. --no-mpris 跳过 mpv-mpris
rm -f "$BIN_DIR/mpv" "$BIN_DIR/yt-dlp" "$BIN_DIR/ffmpeg" "$STATE_DIR"/package-*
: > "$PACKAGE_LOG"
run_media --no-mpris
for pkg in mpv yt-dlp ffmpeg; do
  grep -Fxq "$pkg" "$PACKAGE_LOG"
done
if grep -Fxq 'mpv-mpris' "$PACKAGE_LOG"; then
  printf 'FAIL: --no-mpris must not install mpv-mpris\n' >&2
  exit 1
fi
printf 'PASS: --no-mpris skips mpv-mpris\n'

# 4. Darwin + brew 仅安装核心包，不装 mpv-mpris（容器为 root，用非 root id 替身模拟 macOS 用户）
rm -f "$BIN_DIR/pacman" "$BIN_DIR/mpv" "$BIN_DIR/yt-dlp" "$BIN_DIR/ffmpeg" "$BIN_DIR/id" "$STATE_DIR"/package-*
cat > "$BIN_DIR/id" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = '-u' ]; then
  printf '1000\n'
  exit 0
fi
exec /usr/bin/id "$@"
STUB
cat > "$BIN_DIR/brew" <<'STUB'
#!/usr/bin/env bash
bin_dir="${MEDIA_TEST_BIN_DIR:?}"
package_log="${MEDIA_TEST_PACKAGE_LOG:?}"
case "${1:-}" in
  update)
    exit 0
    ;;
  install)
    pkg="${2:?}"
    printf '%s\n' "$pkg" >> "$package_log"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$bin_dir/$pkg"
    chmod +x "$bin_dir/$pkg"
    exit 0
    ;;
  *)
    exit 1
    ;;
esac
STUB
chmod +x "$BIN_DIR/id" "$BIN_DIR/brew"

: > "$PACKAGE_LOG"
TEST_OS=Darwin run_media
for pkg in mpv yt-dlp ffmpeg; do
  grep -Fxq "$pkg" "$PACKAGE_LOG"
done
if grep -Fxq 'mpv-mpris' "$PACKAGE_LOG"; then
  printf 'FAIL: Darwin must not install mpv-mpris\n' >&2
  exit 1
fi
printf 'PASS: non-Linux excludes mpv-mpris\n'
