#!/system/bin/sh
# 模块内每天启停：按设备本地时间；深度休眠时恢复运行后补执行最近一次事件。
# 模块目录从脚本自身位置推导（scripts/ 的上一级），装到任意文件夹都能跑
MOD=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)
if [ -z "$MOD" ] || [ ! -f "$MOD/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MOD=$_d; break; }
  done
fi
# 数据目录默认就是模块目录；配置里显式指定了别的目录才用它
DATA="$MOD"
if [ -f "$MOD/scripts/magpie.config" ]; then
  . "$MOD/scripts/magpie.config" 2>/dev/null
  [ -n "${magpie_path:-}" ] && [ -d "$magpie_path" ] && DATA="$magpie_path"
fi
CONF=$DATA/scripts/schedule.conf
PID=$DATA/run/schedule.pid
LOCK=$DATA/run/schedule.lock
JSON=$MOD/webroot/schedule.json
SELF=$MOD/scripts/magpie-schedule.sh
load() {
  SE=0; SH=08:00; TE=0; TH=23:00
  if [ -r "$CONF" ]; then read -r SE SH TE TH < "$CONF"; fi
}
valid() { case "$1" in [01]) ;; *) return 1;; esac; case "$3" in [01]) ;; *) return 1;; esac; echo "$2" | grep -Eq '^([01][0-9]|2[0-3]):[0-5][0-9]$' || return 1; echo "$4" | grep -Eq '^([01][0-9]|2[0-3]):[0-5][0-9]$' || return 1; [ "$1$3" != 11 ] || [ "$2" != "$4" ]; }
# next AFTER_EPOCH，按日历生成明天，避免夏令时下直接加86400。
next() {
  AFTER=$1; EPOCH=0; ACTION=''
  DAY=$(date -d "@$AFTER" +%Y-%m-%d)
  TOM=$(date -d "@$((AFTER + 129600))" +%Y-%m-%d)
  # 次日用当日中午+36小时换算，避免临近午夜跳过一天。
  NOON=$(date -d "$DAY 12:00:00" +%s)
  TOM=$(date -d "@$((NOON + 86400))" +%Y-%m-%d)
  for D in "$DAY" "$TOM"; do
    for A in start stop; do
      if [ "$A" = start ]; then EN=$SE; TIME=$SH; else EN=$TE; TIME=$TH; fi
      [ "$EN" = 1 ] || continue
      T=$(date -d "$D $TIME:00" +%s 2>/dev/null) || continue
      [ "$T" -gt "$AFTER" ] || continue
      if [ "$EPOCH" = 0 ] || [ "$T" -lt "$EPOCH" ]; then EPOCH=$T; ACTION=$A; fi
    done
  done
}
alive() {
  P=$(cat "$PID" 2>/dev/null)
  case "$P" in ''|*[!0-9]*) return 1;; esac
  [ -r /proc/$P/cmdline ] || return 1
  C=$(timeout 2 /system/bin/toybox tr '\000' ' ' < /proc/$P/cmdline)
  case "$C" in *"$SELF loop"*) kill -0 "$P" 2>/dev/null;; *) return 1;; esac
}
status() {
  load; next "$(date +%s)"; R=false; alive && R=true
  mkdir -p "$MOD/webroot"
  printf '{"startEnabled":%s,"startTime":"%s","stopEnabled":%s,"stopTime":"%s","running":%s,"nextEpoch":%s,"nextAction":"%s"}\n' "$SE" "$SH" "$TE" "$TH" "$R" "$EPOCH" "$ACTION" > "$JSON.tmp"
  chmod 644 "$JSON.tmp"; mv -f "$JSON.tmp" "$JSON"
}
launch() {
  load
  [ "$SE$TE" != 00 ] || return 0
  alive && return 0
  # 模块的持久子进程，脱离WebUI命令的标准输入输出。
  setsid nohup sh "$SELF" loop </dev/null >/dev/null 2>&1 &
}
case "$1" in
  save)
    shift
    valid "$1" "$2" "$3" "$4" || { echo 'Invalid schedule or equal start/stop times' >&2; exit 1; }
    mkdir -p "$DATA/scripts" "$DATA/run"
    printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" > "$CONF.tmp"
    chmod 600 "$CONF.tmp"; mv -f "$CONF.tmp" "$CONF"
    if alive; then
      K=$(cat /proc/$P/task/$P/children 2>/dev/null)
      kill -TERM "$P" 2>/dev/null
      [ -z "$K" ] || kill -TERM $K 2>/dev/null
      I=0; while kill -0 "$P" 2>/dev/null && [ "$I" -lt 20 ]; do sleep 0.1; I=$((I+1)); done
    fi
    if [ "$1$3" = 00 ]; then
      if alive; then kill -KILL "$P" 2>/dev/null; fi
      rm -f "$PID"
      rmdir "$LOCK" 2>/dev/null
    else launch; fi
    sleep 1; status
    ;;
  ensure) mkdir -p "$DATA/run"; launch; status ;;
  status) status ;;
  next) load; next "${2:-$(date +%s)}"; echo "$ACTION $EPOCH" ;;
  loop)
    mkdir -p "$DATA/run"
    if ! mkdir "$LOCK" 2>/dev/null; then alive && exit 0; rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 1; fi
    echo $$ > "$PID"
    trap 'rm -f "$PID"; rmdir "$LOCK" 2>/dev/null; exit 0' TERM INT EXIT
    LAST=$(date +%s)
    while :; do
      [ -f "$MOD/disable" ] && break
      [ -f "$MOD/module.prop" ] || break
      load; valid "$SE" "$SH" "$TE" "$TH" || break
      [ "$SE$TE" != 00 ] || break
      NOW=$(date +%s)
      if [ "$NOW" -lt "$LAST" ]; then LAST=$NOW; fi
      next "$LAST"
      if [ "$EPOCH" -ne 0 ] && [ "$NOW" -ge "$EPOCH" ]; then
        # 补执行休眠期间最近的一个动作，避免连续启停。
        CHOICE=$ACTION; FOUND=$EPOCH
        next "$FOUND"
        while [ "$EPOCH" -ne 0 ] && [ "$EPOCH" -le "$NOW" ]; do CHOICE=$ACTION; FOUND=$EPOCH; next "$FOUND"; done
        LAST=$NOW
        sh "$MOD/scripts/magpie-toggle.sh" "$CHOICE" >/dev/null 2>&1
        RC=$?
        L="$DATA/run/schedule.log"
        SZ=$(stat -c %s "$L" 2>/dev/null)
        [ "${SZ:-0}" -le 65536 ] || : > "$L"
        echo "$(date '+%Y-%m-%d %H:%M:%S') action=$CHOICE rc=$RC" >> "$L"
        status
      else LAST=$NOW; fi
      next "$(date +%s)"; DELAY=$((EPOCH - $(date +%s)))
      [ "$DELAY" -gt 0 ] || DELAY=1
      [ "$DELAY" -le 60 ] || DELAY=60
      sleep "$DELAY"
    done
    ;;
  *) echo 'usage: schedule.sh save SE HH:MM TE HH:MM | ensure | status | next [epoch]' >&2; exit 1;;
esac
