#!/system/bin/sh
# ============================================================
# Magpie for Android - 执行按钮（切换启停）
# 管理器里点 [执行]：
#   正在运行 → 停止（网关、插件宿主、日志循环、守护一起退）
#   已停止   → 启动（并恢复守护与日志同步）
# WebUI 仍用模块卡片的 [打开] 按钮进入。
# ============================================================

MODDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi
[ -n "$MODDIR" ] || exit 1

TOGGLE="$MODDIR/scripts/magpie-toggle.sh"

if [ ! -f "$TOGGLE" ]; then
  echo "找不到 $TOGGLE，模块可能不完整"
  exit 1
fi

STATE=$(sh "$TOGGLE" status 2>/dev/null)

if [ "$STATE" = "running" ]; then
  echo "Magpie 正在运行，开始停止…"
  sh "$TOGGLE" stop
  RC=$?
else
  echo "Magpie 已停止，开始启动…"
  sh "$TOGGLE" start
  RC=$?
fi

STATE=$(sh "$TOGGLE" status 2>/dev/null)
if [ "$STATE" = "running" ]; then
  echo "当前状态：运行中（再点一次可停止）"
else
  echo "当前状态：已停止（再点一次可启动）"
fi

[ -f "$MODDIR/scripts/status.sh" ] && sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1

exit $RC