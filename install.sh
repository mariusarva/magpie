#!/system/bin/sh
# ============================================================
# Magpie for Android - 安装脚本
#
# 1) 把包内自带的本体与 Android 版 Bun 落到 /data/adb/magpie
# 2) 已有本体 / Bun 时不覆盖（不把用户在线更新到的新版本顶回去）
# 3) 载荷保留在模块目录（bin/、bun/），模块文件万一丢失可从这里恢复
# 4) 装完自检关键文件，缺什么写进 install.log
#
# 路径解析：KernelSU / Magisk 安装时会注入 $MODPATH；
# 没有时退回脚本自身所在目录（$0 可能是裸文件名，dirname 才是可靠写法）。
# ============================================================

DATA=/data/adb/magpie

if [ -n "$MODPATH" ] && [ -d "$MODPATH" ]; then
  MODDIR="$MODPATH"
else
  MODDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
fi

# 兜底：还没定位到含 module.prop 的目录，就找脚本自己
if [ ! -f "$MODDIR/module.prop" ]; then
  _d=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
  [ -f "$_d/module.prop" ] && MODDIR="$_d"
fi

LOG="$MODDIR/install.log"

say() {
  echo "$1"
  echo "$(date +'%Y-%m-%d %H:%M:%S') $1" >> "$LOG" 2>/dev/null
}

rm -f "$LOG" 2>/dev/null
say "- 模块目录：$MODDIR"

[ -f "$MODDIR/disable" ] && { say "- 模块已禁用，跳过"; exit 0; }

mkdir -p "$DATA/bin" "$DATA/run" "$DATA/scripts" 2>/dev/null
mkdir -p "$DATA/data/.config/magpie/runtimes/bun/1.4.2" 2>/dev/null

# ---------- 本体 ----------
if [ -f "$MODDIR/bin/magpie" ]; then
  if [ -f "$DATA/bin/magpie" ]; then
    say "- 已有本体，保留：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  else
    cp -f "$MODDIR/bin/magpie" "$DATA/bin/magpie" 2>/dev/null \
      && say "- 本体已安装：$(stat -c %s "$DATA/bin/magpie" 2>/dev/null) 字节"
  fi
  chmod 755 "$DATA/bin/magpie" 2>/dev/null
else
  say "! 包内没有 bin/magpie"
fi

# ---------- Android 版 Bun（插件宿主用，glibc 版跑不起来） ----------
BUN_DST="$DATA/data/.config/magpie/runtimes/bun/1.4.2/magpie-bun"
if [ -f "$MODDIR/bun/magpie-bun" ]; then
  if [ -f "$BUN_DST" ]; then
    say "- 已有 Bun，保留：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  else
    cp -f "$MODDIR/bun/magpie-bun" "$BUN_DST" 2>/dev/null \
      && say "- Bun 已安装：$(stat -c %s "$BUN_DST" 2>/dev/null) 字节"
  fi
  chmod 755 "$BUN_DST" 2>/dev/null
else
  say "! 包内没有 bun/magpie-bun"
fi

# ---------- 用户配置：只补缺，不覆盖 ----------
if [ ! -f "$DATA/scripts/magpie.config" ] && [ -f "$MODDIR/scripts/magpie.config" ]; then
  cp -f "$MODDIR/scripts/magpie.config" "$DATA/scripts/magpie.config" 2>/dev/null
  say "- 已写入默认配置"
fi

# ---------- 安装自检 ----------
MISS=0
for f in module.prop action.sh service.sh uninstall.sh \
         scripts/magpie.service scripts/magpie-cli.sh \
         scripts/status.sh scripts/magpie-update-now.sh \
         scripts/magpie-log-clear.sh webroot/index.html; do
  if [ ! -f "$MODDIR/$f" ]; then
    say "! 缺失：$f"
    MISS=$((MISS + 1))
  fi
done

if [ "$MISS" -eq 0 ]; then
  say "- 关键文件齐全（10/10）"
else
  say "! 共缺 $MISS 个文件，重装或手动补齐后再用"
fi

say "- Magpie 安装完成（版本 $(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)）"