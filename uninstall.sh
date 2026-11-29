#!/system/bin/sh
# 卸载时先停守护进程并还原全部备份，避免数据留在备份区

MODDIR="${MODDIR:-${0%/*}}"
[ -d "$MODDIR" ] || MODDIR=/data/adb/modules/app_data_guard
DATA_DIR=/data/adb/app_data_guard

if [ -f "$DATA_DIR/state/daemon.pid" ]; then
  kill "$(cat "$DATA_DIR/state/daemon.pid" 2>/dev/null)" 2>/dev/null
fi
sleep 1

if [ -f "$MODDIR/scripts/common.sh" ]; then
  MODDIR="$MODDIR" sh -c '. "$MODDIR/scripts/common.sh"; recover_all force' >/dev/null 2>&1
fi

# 仍有未还原的备份时保留数据目录，避免误删
if [ -z "$(ls -A "$DATA_DIR/backup" 2>/dev/null)" ]; then
  rm -rf "$DATA_DIR"
fi
