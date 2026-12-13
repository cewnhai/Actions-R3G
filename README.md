# Actions-R3G

小米路由器 3G **v1**（有 USB 口，MT7621、128MB NAND、256MB RAM）固件云编译，
默频 + 超频双版本。无 USB 的 v2 缩水版（16MB+128MB）**不能刷**。

- 源码：[immortalwrt/immortalwrt](https://github.com/immortalwrt/immortalwrt) `openwrt-24.10`（内核 6.6）
- 设备：`xiaomi_mi-router-3g`（ramips/mt7621）
- 主题：Argon 默认（+ argon-config）
- 插件只有三个：OpenClash（内置 mipsle-softfloat Meta 内核）、OpenList2、TTYD
  - 外加 zram-swap 64MB 兜底 256MB 内存，中文语言包
  - 没有 Samba / ddnsto / 迅雷 / OAF / EasyMesh / 猫点饭
  - OpenList2 数据放内置 NAND（`/etc/openlist2`），不依赖 U 盘
    （USB 口插风扇散热）；关索引/缩略图/离线下载，别让缓存撑爆 overlay
- 默认 LAN：`192.168.2.1`，root 空密码
- WiFi 名：`1004`（2.4G/5G 同名，无密码）
- 软件流量分载默认开，LuCI 会话超时 24 小时

## 双版本区别

同一次编译出两个版本，合并在同一个 Release，文件名带后缀：

| 版本 | CPU 频率 | 说明 |
|---|---|---|
| `-880MHz` | 880MHz | 原厂默频，稳定优先 |
| `-1100MHz` | 1100MHz | 内核补丁改 CPU PLL（fbdiv 43→54，`0x362`），约 +25% 性能 |

超频补丁只在 1100MHz job 应用（`scripts/apply-oc1100.sh` 往
`target/linux/ramips/patches-6.6/` 写 `999-mt7621-oc-1100mhz.patch`）。
补丁带保护条件：只有原厂时钟设置确为晶振 40MHz、prediv 1、fbdiv 43
（即 880MHz）时才改 PLL，否则不动；改完读回，后台显示 1100MHz。

## 刷机（Breed）

每版三个文件：

- `*-squashfs-kernel1-<频率>.bin` + `*-squashfs-rootfs0-<频率>.bin`：
  Breed 里选「小米 R3G」闪存布局，两个文件一起刷（必须同版本配对）
- `*-squashfs-sysupgrade-<频率>.bin`：已是 OpenWrt/ImmortalWrt 时
  在 LuCI 里升级用（不保留配置更稳），也可用来在 880/1100 间切换

刷前在 Breed 里备份 EEPROM 和编程器固件。

## 超频风险与回滚

- 同电压硬超，发热和稳定性看芯片体质；随机重启、死机就是不稳，
  换回 880MHz 版。USB 风扇散热能明显提高 1100MHz 稳定概率。
- Breed 本身跑默频，不受超频影响：1100MHz 版起不来或不稳时，
  按住 Reset 开机进 Breed（192.168.1.1），刷回 880MHz 版
  kernel1+rootfs0 即可，不会变砖。
- 验证是否真超上：后台看 CPU 频率显示 1100MHz，或 SSH 跑
  `openssl speed -evp aes-128-gcm` 对比默频（约 +25%）。

## 编译说明

- OpenList2 需要 golang ≥1.25，24.10 的 feed golang 偏旧，
  `scripts/diy-part2.sh` 按 sbwml 官方说明把
  `feeds/packages/lang/golang` 换成 `sbwml/packages_lang_golang` 的 `26.x` 分支。
- OpenClash 内核在编译时下载内置，下载失败或架构不对（非 MIPS）
  会让构建直接失败，不会出没内核的固件。
- defconfig 后 workflow 会逐项核对设备与三个插件是否选中，
  没选中直接报错退出。

## lean 闭源驱动版

另一条编译线，workflow `build-lean.yml` 手动触发，Release tag
`r3g-lean-<run>`，文件名带 `-lean` 后缀，和上面的 ImmortalWrt 版区分。

- 源码：[coolsnowwolf/lede](https://github.com/coolsnowwolf/lede) 钉在
  commit `f1a2fa877daa56ec5aff2525c3cbcaa3806b4cd8`（2026-11-01，
  ramips 迁 Linux 6.18 的提交 `ceb680a` 的父提交）。该 commit 上
  ramips 内核还是 5.10（5.10.273），闭源包在 5.10.269 验证过可编
  （lede issue #12534）；`master` 已是 6.18，闭源驱动编不过
  （run 49126666021 实锤 `rtmp_type.h` 基础类型报错），所以不能跟
  master。feeds 不钉：该 commit 的 `feeds.conf.default` 指向
  coolsnowwolf/packages `master` + coolsnowwolf/luci `openwrt-25.12`，
  和失败那次编译插件用的同一套 feed。
- 无线：联发科闭源驱动 `kmod-mt7603e`（2.4G）+ `kmod-mt76x2e`（5G），
  `luci-app-mtwifi` 管理，符号 `CONFIG_MTK_CHIP_MT7603E_MT7612E`。
  开源 mt76 驱动与闭源不能同选（lede issue #12534），
  `scripts/diy-lean-part2.sh` 会把设备 `DEVICE_PACKAGES` 里的
  `kmod-mt7603 kmod-mt76x2` 摘掉，workflow defconfig 后逐项校验。
- 只有默频 880MHz 单版本，不做超频（lean 未查到 MT7621 超频选项）。
- 插件同 ImmortalWrt 版：Argon 默认、OpenClash（内核内置）、
  OpenList2、TTYD、zram。OpenClash/TTYD/Argon 走 lean 自带 luci feed；
  OpenList2 仍克隆 sbwml 的，但 lean packages feed 的 golang 已是
  1.27.4（2026-12-14 核实），够 OpenList2 的 ≥1.25 要求，
  不需要像 ImmortalWrt 版那样替换 golang；`diy-lean-part2.sh`
  会硬校验 golang ≥1.25，feed 哪天降级直接报错而不是编一半挂。
- 默认 LAN `192.168.2.1`、root 空密码（lean 的 default-settings
  首启会设 root 密码，`files-lean` 的 `99-zzz-` uci-defaults
  在它之后运行并清掉）。
- WiFi 名 `1004` 双频无密码：闭源驱动不读 uci wireless，读 dat
  配置文件（`/etc/wireless/mt7615/mt7615.1.dat` / `.2.dat`），
  编译时把上游 dat 里的 `SSID1=OpenWrt_2G/5G` 改成 `1004`
  （上游默认就是 `AuthMode=OPEN`、`RadioOn=1`）。开箱是否自动
  广播 1004 待真机验证。
- 和 ImmortalWrt 版互刷不要保留配置（无线配置格式不同）；
  Breed 里刷 `-lean` 的 kernel1+rootfs0，或 LuCI 里不保留配置
  刷 `-lean` sysupgrade。

## lean618 版（master 6.18 + 闭源驱动补丁 + 超频，进取版）

- workflow `.github/workflows/build-lean618.yml`：clone lede
  `master` 不钉版本（ramips 内核 6.18），产物文件名带
  `-lean618` 后缀，Release tag `r3g-lean618-<run>`。
- 闭源驱动在 6.18 编不过的根源是 `-D` 宏全在 `EXTRA_CFLAGS`
  里、现代 kbuild 不认；`scripts/diy-lean618-patch.sh` 把同树
  mt7615d 官方 `patches-6.18` 的修法平移到 mt7603e/mt7612e
  （`ccflags-y += $(EXTRA_CFLAGS)` 等五类改动），就地改源码。
  workflow 会先单独编两个驱动包（`V=s`）快速暴露报错，过了
  再编全固件。预计可能要几轮迭代，编过把握约六到七成，
  运行时无线表现待真机验证。
- CPU 超频 880→1100MHz：`scripts/apply-oc1100-lean618.sh`
  生成内核补丁进 `target/linux/ramips/patches-6.18/`，逻辑同
  ImmortalWrt 版（fbdiv 43→54、PLL 0x362、只在原厂时钟设置
  精确匹配时生效）；已对上游 Linux v6.18 的 `clk-mt7621.c`
  实测补丁可干净应用，lede 的 QWRT 6.18 内核若有差异靠
  patch fuzz 兜底。稳定性看体质/散热，Breed 重刷是回滚。
- 其余同 pin 版：Argon、OpenClash（内核内置）、OpenList2、
  TTYD、LAN `192.168.2.1`、root 空密码、WiFi `1004` 双频
  无密码（dat 改 SSID，master 树 dat 路径/默认已核对一致）。
  pin 5.10 版（`build-lean.yml`）是保底，两版互刷不保留配置。
