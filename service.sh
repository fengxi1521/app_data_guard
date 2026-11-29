#!/system/bin/sh
# 开机启动守护进程

MODDIR="${0%/*}"
[ -d "$MODDIR" ] || MODDIR=/data/adb/modules/app_data_guard
export MODDIR
[ -f "$MODDIR/disable" ] && exit 0

export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

# 等待系统启动完成
i=0
while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 3
  i=$((i + 1))
  [ "$i" -ge 200 ] && break
done

PID_FILE=/data/adb/app_data_guard/state/daemon.pid

# 结束旧的守护进程
if [ -f "$PID_FILE" ]; then
  old=$(cat "$PID_FILE" 2>/dev/null)
  [ -n "$old" ] && kill "$old" 2>/dev/null
  rm -f "$PID_FILE"
fi

# 上次异常退出/重启遗留的备份先还原
sh "$MODDIR/scripts/api.sh" recover_boot >/dev/null 2>&1

# 以最低优先级启动守护进程，降低功耗影响
if command -v ionice >/dev/null 2>&1; then
  nohup ionice -c 3 nice -n 19 sh "$MODDIR/scripts/daemon.sh" >/dev/null 2>&1 &
else
  nohup nice -n 19 sh "$MODDIR/scripts/daemon.sh" >/dev/null 2>&1 &
fi
