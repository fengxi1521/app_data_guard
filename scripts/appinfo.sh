#!/system/bin/sh
# 生成应用名与图标缓存（app_process + 反射，无需额外依赖）

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
case "$MODDIR" in
  *"/scripts") MODDIR="${MODDIR%/scripts}" ;;
  "scripts") MODDIR="." ;;
esac
[ -d "$MODDIR" ] || MODDIR=/data/adb/modules/app_data_guard
. "$MODDIR/scripts/common.sh"

ensure_config

MODE="${1:-all}"
case "$MODE" in labels|icons|all) ;; *) MODE=all ;; esac

DEX="$MODDIR/bin/appinfo.dex"
OUT="$CACHE_DIR/.labels.$$.tmp"
ERR="$LOG_DIR/appinfo.log"

if [ ! -f "$DEX" ]; then
  mkdir -p "$LOG_DIR" 2>/dev/null
  printf '%s dex missing: %s\n' "$(date '+%m-%d %H:%M:%S')" "$DEX" >> "$ERR" 2>/dev/null
  exit 1
fi

mkdir -p "$LOG_DIR" "$ICON_DIR" 2>/dev/null
if [ "$(wc -c < "$ERR" 2>/dev/null || echo 0)" -gt 102400 ]; then
  mv -f "$ERR" "$ERR.1" 2>/dev/null
fi

# 图标缓存 7 天过期后整体重建，否则只补缺失的图标
if [ "$MODE" != "labels" ]; then
  stamp=$(cat "$ICONS_STAMP" 2>/dev/null || echo 0)
  now=$(date +%s)
  if [ "$stamp" -gt 0 ] && [ $((now - stamp)) -lt 604800 ]; then
    :
  else
    rm -rf "$ICON_DIR"/* 2>/dev/null
  fi
fi

icon_count() {
  local n
  n=$(ls -1 "$ICON_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
  [ -n "$n" ] || n=0
  echo "$n"
}

before=0
[ "$MODE" = "icons" ] && before=$(icon_count)
LAST_RC=1
LAST_GOT=0

run_variant() {
  local name="$1"; shift
  : > "$OUT"
  printf '%s try %s\n' "$(date '+%m-%d %H:%M:%S')" "$name" >> "$ERR"
  if command -v timeout >/dev/null 2>&1; then
    CLASSPATH="$DEX" timeout 120 "$@" >> "$OUT" 2>> "$ERR"
  else
    CLASSPATH="$DEX" "$@" >> "$OUT" 2>> "$ERR"
  fi
  local rc=$? got
  if [ "$MODE" = "icons" ]; then
    got=$(( $(icon_count) - before ))
  else
    got=$(wc -l < "$OUT" 2>/dev/null | tr -d ' ')
    [ -n "$got" ] || got=0
  fi
  printf '%s %s rc=%s got=%s\n' "$(date '+%m-%d %H:%M:%S')" "$name" "$rc" "$got" >> "$ERR"
  LAST_RC=$rc
  LAST_GOT=$got
  [ "$got" -gt 0 ]
}

: > "$OUT"
printf '%s start mode=%s sdk=%s\n' "$(date '+%m-%d %H:%M:%S')" "$MODE" "$(getprop ro.build.version.sdk)" >> "$ERR"

ok=0
if run_variant app_process-D /system/bin/app_process -Djava.class.path="$DEX" /system/bin AppInfoDumper "$MODE" "$ICON_DIR"; then
  ok=1
fi
if [ "$ok" = 0 ] && command -v dalvikvm >/dev/null 2>&1; then
  if run_variant dalvikvm dalvikvm -cp "$DEX" AppInfoDumper "$MODE" "$ICON_DIR"; then
    ok=1
  fi
fi
if [ "$ok" = 0 ] && [ -x /system/bin/app_process ]; then
  if run_variant app_process-nice /system/bin/app_process /system/bin --nice-name=adg_info AppInfoDumper "$MODE" "$ICON_DIR"; then
    ok=1
  fi
fi
if [ "$ok" = 0 ] && [ -x /system/bin/app_process ]; then
  if run_variant app_process-noimage /system/bin/app_process -Xnoimage-dex2oat -Djava.class.path="$DEX" /system/bin AppInfoDumper "$MODE" "$ICON_DIR"; then
    ok=1
  fi
fi
rc=$LAST_RC
got=$LAST_GOT
if [ "$MODE" = "icons" ]; then
  got=$(icon_count)
else
  got=$(wc -l < "$OUT" 2>/dev/null | tr -d ' ')
  [ -n "$got" ] || got=0
fi

printf '%s done mode=%s rc=%s got=%s\n' "$(date '+%m-%d %H:%M:%S')" "$MODE" "$rc" "$got" >> "$ERR"

if [ "$MODE" != "icons" ]; then
  if [ -s "$OUT" ]; then
    mv -f "$OUT" "$CACHE_DIR/labels.tsv"
    date +%s > "$CACHE_DIR/labels.stamp"
  else
    rm -f "$OUT"
  fi
else
  rm -f "$OUT"
fi

if [ "$MODE" != "labels" ]; then
  count=$(ls -1 "$ICON_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
  # 只有成功生成过图标才写时间戳，否则下次继续重试
  if [ "$count" -gt 0 ]; then
    date +%s > "$ICONS_STAMP"
  fi
fi
