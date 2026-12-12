# 已知问题与待验证项

## 1. 温复位（软重启）OTG 挂死 —— 补丁已加固，但需在 CI 产物上复验

历史时间线：

- v7：通过 DTS 禁用 `u2phy_otg` 绕过，OTG 口不可用。
- v8：驱动级修复（OTG 检测状态擦除）+ 13 处诊断打印，插着 OTG 设备软重启 **3/3 通过**。
- v9：按要求移除全部诊断打印后，用户反馈软重启又出现：
  ```
  [   11.931904] inno-hdmi-phy ffe00000.hdmiphy: phy had been powered up
  [   11.933837] rockchip-usb2phy ffdf0000.usb2-phy: error -ENXIO: IRQ index 0 not found
  ```
  其中 `ENXIO: IRQ index 0 not found` 是**设备级** `platform_get_irq()` 的良性噪音（端口级 IRQ 由子节点提供），正常启动也会打印；`inno-hdmi-phy ... powered up` 同样是正常信息。若启动能继续到 login，则这两行无害；若停滞在 11.9s 附近，则是温复位竞态复现。

判断：v8 带打印通过、v9 去掉打印复现，指向**时序竞态**——打印带来的毫秒级延迟无意中让 GRF 状态稳定下来。因此本仓库的 `patches/kernel/0002-usb2phy-clear-otg-residue.patch` 在擦除逻辑后**显式**加了：

- `regmap_read()` 回读冲刷 posted GRF 写；
- `usleep_range(1000, 2000)` 在请求 level-triggered bvalid IRQ 前留出稳定窗口。

这不再是「靠日志刷屏碰运气」，但**尚未在新固件上做温复位压测**，需要刷 CI 产物后按原场景（插 OTG 设备软重启 ×3）复验。

## 2. U-Boot vendor 2017.09 与现代交叉编译器

远端构建用的是 Rockchip 私有 `prebuilts/gcc/linux-x86/aarch64/gcc-arm-10.3-2021.07`。GitHub runner 用系统 `gcc-aarch64-linux-gnu`（Ubuntu 24.04 为 GCC 13）。`patches/uboot/0003-relax-gcc-werror.patch` 已放开两条在 GCC 10+ 上会触发 `-Werror` 的警告，`20-uboot.sh` 另行传入 `KCFLAGS=-Wno-error` / `HOSTCFLAGS=-Wno-error`。若 runner 上仍出现新的编译告警，请：

- 提供 `TOOLCHAIN_URL`（Arm GNU 10.3 交叉工具链 tarball）并让 `20-uboot.sh` 使用 `CROSS_COMPILE` 覆盖，或
- 设置 `USE_PREBUILT_UBOOT=1` 并把**用本仓库补丁编译出来的**两个文件放进 `prebuilt/`（见该目录 README）。注意：不能直接复用远端双系统固件里的 `uboot.img`，它没有本仓库的单系统 sysboot bootenv 补丁。

**重要（2026-12-05 修正）**：`20-uboot.sh` 最初用裸 `make rk3528_defconfig && make`，这在远端证据链下**必然失败**——`uboot.img`（FIT，含 uboot+trust）和 `rk3528_loader_v1.13.107.bin` 是厂商 `make.sh` 通过 `../rkbin/tools/{boot_merger,loaderimage,trust_merger}` 打包出来的，裸 `make` 只产 `u-boot.bin`。现在改为：

```bash
KCFLAGS=-Wno-error HOSTCFLAGS=-Wno-error \
    ./make.sh "CROSS_COMPILE=aarch64-linux-gnu-" rk3528
```

`CROSS_COMPILE=` 作为**参数**（不是环境变量）传入，令 `make.sh` 设置 `ARG_COMPILE=y`，跳过它对 `../prebuilts` 私有工具链的查找。`prepare()` 只要求同级 `../rkbin`，与 `00-sources.sh` 的布局一致。

**loader 文件名不固定（第 3 次 CI 失败，2026-12-05 修正）**：`make.sh` 的 `pack_loader_image()` / `pack_spl_loader_image()` 都先 `rm -f *loader*.bin *download*.bin *idblock*.img`，再把 `RKBOOT/RK3528MINIALL.ini` 里 `^PATH` 指向的 rkbin blob `mv ./`。**名字由 rkbin 快照决定**，实测两种：

| 环境 | rkbin | 产物 |
|---|---|---|
| 远端工作机（较老） | 本地镜像 | `rk3528_loader_v1.13.107.bin`（547264 B，即打包用的 `MiniLoaderAll.bin`） |
| GitHub Actions | 固定 commit `74213af1` | `rk3528_spl_loader_v1.11.106.bin`（SPL 合并路径，boot_merger 同时产 `idblock.img`） |

两者都是 `rkImageMaker -RK3528` 第一个参数所需的 DDR+SPL loader。`20-uboot.sh` 现在按优先级通配 `rk3528_spl_loader_*.bin` → `rk3528_loader_*.bin` → `*_loader_*.bin` → `*loader*.bin` → `MiniLoaderAll.bin`，排除 `download`/`usbplug`，并在 rkbin 树做兜底；找不到时打印候选 `.bin` 便于诊断。**切勿再硬编码单一名字**。

⚠️ **DDR blob 版本差异（刷机验证时注意）**：CI 固定 commit `74213af1` 的 rkbin 产出 `v1.11.106`，而远端工作机上已实测可启动的双系统固件用的是 `v1.13.107`。DDR 初始化/训练参数不同，**CI 产出的 loader 尚未在真机上验证能否启动**。若刷机后无法起来，优先对比这一项：可把 `sources/manifest.env` 的 `RKBIN_COMMIT` 换成与远端一致的快照，或用 `USE_PREBUILT_UBOOT=1` 指向已验证的 blob。

## 3. rkbin 固定 commit 的可达性

远端 rkbin 来自 `gitproxy.zfh521.work` 镜像（commit `74213af1…`）。公开 `github.com/rockchip-linux/rkbin` 通常同 commit；若不可达，`00-sources.sh` 会退回默认分支并打印告警。介意可复现性时，请把 `sources/manifest.env` 里的 `RKBIN_COMMIT` 改成公开仓库实际存在的 commit。

## 4. 验证状态（2026-12-05，第二次修订）

**已验证**

- 5 个补丁对 pristine HEAD `git apply --check` 全部通过；再用构建脚本实际使用的 `patch -p1 --dry-run --forward` 复验，5/5 通过。
- 全部 shell 脚本 `bash -n`、`mkgpt.py` 语法、`.github/workflows/build.yml` YAML 解析通过；`scripts/selfcheck.sh` 预检（含 nounset 反模式扫描）通过。
- GPT 布局扇区算术静态验证通过（可选离线路径）：loader@64、uboot@16384、p1@32768 互不重叠，p3 末尾落在磁盘范围内。**注意**：`50-assemble.sh` / `mkgpt.py` 的离线 GPT 只建 boot+rootfs+vendor 三分区（现已支持 p3 vendor），不建 p5 userdata，与当前 overlayfs 方案不完全等价；默认 CI 路径（parameter.txt）才是有效路径。
- `tools/` 两个二进制经 `file`/`ldd` 确认为 x86-64 **静态链接**、无动态库依赖；SHA256 与远端构建机原件一致。
- 内核 Image/dtb/modules、Alpine rootfs（现为 `mksquashfs -comp xz`）、initramfs cpio 与远端已跑通的流程一致。
- 内核 config 已确认 `CONFIG_SQUASHFS=y`（ZLIB/XZ/LZO 解压均开）、`CONFIG_DEVTMPFS=y`、`CONFIG_EXT4_FS=y`；本次补开 `CONFIG_OVERLAY_FS=y`，需勾选 `build_kernel` 重编内核。

**CI 运行记录**

- 第 1 次失败：`E: Unable to locate package gptfdisk`（ubuntu-24.04 runner 的 apt 源没有该包），发生在 `Install build dependencies`。
  - 处理：按用户决定改为「**CI 只产分包 + package-file，封包留到刷机前本地做**」。不再需要 GPT 组装 → apt 列表删除 `gptfdisk`，`Toolchain sanity` 不再检查 sgdisk；新增 `60-package.sh` 作为默认最后一步；`50-assemble.sh` / `mkgpt.py` 降级为可选离线脚本（mkgpt.py 改为纯 Python 标准库生成 GPT）。
- 第 2 次失败：`scripts/00-sources.sh: line 14: name: unbound variable`（`./scripts/build.sh --ci`）。
  - 根因：`set -u` 下同一条 `local` 语句的所有 `$var` 在赋值前展开，`local repo="$1" commit="$2" name="$3" dest="$SRC_DIR/$name"` 引用了尚未赋值的 `name`。`copy_one()` 第 33 行同病。
  - 处理：拆成两条 `local`；新增 `scripts/selfcheck.sh`（`bash -n` + 静态检查该反模式），workflow 增加 `Preflight` 步骤在重编译前拦截这类错误。
  - 顺带修复下一个必然失败点：`20-uboot.sh` 裸 `make` 改为厂商 `make.sh`（见第 2 节）。
- 第 3 次运行：`U-Boot 编译成功`（`Platform RK3528 is build OK`、`uboot.img (FIT...) is ready`、`rk3528_spl_loader_v1.11.106.bin ... is ready`，GCC 13 也通过），但 `20-uboot.sh` 报 `make.sh did not produce rk3528_loader_*.bin`。
  - 根因：脚本硬编码 `rk3528_loader_*.bin`；CI 固定 commit 的 rkbin 走 SPL 打包路径，产物叫 `rk3528_spl_loader_v1.11.106.bin`（见第 2 节）。
  - 处理：改为按优先级通配匹配 + rkbin 树兜底 + 失败时打印候选 `.bin`；已用假文件名在 bash 下验证 CI / 老 / 共存 / 诱饵四种场景。
- 第 4 次失败：`40-rootfs.sh` 在把 Image/dtb/initramfs 拷进 `out/work/boot` 前就 `chown -R 0:0 "$BOOT"`，runner 用户随后 `cp` 得到 `Permission denied`。处理：`$BOOT` 的 chown 延后到拷贝完成、`mke2fs` 之前。
- 第 5 次失败：`scripts/60-package.sh` 在 git 中模式为 `100644`，`build.sh` 直接执行报 `Permission denied`（exit 126）。处理：`chmod +x`，并在 `selfcheck.sh` 加可执行位预检。此时 boot.img/rootfs.img/initramfs 均已成功生成（见 2026-12-06 日志）。
- 第 6 次：按用户要求改为 CI 直接封 `update.img`——新增 `70-pack.sh` 调用 `tools/afptool` + `tools/rkImageMaker`，`build.sh` 末尾执行，workflow 单独上传 `update.img` Artifact；同步更新 README / PACK.md / flash.txt。
- 第 7 次刷机（真机）：镜像已引导进 OpenRC，但 getty 刷屏 `can't open /dev/ttyS0` / `/dev/tty1` 与 `Service 'hwdrivers' needs non existent service 'dev'`。根因是 base rootfs 用 `docker export alpine:3.24`，容器镜像删掉了整个 `/etc/init.d`。处理：`40-rootfs.sh` 改为下载官方 aarch64 minirootfs 并校验上游 SHA256（提交 `58c7f5e`）。
- 分区号真机确认：`part list mmc 0` 显示 p1=uboot / p2=boot / p3=rootfs，原 `sysboot mmc 0:1` 读到 uboot raw FIT 导致 `Failed to mount ext2 filesystem`，已改 `mmc 0:2`；`root=` 与 DTS bootargs 同步改 p3。
- 第 8 次改造：只读 rootfs + overlayfs——p2 缩到 64M、p3 改 squashfs 256M、新增 p4 `userdata:grow`；`initramfs/init` 改为 squashfs lower + ext4 upper/work 的 overlay 挂载；内核打开 `CONFIG_OVERLAY_FS=y`。
- 第 9 次失败：`=== downloading official Alpine minirootfs (3.24.4 aarch64) ===` 后 `curl: (22) ... 404`。根因：minirootfs 的 tar.gz 是 200，但 Alpine 3.24 的 releases 目录**没有目录级 `SHA256SUMS`**，校验文件是每个文件旁的 `<filename>.sha256`。处理：`SUMS_URL="${MINIROOTFS_URL}.sha256"`，取首字段作期望值（提交 `a643004`）。
- 第 10 次失败：`BUILD_UBOOT=false BUILD_KERNEL=true` 时 `ERROR: cached MiniLoaderAll.bin missing (cache miss?)`。根因：前 9 次 CI 均在 Build 步骤失败，位于其后的 `Cache U-Boot artifacts` 从未执行，缓存从未建立。处理：`scripts/build.sh` 改为缓存不完整时自动回退重编，并把实际构建标志写进 `$GITHUB_ENV`；workflow 的 `cache/save` 步骤按实际标志执行，保证新产物入缓存。
- 第 11 次失败：minirootfs 下载处再次 `curl: (22) ... 404`。本地核验 tar.gz 与其 `.sha256` 两个 URL 均为 200，判断为 CDN 偶发 404 或该次运行用了修复前的脚本。处理：`ALPINE_MINIROOTFS_SHA256` 固定到 `sources/manifest.env`（4b14c18f…），校验不再依赖在线 `.sha256`（在线文件仅作兜底）；两次 curl 都加 `--retry 3 --retry-all-errors` 并在失败时打印完整 URL。
- 流程优化：minirootfs 下载/校验抽成 `scripts/05-fetch-rootfs.sh`（幂等），workflow 在 Preflight 后、编译前作为独立步骤 `Fetch Alpine minirootfs (early)` 调用；`build.sh` 也在源码拉取前调用，`40-rootfs.sh` 只负责解压。这样 minirootfs 的 URL 404 / 校验失败会在十几分钟的内核编译之前立即暴露。
- 第 12 次刷机（真机，overlayfs 首启）：内核正常起到 `/init`，但 `INITRAMFS: userdata (p4) mount failed` 后掉进 `~ #` rescue shell。三个根因：① busybox-static **没有 mke2fs applet**（`mke2fs: applet not found`，被脚本 `2>/dev/null` 吞掉），p4 从未被格式化；② initramfs cpio 里没有 `/proc`/`/sys` 目录，`mount proc` 失败、`/proc/cmdline` 读不到；③ p4 候选列表重复导致格式化打印两次。处理：`40-rootfs.sh` 在 arm64 容器里 `apk add e2fsprogs`，把真实 `mke2fs` + `ldd` 全部动态库（含 musl loader）按原路径复制进 initramfs；`init` 补 `mkdir -p /proc /sys /dev`、改用 `/sbin/mke2fs` 并保留 stderr、去重候选。已用 x86 容器 `chroot /ird /sbin/mke2fs -V` 验证复制逻辑自包含。
- 升级 Alpine 3.24.4 → **3.25.0（latest-stable）**：`ALPINE_BRANCH/VERSION/SHA256` 同步改为 3.25/3.25.0/`d5b86450…`；`rootfs/overlay/etc/apk/repositories` 的 main/community 从 v3.24 改 v3.25（否则运行期 `apk add` 会用旧仓库、与新 base 混版）。`apk-world.txt` 的 16 个包已逐个核对 3.25 aarch64 APKINDEX 全部存在。注：minirootfs 本身不含 `/etc/init.d`（与 3.24 一样），由 `apk add openrc` 生成。**待本轮 CI 与真机验证**。

**未验证 / 本轮风险点**

- 只读 rootfs + overlayfs 全链路（需本轮 CI + 真机确认）：
  1. `afptool` 对 `parameter.txt` 里 `userdata:grow` 且 package-file 无对应镜像的处理——这是 Rockchip 标准组合，理论上通过，待封包验证。
  2. BusyBox `mke2fs -t ext4` 首次格式化 p4 是否可用；脚本已内建不带 `-t` 的兜底（ext2 也能被 ext4 驱动挂载）。
  3. 内核 `CONFIG_OVERLAY_FS=y` 后必须勾选 `build_kernel`，不能复用旧缓存的 Image/modules。
  4. overlay 挂载后 `/dev` 的延续：initramfs 额外把 devtmpfs 挂到新 root 的 `/dev`，确保 getty 能打开 `/dev/ttyS0`、`/dev/tty1`。
- `afptool` / `rkImageMaker` 端到端打包已由 CI 的 `70-pack.sh` 承担，不再需要用户刷机前手动封包。
- ~~U-Boot 2017.09 在 Ubuntu 24.04 / GCC 13 下的编译~~ → **第 3 次运行已证实通过**（厂商 `make.sh` + `KCFLAGS/HOSTCFLAGS=-Wno-error` 生效）。
- 温复位加固后的 OTG 软重启压测（见第 1 节）。

重跑后请以 Artifact 是否产出为准；若失败，优先看 `Toolchain sanity` 输出与第 2 节（U-Boot 工具链）。

## 5. eMMC 运行约 30 分钟后 hung task panic（已定位，补丁修复待真机验证）

**现象**：系统稳定运行约 33 分钟（panic 现场 uptime 2179s）后 `mmc0: Timeout waiting for hardware interrupt`，紧接着

```
kworker/2:0H blocked for more than 120 seconds
Workqueue: kblockd blk_mq_timeout_work
  __synchronize_srcu -> synchronize_srcu -> wait_for_completion
Kernel panic - not syncing: hung_task: blocked tasks
```

SDHCI 寄存器转储里 `Int stat` 的 Command Complete / Data End 已置位，硬件其实完成了命令，但 `completion` 无人收——是软件侧死锁，不是 eMMC 卡或硬件超时。panic 时温度 50°C、DDR training 正常，排除过热和 DDR 时序。

**根因调查（逐层排除）**：

1. 启动日志的关键行：

   ```
   sdhci-dwcmshc ffbf0000.mmc: failed to set PD rpm always on, SoC may hang later: -ENODEV
   ```

   6.12 驱动 `dwcmshc_probe()` 调用 `dev_pm_genpd_rpm_always_on(dev, true)`，返回 `-ENODEV` 表示**设备不属于任何 genpd**。

2. 真机核对：`/proc/device-tree/ffbf0000.mmc/power-domains` 不存在；`pm_genpd_summary` 只有 GPU/RKVDEC/RKVENC/VO/VPU 五个域。**RK3528 的 power-controller 里根本没有 eMMC 域**，原厂 Android DTB 的 eMMC 节点同样没有 `power-domains` 属性。所以"给 mmc 节点补 power-domains phandle"这条路不存在——没有可引用的 PD。

3. 对比 6.1 与 6.12 驱动：6.1 用 `if (dev->pm_domain) genpd->flags |= GENPD_FLAG_RPM_ALWAYS_ON` 直接改 genpd 标志；6.12 换成 `dev_pm_genpd_rpm_always_on()`，无 PD 时失败，但**随后无条件启用了 50ms runtime autosuspend**（`pm_runtime_set_autosuspend_delay(50)` + `pm_runtime_use_autosuspend` + `pm_runtime_put_autosuspend`）。eMMC 控制器一旦被 runtime suspend，长时间负载下时钟/状态恢复失败 → mmc0 命令超时 → block 层 `blk_mq_timeout_work` → `synchronize_srcu` 等一个永不完成的 grace period → kworker D 状态 120s → hung task panic。30 分钟后才发作符合 idle 后首次 suspend 的时间尺度。

**修复**：内核补丁 `patches/kernel/0003-dwcmshc-no-autosuspend-without-pd.patch`。当 `dev_pm_genpd_rpm_always_on()` 返回 `-ENODEV`（无 PM domain）时，改用 `pm_runtime_forbid(dev)` + `pm_runtime_put_noidle(dev)` 让 eMMC 控制器保持 runtime-active（配平 probe 开头的 `pm_runtime_get_noresume`），不再 autosuspend；有真实 PD 的平台保持原行为。已在 pinned commit 上验证补丁可正向应用/反向回退。

bootargs 里的 `clk_ignore_unused pd_ignore_unused` 保留为额外保险，但 `pd_ignore_unused` 对无 PD 的 eMMC 无效——真正修复靠 0003 补丁。

**待真机验证**：重新构建刷机后跑 **> 35 分钟**长稳（上次 2179s≈36.3min 崩），确认不再出现 mmc0 超时 + hung task panic。若通过，可考虑移除 `pd_ignore_unused` 以减少启动噪音。

## 6. 其他

- HDMI 控制台：内核 fbcon 正常，登录终端靠 `rootfs/overlay/etc/inittab` 的 `tty1::respawn:/sbin/getty 38400 tty1`（`console=tty0` 在 bootargs 中）。
- root 分区设备号：GPT 分区为 p1=uboot / p2=boot / p3=rootfs / p4=vendor / p5=userdata（真机 `part list mmc 0` 已确认旧布局的前三个）。`sysboot mmc 0:2` 从 p2 读 extlinux，内核 `root=/dev/mmcblk0p3`（ro squashfs）；设备可能枚举为 `mmcblk2`，`initramfs/init` 会先按 cmdline 的 `root=` 探测 squashfs，再扫描 `mmcblk0/1/2` 的 p3/p2，vendor 与 userdata 从同一磁盘的 p4/p5 推导并回退扫描，不依赖固定编号。
- 第 7 次刷机失败（真机验证）：`sysboot mmc 0:1 ...` 报 `Failed to mount ext2 filesystem`——p1 是 uboot 的 raw FIT 镜像，不是 ext4。修正为 `mmc 0:2`（boot），并同步 `root=`、DTS bootargs、initramfs 探测列表、文档分区图。此前 `Failed to load DTB, ret=-19` / `Failed to get kernel dtb, ret=-22` 是 U-Boot 找不到 kernel-dtb 分区的无害告警，sysboot 从 extlinux.conf 的 `FDT /rk3528-cd1000-linux.dtb` 自行加载。
- `rootfs/overlay/etc/fstab` 不挂载 userdata：它由 initramfs 挂成 overlayfs 的 upperdir，以 `/` 的形式呈现，不对应 fstab 里的独立挂载点。
- `aic8800_*`（WiFi）模块在 6.12.69 模块树中可能不存在，`/etc/modules` 里保留为注释，避免启动报错。
- 开机 logo 走 **boot.scr**（不是 Android resource 分区，也不是 extlinux 指令）。`bootcmd` 先从 p2 `ext4load /boot.scr` 并 `source`；脚本 `ext4load /logo.bmp` 到 `0x0c000000` 后 `rockchip_show_bmp logo.bmp 0x0c000000`（地址参数是十六进制）再 `sysboot`。boot.scr 缺失时回退纯 sysboot，仍能启动只是无 logo。
- **首次真机实测踩坑（已修复）**：开机在 `## Executing script at 00c00000` 后刷屏 `Unknown command '<乱码>'` + 大量 `=>`，但内核仍能启动。根因**不是** boot.cmd 内容，而是 boot.scr 的 mkimage 版本：设备 U-Boot 2017.09 的 `source` 用长度表终止符 `0xffffffff` 定位脚本体，而宿主 `u-boot-tools` 的 mkimage 2025.01 写 `0x00000000`，导致 `source` 扫描 RAM 越界执行垃圾。修复：`20-uboot.sh` 把 U-Boot 树自带的 `tools/mkimage` 存成 `out/mkimage` 并随 U-Boot 一起缓存；`40-rootfs.sh` 用它（而非系统 mkimage）打包 boot.scr。正确的 boot.scr 在偏移 0x40 处是 `0000 04bf ffff ffff`。
- **仍需真机确认**：换用配套 mkimage 后 logo 是否真正显示。若 `rockchip_show_bmp` 仍失败或无显示，优先查 display 在 boot.scr 执行时是否已 probe（`CONFIG_DM_VIDEO=y`，重定位后 probe，正常应就绪）与 `logo.bmp` 是否真在 p2。详见 `board/logo/README.md`。
- **rootfs 构建不再依赖 docker（2026-12-08 改造）**：`40-rootfs.sh` 原用三处 `docker run --platform linux/arm64`（apk 装包 / sed 改密码 / initramfs 提取库）。改为：把 `qemu-aarch64-static`（静态二进制）拷进 arm64 rootfs，用 `chroot <RF> /usr/bin/qemu-aarch64-static /sbin/apk add ...` 原地装包；改密码是纯文本 `sed`，无需 docker；`busybox-static`/`e2fsprogs` 本就在 `apk-world.txt`，initramfs 直接从装好的 rootfs 提取 mke2fs，`ldd` 也在同一 qemu chroot 里跑。结束时删除 rootfs 里的 qemu，不污染镜像。依赖：`qemu-user-static`（CI 已装）；脚本自动把 `/usr/sbin` 加进 PATH（mke2fs 在那）。已在远端 Debian 13 真机端到端验证：38 包装好、initramfs 含 mke2fs+loader+6 库、boot.img/rootfs.img 均产出、无 qemu 泄漏。
- **改为本地 apk 仓库 + 首启安装（2026-12-09）**：不再在构建阶段 `apk add` 全部 12 个包。`06-fetch-apks.sh` 下载并校验 `alpine-uboot-3.25.0-aarch64.tar.gz`（SHA256 固定），只提取 `apks/aarch64`（95 个 apk，约 14 MB），CI 缓存该目录。`40-rootfs.sh` 把 apk 放进 `/var/cache/apk` 并用 `apk index` 生成本地仓库；initramfs 直接从 apk 解出动态 busybox、mke2fs 及依赖库，不再需要 `busybox-static` 或从安装后的 rootfs 里 `ldd`。`apk-world.txt` 精简为 12 个包（去掉 `busybox-static`/`gptfdisk`/`kmod`/`wireless-tools`——后两者在 tarball 的 apk 集合中不存在）。**关键坑**：官方 minirootfs 的 `inittab` 调用 `/sbin/openrc`，但它不带 `/sbin/openrc` 也不带 `/etc/init.d`，所以构建阶段仍必须 chroot 用本地仓库装最小 `openrc` 引导；其余包由 `cd1000-firstboot` OpenRC 服务首启在 p4 overlay 上安装并回写 board overlay，装完写 `/etc/cd1000/packages-installed` 标记。该方案尚未真机验证首启安装流程。**首个 CI 运行失败并已修复（2026-12-09）**：`apk add openrc` 报 `WARNING: opening /var/cache/apk/aarch64/APKINDEX.tar.gz: No such file or directory` 并回退外网仓库（DNS 失败）。原因：apk 把本地目录仓库展开成 `<repo>/<arch>/APKINDEX.tar.gz`，而索引生成在根目录；且 `bridge` 等包是 `noarch`，索引里原样记录会让 apk 去 `noarch/` 找包。修复：apk 与索引都放 `/var/cache/apk/aarch64/`，`apk index --rewrite-arch aarch64`，并给所有 `apk add` 加 `--repositories-file /dev/null` 屏蔽 `/etc/apk/repositories` 的外网仓库。已在无网络 arm64 Alpine 容器中验证：最小 openrc 引导与完整 12 包清单都能纯本地安装成功。

## 7. tools/ 私有二进制与分发授权

`tools/afptool`、`tools/rkImageMaker` 来自 Rockchip SocToolKit v2.54，是 x86-64 静态链接的私有二进制（各约 1.9 MB），与双系统固件 `build_firmware.sh` 使用的原件一致。**CI 通过 `70-pack.sh` 直接调用它们封 `update.img`**。

若本仓库计划公开到 GitHub，请先确认这两个工具的分发授权；否则把 `tools/afptool`、`tools/rkImageMaker` 加入 `.gitignore`，并把 `70-pack.sh` 改成从私有位置读取（或设置 `USE_PREBUILT_UBOOT` 之类的开关跳过封包步骤）。

## 8. vendor 分区独立化（2026-12-12，待真机验证）

**改动**：把构建期写进 rootfs 的全部板级定制内容从 `rootfs.img`（p3）剥离，放进新的 `vendor.img`（p4，squashfs 只读），作为 overlayfs 优先级更高的 lowerdir：

```
p3 rootfs.img  = Alpine 官方 minirootfs 原样（零改动，无 OpenRC）
p4 vendor.img  = OpenRC 引导(/sbin/openrc,/etc/init.d,/etc/rc.conf)、rootfs/overlay 配置、
                 apk-world.txt、/var/cache/apk 离线仓库(含 APKINDEX)、
                 /lib/modules、/lib/firmware/aic8800_sdio、root 密码
p5 userdata    = upperdir/workdir（grow，ext4）
initramfs: lowerdir=/vendor:/lower, upperdir=/overlay/upper
```

连带改动：`manifest.env` 新增 `VENDOR_SIZE=256M`；新增独立脚本 `45-vendor.sh`；`initramfs/init` 挂 p4 到 `/vendor`、p5 由原 p4 顺延；`60-package.sh` 的 mtdparts/package-file/PACK.md/SHA256SUMS 加 vendor；`50-assemble.sh` + `mkgpt.py` 支持第三个分区（verify/selftest 已改为三分区）；workflow 加 `vendor_size` 输入。

**脚本职责再拆分（同日后续改动）**：p3 变成纯原始 Alpine 镜像，构建职责按产物彻底分开：
- `30-kernel.sh` / `35-aic8800.sh` 把模块与固件**直接**装进 `$WORK_DIR/vendor`（`lib.sh` 的 `VENDOR_STAGE`），不写 `$WORK_DIR/rootfs`；workflow 的 kernel cache 路径是 `out/work/vendor/lib/modules` 与 `out/work/vendor/lib/firmware/aic8800_sdio`，`build.sh` 的完整性检查同步。
- `40-rootfs.sh`（最简）只做两件事：把官方 minirootfs tarball 解包到 `$RF` → `mksquashfs $RF → rootfs.img`。**零改动**：不生成 apk 仓库、不装 OpenRC、不解 initramfs、不打 boot.img。
- `42-boot.sh`（新增）产出启动载荷：从本地 apk 解 busybox/mke2fs/libeconf 构建 initramfs，把 Image/dtb/initramfs/extlinux.conf/boot.scr(mkimage)+logo 打进 `boot.img`。
- `45-vendor.sh` 组装 p4：在 `$WORK_DIR/apk-index-root`（`$RF` 的临时副本，不碰 p3 本体）里用 qemu chroot `apk index` 生成仓库；把 `openrc`/`openrc-user`/`libcap2` 三个 apk 解包到临时 root 后，按「OpenRC 默认 → 板级 overlay 覆盖」顺序合并 `/etc`（板级 inittab 等生效，OpenRC 的 init.d/rc.conf 补齐）；加上 apk-world、root 密码（从 `$RF/etc/shadow` 复制后改 hash），最终 `mksquashfs → vendor.img`。它**不删** `$VF` 本体，只重建自己拥有的子树，避免抹掉缓存复用时恢复的模块/固件。
- `build.sh` 调用顺序：`40-rootfs.sh` → `42-boot.sh` → `45-vendor.sh` → `60-package.sh` → `70-pack.sh`。

**设计要点**：p3 与 vendor 分离后，Alpine 基础镜像完全上游原样，任何板级改动只影响 p4；升级 Alpine 只需重刷 p3。OpenRC 从 vendor 补齐的依据：官方 minirootfs 的 inittab 调用 `/sbin/openrc` 但镜像不含它；openrc apk 自带 rc.conf/init.d/空 runlevels，`.post-install` 在无旧 `rcS.d` 时是 no-op，依赖 `openrc-user`+`libcap2`（都在 apk 缓存），`ifupdown-any` 由 base 自带 `/sbin/ifup` 满足——因此 tar 解包等价 `apk add`。vendor 作为额外 lowerdir 使得 `/var/cache/apk`、`/etc/init.d`、`/lib/modules` 等运行期路径无需改动，overlayfs 合并同名目录。

**待真机验证**（本轮只做静态校验，`bash -n` 全通过、`mkgpt.py selftest` 三分区通过、DTC/缓存未受影响）：
1. `upgrade_tool UF update.img` 后 `part list mmc 0` 是否出现 5 个分区，p4 名称/尺寸是否为 vendor；
2. 串口是否出现 `INITRAMFS: lower=... vendor=... upper=...`，没有 `vendor (p4) squashfs mount failed`；
3. 起来后 `cat /etc/hostname`、`ls /var/cache/apk/aarch64/APKINDEX.tar.gz`、`ls /lib/modules/$(uname -r)/extra/`、`ls /lib/firmware/aic8800_sdio` 是否都能读到（验证跨层合并）；
3b. **OpenRC 从 vendor 层启动**：`ls -l /sbin/openrc /etc/rc.conf /etc/init.d/rc`、`rc-status` 是否正常列出 runlevels、`rc-service cd1000-firstboot status` 是否能找到服务。若 openrc 报缺 `libcap.so.2`，检查 `/usr/lib/libcap.so.2`（libcap2 apk 已在 vendor 层）；
4. `rc-service cd1000-firstboot status`、sshd、wlan0/hci0 是否与改造前一致；
4b. **硬件 watchdog 喂狗**：`rc-service cd1000-watchdog status` 应为 started，`ps | grep watchdog` 看到 busybox watchdog 进程，`cat /sys/class/watchdog/watchdog0/state` 为 `active`（或 `timeleft` 在倒数）；若服务报 `no writable watchdog device`，检查 DTS `&wdt` 是否 okay、内核 `CONFIG_DW_WATCHDOG=y`、`/dev/watchdog*` 节点是否由 devtmpfs 生成。
4c. **无线/蓝牙延迟启动（2026-12-13 改动，待真机验证）**：`cd1000-wireless` 不再在 `start()` 里阻塞等 10s(wlan0)+5s(hci0)，改为 insmod 后由后台脚本 `cd1000-wifi-ready` 等设备就绪再 ifup wlan0 / 按序启动 dbus→bluetooth→bluealsa。验证：① 串口从内核起到 login 提示的耗时应明显缩短（原来固定多吃约 15s）；② 稍等（约 lo/serdev probe 时间）后 `ip link show wlan0`、`ifstatus wlan0`、`hciconfig hci0` / `bluetoothctl list`、`rc-service bluealsa status` 应与改造前一致；③ `ps | grep cd1000-wifi-ready` 在完成后应消失（脚本跑完即退）；④ 首启仍要先由 firstboot 装包写 `/etc/cd1000/packages-installed`，后台脚本等该 marker，故蓝牙栈只在首启装包后才起——若 hci0 迟迟不来查 `dmesg | grep -i aic8800`。注意系统**无 udev/eudev**，所以 wlan0 用 `iface` 定义、去掉 `auto`，由脚本显式 `ifup`，不能改回 `allow-hotplug`（没有 udev 规则触发）。
4d. ~~**hardlockup detector 抓现场**~~ **已作废（2026-12-13 真机证伪）**：真机 `dmesg` 显示 `watchdog: NMI not fully supported` + `Hard watchdog permanently disabled`，且本内核源码 `kernel/watchdog_hld.c` 只有 perf-NMI 实现、**完全没有 buddy 代码**（`CONFIG_HARDLOCKUP_DETECTOR_PREFER_BUDDY` 是空选项），故 `hardlockup_panic=1` 永远不会触发。第 4 次冻结 pstore 只有 `console-ramoops-0`、无 `dmesg-ramoops` 即证。替代方案见 4j（watchdog pretimeout panic）。保留 `sysrq_always_enabled=1` 用于手动 `echo c > /proc/sysrq-trigger` 验证 pstore 链路。
4e. **周期性冻结二分定位**：用 `extlinux.conf` 的 `nodvfs` 启动项（`cpufreq.off=1`，开机按提示输入）跑长稳；若冻结消失则锁定 DVFS/OPP（真机已确认 CPU 10s 内 1.608→2.016GHz 跳变）。其次停掉无连接却仍在跑的 `udhcpc -i wlan0`（`57s ≈ DHCP T1` 可疑）并观察是否复现；再其次把 `/sys/bus/platform/devices/ffbf0000.mmc/power/control` 设为 `on`（SDIO 控制器实测 suspended 223s / active 3.5s）验证 runtime PM 假设。已排除 CPUIdle（`current_driver=none`）、温控 trip（无 trip_point）、cron（`/etc/periodic/*` 空）。心跳最后一行可从 `console-ramoops-0` 的 `[CD1000-BB]` 读取。

4f. **电源键长按重启 + watchdog NOWAYOUT + 显示 PLL 禁用（2026-12-13 改动，待刷机验证）**：① `rc-service cd1000-powerd status` 为 started，按住 POWER 键 ≥4s 应强制重启（内核 input 子系统活着时）；② `dmesg | grep cd1000-powerd` 应看到 `watching /dev/input/eventN`——若报 `no /dev/input/event*`，查 `CONFIG_KEYBOARD_GPIO=y` 与 DTS `gpio-keys` 节点；③ 内核开 `CONFIG_WATCHDOG_NOWAYOUT=y` 后，`/dev/watchdog` 一旦打开就无法 close 停狗（正常 reboot 不受影响）；④ 用 `fdtget /proc/device-tree/...` 或启动后 `ls /sys/class/drm/` 确认 HDMI/CVBS 编码器未注册——DTS 已禁用 `&hdmi`/`&hdmiphy`/`&hdmi_in_vp0`/`&tve`/`&tve_in_vp1` 及两个 route，VOP 仍 okay（framebuffer 控制台在）；⑤ **关键二分**：本轮冻结仍精确发生在 ~1900s 且锁频/静态 IP 均已排除，最后一次死机连 watchdog 计数都停、复位键无效、串口静默 → 卡在时钟/总线层。若禁用显示 PLL 后长稳不再冻结，即锁定 HDMI/CVBS 显示时钟域；若仍冻结，下一步查 SDIO runtime PM 与内核 timer。
4g. **系统睡眠 / runtime PM 二分（2026-12-13 改动，待刷机验证）**：新增 `nosleep` 诊断启动项（`nohlt cpuidle.off=1 no_console_suspend=1 cd1000.diag=nosleep`，开机按 `boot:` 提示输入）。验证：① `cat /proc/cmdline` 应含上述三个参数；② 正常启动项下 `rc-service cd1000-nosleep status` 为 started 但**是 no-op**（`dmesg | grep cd1000-nosleep` 应显示 `not in nosleep diag mode`），系统行为不变；③ 用 `nosleep` 启动项跑长稳，若 ~1900s 冻结消失，即锁定睡眠/电源域门控方向（CPU idle、runtime PM、genpd）；④ nosleep 模式下 `dmesg | grep cd1000-nosleep` 应显示 `runtime PM pinned active`，并抽查 `cat /sys/bus/platform/devices/ffbf0000.mmc/power/control` 为 `on`、SDIO 主机 `runtime_status` 保持 `active`；⑤ 任意启动项下 `dmesg | grep CD1000-BB` 的心跳新含 `pm idle=... sdio_rpm=... sdio_susp_us=...` 一行——冻结前若显示 SDIO 刚进入 suspended 或某个 idle state 驻留时间大跳，即为直接证据。注意 `CONFIG_PM_AUTOSLEEP` 未编译，内核不会主动整机 suspend，嫌疑集中在设备级 runtime PM + genpd。

4h. **显示流水线熄屏/DPMS 二分（2026-12-13 改动，待刷机验证）**：新增 `novop` 诊断启动项 + 专用 DTB `rk3528-cd1000-linux-novop.dtb`（`10-patches.sh` 安装、`0001-dts-makefile-add-cd1000.patch` 让 `make dtbs` 编译、`42-boot.sh` 打进 boot 分区、workflow 缓存与 KE_HASH 已同步）。DTB 里 `&display_subsystem`/`&vop`/`&vop_mmu` 全 disabled，串口专用 console（`novop` 项去掉 `console=tty0`）。验证：① 开机 `boot:` 输入 `novop`，`cat /proc/cmdline` 应含 `cd1000.diag=novop consoleblank=0`，`cat /proc/device-tree/vop@ff840000/status` 应为 `disabled`；② `ls /sys/class/drm/` 应为空（无 VOP 则无 card0）；③ 该模式用串口观察（无 framebuffer），跑长稳看 ~1900s 冻结是否消失——**若消失而普通/`nosleep` 项仍冻结，锁定 VOP2/显示时钟域/DPMS**；④ 若 `novop` 仍冻结，显示流水线彻底排除，转内核 timer/驱动死锁。背景：6.12 内核 `blankinterval` 默认 0、无桌面环境，故"3~10 分钟熄屏"若成立更可能是 DRM/fbdev DPMS 或显示驱动 runtime suspend（DPMS sysfs 只读，无法写 on 强制保持，故用 DTB 移除整条显示链路来二分）。两个 DTB 已用 clang+dtc 编译验证，novop 里 VOP/VOP-MMU/display-subsystem/HDMI/TVE 均 disabled。

4i. **shell-only 诊断 initramfs（2026-12-13 改动，待刷机验证）**：新增极简 `initramfs/init-shell` + 构建产物 `initramfs-shell`（`42-boot.sh` 用同一 busybox apk 造符号链接农场、打进 boot 分区），extlinux 加 `LABEL shell`（`init=/init cd1000.diag=shell`，串口专用 console），SHA256SUMS/build 缓存/workflow 压缩列表已同步。验证：① 开机 `boot:` 输入 `shell`，串口应直接出现 `#` shell 提示符（无 login、无 OpenRC、无 `[CD1000-BB]` 心跳）；② `cat /proc/cmdline` 含 `init=/init cd1000.diag=shell`，`cat /proc/mounts` 里**没有** overlay/squashfs/mmblk 分区（只有 proc/sys/devtmpfs/tmpfs）；③ `ls /bin/sh` 存在、`ls /lib/modules` 应为空（无 rootfs）；④ 跑长稳看 ~1900s 冻结：**若仍冻结 → 纯内核/驱动/硬件层（用户态服务全部排除）**；若消失 → 问题在某个用户态服务（再逐个回加 watchdog/wireless/blackbox 定位）。注意：该模式无 watchdog 喂狗，冻结后需手动断电；`hardlockup_panic=1` 仍会让硬锁死触发内核 panic 自复位。

4j. **watchdog pretimeout panic 抓现场（2026-12-13 改动，待重编内核 + 刷机验证）**：因 hardlockup 永远不可用（见 4d），改用 dw_wdt 的两段式 pretimeout：第一段 IRQ 触发 panic → 完整 `dmesg-ramoops` 落 pstore，第二段硬件复位兜底。改动：内核 config 开 `CONFIG_WATCHDOG_PRETIMEOUT_GOV/Gov_PANIC/Default_GOV_PANIC=y`；新增 `tools/cd1000-wdt-feed.c`（静态链接，`WDIOC_SETPRETIMEOUT`+`WDIOC_KEEPALIVE`），由 `45-vendor.sh` 用 `$CROSS_COMPILE gcc -static` 编进 vendor `/usr/local/sbin/`；`cd1000-watchdog` 服务改用它（reset 60s / panic ~30s / ping 10s）。**验证**：① `cat /sys/class/watchdog/watchdog0/options` 应含 `0x200`（WDIOF_PRETIMEOUT），`cat .../pretimeout` 非 0（约 30）；② `ps | grep cd1000-wdt-feed` 为 started，`cat /sys/class/watchdog/watchdog0/state` 为 active；③ `cat /sys/class/watchdog/watchdog0/pretimeout_governor` 应为 `panic`，`pretimeout_available_governors` 含 panic；④ **关键**：人为停喂狗（如 `kill -STOP` 喂狗进程或直接 `echo c > /proc/sysrq-trigger`），重启后 `/sys/fs/pstore/` 应出现带调用栈的 `dmesg-ramoops-0`——这一次即使整机凝固，watchdog IRQ（GIC SPI 60，独立于 NMI/perf）也会在 ~30s 先触发 panic 留下现场；⑤ 若 pstore 仍只有 console-ramoops 而无 dmesg-ramoops，说明冻结连 watchdog IRQ/时钟都停了（更深层的时钟域挂死），此时只能靠 blackbox 最后一行 + 各诊断启动项二分。

5. 改一处板级配置后只重刷 p4，确认 p5 上已装的包与配置不丢。

**风险**：`mtdparts` 里 vendor 分区名为 `vendor`，与 Android 原厂分区同名但语义不同；Rockchip `afptool` 对 `package-file` 中 `vendor` 条目 + `userdata:grow` 的组合尚未在真机封包验证过。另外 `manifest.env` 变化会让 `UB_HASH`/`KE_HASH` 失效，首次触发 workflow 实际会全量重建（即使不勾 `build_kernel`/`build_uboot`）。
