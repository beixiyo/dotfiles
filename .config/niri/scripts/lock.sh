#!/usr/bin/env sh
# Linux 桌面锁屏入口：通过 Noctalia 锁定会话
#
# 用法：
#   lock.sh          请求锁屏后立即返回
#   lock.sh --wait   等待会话真正锁定，供 before-sleep 使用
#
# 所有入口先检查 LockedHint，避免重复请求

session_is_locked() {
  [ "$(loginctl show-session auto -p LockedHint --value 2>/dev/null)" = yes ]
}

request_noctalia_lock() {
  # 服务可能仍处于登录启动阶段，先确保 unit 已启动，再短暂等待 IPC 就绪
  systemctl --user start noctalia.service >/dev/null 2>&1 || return 1

  n=0
  while [ "$n" -lt 20 ]; do
    noctalia msg session lock >/dev/null 2>&1 && return 0
    n=$((n + 1))
    sleep 0.1
  done

  return 1
}

wait_until_locked() {
  # logind 的 InhibitDelayMaxSec 通常只有 5 秒，不能无限阻塞
  n=0
  while [ "$n" -lt "$1" ]; do
    session_is_locked && return 0
    n=$((n + 1))
    sleep 0.1
  done

  return 1
}

if ! session_is_locked; then
  request_noctalia_lock || exit 1
fi

# 普通请求立即返回，只有 --wait 检查实际锁定状态
[ "${1:-}" = "--wait" ] || exit 0

wait_until_locked 30
