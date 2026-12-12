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
- **Maofan 主题**：构建时把 [huladabang/luci-theme-maofan](https://github.com/huladabang/luci-theme-maofan) 的 `packages/` 拷进 `package/maofan/` 现场编译（`luci-theme-maofan` + `luci-app-maofan` + `maofan-data` + `maofan-stun`）；`files/etc/uci-defaults/35-luci-theme-maofan-default` 把 `luci.main.mediaurlbase` 指到 `/luci-static/maofan`，首启即为 Maofan（主题包自带脚本只注册、不切换）。
- **Web 服务器**：`nginx-mod-luci`（LuCI 走 uWSGI，首启自动停用 uhttpd），比 uhttpd 方案多占约 1.8 MB。
- **Extroot 扩容**：`files/` 覆盖层注入 `E:\Git\fwbuilder` 的 `fwbuilder-extroot` 插件（rpcd 后端 + LuCI 视图 + menu/acl），并预装依赖链 `kmod-usb-*` / `kmod-fs-ext4` / `e2fsprogs` / `fdisk` / `blkid` / `lsblk` / `block-mount`。
- **中文界面**：`luci-i18n-base-zh-cn`、`luci-i18n-firewall-zh-cn`、`luci-i18n-package-manager-zh-cn`。

包清单在 `packages.txt`，一行一个包，加包只改这个文件。

## 固件内软件源（workflow 输入 `feed_repo`）

写入 `/etc/apk/repositories.d/distfeeds.list` 的 `%U`：

| 取值 | 实际地址 | 说明 |
|---|---|---|
| `openwrt-tuna`（默认） | `https://mirrors.tuna.tsinghua.edu.cn/openwrt/releases/25.12.6` | 与固件同版本，国内直连 |
| `openwrt-nju` | `https://mirror.nju.edu.cn/openwrt/releases/25.12.6` | 同上，备用镜像 |
| `upstream` | `https://downloads.openwrt.org/releases/25.12.6` | 官方源，国内较慢 |
| `immortalwrt-nju` | `https://mirrors.nju.edu.cn/immortalwrt/releases/25.12.2` | ⚠️ 跨发行版：版本只到 25.12.2，包与 fanchmwrt 的 LuCI/内核不对应，仅供试验 |

不设该输入时走 `openwrt-tuna`。fanchmwrt 自己的 git 源码 feed 在打包时被 `sed -i '/fanchmwrt/d'` 删除，固件里不会出现。内核是 fanchmwrt 自己编的，官方/镜像源的 `kmod-*` 与之 ABI 不保证一致；纯用户态包通常可用。

**备用镜像**：`files/etc/uci-defaults/36-apk-mirror-fallback` 在首启时把当前主源的同路径地址再追加一套南大地址（已在南大单源时不动，重复执行不会重复追加）。apk 按列表顺序优先取主源，主源整体不可用时仍有南大索引可用。索引多下一份（约 1 MB），可在 `/etc/apk/repositories.d/distfeeds.list` 里直接删掉多余几行。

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
