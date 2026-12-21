#!/system/bin/sh
# ============================================================
# magpie 命令行包装脚本
# 自动补上 magpie 在 Android 上需要、但交互终端里没有的环境变量:
#   HOME          数据目录 (默认是 /, 只读且会写失败)
#   SSL_CERT_FILE 系统 CA 证书 (静态 Go 找不到)
#   MAGPIE_BUN    Android 版 Bun (magpie 自带的 glibc 版跑不起来)
# 用法: magpie [参数...]   与官方 magpie 完全一致
# ============================================================

MODDIR=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)
if [ -z "$MODDIR" ] || [ ! -f "$MODDIR/module.prop" ]; then
  for _d in /data/adb/modules/magpie /data/adb/fta-magpie /data/local/tmp/fta-magpie; do
    [ -f "$_d/module.prop" ] && { MODDIR=$_d; break; }
  done
fi
CONF="$MODDIR/scripts/magpie.config"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF" 2>/dev/null
MP=${magpie_path:-}
if [ -z "$MP" ] || [ ! -d "$MP" ]; then
  if [ -d /data/adb/magpie/data ]; then MP=/data/adb/magpie; else MP=$MODDIR; fi
fi
MAGPIE_DATA="$MP/data"
REAL_BIN="$MP/bin/magpie"

# 数据目录 (首次使用时自动建好)
mkdir -p "$MAGPIE_DATA" 2>/dev/null
export HOME="$MAGPIE_DATA"
export MAGPIE_HOME="$MAGPIE_DATA"

# CA 证书: 没有就现场合并一份 (Android 14+ 在 APEX 里, 老版本在 /system/etc)
CA_BUNDLE="$MAGPIE_DATA/certs/ca-bundle.crt"
if [ ! -s "$CA_BUNDLE" ]; then
  mkdir -p "$MAGPIE_DATA/certs" 2>/dev/null
  for _d in /apex/com.android.conscrypt/cacerts /system/etc/security/cacerts \
            /data/misc/keychain/cacerts-added; do
    [ -d "$_d" ] && cat "$_d"/*.0 >> "$CA_BUNDLE" 2>/dev/null
  done
fi
[ -s "$CA_BUNDLE" ] && export SSL_CERT_FILE="$CA_BUNDLE"

# Android 版 Bun (插件用)
for _b in "$MAGPIE_DATA"/.cache/magpie/bun/*/magpie-bun; do
  [ -x "$_b" ] && { export MAGPIE_BUN="$_b"; break; }
done

# 网关地址 (和服务保持一致的默认值)
[ -n "$MAGPIE_ADDR" ] || export MAGPIE_ADDR="0.0.0.0:3425"

# TLS: Go 与 Bun 都读 SSL_CERT_FILE / NODE_EXTRA_CA_CERTS
[ -s "$CA_BUNDLE" ] && export NODE_EXTRA_CA_CERTS="$CA_BUNDLE"
export NODE_USE_SYSTEM_CA=1

# Bun 在 Android 上把 /data/local/tmp 写死当临时目录 (上游 #46775)
[ -d /data/local/tmp ] || mkdir -p /data/local/tmp 2>/dev/null

# ---------- DNS ----------
# Go 是静态编译的纯 Go 解析器, 只认 /etc/resolv.conf —— 没有那个文件就退到
# ::1:53, 终端里所有联网命令都会失败（上游 #2872 就是这个）。
# 注意: 以前这里 export 的 DNS_LOCAL_HOSTNAMES 并不存在, Go 没有这个变量,
# 一直是空操作。真正管用的办法和服务一样: 在私有 mount namespace 里
# 把带 resolv.conf 的种子目录 bind 到 /system/etc 上。
ETC_SEED="$MP/run/etc_seed"
if [ -f "$ETC_SEED/resolv.conf" ] && command -v unshare >/dev/null 2>&1; then
  exec unshare -m sh -c 'mount --bind "$1" /system/etc 2>/dev/null; shift; exec "$@"' \
    magpie-dns "$ETC_SEED" "$REAL_BIN" "$@"
fi

exec "$REAL_BIN" "$@"
