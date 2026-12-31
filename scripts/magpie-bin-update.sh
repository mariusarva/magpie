#!/system/bin/sh
# ============================================================
# Magpie for Android - 本体（CLI 二进制）自动更新  (module v0.5.1 起)
#
# 为什么需要它:
#   上游 release 的下载地址会 302 到 release-assets.githubusercontent.com，
#   这台机器上该域名常年超时（magpie.log 里反复出现
#   "update: context deadline exceeded" / "dial tcp 20.205.243.166:443: i/o timeout"），
#   于是 magpie 自带的更新永远失败，版本停在 0.1.1888。
#   本脚本只做一件事：用同一个 GitHub release 资产的镜像把它下下来，
#   校验（ELF + 体积 + `--version` 实际跑一遍）通过后原子替换；
#   替换后服务 60 秒内没起来就自动回滚到旧二进制。
#
# 用法:
#   magpie-bin-update.sh            检查并更新一次
#   magpie-bin-update.sh --check    只报版本，不下载
#
# 安全开关:
#   touch /data/adb/fta-magpie/.no-bin-autoupdate   彻底关掉自动更新本体
#
# 可调项（/data/adb/fta-magpie/scripts/magpie.config）:
#   MAGPIE_BIN_UPDATE=1                 0 关闭
#   MAGPIE_BIN_CHECK_EVERY=1800         检查间隔秒数，默认 30 分钟
#   MAGPIE_BIN_WIFI_ONLY=1              只在 Wi-Fi 下下载，默认开（0 = 移动网络也下）
#   MAGPIE_BIN_KEEP=2                   备份保留份数，默认 2（每份 61 MB，超出的自动删）
#   MAGPIE_GH_MIRRORS="gh-proxy.com ghfast.top"
#                                      GitHub 前缀镜像，按顺序试，直连兜底
#
# 上游发版很勤（一天好几个），而检查一次只要 1 秒、下载要 61 MB，
# 所以是「勤检查、有条件才下载」：默认每 30 分钟看一次，只在 Wi-Fi 下真正下载。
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
BIN="$DATA/bin/magpie"
RUN="$DATA/run"
LOG="$RUN/bin-update.log"
STAMP="$RUN/bin-update.last"
BAD="$RUN/bin-bad-versions"
LOCKDIR="$RUN/bin-update.lock.d"
MAXLOG=1048576

AUTO=${MAGPIE_BIN_UPDATE:-1}
EVERY=${MAGPIE_BIN_CHECK_EVERY:-${MAGPIE_BIN_UPDATE_EVERY:-1800}}
WIFI_ONLY=${MAGPIE_BIN_WIFI_ONLY:-1}
KEEP=${MAGPIE_BIN_KEEP:-2}
VERFILE="$RUN/bin-version"
# 候选镜像：下载前实测速度，快的排前面；都不通才直连。
# 同一镜像不同时段能差 4 倍（实测 gh-proxy 0.86MB/s ↔ 0.20MB/s），
# 所以不能固定顺序，每次挑当时最快的。
MIRRORS=${MAGPIE_GH_MIRRORS:-"ghfast.top gh-proxy.com ghproxy.net gh-proxy.net ghproxy.cc gh.llkk.cc"}
RELEASE_API="https://api.github.com/repos/yetone/magpie-releases/releases/latest"

log() {
  [ -d "$RUN" ] || mkdir -p "$RUN" 2>/dev/null
  echo "$(date +'%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
  _sz=$(stat -c %s "$LOG" 2>/dev/null)
  if [ -n "$_sz" ] && [ "$_sz" -gt "$MAXLOG" ] 2>/dev/null; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
  fi
}

ver_of() { # $1=binary
  HOME="$DATA/data" "$1" --version 2>/dev/null | sed -n 's/^magpie \([0-9][0-9.]*\).*/\1/p' | tail -1
}

# 是否连着 Wi-Fi。
# 不能看 `ip route` 的 default：Android 用多张路由表（再加上 VPN 的 tun0），
# main 表里根本没有 default 行。这里用「WiFi 开关 + wlan0 拿到 IPv4」判断，
# 够用且不会误伤：WiFi 关掉时 wlan0 会 down、没有 inet。
# 2026-11-04 v0.6.6: HyperOS/MIUI 上 settings global wifi_on 取值是 2（开启），
# 老逻辑写死 =1 会恒判「不是 Wi-Fi」，手动更新还没开始下载就 return 1。
# 现在非 0/null 一律算开启，再用 wlan0 有 IPv4 作为真实连通判据。
on_wifi() {
  _w=$(settings get global wifi_on 2>/dev/null)
  case "$_w" in
    ''|0|null) return 1 ;;
  esac
  ip -4 addr show wlan0 2>/dev/null | grep -q "inet " || return 1
  return 0
}

# 面板要显示的当前本体版本（service.sh 每 5 秒把它同步进 webroot/version.txt）
write_version() {
  _v=${1:-$(ver_of "$BIN")}
  [ -n "$_v" ] || return 0
  [ -d "$RUN" ] || mkdir -p "$RUN" 2>/dev/null
  printf '%s\n' "$_v" > "$VERFILE" 2>/dev/null
}

# 面板更新区块读 webroot/update.json 显示「已是最新 X」；本脚本原先完全不碰它，
# 于是 CLI/App 触发更新后面板仍显示安装包自带的老版本号。
write_state() { # $1=版本(空则读二进制) $2=stage(默认 done)
  _st="$MODDIR/webroot/update.json"
  [ -d "$MODDIR/webroot" ] || return 0
  _sv=${1:-$(ver_of "$BIN")}
  [ -n "$_sv" ] || return 0
  _now=$(date +%s)
  printf '{"running":false,"stage":"%s","msg":"已是最新 %s","current":"%s","latest":"%s","ts":%s,"hb":%s}\n' \
    "${2:-done}" "$_sv" "$_sv" "$_sv" "$_now" "$_now" > "$_st" 2>/dev/null
  chmod 644 "$_st" 2>/dev/null
  return 0
}

# ---------- 备份清理 ----------
# 每升一次留一份 61 MB 的旧二进制，上游一天发好几版，不清理会一直涨。
# 只保留最近 N 份（按文件名里的时间戳倒序），正在用的和刚建的那份永远留。
# 只动 magpie-<版本>-<时间戳> 这种自己产生的文件，其它东西一概不碰。
prune_backups() {
  _keep=${KEEP:-2}
  case "$_keep" in
    ''|*[!0-9]*) _keep=2 ;;
  esac
  [ "$_keep" -ge 1 ] || _keep=1
  [ -d "$DATA/backup" ] || return 0

  _list=$(ls -1t "$DATA/backup"/magpie-[0-9]* 2>/dev/null)
  [ -n "$_list" ] || return 0

  _i=0
  _dropped=0
  for _f in $_list; do
    _i=$((_i + 1))
    [ "$_i" -le "$_keep" ] && continue
    # 保底：绝不删正在用的那个文件
    [ "$_f" = "$BIN" ] && continue
    rm -f "$_f" 2>/dev/null && _dropped=$((_dropped + 1))
  done
  [ "$_dropped" -gt 0 ] && log "清理旧备份 $_dropped 份（保留最近 $_keep 份）"
  return 0
}

asset_name() {
  case "$(uname -m)" in
    aarch64|arm64) echo "magpie-cli-linux-arm64" ;;
    armv7l|armv8l|arm) echo "magpie-cli-linux-arm" ;;
    x86_64|amd64) echo "magpie-cli-linux-amd64" ;;
    *) echo "" ;;
  esac
}

latest_tag() {
  for u in "$RELEASE_API"; do
    _t=$(/system/bin/curl -sfL -m 20 -H 'Accept: application/vnd.github+json' "$u" 2>/dev/null \
      | tr ',' '\n' | sed -n 's/.*"tag_name": *"\([vV]\{0,1\}[0-9][0-9.]*\)".*/\1/p' | head -1)
    [ -n "$_t" ] && { echo "${_t#v}"; return 0; }
  done
  for m in $MIRRORS; do
    _t=$(/system/bin/curl -sfL -m 20 "https://$m/$RELEASE_API" 2>/dev/null \
      | tr ',' '\n' | sed -n 's/.*"tag_name": *"\([vV]\{0,1\}[0-9][0-9.]*\)".*/\1/p' | head -1)
    [ -n "$_t" ] && { echo "${_t#v}"; return 0; }
  done
  return 1
}

verify_bin() { # $1=file $2=expect version
  _sz=$(stat -c %s "$1" 2>/dev/null)
  [ -n "$_sz" ] && [ "$_sz" -gt 10485760 ] 2>/dev/null || return 1
  _magic=$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d ' \n')
  [ "$_magic" = "7f454c46" ] || return 1
  chmod 755 "$1" 2>/dev/null
  _v=$(ver_of "$1")
  [ "$_v" = "$2" ] || return 1
  return 0
}

# 2026-11-04 v0.6.6: 镜像会「静默截断」——curl 返回 0，文件却少几十 MB。
# 旧逻辑看到文件非空就当成功，结果装了截断的二进制、--version 直接段错误。
# 现在：
#   1) 先从 GitHub API 取该版本资产的权威字节数（镜像只作中转）；
#   2) 每个镜像下不满就 -C - 续传，最多 3 次，还不行立刻换下一个镜像；
#   3) 字节数必须完全对上才算下载成功，交给 verify_bin 复核 ELF + --version。
DL_EXPECT=""

asset_size() { # $1=version $2=asset_name
  _j=""
  # 1) GitHub API 最权威
  for _s in "" $MIRRORS; do
    if [ -n "$_s" ]; then
      _a="https://$_s/https://api.github.com/repos/yetone/magpie-releases/releases/tags/v$1"
    else
      _a="https://api.github.com/repos/yetone/magpie-releases/releases/tags/v$1"
    fi
    _j=$(/system/bin/curl -sfL --connect-timeout 10 -m 20 \
        -H 'Accept: application/vnd.github+json' "$_a" 2>/dev/null)
    [ -n "$_j" ] || continue
    _n=$(printf '%s\n' "$_j" | awk -v want="$2" '
      index($0, "\"name\": \"" want "\"") { f = 1; next }
      f && match($0, /"size": *[0-9]+/) {
        s = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", s); print s; exit
      }')
    case "$_n" in
      ''|*[!0-9]*) : ;;
      *) echo "$_n"; return 0 ;;
    esac
  done
  # 2) 退而求其次：镜像 HEAD 的 Content-Length
  for _s in $MIRRORS; do
    _n=$(/system/bin/curl -sfIL --connect-timeout 10 -m 20 \
        "https://$_s/https://$1" 2>/dev/null | tr -d '\r' \
        | awk 'tolower($1)=="content-length:"{v=$2} END{print v}')
    case "$_n" in
      ''|*[!0-9]*) : ;;
      *) echo "$_n"; return 0 ;;
    esac
  done
  return 1
}

# 下载前给每个镜像探 1MB，按速度排序；失败/太慢的排最后。
# 结果缓存在 run/bin-mirror-rank，30 分钟内复用，避免每次检查都测速。
rank_mirrors() {
  _cache="$RUN/bin-mirror-rank"
  _now=$(date +%s)
  if [ -f "$_cache" ]; then
    _ts=$(sed -n '1s/^#//p' "$_cache" 2>/dev/null)
    case "$_ts" in ''|*[!0-9]*) _ts=0 ;; esac
    if [ $((_now - _ts)) -lt 1800 ]; then
      sed -n '2,$p' "$_cache" | tr '\n' ' '
      return 0
    fi
  fi
  _probe="https://github.com/yetone/magpie-releases/releases/download/v${1:-0}/$(asset_name 2>/dev/null)"
  _out=""
  for _m in $MIRRORS; do
    _sp=$(/system/bin/curl -sS -o /dev/null --connect-timeout 5 -m 12 -r 0-1048575 \
      -w '%{speed_download}' "https://$_m/https://$_probe" 2>/dev/null | tail -1)
    case "$_sp" in ''|*[!0-9.]*) _sp=0 ;; esac
    _out="$_out$_sp $_m\n"
  done
  # 按速度倒序，0 的落到底部（仍保留，全部失败时当兜底）
  _sorted=$(printf "%b" "$_out" | sort -rn -k1,1 | awk '{printf "%s ", $2}')
  { echo "#$_now"; printf '%s\n' "$_sorted" | tr ' ' '\n' | sed '/^$/d'; } > "$_cache" 2>/dev/null
  echo "$_sorted"
}

download() { # $1=version $2=dest
  _asset=$(asset_name)
  [ -n "$_asset" ] || { log "不支持的架构 $(uname -m), 跳过"; return 1; }
  _url="github.com/yetone/magpie-releases/releases/download/v$1/$_asset"

  DL_EXPECT=$(asset_size "$1" "$_asset")
  if [ -n "$DL_EXPECT" ]; then
    log "上游资产 $_asset = $_DL_EXPECT 字节"
  else
    log "取不到权威字节数，退回 ELF + 体积兜底"
  fi

  _ordered=$(rank_mirrors "$1")
  [ -n "$_ordered" ] || _ordered=$MIRRORS
  log "镜像顺序: $_ordered"
  for src in $_ordered ""; do
    if [ -n "$src" ]; then
      _u="https://$src/https://$_url"; _label="via $src"
    else
      _u="https://$_url"; _label="via 直连"
    fi
    rm -f "$2" 2>/dev/null
    _try=0
    while [ "$_try" -lt 3 ]; do
      _try=$((_try + 1))
      touch "$LOCKDIR" 2>/dev/null
      _before=$(stat -c %s "$2" 2>/dev/null || echo 0)
      /system/bin/curl -fL -C - --connect-timeout 10 -m 240 \
        --speed-time 30 --speed-limit 4096 -o "$2" "$_u" 2>/dev/null || true
      _now=$(stat -c %s "$2" 2>/dev/null || echo 0)
      if [ -n "$DL_EXPECT" ]; then
        if [ "$_now" = "$DL_EXPECT" ]; then
          log "下载成功 $_label（$_now 字节，续传 $_try 次）"
          return 0
        fi
      else
        if [ "$_now" -gt 10485760 ]; then
          log "下载成功 $_label（$_now 字节）"
          return 0
        fi
      fi
      # 一个字节都没涨：服务器不认 Range 或已经断了，整份重来
      if [ "$_now" = "$_before" ]; then rm -f "$2" 2>/dev/null; fi
      sleep 1
    done
    log "下载失败 $_label（$(stat -c %s "$2" 2>/dev/null || echo 0) / ${DL_EXPECT:-?} 字节），换下一个"
  done

  rm -f "$2" 2>/dev/null
  return 1
}



# ---------- 单实例锁 ----------
# 手动跑一次 + 开机循环醒来撞在一起时, 两个实例会各下载一份 61 MB,
# 后一个还会把刚装好的新版本当成"旧版本"备份 (2026-11-03 实测踩到)。
# v0.7.9 (2026-11-23): PID 会被系统复用。旧逻辑只做 kill -0，锁里残留的
# 7337 被 system_server 接走之后 kill -0 永远成功 -> acquire 永远失败 ->
# --check 静默无输出 -> 面板报「取不到上游版本，检查网络后重试」。
# 现在同时校验 cmdline 必须真的是本脚本，并给锁龄兜底。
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
    if lock_holder_alive "$_p" "magpie-bin-update.sh"; then
      return 1
    fi
    _mt=$(stat -c %Y "$LOCKDIR" 2>/dev/null)
    _age=0
    [ -n "$_mt" ] && _age=$(( $(date +%s) - _mt ))
    log "清理失效锁（pid=${_p:-空} 不属于更新进程，锁龄 ${_age}s）"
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
# magpie WebUI 设置里的「自动更新」开关就是 settings.json 的 noAutoUpdate。
# 模块自建的这条轮询以前完全不看它, 导致 UI 关了照样升级、升级还会重启服务
# 打断 3425 代理。这里改成以设置页为准: noAutoUpdate=true 就整轮跳过。
# 硬开关 .no-bin-autoupdate 仍然优先(存在则永远不更新)。
settings_autoupdate_off() {
  /system/bin/grep -q '"noAutoUpdate"[[:space:]]*:[[:space:]]*true' \
    "$DATA/data/.config/magpie/settings.json" 2>/dev/null
}

settings_autorestart_off() {
  /system/bin/grep -q '"autoRestart"[[:space:]]*:[[:space:]]*false' \
    "$DATA/data/.config/magpie/settings.json" 2>/dev/null
}

_do_update() {
  if [ "$1" != "--force" ] && [ "$1" != "--check" ] && settings_autoupdate_off; then
    log "设置页已关闭自动更新(noAutoUpdate), 跳过"
    return 0
  fi
  [ -f "$DATA/.no-bin-autoupdate" ] && { log "已通过 .no-bin-autoupdate 关闭"; return 1; }
  [ "$AUTO" = "0" ] && { log "已通过 MAGPIE_BIN_UPDATE=0 关闭"; return 1; }
  [ -x "$BIN" ] || { log "找不到 $BIN"; return 1; }

  _old=$(ver_of "$BIN")
  [ -n "$_old" ] || { log "读不到当前版本"; return 1; }

  if [ "$1" = "--check" ]; then
    _tag=$(latest_tag)
    echo "当前: ${_old:-?}  上游: ${_tag:-取不到}"
    [ -n "$_tag" ] && return 0
    # v0.7.9: 取不到版本要和「锁被占用」区分开，别一律甩给网络。
    log "取不到上游版本: api.github.com 直连与镜像 $MIRRORS 均失败"
    return 2
  fi

  _tag=$(latest_tag)
  if [ -z "$_tag" ]; then
    log "取不到上游版本（api.github.com 与镜像都不通），本次跳过"
    return 1
  fi
  # 校验失败过的版本记进黑名单，免得每次点更新都白下 61MB。
  if /system/bin/grep -qx "$_tag" "$BAD" 2>/dev/null; then
    log "上游 $_tag 在本机校验失败过（坏包），跳过（删 $BAD 可重试）"
    return 1
  fi
  if [ "$_tag" = "$_old" ]; then
    log "已是最新 $_old"
    date +%s > "$STAMP" 2>/dev/null
    write_version "$_old"
    prune_backups
    return 0
  fi

  # 手动更新（--force，面板按钮）永远不受 Wi-Fi 限制：用户点了就是要下，
  # 移动数据 / VPN / 热点都照下。MAGPIE_BIN_WIFI_ONLY 只对后台自动循环生效。
  if [ "$1" != "--force" ] && [ "$WIFI_ONLY" = "1" ] && ! on_wifi; then
    log "发现 $_tag（当前 $_old），但不是 Wi-Fi，等连上再下（MAGPIE_BIN_WIFI_ONLY=0 可关掉）"
    return 1
  fi

  log "发现新版本 $_old -> $_tag，开始下载"
  _new="$DATA/bin/magpie.dl"
  download "$_tag" "$_new" || { rm -f "$_new"; log "下载失败，保持 $_old"; return 1; }

  if ! verify_bin "$_new" "$_tag"; then
    _v=$(ver_of "$_new")
    _sz=$(stat -c %s "$_new" 2>/dev/null || echo 0)
    log "校验失败（体积/ELF/版本不符，实际 '${_v}'，$_sz 字节），丢弃"
    # 只有「字节数与上游一致」才认定是上游坏包；否则就是网络截断，不拉黑
    if [ -n "$DL_EXPECT" ] && [ "$_sz" = "$DL_EXPECT" ]; then
      [ -d "$RUN" ] || mkdir -p "$RUN" 2>/dev/null
      /system/bin/echo "$_tag" >> "$BAD" 2>/dev/null
      log "上游 $_tag 资产本身有问题，记入黑名单"
    fi
    rm -f "$_new"
    return 1
  fi

  mkdir -p "$DATA/backup" 2>/dev/null
  _bk="$DATA/backup/magpie-$_old-$(date +%Y%m%d-%H%M%S)"
  cp -f "$BIN" "$_bk" 2>/dev/null || { log "备份旧二进制失败，放弃更新"; rm -f "$_new"; return 1; }
  log "已备份旧版本 -> $_bk"
  prune_backups

  if ! mv -f "$_new" "$BIN" 2>/dev/null; then
    log "替换失败，回滚"
    cp -f "$_bk" "$BIN" 2>/dev/null
    chmod 755 "$BIN" 2>/dev/null
    rm -f "$_new"
    return 1
  fi
  chmod 755 "$BIN" 2>/dev/null

  if [ -f "$RUN/.user_stopped" ]; then
    log "已更新到 $_tag（用户手动停过服务，不自动重启）"
    date +%s > "$STAMP" 2>/dev/null
    write_version "$_tag"
    return 0
  fi

  if [ "$1" != "--force" ] && settings_autorestart_off; then
    log "已更新到 $_tag（设置页关闭了「Restart automatically」，不重启服务，下次重启生效）"
    date +%s > "$STAMP" 2>/dev/null
    write_version "$_tag"
    return 0
  fi

  sh "$MODDIR/scripts/magpie.service" restart >/dev/null 2>&1
  # v0.7.0: 更新完成后打个标记，让 watchdog 用短宽限快速接管（见 service.sh）
  [ -d "$RUN" ] && echo "$(date +%s)" > "$RUN/.just_updated" 2>/dev/null
  i=0
  while [ "$i" -lt 30 ]; do
    sleep 2
    # v0.7.0: pidof 可能命中刚死的 PID，必须校验 cmdline 确实是 magpie
    _p=""
    for _c in $(pidof magpie 2>/dev/null); do
      [ -r "/proc/$_c/cmdline" ] || continue
      case "$(timeout 2 /system/bin/toybox tr '\0' '\n' < "/proc/$_c/cmdline" 2>/dev/null | head -n 1)" in
        */magpie|magpie) _p=$_c; break ;;
      esac
    done
    if [ -n "$_p" ]; then
      log "已更新 $_old -> $_tag，服务运行中"
      date +%s > "$STAMP" 2>/dev/null
      write_version "$_tag"
      return 0
    fi
    i=$((i + 1))
  done

  log "新版本 60 秒内未起来，回滚到 $_old"
  cp -f "$_bk" "$BIN" 2>/dev/null
  chmod 755 "$BIN" 2>/dev/null
  sh "$MODDIR/scripts/magpie.service" restart >/dev/null 2>&1
  return 1
}

loop() {
  write_version
  sleep 300
  while :; do
    [ -f "$MODDIR/disable" ] && exit 0
    [ -d "$MODDIR" ] || exit 0
    if run_once; then
      _wait="$EVERY"
    else
      # 取不到版本 / 等 Wi-Fi / 下载失败：10 分钟后再看
      _wait=600
    fi
    sleep "$_wait"
  done
}

run_once() {
  # 3 = 锁被占用（独立退出码，面板据此区分"忙"与"网络不通"）
  acquire || { log "另一个更新进程在跑, 跳过"; return 3; }
  _do_update "$@"
  _rc=$?
  release
  [ "$_rc" = "0" ] && write_state "" done
  return $_rc
}

case "$1" in
  loop) loop ;;
  ""|once) run_once ;;
  --force) run_once --force ;;
  --check|-c) run_once --check ;;
  --prune) prune_backups; ls -1t "$DATA/backup"/magpie-[0-9]* 2>/dev/null || true ;;
  *)
    echo "用法: $0 [--check|--prune|once|loop]"
    exit 1
    ;;
esac
