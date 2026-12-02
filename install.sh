#!/system/bin/sh
# ============================================================
# Magpie for Android - 安装脚本
#
# 关键：KernelSU / Magisk 不会把 zip 里的文件全解出来，只提取
#   module.prop、install.sh、uninstall.sh 到 $TMPDIR 然后执行本脚本。
#   模块文件（scripts/、webroot/、bin/、bun/）必须由这里自己从 $ZIPFILE 解压，
#   否则装完模块目录里只有那三个文件 —— 这就是一直"缺文件"的原因。
#
# 步骤：
#   1) 定位安装目标目录（本次落点是 /data/adb/modules_update/<id>）
#   2) 从 $ZIPFILE 解压全部模块文件到目标目录
#   3) 把本体与 Bun 复制到 /data/adb/magpie（已有则保留）
#   4) 自检关键文件并写 install.log
# ============================================================

MODID=magpie
DATA=/data/adb/magpie

# ---------- 1. 目标目录 ----------
TARGET=""
if [ -f "/data/adb/modules_update/$MODID/module.prop" ]; then
  TARGET="/data/adb/modules_update/$MODID"          # 安装中：这是本次要写入的
else
  for c in "$MODPATH" "/data/adb/modules/$MODID"; do
    [ -n "$c" ] && [ -f "$c/module.prop" ] && { TARGET="$c"; break; }
  done
fi

if [ -z "$TARGET" ]; then
  echo "! 找不到安装目标目录（MODPATH=$MODPATH）"
  exit 1
fi

LOG="$TARGET/install.log"
rm -f "$LOG" 2>/dev/null

say() {
  echo "$1"
  echo "$(date +'%Y-%m-%d %H:%M:%S') $1" >> "$LOG" 2>/dev/null
}

say "- 目标目录：$TARGET"
say "- ZIPFILE：${ZIPFILE:-（未提供）}"

[ -f "$TARGET/disable" ] && { say "- 模块已禁用，跳过"; exit 0; }

# ---------- 2. 从 zip 解压模块文件 ----------
if [ -n "$ZIPFILE" ] && [ -f "$ZIPFILE" ]; then
  mkdir -p "$TARGET" 2>/dev/null
  if unzip -o -q "$ZIPFILE" -d "$TARGET" 2>/dev/null; then
    say "- 已从 zip 解压模块文件"
  else
    say "! 解压失败（$ZIPFILE）"
  fi
else
  say "! 没有拿到 ZIPFILE，跳过解压"
fi

# ---------- 3. 载荷落到数据目录 ----------
mkdir -p "$DATA/bin" "$DATA/run" "$DATA/scripts" 2>/dev/null
mkdir -p "$DATA/data/.config/magpie/runtimes/bun/1.4.2" 2>/dev/null

if [ -f "$TARGET/bin/magpie" ]; then
  if [ -f "$DATA/bin/magpie" ]; then
    say "- 已有本体，保留：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  else
    cp -f "$TARGET/bin/magpie" "$DATA/bin/magpie" 2>/dev/null \
      && say "- 本体已安装：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  fi
  chmod 755 "$DATA/bin/magpie" 2>/dev/null
fi

BUN_DST="$DATA/data/.config/magpie/runtimes/bun/1.4.2/magpie-bun"
if [ -f "$TARGET/bun/magpie-bun" ]; then
  if [ -f "$BUN_DST" ]; then
    say "- 已有 Bun，保留：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  else
    cp -f "$TARGET/bun/magpie-bun" "$BUN_DST" 2>/dev/null \
      && say "- Bun 已安装：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  fi
  chmod 755 "$BUN_DST" 2>/dev/null
fi

# ---------- 4. 用户配置：只补缺 ----------
if [ ! -f "$DATA/scripts/magpie.config" ] && [ -f "$TARGET/scripts/magpie.config" ]; then
  cp -f "$TARGET/scripts/magpie.config" "$DATA/scripts/magpie.config" 2>/dev/null
  say "- 已写入默认配置"
fi

# ---------- 5. 自检 ----------
MISS=0
for f in module.prop action.sh service.sh uninstall.sh \
         scripts/magpie.service scripts/magpie-cli.sh \
         scripts/status.sh scripts/magpie-update-now.sh \
         scripts/magpie-log-clear.sh webroot/index.html; do
  if [ ! -f "$TARGET/$f" ]; then
    say "! 缺失：$f"
    MISS=$((MISS + 1))
  fi
done

if [ "$MISS" -eq 0 ]; then
  say "- 关键文件齐全（10/10）"
else
  say "! 共缺 $MISS 个文件"
fi

say "- Magpie 安装完成（版本 $(grep '^version=' "$TARGET/module.prop" 2>/dev/null | cut -d= -f2)）"