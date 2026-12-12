# FanchmWrt · XiaoYu XY-C5 远程构建

用 GitHub Actions 从源码编译 [fanchmwrt/fanchmwrt](https://github.com/fanchmwrt/fanchmwrt)，目标设备：

| 项 | 值 |
|---|---|
| Target | `ramips/mt7621`（MediaTek MT7621 ver:1 eco:3） |
| Profile | `xiaoyu_xy-c5`（XiaoYu XY-C5） |
| firmware 分区 | 32448 KiB = 33226752 字节（脚本会校验不超限） |
| 架构 | mipsel_24kc |

## 集成内容

- **HomeProxy**：构建时把 [immortalwrt/homeproxy](https://github.com/immortalwrt/homeproxy) 克隆到 `package/luci-app-homeproxy` 现场编译，含 `sing-box`、`kmod-nft-tproxy`、`kmod-nft-socket`、`kmod-tun`、`ucode-mod-digest`、中文语言包。
- **UPnP**：`luci-app-upnp` + `luci-i18n-upnp-zh-cn` + `miniupnpd-nftables`。
- **Extroot 扩容**：`files/` 覆盖层注入 `E:\Git\fwbuilder` 的 `fwbuilder-extroot` 插件（rpcd 后端 + LuCI 视图 + menu/acl），并预装依赖链 `kmod-usb-*` / `kmod-fs-ext4` / `e2fsprogs` / `fdisk` / `blkid` / `lsblk` / `block-mount`。
- **中文界面**：`luci-i18n-base-zh-cn`、`luci-i18n-firewall-zh-cn`、`luci-i18n-package-manager-zh-cn`。

包清单在 `packages.txt`，一行一个包，加包只改这个文件。

## 用法

1. Actions → 「构建 XiaoYu XY-C5 固件」→ Run workflow（可改 `source_ref` 换分支）。
2. 或直接 push 到 `main`（`packages.txt` / `files/` / `scripts/` 变更会触发）。
3. 跑完在 run 页面下载 artifact `fanchmwrt-xy-c5`，里面是 `*-squashfs-sysupgrade.bin`、`*-squashfs-factory.bin`、`*.manifest`、`sha256sums`、`config.buildinfo`。
4. 刷机用 sysupgrade.bin（**不要**保留配置，跨固件分支刷机不要勾选保留设置）。

## 说明

- 首次全量编译约 2–4 小时（4 vCPU），ccache 已缓存，后续增量编译会快很多。
- 仓库设为 public：public 仓库的 Actions 分钟数不计费。私有仓库一次全量编译约消耗 200 分钟额度。
- 编译失败时会上传 `build-log`，日志里有明确的 `::error` 标记。
- `files/usr/libexec/rpcd/luci.fwbuilder-extroot` 必须带可执行位，脚本里已 `chmod +x` 兜底。
