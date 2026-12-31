#!/system/bin/sh
# ============================================================
# Magpie for Android - 手动更新（2026-11-04 起唯一的更新入口）
#
# 后台自动更新已彻底禁用（service.sh 里两条 loop 已注释），
# 只有被显式调用时才会查版本 / 下载：
#   - 模块面板的「检查」「立即更新」按钮（ksu.exec）
#   - 命令行: sh magpie-update-now.sh [check|all|bin|plugin]
#
# 用法:
#   check   只查版本，不下载（面板「检查」按钮）
#   all     查本体 -> 有新版就下 -> 再查插件（面板「立即更新」按钮）
#   bin     只处理本体
#   plugin  只处理插件
#
# 日志: /data/adb/fta-magpie/run/update-now.log
# 状态: /data/adb/fta-magpie/webroot/update.json（面板轮询）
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
DATA=${magpie_path:-}
if [ -z "$DATA" ] || [ ! -d "$DATA" ]; then
  if [ -d /data/adb/magpie/data ]; then DATA=/data/adb/magpie; else DATA=$MODDIR; fi
fi
RUN="$DATA/run"
LOG="$RUN/update-now.log"
STATE="$MODDIR/webroot/update.json"
LOCK="$RUN/update-now.lock.d"
WHAT=${1:-all}

# 【2026-11-04 v0.6.5】把当前进程搬出 KSU 管理器的 cgroup。
# 面板点按钮走 ksu.exec，子进程继承 me.weishu.kernelsu (uid_10410) 的
# cgroup；管理器切后台/息屏时系统按 App 组整组回收，更新进程被 SIGKILL，
# trap 来不及跑 -> 锁残留 + update.json 永远 running:true -> 面板按钮永久灰。
# setsid 只脱会话不脱 cgroup，必须显式搬；做法与 magpie.service 的
# detach_one 一致（已在本机验证）。
detach_self() {
  _p=$$
  for _cg in /dev/memcg/apps /dev/cpuset /dev/cpuctl /dev/blkio /sys/fs/cgroup; do
    [ -w "$_cg/cgroup.procs" ] && echo "$_p" > "$_cg/cgroup.procs" 2>/dev/null
  done
  [ -w "/proc/$_p/oom_score_adj" ] && echo -1000 > "/proc/$_p/oom_score_adj" 2>/dev/null
  return 0
}

# 只给面板 fork 出来的那份做 cgroup 搬迁；命令行手动跑不动系统状态。
if [ "${MAGPIE_DETACHED:-0}" = "1" ]; then
  detach_self
fi

# 【2026-11-04】面板按钮用 MAGPIE_DETACH=1 调用：ksu.exec 是同步的，
# 直接跑完整流程会把 WebView 主线程卡住几十秒（下载 60 MB），表现就是
# 点「立即更新」后界面无响应/闪退。这里立刻 fork 到后台再退出，
# 前端靠轮询 update.json 拿进度。
if [ "${MAGPIE_DETACH:-0}" = "1" ]; then
  MAGPIE_DETACH=0 MAGPIE_DETACHED=1 setsid sh "$SELFDIR/$(basename "$0")" "$WHAT" </dev/null >/dev/null 2>&1 &
  exit 0
fi

[ -d "$RUN" ] || mkdir -p "$RUN" 2>/dev/null
[ -d "$MODDIR/webroot" ] || mkdir -p "$MODDIR/webroot" 2>/dev/null

log() { echo "$(date +'%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }

# 状态写进面板能读的 json。msg 只用中文/数字/符号，避免 json 转义问题。
# $1=running(true/false) $2=stage $3=msg $4=current $5=latest
state() {
  _now=$(date +%s)
  # v0.6.9: msg 来自日志最后一行，可能带双引号/反斜杠，直接塞进 JSON 会让
  # 面板 fetch().json() 解析失败（整块状态不刷新）。这里统一转义。
  _msg=$(printf %s "$3" | tr -d "\r\n" | sed -e "s/\\\\/\\\\\\\\/g" -e "s/\"/\\\\\"/g")
  printf '{"running":%s,"stage":"%s","msg":"%s","current":"%s","latest":"%s","ts":%s,"hb":%s}\n' \
    "$1" "$2" "$_msg" "$4" "$5" "$_now" "$_now" > "$STATE.tmp" 2>/dev/null \
    && chmod 644 "$STATE.tmp" 2>/dev/null \
    && mv -f "$STATE.tmp" "$STATE" 2>/dev/null
}

# 心跳：只靠 state() 写 ts 不够——插件阶段可能跑几分钟且中途不写状态，
# 面板会误判「进程已死」。这里每 5 秒单独刷 hb 字段，进程没了就停。
HB_PID=""
heartbeat_start() {
  # v0.7.3: 子 shell 不会随父进程被 kill -9 而死。以前父脚本被杀（管理器清进程组、
  # LMK、用户强杀）后，这个循环会一直活着刷 hb —— 面板看到"进程还在"，stale 兜底
  # 永不触发，[检查]/[立即更新] 按钮就永久灰了。这里每轮先确认父进程还活着。
  _pp=$$
  ( while :; do
      sleep 5
      [ -d "/proc/$_pp" ] || exit 0
      [ -f "$STATE" ] || exit 0
      _hb=$(date +%s)
      awk -v h="$_hb" '{sub(/"hb":[0-9]+/, "\"hb\":" h)} 1' "$STATE" > "$STATE.hb" 2>/dev/null \
        && mv -f "$STATE.hb" "$STATE" 2>/dev/null
    done ) &
  HB_PID=$!
}
heartbeat_stop() {
  [ -n "$HB_PID" ] && kill "$HB_PID" 2>/dev/null
  HB_PID=""
}

cur_ver() { "$DATA/bin/magpie" --version 2>/dev/null | sed -n 's/^magpie \([0-9][0-9.]*\).*/\1/p' | tail -1; }

CUR=$(cur_ver)
LAT=""

if [ -d "$LOCK" ]; then
  _p=$(cat "$LOCK/pid" 2>/dev/null)
  # v0.7.9: 同 bin-update 的锁，PID 复用会让残留锁永不过期。
  _alive=0
  case "$_p" in
    ''|*[!0-9]*) : ;;
    *)
      if kill -0 "$_p" 2>/dev/null; then
        case "$(timeout 2 /system/bin/toybox tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null)" in
          *magpie-update-now.sh*) _alive=1 ;;
        esac
      fi
      ;;
  esac
  if [ "$_alive" = "1" ]; then
    # v0.7.8: 以前这里写 state false busy —— 直接把 running 改成 false，
    # 面板据此解锁按钮、清空 latest，用户能反复点，每次覆盖在跑任务的进度。
    # 正在跑的任务自己会维护 update.json，这里只记日志、不碰状态。
    log "已有任务在跑 (pid $_p)，忽略本次点击（不改状态）"
    exit 1
  fi
  log "清理失效锁（pid=${_p:-空} 不属于本脚本）"
  rm -rf "$LOCK" 2>/dev/null
fi
mkdir "$LOCK" 2>/dev/null || { log "拿不到锁"; exit 1; }
echo $$ > "$LOCK/pid" 2>/dev/null
# 被 TERM/INT 打断时把面板状态翻回可点，别留下 running:true。
# SIGKILL 接不到，那种情况由 index.html 的 stale 兜底处理。
on_signal() {
  heartbeat_stop
  # v0.6.8: 本体已经升到目标版本时，收到 TERM 只是收尾被打断，不算失败。
  # 旧逻辑无条件写 error，面板就出现「更新被终止」而实际已经更新成功。
  _now=$(cur_ver 2>/dev/null)
  if [ -n "${LAT:-}" ] && [ "$_now" = "$LAT" ]; then
    state false done "已是最新 ${_now}" "${_now:-}" "${LAT:-}"
  else
    state false error "更新被终止，可重新点「更新」" "${_now:-${CUR:-}}" "${LAT:-}"
  fi
  rm -rf "$LOCK" 2>/dev/null
  exit 1
}
trap on_signal INT TERM
trap 'heartbeat_stop; rm -rf "$LOCK" 2>/dev/null' EXIT
heartbeat_start

: > "$LOG" 2>/dev/null
log "手动更新开始 (mode=$WHAT, 当前 ${CUR:-?})"

# ---------- 1. 查版本 ----------
state true check "正在检查本体版本…" "$CUR" ""
_out=$(sh "$SELFDIR/magpie-bin-update.sh" --check 2>&1)
_rc=$?
log "检查输出(rc=$_rc): $_out"
LAT=$(echo "$_out" | sed -n 's/.*上游: *\([0-9][0-9.]*\).*/\1/p' | head -1)
[ -n "$LAT" ] || LAT=""
CUR=$(cur_ver)

if [ -z "$LAT" ]; then
  # 用退出码判断：3 = 锁被占用，其它 = 真的取不到版本。
  # 旧逻辑翻日志尾巴，会把上一次残留的"另一个更新进程在跑"读成本次原因。
  if [ "$_rc" = "3" ]; then
    log "取不到上游版本：更新锁被占用（rc=3）"
    state false error "另一个更新正在进行，稍后再试" "$CUR" ""
  else
    log "取不到上游版本（rc=$_rc，api.github.com 与镜像都不通）"
    state false error "取不到上游版本，检查网络后重试" "$CUR" ""
  fi
  exit 1
fi

if [ "$WHAT" = "check" ]; then
  if [ "$LAT" = "$CUR" ]; then
    log "已是最新 $CUR"
    state false done "已是最新 ${CUR}" "$CUR" "$LAT"
  else
    log "发现新版本 $CUR -> $LAT"
    state false ready "发现新版本 ${LAT}，点「更新」安装" "$CUR" "$LAT"
  fi
  exit 0
fi

# ---------- 2. 本体 ----------
if [ "$WHAT" = "all" ] || [ "$WHAT" = "bin" ]; then
  if [ "$LAT" = "$CUR" ]; then
    state true skip "本体已是最新 ${CUR}，检查插件…" "$CUR" "$LAT"
    log "本体已是最新 $CUR"
    _rc_bin=0
  else
    state true download "发现 ${LAT}，正在下载安装…" "$CUR" "$LAT"
    log "开始更新本体 $CUR -> $LAT"
    # 下载进度：bin-update.sh 本身不打进度，这里盯 magpie.dl 的文件大小，
    # 每 2 秒把「已下载 X MB」写进 update.json，免得面板一直停在
    # 「正在下载…」看起来像卡死（镜像慢的时候要十几分钟）。
    (
      # v0.7.3: 同心跳，父进程没了就退出，否则会一直写 state
      _pp=$$
      _last=0
      _phase=""
      while :; do
        [ -d "/proc/$_pp" ] || exit 0
        if [ -f "$DATA/bin/magpie.dl" ]; then
          _phase="dl"
          _b=$(stat -c %s "$DATA/bin/magpie.dl" 2>/dev/null)
          [ -n "$_b" ] || _b=0
          # 每 2 秒无条件刷新 ts：st.ts 是面板判定 stale 的心跳，
          # 只在字节变化时才写会让慢速/停滞下载被误判成「进程已死」。
          if [ "$_b" != "$_last" ]; then _last=$_b; fi
          _mb=$(awk -v b="$_b" 'BEGIN{printf "%.1f", b/1048576}')
          state true download "正在下载 ${_mb} MB / 62 MB…" "$CUR" "$LAT"
        else
          # magpie.dl 消失 = 下载结束，进入校验/备份/替换/重启（约 1 分钟）
          if [ "$_phase" = "dl" ]; then
            _phase="post"
            state true install "下载完成，正在校验并替换（约 1 分钟）…" "$CUR" "$LAT"
          fi
        fi
        sleep 2
      done
    ) &
    _mon_pid=$!
    sh "$SELFDIR/magpie-bin-update.sh" --force >> "$LOG" 2>&1
    _rc_bin=$?
    kill "$_mon_pid" 2>/dev/null
    CUR=$(cur_ver)
    _tail=$(tail -n 2 "$RUN/bin-update.log" 2>/dev/null | tr '\n' ' ')
    [ -n "$_tail" ] && log "本体结果: $_tail"
    if [ "$_rc_bin" = "0" ]; then
      state true install "本体已更新到 ${CUR}，检查插件…" "$CUR" "$LAT"
    else
      _why=$(tail -n 1 "$RUN/bin-update.log" 2>/dev/null | sed 's/^[0-9-]* [0-9:]* //')
      log "本体更新失败 rc=$_rc_bin ${_why}"
      state true install "本体未更新：${_why:-未知原因}" "$CUR" "$LAT"
    fi
  fi
else
  _rc_bin=0
fi

# ---------- 3. 插件 ----------
if [ "$WHAT" = "all" ] || [ "$WHAT" = "plugin" ]; then
  state true plugin "正在检查插件…" "$CUR" "$LAT"
  log "--- 插件 ---"
  sh "$SELFDIR/magpie-plugin-autoupdate.sh" --force >> "$LOG" 2>&1
  _rc_plug=$?
  _tail=$(tail -n 1 "$RUN/plugin-autoupdate.log" 2>/dev/null)
  [ -n "$_tail" ] && log "插件结果: $_tail"
else
  _rc_plug=0
fi

CUR=$(cur_ver)
log "结束: 本体 $_rc_bin / 插件 $_rc_plug, 当前版本 ${CUR:-?}"

if [ "$_rc_bin" = "0" ] && [ "$_rc_plug" = "0" ]; then
  if [ "$LAT" = "$CUR" ] && [ "$WHAT" != "check" ]; then
    state false done "已是最新 ${CUR}" "$CUR" "$LAT"
  else
    state false done "完成，当前 ${CUR}" "$CUR" "$LAT"
  fi
  exit 0
fi

if [ "$_rc_bin" != "0" ]; then
  _why=$(tail -n 1 "$RUN/bin-update.log" 2>/dev/null | sed 's/^[0-9-]* [0-9:]* //')
  state false error "本体未更新：${_why:-看「日志」页}" "$CUR" "$LAT"
else
  _why=$(tail -n 1 "$RUN/plugin-autoupdate.log" 2>/dev/null | sed 's/^[0-9-]* [0-9:]* //')
  state false error "插件更新失败：${_why:-看「日志」页}" "$CUR" "$LAT"
fi
exit 1
