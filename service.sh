#!/system/bin/sh
# ============================================================
# Magpie for Android - 开机启动 (late_start service)
# 等系统启动完成后拉起 magpie
# ============================================================

# 路径解析：$0 可能是裸文件名（cd 进目录直接 sh service.sh），
# 用 dirname 兜底；再从脚本自身位置推导模块目录，装到任意文件夹都能跑。
MODDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi
[ -n "$MODDIR" ] || exit 0

# ---------- 数据目录 (v2.6.4): 与 magpie.service / status.sh 同一口径 ----------
# 配置里 magpie_path 显式指定且存在就用它；留空时若旧布局 /data/adb/magpie/data 在，沿用它；否则模块目录
MP="$MODDIR"
if [ -f "$MODDIR/scripts/magpie.config" ]; then
  . "$MODDIR/scripts/magpie.config" 2>/dev/null
  if [ -n "${magpie_path:-}" ] && [ -d "$magpie_path" ]; then
    MP="$magpie_path"
  elif [ -z "${magpie_path:-}" ] && [ -d /data/adb/magpie/data ]; then
    MP=/data/adb/magpie
  fi
fi

# 把当前模块路径写给 WebUI（页面按钮要拼脚本绝对路径，不能写死安装位置）
mkdir -p "$MODDIR/webroot" 2>/dev/null
printf '%s\n' "$MODDIR" > "$MODDIR/webroot/module_dir.txt" 2>/dev/null \
  && chmod 644 "$MODDIR/webroot/module_dir.txt" 2>/dev/null

# 模块被禁用则退出
[ -f "$MODDIR/disable" ] && exit 0

# ---------- 模块骨架自愈 (v1.0) ----------
# KSU 安装或重启时，会用 /data/adb/modules_update/<id> 整体覆盖模块目录。
# 只要那份暂存目录不完整，action.sh 和 webroot 就会一起消失 —— 表现就是
# 「运行」按钮和 WebUI 按钮都没了。安装时把骨架备份到数据目录，
# 这里每次启动检查一遍，缺什么补什么。
_bak="$MODDIR/module-backup"
if [ -d "$_bak" ]; then
  for _f in action.sh service.sh uninstall.sh module.prop install.sh; do
    if [ ! -f "$MODDIR/$_f" ] && [ -f "$_bak/$_f" ]; then
      if cp -f "$_bak/$_f" "$MODDIR/$_f" 2>/dev/null; then
        chmod 755 "$MODDIR/$_f" 2>/dev/null
        echo "$(date +'%Y-%m-%d %H:%M:%S') 自愈: 补回 $_f" >> "$MP/run/selfheal.log" 2>/dev/null
      fi
    fi
  done
  for _d in scripts webroot; do
    if [ ! -d "$MODDIR/$_d" ] && [ -d "$_bak/$_d" ]; then
      if cp -a "$_bak/$_d" "$MODDIR/$_d" 2>/dev/null; then
        echo "$(date +'%Y-%m-%d %H:%M:%S') 自愈: 补回 $_d/" >> "$MP/run/selfheal.log" 2>/dev/null
      fi
    fi
  done
  if [ ! -f "$MODDIR/webroot/index.html" ] && [ -f "$_bak/webroot/index.html" ]; then
    mkdir -p "$MODDIR/webroot" 2>/dev/null
    if cp -f "$_bak/webroot/index.html" "$MODDIR/webroot/index.html" 2>/dev/null; then
      chmod 644 "$MODDIR/webroot/index.html" 2>/dev/null
      echo "$(date +'%Y-%m-%d %H:%M:%S') 自愈: 补回 webroot/index.html" >> "$MP/run/selfheal.log" 2>/dev/null
    fi
  fi
fi

# 调度独立于主服务；手动停止时只保留已启用的定时调度。
# 定时启停已由 Fta 移除：sh "$MODDIR/scripts/magpie-schedule.sh" ensure >/dev/null 2>&1

# 手动停止跨重启保留：不创建守护、日志同步或联网预热任务。
if [ -f "$MP/run/.user_stopped" ] || [ -f "$MODDIR/run/.user_stopped" ]; then
  sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1
  exit 0
fi

# ---------- 单实例保护 (v0.7.6) ----------
# service.sh 会 fork 出三个常驻子 shell（开机启动块 / 日志刷新 / watchdog），
# 主脚本随即退出。以前没有任何互斥：重复执行一次（手动排障、模块重装后手动跑、
# 某些管理器重复调用）就会变成两套 watchdog 并行，互相抢"检测到未运行就拉起"，
# 实测能叠到 3 套 —— 会反复重启 magpie、抢 3425 端口、日志互相覆盖。
# 这里扫 /proc 判断是否已有实例：三个子 shell 的 cmdline 都含本脚本路径，
# 只要存在就是已有实例在跑，直接退出。排除自身 PID 避免误判。
# v2.1: 只认「解释器直接执行本脚本」这一种命令行。
# 旧逻辑用 *"$MODDIR/service.sh"* 通配，终端里 cat/grep/vi 这个文件、
# 或任何命令行里带该路径的进程都会被当成已有实例 —— 结果是日志同步循环
# 永远起不来，webroot/version.txt 停在旧版本（面板"当前版本"不更新）。
_svc_self="$MODDIR/service.sh"
for _p in /proc/[0-9]*; do
  _pid=${_p#/proc/}
  [ "$_pid" = "$$" ] && continue
  [ -r "$_p/cmdline" ] || continue
  _cmd=$(timeout 2 /system/bin/toybox tr '\0' ' ' < "$_p/cmdline" 2>/dev/null)
  # 必须形如 "sh /path/service.sh" 或 "busybox sh /path/service.sh"，
  # 且脚本路径是第一个参数（后面不能再有别的脚本参数）。
  case "$_cmd" in
    "sh $_svc_self "|"sh $_svc_self"|*/busybox" sh $_svc_self "*|"busybox sh $_svc_self "*)
      echo "$(date +'%Y-%m-%d %H:%M:%S') 已有 service.sh 实例在跑 (pid $_pid)，本次退出" \
        >> "$MP/run/watchdog.log" 2>/dev/null
      exit 0
      ;;
  esac
done


# 日志阈值: 超过 5 MB 就归档
LOG_MAX_BYTES=5242880

# 日志超限则归档为 .1 (只留一份, 不会无限堆积)
# 必须在 magpie 启动前调用: 进程一旦打开日志 fd,
# mv 之后新写入仍会进旧文件, 清理就等于没做。
rotate_log() {
  _f="$1"
  [ -f "$_f" ] || return 0
  _sz=$(stat -c %s "$_f" 2>/dev/null)
  [ -n "$_sz" ] || return 0
  if [ "$_sz" -gt "$LOG_MAX_BYTES" ] 2>/dev/null; then
    # 【2026-11-05 v0.7.5 修】原来是 mv + 新建空文件。如果 magpie 正在运行，
    # 它的 fd 1/2 指向旧 inode，mv 之后日志会写到 magpie.log.1 而不是新文件，
    # 面板 lastlog 和体积统计全部失真（实测 fd 与主文件 inode 不一致）。
    # 正确做法是 copytruncate：复制到 .1，再原地截断同一个 inode。
    cp -f "$_f" "$_f.1" 2>/dev/null
    if [ -s "$_f.1" ]; then
      : > "$_f" 2>/dev/null
      chmod 0600 "$_f" 2>/dev/null
      echo "$(date +'%Y-%m-%d %H:%M:%S') 日志已超 5MB, 已归档为 ${_f##*/}.1" \
        >> "$_f" 2>/dev/null
    else
      rm -f "$_f.1" 2>/dev/null
    fi
  fi
}

# 清理所有日志
clean_logs() {
  # 运行目录: 默认就是模块目录；配置里显式指定且存在才覆盖
  _conf="$MODDIR/scripts/magpie.config"
  _mp="$MODDIR"
  # shellcheck disable=SC1090
  [ -f "$_conf" ] && . "$_conf" 2>/dev/null
  [ -n "${magpie_path:-}" ] && [ -d "$magpie_path" ] && _mp="$magpie_path"

  rotate_log "$_mp/run/magpie.log"
}

# 后台等待, 不阻塞开机
(
  # magpie 只用到 /data/adb, boot_completed 时早已可用, 不需要等用户解锁
  until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 3
  done

  # 启动前先清理日志
  clean_logs

  # 启动前修一次 npm 缓存。
  # 这一步很关键: magpie 一启动就会重查 npm, 而 /api/plugins/npm 有 8 秒硬超时,
  # 一次查 60+ 个包必然只成功一部分, 失败的直接写成 {"info":{"weekly":0}}
  # 且不会自动重试 —— 于是插件市场整片变成「即将上线」。
  # --preseed 只改缓存文件、不重启服务, 因为服务这时还没起来。
  # 失败不影响主服务启动。
  sh "$MODDIR/scripts/magpie-npm-heal.sh" --preseed --quiet >/dev/null 2>&1

  # 用户手动停过（WebUI 的「停止」按钮会写 run/.user_stopped），
  # 开机就别再把它拉起来，否则昨天点过的"停止"重启后白点。
  if [ -f "$MP/run/.user_stopped" ] || [ -f "$MODDIR/run/.user_stopped" ]; then
    echo "$(date +'%Y-%m-%d %H:%M:%S') 用户已手动停止, 开机不拉起" \
      >> "$MP/run/watchdog.log" 2>/dev/null
    sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1
    exit 0
  fi

  sh "$MODDIR/scripts/magpie.service" start

  # 更新管理器里显示的模块状态
  sh "$MODDIR/scripts/status.sh"

  # 启动后自检一次: 把"插件到底能不能装"跑一遍真机验证, 结果写进
  # magpie.log, 面板「日志」页直接能看到。已通过过就不再跑。
  sh "$MODDIR/scripts/magpie-selfcheck.sh" --auto >/dev/null 2>&1
) &

# ---------- 面板日志: 每 5 秒把 magpie.log 尾部刷进 webroot ----------
# v0.4 只有 status.sh 在服务启停时写一次 lastlog.txt, 所以面板「日志」页
# 永远是启动那一刻的快照 —— 之后装插件报的错根本不会出现在里面。
(
  LOG_SRC="$MP/run/magpie.log"
  DST="$MODDIR/webroot/lastlog.txt"
  NEW="$DST.new"
  # 2026-11-04 修: 这两个变量以前从未定义, 导致 webroot/version.txt 永远不生成,
  # 面板「当前版本」一直显示 —。
  VER_SRC="$MP/run/bin-version"
  VER_DST="$MODDIR/webroot/version.txt"
  while :; do
    if [ -f "$LOG_SRC" ]; then
      tail -n 40 "$LOG_SRC" > "$NEW" 2>/dev/null
      # 内容没变就不写, 少磨损闪存
      if ! cmp -s "$NEW" "$DST" 2>/dev/null; then
        chmod 644 "$NEW" 2>/dev/null
        mv -f "$NEW" "$DST" 2>/dev/null
      else
        rm -f "$NEW" 2>/dev/null
      fi
    fi
    if [ -f "$VER_SRC" ] && ! cmp -s "$VER_SRC" "$VER_DST" 2>/dev/null; then
      cp -f "$VER_SRC" "$VER_DST.tmp" 2>/dev/null \
        && chmod 644 "$VER_DST.tmp" 2>/dev/null \
        && mv -f "$VER_DST.tmp" "$VER_DST" 2>/dev/null
    fi
    # 2026-12-14: status.json 里的 uptime 是生成时的快照，面板每 5 秒重读同一份文件，
    # 不重跑 status.sh 就会一直显示「12 秒」。每 3 轮（15 秒）刷新一次，兼顾显示与闪存。
    _st_tick=$(( ${_st_tick:-0} + 1 ))
    if [ $((_st_tick % 3)) -eq 0 ]; then
      sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1
    fi
    sleep 5
  done
) &

# ---------- 守护: 进程被杀了就拉起来 ----------
# magpie 是前台服务性质的常驻程序, 但用户"杀掉后台"/清理类工具/系统内存压力
# 都可能直接 kill 掉它, 而 service.sh 只在开机时跑一次, 不会自动恢复。
# 这里常驻一个看门狗, 发现进程没了就重新拉起。
(
  WATCH_LOG="$MP/run/watchdog.log"
  # 省电(2026-11-03): 启动宽限门闩。magpie.service start 之前会先跑
  # npm-heal --preseed(联网几十秒), 这段时间 pidof 查不到 magpie, 20s 一轮的
  # 旧逻辑会反复抢跑, 拉起多个实例互抢 3425 端口并互相打崩, 形成重启风暴
  # (watchdog.log 两天 35 次 "检测到 magpie 未运行")。每次拉起后 180s 内不再重试。
  GATE="$MP/run/.watch_gate"

  wlog() { echo "$(date +'%Y-%m-%d %H:%M:%S') $1" >> "$WATCH_LOG" 2>/dev/null; }

  # v2.6.8: 看门狗自愈候选与 scripts/magpie.service 选型口径一致 —— 遍历全部候选按版本号取最大
  _ver_gt() { _vg_i=1; while [ "$_vg_i" -le 3 ]; do _vg_x=$(echo "$1"|cut -d. -f"$_vg_i"); _vg_y=$(echo "$2"|cut -d. -f"$_vg_i"); [ -n "$_vg_x" ]||_vg_x=0; [ -n "$_vg_y" ]||_vg_y=0; [ "$_vg_x" -gt "$_vg_y" ] 2>/dev/null && return 0; [ "$_vg_x" -lt "$_vg_y" ] 2>/dev/null && return 1; _vg_i=$((_vg_i+1)); done; return 1; }

  while :; do
    sleep 20
    # Bun 看门狗自愈: 运行中实例的 MAGPIE_BUN 指向的文件没了/空了就按实例环境重建
    if [ -f "$MP/run/magpie.pid" ]; then
      _mpid=$(cat "$MP/run/magpie.pid" 2>/dev/null)
      [ -n "$_mpid" ] && [ -d "/proc/$_mpid" ] && {
        _mb=$(timeout 2 /system/bin/toybox tr '\0' '\n' < "/proc/$_mpid/environ" 2>/dev/null | sed -n 's/^MAGPIE_BUN=//p' | head -1)
        if [ -n "$_mb" ] && { [ ! -x "$_mb" ] || [ ! -s "$_mb" ]; }; then
          _sb=""; _sv=""
          for _c in "$MP/data/.config/magpie/runtimes/bun"/*/magpie-bun "$MP/bun/magpie-bun" "$MP/bun/magpie-bun.pristine" "$MP/data/.cache/magpie/bun"/*/magpie-bun; do
            [ -x "$_c" ] && [ -s "$_c" ] || continue
            _v=$("$_c" --version 2>/dev/null | head -1 | tr -d ' \r'); _v=${_v%%+*}
            case "$_v" in [0-9]*.[0-9]*.[0-9]*) ;; *) continue ;; esac
            if [ -z "$_sv" ] || _ver_gt "$_v" "$_sv"; then _sb="$_c"; _sv="$_v"; fi
          done
          if [ -n "$_sb" ]; then
            _sd=$(dirname "$_mb"); mkdir -p "$_sd" 2>/dev/null
            rm -f "$_mb" 2>/dev/null
            busybox cp -f "$_sb" "$_sd/.magpie-bun.tmp" 2>/dev/null || cp -f "$_sb" "$_sd/.magpie-bun.tmp" 2>/dev/null
            chmod 755 "$_sd/.magpie-bun.tmp" 2>/dev/null
            busybox mv -f "$_sd/.magpie-bun.tmp" "$_mb" 2>/dev/null || mv -f "$_sd/.magpie-bun.tmp" "$_mb" 2>/dev/null
            [ -s "$_mb" ] && wlog "Bun 缓存丢失/损坏, 已按实例环境自愈重建: $_mb (版本 ${_sv:-?})"
          fi
        fi
      }
    fi

    # 模块被禁用 / 被删除了, 守护自动退出
    [ -f "$MODDIR/disable" ] && { wlog "模块已禁用, 守护退出"; exit 0; }
    [ -d "$MODDIR" ] || exit 0

    # 用户主动停过服务 (status 里没有进程但存在 stop 标记) 就不要强行拉起
    if [ ! -f "$MP/run/.user_stopped" ] && [ ! -f "$MODDIR/run/.user_stopped" ]; then
      if ! pidof magpie >/dev/null 2>&1; then
        _now=$(date +%s)
        _gate=$(cat "$GATE" 2>/dev/null)
        # v0.7.0: 刚做过本体更新（.just_updated）时不走 180s 长宽限，
        # 否则更新脚本收尾时把 magpie 连带杀掉，这里会白等 3 分钟。
        _gate_limit=180
        _ju="$MP/run/.just_updated"
        if [ -f "$_ju" ]; then
          _jt=$(cat "$_ju" 2>/dev/null)
          case "$_jt" in
            ''|*[!0-9]*) : ;;
            *) [ $((_now - _jt)) -lt 120 ] && _gate_limit=10 ;;
          esac
        fi
        if [ -n "$_gate" ] && [ $((_now - _gate)) -lt "$_gate_limit" ] 2>/dev/null; then
          : # 启动宽限期内, 让它自己起来
        else
          echo "$_now" > "$GATE" 2>/dev/null
          wlog "检测到 magpie 未运行, 重新拉起"
          sh "$MODDIR/scripts/magpie-npm-heal.sh" --preseed --quiet >/dev/null 2>&1
          sh "$MODDIR/scripts/magpie.service" start >>"$WATCH_LOG" 2>&1
          sh "$MODDIR/scripts/status.sh" >/dev/null 2>&1
          echo "$(date +%s)" > "$GATE" 2>/dev/null
          rm -f "$_ju" 2>/dev/null
        fi
      else
        rm -f "$GATE" 2>/dev/null
        # 换 WiFi / 换运营商后系统 DNS 会变, 变了就重写注入的 resolv.conf,
        # 不然 magpie 一直用旧上游 (航班/家里/公司三种网络来回切时必现)
        sh "$MODDIR/scripts/magpie.service" dns >/dev/null 2>&1
      fi
    fi

    # 日志超过 5MB 就归档
    _sz=$(stat -c %s "$WATCH_LOG" 2>/dev/null)
    if [ -n "$_sz" ] && [ "$_sz" -gt 5242880 ] 2>/dev/null; then
      mv -f "$WATCH_LOG" "$WATCH_LOG.1" 2>/dev/null
    fi

    # magpie.log 运行期轮转。
    # 【2026-11-05 v0.7.5 修】v0.7.4 用的是 `tail > .tail` + `mv`，那是错的：
    # magpie 进程把 fd 1/2 一直指向这个文件，mv 之后进程还在往"已删除"的旧
    # inode 写，新文件永远不涨 —— 等于把日志切断丢掉了。
    # 正确做法是 copytruncate：先把末 1MB 复制到 .1，再原地截断同一个 inode，
    # 进程 fd 不受影响，后续写入继续落在原文件。
    _ml="$MP/run/magpie.log"
    if [ -f "$_ml" ]; then
      _ms=$(stat -c %s "$_ml" 2>/dev/null)
      if [ -n "$_ms" ] && [ "$_ms" -gt 5242880 ] 2>/dev/null; then
        tail -c 1048576 "$_ml" > "$_ml.1" 2>/dev/null
        if [ -s "$_ml.1" ]; then
          : > "$_ml" 2>/dev/null
          chmod 666 "$_ml" 2>/dev/null
          wlog "magpie.log 超 5MB，已截断（末 1MB 存在 magpie.log.1）"
        else
          rm -f "$_ml.1" 2>/dev/null
        fi
      fi
    fi
  done
) &

# ============================================================
# v0.5.1 修复: 两条更新链路
#
# 1) 插件自动更新
#    magpie 内置的自动升级（设置里 updateEvery，默认 6h）在部分机器上会
#    静默失效：plugin-updates.json 的 checked 一直在刷新、plugins/ 下的
#    package.json 与 bun.lock 的 mtime 也在变，但版本不涨，日志里既没有
#    "updated the plugin ..." 也没有报错。这里用 CLI 定时补一次，
#    实测幂等、已是最新时 1 秒内结束。
#    日志: $MP/run/plugin-autoupdate.log
# ------------------------------------------------------------
# (后台自动更新已禁用 2026-11-04, 改用手动按钮) ( sh "$MODDIR/scripts/magpie-plugin-autoupdate.sh" loop ) &

# 2) 本体（CLI 二进制）自动更新
#    官方更新会 302 到 release-assets.githubusercontent.com，该域名在本机
#    常年超时（magpie.log 里反复 "update: context deadline exceeded"），
#    所以 magpie 自带的更新从来没成功过。这里改走 GitHub 镜像下载同一份
#    release 资产，校验（ELF + 体积 + 实际跑 --version）通过才原子替换，
#    替换后服务 60 秒内没起来会自动回滚旧二进制。
#    关掉: touch $MODDIR/.no-bin-autoupdate
#    日志: $MP/run/bin-update.log
# ------------------------------------------------------------
# (后台自动更新已禁用 2026-11-04, 改用手动按钮) ( sh "$MODDIR/scripts/magpie-bin-update.sh" loop ) &

