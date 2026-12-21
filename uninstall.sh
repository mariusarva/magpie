#!/system/bin/sh
# ============================================================
# Magpie for Android - 卸载脚本
# 停止服务; 数据目录按用户选择保留或删除
# ============================================================

MODDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi
# 数据目录默认就是模块目录；配置文件里显式指定了别的目录才用它
DATA="$MODDIR"
[ -f "$MODDIR/scripts/magpie.config" ] && . "$MODDIR/scripts/magpie.config" 2>/dev/null
[ -n "${magpie_path:-}" ] && [ -d "$magpie_path" ] && DATA="$magpie_path"

# 停服务 (服务脚本在模块目录, 卸载时仍存在)
[ -f "$MODDIR/scripts/magpie.service" ] && \
  sh "$MODDIR/scripts/magpie.service" stop >/dev/null 2>&1

# 兜底: 直接按进程名收尾
_pid=$(pidof magpie 2>/dev/null)
if [ -n "$_pid" ]; then
  kill -15 $_pid 2>/dev/null
  sleep 1
  _pid=$(pidof magpie 2>/dev/null)
  [ -n "$_pid" ] && kill -9 $_pid 2>/dev/null
fi

# 旧版(v0.2 及以前)自带一个监听 ::1:53 的 dnsmasq, 卸载时精确收掉;
# 不要 pkill 系统 dnsmasq —— 那是热点(tethering)要用的
if [ -f "$DATA/run/dnsmasq.pid" ]; then
  _dp=$(cat "$DATA/run/dnsmasq.pid" 2>/dev/null)
  case "$_dp" in
    ''|*[!0-9]*) : ;;
    *) grep -q 'listen-address=::1' "/proc/$_dp/cmdline" 2>/dev/null && kill -15 "$_dp" 2>/dev/null ;;
  esac
fi

echo "- Magpie 服务已停止"

# v0.5.1: 收掉两个定时更新循环（它们 sleep 期间模块被删也不会立刻退出）
for _s in magpie-plugin-autoupdate.sh magpie-bin-update.sh; do
  pkill -f "$_s" 2>/dev/null
done

# 清掉装进 PATH 的 magpie 命令
for _p in /data/adb/ksu/bin /data/adb/magisk /data/adb/ap/bin; do
  [ -L "$_p/magpie" ] && rm -f "$_p/magpie" 2>/dev/null
done

# ---------- 关键保护：先摘 /system/etc 的 bind 再删数据 (v0.6.7) ----------
# 不摘就 rm -rf，/system/etc 会变成空目录，所有 App 直接读不到系统配置。
# 只认 root 字段指向 etc_seed 的挂载，摘不掉就保留数据不删。
etc_bind_root() {
  awk '$5=="/system/etc"{for(i=1;i<=NF;i++) if($i=="-"){print $4; exit}}' /proc/self/mountinfo 2>/dev/null
}
still_bound() {
  case "$(etc_bind_root)" in *etc_seed*) return 0 ;; esac
  return 1
}
umount_etc_hard() {
  umount /system/etc 2>/dev/null || umount -l /system/etc 2>/dev/null
  umount -l /system/etc 2>/dev/null
  if command -v nsenter >/dev/null 2>&1; then
    nsenter -t 1 -m umount /system/etc 2>/dev/null \
      || nsenter -t 1 -m umount -l /system/etc 2>/dev/null
  fi
}

# 数据目录不在模块树内, 需主动清理
umount_etc_hard
if still_bound; then
  echo "- 警告: /system/etc 仍 bind 在本模块种子上，已跳过删除 $DATA"
  echo "  重启一次后 /system/etc 会自动还原，届时可手动删除 $DATA"
else
  if [ "$DATA" != "$MODDIR" ] && [ -d "$DATA" ]; then
    rm -rf "$DATA"
    echo "- 已清理 $DATA"
  elif [ "$DATA" = "$MODDIR" ]; then
    # 数据与模块同目录：清数据子目录，模块目录本身交给管理器/安装器回收
    rm -rf "$MODDIR/data" "$MODDIR/run" "$MODDIR/backup" "$MODDIR/bin" "$MODDIR/bun" 2>/dev/null
    echo "- 已清理模块内数据 ($MODDIR)"
  fi
fi
