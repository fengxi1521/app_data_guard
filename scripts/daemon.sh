#!/system/bin/sh
# 前台应用监测守护进程

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
. "$MODDIR/scripts/common.sh"

export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

ensure_dirs
printf '%s\n' "$$" > "$PID_FILE"
log_msg "守护进程启动 (pid=$$)"

# 开机/重启后处理遗留的备份
recover_all
rm -f "$FG_FILE" 2>/dev/null

cur=""
pending=""
pcount=0
fail_pkg=""
fail_at=0

while true; do
  # 模块被禁用时先还原数据再退出
  if [ -f "$MODDIR/disable" ]; then
    active=$(cat "$ACTIVE_FILE" 2>/dev/null)
    if [ -n "$active" ]; then restore_app "$active"; fi
    exit 0
  fi

  # 没有监控目标时不执行 dumpsys，几乎零功耗
  if [ ! -s "$WATCH_FILE" ] && [ ! -s "$ACTIVE_FILE" ]; then
    cur=""; pending=""; pcount=0
    rm -f "$FG_FILE" 2>/dev/null
    sleep "$POLL_NOWATCH"
    continue
  fi

  fg=$(get_foreground)
  active=$(cat "$ACTIVE_FILE" 2>/dev/null)

  # 息屏或暂时读不到前台时暂停清理，降低功耗
  if [ -z "$fg" ]; then
    sleep "$POLL_EMPTY"
    continue
  fi

  # 系统弹窗等过渡界面不视为切换
  if is_transient "$fg"; then fg="$cur"; fi

  if [ "$fg" = "$cur" ]; then
    pending=""; pcount=0
  elif [ -n "$fg" ]; then
    if [ "$fg" = "$pending" ]; then
      pcount=$((pcount + 1))
    else
      pending="$fg"; pcount=1
    fi

    # 进入受监控应用立即处理；离开/切换需连续两次确认，
    # 避免权限弹窗、共享面板等造成反复备份与还原
    commit=0
    if is_watched "$fg" && [ "$fg" != "$cur" ]; then
      commit=1
    elif [ "$pcount" -ge 2 ]; then
      commit=1
    fi

    if [ "$commit" = "1" ]; then
      cur="$fg"
      pending=""; pcount=0
      printf '%s\n' "$cur" > "$FG_FILE"

      if [ -n "$active" ] && [ "$active" != "$cur" ]; then
        restore_app "$active"
        active=""
      fi
      if is_watched "$cur"; then
        if begin_app "$cur"; then active="$cur"; else active=""; fi
      fi
    fi
  fi

  # 受监控应用已在前台但隔离未生效（例如备份失败）时重试，60 秒退避
  if [ -z "$active" ] && is_watched "$cur"; then
    now=$(date +%s)
    if [ "$cur" != "$fail_pkg" ] || [ $((now - fail_at)) -ge 60 ]; then
      if begin_app "$cur"; then
        active="$cur"
        fail_pkg=""
      else
        fail_pkg="$cur"
        fail_at="$now"
      fi
    fi
  fi

  if [ -n "$active" ] && [ "$cur" = "$active" ]; then
    clean_app "$active"
    sleep "$POLL_ACTIVE"
  elif [ -z "$cur" ]; then
    sleep "$POLL_EMPTY"
  else
    sleep "$POLL_IDLE"
  fi
done
