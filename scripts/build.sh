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
EOF

while IFS= read -r pkg || [ -n "$pkg" ]; do
	pkg="${pkg%%#*}"
	pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
	[ -z "$pkg" ] && continue
	printf 'CONFIG_PACKAGE_%s=y\n' "$pkg" >> .config
done < "$WORKSPACE/packages.txt"

make defconfig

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
for critical in luci-app-homeproxy sing-box luci-app-upnp block-mount kmod-fs-ext4; do
	if ! grep -qxF "CONFIG_PACKAGE_$critical=y" .config; then
		echo "::error title=关键包缺失::$critical 未进入固件"
		exit 1
	fi
done
echo "非关键包缺省数量: $missing"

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
