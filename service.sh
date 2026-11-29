#!/system/bin/sh
# 开机启动守护进程

MODDIR="${0%/*}"
[ -d "$MODDIR" ] || MODDIR=/data/adb/modules/app_data_guard
export MODDIR
export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

LOG_DIR=/data/adb/app_data_guard/logs
mkdir -p "$LOG_DIR" 2>/dev/null
SLOG="$LOG_DIR/service.log"
svc_log() { printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$SLOG" 2>/dev/null; }

if [ -f "$MODDIR/disable" ]; then
  svc_log "module disabled, force restore"
  MODDIR="$MODDIR" sh -c '. "$MODDIR/scripts/common.sh"; recover_all force' >/dev/null 2>&1
  exit 0
fi
svc_log "service start (MODDIR=$MODDIR)"

# 等待系统启动完成
i=0
while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 3
  i=$((i + 1))
  [ "$i" -ge 200 ] && break
done
svc_log "boot_completed=$(getprop sys.boot_completed)"

PID_FILE=/data/adb/app_data_guard/state/daemon.pid

# 结束旧的守护进程
if [ -f "$PID_FILE" ]; then
  old=$(cat "$PID_FILE" 2>/dev/null)
  if [ -n "$old" ]; then kill "$old" 2>/dev/null; fi
  rm -f "$PID_FILE"
fi

# 上次异常退出/重启遗留的备份先还原
svc_log "recover: $(sh "$MODDIR/scripts/api.sh" recover_boot 2>&1 | tail -n 1)"

# 以最低优先级启动守护进程，降低功耗影响
svc_log "starting daemon"
if command -v ionice >/dev/null 2>&1; then
  nohup ionice -c 3 nice -n 19 sh "$MODDIR/scripts/daemon.sh" >/dev/null 2>&1 &
else
  nohup nice -n 19 sh "$MODDIR/scripts/daemon.sh" >/dev/null 2>&1 &
fi

sleep 2
pid=$(cat "$PID_FILE" 2>/dev/null)
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
  svc_log "daemon started (pid=$pid)"
else
  svc_log "daemon failed to start"
fi
