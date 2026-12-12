#!/usr/bin/env bash
# FanchmWrt -> XiaoYu XY-C5 固件构建脚本（GitHub Actions 内执行）
#
# 产物：ramips/mt7621 的 sysupgrade.bin / factory.bin + manifest + sha256sums
# 额外集成：luci-app-homeproxy（源码编译）、luci-app-upnp、fwbuilder-extroot（files 注入）
set -euo pipefail

WORKSPACE="${GITHUB_WORKSPACE:-$PWD}"
SOURCE_REPO="${SOURCE_REPO:-https://github.com/fanchmwrt/fanchmwrt}"
SOURCE_REF="${INPUT_SOURCE_REF:-fanchmwrt-25.12.6}"
HOMEPROXY_REPO="${HOMEPROXY_REPO:-https://github.com/immortalwrt/homeproxy}"
MAOFAN_REPO="${MAOFAN_REPO:-https://github.com/huladabang/luci-theme-maofan}"
BUILD_ROOT="$WORKSPACE/openwrt"

# 固件内 /etc/apk/repositories.d/distfeeds.list 指向的软件源（%U）
FEED_PRESET="${INPUT_FEED_REPO:-openwrt-tuna}"
case "$FEED_PRESET" in
	openwrt-tuna)    VERSION_REPO="https://mirrors.tuna.tsinghua.edu.cn/openwrt/releases/25.12.6" ;;
	openwrt-nju)     VERSION_REPO="https://mirror.nju.edu.cn/openwrt/releases/25.12.6" ;;
	immortalwrt-nju) VERSION_REPO="https://mirrors.nju.edu.cn/immortalwrt/releases/25.12.2" ;;
	upstream)        VERSION_REPO="https://downloads.openwrt.org/releases/25.12.6" ;;
	*)               VERSION_REPO="$FEED_PRESET" ;;
esac
TARGET_DIR="bin/targets/ramips/mt7621"
# XY-C5 firmware 分区上限（字节），与 fwbuilder profiles.json 一致
IMAGE_LIMIT=33226752

log() { printf '\n=== %s ===\n' "$*"; }

log "源码: $SOURCE_REPO @ $SOURCE_REF"
git clone --depth 1 --branch "$SOURCE_REF" "$SOURCE_REPO" "$BUILD_ROOT"
cd "$BUILD_ROOT"

log "注入 HomeProxy 包（luci-app-homeproxy，本地包形式）"
git clone --depth 1 "$HOMEPROXY_REPO" package/luci-app-homeproxy

log "注入 Maofan 主题包（luci-theme-maofan / luci-app-maofan / maofan-data / maofan-stun）"
git clone --depth 1 "$MAOFAN_REPO" /tmp/maofan-src
mkdir -p package/maofan
cp -a /tmp/maofan-src/packages/. package/maofan/

log "feeds update / install"
./scripts/feeds update -a
./scripts/feeds install -a

# WAN 侧是私网（光猫 NAT）时，miniupnpd 每次查询外部 IP 都打一条 WARNING，
# 表现为日志刷屏。把这几条日志降到 DEBUG（默认 -v0 下 setlogmask 会丢弃），
# 只有开 LuCI 的"附加日志"(log_output=1，即 -d) 时才看得到。
log "注入 miniupnpd 日志降噪补丁"
UPNP_MK="feeds/packages/net/miniupnpd/Makefile"
UPNP_VER="$(sed -n 's/^PKG_VERSION:=//p' "$UPNP_MK" 2>/dev/null | head -1)"
if [ "$UPNP_VER" = "2.3.9" ]; then
	mkdir -p feeds/packages/net/miniupnpd/patches
	cp "$WORKSPACE/patches/900-quiet-private-ip-log.patch" feeds/packages/net/miniupnpd/patches/
	echo "miniupnpd $UPNP_VER：补丁已注入"
else
	echo "::warning title=UPnP 日志补丁未注入::miniupnpd 版本为 ${UPNP_VER:-未知}，补丁只对 2.3.9 验证过（日志可能继续刷屏）"
fi

log "注入 files/ 覆盖层（含 fwbuilder-extroot 插件）"
mkdir -p files
cp -a "$WORKSPACE/files/." files/
chmod +x files/usr/libexec/rpcd/luci.fwbuilder-extroot

log "生成 .config"
cat > .config <<'EOF'
CONFIG_TARGET_ramips=y
CONFIG_TARGET_ramips_mt7621=y
CONFIG_TARGET_ramips_mt7621_DEVICE_xiaoyu_xy-c5=y
CONFIG_CCACHE=y

# 默认 LAN 地址改为 10.0.0.1：由 base-files 生成 /etc/board.d/99-lan-ip，
# 在 preinit 阶段写进 board.json，config_generate 据此生成 /etc/config/network。
# PREINIT_IP 同时决定 failsafe 模式的地址，两者保持一致。
CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT=y
CONFIG_TARGET_PREINIT_IP="10.0.0.1"
CONFIG_TARGET_PREINIT_BROADCAST="10.0.0.255"
EOF

# 固件内软件源：替换 base-files 里的 VERSION_REPO 默认值
printf 'CONFIG_VERSION_REPO="%s"\n' "$VERSION_REPO" >> .config

while IFS= read -r pkg || [ -n "$pkg" ]; do
	pkg="${pkg%%#*}"
	pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
	[ -z "$pkg" ] && continue
	printf 'CONFIG_PACKAGE_%s=y\n' "$pkg" >> .config
done < "$WORKSPACE/packages.txt"

make defconfig

# 默认 LAN 地址必须真的落到配置里；defconfig 丢掉选项就说明这套机制失效，
# 与其偷偷回落到 192.168.1.1，不如在编译前直接报错
if ! grep -qxF 'CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT=y' .config; then
	echo "::error title=默认 LAN 地址未生效::CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT 未保留"
	exit 1
fi
if ! grep -qxF 'CONFIG_TARGET_PREINIT_IP="10.0.0.1"' .config; then
	echo "::error title=默认 LAN 地址未生效::CONFIG_TARGET_PREINIT_IP 不是 10.0.0.1"
	exit 1
fi
echo "默认 LAN: 10.0.0.1/24（failsafe 地址一致）"

log "包选择校验"
missing=0
while IFS= read -r pkg || [ -n "$pkg" ]; do
	pkg="${pkg%%#*}"
	pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
	[ -z "$pkg" ] && continue
	if ! grep -qxF "CONFIG_PACKAGE_$pkg=y" .config; then
		echo "::warning title=包未选中::$pkg 在本版本源码中不存在或依赖未满足，已跳过"
		missing=$((missing + 1))
	fi
done < "$WORKSPACE/packages.txt"

# 关键项缺失就直接失败，避免产出一个"看起来成功但没功能"的固件
for critical in luci-app-homeproxy sing-box luci-app-upnp block-mount kmod-fs-ext4 \
	nginx-mod-luci luci-theme-maofan luci-app-maofan maofan-data; do
	if ! grep -qxF "CONFIG_PACKAGE_$critical=y" .config; then
		echo "::error title=关键包缺失::$critical 未进入固件"
		exit 1
	fi
done
echo "非关键包缺省数量: $missing"
echo "固件软件源: $VERSION_REPO"

log "预下载源码包"
make -j"$(nproc)" download || make -j"$(nproc)" download || true

log "编译（-j$(nproc)）"
make -j"$(nproc)" V=s 2>&1 | tee "$WORKSPACE/build.log"

log "收集产物"
mkdir -p "$WORKSPACE/artifacts"
shopt -s nullglob
for f in "$TARGET_DIR"/*.bin "$TARGET_DIR"/*.manifest "$TARGET_DIR"/sha256sums "$TARGET_DIR"/profiles.json; do
	cp -v "$f" "$WORKSPACE/artifacts/"
done
cp -v .config "$WORKSPACE/artifacts/config.buildinfo" || true

echo
echo "===== 镜像体积检查（上限 ${IMAGE_LIMIT} 字节 / 31.69 MiB）====="
img="$(ls "$TARGET_DIR"/*-squashfs-sysupgrade.bin 2>/dev/null | head -1 || true)"
if [ -n "$img" ]; then
	size=$(stat -c%s "$img")
	echo "$(basename "$img"): $size 字节"
	if [ "$size" -gt "$IMAGE_LIMIT" ]; then
		echo "::error title=镜像超出分区::$size > $IMAGE_LIMIT，刷机将失败"
		exit 1
	fi
	echo "剩余余量: $((IMAGE_LIMIT - size)) 字节"
else
	echo "::error title=缺少 sysupgrade 镜像::未找到 *-squashfs-sysupgrade.bin"
	exit 1
fi
