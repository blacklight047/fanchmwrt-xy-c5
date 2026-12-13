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

# 25.12 的 feeds 里 miniupnpd.init 不认 ext_allow_private_ipv4，也不支持 use_stun=allow-filtered。
# 结果：WAN 是光猫私网地址时守护进程判定"端口转发不可能"，disable_port_forwarding=1，
# 所有 AddPortMapping 直接 501。这里就地补两处（幂等，重复执行不会叠加）。
log "修补 miniupnpd 启动脚本（私网 WAN 允许转发 / STUN allow-filtered）"
UPNP_INIT="feeds/packages/net/miniupnpd/files/miniupnpd.init"
if [ -f "$UPNP_INIT" ]; then
	if ! grep -q 'ext_allow_private_ipv4' "$UPNP_INIT"; then
		sed -i '/upnpd_write_bool ipv6_disable/a upnpd_write_bool ext_allow_private_ipv4 0' "$UPNP_INIT"
		echo "  已补 ext_allow_private_ipv4 传递"
	fi
	if ! grep -q 'allow-filtered' "$UPNP_INIT"; then
		# config_get_bool 只认 0/1，use_stun=allow-filtered 会被写成 ext_perform_stun=no，
		# 所以单独覆盖这一行（先删掉刚写的 no，再追加正确值，避免同名键重复）
		sed -i '/upnpd_write_bool use_stun 0 ext_perform_stun/a [ "$(uci -q get upnpd.config.use_stun)" = "allow-filtered" ] \&\& sed -i "/^ext_perform_stun=/d" "$conf" \&\& echo "ext_perform_stun=allow-filtered" >> "$conf"' "$UPNP_INIT"
		# use_stun 可能是字符串，-eq 会报 "integer expression expected"
		sed -i 's/\[ "\$use_stun" -eq 0 \]/[ "$use_stun" = "0" ]/' "$UPNP_INIT"
		echo "  已补 use_stun=allow-filtered"
	fi
	sh -n "$UPNP_INIT" || { echo "::error title=miniupnpd init 语法错误::修补后 sh -n 未通过"; exit 1; }
	grep -q 'allow-filtered' "$UPNP_INIT" || { echo "::error title=UPnP 修补失败::init 里仍没有 allow-filtered"; exit 1; }
	grep -q 'ext_allow_private_ipv4' "$UPNP_INIT" || { echo "::error title=UPnP 修补失败::init 里仍没有 ext_allow_private_ipv4"; exit 1; }
else
	echo "::warning title=找不到 miniupnpd.init::$UPNP_INIT 不存在，UPnP 私网转发修复未生效"
fi

log "注入 files/ 覆盖层（含 fwbuilder-extroot 插件）"
mkdir -p files
cp -a "$WORKSPACE/files/." files/
chmod +x files/usr/libexec/rpcd/luci.fwbuilder-extroot
# 把修补后的 init 脚本也放进覆盖层：无论 files/ 与安装包谁后落地，最终生效的都是带修复的版本
if [ -f "$UPNP_INIT" ]; then
	mkdir -p files/etc/init.d
	cp "$UPNP_INIT" files/etc/init.d/miniupnpd
	chmod +x files/etc/init.d/miniupnpd
	echo "  已覆盖 files/etc/init.d/miniupnpd"
fi

log "生成 .config"
cat > .config <<'EOF'
CONFIG_TARGET_ramips=y
CONFIG_TARGET_ramips_mt7621=y
CONFIG_TARGET_ramips_mt7621_DEVICE_xiaoyu_xy-c5=y
CONFIG_CCACHE=y
EOF

# 固件内软件源：走 make 命令行变量 VERSION_REPO（见下方 make 调用）。
# 不用 CONFIG_VERSION_REPO，因为它的 prompt 挂在 IMAGEOPT/VERSIONOPT 后，defconfig 会重置为默认值。

while IFS= read -r pkg || [ -n "$pkg" ]; do
	pkg="${pkg%%#*}"
	pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
	[ -z "$pkg" ] && continue
	printf 'CONFIG_PACKAGE_%s=y\n' "$pkg" >> .config
done < "$WORKSPACE/packages.txt"

make defconfig

# 注意：TARGET_PREINIT_IP / TARGET_DEFAULT_LAN_IP_FROM_PREINIT 这类镜像选项的 prompt
# 挂在 IMAGEOPT/PREINITOPT 之后，defconfig 会把它们重置成默认值（实测会丢），
# 所以默认 LAN 不走 kconfig，改用 files/ 覆盖层：
#   files/etc/board.d/99-lan-ip   -> preinit 阶段写进 board.json，config_generate 据此生成 network
#   files/lib/preinit/05_preinit_ip -> failsafe 地址同 10.0.0.1
# 同理 CONFIG_VERSION_REPO 也会被丢，软件源改由命令行变量 VERSION_REPO 传入。

log "包选择校验"
# luajit2 在 32 位目标上要用 -m32 编译 host 工具（host/minilua），
# 依赖 runner 装了 gcc-multilib，否则会报 bits/libc-header-start.h 缺失
grep -E '^CONFIG_PACKAGE_(luajit2|lua|luci-compat|luci-lua-runtime)=' .config | sed 's/^/  /' || true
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
for critical in luci-app-homeproxy sing-box luci-app-upnp block-mount kmod-fs-ext4; do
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
make -j"$(nproc)" V=s VERSION_REPO="$VERSION_REPO" 2>&1 | tee "$WORKSPACE/build.log"

log "收集产物"
mkdir -p "$WORKSPACE/artifacts"
shopt -s nullglob
for f in "$TARGET_DIR"/*.bin "$TARGET_DIR"/*.manifest "$TARGET_DIR"/sha256sums "$TARGET_DIR"/profiles.json; do
	cp -v "$f" "$WORKSPACE/artifacts/"
done
cp -v .config "$WORKSPACE/artifacts/config.buildinfo" || true

log "固件内容校验（rootfs 暂存区）"
rootfs="$(ls -d build_dir/target-*/root-ramips 2>/dev/null | head -1 || true)"
if [ -z "$rootfs" ]; then
	echo "::warning title=未找到 rootfs::跳过固件内容校验"
else
	repo_host="$(printf '%s' "$VERSION_REPO" | sed -e 's|^[a-zA-Z][a-zA-Z0-9+.-]*://||' -e 's|/.*||')"
	distfeeds="$rootfs/etc/apk/repositories.d/distfeeds.list"
	if [ -f "$distfeeds" ]; then
		echo "distfeeds 前 2 行:"
		head -2 "$distfeeds"
		if ! grep -qF "$repo_host" "$distfeeds"; then
			echo "::error title=软件源未生效::distfeeds 里没有 $repo_host（期望 $VERSION_REPO）"
			exit 1
		fi
		echo "软件源 OK: $repo_host"
	else
		echo "::warning title=缺少 distfeeds::$distfeeds 不存在"
	fi
	for f in etc/board.d/99-lan-ip lib/preinit/05_preinit_ip; do
		[ -f "$rootfs/$f" ] || { echo "::error title=缺少文件::$f 没进固件"; exit 1; }
		echo "OK  $f"
	done
	grep -q '10.0.0.1' "$rootfs/etc/board.d/99-lan-ip" || { echo "::error title=LAN 地址未改动::board.d/99-lan-ip 里没有 10.0.0.1"; exit 1; }

	if [ -f "$rootfs/etc/init.d/miniupnpd" ]; then
		grep -q 'allow-filtered' "$rootfs/etc/init.d/miniupnpd" || \
			{ echo "::error title=UPnP 修复未进固件::/etc/init.d/miniupnpd 里没有 allow-filtered"; exit 1; }
		grep -q 'ext_allow_private_ipv4' "$rootfs/etc/init.d/miniupnpd" || \
			{ echo "::error title=UPnP 修复未进固件::/etc/init.d/miniupnpd 里没有 ext_allow_private_ipv4"; exit 1; }
		echo "OK  etc/init.d/miniupnpd（私网 WAN 允许转发 + allow-filtered）"
	else
		echo "::warning title=缺少 miniupnpd init::/etc/init.d/miniupnpd 不在固件里（UPnP 未安装？）"
	fi
	[ -e "$rootfs/usr/sbin/uhttpd" ] || { echo "::error title=缺少 uhttpd::默认 Web 服务器不在固件里"; exit 1; }
	[ ! -e "$rootfs/usr/sbin/nginx" ] || { echo "::error title=混入 nginx::要求只用 uhttpd，但固件里出现了 nginx"; exit 1; }
	echo "OK  Web 服务器 uhttpd（无 nginx）"
fi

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
