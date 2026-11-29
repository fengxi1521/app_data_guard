#!/system/bin/sh
# 生成“包名 -> 应用名”缓存（app_process + 反射，无需额外依赖）

MODDIR="${MODDIR:-/data/adb/modules/app_data_guard}"
. "$MODDIR/scripts/common.sh"

ensure_dirs

DEX="$MODDIR/bin/label.dex"
OUT="$CACHE_DIR/labels.tsv"
ERR="$CACHE_DIR/labels.err"

[ -f "$DEX" ] || exit 1

/system/bin/app_process -Djava.class.path="$DEX" /system/bin LabelDumper > "$OUT.tmp" 2>"$ERR"

if [ -s "$OUT.tmp" ]; then
  mv -f "$OUT.tmp" "$OUT"
  date +%s > "$CACHE_DIR/labels.stamp"
else
  rm -f "$OUT.tmp"
  exit 1
fi
