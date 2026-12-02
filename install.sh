#!/system/bin/sh
# ============================================================
# Magpie for Android - 安装脚本
#
# 两个前提，缺一个就装不成：
#
# 1) KernelSU 安装模块时不做全量解压，只把 module.prop / install.sh /
#    uninstall.sh 抽到 $TMPDIR 然后执行本脚本。模块文件必须自己从
#    $ZIPFILE 解压。（ksud 里的原文：
#      unzip -oj "$ZIPFILE" module.prop install.sh uninstall.sh 'common/*' -d $TMPDIR）
#
# 2) KSU 会把 /data/adb/modules_update/<id> 整体替换到 /data/adb/modules/<id>。
#    所以解压必须落到 modules_update/<id>，否则装完那一刻文件齐全，
#    下一次应用更新 / 重启又会被那份"只有三个文件"的暂存目录覆盖回去。
#    这里两个目录都解压，谁被采用都是完整的。
# ============================================================

MODID=magpie
DATA=/data/adb/magpie
UP="/data/adb/modules_update/$MODID"
LIVE="/data/adb/modules/$MODID"

LOG="$UP/install.log"

say() {
  echo "$1"
  { [ -d "$UP" ] && echo "$(date +'%Y-%m-%d %H:%M:%S') $1" >> "$UP/install.log"; } 2>/dev/null
  { [ -d "$LIVE" ] && echo "$(date +'%Y-%m-%d %H:%M:%S') $1" >> "$LIVE/install.log"; } 2>/dev/null
}

rm -f "$UP/install.log" "$LIVE/install.log" 2>/dev/null

# ---------- 1. 解压到两个目录 ----------
if [ -n "$ZIPFILE" ] && [ -f "$ZIPFILE" ]; then
  for t in "$UP" "$LIVE"; do
    mkdir -p "$t" 2>/dev/null
    if unzip -o -q "$ZIPFILE" -d "$t" 2>/dev/null; then
      say "- 已解压到 $t"
    else
      say "! 解压失败：$t"
    fi
  done
else
  say "! 没有拿到 ZIPFILE（$ZIPFILE），跳过解压"
fi

# ---------- 2. 载荷落到数据目录 ----------
mkdir -p "$DATA/bin" "$DATA/run" "$DATA/scripts" 2>/dev/null
mkdir -p "$DATA/data/.config/magpie/runtimes/bun/1.4.2" 2>/dev/null

SRC_BIN=""
[ -f "$UP/bin/magpie" ] && SRC_BIN="$UP/bin/magpie"
[ -z "$SRC_BIN" ] && [ -f "$LIVE/bin/magpie" ] && SRC_BIN="$LIVE/bin/magpie"

if [ -n "$SRC_BIN" ]; then
  if [ -f "$DATA/bin/magpie" ]; then
    say "- 已有本体，保留：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  else
    cp -f "$SRC_BIN" "$DATA/bin/magpie" 2>/dev/null \
      && say "- 本体已安装：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  fi
  chmod 755 "$DATA/bin/magpie" 2>/dev/null
fi

SRC_BUN=""
[ -f "$UP/bun/magpie-bun" ] && SRC_BUN="$UP/bun/magpie-bun"
[ -z "$SRC_BUN" ] && [ -f "$LIVE/bun/magpie-bun" ] && SRC_BUN="$LIVE/bun/magpie-bun"

BUN_DST="$DATA/data/.config/magpie/runtimes/bun/1.4.2/magpie-bun"
if [ -n "$SRC_BUN" ]; then
  if [ -f "$BUN_DST" ]; then
    say "- 已有 Bun，保留：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  else
    cp -f "$SRC_BUN" "$BUN_DST" 2>/dev/null \
      && say "- Bun 已安装：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  fi
  chmod 755 "$BUN_DST" 2>/dev/null
fi

# ---------- 3. 用户配置：只补缺 ----------
if [ ! -f "$DATA/scripts/magpie.config" ]; then
  for c in "$UP/scripts/magpie.config" "$LIVE/scripts/magpie.config"; do
    [ -f "$c" ] && cp -f "$c" "$DATA/scripts/magpie.config" 2>/dev/null && \
      say "- 已写入默认配置" && break
  done
fi

# ---------- 4. 骨架备份：供 service.sh 开机自愈 ----------
CHECK="$UP"
[ -f "$UP/action.sh" ] || CHECK="$LIVE"

BAK="$DATA/module-backup"
rm -rf "$BAK" 2>/dev/null
mkdir -p "$BAK" 2>/dev/null
for f in action.sh service.sh uninstall.sh module.prop install.sh; do
  [ -f "$CHECK/$f" ] && cp -f "$CHECK/$f" "$BAK/$f" 2>/dev/null
done
for d in scripts webroot; do
  [ -d "$CHECK/$d" ] && cp -a "$CHECK/$d" "$BAK/$d" 2>/dev/null
done
if [ -f "$BAK/action.sh" ] && [ -f "$BAK/webroot/index.html" ]; then
  say "- 骨架已备份到 $BAK（供开机自愈）"
else
  say "! 骨架备份不完整"
fi

# ---------- 5. 自检 ----------
MISS=0
for f in module.prop action.sh service.sh uninstall.sh \
         scripts/magpie.service scripts/magpie-cli.sh \
         scripts/status.sh scripts/magpie-update-now.sh \
         scripts/magpie-log-clear.sh webroot/index.html bin/magpie bun/magpie-bun; do
  [ -f "$CHECK/$f" ] || { say "! 缺失：$f"; MISS=$((MISS + 1)); }
done

if [ "$MISS" -eq 0 ]; then
  say "- 关键文件齐全（12/12）@ $CHECK"
else
  say "! 共缺 $MISS 个文件 @ $CHECK"
fi

say "- Magpie 安装完成（版本 $(grep '^version=' "$CHECK/module.prop" 2>/dev/null | cut -d= -f2)）"