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

icon_count() {
  local n
  n=$(ls -1 "$ICON_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
  [ -n "$n" ] || n=0
  echo "$n"
}

LAST_RC=1
LAST_GOT=0
LAST_OUT=""
BASE_ICONS=0

# $1=方案名 $2=labels|icons $3=超时秒数 $4...=命令
run_variant() {
  local name="$1" phase="$2" tmo="$3"
  shift 3
  local out="$CACHE_DIR/.$phase.$$.tmp" got rc
  : > "$out"
  printf '%s try %s (%s)\n' "$(date '+%m-%d %H:%M:%S')" "$name" "$phase" >> "$ERR"
  if command -v timeout >/dev/null 2>&1; then
    CLASSPATH="$DEX" timeout "$tmo" "$@" >> "$out" 2>> "$ERR"
  else
    CLASSPATH="$DEX" "$@" >> "$out" 2>> "$ERR"
  fi
  rc=$?
  if [ "$phase" = "icons" ]; then
    got=$(( $(icon_count) - BASE_ICONS ))
  else
    got=$(wc -l < "$out" 2>/dev/null | tr -d ' ')
    [ -n "$got" ] || got=0
  fi
  [ "$got" -lt 0 ] && got=0
  printf '%s %s %s rc=%s got=%s\n' "$(date '+%m-%d %H:%M:%S')" "$name" "$phase" "$rc" "$got" >> "$ERR"
  LAST_RC=$rc
  LAST_GOT=$got
  LAST_OUT=$out
  [ "$got" -gt 0 ]
}

# 依次尝试多种调用方式，任意一种成功即停止
try_variants() {
  local phase="$1" tmo="$2" ok=0
  if run_variant app_process-D "$phase" "$tmo" /system/bin/app_process -Djava.class.path="$DEX" /system/bin AppInfoDumper "$phase" "$ICON_DIR"; then
    ok=1
  fi
  if [ "$ok" = 0 ] && command -v dalvikvm >/dev/null 2>&1; then
    if run_variant dalvikvm "$phase" "$tmo" dalvikvm -cp "$DEX" AppInfoDumper "$phase" "$ICON_DIR"; then
      ok=1
    fi
  fi
  if [ "$ok" = 0 ] && [ -x /system/bin/app_process ]; then
    if run_variant app_process-nice "$phase" "$tmo" /system/bin/app_process /system/bin --nice-name=adg_info AppInfoDumper "$phase" "$ICON_DIR"; then
      ok=1
    fi
  fi
  if [ "$ok" = 0 ] && [ -x /system/bin/app_process ]; then
    if run_variant app_process-noimage "$phase" "$tmo" /system/bin/app_process -Xnoimage-dex2oat -Djava.class.path="$DEX" /system/bin AppInfoDumper "$phase" "$ICON_DIR"; then
      ok=1
    fi
  fi
  return $((1 - ok))
}

phase_labels() {
  BASE_ICONS=0
  : > "$CACHE_DIR/.labels.$$.tmp"
  printf '%s start labels\n' "$(date '+%m-%d %H:%M:%S')" >> "$ERR"
  if try_variants labels 90; then
    if [ -s "$LAST_OUT" ]; then
      mv -f "$LAST_OUT" "$CACHE_DIR/labels.tsv"
      date +%s > "$CACHE_DIR/labels.stamp"
      printf '1\n' > "$CACHE_DIR/labels.xpcol"
      got=$(wc -l < "$CACHE_DIR/labels.tsv" | tr -d ' ')
      total=$(pm_user_apps 2>/dev/null | wc -l | tr -d ' ')
      [ -n "$total" ] || total=0
      # 只有全部（或几乎全部）应用都有名字时才标记完成，否则稍后继续补
      if [ "$total" -le 0 ] || [ "$got" -ge "$total" ]; then
        printf '2\n' > "$CACHE_DIR/labels.ver"
      fi
      printf '%s labels saved=%s total=%s\n' "$(date '+%m-%d %H:%M:%S')" "$got" "$total" >> "$ERR"
    fi
  else
    rm -f "$CACHE_DIR/.labels.$$.tmp"
    printf '%s labels failed rc=%s\n' "$(date '+%m-%d %H:%M:%S')" "$LAST_RC" >> "$ERR"
  fi
}

phase_icons() {
  # 图标缓存 7 天过期后整体重建，否则只补缺失的图标
  local stamp now
  stamp=$(cat "$ICONS_STAMP" 2>/dev/null || echo 0)
  now=$(date +%s)
  if [ "$stamp" -gt 0 ] && [ $((now - stamp)) -lt 604800 ]; then
    :
  else
    rm -rf "$ICON_DIR"/* 2>/dev/null
  fi

  BASE_ICONS=$(icon_count)
  printf '%s start icons\n' "$(date '+%m-%d %H:%M:%S')" >> "$ERR"
  try_variants icons 240
  rm -f "$LAST_OUT" 2>/dev/null
  LAST_OUT=""
  printf '%s done icons total=%s\n' "$(date '+%m-%d %H:%M:%S')" "$(icon_count)" >> "$ERR"

  if [ "$(icon_count)" -gt 0 ]; then
    date +%s > "$ICONS_STAMP"
    sync_web_icons
  fi
}

printf '%s start mode=%s sdk=%s\n' "$(date '+%m-%d %H:%M:%S')" "$MODE" "$(getprop ro.build.version.sdk)" >> "$ERR"

case "$MODE" in
  labels) phase_labels ;;
  icons)  phase_icons ;;
  all)
    phase_labels
    phase_icons
    ;;
esac
