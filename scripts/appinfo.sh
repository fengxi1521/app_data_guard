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

run_dumper() {
  local bin="$1"
  if command -v timeout >/dev/null 2>&1; then
    CLASSPATH="$DEX" timeout 120 "$bin" -Djava.class.path="$DEX" /system/bin AppInfoDumper "$MODE" "$ICON_DIR" \
      > "$OUT" 2>> "$ERR"
  else
    CLASSPATH="$DEX" "$bin" -Djava.class.path="$DEX" /system/bin AppInfoDumper "$MODE" "$ICON_DIR" \
      > "$OUT" 2>> "$ERR"
  fi
}

: > "$OUT"
printf '%s start mode=%s\n' "$(date '+%m-%d %H:%M:%S')" "$MODE" >> "$ERR"

run_dumper /system/bin/app_process
rc=$?

got=0
if [ "$MODE" = "icons" ]; then
  got=$(ls -1 "$ICON_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
else
  got=$(wc -l < "$OUT" 2>/dev/null | tr -d ' ')
fi

# app_process 不可用或没有任何输出时，尝试 dalvikvm
if [ "$rc" != "0" ] || [ "$got" = "0" ]; then
  if command -v dalvikvm >/dev/null 2>&1; then
    printf '%s fallback dalvikvm\n' "$(date '+%m-%d %H:%M:%S')" >> "$ERR"
    if command -v timeout >/dev/null 2>&1; then
      CLASSPATH="$DEX" timeout 120 dalvikvm -cp "$DEX" AppInfoDumper "$MODE" "$ICON_DIR" \
        >> "$OUT" 2>> "$ERR"
    else
      CLASSPATH="$DEX" dalvikvm -cp "$DEX" AppInfoDumper "$MODE" "$ICON_DIR" \
        >> "$OUT" 2>> "$ERR"
    fi
    rc=$?
    if [ "$MODE" = "icons" ]; then
      got=$(ls -1 "$ICON_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
    else
      got=$(wc -l < "$OUT" 2>/dev/null | tr -d ' ')
    fi
  fi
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
