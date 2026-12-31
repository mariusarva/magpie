#!/system/bin/sh
# ============================================================
# fix-magpie-bun.sh — magpie 插件装不上（Bun 起不来）现场修复
#
# 症状:
#   bun add <plugin>: this system can't start the Bun magpie downloaded
#   (bun-linux-aarch64, .../runtimes/bun/<ver>/magpie-bun), though it is there:
#   the build doesn't match this system's C library (glibc or musl).
#   ... fork/exec .../magpie-bun: no such file or directory
#
# 根因: magpie 追最新版时会下官方 glibc 构建, Android 是 bionic,
#       execve 找不到 /lib/ld-linux-aarch64.so.1 → ENOENT → 插件装不上。
#
# 做法: 从设备上已有的 Android 版 Bun（模块自带 bun/ 或 runtimes/）里挑一份
#       真能跑起来的, 落位到 magpie 自查找用的 .cache/magpie/bun/<ver>/,
#       把跑不起来的坏缓存挪开, 重启网关并验证 MAGPIE_BUN 注入成功。
#
# 用法: su -c sh /sdcard/fix-magpie-bun.sh
# ============================================================

set -u

say() { echo "$*"; }

# ---------- 定位模块目录 ----------
# 优先按脚本自身位置（脚本就在模块根目录），再试 MAGPIE_ROOT 与常见落点
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
MP=""
for d in "${MAGPIE_ROOT:-}" "$SELF_DIR" /data/adb/modules/magpie \
         /data/adb/fta-magpie /data/local/tmp/fta-magpie /data/local/tmp/eta-magpie; do
  [ -n "$d" ] || continue
  [ -d "$d/data" ] || continue
  [ -x "$d/bin/magpie" ] || continue
  MP="$d"
  break
done
if [ -z "$MP" ]; then
  say "× 没找到 magpie 目录（试过脚本目录、MAGPIE_ROOT、/data/adb/modules/magpie、/data/adb/fta-magpie、/data/local/tmp/fta-magpie）"
  say "  → 先确认模块已装, 或用 MAGPIE_ROOT=/你的/magpie 根目录 重跑"
  exit 1
fi
say "magpie 根目录: $MP"

# ---------- 判断一份 bun 能不能真跑 ----------
bun_version() {
  [ -f "$1" ] || return 1
  [ -x "$1" ] || return 1
  _bv=$("$1" --version 2>/dev/null | head -1 | tr -d ' \r')
  case "$_bv" in
    [0-9]*.[0-9]*.[0-9]*) echo "${_bv%%+*}"; return 0 ;;
  esac
  return 1
}

# ---------- 挑可用的 bun ----------
BUN=""
VER=""
for _c in "$MP/bun/magpie-bun" \
          "$MP/data/.config/magpie/runtimes/bun"/*/magpie-bun \
          "$MP/data/.cache/magpie/bun"/*/magpie-bun; do
  [ -n "$_c" ] || continue
  _v=$(bun_version "$_c") || continue
  BUN="$_c"; VER="$_v"
  break
done

if [ -z "$BUN" ]; then
  say "× 设备上没有任何能跑的 Android 版 Bun"
  say "  → 重装最新模块（包内有 bun/magpie-bun, 是 bionic 构建）"
  say "  → 不要放官方 bun-linux-aarch64 / -musl, 两个在 Android 上都起不来"
  exit 1
fi
say "可用 Bun: $BUN  (--version = $VER)"

# ---------- 落位到 magpie 自查找目录 ----------
CACHE_DIR="$MP/data/.cache/magpie/bun/$VER"
mkdir -p "$CACHE_DIR" 2>/dev/null || { say "× 建不了 $CACHE_DIR"; exit 1; }

if [ -x "$CACHE_DIR/magpie-bun" ] && bun_version "$CACHE_DIR/magpie-bun" >/dev/null; then
  say "缓存已是可用版本: $CACHE_DIR/magpie-bun"
else
  ln -sfn "$BUN" "$CACHE_DIR/magpie-bun" 2>/dev/null ||
    cp -f "$BUN" "$CACHE_DIR/magpie-bun" 2>/dev/null
  if bun_version "$CACHE_DIR/magpie-bun" >/dev/null; then
    say "已落位: $CACHE_DIR/magpie-bun → $BUN"
  else
    cp -f "$BUN" "$CACHE_DIR/magpie-bun" 2>/dev/null
    if bun_version "$CACHE_DIR/magpie-bun" >/dev/null; then
      say "已落位（复制）: $CACHE_DIR/magpie-bun"
    else
      say "× 落位失败: $CACHE_DIR/magpie-bun 起不来"
      exit 1
    fi
  fi
fi
chmod 755 "$CACHE_DIR/magpie-bun" 2>/dev/null

# ---------- 挪走跑不起来的旧缓存（glibc 构建） ----------
for _d in "$MP/data/.cache/magpie/bun"/*; do
  [ -d "$_d" ] || continue
  case "$_d" in
    */install-cache|"$CACHE_DIR") continue ;;
    *.bad.*|*.glibc-bak.*) continue ;;
  esac
  if bun_version "$_d/magpie-bun" >/dev/null; then
    continue
  fi
  _bak="$_d.glibc-bak.$(date +%Y%m%d%H%M%S)"
  mv "$_d" "$_bak" 2>/dev/null && say "挪走不可用缓存: $_d → $_bak"
done

# ---------- 重启网关 ----------
SVC="$MP/scripts/magpie.service"
if [ -f "$SVC" ]; then
  say "重启网关…"
  sh "$SVC" restart >/dev/null 2>&1 || sh "$SVC" start >/dev/null 2>&1
  sleep 6
fi

# ---------- 验证 ----------
PID=$(cat "$MP/run/magpie.pid" 2>/dev/null)
if [ -z "$PID" ]; then
  PID=$(pidof magpie 2>/dev/null | awk '{print $1}')
fi
if [ -z "$PID" ]; then
  say "! 网关没起来, 手动看日志: $MP/run/magpie.log"
else
  say "网关 PID: $PID"
  _env=$(timeout 2 /system/bin/toybox tr '\0' '\n' < "/proc/$PID/environ" 2>/dev/null | grep '^MAGPIE_BUN=')
  case "$_env" in
    *"$MP"*) say "✓ $_env" ;;
    "") say "! 网关环境里没有 MAGPIE_BUN（服务脚本可能仍是只查 .cache 的旧版）"
        say "  → 重装最新模块, 或用 sh $SVC restart 再验证一次" ;;
    *)  say "! 读到的是另一套 magpie 的进程 ($_env), 不是本次修的 $MP"
        say "  → 看 $MP/run/magpie.log 确认这套是否已起" ;;
  esac
fi

# 插件宿主进程: 跑的是哪份 bun
HOST_PID=""
for _p in /proc/[0-9]*; do
  case "$(readlink "$_p/exe" 2>/dev/null)" in
    *magpie-bun*) HOST_PID="$HOST_PID ${_p#/proc/}" ;;
  esac
done
[ -n "$HOST_PID" ] && say "插件宿主进程 PID:$HOST_PID（跑的是 magpie-bun）"

say ""
say "结论: 现在回到 magpie 网页端重装一次插件。"
say "      仍失败就把这段输出和 $MP/run/magpie.log 末尾 30 行发出来。"
