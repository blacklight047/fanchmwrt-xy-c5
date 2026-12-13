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
- **UPnP**：`luci-app-upnp` + `luci-i18n-upnp-zh-cn` + `miniupnpd-nftables`。默认仍是关闭状态（`/etc/config/upnpd` 里 `enabled 0`），在 LuCI 打开即可。WAN 是光猫私网地址时的两处必要处理：`ext_allow_private_ipv4=1` 让映射不被拒；`use_stun=allow-filtered` 让守护进程在检测到上级 NAT 非 full-cone 时不自行关闭转发。这两项依赖构建时对 `miniupnpd.init` 的修补（见下），只写 uci 是不生效的。
- **主题**：不集成第三方主题。Maofan（`luci-theme-maofan` / `luci-app-maofan` / `maofan-data` / `maofan-stun`）自带的看板面板与 fanchmwrt 内置面板冲突，已整体移除。默认用 fanchmwrt 自带主题 `luci-theme-fanchmwrt`（源码里 `package/fcm/luci-theme-fanchmwrt`，`LUCI_TITLE` 写明 default，`31_luci-theme-fanchmwrt` 首启把 `luci.main.mediaurlbase` 设为 `/luci-static/fanchmwrt`）；`files/etc/uci-defaults/35-luci-lang-zh-cn` 只把默认语言固定为 `zh_cn`。
- **Web 服务器**：不额外安装，用 FanchmWrt 默认的 `uhttpd`。曾集成 `nginx-mod-luci`（LuCI 走 uWSGI），已移除：nginx 的 `location = /` 会把根路径 302 到 `/cgi-bin/luci/`，老客户端（如 openappfilter App）按根路径登录因此拿不到会话 Cookie；uhttpd 没有这个问题。构建后会校验固件里有 `uhttpd`、没有 `nginx`。
- **Extroot 扩容**：`files/` 覆盖层注入 `E:\Git\fwbuilder` 的 `fwbuilder-extroot` 插件（rpcd 后端 + LuCI 视图 + menu/acl），并预装依赖链 `kmod-usb-*` / `kmod-fs-ext4` / `e2fsprogs` / `fdisk` / `blkid` / `lsblk` / `block-mount`。
- **中文界面**：`luci-i18n-base-zh-cn`、`luci-i18n-firewall-zh-cn`、`luci-i18n-package-manager-zh-cn`。

包清单在 `packages.txt`，一行一个包，加包只改这个文件。

## 默认登录与网络

| 项 | 值 | 怎么来的 |
|---|---|---|
| 用户名 / 密码 | `root` / `password` | 源码 `package/base-files/files/etc/shadow`（`$5$` 哈希已用 openssl 对 `password` 复算一致），`/etc/passwd` 无 admin 账号 |
| LAN | `10.0.0.1/24` | `files/etc/board.d/99-lan-ip`：preinit 的 `board_detect` 把它写进 board.json，`config_generate` 据此生成 `/etc/config/network` |
| failsafe 地址 | `10.0.0.1` | `files/lib/preinit/05_preinit_ip` 覆盖 base-files 生成的 `00_preinit.conf`（原值 192.168.1.1） |
| DHCP 池 | `10.0.0.100` 起，150 个 | `config_generate` 默认值 |

不走 `CONFIG_TARGET_PREINIT_IP` / `CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT`：这两项的 prompt 挂在 `IMAGEOPT`/`PREINITOPT` 之后，`make defconfig` 会把它们重置成默认值（第 2 次构建就是这么失败的），所以改成文件覆盖，编译期不用猜 kconfig 行为。脚本在镜像打包后会检查 rootfs 暂存区里这两个文件是否真的存在。

刷机时**不要**勾选「保留配置」，否则地址/密码沿用旧系统。

## UPnP 在光猫二级路由下（私网 WAN）

WAN 拿到私网地址（光猫做 NAT）时，UPnP 会遇到两个独立问题，本仓库都在编译阶段处理：

1. **日志刷屏**：`private/reserved address ... is not suitable for external IP` 每被客户端查询一次就打一条。`patches/900-quiet-private-ip-log.patch` 把这几条降到 `LOG_DEBUG`（默认 `-v0` 的 `setlogmask` 会丢弃），只有 LuCI 勾「附加日志」才看得到。补丁只对 `miniupnpd 2.3.9` 注入，版本不符会 skip 并 warning。
2. **映射全被拒（501）**：25.12 feeds 的 `miniupnpd.init` 不把 `ext_allow_private_ipv4` 写进 `/var/etc/miniupnpd.conf`，也不认 `use_stun=allow-filtered`。守护进程因此判定「私网 WAN 不可转发」，`disable_port_forwarding=1`，`AddPortMapping` 一律返回 `UPnPError 501`。构建脚本在 `feeds/packages/net/miniupnpd/files/miniupnpd.init` 上就地补两处（幂等）：
   - 追加 `upnpd_write_bool ext_allow_private_ipv4 0`；
   - 追加一行：`use_stun` 为 `allow-filtered` 时输出 `ext_perform_stun=allow-filtered`，并把 `[ "$use_stun" -eq 0 ]` 改成字符串比较（`config_get_bool` 只认 0/1）。
   修补后的脚本同时放进 `files/etc/init.d/miniupnpd`，无论 files 覆盖层与安装包谁后落地，最终生效的都是带修复的版本；打包后会校验 rootfs 里这份脚本确实含 `allow-filtered`。

`files/etc/config/upnpd` 预置：`ext_allow_private_ipv4=1`、`use_stun=allow-filtered`、`stun_host=stun.miwifi.com`、`stun_port=3478`、`igdv1=1`（兼容只认 IGDv1 的老客户端）。

实测（XY-C5 + 光猫 DHCP，WAN 192.168.2.2）：修补前 `AddPortMapping` 返回 501、租约文件不生成；修补后返回 200，`nft` 里 `upnp_prerouting`/`upnp_forward` 出现对应规则，从公网可连通映射端口。前提仍是光猫侧把入站导到路由器：**DMZ 指向路由器 WAN IP**，或光猫桥接后由路由 PPPoE 拨号。光猫不是 full-cone 时启动日志会有一条 `behind restrictive or symmetric NAT` 的警告，属正常，`allow-filtered` 已让转发继续工作。

## 固件内软件源（workflow 输入 `feed_repo`）

写入 `/etc/apk/repositories.d/distfeeds.list` 的 `%U`：

| 取值 | 实际地址 | 说明 |
|---|---|---|
| `openwrt-tuna`（默认） | `https://mirrors.tuna.tsinghua.edu.cn/openwrt/releases/25.12.6` | 与固件同版本，国内直连 |
| `openwrt-nju` | `https://mirror.nju.edu.cn/openwrt/releases/25.12.6` | 同上，备用镜像 |
| `upstream` | `https://downloads.openwrt.org/releases/25.12.6` | 官方源，国内较慢 |
| `immortalwrt-nju` | `https://mirrors.nju.edu.cn/immortalwrt/releases/25.12.2` | ⚠️ 跨发行版：版本只到 25.12.2，包与 fanchmwrt 的 LuCI/内核不对应，仅供试验 |

不设该输入时走 `openwrt-tuna`。地址通过 `make VERSION_REPO=...` 传入（`CONFIG_VERSION_REPO` 会被 `defconfig` 重置，第 1 版固件因此实际用的是官方源）。fanchmwrt 自己的 git 源码 feed 在打包时被 `sed -i '/fanchmwrt/d'` 删除，固件里不会出现。内核是 fanchmwrt 自己编的，官方/镜像源的 `kmod-*` 与之 ABI 不保证一致；纯用户态包通常可用。脚本在打包后会直接读 rootfs 里的 `/etc/apk/repositories.d/distfeeds.list` 校验域名，不对就整个构建失败。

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
