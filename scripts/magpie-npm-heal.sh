#!/system/bin/sh
# ============================================================
# magpie-npm-heal.sh —— 修复插件市场「全是即将上线」
#
# 根因
#   magpie 把 npm 元数据缓存在 $magpie_path/data/.cache/magpie/plugin-npm.json。
#   查 npm 失败时（开机 DNS 未就绪 / 超时 / 限流）结果被写成
#     "包名":{"info":{"weekly":0},"at":"..."}
#   这种「没有 version」的负面结果不会自动重试，会被长期复用。
#   前端判定按钮文案的条件是
#     if (listed && !listed.github && !listed.npm?.version) -> "Coming soon"
#   所以缓存里没有 version，插件就永远显示「即将上线」。
#   而 /api/plugins/npm 一次查 60+ 个包时有 8 秒硬超时，必然只成功一部分，
#   剩下的又写成 weekly:0 —— 一次网络抖动就把市场整片钉死。
#
# 做法
#   不做 JSON 编辑（Android 上没有 jq/python3，sed/awk 切 JSON 不可靠，
#   包名含 '/' 时整段 sed 会产生重复键并截断文件）。
#   改为「健康基线整文件替换」：
#     · scripts/npm-cache-seed.json = 69 条健康缓存，全部带 version
#       npm 上确实查不到的几个社区包用内置版本表回填；
#       所有条目的 at 统一写成 +365 天，让服务视为新鲜，
#       否则一启动就全量重查，8 秒超时必然又把缓存毒化一遍。
#     · 缓存不健康 → 用 seed 覆盖 → 重启服务
#
# 用法
#   sh magpie-npm-heal.sh            检测并按需修复（推荐）
#   sh magpie-npm-heal.sh --preseed  只修缓存文件，不重启（开机前调用）
#   sh magpie-npm-heal.sh --status   只打印统计
#   sh magpie-npm-heal.sh --quiet    静默
#
# 退出码: 0 正常 / 1 修完仍不健康
# ============================================================

SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
MODDIR=$(dirname "$SELF_DIR")
if [ ! -f "$MODDIR/module.prop" ]; then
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
CACHE="$MP/data/.cache/magpie/plugin-npm.json"
SEED="$SELF_DIR/npm-cache-seed.json"
KEYFILE="$MP/data/web.key"
SVC="$SELF_DIR/magpie.service"

PORT=${MAGPIE_WEB_ADDR##*:}
[ -n "$PORT" ] || PORT=3430

PRESEED=0
STATUS_ONLY=0
QUIET=0
for a in "$@"; do
  case "$a" in
    --preseed) PRESEED=1 ;;
    --status)  STATUS_ONLY=1 ;;
    --quiet)   QUIET=1 ;;
    --help|-h) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  esac
done
say() { [ "$QUIET" = 1 ] || echo "$1"; }

# ---------- 缓存健康判定（只 grep 计数，不改写）----------
cache_ver() { grep -o '"version":"' "$1" 2>/dev/null | wc -l | tr -d ' '; }
cache_bad() { grep -o '"info":{"weekly":0}' "$1" 2>/dev/null | wc -l | tr -d ' '; }
VER_MIN=50   # 本机 listings 稳定 67 条，留余量

cache_ok() {
  _f="$1"
  [ -s "$_f" ] || return 1
  [ "$(head -c 1 "$_f" 2>/dev/null)" = "{" ] || return 1
  [ "$(tail -c 1 "$_f" 2>/dev/null)" = "}" ] || return 1
  [ "$(cache_bad "$_f")" = "0" ] || return 1
  _v=$(cache_ver "$_f")
  [ "$_v" -ge "$VER_MIN" ] 2>/dev/null || return 1
  return 0
}

apply_seed() {
  mkdir -p "$(dirname "$CACHE")"
  [ -s "$CACHE" ] && cp -f "$CACHE" "$CACHE.bak.$(date +%s)" 2>/dev/null
  # 只留最近 3 份备份
  _n=0
  for _b in $(ls -1t "$CACHE".bak.* 2>/dev/null); do
    _n=$((_n + 1)); [ "$_n" -gt 3 ] && rm -f "$_b" 2>/dev/null
  done
  cp -f "$SEED" "$CACHE"
}

# ---------- 启动前：只修文件 ----------
if [ "$PRESEED" = 1 ]; then
  cache_ok "$CACHE" && exit 0
  cache_ok "$SEED"  || { say "seed 不可用，跳过"; exit 0; }
  apply_seed && say "== 已用 seed 重建 npm 缓存 =="
  exit 0
fi

# ---------- 运行期 ----------
# v0.7.1: pidof 可能命中将死/僵尸 PID，必须校验 cmdline
_mp=""
for _pp in $(pidof magpie 2>/dev/null); do
  [ -r "/proc/$_pp/cmdline" ] || continue
  case "$(timeout 2 /system/bin/toybox tr '\0' '\n' < "/proc/$_pp/cmdline" 2>/dev/null | head -n 1)" in
    */magpie|magpie) _mp=$_pp; break ;;
  esac
done
[ -n "$_mp" ] || { say "magpie 未运行，跳过"; exit 0; }
KEY=$(cat "$KEYFILE" 2>/dev/null)
[ -n "$KEY" ] || { say "读不到 web.key，跳过"; exit 0; }
BASE="http://127.0.0.1:$PORT"
CK="Cookie: magpie_web_$PORT=$KEY"

stats() {
  _l=$(curl -s -m 20 -H "$CK" "$BASE/api/plugins/listings" 2>/dev/null)
  _t=$(echo "$_l" | grep -o '"package":"' | wc -l | tr -d ' ')
  _v=$(echo "$_l" | grep -o '"version":"' | wc -l | tr -d ' ')
  _s=$(echo "$_l" | grep -o '"npm":{"weekly":0}' | wc -l | tr -d ' ')
  echo "$_t $_v $_s"
}
healthy() {
  [ -n "$1" ] && [ "$1" -gt 0 ] 2>/dev/null || return 1
  [ "$3" = "0" ] || return 1
  [ "$2" = "$1" ] || return 1
  return 0
}

i=0
while [ "$i" -lt 40 ]; do
  curl -s -m 3 -o /dev/null -H "$CK" "$BASE/api/plugins/listings" 2>/dev/null && break
  sleep 0.5; i=$((i + 1))
done

read -r T V S <<EOF
$(stats)
EOF

if [ "$STATUS_ONLY" = 1 ]; then
  echo "listings: total=$T version=$V coming_soon=$S"
  cache_ok "$CACHE" && echo "cache: healthy ($(cache_ver "$CACHE") versions)" \
                    || echo "cache: unhealthy (ver=$(cache_ver "$CACHE") bad=$(cache_bad "$CACHE"))"
  exit 0
fi

if healthy "$T" "$V" "$S"; then
  # listings 已健康但文件残缺（服务把数据读进内存了）→ 顺手补文件，下次重启才不退化
  if ! cache_ok "$CACHE" && cache_ok "$SEED"; then
    apply_seed && say "== listings 健康，缓存文件已用 seed 补回（未重启）=="
  else
    say "== 已健康：$T 个插件全部可安装 =="
  fi
  exit 0
fi

say "== 异常：total=$T version=$V coming_soon=$S，用 seed 重建 =="
cache_ok "$SEED" || { say "seed 不可用，无法修复；请重装模块"; exit 1; }
apply_seed || { say "写入缓存失败"; exit 1; }

say "== 重启 magpie 服务 =="
sh "$SVC" stop >/dev/null 2>&1; sleep 1
sh "$SVC" start >/dev/null 2>&1

# 轮询等待服务把缓存读进来（启动要跑 DNS namespace 初始化，不能死等固定秒数）
_i=0; T=0; V=0; S=0
while [ "$_i" -lt 30 ]; do
  sleep 1; _i=$((_i + 1))
  curl -s -m 5 -o /dev/null -H "$CK" "$BASE/api/plugins/listings" 2>/dev/null || continue
  read -r T V S <<EOF
$(stats)
EOF
  healthy "$T" "$V" "$S" && break
done

say "== 结果：$T 个插件 / $V 有版本 / $S 个即将上线 =="
healthy "$T" "$V" "$S" && { say "== 修复完成 =="; exit 0; }
say "== 仍不完整，看 $MP/run/magpie.log =="
exit 1
