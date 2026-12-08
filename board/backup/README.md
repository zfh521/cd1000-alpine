# 构建固件所用 DTS/配置的改动前备份

本目录保存“切换到基于原厂固件还原的 DTS”**之前**，独立 Alpine 固件实际使用的
设备树与配置原文。改动只影响本仓库 `board/` 与 `configs/` 下的文件；这些 `.orig`
是回退基准，不参与构建（`scripts/10-patches.sh` 不会读取本目录）。

| 备份文件 | 原始路径 | 用途 |
| --- | --- | --- |
| `rk3528-cd1000-linux.dts.orig` | `board/rk3528-cd1000-linux.dts` | 内核 DTB（boot.img 里给内核用） |
| `rk3528_defconfig.orig` | `configs/rk3528_defconfig` | U-Boot defconfig（`CONFIG_DEFAULT_DEVICE_TREE`） |
| `uboot-rk3528-evb.dts.orig` | U-Boot 树 `arch/arm/dts/rk3528-evb.dts` | 原 `CONFIG_DEFAULT_DEVICE_TREE=rk3528-evb` 的板级 DTS |
| `uboot-rk3528-u-boot.dtsi.orig` | U-Boot 树 `arch/arm/dts/rk3528-u-boot.dtsi` | EVB 的 U-Boot 属性 overlay（`u-boot,dm-*` 标记） |

后两项取自远端 `work/u-boot` 树（commit 见 `sources/manifest.env` 的
`UBOOT_COMMIT`），仅作参考留档——它们在上游源码树里，构建时不会被本仓库覆盖。

## 移除的 workaround patch（`patches/`）

切到"全量对齐原厂、不保留规避"后，以下两个基于错误前提的驱动 patch 已从
`patches/kernel/` 移到本目录 `patches/` 留档：

| 备份文件 | 原路径 | 移除原因 |
| --- | --- | --- |
| `patches/0002-usb2phy-clear-otg-residue.patch` | `patches/kernel/0002-...` | OTG 挂死规避。真因是误判 gpio4_17 为 BT reset；原厂/基底里 vcc5v0_otg=gpio4_17 本就正确，BT reset 实为 gpio1_17 |
| `patches/0003-dwcmshc-no-autosuspend-without-pd.patch` | `patches/kernel/0003-...` | eMMC 30 分钟 hung task 规避。同样属于 workaround，按"不保留规避、重新真机验证"要求移除 |

`boot/extlinux.conf` 的 `clk_ignore_unused pd_ignore_unused` cmdline 规避也一并移除
（原值见本 README 上方 DTS 备份的 bootargs 注释）。

## 回退方法

```sh
cp board/backup/rk3528-cd1000-linux.dts.orig board/rk3528-cd1000-linux.dts
cp board/backup/rk3528_defconfig.orig      configs/rk3528_defconfig
cp board/backup/patches/0002-*.patch patches/kernel/
cp board/backup/patches/0003-*.patch patches/kernel/
# 恢复 boot/extlinux.conf 的 APPEND 行末尾 clk_ignore_unused pd_ignore_unused
# U-Boot DTS 若接入了新文件，删除 scripts/10-patches.sh 里对应的 install 行，
# 并把 defconfig 的 CONFIG_DEFAULT_DEVICE_TREE 改回 "rk3528-evb"。
```
