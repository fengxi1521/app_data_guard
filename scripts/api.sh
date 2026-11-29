#!/system/bin/sh
# WebUI 调用的命令行接口（v1.1.0）

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
. "$MODDIR/scripts/common.sh"

export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

ensure_config

cmd="$1"
[ $# -gt 0 ] && shift

case "$cmd" in
  list)
    active=$(get_session_trigger)
    mode=$(get_mode)
    pm_user_apps > "$CACHE_DIR/pkglist.tmp"
    if [ ! -s "$CACHE_DIR/pkglist.tmp" ]; then
      echo "ERR:读取应用列表失败（pm 返回为空）"
      exit 0
    fi
    if [ -s "$CACHE_DIR/labels.tsv" ]; then
      awk -F'\t' 'NR==FNR { l[$1]=$2; next } { p=$1; if (p in l) print p "\t" l[p]; else print p "\t" p }' \
        "$CACHE_DIR/labels.tsv" "$CACHE_DIR/pkglist.tmp" > "$CACHE_DIR/joined.tmp" 2>/dev/null
    else
      awk '{ print $0 "\t" $0 }' "$CACHE_DIR/pkglist.tmp" > "$CACHE_DIR/joined.tmp" 2>/dev/null
    fi
    while IFS='	' read -r p label; do
      [ -n "$p" ] || continue
      [ -n "$label" ] || label="$p"
      trg=0; is_trigger "$p" && trg=1
      tgt=0
      if [ "$mode" = "list" ] && [ -f "$TARGETS_FILE" ]; then
        grep -Fxq "$p" "$TARGETS_FILE" 2>/dev/null && tgt=1
      fi
      act=0; [ "$p" = "$active" ] && act=1
      printf '%s\t%s\t%s\t%s\t%s\n' "$p" "$label" "$trg" "$tgt" "$act"
    done < "$CACHE_DIR/joined.tmp"
    ;;

  settrigger)
    pkg="$1"; on="$2"
    is_valid_pkg "$pkg" || { echo "ERR bad package"; exit 1; }
    if [ "$on" = "1" ]; then
      grep -Fxq "$pkg" "$TRIGGER_FILE" 2>/dev/null || printf '%s\n' "$pkg" >> "$TRIGGER_FILE"
    else
      grep -Fvx "$pkg" "$TRIGGER_FILE" > "$TRIGGER_FILE.tmp" 2>/dev/null
      mv -f "$TRIGGER_FILE.tmp" "$TRIGGER_FILE" 2>/dev/null
    fi
    rm -f "$EXCLUDES_CACHE" "$EXCLUDES_STAMP" 2>/dev/null
    if session_active; then session_end; fi
    echo "OK"
    ;;

  settarget)
    pkg="$1"; on="$2"
    is_valid_pkg "$pkg" || { echo "ERR bad package"; exit 1; }
    if [ "$on" = "1" ]; then
      grep -Fxq "$pkg" "$TARGETS_FILE" 2>/dev/null || printf '%s\n' "$pkg" >> "$TARGETS_FILE"
    else
      grep -Fvx "$pkg" "$TARGETS_FILE" > "$TARGETS_FILE.tmp" 2>/dev/null
      mv -f "$TARGETS_FILE.tmp" "$TARGETS_FILE" 2>/dev/null
    fi
    echo "OK"
    ;;

  settargets)
    what="$1"
    case "$what" in
      all)
        pm_user_apps | while IFS= read -r p; do
          is_trigger "$p" || printf '%s\n' "$p"
        done | sort -u > "$TARGETS_FILE"
        ;;
      none)
        : > "$TARGETS_FILE"
        ;;
      *) echo "ERR bad arg"; exit 1 ;;
    esac
    echo "OK"
    ;;

  setmode)
    m="$1"
    case "$m" in global|list) ;; *) echo "ERR bad mode"; exit 1 ;; esac
    printf '%s\n' "$m" > "$MODE_FILE"
    if session_active; then session_end; fi
    echo "OK"
    ;;

  restoreall|recover_boot)
    session_end
    recover_all
    echo "OK"
    ;;

  status)
    pid=$(cat "$PID_FILE" 2>/dev/null)
    alive=0
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
    st=$(get_session_trigger)
    if [ -n "$st" ]; then
      phase=session
    elif [ "$(count_lines "$TRIGGER_FILE")" -eq 0 ]; then
      phase=notrigger
    else
      phase=idle
    fi
    echo "daemon=$alive"
    echo "pid=$pid"
    echo "foreground=$(cat "$FG_FILE" 2>/dev/null)"
    echo "session_trigger=$st"
    echo "moved=$(count_lines "$MOVED_FILE")"
    echo "failed=$(count_lines "$FAILED_FILE")"
    echo "phase=$phase"
    echo "mode=$(get_mode)"
    echo "triggers=$(count_lines "$TRIGGER_FILE")"
    echo "targets=$(count_lines "$TARGETS_CACHE")"
    ;;

  excludes)
    build_excludes
    cat "$EXCLUDES_CACHE" 2>/dev/null
    ;;

  icon)
    n=0
    for p in "$@"; do
      n=$((n + 1))
      [ "$n" -le 6 ] || break
      is_valid_pkg "$p" || continue
      f="$ICON_DIR/$p.png"
      [ -s "$f" ] || continue
      b64=$(base64 "$f" 2>/dev/null | tr -d '\n\r')
      [ -n "$b64" ] || continue
      printf '%s\t%s\n' "$p" "$b64"
    done
    ;;

  refresh)
    if [ -f "$MODDIR/bin/appinfo.dex" ]; then
      sh "$MODDIR/scripts/appinfo.sh" labels >/dev/null 2>&1
      sh "$MODDIR/scripts/appinfo.sh" icons >/dev/null 2>&1
    fi
    echo "OK"
    ;;

  diag)
    echo "module_dir=$MODDIR"
    echo "uid=$(id -u 2>/dev/null)"
    echo "pm_path=$(command -v pm 2>/dev/null || echo missing)"
    echo "cmd_path=$(command -v cmd 2>/dev/null || echo missing)"
    echo "pm_user_apps=$(pm_user_apps | wc -l | tr -d ' ')"
    echo "storage_base=$(sd_base)"
    echo "data_dir_exists=$([ -d "$(sd_base)/Android/data" ] && echo yes || echo no)"
    echo "mode=$(get_mode)"
    echo "triggers=$(count_lines "$TRIGGER_FILE")"
    echo "targets_file=$(count_lines "$TARGETS_FILE")"
    echo "excludes=$(count_lines "$EXCLUDES_CACHE")"
    echo "session=$(get_session_trigger)"
    echo "moved=$(count_lines "$MOVED_FILE")"
    echo "failed=$(count_lines "$FAILED_FILE")"
    echo "backup_dirs=$(ls -1 "$BACKUP_DIR" 2>/dev/null | wc -l | tr -d ' ')"
    echo "icons=$(ls -1 "$ICON_DIR" 2>/dev/null | wc -l | tr -d ' ')"
    echo "dex=$([ -f "$MODDIR/bin/appinfo.dex" ] && echo yes || echo no)"
    echo "screen_off=$(is_screen_off && echo yes || echo no)"
    pid=$(cat "$PID_FILE" 2>/dev/null)
    alive=0
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
    echo "daemon_pid=$pid alive=$alive"
    echo "--- daemon.log"
    tail -n 15 "$LOG_FILE" 2>/dev/null
    echo "--- service.log"
    tail -n 20 "$LOG_DIR/service.log" 2>/dev/null
    ;;

  log)
    tail -n 80 "$LOG_FILE" 2>/dev/null
    ;;

  *)
    echo "usage: api.sh {list|settrigger|settarget|settargets|setmode|restoreall|status|excludes|icon|refresh|diag|log}"
    ;;
esac
