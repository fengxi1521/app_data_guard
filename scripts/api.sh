#!/system/bin/sh
# WebUI / 守护进程调用的接口

MODDIR="${MODDIR:-${0%/*}}"
case "$MODDIR" in
  *"/scripts") MODDIR="${MODDIR%/scripts}" ;;
  "scripts") MODDIR="." ;;
esac
[ -d "$MODDIR" ] || MODDIR=/data/adb/modules/app_data_guard
export MODDIR
export PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/sbin:/system/bin:/system/xbin:$PATH

. "$MODDIR/scripts/common.sh"
ensure_config

err() { echo "ERR: $*"; exit 1; }

moved_file() {
  if global_active; then echo "$GLOBAL_MOVED"; else echo "$MOVED_FILE"; fi
}

failed_file() {
  if global_active; then echo "$GLOBAL_FAILED"; else echo "$FAILED_FILE"; fi
}

# 应用名/图标缓存缺失时后台生成，避免阻塞 WebUI
ensure_cache_async() {
  [ -f "$MODDIR/bin/appinfo.dex" ] || return 0
  [ -f "$CACHE_DIR/.refresh.running" ] && return 0
  local need=0 now last
  now=$(date +%s)
  if [ "$(cat "$CACHE_DIR/labels.ver" 2>/dev/null)" != "3" ] || [ ! -s "$CACHE_DIR/labels.tsv" ]; then
    last=$(cat "$CACHE_DIR/labels.retry" 2>/dev/null || echo 0)
    [ -n "$last" ] || last=0
    if [ $((now - last)) -gt 60 ]; then
      date +%s > "$CACHE_DIR/labels.retry" 2>/dev/null
      need=1
    fi
  fi
  if [ "$need" = 0 ] && [ -z "$(ls -A "$ICON_DIR" 2>/dev/null)" ]; then
    last=$(cat "$CACHE_DIR/icons.retry" 2>/dev/null || echo 0)
    [ -n "$last" ] || last=0
    if [ $((now - last)) -gt 120 ]; then
      date +%s > "$CACHE_DIR/icons.retry" 2>/dev/null
      need=1
    fi
  fi
  [ "$need" = 1 ] || return 0
  : > "$CACHE_DIR/.refresh.running"
  ( sh "$MODDIR/scripts/appinfo.sh" all >/dev/null 2>&1; rm -f "$CACHE_DIR/.refresh.running" ) &
}

cmd="$1"
[ -n "$cmd" ] || err "缺少命令"
shift 2>/dev/null

case "$cmd" in
  list)
    ensure_cache_async
    sync_web_icons
    labels="$CACHE_DIR/labels.tsv"
    pkgfile="$CACHE_DIR/.pkglist.$$"
    labfile="$CACHE_DIR/.pkglist.$$.lab"
    xpfile="$CACHE_DIR/.xp.$$"
    mgrfile="$CACHE_DIR/.mgr.$$"
    sysfile="$CACHE_DIR/.sys.$$"
    pm_all_apps > "$pkgfile"
    pm_system_apps > "$sysfile"

    if [ -s "$labels" ]; then
      awk -F'\t' 'NR==FNR { l[$1]=$2; x[$1]=$3; next } NF { p=$1; print p "\t" (p in l ? l[p] : p) "\t" (p in x ? x[p] : 0) }' \
        "$labels" "$pkgfile" > "$labfile"
    else
      awk 'NF { print $0 "\t" $0 "\t0" }' "$pkgfile" > "$labfile"
    fi

    # XP 模块：优先使用 dex 读到的 xposedmodule 标记
    : > "$xpfile"
    awk -F'\t' '$3 == "1" { print $1 }' "$labfile" >> "$xpfile"
    for db in /data/adb/lspd/config/modules_config.db /data/adb/lspd/config/modules.db; do
      [ -f "$db" ] || continue
      tr -c '[:print:]' '\n' < "$db" 2>/dev/null | grep -oE '[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+' >> "$xpfile"
    done
    awk -F'\t' 'tolower($1) ~ /(xposed|lsposed)/ || tolower($2) ~ /(xposed|lsposed)/ { print $1 }' "$labfile" >> "$xpfile"
    awk 'NF' "$xpfile" | sort -u > "$xpfile.sorted"
    mv -f "$xpfile.sorted" "$xpfile"

    # 应用管理器：Root 管理器、应用/文件管理器
    {
      awk -F'\t' 'tolower($1) ~ /(kernelsu|finasu|apatch|magisk|mmrl|manager|appmanager|mt2|bin\.mt|estrongs|icebox|shelter|scene|blackbox|packageinstaller)/ { print $1 }' "$labfile" 2>/dev/null
      awk -F'\t' 'tolower($2) ~ /(管理器|管理|安装器|应用管家|root|magisk|kernelsu|apatch|scene|冰箱|小黑屋|shelter|island)/ { print $1 }' "$labfile" 2>/dev/null
    } | sort -u > "$mgrfile"

    mfile=$(moved_file)
    awk -F'\t' -v tf="$TRIGGER_FILE" -v gf="$TARGETS_FILE" -v mf="$mfile" -v xf="$xpfile" -v ff="$mgrfile" -v sf="$sysfile" '
      function load(f, a,   l) {
        if (f == "") return
        while ((getline l < f) > 0) { sub(/\r$/, "", l); if (l != "") a[l] = 1 }
        close(f)
      }
      BEGIN { load(tf, T); load(gf, G); load(xf, X); load(ff, M); load(mf, A); load(sf, S) }
      NF {
        p = $1
        printf "%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\n", p, $2, (p in T), (p in G), (p in A), (p in X), (p in M), (p in S)
      }
    ' "$labfile"
    rm -f "$pkgfile" "$labfile" "$xpfile" "$mgrfile" "$sysfile"
    ;;

  status)
    pid=$(cat "$PID_FILE" 2>/dev/null)
    alive=0
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
    ga=0; global_active && ga=1
    phase=idle
    if [ "$(get_mode)" = "global" ]; then
      if [ "$(get_enabled)" = "1" ]; then
        [ "$ga" = "1" ] && phase=global || phase=starting
      else
        phase=off
      fi
    else
      session_active && phase=trigger
    fi
    mfile=$(moved_file)
    ffile=$(failed_file)
    printf 'daemon=%s\n' "$alive"
    printf 'pid=%s\n' "$pid"
    printf 'foreground=%s\n' "$(cat "$FG_FILE" 2>/dev/null)"
    printf 'mode=%s\n' "$(get_mode)"
    printf 'enabled=%s\n' "$(get_enabled)"
    printf 'global_active=%s\n' "$ga"
    printf 'session_trigger=%s\n' "$(get_session_trigger)"
    printf 'moved=%s\n' "$(count_lines "$mfile")"
    printf 'failed=%s\n' "$(count_lines "$ffile")"
    printf 'phase=%s\n' "$phase"
    printf 'triggers=%s\n' "$(count_lines "$TRIGGER_FILE")"
    printf 'targets=%s\n' "$(count_lines "$TARGETS_FILE")"
    printf 'restore=%s\n' "$(get_restore)"
    printf 'interval=%s\n' "$(get_interval)"
    printf 'pending=%s\n' "$(pending_count)"
    printf 'icon_stamp=%s\n' "$(cat "$ICONS_STAMP" 2>/dev/null || echo 0)"
    printf 'icons_ready=%s\n' "$( [ -n "$(ls -A "$ICON_DIR" 2>/dev/null)" ] && echo 1 || echo 0 )"
    printf 'labels_ready=%s\n' "$( [ -s "$CACHE_DIR/labels.tsv" ] && echo 1 || echo 0 )"
    printf 'custom_paths=%s\n' "$(count_lines "$CUSTOM_FILE")"
    printf 'custom_backup=%s\n' "$(custom_pending_count)"
    printf 'labels_stamp=%s\n' "$(cat "$CACHE_DIR/labels.stamp" 2>/dev/null || echo 0)"
    ;;

  settrigger)
    pkg="$1"; on="$2"
    is_valid_pkg "$pkg" || err "包名无效"
    if [ "$on" = "1" ]; then
      grep -Fxq "$pkg" "$TRIGGER_FILE" 2>/dev/null || printf '%s\n' "$pkg" >> "$TRIGGER_FILE"
    else
      awk -v p="$pkg" '$0 != p' "$TRIGGER_FILE" > "$TRIGGER_FILE.tmp" 2>/dev/null
      mv -f "$TRIGGER_FILE.tmp" "$TRIGGER_FILE" 2>/dev/null
    fi
    sort -u "$TRIGGER_FILE" | awk 'NF' > "$TRIGGER_FILE.new" 2>/dev/null
    mv -f "$TRIGGER_FILE.new" "$TRIGGER_FILE" 2>/dev/null
    if session_active; then session_end; fi
    echo OK
    ;;

  settarget)
    pkg="$1"; on="$2"
    is_valid_pkg "$pkg" || err "包名无效"
    if [ "$on" = "1" ]; then
      grep -Fxq "$pkg" "$TARGETS_FILE" 2>/dev/null || printf '%s\n' "$pkg" >> "$TARGETS_FILE"
    else
      awk -v p="$pkg" '$0 != p' "$TARGETS_FILE" > "$TARGETS_FILE.tmp" 2>/dev/null
      mv -f "$TARGETS_FILE.tmp" "$TARGETS_FILE" 2>/dev/null
    fi
    sort -u "$TARGETS_FILE" | awk 'NF' > "$TARGETS_FILE.new" 2>/dev/null
    mv -f "$TARGETS_FILE.new" "$TARGETS_FILE" 2>/dev/null

    if [ "$(get_mode)" = "global" ] && [ "$(get_enabled)" = "1" ] && global_active; then
      if [ "$on" = "1" ]; then global_add_pkg "$pkg"; else global_remove_pkg "$pkg"; fi
    fi
    if session_active; then session_end; fi
    echo OK
    ;;

  settargets)
    which="$1"
    case "$which" in
      all)
        pm_all_apps > "$TARGETS_FILE.tmp" 2>/dev/null
        ;;
      alluser)
        pm_user_apps > "$TARGETS_FILE.tmp" 2>/dev/null
        ;;
      none)
        : > "$TARGETS_FILE.tmp"
        ;;
      *)
        err "参数应为 all、alluser 或 none"
        ;;
    esac
    sort -u "$TARGETS_FILE.tmp" | awk 'NF' > "$TARGETS_FILE"
    rm -f "$TARGETS_FILE.tmp"

    if [ "$(get_mode)" = "global" ]; then
      if [ "$(get_enabled)" = "1" ]; then
        if [ "$which" = "none" ]; then
          set_enabled 0
          global_end
        else
          global_begin
        fi
      fi
    elif session_active; then
      session_end
    fi
    echo OK
    ;;

  setmode)
    m="$1"
    case "$m" in trigger|global) ;; *) err "模式无效" ;; esac
    if [ "$m" = "$(get_mode)" ]; then echo OK; exit 0; fi
    if [ "$m" = "global" ]; then
      if session_active; then session_end; fi
      printf 'global\n' > "$MODE_FILE"
      if [ "$(get_enabled)" = "1" ]; then global_begin; fi
    else
      if global_active; then global_end; fi
      set_enabled 0
      printf 'trigger\n' > "$MODE_FILE"
    fi
    echo OK
    ;;

  setrestore)
    set_restore "$1" || err "恢复方式无效"
    echo OK
    ;;

  setinterval)
    set_interval "$1" || err "间隔无效"
    echo OK
    ;;

  setenabled)
    v="$1"
    [ "$v" = "1" ] || [ "$v" = "0" ] || err "参数应为 0 或 1"
    [ "$(get_mode)" = "global" ] || err "请先切换到全局模式"
    if [ "$v" = "1" ]; then
      build_global_targets
      if [ ! -s "$GLOBAL_TARGETS_CACHE" ]; then
        err "名单为空"
      fi
      set_enabled 1
      global_begin
      rc=$?
      if [ "$rc" = "2" ]; then
        set_enabled 0
        err "名单为空"
      fi
      echo OK
    else
      set_enabled 0
      global_end
      echo OK
    fi
    ;;

  restoreall)
    ensure_dirs
    : > "$STATE_DIR/pause" 2>/dev/null
    set_enabled 0
    if global_active; then global_end; fi
    if session_active; then session_end; fi
    recover_all force
    echo OK
    ;;

  pathlist)
    ensure_config
    cat "$CUSTOM_FILE" 2>/dev/null
    ;;

  pathadd|pathmode)
    mode="$1"; p="$2"
    case "$mode" in backup|delete) ;; *) err "模式应为 backup 或 delete" ;; esac
    is_safe_custom_path "$p" || err "路径不安全或不是绝对路径"
    ensure_config
    awk -F'\t' -v p="$p" '$2 != p' "$CUSTOM_FILE" > "$CUSTOM_FILE.tmp" 2>/dev/null
    printf '%s\t%s\n' "$mode" "$p" >> "$CUSTOM_FILE.tmp"
    mv -f "$CUSTOM_FILE.tmp" "$CUSTOM_FILE" 2>/dev/null
    if [ "$mode" = "delete" ]; then
      slot="$CUSTOM_BACKUP_DIR/$(custom_slot "$p")"
      [ -n "$(custom_slot "$p")" ] && rm -rf "$slot" 2>/dev/null
    fi
    if session_active || global_active; then
      lock_acquire
      custom_apply
      lock_release
    fi
    echo OK
    ;;

  pathdel)
    p="$1"
    ensure_config
    awk -F'\t' -v p="$p" '$2 != p' "$CUSTOM_FILE" > "$CUSTOM_FILE.tmp" 2>/dev/null
    mv -f "$CUSTOM_FILE.tmp" "$CUSTOM_FILE" 2>/dev/null
    echo OK
    ;;

  excludes)
    build_excludes
    cat "$EXCLUDES_CACHE" 2>/dev/null
    ;;

  icon)
    if [ ! -f "$ICONS_STAMP" ] && [ -z "$(ls -A "$ICON_DIR" 2>/dev/null)" ]; then
      ensure_cache_async
    fi
    for p in "$@"; do
      is_valid_pkg "$p" || continue
      f="$ICON_DIR/$p.png"
      [ -s "$f" ] || continue
      b64=$(base64 "$f" 2>/dev/null | tr -d '\n\r')
      [ -n "$b64" ] && printf '%s\t%s\n' "$p" "$b64"
    done
    ;;

  refresh)
    if [ -f "$MODDIR/bin/appinfo.dex" ] && [ ! -f "$CACHE_DIR/.refresh.running" ]; then
      : > "$CACHE_DIR/.refresh.running"
      ( sh "$MODDIR/scripts/appinfo.sh" all >/dev/null 2>&1; rm -f "$CACHE_DIR/.refresh.running" ) &
    fi
    echo OK
    ;;

  diag)
    echo "module_dir=$MODDIR"
    echo "version=$(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)"
    echo "uid=$(id -u 2>/dev/null)"
    echo "bridge=shell"
    echo "page=$(date '+%m-%d %H:%M:%S')"
    echo "mode=$(get_mode) enabled=$(get_enabled) global_active=$(global_active && echo 1 || echo 0)"
    echo "triggers=$(count_lines "$TRIGGER_FILE") targets=$(count_lines "$TARGETS_FILE")"
    echo "session_trigger=$(get_session_trigger)"
    echo "moved=$(count_lines "$(moved_file)") failed=$(count_lines "$(failed_file)")"
    echo "backup_dirs=$(ls -1 "$BACKUP_DIR" 2>/dev/null | wc -l | tr -d ' ')"
    echo "dex_bytes=$( [ -f "$MODDIR/bin/appinfo.dex" ] && wc -c < "$MODDIR/bin/appinfo.dex" | tr -d ' ' || echo 0 )"
    echo "labels_lines=$( [ -f "$CACHE_DIR/labels.tsv" ] && wc -l < "$CACHE_DIR/labels.tsv" | tr -d ' ' || echo 0 )"
    echo "labels_ver=$(cat "$CACHE_DIR/labels.ver" 2>/dev/null || echo 0)"
    echo "xp_modules=$( [ -f "$CACHE_DIR/labels.tsv" ] && awk -F'\t' '$3=="1"{n++} END{print n+0}' "$CACHE_DIR/labels.tsv" || echo 0 )"
    echo "icons=$(ls -1 "$ICON_DIR" 2>/dev/null | grep -c '\.png$')"
    echo "web_icons=$(ls -1 "$MODDIR/webroot/cache/icons" 2>/dev/null | grep -c '\.png$')"
    echo "icons_stamp=$(cat "$ICONS_STAMP" 2>/dev/null)"
    echo "appinfo_log:"
    tail -n 12 "$LOG_DIR/appinfo.log" 2>/dev/null
    echo "selftest:"
    st="$CACHE_DIR/.selftest.$$"
    CLASSPATH="$MODDIR/bin/appinfo.dex" timeout 15 app_process \
      -Djava.class.path="$MODDIR/bin/appinfo.dex" /system/bin AppInfoDumper labels \
      > "$st.out" 2> "$st.err"
    echo "rc=$?"
    echo "out_lines=$(wc -l < "$st.out" 2>/dev/null | tr -d ' ')"
    echo "out_head=$(head -n 1 "$st.out" 2>/dev/null | tr '\t' ' ')"
    echo "err_head=$(head -c 600 "$st.err" 2>/dev/null | tr '\n' ' ')"
    rm -f "$st.out" "$st.err"
    echo "daemon_log:"
    tail -n 4 "$LOG_FILE" 2>/dev/null
    ;;

  recover_boot)
    recover_all
    echo OK
    ;;

  recover_force)
    recover_all force
    echo OK
    ;;

  *)
    err "未知命令: $cmd"
    ;;
esac
