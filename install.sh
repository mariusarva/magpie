#!/system/bin/sh
# ============================================================
# Magpie for Android - 安装脚本
#
# 安装位置不固定，本脚本按运行环境自行判断：
#   1) 在真实模块目录里运行（Fta 在线安装 / 手动解压后执行）：就地解压到该目录
#   2) KernelSU 只把 module.prop / install.sh / uninstall.sh 抽到临时目录执行：
#      解压到 /data/adb/modules_update/magpie 和 /data/adb/modules/magpie
#      （KSU 会把 modules_update/<id> 整体替换到 modules/<id>）
#
# 数据目录 = 模块目录（scripts/magpie.config 的 magpie_path 留空即跟随），
# 模块装到哪个文件夹，二进制 / 日志 / WebUI 数据就在哪，不需要改路径。
# ============================================================

MODID=magpie

# ---------- 0. 判定目标目录 ----------
SELF=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
SELFROOT=""
if [ -n "$SELF" ] && [ -f "$SELF/module.prop" ] && [ -d "$SELF/scripts" ]; then
  SELFROOT="$SELF"
fi

UP="${MODPATH:-/data/adb/modules_update/$MODID}"
LIVE="/data/adb/modules/$MODID"

if [ -n "$SELFROOT" ]; then
  TARGETS="$SELFROOT"
  FINAL="$SELFROOT"
else
  TARGETS="$UP $LIVE"
  FINAL="$LIVE"
fi

for _t in $TARGETS; do
  [ -d "$_t" ] && rm -f "$_t/install.log" 2>/dev/null
done

say() {
  echo "$1"
  for _t in $TARGETS; do
    [ -d "$_t" ] && echo "$(date +'%Y-%m-%d %H:%M:%S') $1" >> "$_t/install.log" 2>/dev/null
  done
}

# ---------- 1. 解压前保存现场（配置 / 已更新的本体，解压后还原） ----------
# 注意：Bun 不保留旧版。包内 bun/magpie-bun 是 Android(bionic) 构建，
# 随包升级；服务选型仍优先用户的 data/.config/magpie/runtimes/bun/*。

BP="/data/local/tmp/.magpie_install_bak.$$"
rm -rf "$BP" 2>/dev/null
mkdir -p "$BP" 2>/dev/null
for _d in $TARGETS; do
  [ -f "$_d/scripts/magpie.config" ] && { mkdir -p "$BP/config"; cp -f "$_d/scripts/magpie.config" "$BP/config/" 2>/dev/null; }
  [ -s "$_d/bin/magpie" ] && { mkdir -p "$BP/bin"; cp -f "$_d/bin/magpie" "$BP/bin/" 2>/dev/null; }
done

# ---------- 2. 解压 zip 到目标目录 ----------
if [ -n "$ZIPFILE" ] && [ -f "$ZIPFILE" ]; then
  for t in $TARGETS; do
    mkdir -p "$t" 2>/dev/null
    if unzip -o -q "$ZIPFILE" -d "$t" 2>/dev/null; then
      say "- 已解压到 $t"
    else
      say "! 解压失败：$t"
    fi
  done
else
  say "! 没有拿到 ZIPFILE（$ZIPFILE），跳过解压"
fi

# ---------- 3. 还原现场：用户配置 / 已更新过的本体 / 已放好的 Bun ----------
for _d in $TARGETS; do
  [ -f "$BP/config/magpie.config" ] && [ -d "$_d/scripts" ] && cp -f "$BP/config/magpie.config" "$_d/scripts/magpie.config" 2>/dev/null
  if [ -s "$BP/bin/magpie" ] && [ -d "$_d/bin" ]; then
    cp -f "$BP/bin/magpie" "$_d/bin/magpie" 2>/dev/null && chmod 755 "$_d/bin/magpie" 2>/dev/null
  fi
done
rm -rf "$BP" 2>/dev/null

# ---------- 4. 告知 WebUI 模块实际路径（页面按钮拼脚本绝对路径用） ----------
for _d in $TARGETS; do
  if [ -d "$_d/webroot" ]; then
    printf '%s\n' "$FINAL" > "$_d/webroot/module_dir.txt" 2>/dev/null \
      && chmod 644 "$_d/webroot/module_dir.txt" 2>/dev/null
  fi
done

# ---------- 5. 数据骨架 + 骨架备份（供 service.sh 开机自愈） ----------
mkdir -p "$FINAL/data" "$FINAL/run" "$FINAL/scripts" "$FINAL/webroot" 2>/dev/null

BAK="$FINAL/module-backup"
rm -rf "$BAK" 2>/dev/null
mkdir -p "$BAK" 2>/dev/null
for f in action.sh service.sh uninstall.sh module.prop install.sh; do
  [ -f "$FINAL/$f" ] && cp -f "$FINAL/$f" "$BAK/$f" 2>/dev/null
done
for d in scripts webroot; do
  [ -d "$FINAL/$d" ] && cp -a "$FINAL/$d" "$BAK/$d" 2>/dev/null
done
if [ -f "$BAK/action.sh" ] && [ -f "$BAK/webroot/index.html" ]; then
  say "- 骨架已备份到 $BAK（供开机自愈）"
else
  say "! 骨架备份不完整"
fi

# ---------- 5.1 包内 Bun 落位到 runtimes（服务按版本号取最大的那份） ----------
_pkg_bun="$FINAL/bun/magpie-bun"
if [ -x "$_pkg_bun" ]; then
  _bv=$("$_pkg_bun" --version 2>/dev/null | head -1 | tr -d ' \r')
  _bv=${_bv%%+*}
  case "$_bv" in
    [0-9]*.[0-9]*.[0-9]*)
      _rd="$FINAL/data/.config/magpie/runtimes/bun/$_bv"
      mkdir -p "$_rd" 2>/dev/null
      if [ ! -x "$_rd/magpie-bun" ]; then
        cp -f "$_pkg_bun" "$_rd/magpie-bun" 2>/dev/null \
          && chmod 755 "$_rd/magpie-bun" 2>/dev/null
      fi
      [ -x "$_rd/magpie-bun" ] && say "- 包内 Bun $_bv 已落位 runtimes/bun/$_bv"
      ;;
  esac
fi

# ---------- 5.2 前置：默认省电配置注入 (v2.6.6) ----------
# 新装/升级时把两个默认值写进 data/.config/magpie/settings.json：
#   redactModelOff=true（本地脱敏模型默认关）、pluginCheckins["trae-cn"]=false
# 规则：文件不存在 → 写最小 JSON；已存在 → 只补缺失键，已有键一个字节不动；
#      结构认不出（非逐行缩进 JSON）→ 跳过并记 install.log，绝不破坏原文件。
seed_defaults() {
  _sd_base="$1"
  _sd_dir="$_sd_base/data/.config/magpie"
  _sd_set="$_sd_dir/settings.json"
  mkdir -p "$_sd_dir" 2>/dev/null
  if [ ! -f "$_sd_set" ]; then
    if printf '{\n  "redactModelOff": true,\n  "pluginCheckins": {\n    "trae-cn": false\n  }\n}\n' > "$_sd_set" 2>/dev/null; then
      chmod 600 "$_sd_set" 2>/dev/null
      say "- 已写入默认 settings.json（redactModelOff=true / trae-cn=false）"
    else
      say "! 默认 settings.json 写入失败：$_sd_set"
    fi
    return 0
  fi

  _sd_bak="$_sd_set.seedtmp"
  cp -f "$_sd_set" "$_sd_bak" 2>/dev/null
  _sd_chg=0

  if ! grep -q '"redactModelOff"' "$_sd_set" 2>/dev/null; then
    if grep -q '^[ ]*"redactModelAuto"[ ]*:' "$_sd_set" 2>/dev/null; then
      sed -i 's|^\([ ]*\)"redactModelAuto"[ ]*:|\1"redactModelOff": true,\n\1"redactModelAuto":|' "$_sd_set" 2>/dev/null
      if grep -q '"redactModelOff"' "$_sd_set" 2>/dev/null; then
        _sd_chg=$((_sd_chg + 1))
      else
        cp -f "$_sd_bak" "$_sd_set" 2>/dev/null
        say "! redactModelOff 注入失败已回滚：$_sd_set"
      fi
    else
      say "- settings.json 无 \"redactModelAuto\" 行，跳过 redactModelOff 注入"
    fi
  fi

  if ! grep -q '"trae-cn"' "$_sd_set" 2>/dev/null; then
    if grep -q '^[ ]*"pluginCheckins"[ ]*:[ ]*{[ ]*$' "$_sd_set" 2>/dev/null; then
      sed -i 's|^\([ ]*"pluginCheckins"[[:space:]]*:[[:space:]]*{[[:space:]]*$\)|\1\n    "trae-cn": false,|' "$_sd_set" 2>/dev/null
      if grep -q '"trae-cn"' "$_sd_set" 2>/dev/null; then
        _sd_chg=$((_sd_chg + 1))
      else
        cp -f "$_sd_bak" "$_sd_set" 2>/dev/null
        _sd_chg=0
        say "! trae-cn 注入失败已回滚：$_sd_set"
      fi
    else
      say "- settings.json 的 pluginCheckins 结构不便插入，跳过 trae-cn 默认关"
    fi
  fi

  rm -f "$_sd_bak" 2>/dev/null
  [ "$_sd_chg" -gt 0 ] && say "- 默认省电配置已补键 $_sd_chg 项（redactModelOff / trae-cn）"
  return 0
}

# ---------- 5.2 清掉旧的「手动停止」标记；在跑就重启，没跑就拉起 (v2.6.4) ----------
_mp="$FINAL"
if [ -f "$FINAL/scripts/magpie.config" ]; then
  . "$FINAL/scripts/magpie.config" 2>/dev/null
  if [ -n "${magpie_path:-}" ] && [ -d "$magpie_path" ]; then
    _mp="$magpie_path"
  elif [ -z "${magpie_path:-}" ] && [ -d /data/adb/magpie/data ]; then
    _mp=/data/adb/magpie
  fi
fi
# 5.2.1 默认省电配置注入 (v2.6.6)：先确保 settings.json 默认值落盘，再拉起服务
seed_defaults "$_mp"
rm -f "$_mp/run/.user_stopped" "$FINAL/run/.user_stopped" 2>/dev/null
if [ -f "$FINAL/scripts/magpie.service" ]; then
  if pidof magpie >/dev/null 2>&1; then
    say "- 检测到网关在运行，重启以换用新 Bun"
    sh "$FINAL/scripts/magpie.service" restart >/dev/null 2>&1
  else
    say "- 网关未运行，安装完成后拉起一次"
    sh "$FINAL/scripts/magpie.service" start >/dev/null 2>&1
  fi
fi

# ---------- 6. 自检 ----------
MISS=0
for f in module.prop action.sh service.sh uninstall.sh \
         scripts/magpie.service scripts/magpie-cli.sh \
         scripts/status.sh scripts/magpie-update-now.sh \
         scripts/magpie-log-clear.sh webroot/index.html bin/magpie bun/magpie-bun; do
  [ -f "$FINAL/$f" ] || { say "! 缺失：$f"; MISS=$((MISS + 1)); }
done

if [ "$MISS" -eq 0 ]; then
  say "- 关键文件齐全（12/12）@ $FINAL"
else
  say "! 共缺 $MISS 个文件 @ $FINAL"
fi

say "- Magpie 安装完成（版本 $(grep '^version=' "$FINAL/module.prop" 2>/dev/null | cut -d= -f2)，目录 $FINAL）"
