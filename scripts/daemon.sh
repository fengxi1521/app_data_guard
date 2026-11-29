#!/system/bin/sh
# 前台应用监测守护进程（v1.1.0）

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
. "$MODDIR/scripts/common.sh"

export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

ensure_config
printf '%s\n' "$$" > "$PID_FILE"
log_msg "守护进程启动 (pid=$$)"

# 开机/重启后处理遗留的备份
recover_all
rm -f "$FG_FILE" 2>/dev/null

while true; do
  # 模块被禁用时先还原数据再退出
  if [ -f "$MODDIR/disable" ]; then
    session_end
    recover_all
    rm -f "$PID_FILE" 2>/dev/null
    log_msg "模块已禁用，退出"
    exit 0
  fi

  ensure_config
  triggers=$(count_lines "$TRIGGER_FILE")

  # 没有触发应用时不执行 dumpsys，几乎零功耗
  if [ "$triggers" -eq 0 ]; then
    if session_active; then session_end; fi
    rm -f "$FG_FILE" 2>/dev/null
    sleep "$POLL_NOTRIGGER"
    continue
  fi

  # 息屏时暂停检测但保持会话，避免退出触发应用后立刻还原
  if is_screen_off; then
    sleep "$POLL_OFF"
    continue
  fi

  fg=$(get_foreground)
  if [ -z "$fg" ]; then
    sleep "$POLL_OFF"
    continue
  fi

  # 权限弹窗、分享面板、系统 UI 不视为切换
  if is_transient "$fg"; then
    sleep "$POLL_SESSION"
    continue
  fi

  printf '%s\n' "$fg" > "$FG_FILE"
  st=$(get_session_trigger)

  if is_trigger "$fg"; then
    # 进入触发应用，或从一个触发应用切到另一个
    if [ "$st" != "$fg" ]; then
      if [ -n "$st" ]; then session_end; fi
      session_begin "$fg"
    fi
    scan_clean
    retry_failed
    sleep "$POLL_SESSION"
  else
    # 离开触发应用立即还原
    if [ -n "$st" ]; then
      session_end
      log_msg "离开触发应用: $fg"
    fi
    sleep "$POLL_IDLE"
  fi
done
