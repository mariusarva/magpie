#!/system/bin/sh
# ============================================================
# Magpie for Android - 执行按钮
# 管理器内点击 [执行]: 服务没跑就先拉起, 然后直接打开 WebUI
# ============================================================

MODDIR=${0%/*}
SERVICE="$MODDIR/scripts/magpie.service"

CONF=/data/adb/magpie/scripts/magpie.config
[ -f "$CONF" ] || CONF="$MODDIR/scripts/magpie.config"
. "$CONF" 2>/dev/null

# 网页端口 (与 magpie.service 保持一致)
if [ -n "$MAGPIE_WEB_ADDR" ]; then
  WEB_PORT=${MAGPIE_WEB_ADDR##*:}
else
  WEB_PORT=3430
fi

# v0.7.2: pidof 可能命中刚死的 PID，据此判断"已在运行"会跳过启动，
# 点[执行]就直接打开一个空白/401 页面。必须校验 /proc/PID/cmdline。
is_running() {
  for _p in $(pidof magpie 2>/dev/null); do
    [ -r "/proc/$_p/cmdline" ] || continue
    case "$(tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null)" in
      *magpie*) return 0 ;;
    esac
  done
  return 1
}

# 服务没启动就先启动, 否则点开是空白页
if ! is_running; then
  echo "启动 magpie ..."
  sh "$SERVICE" start
  # 等端口就绪, 最多 10 秒
  i=0
  while [ "$i" -lt 20 ]; do
    is_running && break
    sleep 0.5
    i=$((i + 1))
  done
fi

if ! is_running; then
  echo "启动失败, 日志:"
  tail -n 20 "$magpie_path/run/magpie.log" 2>/dev/null
  exit 1
fi

# 带上密钥, 否则打开是 401 页
WEB_KEY=$(cat "$magpie_path/data/web.key" 2>/dev/null)
URL="http://127.0.0.1:$WEB_PORT/"
[ -n "$WEB_KEY" ] && URL="http://127.0.0.1:$WEB_PORT/?k=$WEB_KEY"

# ---------- 自检 ----------
# v0.7.3: 自检要跑 1~2 分钟（bun add 真装一个包），以前放在打开 WebUI 之前，
# 点[执行]得干等两分钟才弹页面。现在改成后台跑，日志照样进 magpie.log / 面板。
if [ ! -f "$magpie_path/run/selfcheck.ok" ]; then
  ( sh "$MODDIR/scripts/magpie-selfcheck.sh" --force >/dev/null 2>&1 ) &
  echo "（插件自检已在后台开始，结果会写进面板「日志」页）"
fi

# 立刻刷一次面板日志, 免得还要等 5 秒
tail -n 40 "$magpie_path/run/magpie.log" > "$MODDIR/webroot/lastlog.txt" 2>/dev/null
chmod 644 "$MODDIR/webroot/lastlog.txt" 2>/dev/null

echo "打开 WebUI: http://127.0.0.1:$WEB_PORT"
# 指定 user 0, 否则 root shell 下 am 会因当前用户不确定而失败
am start -a android.intent.action.VIEW -d "$URL" --user 0 2>/dev/null \
  || am start -a android.intent.action.VIEW -d "$URL" 2>/dev/null \
  || echo "请手动在浏览器打开上面的地址"

# 同步管理器里的状态
[ -f "$MODDIR/scripts/status.sh" ] && sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1
