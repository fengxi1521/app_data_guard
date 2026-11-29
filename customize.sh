#!/system/bin/sh
# 安装配置脚本（Magisk / KernelSU / APatch 通用）

MODPATH="${MODPATH:-${0%/*}}"
[ -d "$MODPATH" ] || MODPATH=/data/adb/modules/app_data_guard

command -v ui_print >/dev/null 2>&1 || ui_print() { echo "$1"; }

ui_print "- 正在安装 应用数据隔离"

mkdir -p /data/adb/app_data_guard/config \
         /data/adb/app_data_guard/state \
         /data/adb/app_data_guard/backup \
         /data/adb/app_data_guard/cache \
         /data/adb/app_data_guard/logs
chmod 700 /data/adb/app_data_guard 2>/dev/null
rm -f /data/adb/app_data_guard/cache/excludes.txt 2>/dev/null

if [ -f "$MODPATH/service.sh" ]; then chmod 0755 "$MODPATH/service.sh"; fi
if [ -f "$MODPATH/uninstall.sh" ]; then chmod 0755 "$MODPATH/uninstall.sh"; fi
if [ -d "$MODPATH/scripts" ]; then chmod 0755 "$MODPATH"/scripts/*.sh 2>/dev/null; fi
if [ -f "$MODPATH/bin/appinfo.dex" ]; then chmod 0644 "$MODPATH/bin/appinfo.dex"; fi

ui_print "- 安装完成，重启后在模块页面打开 WebUI 选择应用"

# 安装阶段先在后台生成应用名/图标缓存，打开 WebUI 时无需等待
if [ -f "$MODPATH/bin/appinfo.dex" ]; then
  if command -v nohup >/dev/null 2>&1; then
    nohup sh "$MODPATH/scripts/appinfo.sh" all >/dev/null 2>&1 &
  else
    ( sh "$MODPATH/scripts/appinfo.sh" all >/dev/null 2>&1 ) &
  fi
fi
