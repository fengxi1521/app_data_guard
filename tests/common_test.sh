#!/usr/bin/env bash
# 后端回归测试：触发模式 / 全局模式 / 备份还原 / 开机恢复
set -u

MODDIR="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS=$(mktemp)
PASS=0
FAIL=0

ok() { printf 'PASS\n' >> "$RESULTS"; }
bad() { printf 'FAIL: %s\n' "$*" >> "$RESULTS"; }
eq() { if [ "$1" = "$2" ]; then ok; else bad "$3 (got=$1 want=$2)"; fi; }

init_env() {
  T=$(mktemp -d)
  export ADG_DATA_DIR="$T/data"
  export ADG_SD_BASE="$T/sd"
  mkdir -p "$ADG_DATA_DIR" "$ADG_SD_BASE/Android/data" "$ADG_SD_BASE/Android/media"
  . "$MODDIR/scripts/common.sh"
  ensure_dirs
}

fake_apps() { printf 'com.a\ncom.b\ncom.c\ncom.launcher\n'; }

fake_excludes() { printf 'com.sys\ncom.launcher\n' > "$EXCLUDES_CACHE"; }

mkdata() { # pkg [file]
  local p="$1" f="${2:-file.txt}"
  mkdir -p "$ADG_SD_BASE/Android/data/$p"
  printf 'data-%s\n' "$p" > "$ADG_SD_BASE/Android/data/$p/$f"
}

mkmedia() {
  local p="$1"
  mkdir -p "$ADG_SD_BASE/Android/media/$p"
  printf 'media-%s\n' "$p" > "$ADG_SD_BASE/Android/media/$p/m.txt"
}

# 1. v1.1.x 迁移：mode=global -> trigger + 关闭全局开关
( init_env
  printf 'global\n' > "$MODE_FILE"
  printf '2\n' > "$CFG_VERSION_FILE"
  ensure_config
  eq "$(get_mode)" trigger "migrate global mode"
  eq "$(get_enabled)" 0 "migrate enabled"
  eq "$(cat "$CFG_VERSION_FILE")" 3 "migrate version"
)

# 2. v1.1.x 迁移：mode=list -> trigger
( init_env
  printf 'list\n' > "$MODE_FILE"
  printf '2\n' > "$CFG_VERSION_FILE"
  ensure_config
  eq "$(get_mode)" trigger "migrate list mode"
)

# 3. 触发模式仅清理指定名单，并排除触发应用与自动排除项
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'com.a\n' > "$TRIGGER_FILE"
  printf 'com.b\ncom.c\ncom.sys\n' > "$TARGETS_FILE"
  build_trigger_targets
  eq "$(tr '\n' ' ' < "$TARGETS_CACHE" | sed 's/ $//')" "com.b com.c" "trigger targets list"
)

# 4. 多包触发会话：备份、持续清理、退出还原
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'com.a\n' > "$TRIGGER_FILE"
  printf 'com.b\ncom.c\n' > "$TARGETS_FILE"
  mkdata com.b; mkmedia com.b; mkdata com.c; mkdata com.a
  session_begin com.a
  eq "$(count_lines "$MOVED_FILE")" 2 "session moved count"
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "session removes data"
  [ -d "$BACKUP_DIR/com.b/data" ] && ok || bad "session backs up data"
  [ -e "$ADG_SD_BASE/Android/data/com.a" ] && ok || bad "trigger app untouched"

  mkdir -p "$ADG_SD_BASE/Android/data/com.b/junk"
  scan_clean "$TARGETS_CACHE" "$FAILED_FILE" com.a
  [ ! -e "$ADG_SD_BASE/Android/data/com.b/junk" ] && ok || bad "scan removes recreated dir"
  [ -d "$BACKUP_DIR/com.b/data" ] && ok || bad "scan keeps backup"

  session_end
  eq "$(cat "$ADG_SD_BASE/Android/data/com.b/file.txt")" "data-com.b" "session restore data"
  [ -e "$ADG_SD_BASE/Android/media/com.b/m.txt" ] && ok || bad "session restore media"
  [ ! -d "$BACKUP_DIR/com.b" ] && ok || bad "session backup cleaned"
)

# 6. 备份失败绝不删除源数据
( init_env
  ensure_config
  mkdata com.f
  BACKUP_DIR="$T/blocked"
  : > "$BACKUP_DIR"
  : > "$T/moved"; : > "$T/failed"
  if backup_pkg com.f "$T/moved" "$T/failed"; then bad "backup should fail"; else ok; fi
  [ -e "$ADG_SD_BASE/Android/data/com.f/file.txt" ] && ok || bad "failed backup keeps source"
  eq "$(cat "$T/failed")" "com.f" "failed list"
)

# 7. 全局模式：开始备份、扫描清理、关闭还原
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'global\n' > "$MODE_FILE"
  printf '1\n' > "$ENABLED_FILE"
  printf 'com.b\ncom.c\n' > "$TARGETS_FILE"
  mkdata com.b; mkmedia com.b; mkdata com.c
  global_begin
  eq "$(cat "$GLOBAL_ACTIVE" 2>/dev/null)" 1 "global active"
  eq "$(count_lines "$GLOBAL_MOVED")" 2 "global moved"
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "global clears data"
  [ -d "$BACKUP_DIR/com.b/data" ] && ok || bad "global backs up data"

  mkdir -p "$ADG_SD_BASE/Android/data/com.c/junk"
  scan_clean "$GLOBAL_TARGETS_CACHE" "$GLOBAL_FAILED" ""
  [ ! -e "$ADG_SD_BASE/Android/data/com.c/junk" ] && ok || bad "global scan removes recreated"

  global_end
  eq "$(cat "$ADG_SD_BASE/Android/data/com.b/file.txt")" "data-com.b" "global restore data"
  [ ! -e "$GLOBAL_ACTIVE" ] && ok || bad "global inactive"
  [ ! -d "$BACKUP_DIR/com.b" ] && ok || bad "global backup cleaned"
)

# 8. 全局模式新增/移除目标即时生效
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'global\n' > "$MODE_FILE"
  printf '1\n' > "$ENABLED_FILE"
  printf 'com.b\n' > "$TARGETS_FILE"
  mkdata com.b; mkdata com.d
  global_begin
  printf 'com.b\ncom.d\n' > "$TARGETS_FILE"
  global_add_pkg com.d
  eq "$(count_lines "$GLOBAL_MOVED")" 2 "global add moved"
  [ ! -e "$ADG_SD_BASE/Android/data/com.d" ] && ok || bad "global add clears"
  printf 'com.b\n' > "$TARGETS_FILE"
  global_remove_pkg com.d
  eq "$(count_lines "$GLOBAL_MOVED")" 1 "global remove moved"
  [ -e "$ADG_SD_BASE/Android/data/com.d/file.txt" ] && ok || bad "global remove restores"
  global_end
)

# 9. 开机：全局开启时保持清理状态；强制恢复才还原
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'global\n' > "$MODE_FILE"
  printf '1\n' > "$ENABLED_FILE"
  printf 'com.b\n' > "$TARGETS_FILE"
  mkdata com.b
  global_begin
  recover_all
  eq "$(cat "$GLOBAL_ACTIVE" 2>/dev/null)" 1 "boot keeps global active"
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "boot keeps cleared"
  recover_all force
  [ -e "$ADG_SD_BASE/Android/data/com.b/file.txt" ] && ok || bad "force restores global"
  [ ! -e "$GLOBAL_ACTIVE" ] && ok || bad "force clears global state"
)

# 10. 开机：全局关闭时还原
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'global\n' > "$MODE_FILE"
  printf '1\n' > "$ENABLED_FILE"
  printf 'com.b\n' > "$TARGETS_FILE"
  mkdata com.b
  global_begin
  printf '0\n' > "$ENABLED_FILE"
  recover_all
  [ -e "$ADG_SD_BASE/Android/data/com.b/file.txt" ] && ok || bad "disabled boot restores"
)

# 11. 触发应用在前台或后台运行都算触发；进程结束后不再触发
( init_env
  ensure_config
  cp "$(command -v sleep)" "$T/com.test.run" 2>/dev/null || cp /bin/sleep "$T/com.test.run"
  chmod +x "$T/com.test.run"
  "$T/com.test.run" 30 &
  p=$!
  sleep 0.3
  printf 'com.test.run\n' > "$TRIGGER_FILE"
  eq "$(running_triggers)" "com.test.run" "running trigger detected"
  eq "$(running_trigger)" "com.test.run" "running_trigger picks"
  eq "$(pkg_running com.test.run && echo 1)" 1 "pkg_running true"
  kill "$p" 2>/dev/null
  wait "$p" 2>/dev/null
  sleep 0.3
  eq "$(running_triggers)" "" "exited trigger not detected"
  eq "$(running_trigger)" "" "no running trigger"
  eq "$(pkg_running com.test.run && echo 1 || echo 0)" 0 "pkg_running false"
)

# 12. 子进程 pkg:xxx 也算触发应用在运行
( init_env
  ensure_config
  cp "$(command -v sleep)" "$T/com.test.sub:push" 2>/dev/null || cp /bin/sleep "$T/com.test.sub:push"
  chmod +x "$T/com.test.sub:push"
  "$T/com.test.sub:push" 30 &
  p=$!
  sleep 0.3
  printf 'com.test.sub\n' > "$TRIGGER_FILE"
  eq "$(running_trigger)" "com.test.sub" "subprocess counts as running"
  kill "$p" 2>/dev/null
  wait "$p" 2>/dev/null
)

# 13. 手动恢复：会话结束保留备份，立即还原才恢复
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'com.a\n' > "$TRIGGER_FILE"
  printf 'com.b\n' > "$TARGETS_FILE"
  set_restore manual
  mkdata com.b
  session_begin com.a
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "manual session clears"
  eq "$(pending_count)" 0 "manual active no pending"
  session_end
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "manual end keeps moved"
  eq "$(pending_count)" 1 "manual pending after end"
  [ -d "$BACKUP_DIR/com.b" ] && ok || bad "manual backup kept"
  recover_all force
  [ -e "$ADG_SD_BASE/Android/data/com.b/file.txt" ] && ok || bad "force restores manual"
  eq "$(pending_count)" 0 "force clears pending"
)

# 14. 手动恢复：全局关闭后保留备份
( init_env
  ensure_config
  pm_user_apps() { fake_apps; }
  build_excludes() { fake_excludes; }
  printf 'global\n' > "$MODE_FILE"
  printf '1\n' > "$ENABLED_FILE"
  printf 'com.b\n' > "$TARGETS_FILE"
  set_restore manual
  mkdata com.b
  global_begin
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "manual global clears"
  global_end
  [ ! -e "$ADG_SD_BASE/Android/data/com.b" ] && ok || bad "manual global end keeps moved"
  eq "$(pending_count)" 1 "manual global pending"
  [ -e "$GLOBAL_ACTIVE" ] && bad "manual global state cleared" || ok
)

# 15. 恢复方式与间隔校验
( init_env
  ensure_config
  eq "$(get_restore)" auto "default restore auto"
  eq "$(get_interval)" 3 "default interval 3"
  set_restore manual
  eq "$(get_restore)" manual "set restore manual"
  set_restore bad && bad "invalid restore accepted" || ok
  eq "$(get_restore)" manual "invalid restore unchanged"
  set_interval 0
  eq "$(get_interval)" 0 "set interval 0"
  set_interval 30
  eq "$(get_interval)" 30 "set interval 30"
  set_interval 7 && bad "invalid interval accepted" || ok
  eq "$(get_interval)" 30 "invalid interval unchanged"
)

# 16. 强制还原会清除暂停标记
( init_env
  ensure_config
  : > "$STATE_DIR/pause"
  recover_all force
  [ ! -f "$STATE_DIR/pause" ] && ok || bad "pause cleared by force restore"
)

# 17. 自定义路径备份与还原
( init_env
  ensure_config
  mkdir -p "$ADG_SD_BASE/custom/dir"
  printf 'hello\n' > "$ADG_SD_BASE/custom/dir/f.txt"
  printf 'backup\t%s\n' "$ADG_SD_BASE/custom/dir" > "$CUSTOM_FILE"
  custom_apply
  [ ! -e "$ADG_SD_BASE/custom/dir" ] && ok || bad "custom backup moves path"
  eq "$(custom_pending_count)" 1 "custom pending count"
  custom_restore_all
  eq "$(cat "$ADG_SD_BASE/custom/dir/f.txt" 2>/dev/null)" hello "custom restore content"
  eq "$(custom_pending_count)" 0 "custom backup cleared"
)

# 18. 自定义路径永久删除不还原
( init_env
  ensure_config
  mkdir -p "$ADG_SD_BASE/custom/gone"
  printf 'x\n' > "$ADG_SD_BASE/custom/gone/f.txt"
  printf 'delete\t%s\n' "$ADG_SD_BASE/custom/gone" > "$CUSTOM_FILE"
  custom_apply
  [ ! -e "$ADG_SD_BASE/custom/gone" ] && ok || bad "custom delete removes path"
  custom_restore_all
  [ ! -e "$ADG_SD_BASE/custom/gone" ] && ok || bad "custom delete not restored"
  eq "$(custom_pending_count)" 0 "custom delete has no pending"
)

# 19. 自定义路径安全校验
( init_env
  is_safe_custom_path / && bad "root path accepted" || ok
  is_safe_custom_path /data/adb/test && bad "adb path accepted" || ok
  is_safe_custom_path relative/path && bad "relative path accepted" || ok
  is_safe_custom_path /sdcard/demo && ok || bad "normal path rejected"
  is_safe_custom_path /data/data/com.demo && ok || bad "app data path rejected"
)

echo "----------------------------------------"
PASS=$(grep -c '^PASS' "$RESULTS" || true)
FAIL=$(grep -c '^FAIL' "$RESULTS" || true)
grep '^FAIL' "$RESULTS" 2>/dev/null
rm -f "$RESULTS"
echo "PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then echo "ALL_TESTS_PASSED"; else echo "TESTS_FAILED"; exit 1; fi
