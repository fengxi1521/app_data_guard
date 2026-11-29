#!/system/bin/sh
# 公共配置与函数

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
export MODDIR
if [ -z "$ANDROID_ROOT" ]; then export ANDROID_ROOT=/system; fi
if [ -z "$ANDROID_DATA" ]; then export ANDROID_DATA=/data; fi

DATA_DIR=/data/adb/app_data_guard
CONFIG_DIR="$DATA_DIR/config"
STATE_DIR="$DATA_DIR/state"
BACKUP_DIR="$DATA_DIR/backup"
CACHE_DIR="$DATA_DIR/cache"
LOG_DIR="$DATA_DIR/logs"
WATCH_FILE="$CONFIG_DIR/watched"
ACTIVE_FILE="$STATE_DIR/active"
FG_FILE="$STATE_DIR/foreground"
PID_FILE="$STATE_DIR/daemon.pid"
LOCK_DIR="$STATE_DIR/lock"
LOG_FILE="$LOG_DIR/daemon.log"

# 轮询间隔（秒）。正在隔离时最快，没有监控目标时几乎不耗电
POLL_ACTIVE=3
POLL_IDLE=5
POLL_EMPTY=8
POLL_NOWATCH=30

ensure_dirs() {
  mkdir -p "$CONFIG_DIR" "$STATE_DIR" "$BACKUP_DIR" "$CACHE_DIR" "$LOG_DIR" 2>/dev/null
  chmod 700 "$DATA_DIR" 2>/dev/null
}

log_msg() {
  ensure_dirs
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
  if [ "$(wc -c < "$LOG_FILE" 2>/dev/null || echo 0)" -gt 204800 ]; then
    mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null
  fi
}

# 优先使用 /data/media/0，避免 Android 11+ 对 /storage/emulated/0/Android 的 FUSE 限制
sd_base() {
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

is_watched() {
  [ -n "$1" ] && [ -f "$WATCH_FILE" ] && grep -Fxq "$1" "$WATCH_FILE" 2>/dev/null
}

# 过渡性系统界面，不触发“应用退出”
is_transient() {
  case "$1" in
    com.android.systemui|com.android.permissioncontroller|com.google.android.permissioncontroller|\
    com.android.packageinstaller|com.google.android.packageinstaller|android)
      return 0 ;;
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

# 持续清除应用重建出来的目录
clean_app() {
  local pkg="$1" kind src
  for kind in data media; do
    src=$(app_path "$pkg" "$kind")
    if [ -e "$src" ]; then rm -rf "$src" 2>/dev/null; fi
  done
  return 0
}

# 开始隔离一个应用（备份 + 删除）
begin_app() {
  local pkg="$1" active parent ok=1
  ensure_dirs
  is_watched "$pkg" || return 0
  active=$(cat "$ACTIVE_FILE" 2>/dev/null)
  if [ "$active" = "$pkg" ]; then return 0; fi
  if [ -n "$active" ]; then restore_app "$active"; fi

  lock_acquire
  parent="$BACKUP_DIR/$pkg"
  if [ ! -e "$parent/data" ] && [ ! -e "$parent/media" ] \
     && [ ! -e "$parent/data.tar" ] && [ ! -e "$parent/media.tar" ]; then
    move_aside "$pkg" data || ok=0
    move_aside "$pkg" media || ok=0
  fi

  if [ "$ok" = "1" ]; then
    printf '%s\n' "$pkg" > "$ACTIVE_FILE"
    lock_release
    log_msg "开始隔离: $pkg"
    clean_app "$pkg"
    return 0
  fi

  # 备份失败：回滚已移动的部分，绝不删除没有备份的数据
  lock_release
  restore_app "$pkg"
  log_msg "备份失败，已取消隔离: $pkg"
  return 1
}

# 还原备份
restore_app() {
  local pkg="$1" kind src dst parent leftover=0
  [ -n "$pkg" ] || return 0
  ensure_dirs
  parent="$BACKUP_DIR/$pkg"
  if [ ! -d "$parent" ]; then
    if [ "$(cat "$ACTIVE_FILE" 2>/dev/null)" = "$pkg" ]; then rm -f "$ACTIVE_FILE" 2>/dev/null; fi
    return 0
  fi

  lock_acquire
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
  if [ "$(cat "$ACTIVE_FILE" 2>/dev/null)" = "$pkg" ]; then rm -f "$ACTIVE_FILE" 2>/dev/null; fi
  lock_release

  if [ "$leftover" = "0" ]; then
    log_msg "还原完成: $pkg"
  else
    log_msg "还原未完成，备份已保留: $pkg"
  fi
}

# 还原所有遗留备份（开机 / 卸载时）
recover_all() {
  local d pkg
  ensure_dirs
  for d in "$BACKUP_DIR"/*; do
    [ -e "$d" ] || continue
    pkg=$(basename "$d")
    restore_app "$pkg"
  done
  rm -f "$ACTIVE_FILE" 2>/dev/null
}
