#!/system/bin/sh
# 清空 Magpie 运行日志 + WebUI 展示的日志尾巴
# 由 WebUI 日志卡的「清除」按钮通过 ksu.exec 调用。
# 用法: magpie-log-clear.sh

export PATH="/data/adb/ksu/bin:/data/adb/magisk:/system/bin:$PATH"

MP=${magpie_path:-/data/adb/magpie}
LOG="$MP/run/magpie.log"
TAIL="/data/adb/modules/magpie/webroot/lastlog.txt"

# magpie 进程用追加方式写 magpie.log；截断后偏移会留在原处，
# 所以先备份当前大小，截断后由下一次写入自然接上（与 service.sh 的 copytruncate 一致）。
: > "$LOG" 2>/dev/null
: > "$TAIL" 2>/dev/null

# 上一行清完之后，立刻写一次空标记，避免面板读到 nil
printf '' > "$TAIL" 2>/dev/null

echo "cleared $(date +'%Y-%m-%d %H:%M:%S')"
