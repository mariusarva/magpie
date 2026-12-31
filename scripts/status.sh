#!/system/bin/sh
# ============================================================
# 更新模块状态
#   1) 管理器里显示的一行描述 (KernelSU / APatch 支持)
#   2) webroot/status.json —— 供 WebUI 面板读取 (纯静态, 不依赖 kernelsu API)
# 用法: sh status.sh       更新全部
#       sh status.sh -q    只打印状态文字
# ============================================================

# 模块目录: 从脚本自身位置推导（scripts/ 的上一级），装到任意文件夹都能跑
MODDIR=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi

# 配置: 模块内 scripts/magpie.config
CONF="$MODDIR/scripts/magpie.config"

# 兜底默认值
MAGPIE_ADDR="0.0.0.0:3425"
magpie_path=""

[ -f "$CONF" ] && . "$CONF" 2>/dev/null

# 数据目录: 配置显式指定且目录存在就用它，否则跟随模块目录
if [ -z "${magpie_path:-}" ] || [ ! -d "$magpie_path" ]; then
  if [ -d /data/adb/magpie/data ]; then
    magpie_path=/data/adb/magpie
  else
    magpie_path="$MODDIR"
  fi
fi

PORT=${MAGPIE_ADDR##*:}
[ -n "$PORT" ] || PORT=3425

if [ -n "$MAGPIE_WEB_ADDR" ]; then
  WEB_PORT=${MAGPIE_WEB_ADDR##*:}
else
  WEB_PORT=3430
fi

# ---------- 运行状态 ----------
# v0.7.1: pidof 可能返回多个（残留实例/僵尸），直接塞进 JSON 会变成
# "pid": "123 456"，面板解析和 kill 都会出错。只取第一个真跑 magpie 的。
PID=""
for _p in $(pidof magpie 2>/dev/null); do
  [ -r "/proc/$_p/cmdline" ] || continue
  case "$(timeout 2 /system/bin/toybox tr '\0' '\n' < "/proc/$_p/cmdline" 2>/dev/null | head -n 1)" in
    */magpie|magpie) PID=$_p; break ;;
  esac
done
if [ -n "$PID" ]; then
  RUNNING=1
else
  RUNNING=0
fi

# ---------- 状态文字 ----------
# 卡片上那个按钮是启停切换，文案要说清"再点会怎样"，避免误以为只是启动。
if [ "$RUNNING" = "1" ]; then
  DESC="运行中 | WebUI http://127.0.0.1:$WEB_PORT | 点 ▶ 停止"
else
  DESC="已停止 | 点 ▶ 启动"
fi

if [ "$1" = "-q" ]; then
  echo "$DESC"
  exit 0
fi

# ---------- 收集信息 ----------
# 版本: 取 magpie 二进制自身的版本 (它自带自动更新, 会跟着变)
# 必须给 HOME, 否则 magpie 会往只读的 /.config 写配置并污染输出
VERSION=$(HOME="$magpie_path/data" "$magpie_path/bin/magpie" --version 2>/dev/null \
  | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
[ -n "$VERSION" ] || VERSION="未知"

# 二进制大小 (MB)
BIN_BYTES=$(stat -c %s "$magpie_path/bin/magpie" 2>/dev/null)
if [ -n "$BIN_BYTES" ] && [ "$BIN_BYTES" -gt 0 ] 2>/dev/null; then
  BIN_SIZE="$((BIN_BYTES / 1048576)) MB"
else
  BIN_SIZE="未知"
fi

# 运行时长 / 内存
UPTIME="—"
MEM="—"
# v0.7.8: 额外给出启动时刻（epoch），面板据此实时算运行时长。
# 原来的 uptime 字段是生成 status.json 那一刻的快照，而 status.sh 只在启停时
# 跑一次，面板每 5 秒重读同一文件，显示的时长永远不变。
START_EPOCH=0
if [ "$RUNNING" = "1" ]; then
  START_TICKS=$(awk '{print $22}' "/proc/$PID/stat" 2>/dev/null)
  SYS_UP=$(awk '{print int($1)}' /proc/uptime 2>/dev/null)
  HZ=$(getconf CLK_TCK 2>/dev/null)
  [ -n "$HZ" ] || HZ=100
  if [ -n "$START_TICKS" ] && [ -n "$SYS_UP" ]; then
    SECS=$((SYS_UP - START_TICKS / HZ))
    [ "$SECS" -lt 0 ] && SECS=0
    D=$((SECS / 86400)); H=$(((SECS % 86400) / 3600)); M=$(((SECS % 3600) / 60))
    if [ "$D" -gt 0 ]; then UPTIME="$D 天 $H 小时"
    elif [ "$H" -gt 0 ]; then UPTIME="$H 小时 $M 分"
    elif [ "$M" -gt 0 ]; then UPTIME="$M 分"
    else UPTIME="$SECS 秒"; fi
  fi
  # 进程启动时刻 = 现在 - 已运行秒数
  _start_secs=$((START_TICKS / HZ))
  START_EPOCH=$(( $(date +%s) - (SYS_UP - _start_secs) ))
  RSS_KB=$(awk '/VmRSS/{print $2}' "/proc/$PID/status" 2>/dev/null)
  [ -n "$RSS_KB" ] && MEM="$((RSS_KB / 1024)) MB"
fi

# 局域网 IP
# 只认真实网卡上的地址: 排除回环、链路本地、以及代理软件 TUN 常用的 fake-ip 段
# (mihomo / Clash 用 198.18.0.0/15)。不排除的话面板会显示 http://198.18.0.0:3425/v1,
# 那个地址谁也连不上。规则与 scripts/magpie.service 的 lan_ip() 保持一致。
is_usable_lan_ip() {
  case "$1" in
    ''|0.0.0.0|127.*|169.254.*|198.18.*|198.19.*) return 1 ;;
  esac
  return 0
}

lan_ip() {
  for _if in wlan0 wlan1 ccmni0 ccmni1; do
    for _a in $(ip -4 addr show "$_if" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p'); do
      is_usable_lan_ip "$_a" && { echo "$_a"; return 0; }
    done
  done
  for _a in $(ip -4 -o addr show 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p'); do
    is_usable_lan_ip "$_a" && { echo "$_a"; return 0; }
  done
  return 1
}

LAN_IP=$(lan_ip)

# WebUI 带密钥地址 / 控制台访问密码
WEB_URL=$(cat "$magpie_path/run/web.url" 2>/dev/null)
[ -n "$WEB_URL" ] || WEB_URL=""
WEB_KEY=$(cat "$magpie_path/data/web.key" 2>/dev/null)
[ -n "$WEB_KEY" ] || WEB_KEY=""

# API 网关访问密钥
# 由 magpie gateway-key add 创建, 存在 caller-keys.json 的 "secret" 字段。
# 回环访问不校验, 开放局域网时必需。没有 key 时留空, 面板显示"未创建"。
API_KEY=""
if [ -x "$magpie_path/bin/magpie" ]; then
  API_KEY=$(HOME="$magpie_path/data" MAGPIE_HOME="$magpie_path/data" \
    "$magpie_path/bin/magpie" gateway-key list 2>/dev/null \
    | sed -n 's/^[0-9a-f]\{16,\}[[:space:]]\+[^[:space:]]\+[[:space:]]\+enabled[[:space:]]\+\(sk-[^[:space:]]*\)[[:space:]].*/\1/p' \
    | head -1)
fi
if [ -z "$API_KEY" ]; then
  _cf="$magpie_path/data/.config/magpie/caller-keys.json"
  [ -f "$_cf" ] && API_KEY=$(sed -n 's/.*"secret"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_cf" 2>/dev/null | head -1)
fi

# 是否已开放局域网 (监听 0.0.0.0 / 具体 IP, 而不是 127.0.0.1)
case "$MAGPIE_ADDR" in
  127.0.0.1:*|localhost:*) LAN_OPEN=0 ;;
  *)                       LAN_OPEN=1 ;;
esac

# ---------- 写 status.json ----------
# 只写纯 ASCII, 避免编码问题
# v0.7.5: 以前直接 cat > 覆盖，面板 fetch 正好撞上写入会读到半截 JSON。
# 改成写临时文件再原子 mv。
cat > "$MODDIR/webroot/status.json.tmp" <<EOF
{
  "running": $([ "$RUNNING" = "1" ] && echo true || echo false),
  "version": "$VERSION",
  "binSize": "$BIN_SIZE",
  "pid": "$PID",
  "uptime": "$UPTIME",
  "mem": "$MEM",
  "apiPort": $PORT,
  "apiUrl": "http://127.0.0.1:$PORT/v1",
  "apiUrlRoot": "http://127.0.0.1:$PORT",
  "apiKey": "$API_KEY",
  "webPort": $WEB_PORT,
  "webUrl": "http://127.0.0.1:$WEB_PORT",
  "webUrlKey": "$WEB_URL",
  "webKey": "$WEB_KEY",
  "lanIp": "$LAN_IP",
  "lanOpen": $([ "$LAN_OPEN" = "1" ] && echo true || echo false),
  "lanApiUrl": "$([ -n "$LAN_IP" ] && echo "http://$LAN_IP:$PORT/v1")",
  "lanWebUrl": "$([ -n "$LAN_IP" ] && echo "http://$LAN_IP:$WEB_PORT")",
  "startedAt": ${START_EPOCH:-0},
  "updated": "$(date +'%H:%M:%S')"
}
EOF
chmod 600 "$MODDIR/webroot/status.json.tmp" 2>/dev/null \
  && mv -f "$MODDIR/webroot/status.json.tmp" "$MODDIR/webroot/status.json" 2>/dev/null

# 顺手同步 version.txt：面板顶部徽标和「当前版本」读的是这个文件。
# 以前只靠 service.sh 的 5 秒循环写，循环没起来就长期停在旧值，
# 于是出现「顶部 v0.1.6165、实际 0.1.6209」这种自相矛盾。
# 现在 status.json 与 version.txt 在同一处、同一时刻写，值必然一致。
if [ -n "$VERSION" ] && [ "$VERSION" != "未知" ]; then
  printf '%s\n' "$VERSION" > "$MODDIR/webroot/version.txt.tmp" 2>/dev/null \
    && chmod 644 "$MODDIR/webroot/version.txt.tmp" 2>/dev/null \
    && mv -f "$MODDIR/webroot/version.txt.tmp" "$MODDIR/webroot/version.txt" 2>/dev/null
fi

# ---------- 写日志尾 (纯文本, 供面板直接 fetch) ----------
LOG_SRC="$magpie_path/run/magpie.log"
LOG_OUT=$MODDIR/webroot/lastlog.txt
if [ -f "$LOG_SRC" ]; then
  tail -n 30 "$LOG_SRC" > "$LOG_OUT" 2>/dev/null
else
  echo "(暂无日志, 服务可能还没启动过)" > "$LOG_OUT"
fi

# ---------- 写 KSU 描述 ----------
for c in /data/adb/ksud /data/adb/ap/bin/ksud; do
  if [ -x "$c" ]; then
    KSU_MODULE=magpie "$c" module config set override.description "$DESC" >/dev/null 2>&1
    break
  fi
done
