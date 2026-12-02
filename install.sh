#!/system/bin/sh
# ============================================================
# Magpie for Android - 安装脚本
# 把包内自带的本体与 Android 版 Bun 放到数据目录，装完即可用。
# 已有本体 / Bun 时不覆盖（避免把用户已经在线更新到的新版本顶回去）。
# ============================================================

MODDIR=${0%/*}
DATA=/data/adb/magpie

# 模块被禁用时不装
[ -f "$MODDIR/disable" ] && exit 0

mkdir -p "$DATA/bin" "$DATA/run" "$DATA/scripts" 2>/dev/null
mkdir -p "$DATA/data/.config/magpie/runtimes/bun/1.4.2" 2>/dev/null

# ---------- 本体 ----------
if [ -f "$MODDIR/bin/magpie" ]; then
  if [ -f "$DATA/bin/magpie" ]; then
    echo "- 已有本体，保留：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  else
    cp -f "$MODDIR/bin/magpie" "$DATA/bin/magpie" 2>/dev/null \
      && echo "- 本体已安装：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  fi
  chmod 755 "$DATA/bin/magpie" 2>/dev/null
fi

# ---------- Android 版 Bun（插件宿主用，glibc 版跑不起来） ----------
BUN_DST="$DATA/data/.config/magpie/runtimes/bun/1.4.2/magpie-bun"
if [ -f "$MODDIR/bun/magpie-bun" ]; then
  if [ -f "$BUN_DST" ]; then
    echo "- 已有 Bun，保留：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  else
    cp -f "$MODDIR/bun/magpie-bun" "$BUN_DST" 2>/dev/null \
      && echo "- Bun 已安装：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  fi
  chmod 755 "$BUN_DST" 2>/dev/null
fi

# ---------- 用户配置：只补缺，不覆盖 ----------
if [ ! -f "$DATA/scripts/magpie.config" ] && [ -f "$MODDIR/scripts/magpie.config" ]; then
  cp -f "$MODDIR/scripts/magpie.config" "$DATA/scripts/magpie.config" 2>/dev/null
  echo "- 已写入默认配置"
fi

# ---------- 清掉只用于安装的载荷，不让它留在模块目录占空间 ----------
rm -rf "$MODDIR/bin" "$MODDIR/bun" 2>/dev/null

echo "- Magpie 安装完成"