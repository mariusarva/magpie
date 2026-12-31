#!/system/bin/sh
# ============================================================
# Magpie for Android - 插件自动更新兜底  (module v0.5.1 起)
#
# 为什么需要它:
#   magpie 内置的插件自动升级（设置页 updateEvery，默认 6h）在部分机器上会
#   静默失效 —— 现象是 /data/adb/fta-magpie/data/.config/magpie/plugin-updates.json
#   里的 checked 一直在刷新、plugins/package.json 与 bun.lock 的 mtime 也在变，
#   但插件版本不涨；magpie.log 里既没有 "updated the plugin ..." 也没有报错。
#   实测同一时刻用 CLI 跑 `magpie plugin update` 是秒级成功的，所以这里用 CLI
#   把这一步定时补上，完全不改 magpie 本体。
#
# 用法:
#   magpie-plugin-autoupdate.sh loop    常驻（service.sh 开机拉起）
#   magpie-plugin-autoupdate.sh once    立即跑一次（手动排障用）
#
# 可调项（写进 /data/adb/fta-magpie/scripts/magpie.config）:
#   MAGPIE_PLUGIN_UPDATE_EVERY=10800   间隔秒数，默认 3 小时
#   MAGPIE_PLUGIN_UPDATE_DELAY=180     开机后首次延迟秒数
# ============================================================

export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:$PATH"

SELFDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
MODDIR=$(dirname "$SELFDIR")
if [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi

CONF="$MODDIR/scripts/magpie.config"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF" 2>/dev/null

# 数据目录: 配置显式指定且存在就用它，否则跟随模块目录
DATA=${magpie_path:-}
if [ -z "$DATA" ] || [ ! -d "$DATA" ]; then
  if [ -d /data/adb/magpie/data ]; then DATA=/data/adb/magpie; else DATA=$MODDIR; fi
fi
RUN="$DATA/run"
LOG="$RUN/plugin-autoupdate.log"
MAXLOG=1048576
EVERY=${MAGPIE_PLUGIN_UPDATE_EVERY:-10800}
FIRST_DELAY=${MAGPIE_PLUGIN_UPDATE_DELAY:-180}
RETRY=${MAGPIE_PLUGIN_UPDATE_RETRY:-600}
HOME_DIR="$DATA/data"
PLUGDIR="$HOME_DIR/.config/magpie/plugins"
LOCKDIR="$RUN/plugin-autoupdate.lock.d"

log() {
  [ -d "$RUN" ] || mkdir -p "$RUN" 2>/dev/null
  echo "$(date +'%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
  _sz=$(stat -c %s "$LOG" 2>/dev/null)
  if [ -n "$_sz" ] && [ "$_sz" -gt "$MAXLOG" ] 2>/dev/null; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
  fi
}

online() {
  /system/bin/curl -sf -m 8 -o /dev/null https://registry.npmmirror.com/ 2>/dev/null && return 0
  /system/bin/curl -sf -m 8 -o /dev/null https://registry.npmjs.org/ 2>/dev/null && return 0
  return 1
}

# package.json 里记着每个插件的精确装版本，它变了就是真的升级了
fingerprint() {
  [ -f "$PLUGDIR/package.json" ] || return 0
  md5sum "$PLUGDIR/package.json" 2>/dev/null | awk '{print $1}'
}

versions() {
  for d in "$PLUGDIR"/node_modules/@*/* "$PLUGDIR"/node_modules/*/; do
    [ -f "$d/package.json" ] || continue
    _n=$(basename "$d")
    _v=$(grep -m1 '"version"' "$d/package.json" 2>/dev/null | sed 's/.*: *"//; s/".*//')
    [ -n "$_v" ] && printf '%s@%s ' "$_n" "$_v"
  done
}

# 先花 1-2 秒问一次 npm，只有真落后才去跑 bun install（那一步要 20 秒左右）。
# 任何一个查询失败就退回「照旧跑一遍」，避免网络抖动把更新永久卡死。
has_updates() {
  _n=0
  _diff=0
  _ok=0
  for d in "$PLUGDIR"/node_modules/@*/*; do
    [ -f "$d/package.json" ] || continue
    _pkg="$(basename "$(dirname "$d")")/$(basename "$d")"

    # 本地 tgz / file: 依赖在 npm 上没有对应的 latest，跳过（例如 raccoon）
    if grep -q "\"$_pkg\"[[:space:]]*:[[:space:]]*\"\./" "$PLUGDIR/package.json" 2>/dev/null; then
      continue
    fi

    _n=$((_n + 1))
    _local=$(grep -m1 '"version"' "$d/package.json" 2>/dev/null | sed 's/.*: *"//; s/".*//')
    _latest=$(/system/bin/curl -sf -m 8 "https://registry.npmmirror.com/$_pkg" 2>/dev/null \
      | tr ',' '\n' | sed -n 's/.*"latest":"\([^"]*\)".*/\1/p' | head -1)
    if [ -z "$_latest" ]; then
      continue
    fi
    _ok=$((_ok + 1))
    [ "$_latest" != "$_local" ] && _diff=1
  done

  [ "$_diff" = "1" ] && return 0
  [ "$_n" -eq 0 ] && return 1
  # 一个都没查到（registry 挂了）就照旧跑一遍 CLI，宁可慢也别卡死更新
  [ "$_ok" -eq 0 ] && return 0
  return 1
}


# ---------- 单实例锁 ----------
# 手动跑一次 + 开机循环醒来撞在一起时, 两个实例会各下载一份 61 MB,
# 后一个还会把刚装好的新版本当成"旧版本"备份 (2026-11-03 实测踩到)。
# v0.7.9 (2026-11-23): 同 magpie-bin-update.sh，PID 复用会让残留锁永不过期。
lock_holder_alive() { # $1=pid $2=cmdline 关键字
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ -d "/proc/$1" ] || return 1
  kill -0 "$1" 2>/dev/null || return 1
  _lc=$(timeout 2 /system/bin/toybox tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
  case "$_lc" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

acquire() {
  if [ -d "$LOCKDIR" ]; then
    _p=$(cat "$LOCKDIR/pid" 2>/dev/null)
    if lock_holder_alive "$_p" "magpie-plugin-autoupdate.sh"; then
      return 1
    fi
    rm -rf "$LOCKDIR" 2>/dev/null
  fi
  mkdir "$LOCKDIR" 2>/dev/null || return 1
  echo $$ > "$LOCKDIR/pid" 2>/dev/null
  return 0
}

release() {
  rm -rf "$LOCKDIR" 2>/dev/null
}

# ---------- 设置页开关联动 (2026-11-04) ----------
# 同 bin-update.sh: 以 settings.json 的 noAutoUpdate 为准。
settings_autoupdate_off() {
  /system/bin/grep -q '"noAutoUpdate"[[:space:]]*:[[:space:]]*true' \
    "$DATA/data/.config/magpie/settings.json" 2>/dev/null
}

_do_update() {
  if [ "$1" != "--force" ] && settings_autoupdate_off; then
    log "设置页已关闭自动更新(noAutoUpdate), 跳过"
    return 0
  fi
  # v0.7.2: 同 action.sh，pidof 可能命中将死 PID
  _mp=""
  for _pp in $(pidof magpie 2>/dev/null); do
    [ -r "/proc/$_pp/cmdline" ] || continue
    case "$(timeout 2 /system/bin/toybox tr '\0' '\n' < "/proc/$_pp/cmdline" 2>/dev/null | head -n 1)" in
      */magpie|magpie) _mp=$_pp; break ;;
    esac
  done
  if [ -z "$_mp" ]; then
    log "跳过: magpie 未运行"
    return 1
  fi
  if [ -f "$RUN/.user_stopped" ]; then
    log "跳过: 用户手动停过服务"
    return 1
  fi
  if ! online; then
    log "跳过: registry 不可达（无网或 DNS 异常）"
    return 1
  fi

  _before=$(fingerprint)

  if ! has_updates; then
    if [ "$_before" = "$(fingerprint)" ]; then
      log "已是最新 ($(versions | head -c 300))"
      return 0
    fi
  fi

  _out=$(sh "$MODDIR/scripts/magpie-cli.sh" plugin update 2>&1)
  _rc=$?
  _after=$(fingerprint)

  if [ "$_rc" -ne 0 ]; then
    log "失败 rc=$_rc: $(echo "$_out" | tail -n 3 | tr '\n' ' ')"
    return 1
  fi

  if [ "$_before" != "$_after" ]; then
    log "已更新 -> $(versions | head -c 300)"
  else
    log "已是最新 ($(versions | head -c 300))"
  fi
  return 0
}

loop() {
  sleep "$FIRST_DELAY"
  while :; do
    [ -f "$MODDIR/disable" ] && { log "模块已禁用, 退出"; exit 0; }
    [ -d "$MODDIR" ] || exit 0
    if update_once; then
      _wait="$EVERY"
    else
      # 跳过/失败（服务还没起来、网络没就绪）就 10 分钟后再试，
      # 不要因为一次开机时序问题白等 3 小时
      _wait="$RETRY"
    fi
    sleep "$_wait"
  done
}

update_once() {
  acquire || { log "另一个更新进程在跑, 跳过"; return 1; }
  _do_update "$@"
  _rc=$?
  release
  return $_rc
}

case "$1" in
  once) update_once ;;
  --force) update_once --force ;;
  loop) loop ;;
  *)
    echo "用法: $0 [once|loop]"
    exit 1
    ;;
esac
