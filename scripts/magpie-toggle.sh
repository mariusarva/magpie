#!/system/bin/sh
# 手动停止退出后台循环；启动再恢复。只匹配本模块的精确脚本/可执行路径。
# 模块目录从脚本自身位置推导（scripts/ 的上一级），
# 安装到任意文件夹都能工作；找不到才回退到常见落点。
MODDIR=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi
MP="$MODDIR"
SVC="$MODDIR/scripts/magpie.service"
ST="$MP/run/.user_stopped"

refresh() { sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1; }

workers() {
  for d in /proc/[0-9]*; do
    p=${d#/proc/}
    [ "$p" = "$$" ] && continue
    # 进程可能在枚举后退出，读不到就跳过（别把错误写到终端）
    cmd=$(tr '\000' ' ' < "$d/cmdline" 2>/dev/null) || continue
    [ -n "$cmd" ] || continue
    case " $cmd " in
      *" $MODDIR/service.sh "*|*" $MODDIR/scripts/magpie-bin-update.sh "*|*" $MODDIR/scripts/magpie-plugin-autoupdate.sh "*) echo "$p" ;;
    esac
  done
}

stop_tree() {
  local p="$1" c kids
  kids=$(cat "/proc/$p/task/$p/children" 2>/dev/null)
  kill -STOP "$p" 2>/dev/null
  for c in $kids; do stop_tree "$c"; done
  kill -TERM "$p" 2>/dev/null
  kill -CONT "$p" 2>/dev/null
}

plugin_pids() {
  for d in /proc/[0-9]*; do
    ex=$(readlink "$d/exe" 2>/dev/null) || continue
    case "$ex" in
      "$MP"/*/magpie-bun|"$MP"/*/magpie-bun\ \(deleted\)) echo "${d#/proc/}" ;;
    esac
  done
}

case "$1" in
  stop)
    mkdir -p "$MP/run"
    : > "$ST"
    # 先退出守护/日志循环及其 sleep 子进程，避免启停竞争。
    for p in $(workers); do stop_tree "$p"; done
    sh "$SVC" stop >/dev/null 2>&1
    for p in $(plugin_pids); do stop_tree "$p"; done
    sleep 1
    for p in $(workers) $(plugin_pids); do kill -KILL "$p" 2>/dev/null; done
    : > "$ST"
    refresh
    if pidof magpie >/dev/null 2>&1 || [ -n "$(workers)$(plugin_pids)" ]; then
      echo 'stop failed: processes remain' >&2
      exit 1
    fi
    echo stopped
    ;;
  start)
    rm -f "$ST"
    sh "$SVC" start >/dev/null 2>&1 || { refresh; echo 'start failed' >&2; exit 1; }
    # service.sh 自带单实例检查，恢复日志同步及守护。
    sh "$MODDIR/service.sh" >/dev/null 2>&1
    refresh
    pidof magpie >/dev/null 2>&1 || exit 1
    echo started
    ;;
  status)
    if pidof magpie >/dev/null 2>&1; then echo running; else echo stopped; fi
    ;;
  *) echo 'usage: magpie-toggle.sh stop|start|status' >&2; exit 1 ;;
esac
