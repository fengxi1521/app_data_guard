#!/system/bin/sh
# 守护进程：触发模式 / 全局模式

MODDIR="${MODDIR:-${0%/*}}"
case "$MODDIR" in
  *"/scripts") MODDIR="${MODDIR%/scripts}" ;;
  "scripts") MODDIR="." ;;
esac
[ -d "$MODDIR" ] || MODDIR=/data/adb/modules/app_data_guard
export MODDIR
export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

. "$MODDIR/scripts/common.sh"

mkdir -p "$STATE_DIR"
echo $$ > "$PID_FILE"

log_msg "守护进程启动 pid=$$"

# 开机恢复：触发会话还原；全局模式保持已清理状态
recover_all

# 图标缓存过期或缺失时在后台生成，避免打开页面时才等待
gen_icons_once() {
  local stamp now
  stamp=$(cat "$ICONS_STAMP" 2>/dev/null || echo 0)
  now=$(date +%s)
  if [ "$stamp" = "0" ] || [ $((now - stamp)) -gt 604800 ]; then
    if [ ! -f "$CACHE_DIR/.icons.running" ]; then
      : > "$CACHE_DIR/.icons.running"
      ( sh "$MODDIR/scripts/appinfo.sh" icons >/dev/null 2>&1; rm -f "$CACHE_DIR/.icons.running" ) &
    fi
  fi
}
gen_icons_once

last_reconcile=0
empty_global_logged=0

while true; do
  ensure_config

  if [ -f "$MODDIR/disable" ]; then
    log_msg "模块已禁用，强制还原"
    recover_all force
    exit 0
  fi

  mode=$(get_mode)

  if [ "$mode" = "global" ]; then
    if global_active; then
      # 离开触发模式时残留的会话保护
      :
    fi

    if [ "$(get_enabled)" = "1" ]; then
      if ! global_active; then
        global_begin
        rc=$?
        if [ "$rc" = "2" ]; then
          if [ "$empty_global_logged" = "0" ]; then
            log_msg "全局模式已开启，但名单为空"
            empty_global_logged=1
          fi
          sleep "$POLL_GLOBAL_OFF"
          continue
        fi
        empty_global_logged=0
        last_reconcile=$(date +%s)
      fi

      iv=$(get_interval)
      if [ "$iv" != "0" ] && ! is_screen_off; then
        now=$(date +%s)
        if [ $((now - last_reconcile)) -ge "$POLL_GLOBAL_RECONCILE" ]; then
          lock_acquire
          _global_reconcile_locked
          lock_release
          last_reconcile=$now
        fi
        if global_active; then
          scan_clean "$GLOBAL_TARGETS_CACHE" "$GLOBAL_FAILED" ""
          custom_apply
        fi
      fi
      if [ "$iv" = "0" ]; then sleep "$POLL_GLOBAL_OFF"; else sleep "$iv"; fi
    else
      if global_active; then global_end; fi
      sleep "$POLL_GLOBAL_OFF"
    fi
    continue
  fi

  # 触发模式
  if global_active; then global_end; fi

  if [ "$(count_lines "$TRIGGER_FILE")" = "0" ]; then
    if session_active; then session_end; fi
    rm -f "$FG_FILE" 2>/dev/null
    sleep "$POLL_NOTRIGGER"
    continue
  fi

  # 手动还原后暂停，避免触发应用仍在运行时立刻又被清理
  if [ -f "$STATE_DIR/pause" ]; then
    if [ -z "$(running_trigger)" ]; then
      rm -f "$STATE_DIR/pause" 2>/dev/null
      log_msg "触发应用已退出，解除清理暂停"
    fi
    sleep "$POLL_SESSION"
    continue
  fi

  # 触发模式：触发应用只要还在运行（前台或后台）就持续清理，完全退出后还原
  trig=$(running_trigger)
  if [ -z "$trig" ]; then
    if session_active; then session_end; fi
    rm -f "$FG_FILE" 2>/dev/null
    sleep "$POLL_SESSION"
    continue
  fi

  st=$(get_session_trigger)
  if [ "$st" != "$trig" ]; then
    if [ -n "$st" ]; then session_end; fi
    session_begin "$trig"
    printf '%s' "$trig" > "$FG_FILE"
    sleep "$POLL_SESSION"
    continue
  fi

  iv=$(get_interval)
  if is_screen_off; then
    sleep "$POLL_OFF"
  else
    if [ "$iv" != "0" ]; then
      retry_failed "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP"
      scan_clean "$TARGETS_CACHE" "$FAILED_FILE" "$trig"
      custom_apply
    fi
    if [ "$iv" = "0" ]; then sleep "$POLL_SESSION"; else sleep "$iv"; fi
  fi
done
