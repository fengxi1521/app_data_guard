#!/usr/bin/env bash
# 触发式多应用会话的脚本级测试（不依赖 Android 设备）
set -u

MOD=/workspace/app_data_guard
ROOT=$(mktemp -d /tmp/adg_test.XXXXXX)
export MODDIR="$MOD"
export ADG_DATA_DIR="$ROOT/data"
export ADG_SD_BASE="$ROOT/sd"
export PATH="$ROOT/bin:$PATH"

mkdir -p "$ROOT/bin" "$ADG_SD_BASE/Android/data" "$ADG_SD_BASE/Android/media"
cat > "$ROOT/bin/cmd" <<'EOF'
#!/bin/sh
case "$*" in
  *resolve-activity*) echo "com.test.home/.Main" ;;
  *) echo "" ;;
esac
EOF
cat > "$ROOT/bin/settings" <<'EOF'
#!/bin/sh
echo "com.test.ime/com.test.ime.Service"
EOF
cat > "$ROOT/bin/ime" <<'EOF'
#!/bin/sh
echo "com.test.ime/com.test.ime.Service"
EOF
chmod +x "$ROOT/bin/"*

. "$MOD/scripts/common.sh"

# 测试只关心用户应用集合
pm_user_apps() {
  printf '%s\n' com.test.trigger com.test.home com.test.ime com.test.a com.test.b com.test.c | sort -u
}

PASS=0
FAIL=0
check() { # $1=描述 $2=期望 $3=实际
  if [ "$2" = "$3" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $1 (expected=[$2] actual=[$3])"
  fi
}
check_file() { # $1=描述 $2=路径 $3=期望内容
  check "$1" "$3" "$(cat "$2" 2>/dev/null)"
}
exists() { [ -e "$1" ] && echo yes || echo no; }

mkapp() { # $1=包名 $2=内容
  mkdir -p "$ADG_SD_BASE/Android/data/$1" "$ADG_SD_BASE/Android/media/$1"
  echo "$2" > "$ADG_SD_BASE/Android/data/$1/file.txt"
  echo "$2" > "$ADG_SD_BASE/Android/media/$1/media.txt"
}

ensure_dirs
printf 'com.old\n' > "$CONFIG_DIR/watched"
ensure_config
check "旧 watched 归档" "yes" "$(exists "$CONFIG_DIR/watched.v1.bak")"

printf 'com.test.trigger\n' > "$TRIGGER_FILE"
printf 'global\n' > "$MODE_FILE"
: > "$TARGETS_FILE"
rm -f "$EXCLUDES_CACHE" "$EXCLUDES_STAMP"

mkapp com.test.trigger T
mkapp com.test.home H
mkapp com.test.ime I
mkapp com.test.a A
mkapp com.test.b B

# 全局模式目标集合
build_targets
check "全局目标集合" "com.test.a
com.test.b
com.test.c" "$(cat "$TARGETS_CACHE")"
check "桌面被排除" "1" "$(grep -cx 'com.test.home' "$EXCLUDES_CACHE")"
check "输入法被排除" "1" "$(grep -cx 'com.test.ime' "$EXCLUDES_CACHE")"
check "触发应用被排除" "1" "$(grep -cx 'com.test.trigger' "$EXCLUDES_CACHE")"

# 会话开始：备份 a、b（c 无目录）
session_begin com.test.trigger
check "会话触发应用" "com.test.trigger" "$(get_session_trigger)"
check "已备份数量" "2" "$(count_lines "$MOVED_FILE")"
check "a 已移走" "no" "$(exists "$ADG_SD_BASE/Android/data/com.test.a")"
check "b 的 media 已移走" "no" "$(exists "$ADG_SD_BASE/Android/media/com.test.b")"
check "a 备份内容" "A" "$(cat "$BACKUP_DIR/com.test.a/data/file.txt" 2>/dev/null)"
check "触发应用保留" "yes" "$(exists "$ADG_SD_BASE/Android/data/com.test.trigger")"
check "桌面保留" "yes" "$(exists "$ADG_SD_BASE/Android/data/com.test.home")"
check "输入法保留" "yes" "$(exists "$ADG_SD_BASE/Android/data/com.test.ime")"

# 会话期间应用重建目录 → 扫描删除
mkdir -p "$ADG_SD_BASE/Android/data/com.test.a"
echo new > "$ADG_SD_BASE/Android/data/com.test.a/new.txt"
scan_clean
check "重建目录被清理" "no" "$(exists "$ADG_SD_BASE/Android/data/com.test.a")"
check "触发应用不受扫描影响" "yes" "$(exists "$ADG_SD_BASE/Android/data/com.test.trigger")"

# 结束会话：还原
session_end
check "a 已还原" "A" "$(cat "$ADG_SD_BASE/Android/data/com.test.a/file.txt" 2>/dev/null)"
check "b media 已还原" "B" "$(cat "$ADG_SD_BASE/Android/media/com.test.b/media.txt" 2>/dev/null)"
check "会话文件已清空" "no" "$(exists "$SESSION_TRIGGER_FILE")"
check "备份目录已清空" "0" "$(ls -1 "$BACKUP_DIR" 2>/dev/null | wc -l | tr -d ' ')"

# 指定模式：只清理 b
printf 'list\n' > "$MODE_FILE"
printf 'com.test.b\ncom.test.trigger\n' > "$TARGETS_FILE"
build_targets
check "指定模式目标" "com.test.b" "$(cat "$TARGETS_CACHE")"
mkdir -p "$ADG_SD_BASE/Android/data/com.test.a"
echo A2 > "$ADG_SD_BASE/Android/data/com.test.a/file.txt"
session_begin com.test.trigger
check "指定模式下 a 不受影响" "A2" "$(cat "$ADG_SD_BASE/Android/data/com.test.a/file.txt" 2>/dev/null)"
check "指定模式下 b 被移走" "no" "$(exists "$ADG_SD_BASE/Android/data/com.test.b")"
session_end
check "指定模式下 b 已还原" "B" "$(cat "$ADG_SD_BASE/Android/data/com.test.b/file.txt" 2>/dev/null)"

# 备份失败：源目录绝不删除
eval "$(declare -f move_aside | sed '1s/^move_aside/_orig_move_aside/')"
move_aside() {
  if [ "$1" = "com.test.fail" ]; then return 1; fi
  _orig_move_aside "$@"
}
printf 'list\n' > "$MODE_FILE"
printf 'com.test.fail\n' > "$TARGETS_FILE"
mkapp com.test.fail F
session_begin com.test.trigger
check "失败包源目录保留" "yes" "$(exists "$ADG_SD_BASE/Android/data/com.test.fail")"
check "失败包未计入 moved" "0" "$(grep -cx 'com.test.fail' "$MOVED_FILE" 2>/dev/null || echo 0)"
check "失败包计入 failed" "1" "$(grep -cx 'com.test.fail' "$FAILED_FILE" 2>/dev/null || echo 0)"
scan_clean
check "失败包不被扫描删除" "yes" "$(exists "$ADG_SD_BASE/Android/data/com.test.fail")"
session_end

# 遗留备份恢复
mkdir -p "$BACKUP_DIR/com.test.x/data"
echo X > "$BACKUP_DIR/com.test.x/data/file.txt"
recover_all
check "开机恢复遗留备份" "X" "$(cat "$ADG_SD_BASE/Android/data/com.test.x/file.txt" 2>/dev/null)"

echo "----------------------------------------"
echo "PASS=$PASS FAIL=$FAIL"
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ] && echo ALL_TESTS_PASSED && exit 0 || exit 1
