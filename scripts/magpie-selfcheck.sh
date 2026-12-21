#!/system/bin/sh
# ============================================================
# magpie-selfcheck.sh —— 插件装不上时, 把真正的错暴露出来
#
# 为什么需要它:
#   WebUI 点「安装」失败时, 报错只出现在浏览器里, magpie 不写日志;
#   面板「日志」页又只是服务启停时的快照。结果就是"装不上"永远查不到原因。
#   这里在真机上把整条链路跑一遍 (bun 能不能起 / 证书 / DNS / 真装一个包),
#   每一步的原始输出都写进 magpie.log, 面板「日志」页直接能看。
#
# 用法
#   sh magpie-selfcheck.sh              跑一次, 已通过则跳过
#   sh magpie-selfcheck.sh --force      强制重跑 (点 [执行] 时用的就是这个)
#   sh magpie-selfcheck.sh --pkg NAME   换一个包试装 (默认 tools-calc)
#   sh magpie-selfcheck.sh --auto       开机时调用, 已通过则静默跳过
#
# 退出码: 0 全绿 / 1 有问题
# ============================================================

# 模块目录: 从脚本自身位置推导（scripts/ 的上一级），装到任意文件夹都能跑
MODDIR=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi
CONF="$MODDIR/scripts/magpie.config"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF" 2>/dev/null

MP=${magpie_path:-}
if [ -z "$MP" ] || [ ! -d "$MP" ]; then
  if [ -d /data/adb/magpie/data ]; then MP=/data/adb/magpie; else MP=$MODDIR; fi
fi
RUN="$MP/run"
OUT="$RUN/selfcheck.txt"
LOG="$RUN/magpie.log"
OKMARK="$RUN/selfcheck.ok"
PKG="@magpie-community/tools-calc"
FORCE=0
QUIET=0

while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1 ;;
    --auto)  QUIET=1 ;;
    --quiet) QUIET=1 ;;
    --pkg)   shift; [ -n "$1" ] && PKG="$1" ;;
  esac
  shift
done

mkdir -p "$RUN" 2>/dev/null

if [ "$FORCE" = 0 ] && [ -f "$OKMARK" ]; then
  [ "$QUIET" = 1 ] || echo "自检已通过 ($(cat "$OKMARK" 2>/dev/null)), 加 --force 重跑"
  exit 0
fi

_out() {
  printf '%s\n' "$1" >> "$OUT" 2>/dev/null
  printf '[自检] %s\n' "$1" >> "$LOG" 2>/dev/null
  [ "$QUIET" = 1 ] || printf '%s\n' "$1"
}

# 超时执行: _to 秒数 输出文件 命令...
_to() {
  _secs=$1; _of=$2; shift 2
  : > "$_of" 2>/dev/null
  "$@" >"$_of" 2>&1 &
  _pid=$!
  ( sleep "$_secs"; kill -9 "$_pid" 2>/dev/null ) >/dev/null 2>&1 &
  _wp=$!
  wait "$_pid" 2>/dev/null
  _rc=$?
  kill -9 "$_wp" 2>/dev/null
  return $_rc
}

BAD=0

# ---------- 环境 (与 magpie serve 收到的一致) ----------
# v2.4: 与 magpie.service 同一套顺序, 只接受能真跑起来的 Android 版 Bun
# (glibc 版文件同样存在, execve 却回 ENOENT —— 光看文件在不在会误判)
_bun=""
for _cand in "${MAGPIE_BUN:-}" \
             "$MP/data/.config/magpie/runtimes/bun"/*/magpie-bun \
             "$MP/bun/magpie-bun" \
             "$MP/data/.cache/magpie/bun"/*/magpie-bun; do
  [ -n "$_cand" ] || continue
  [ -f "$_cand" ] && [ -x "$_cand" ] || continue
  _v=$("$_cand" --version 2>/dev/null | head -1 | tr -d ' \r')
  case "$_v" in
    [0-9]*.[0-9]*.[0-9]*) _bun="$_cand"; break ;;
  esac
done
export HOME="$MP/data" MAGPIE_HOME="$MP/data" TMPDIR="$RUN"
case "$_bun" in */.config/magpie/runtimes/bun/*) BUNROOT=$(dirname "$(dirname "$_bun")") ;; *) BUNROOT="$MP/data/.cache/magpie/bun" ;; esac; export BUN_INSTALL_CACHE_DIR="$BUNROOT/install-cache"
CA="$MP/data/certs/ca-bundle.crt"
if [ -s "$CA" ]; then
  export SSL_CERT_FILE="$CA" NODE_EXTRA_CA_CERTS="$CA"
fi
export NODE_USE_SYSTEM_CA=1
[ -n "$_bun" ] && export MAGPIE_BUN="$_bun"
[ -d /data/local/tmp ] || mkdir -p /data/local/tmp 2>/dev/null

_out "===== 自检 $(date +'%m-%d %H:%M:%S') ====="

# ---------- 1. bun 在不在、能不能起 ----------
if [ -z "$_bun" ] || [ ! -x "$_bun" ]; then
  _out "× 找不到 Android 版 Bun (${_bun:-空})"
  _out "  → 重装模块, install 时要把它拷进 $MP/data/.cache/magpie/bun/"
  _out "结论: bun 缺失, 插件装不上"
  exit 1
fi
_out "bun: $_bun"
_ver=$("$_bun" --version 2>&1 | head -1)
case "$_ver" in
  [0-9]*.[0-9]*.[0-9]*) _out "bun --version: $_ver" ;;
  *) BAD=1; _out "× bun 起不来: $_ver" ;;
esac

# ---------- 2. CA 证书 ----------
if [ -s "$CA" ]; then
  _out "CA 证书: $(grep -c 'BEGIN CERTIFICATE' "$CA" 2>/dev/null) 个"
else
  BAD=1
  _out "× CA 证书包缺失 ($CA), HTTPS 一定验不过"
fi

# ---------- 3. resolv.conf 注入情况 ----------
_dns=$(sed -n 's/^nameserver //p' "$RUN/etc_seed/resolv.conf" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')
[ -n "$_dns" ] && _out "resolv.conf: $_dns" || { BAD=1; _out "× resolv.conf 没生成, DNS 会失败"; }

# ---------- 4. bun 能不能解析 + 走 HTTPS ----------
# 三个源各探一次: 官方 npm (bun add 走它)、npmmirror (国内镜像, 可切换到它)、
# GitHub raw (社区包的 dist 分支兜底走它)。
JS="$RUN/selfcheck-net.mjs"
cat > "$JS" <<'EOF'
const targets = [
  ["npm", "https://registry.npmjs.org/-/ping"],
  ["npmmirror", "https://registry.npmmirror.com/-/ping"],
  ["github", "https://raw.githubusercontent.com/magpie-community/plugins/dist/index.json"],
];
for (const [name, url] of targets) {
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), 12000);
  try {
    const r = await fetch(url, { signal: ctl.signal, headers: { range: "bytes=0-1" } });
    console.log(`PROBE ${name} HTTP ${r.status}`);
  } catch (e) {
    console.log(`PROBE ${name} ERR ${e && e.message ? e.message : e}`);
  }
  clearTimeout(t);
}
EOF
_to 60 "$RUN/sc-net.out" "$_bun" "$JS"
while IFS= read -r _l; do
  case "$_l" in
    "PROBE "*)
      _n=$(echo "$_l" | awk '{print $2}')
      _r=$(echo "$_l" | cut -d' ' -f3-)
      case "$_r" in
        "HTTP "*) _out "  $_n: $_r" ;;
        *)
          # 只有官方 npm 不通才算致命 (bun add 走它); 镜像/GitHub 不通只作参考
          [ "$_n" = "npm" ] && BAD=1
          _out "  × $_n: $_r"
          ;;
      esac
      ;;
  esac
done < "$RUN/sc-net.out" 2>/dev/null

# ---------- 5. 真装一个包 (与市场点「安装」同一条命令) ----------
_tmp="$RUN/selfcheck-add"
rm -rf "$_tmp" 2>/dev/null
mkdir -p "$_tmp" 2>/dev/null
printf '{\n  "name": "magpie-selfcheck",\n  "private": true\n}\n' > "$_tmp/package.json"
( cd "$_tmp" && _to 120 "$RUN/sc-add.out" "$_bun" add --ignore-scripts "$PKG" )
_rc=$?
if [ "$_rc" = 0 ]; then
  _out "bun add $PKG: 成功"
else
  BAD=1
  _out "× bun add $PKG 失败 (rc=$_rc):"
  tail -n 8 "$RUN/sc-add.out" 2>/dev/null | while IFS= read -r _l; do
    [ -n "$_l" ] && _out "   $_l"
  done
fi
rm -rf "$_tmp" 2>/dev/null

# ---------- 结论 ----------
if [ "$BAD" = 0 ]; then
  # v0.7.4: 把本体版本也写进标记。只记 bun 路径的话，本体升级后自检结论
  # 永远停在旧版本，看不出新本体是否也能装插件。
  _bv=$(HOME="$MP/data" "$MP/bin/magpie" --version 2>/dev/null | sed -n 's/^magpie \([0-9][0-9.]*\).*/\1/p' | head -1)
  echo "ok $(date +'%Y-%m-%d %H:%M:%S') bin=${_bv:-?} $_bun" > "$OKMARK" 2>/dev/null
  _out "结论: 全部正常, 插件安装链路可用"
  exit 0
fi
rm -f "$OKMARK" 2>/dev/null
_out "结论: 带 × 的那行就是装不上的原因"
exit 1
