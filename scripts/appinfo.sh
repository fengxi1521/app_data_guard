#!/system/bin/sh
# 生成应用名与图标缓存（app_process + 反射，无需额外依赖）

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
. "$MODDIR/scripts/common.sh"

ensure_config

MODE="${1:-all}"
case "$MODE" in labels|icons|all) ;; *) MODE=all ;; esac

DEX="$MODDIR/bin/appinfo.dex"
OUT="$CACHE_DIR/.labels.$$.tmp"
ERR="$CACHE_DIR/appinfo.err"

[ -f "$DEX" ] || exit 1

# 图标缓存 7 天过期后整体重建，否则只补缺失的图标
if [ "$MODE" != "labels" ]; then
  stamp=$(cat "$CACHE_DIR/icons.stamp" 2>/dev/null || echo 0)
  now=$(date +%s)
  if [ "$stamp" -gt 0 ] && [ $((now - stamp)) -lt 604800 ]; then
    :
  else
    rm -rf "$ICON_DIR"/* 2>/dev/null
  fi
fi

if command -v timeout >/dev/null 2>&1; then
  timeout 90 /system/bin/app_process -Djava.class.path="$DEX" /system/bin AppInfoDumper "$MODE" "$ICON_DIR" > "$OUT" 2> "$ERR"
else
  /system/bin/app_process -Djava.class.path="$DEX" /system/bin AppInfoDumper "$MODE" "$ICON_DIR" > "$OUT" 2> "$ERR"
fi

if [ "$MODE" != "icons" ] && [ -s "$OUT" ]; then
  mv -f "$OUT" "$CACHE_DIR/labels.tsv"
  date +%s > "$CACHE_DIR/labels.stamp"
else
  rm -f "$OUT"
fi

if [ "$MODE" != "labels" ]; then
  date +%s > "$CACHE_DIR/icons.stamp"
fi
