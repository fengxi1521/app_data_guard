#!/system/bin/sh
# WebUI 调用的命令行接口

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
. "$MODDIR/scripts/common.sh"

export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

ensure_dirs

cmd="$1"
[ $# -gt 0 ] && shift

case "$cmd" in
  list)
    active=$(cat "$ACTIVE_FILE" 2>/dev/null)
    /system/bin/pm list packages -3 2>/dev/null | sed 's/^package://' | sort > "$CACHE_DIR/pkglist.tmp"
    if [ ! -s "$CACHE_DIR/pkglist.tmp" ]; then
      /system/bin/cmd package list packages -3 2>/dev/null | sed 's/^package://' | sort > "$CACHE_DIR/pkglist.tmp"
    fi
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
      w=0; is_watched "$p" && w=1
      a=0; [ "$p" = "$active" ] && a=1
      printf '%s\t%s\t%s\t%s\n' "$p" "$label" "$w" "$a"
    done < "$CACHE_DIR/joined.tmp"
    ;;

  set)
    pkg="$1"; on="$2"
    case "$pkg" in ''|*[!A-Za-z0-9._]*) echo "ERR bad package"; exit 1 ;; esac
    if [ "$on" = "1" ]; then
      grep -Fxq "$pkg" "$WATCH_FILE" 2>/dev/null || printf '%s\n' "$pkg" >> "$WATCH_FILE"
      echo "OK"
    else
      grep -Fvx "$pkg" "$WATCH_FILE" > "$WATCH_FILE.tmp" 2>/dev/null
      mv -f "$WATCH_FILE.tmp" "$WATCH_FILE" 2>/dev/null
      if [ "$(cat "$ACTIVE_FILE" 2>/dev/null)" = "$pkg" ]; then
        restore_app "$pkg"
      fi
      echo "OK"
    fi
    ;;

  restore)
    pkg="$1"
    case "$pkg" in ''|*[!A-Za-z0-9._]*) echo "ERR bad package"; exit 1 ;; esac
    restore_app "$pkg"
    echo "OK"
    ;;

  refresh)
    now=$(date +%s)
    stamp=$(cat "$CACHE_DIR/labels.stamp" 2>/dev/null || echo 0)
    if [ ! -s "$CACHE_DIR/labels.tsv" ] || [ $((now - stamp)) -gt 86400 ]; then
      sh "$MODDIR/scripts/labels.sh" >/dev/null 2>&1
    fi
    echo "OK"
    ;;

  diag)
    echo "module_dir=$MODDIR"
    echo "uid=$(id -u 2>/dev/null)"
    echo "pm_path=$(command -v pm 2>/dev/null || echo missing)"
    echo "cmd_path=$(command -v cmd 2>/dev/null || echo missing)"
    echo "pm_user_apps=$(/system/bin/pm list packages -3 2>/dev/null | wc -l | tr -d ' ')"
    echo "cmd_user_apps=$(/system/bin/cmd package list packages -3 2>/dev/null | wc -l | tr -d ' ')"
    echo "storage_base=$(sd_base)"
    echo "data_dir_exists=$([ -d "$(sd_base)/Android/data" ] && echo yes || echo no)"
    echo "watch_count=$(grep -c . "$WATCH_FILE" 2>/dev/null || echo 0)"
    pid=$(cat "$PID_FILE" 2>/dev/null)
    alive=0
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
    echo "daemon_pid=$pid alive=$alive"
    echo "--- daemon.log"
    tail -n 15 "$LOG_FILE" 2>/dev/null
    echo "--- service.log"
    tail -n 20 "$LOG_DIR/service.log" 2>/dev/null
    ;;

  restoreall|recover_boot)
    recover_all
    echo "OK"
    ;;

  status)
    pid=$(cat "$PID_FILE" 2>/dev/null)
    alive=0
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
    n=0
    [ -f "$WATCH_FILE" ] && n=$(grep -c . "$WATCH_FILE" 2>/dev/null)
    echo "daemon=$alive"
    echo "pid=$pid"
    echo "foreground=$(cat "$FG_FILE" 2>/dev/null)"
    echo "active=$(cat "$ACTIVE_FILE" 2>/dev/null)"
    echo "watched=$n"
    ;;

  log)
    tail -n 80 "$LOG_FILE" 2>/dev/null
    ;;

  *)
    echo "usage: api.sh {list|set <pkg> <0|1>|restore <pkg>|restoreall|status|log}"
    ;;
esac
