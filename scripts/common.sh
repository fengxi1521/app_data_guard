#!/system/bin/sh
# 公共配置与函数（v1.2.0：触发模式 + 全局模式）

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
export MODDIR
if [ -z "${ANDROID_ROOT:-}" ]; then export ANDROID_ROOT=/system; fi
if [ -z "${ANDROID_DATA:-}" ]; then export ANDROID_DATA=/data; fi

DATA_DIR="${ADG_DATA_DIR:-/data/adb/app_data_guard}"
CONFIG_DIR="$DATA_DIR/config"
STATE_DIR="$DATA_DIR/state"
BACKUP_DIR="$DATA_DIR/backup"
CACHE_DIR="$DATA_DIR/cache"
LOG_DIR="$DATA_DIR/logs"
ICON_DIR="$CACHE_DIR/icons"

TRIGGER_FILE="$CONFIG_DIR/triggers"
MODE_FILE="$CONFIG_DIR/mode"
ENABLED_FILE="$CONFIG_DIR/enabled"
RESTORE_FILE="$CONFIG_DIR/restore"
INTERVAL_FILE="$CONFIG_DIR/interval"
TARGETS_FILE="$CONFIG_DIR/targets"
CUSTOM_FILE="$CONFIG_DIR/custom_paths"
CFG_VERSION_FILE="$CONFIG_DIR/version"

# 自定义路径备份区（独立目录，避免被按包名还原的逻辑误处理）
CUSTOM_BACKUP_DIR="$DATA_DIR/custom_backup"

SESSION_DIR="$STATE_DIR/session"
SESSION_TRIGGER_FILE="$SESSION_DIR/trigger"
SESSION_STARTED_FILE="$SESSION_DIR/started"
MOVED_FILE="$SESSION_DIR/moved"
FAILED_FILE="$SESSION_DIR/failed"
RETRY_STAMP="$SESSION_DIR/retry.stamp"

GLOBAL_DIR="$STATE_DIR/global"
GLOBAL_ACTIVE="$GLOBAL_DIR/active"
GLOBAL_MOVED="$GLOBAL_DIR/moved"
GLOBAL_FAILED="$GLOBAL_DIR/failed"
GLOBAL_RETRY="$GLOBAL_DIR/retry.stamp"

PENDING_DIR="$STATE_DIR/pending"
PENDING_MOVED="$PENDING_DIR/moved"

FG_FILE="$STATE_DIR/foreground"
PID_FILE="$STATE_DIR/daemon.pid"
LOCK_DIR="$STATE_DIR/lock"
LOG_FILE="$LOG_DIR/daemon.log"

EXCLUDES_CACHE="$CACHE_DIR/excludes.txt"
EXCLUDES_STAMP="$CACHE_DIR/excludes.stamp"
TARGETS_CACHE="$CACHE_DIR/targets.txt"
GLOBAL_TARGETS_CACHE="$CACHE_DIR/global_targets.txt"
ICONS_STAMP="$CACHE_DIR/icons.stamp"

# 图标以静态文件形式提供给 WebUI，避免逐张 base64 走 shell 造成的卡顿
sync_web_icons() {
  local a b d w
  a=$(ls -1 "$ICON_DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
  [ -n "$a" ] || a=0
  [ "$a" -gt 0 ] || return 0
  for w in "$MODDIR/webroot" /data/adb/modules/app_data_guard/webroot \
           /data/adb/modules_update/app_data_guard/webroot; do
    [ -d "$w" ] || continue
    d="$w/cache/icons"
    b=$(ls -1 "$d"/*.png 2>/dev/null | wc -l | tr -d ' ')
    [ -n "$b" ] || b=0
    [ "$b" = "$a" ] && continue
    mkdir -p "$d" 2>/dev/null || continue
    chmod 755 "$w/cache" "$d" 2>/dev/null
    rm -f "$d"/*.png 2>/dev/null
    cp -f "$ICON_DIR"/*.png "$d/" 2>/dev/null
    chmod 644 "$d"/*.png 2>/dev/null
  done
}

# 轮询间隔（秒）
POLL_SESSION=3
POLL_IDLE=3
POLL_OFF=15
POLL_NOTRIGGER=30
POLL_GLOBAL=10
POLL_GLOBAL_OFF=20
POLL_GLOBAL_RECONCILE=60

ensure_dirs() {
  mkdir -p "$CONFIG_DIR" "$STATE_DIR" "$SESSION_DIR" "$GLOBAL_DIR" \
           "$BACKUP_DIR" "$CACHE_DIR" "$ICON_DIR" "$LOG_DIR" 2>/dev/null
  chmod 700 "$DATA_DIR" 2>/dev/null
}

ensure_config() {
  ensure_dirs

  # 归档 v1.0.x 的 watched 配置
  if [ -f "$CONFIG_DIR/watched" ] && [ ! -f "$CONFIG_DIR/watched.v1.bak" ]; then
    mv -f "$CONFIG_DIR/watched" "$CONFIG_DIR/watched.v1.bak" 2>/dev/null
  fi

  ver=$(cat "$CFG_VERSION_FILE" 2>/dev/null)
  if [ "$ver" != "3" ]; then
    printf 'trigger\n' > "$MODE_FILE"
    printf '0\n' > "$ENABLED_FILE"
    printf '3\n' > "$CFG_VERSION_FILE"
  fi

  [ -f "$TRIGGER_FILE" ] || : > "$TRIGGER_FILE"
  [ -f "$TARGETS_FILE" ] || : > "$TARGETS_FILE"
  [ -f "$MODE_FILE" ] || printf 'trigger\n' > "$MODE_FILE"
  [ -f "$ENABLED_FILE" ] || printf '0\n' > "$ENABLED_FILE"
  [ -f "$RESTORE_FILE" ] || printf 'auto\n' > "$RESTORE_FILE"
  [ -f "$INTERVAL_FILE" ] || printf '3\n' > "$INTERVAL_FILE"
  [ -f "$CUSTOM_FILE" ] || : > "$CUSTOM_FILE"

  case "$(cat "$MODE_FILE" 2>/dev/null)" in
    trigger|global) ;;
    *) printf 'trigger\n' > "$MODE_FILE" ;;
  esac
  case "$(cat "$ENABLED_FILE" 2>/dev/null)" in
    0|1) ;;
    *) printf '0\n' > "$ENABLED_FILE" ;;
  esac
  case "$(cat "$RESTORE_FILE" 2>/dev/null)" in
    auto|manual) ;;
    *) printf 'auto\n' > "$RESTORE_FILE" ;;
  esac
  case "$(cat "$INTERVAL_FILE" 2>/dev/null)" in
    0|3|5|10|30|60) ;;
    *) printf '3\n' > "$INTERVAL_FILE" ;;
  esac
}

log_msg() {
  ensure_dirs
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
  if [ "$(wc -c < "$LOG_FILE" 2>/dev/null || echo 0)" -gt 204800 ]; then
    mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null
  fi
}

count_lines() {
  if [ -s "$1" ]; then awk 'NF{n++} END{print n+0}' "$1" 2>/dev/null; else echo 0; fi
}

is_valid_pkg() {
  case "$1" in ''|*[!A-Za-z0-9._]*) return 1 ;; esac
  return 0
}

# 优先使用 /data/media/0，避免 Android 11+ 对 /storage/emulated/0/Android 的 FUSE 限制
sd_base() {
  if [ -n "${ADG_SD_BASE:-}" ]; then echo "$ADG_SD_BASE"; return; fi
  if [ -d /data/media/0/Android ]; then
    echo /data/media/0
  elif [ -d /storage/emulated/0/Android ]; then
    echo /storage/emulated/0
  else
    echo /data/media/0
  fi
}

app_path() { # $1=包名 $2=data|media
  echo "$(sd_base)/Android/$2/$1"
}

get_mode() {
  m=$(cat "$MODE_FILE" 2>/dev/null)
  [ "$m" = "global" ] || m=trigger
  echo "$m"
}

get_enabled() {
  [ "$(cat "$ENABLED_FILE" 2>/dev/null)" = "1" ] && echo 1 || echo 0
}

set_enabled() { printf '%s\n' "$1" > "$ENABLED_FILE"; }

get_restore() {
  r=$(cat "$RESTORE_FILE" 2>/dev/null)
  [ "$r" = "manual" ] || r=auto
  echo "$r"
}

set_restore() {
  case "$1" in manual|auto) printf '%s\n' "$1" > "$RESTORE_FILE"; return 0 ;; esac
  return 1
}

get_interval() {
  i=$(cat "$INTERVAL_FILE" 2>/dev/null)
  case "$i" in 0|3|5|10|30|60) echo "$i" ;; *) echo 3 ;; esac
}

set_interval() {
  case "$1" in 0|3|5|10|30|60) printf '%s\n' "$1" > "$INTERVAL_FILE"; return 0 ;; esac
  return 1
}

# 待恢复列表
pending_count() {
  echo $(( $(count_lines "$PENDING_MOVED") + $(custom_pending_count) ))
}

pending_add_from() {
  local src="$1"
  [ -s "$src" ] || return 0
  mkdir -p "$PENDING_DIR" 2>/dev/null
  cat "$src" >> "$PENDING_MOVED" 2>/dev/null
  sort -u "$PENDING_MOVED" > "$PENDING_MOVED.tmp" 2>/dev/null
  mv -f "$PENDING_MOVED.tmp" "$PENDING_MOVED" 2>/dev/null
}

# 结束触发会话：自动模式还原，手动模式转入待恢复列表
_session_release_locked() {
  if [ "$(get_restore)" = "manual" ]; then
    pending_add_from "$MOVED_FILE"
    rm -f "$SESSION_TRIGGER_FILE" "$SESSION_STARTED_FILE" "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP" 2>/dev/null
    log_msg "触发会话结束，等待手动恢复"
  else
    _session_restore
    log_msg "触发会话结束并还原"
  fi
}

_global_release_locked() {
  if [ "$(get_restore)" = "manual" ]; then
    pending_add_from "$GLOBAL_MOVED"
    rm -f "$GLOBAL_ACTIVE" "$GLOBAL_MOVED" "$GLOBAL_FAILED" "$GLOBAL_RETRY" 2>/dev/null
    log_msg "全局结束，等待手动恢复"
  else
    _global_restore
    log_msg "全局结束并还原"
  fi
}

is_global_enabled() {
  [ "$(get_mode)" = "global" ] && [ "$(get_enabled)" = "1" ]
}

is_trigger() {
  [ -n "$1" ] && [ -f "$TRIGGER_FILE" ] && grep -Fxq "$1" "$TRIGGER_FILE" 2>/dev/null
}

is_target_config() {
  [ -n "$1" ] && [ -f "$TARGETS_FILE" ] && grep -Fxq "$1" "$TARGETS_FILE" 2>/dev/null
}

session_active() { [ -s "$SESSION_TRIGGER_FILE" ]; }
get_session_trigger() { cat "$SESSION_TRIGGER_FILE" 2>/dev/null; }

global_active() { [ -s "$GLOBAL_ACTIVE" ]; }

pm_user_apps() {
  local out
  out=$(/system/bin/pm list packages -3 2>/dev/null | sed 's/^package://')
  if [ -z "$out" ]; then
    out=$(/system/bin/cmd package list packages -3 2>/dev/null | sed 's/^package://')
  fi
  printf '%s\n' "$out" | awk 'NF' | sort -u
}

# 全部已安装应用（用户应用 + 系统应用）
pm_all_apps() {
  local out
  out=$(/system/bin/pm list packages 2>/dev/null | sed 's/^package://')
  if [ -z "$out" ]; then
    out=$(/system/bin/cmd package list packages 2>/dev/null | sed 's/^package://')
  fi
  printf '%s\n' "$out" | awk 'NF' | sort -u
}

# 系统应用
pm_system_apps() {
  local out
  out=$(/system/bin/pm list packages -s 2>/dev/null | sed 's/^package://')
  if [ -z "$out" ]; then
    out=$(/system/bin/cmd package list packages -s 2>/dev/null | sed 's/^package://')
  fi
  printf '%s\n' "$out" | awk 'NF' | sort -u
}

# 自动排除：桌面、输入法、系统界面（触发应用在构建目标时单独排除）
build_excludes() {
  ensure_config
  now=$(date +%s)
  stamp=$(cat "$EXCLUDES_STAMP" 2>/dev/null || echo 0)
  if [ -s "$EXCLUDES_CACHE" ] && [ $((now - stamp)) -lt 600 ]; then
    return 0
  fi

  tmp="$EXCLUDES_CACHE.tmp"
  : > "$tmp"
  for p in com.android.systemui com.android.permissioncontroller \
           com.google.android.permissioncontroller com.android.packageinstaller \
           com.google.android.packageinstaller android; do
    printf '%s\n' "$p" >> "$tmp"
  done

  # 桌面
  home=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1 | cut -d/ -f1)
  [ -z "$home" ] && home=$(pm resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1 | cut -d/ -f1)
  case "$home" in ''|null|*[!A-Za-z0-9._]*) ;; *) printf '%s\n' "$home" >> "$tmp" ;; esac

  # 输入法
  ime list -s 2>/dev/null | sed 's#/.*##' | awk 'NF' >> "$tmp"
  def_ime=$(settings get secure default_input_method 2>/dev/null | cut -d/ -f1)
  case "$def_ime" in ''|null|*[!A-Za-z0-9._]*) ;; *) printf '%s\n' "$def_ime" >> "$tmp" ;; esac

  awk 'NF && $0 ~ /^[A-Za-z0-9._]+$/' "$tmp" | sort -u > "$EXCLUDES_CACHE"
  rm -f "$tmp"
  date +%s > "$EXCLUDES_STAMP"
}

# 触发模式的目标集合：全部其他应用或指定名单，排除自动排除项与所有触发应用
build_trigger_targets() {
  ensure_config
  build_excludes
  raw="$CACHE_DIR/.raw.$$"
  skip="$CACHE_DIR/.skip.$$"
  : > "$raw"
  cat "$TARGETS_FILE" >> "$raw" 2>/dev/null
  cat "$EXCLUDES_CACHE" "$TRIGGER_FILE" 2>/dev/null | awk 'NF' | sort -u > "$skip"
  awk 'NR==FNR { ex[$0]=1; next } !($0 in ex)' "$skip" "$raw" > "$TARGETS_CACHE.tmp"
  awk 'NF && $0 ~ /^[A-Za-z0-9._]+$/' "$TARGETS_CACHE.tmp" | sort -u > "$TARGETS_CACHE"
  rm -f "$raw" "$skip" "$TARGETS_CACHE.tmp"
}

# 全局模式的目标集合：只使用指定名单，排除自动排除项
build_global_targets() {
  ensure_config
  build_excludes
  raw="$CACHE_DIR/.graw.$$"
  cat "$TARGETS_FILE" >> "$raw" 2>/dev/null
  awk 'NF && $0 ~ /^[A-Za-z0-9._]+$/' "$raw" | sort -u > "$raw.sorted"
  awk 'NR==FNR { ex[$0]=1; next } !($0 in ex)' "$EXCLUDES_CACHE" "$raw.sorted" > "$GLOBAL_TARGETS_CACHE"
  rm -f "$raw" "$raw.sorted"
}

is_screen_off() {
  /system/bin/dumpsys power 2>/dev/null | grep -q 'mWakefulness=Asleep'
}

# 过渡性系统界面，不触发“应用退出”
is_transient() {
  case "$1" in
    com.android.systemui|android) return 0 ;;
    *permissioncontroller*|*packageinstaller*|*intentresolver*) return 0 ;;
    com.miui.securitycenter|com.lbe.security*|com.miui.packageinstaller) return 0 ;;
  esac
  return 1
}

get_foreground() {
  local line pkg
  line=$(/system/bin/dumpsys activity activities 2>/dev/null | grep -m1 -E 'mResumedActivity|topResumedActivity')
  pkg=$(printf '%s\n' "$line" | grep -oE '[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+' | head -n1 | cut -d/ -f1)
  if [ -z "$pkg" ]; then
    line=$(/system/bin/dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp')
    pkg=$(printf '%s\n' "$line" | grep -oE '[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+' | head -n1 | cut -d/ -f1)
  fi
  printf '%s' "$pkg"
}

# 进程是否正在运行（包含 pkg:xxx 子进程）
pkg_running() {
  local pkg="$1" list
  [ -n "$pkg" ] || return 1
  list=$(/system/bin/ps -A -o NAME 2>/dev/null)
  [ -n "$list" ] || list=$(ps -A -o NAME 2>/dev/null)
  [ -n "$list" ] || list=$(ps -A 2>/dev/null)
  [ -n "$list" ] || list=$(ps 2>/dev/null)
  [ -n "$list" ] || return 1
  printf '%s\n' "$list" | awk -v p="$pkg" '
    { n=$NF; sub(/^.*\//, "", n); sub(/:.*/, "", n); if (n == p) { f=1; exit } }
    END { exit f ? 0 : 1 }'
}

# 输出正在运行的触发应用（每行一个）
running_triggers() {
  local list
  [ -s "$TRIGGER_FILE" ] || return 0
  list=$(/system/bin/ps -A -o NAME 2>/dev/null)
  [ -n "$list" ] || list=$(ps -A -o NAME 2>/dev/null)
  [ -n "$list" ] || list=$(ps -A 2>/dev/null)
  [ -n "$list" ] || list=$(ps 2>/dev/null)
  [ -n "$list" ] || return 0
  printf '%s\n' "$list" | awk -v tf="$TRIGGER_FILE" '
    BEGIN { while ((getline l < tf) > 0) { gsub(/^[ \t]+|[ \t]+$/, "", l); if (l != "") t[l]=1 } }
    { n=$NF; sub(/^.*\//, "", n); sub(/:.*/, "", n); if (n in t) print n }' | sort -u
}

# 选取当前要生效的触发应用：多个同时运行时优先前台
running_trigger() {
  local all fg
  all=$(running_triggers)
  [ -n "$all" ] || return 0
  if [ "$(printf '%s\n' "$all" | wc -l | tr -d ' ')" -gt 1 ]; then
    fg=$(get_foreground 2>/dev/null)
    if is_trigger "$fg" && printf '%s\n' "$all" | grep -Fxq "$fg"; then
      printf '%s' "$fg"
      return 0
    fi
  fi
  printf '%s' "$(printf '%s\n' "$all" | head -n 1)"
}

lock_acquire() {
  local i=0
  while ! mkdir "$LOCK_DIR" 2>/dev/null; do
    i=$((i + 1))
    [ "$i" -ge 50 ] && rm -rf "$LOCK_DIR" 2>/dev/null
    sleep 0.1
  done
}

lock_release() {
  rmdir "$LOCK_DIR" 2>/dev/null
}

_dir_dev() {
  stat -c %d "$1" 2>/dev/null || echo x
}

# 将目录移入备份区：同分区为原子 rename（瞬间完成、不占额外空间），跨分区回退为 tar
move_aside() { # $1=包名 $2=data|media
  local pkg="$1" kind="$2" src dst parent owner
  src=$(app_path "$pkg" "$kind")
  [ -e "$src" ] || return 0
  parent="$BACKUP_DIR/$pkg"
  dst="$parent/$kind"
  owner=$(stat -c '%u:%g' "$src" 2>/dev/null)
  mkdir -p "$parent" 2>/dev/null
  rm -rf "$dst" "$dst.tar" "$parent/$kind.owner" 2>/dev/null

  if [ "$(_dir_dev "$src")" = "$(_dir_dev "$parent")" ] && [ "$(_dir_dev "$src")" != "x" ]; then
    if mv "$src" "$dst" 2>>"$LOG_FILE"; then
      printf '%s:move\n' "$kind" >> "$parent/.meta"
      return 0
    fi
  fi

  if tar -cpf "$dst.tar" -C "$(dirname "$src")" "$pkg" 2>>"$LOG_FILE"; then
    rm -rf "$src" 2>/dev/null
    printf '%s:tar\n' "$kind" >> "$parent/.meta"
    [ -n "$owner" ] && printf '%s\n' "$owner" > "$parent/$kind.owner"
    return 0
  fi

  log_msg "备份失败: $src"
  return 1
}

# 还原一个包的备份（调用方负责加锁）
restore_pkg() {
  local pkg="$1" kind src dst parent leftover=0
  [ -n "$pkg" ] || return 0
  parent="$BACKUP_DIR/$pkg"
  [ -d "$parent" ] || return 0

  for kind in data media; do
    src=$(app_path "$pkg" "$kind")
    dst="$parent/$kind"
    if [ -d "$dst" ]; then
      rm -rf "$src" 2>/dev/null
      mkdir -p "$(dirname "$src")" 2>/dev/null
      if ! mv "$dst" "$src" 2>>"$LOG_FILE"; then
        log_msg "还原失败(move): $src"
        leftover=1
      fi
    elif [ -f "$dst.tar" ]; then
      rm -rf "$src" 2>/dev/null
      mkdir -p "$(dirname "$src")" 2>/dev/null
      if tar -xpf "$dst.tar" -C "$(dirname "$src")" 2>>"$LOG_FILE"; then
        if [ -f "$parent/$kind.owner" ]; then
          chown -R "$(cat "$parent/$kind.owner" 2>/dev/null)" "$src" 2>/dev/null
        fi
        restorecon -R "$src" 2>/dev/null
        rm -f "$dst.tar" "$parent/$kind.owner"
      else
        log_msg "还原失败(tar): $src"
        leftover=1
      fi
    fi
  done

  if [ "$leftover" = "0" ]; then rm -rf "$parent" 2>/dev/null; fi
  if [ "$leftover" = "0" ]; then
    log_msg "还原完成: $pkg"
  else
    log_msg "还原未完成，备份已保留: $pkg"
  fi
}

# 自定义路径安全校验：只允许绝对路径，拒绝关键目录与路径穿越
is_safe_custom_path() {
  local p="$1"
  case "$p" in
    ''|/|*..*|*/) return 1 ;;
    /*) ;;
    *) return 1 ;;
  esac
  case "$p" in
    /data|/data/adb|/data/adb/*|/data/system|/data/system/*|/data/misc|/data/misc/*|\
    /system|/system/*|/vendor|/vendor/*|/product|/product/*|/apex|/apex/*|\
    /proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/storage|/storage/emulated|/storage/emulated/0|\
    /sdcard|/mnt|/mnt/*|/boot|/metadata|/cache) return 1 ;;
  esac
  return 0
}

# 自定义路径的备份槽（同一路径始终对应同一个槽）
custom_slot() {
  local s
  s=$(printf '%s' "$1" | md5sum 2>/dev/null | awk '{print $1}')
  [ -n "$s" ] || s=$(printf '%s' "$1" | cksum 2>/dev/null | awk '{print $1"-"$2}')
  printf '%s' "$s"
}

custom_pending_count() {
  local d n=0
  [ -d "$CUSTOM_BACKUP_DIR" ] || { echo 0; return; }
  for d in "$CUSTOM_BACKUP_DIR"/*; do
    [ -d "$d" ] || continue
    if [ -e "$d/payload" ] || [ -L "$d/payload" ]; then n=$((n + 1)); fi
  done
  echo "$n"
}

# 按配置处理自定义路径：备份模式移入备份槽，永久删除模式直接删除
custom_apply() {
  ensure_config
  [ -s "$CUSTOM_FILE" ] || return 0
  mkdir -p "$CUSTOM_BACKUP_DIR" 2>/dev/null
  local mode p slot hash
  while IFS="$(printf '\t')" read -r mode p; do
    [ -n "$p" ] || continue
    is_safe_custom_path "$p" || continue
    case "$mode" in
      delete)
        [ -e "$p" ] || [ -L "$p" ] || continue
        rm -rf "$p" 2>/dev/null
        log_msg "自定义路径永久删除: $p"
        ;;
      backup)
        hash=$(custom_slot "$p")
        [ -n "$hash" ] || { log_msg "自定义路径槽生成失败: $p"; continue; }
        slot="$CUSTOM_BACKUP_DIR/$hash"
        if [ -e "$slot/payload" ] || [ -L "$slot/payload" ]; then
          # 原始路径已备份，会话期间重建的内容直接丢弃
          if [ -e "$p" ] || [ -L "$p" ]; then rm -rf "$p" 2>/dev/null; fi
          continue
        fi
        [ -e "$p" ] || [ -L "$p" ] || continue
        mkdir -p "$slot" 2>/dev/null || continue
        printf '%s' "$p" > "$slot/meta" 2>/dev/null
        if mv "$p" "$slot/payload" 2>>"$LOG_FILE"; then
          log_msg "自定义路径已备份: $p"
        else
          rm -rf "$slot" 2>/dev/null
          log_msg "自定义路径备份失败: $p"
        fi
        ;;
    esac
  done < "$CUSTOM_FILE"
}

# 还原全部自定义路径备份；永久删除的路径不会出现在这里
custom_restore_all() {
  [ -d "$CUSTOM_BACKUP_DIR" ] || return 0
  local slot p
  for slot in "$CUSTOM_BACKUP_DIR"/*; do
    [ -d "$slot" ] || continue
    if [ ! -e "$slot/payload" ] && [ ! -L "$slot/payload" ]; then
      rm -rf "$slot" 2>/dev/null
      continue
    fi
    p=$(cat "$slot/meta" 2>/dev/null)
    if [ -z "$p" ] || ! is_safe_custom_path "$p"; then
      log_msg "自定义路径备份元数据无效: $slot"
      continue
    fi
    rm -rf "$p" 2>/dev/null
    mkdir -p "$(dirname "$p")" 2>/dev/null
    if mv "$slot/payload" "$p" 2>>"$LOG_FILE"; then
      rm -rf "$slot" 2>/dev/null
      log_msg "自定义路径已还原: $p"
    else
      log_msg "自定义路径还原失败: $p"
    fi
  done
}

# 备份一个包：任一目录失败则整体回滚，绝不删除没有备份的数据
backup_pkg() { # $1=包名 $2=moved 文件 $3=failed 文件
  local pkg="$1" moved="$2" failed="$3" kind has=0 ok=1
  [ -n "$pkg" ] || return 0
  grep -Fxq "$pkg" "$moved" 2>/dev/null && return 0
  for kind in data media; do
    [ -e "$(app_path "$pkg" "$kind")" ] && has=1
  done
  [ "$has" = "0" ] && return 0

  move_aside "$pkg" data || ok=0
  if [ "$ok" = "1" ]; then move_aside "$pkg" media || ok=0; fi

  if [ "$ok" = "1" ]; then
    printf '%s\n' "$pkg" >> "$moved"
    return 0
  fi

  restore_pkg "$pkg"
  printf '%s\n' "$pkg" >> "$failed"
  log_msg "跳过备份失败的包: $pkg"
  return 1
}

clean_pkg() {
  local pkg="$1" kind src
  for kind in data media; do
    src=$(app_path "$pkg" "$kind")
    if [ -e "$src" ]; then rm -rf "$src" 2>/dev/null; fi
  done
}

# 清理目标应用在会话期间重建的目录（跳过指定应用与备份失败的应用）
scan_clean() { # $1=目标文件 $2=failed 文件 $3=跳过包名
  local targets="$1" failed="$2" skip="$3"
  [ -s "$targets" ] || return 0
  local base d kind present clean pkg
  base=$(sd_base)
  present="$CACHE_DIR/.present.$$"
  clean="$CACHE_DIR/.clean.$$"
  : > "$present"
  for kind in data media; do
    d="$base/Android/$kind"
    [ -d "$d" ] || continue
    ls -1 "$d" 2>/dev/null >> "$present"
  done
  sort -u "$present" > "$present.sorted" 2>/dev/null
  awk 'NR==FNR { t[$0]=1; next } ($0 in t)' "$targets" "$present.sorted" > "$clean"
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    [ -n "$skip" ] && [ "$pkg" = "$skip" ] && continue
    [ -s "$failed" ] && grep -Fxq "$pkg" "$failed" 2>/dev/null && continue
    rm -rf "$base/Android/data/$pkg" "$base/Android/media/$pkg" 2>/dev/null
  done < "$clean"
  rm -f "$present" "$present.sorted" "$clean"
}

# 触发会话内部还原（调用方已加锁）
_session_restore() {
  local pkg
  scan_clean "$TARGETS_CACHE" "$FAILED_FILE" "$(get_session_trigger)"
  if [ -s "$MOVED_FILE" ]; then
    while IFS= read -r pkg; do
      [ -n "$pkg" ] && restore_pkg "$pkg"
    done < "$MOVED_FILE"
  fi
  custom_restore_all
  rm -f "$SESSION_TRIGGER_FILE" "$SESSION_STARTED_FILE" "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP" 2>/dev/null
}

# 全局会话内部还原（调用方已加锁）
_global_restore() {
  local pkg
  build_global_targets 2>/dev/null
  scan_clean "$GLOBAL_TARGETS_CACHE" "$GLOBAL_FAILED" ""
  if [ -s "$GLOBAL_MOVED" ]; then
    while IFS= read -r pkg; do
      [ -n "$pkg" ] && restore_pkg "$pkg"
    done < "$GLOBAL_MOVED"
  fi
  custom_restore_all
  rm -f "$GLOBAL_ACTIVE" "$GLOBAL_MOVED" "$GLOBAL_FAILED" "$GLOBAL_RETRY" 2>/dev/null
}

# 全局会话增量同步（调用方已加锁）
_global_reconcile_locked() {
  local pkg tmp
  build_global_targets 2>/dev/null
  [ -s "$GLOBAL_TARGETS_CACHE" ] || return 0

  # 新增目标：尚未备份且未失败的，立即备份
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    grep -Fxq "$pkg" "$GLOBAL_MOVED" 2>/dev/null && continue
    grep -Fxq "$pkg" "$GLOBAL_FAILED" 2>/dev/null && continue
    backup_pkg "$pkg" "$GLOBAL_MOVED" "$GLOBAL_FAILED"
  done < "$GLOBAL_TARGETS_CACHE"

  # 移除目标：已备份的还原
  if [ -s "$GLOBAL_MOVED" ]; then
    tmp="$GLOBAL_MOVED.tmp"
    : > "$tmp"
    while IFS= read -r pkg; do
      [ -n "$pkg" ] || continue
      if grep -Fxq "$pkg" "$GLOBAL_TARGETS_CACHE" 2>/dev/null; then
        printf '%s\n' "$pkg" >> "$tmp"
      else
        restore_pkg "$pkg"
      fi
    done < "$GLOBAL_MOVED"
    mv -f "$tmp" "$GLOBAL_MOVED" 2>/dev/null
  fi

  # 已不在名单内的失败项直接移除
  if [ -s "$GLOBAL_FAILED" ]; then
    tmp="$GLOBAL_FAILED.tmp"
    : > "$tmp"
    while IFS= read -r pkg; do
      [ -n "$pkg" ] || continue
      grep -Fxq "$pkg" "$GLOBAL_TARGETS_CACHE" 2>/dev/null && printf '%s\n' "$pkg" >> "$tmp"
    done < "$GLOBAL_FAILED"
    mv -f "$tmp" "$GLOBAL_FAILED" 2>/dev/null
  fi
}

# 开始或恢复全局会话
global_begin() {
  local pkg total moved failed
  ensure_config
  [ "$(get_mode)" = "global" ] || return 1
  [ "$(get_enabled)" = "1" ] || return 1

  lock_acquire
  if session_active; then _session_release_locked; fi

  if global_active; then
    _global_reconcile_locked
    moved=$(count_lines "$GLOBAL_MOVED")
    failed=$(count_lines "$GLOBAL_FAILED")
    lock_release
    scan_clean "$GLOBAL_TARGETS_CACHE" "$GLOBAL_FAILED" ""
    log_msg "全局同步: moved=$moved failed=$failed"
    return 0
  fi

  build_global_targets
  total=$(count_lines "$GLOBAL_TARGETS_CACHE")
  if [ "$total" = "0" ]; then
    lock_release
    return 2
  fi

  rm -f "$GLOBAL_MOVED" "$GLOBAL_FAILED" "$GLOBAL_RETRY" 2>/dev/null
  : > "$GLOBAL_MOVED"
  : > "$GLOBAL_FAILED"
  printf '1\n' > "$GLOBAL_ACTIVE"
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    backup_pkg "$pkg" "$GLOBAL_MOVED" "$GLOBAL_FAILED"
  done < "$GLOBAL_TARGETS_CACHE"
  moved=$(count_lines "$GLOBAL_MOVED")
  failed=$(count_lines "$GLOBAL_FAILED")
  lock_release

  scan_clean "$GLOBAL_TARGETS_CACHE" "$GLOBAL_FAILED" ""
  custom_apply
  log_msg "全局开始: targets=$total moved=$moved failed=$failed"
  return 0
}

# 结束全局会话：自动模式还原，手动模式保留备份待恢复
global_end() {
  ensure_config
  global_active || { rm -f "$GLOBAL_MOVED" "$GLOBAL_FAILED" "$GLOBAL_RETRY" 2>/dev/null; return 0; }
  lock_acquire
  _global_release_locked
  lock_release
}

# 全局模式下新增单个目标（立即备份）
global_add_pkg() {
  local pkg="$1"
  ensure_config
  is_global_enabled || return 1
  global_active || return 1
  is_target_config "$pkg" || return 1
  lock_acquire
  build_global_targets 2>/dev/null
  if grep -Fxq "$pkg" "$GLOBAL_TARGETS_CACHE" 2>/dev/null; then
    if ! grep -Fxq "$pkg" "$GLOBAL_MOVED" 2>/dev/null && ! grep -Fxq "$pkg" "$GLOBAL_FAILED" 2>/dev/null; then
      backup_pkg "$pkg" "$GLOBAL_MOVED" "$GLOBAL_FAILED"
    fi
  fi
  lock_release
  scan_clean "$GLOBAL_TARGETS_CACHE" "$GLOBAL_FAILED" ""
}

# 全局模式下移除单个目标（立即还原）
global_remove_pkg() {
  local pkg="$1" tmp
  ensure_config
  lock_acquire
  if [ -s "$GLOBAL_MOVED" ] && grep -Fxq "$pkg" "$GLOBAL_MOVED" 2>/dev/null; then
    restore_pkg "$pkg"
    tmp="$GLOBAL_MOVED.tmp"
    awk -v p="$pkg" '$0 != p' "$GLOBAL_MOVED" > "$tmp" 2>/dev/null
    mv -f "$tmp" "$GLOBAL_MOVED" 2>/dev/null
  fi
  if [ -s "$GLOBAL_FAILED" ]; then
    tmp="$GLOBAL_FAILED.tmp"
    awk -v p="$pkg" '$0 != p' "$GLOBAL_FAILED" > "$tmp" 2>/dev/null
    mv -f "$tmp" "$GLOBAL_FAILED" 2>/dev/null
  fi
  lock_release
}

# 开始一次触发会话：备份并清理目标集合
session_begin() {
  local trigger="$1" pkg total moved failed
  ensure_config
  [ -n "$trigger" ] || return 1
  is_trigger "$trigger" || return 1

  lock_acquire
  if session_active; then _session_release_locked; fi
  if global_active; then _global_release_locked; fi

  build_trigger_targets
  total=$(count_lines "$TARGETS_CACHE")
  rm -f "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP" 2>/dev/null
  : > "$MOVED_FILE"
  : > "$FAILED_FILE"
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    [ "$pkg" = "$trigger" ] && continue
    backup_pkg "$pkg" "$MOVED_FILE" "$FAILED_FILE"
  done < "$TARGETS_CACHE"

  printf '%s\n' "$trigger" > "$SESSION_TRIGGER_FILE"
  date +%s > "$SESSION_STARTED_FILE"
  moved=$(count_lines "$MOVED_FILE")
  failed=$(count_lines "$FAILED_FILE")
  lock_release

  scan_clean "$TARGETS_CACHE" "$FAILED_FILE" "$trigger"
  custom_apply
  log_msg "触发会话开始: trigger=$trigger targets=$total moved=$moved failed=$failed"
  return 0
}

# 结束触发会话：自动模式还原，手动模式保留备份待恢复
session_end() {
  session_active || return 0
  lock_acquire
  _session_release_locked
  lock_release
}

# 重试备份失败的包（60 秒退避）
retry_failed() { # $1=moved 文件 $2=failed 文件 $3=stamp 文件
  local moved="$1" failed="$2" stamp="$3" pkg tmp now last snapshot
  [ -s "$failed" ] || return 0
  now=$(date +%s)
  last=$(cat "$stamp" 2>/dev/null || echo 0)
  [ $((now - last)) -lt 60 ] && return 0
  date +%s > "$stamp"

  snapshot="$failed.snapshot"
  tmp="$failed.tmp"
  cp "$failed" "$snapshot" 2>/dev/null
  : > "$tmp"
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    if ! backup_pkg "$pkg" "$moved" "$failed"; then
      printf '%s\n' "$pkg" >> "$tmp"
    fi
  done < "$snapshot"
  sort -u "$tmp" | awk 'NF' > "$failed.new"
  mv -f "$failed.new" "$failed" 2>/dev/null
  rm -f "$tmp" "$snapshot"
}

# 开机保持全局会话：确认备份仍在，并把备份目录同步进 moved
_global_adopt_locked() {
  local d pkg tmp has=0
  build_global_targets 2>/dev/null
  for d in "$BACKUP_DIR"/*; do
    [ -d "$d" ] && has=1
  done
  [ "$has" = "1" ] || return 0

  printf '1\n' > "$GLOBAL_ACTIVE"
  tmp="$GLOBAL_MOVED.tmp"
  : > "$tmp"
  for d in "$BACKUP_DIR"/*; do
    [ -d "$d" ] || continue
    pkg=$(basename "$d")
    if [ -s "$GLOBAL_TARGETS_CACHE" ] && grep -Fxq "$pkg" "$GLOBAL_TARGETS_CACHE" 2>/dev/null; then
      printf '%s\n' "$pkg" >> "$tmp"
    else
      restore_pkg "$pkg"
    fi
  done
  mv -f "$tmp" "$GLOBAL_MOVED" 2>/dev/null
  [ -f "$GLOBAL_FAILED" ] || : > "$GLOBAL_FAILED"
}

# 还原所有遗留备份（开机 / 卸载 / 手动）
recover_all() {
  local force="${1:-}" d pkg
  ensure_config
  lock_acquire

  # 开机时全局模式仍开启：保持数据被清理的状态，不还原
  if [ "$force" != "force" ] && [ "$(get_mode)" = "global" ] && [ "$(get_enabled)" = "1" ]; then
    _global_adopt_locked
    lock_release
    log_msg "开机保持全局会话"
    return 0
  fi

  if [ "$force" != "force" ] && [ "$(get_restore)" = "manual" ]; then
    # 手动恢复：把当前会话/全局的备份转入待恢复，保留数据不动
    if session_active; then pending_add_from "$MOVED_FILE"; fi
    rm -f "$SESSION_TRIGGER_FILE" "$SESSION_STARTED_FILE" "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP" 2>/dev/null
    if global_active; then pending_add_from "$GLOBAL_MOVED"; fi
    rm -f "$GLOBAL_ACTIVE" "$GLOBAL_MOVED" "$GLOBAL_FAILED" "$GLOBAL_RETRY" 2>/dev/null
    # 只还原不在待恢复列表里的遗留备份
    for d in "$BACKUP_DIR"/*; do
      [ -d "$d" ] || continue
      pkg=$(basename "$d")
      grep -Fxq "$pkg" "$PENDING_MOVED" 2>/dev/null && continue
      restore_pkg "$pkg"
    done
    lock_release
    log_msg "开机保留 $(pending_count) 项待恢复"
    return 0
  fi

  if session_active; then _session_restore; fi
  if global_active; then _global_restore; fi
  for d in "$BACKUP_DIR"/*; do
    [ -d "$d" ] || continue
    pkg=$(basename "$d")
    restore_pkg "$pkg"
  done
  custom_restore_all
  rm -rf "$PENDING_DIR" 2>/dev/null
  rm -f "$STATE_DIR/active" "$STATE_DIR/pause" 2>/dev/null
  lock_release
}
