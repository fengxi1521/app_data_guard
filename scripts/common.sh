#!/system/bin/sh
# 公共配置与函数（v1.1.0 触发式多应用会话）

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
TARGETS_FILE="$CONFIG_DIR/targets"
CFG_VERSION_FILE="$CONFIG_DIR/version"

SESSION_DIR="$STATE_DIR/session"
SESSION_TRIGGER_FILE="$SESSION_DIR/trigger"
SESSION_STARTED_FILE="$SESSION_DIR/started"
MOVED_FILE="$SESSION_DIR/moved"
FAILED_FILE="$SESSION_DIR/failed"
RETRY_STAMP="$SESSION_DIR/retry.stamp"

FG_FILE="$STATE_DIR/foreground"
PID_FILE="$STATE_DIR/daemon.pid"
LOCK_DIR="$STATE_DIR/lock"
LOG_FILE="$LOG_DIR/daemon.log"

EXCLUDES_CACHE="$CACHE_DIR/excludes.txt"
EXCLUDES_STAMP="$CACHE_DIR/excludes.stamp"
TARGETS_CACHE="$CACHE_DIR/targets.txt"

# 轮询间隔（秒）
POLL_SESSION=3
POLL_IDLE=3
POLL_OFF=10
POLL_NOTRIGGER=30

ensure_dirs() {
  mkdir -p "$CONFIG_DIR" "$STATE_DIR" "$SESSION_DIR" "$BACKUP_DIR" "$CACHE_DIR" "$ICON_DIR" "$LOG_DIR" 2>/dev/null
  chmod 700 "$DATA_DIR" 2>/dev/null
}

ensure_config() {
  ensure_dirs
  if [ -f "$CONFIG_DIR/watched" ] && [ ! -f "$CONFIG_DIR/watched.v1.bak" ]; then
    mv -f "$CONFIG_DIR/watched" "$CONFIG_DIR/watched.v1.bak" 2>/dev/null
  fi
  [ -f "$TRIGGER_FILE" ] || : > "$TRIGGER_FILE"
  [ -f "$TARGETS_FILE" ] || : > "$TARGETS_FILE"
  [ -f "$MODE_FILE" ] || printf 'global\n' > "$MODE_FILE"
  [ -f "$CFG_VERSION_FILE" ] || printf '2\n' > "$CFG_VERSION_FILE"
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
  [ "$m" = "list" ] || m=global
  echo "$m"
}

is_trigger() {
  [ -n "$1" ] && [ -f "$TRIGGER_FILE" ] && grep -Fxq "$1" "$TRIGGER_FILE" 2>/dev/null
}

is_target() {
  [ -n "$1" ] && [ -f "$TARGETS_CACHE" ] && grep -Fxq "$1" "$TARGETS_CACHE" 2>/dev/null
}

session_active() {
  [ -s "$SESSION_TRIGGER_FILE" ]
}

get_session_trigger() {
  cat "$SESSION_TRIGGER_FILE" 2>/dev/null
}

pm_user_apps() {
  local out
  out=$(/system/bin/pm list packages -3 2>/dev/null | sed 's/^package://')
  if [ -z "$out" ]; then
    out=$(/system/bin/cmd package list packages -3 2>/dev/null | sed 's/^package://')
  fi
  printf '%s\n' "$out" | awk 'NF' | sort -u
}

# 自动排除：桌面、输入法、系统界面、Root 管理器、触发应用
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

  # Root 管理器：包名或标签匹配
  pm_user_apps | grep -Ei 'finasu|kernelsu|apatch|magisk|mmrl' >> "$tmp" 2>/dev/null
  if [ -s "$CACHE_DIR/labels.tsv" ]; then
    awk -F'\t' 'tolower($2) ~ /(finasu|kernelsu|magisk|apatch|mmrl)/ { print $1 }' "$CACHE_DIR/labels.tsv" >> "$tmp" 2>/dev/null
  fi

  # 触发应用永远不清理
  cat "$TRIGGER_FILE" >> "$tmp" 2>/dev/null

  awk 'NF && $0 ~ /^[A-Za-z0-9._]+$/' "$tmp" | sort -u > "$EXCLUDES_CACHE"
  rm -f "$tmp"
  date +%s > "$EXCLUDES_STAMP"
}

# 计算本次会话要清理的目标集合
build_targets() {
  ensure_config
  build_excludes
  tmp="$TARGETS_CACHE.tmp"
  : > "$tmp"

  if [ "$(get_mode)" = "list" ]; then
    cat "$TARGETS_FILE" >> "$tmp" 2>/dev/null
  else
    pm_user_apps >> "$tmp"
  fi

  awk 'NF && $0 ~ /^[A-Za-z0-9._]+$/' "$tmp" | sort -u > "$TARGETS_CACHE.all"
  awk 'NR==FNR { ex[$0]=1; next } !($0 in ex)' "$EXCLUDES_CACHE" "$TARGETS_CACHE.all" > "$TARGETS_CACHE"
  rm -f "$tmp" "$TARGETS_CACHE.all"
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

# 备份一个包：任一目录失败则整体回滚，绝不删除没有备份的数据
backup_pkg() {
  local pkg="$1" kind has=0 ok=1
  [ -n "$pkg" ] || return 0
  grep -Fxq "$pkg" "$MOVED_FILE" 2>/dev/null && return 0
  for kind in data media; do
    [ -e "$(app_path "$pkg" "$kind")" ] && has=1
  done
  [ "$has" = "0" ] && return 0

  move_aside "$pkg" data || ok=0
  if [ "$ok" = "1" ]; then move_aside "$pkg" media || ok=0; fi

  if [ "$ok" = "1" ]; then
    printf '%s\n' "$pkg" >> "$MOVED_FILE"
    return 0
  fi

  restore_pkg "$pkg"
  printf '%s\n' "$pkg" >> "$FAILED_FILE"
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

# 清理目标应用在会话期间重建的目录（跳过触发应用与备份失败的应用）
scan_clean() {
  [ -s "$TARGETS_CACHE" ] || return 0
  local base d kind present clean pkg trig
  base=$(sd_base)
  present="$CACHE_DIR/present.tmp"
  clean="$CACHE_DIR/clean.tmp"
  : > "$present"
  for kind in data media; do
    d="$base/Android/$kind"
    [ -d "$d" ] || continue
    ls -1 "$d" 2>/dev/null >> "$present"
  done
  sort -u "$present" > "$present.sorted" 2>/dev/null
  mv -f "$present.sorted" "$present" 2>/dev/null
  awk 'NR==FNR { t[$0]=1; next } ($0 in t)' "$TARGETS_CACHE" "$present" > "$clean"
  trig=$(get_session_trigger)
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    [ "$pkg" = "$trig" ] && continue
    grep -Fxq "$pkg" "$FAILED_FILE" 2>/dev/null && continue
    rm -rf "$base/Android/data/$pkg" "$base/Android/media/$pkg" 2>/dev/null
  done < "$clean"
  rm -f "$present" "$clean"
}

# 会话内部还原（调用方已加锁）
_session_restore() {
  local pkg
  scan_clean
  if [ -s "$MOVED_FILE" ]; then
    while IFS= read -r pkg; do
      [ -n "$pkg" ] && restore_pkg "$pkg"
    done < "$MOVED_FILE"
  fi
  rm -f "$SESSION_TRIGGER_FILE" "$SESSION_STARTED_FILE" "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP" 2>/dev/null
}

# 开始一次会话：备份并清理目标集合
session_begin() {
  local trigger="$1" pkg total moved failed
  ensure_config
  [ -n "$trigger" ] || return 1
  is_trigger "$trigger" || return 1

  lock_acquire
  if session_active; then _session_restore; fi
  rm -f "$MOVED_FILE" "$FAILED_FILE" "$RETRY_STAMP" 2>/dev/null
  printf '%s\n' "$trigger" > "$SESSION_TRIGGER_FILE"
  date +%s > "$SESSION_STARTED_FILE"

  build_targets
  total=$(count_lines "$TARGETS_CACHE")
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    [ "$pkg" = "$trigger" ] && continue
    backup_pkg "$pkg"
  done < "$TARGETS_CACHE"
  moved=$(count_lines "$MOVED_FILE")
  failed=$(count_lines "$FAILED_FILE")
  lock_release

  scan_clean
  log_msg "会话开始: trigger=$trigger targets=$total moved=$moved failed=$failed"
  return 0
}

# 结束会话：清理残留并还原全部备份
session_end() {
  session_active || return 0
  lock_acquire
  _session_restore
  lock_release
  log_msg "会话结束并还原"
}

# 重试备份失败的包（60 秒退避）
retry_failed() {
  local pkg tmp now last snapshot
  [ -s "$FAILED_FILE" ] || return 0
  now=$(date +%s)
  last=$(cat "$RETRY_STAMP" 2>/dev/null || echo 0)
  [ $((now - last)) -lt 60 ] && return 0
  date +%s > "$RETRY_STAMP"

  snapshot="$FAILED_FILE.snapshot"
  tmp="$FAILED_FILE.tmp"
  cp "$FAILED_FILE" "$snapshot" 2>/dev/null
  : > "$tmp"
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    if backup_pkg "$pkg"; then
      :
    else
      printf '%s\n' "$pkg" >> "$tmp"
    fi
  done < "$snapshot"
  sort -u "$tmp" | awk 'NF' > "$FAILED_FILE.new"
  mv -f "$FAILED_FILE.new" "$FAILED_FILE" 2>/dev/null
  rm -f "$tmp" "$snapshot"
}

# 还原所有遗留备份（开机 / 卸载 / 手动）
recover_all() {
  local d pkg
  ensure_config
  lock_acquire
  if session_active; then _session_restore; fi
  for d in "$BACKUP_DIR"/*; do
    [ -e "$d" ] || continue
    pkg=$(basename "$d")
    restore_pkg "$pkg"
  done
  rm -f "$STATE_DIR/active" "$SESSION_TRIGGER_FILE" "$SESSION_STARTED_FILE" "$MOVED_FILE" "$FAILED_FILE" 2>/dev/null
  lock_release
}
