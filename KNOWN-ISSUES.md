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
- GPT 布局扇区算术静态验证通过（可选离线路径）：loader@64、uboot@16384、p1@32768 互不重叠，p2 末尾落在磁盘范围内。
- `tools/` 两个二进制经 `file`/`ldd` 确认为 x86-64 **静态链接**、无动态库依赖；SHA256 与远端构建机原件一致。
- 内核 Image/dtb/modules、Alpine rootfs + `mke2fs -d`、initramfs cpio 与远端已跑通的流程一致。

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
- 第 6 次（当前）：按用户要求改为 CI 直接封 `update.img`——新增 `70-pack.sh` 调用 `tools/afptool` + `tools/rkImageMaker`，`build.sh` 末尾执行，workflow 单独上传 `update.img` Artifact；同步更新 README / PACK.md / flash.txt。**待本次运行确认**。

**未验证**

- GitHub Actions 全流程（需重跑确认）。
- `afptool` / `rkImageMaker` 在干净 runner 上的端到端打包：现由 CI 的 `70-pack.sh` 执行（即第 6 次运行要验证的部分）；不再需要用户刷机前手动封包。
- ~~U-Boot 2017.09 在 Ubuntu 24.04 / GCC 13 下的编译~~ → **第 3 次运行已证实通过**（厂商 `make.sh` + `KCFLAGS/HOSTCFLAGS=-Wno-error` 生效）。
- 温复位加固后的 OTG 软重启压测（见第 1 节）。

重跑后请以 Artifact 是否产出为准；若失败，优先看 `Toolchain sanity` 输出与第 2 节（U-Boot 工具链）。

## 5. 其他

- HDMI 控制台：内核 fbcon 正常，登录终端靠 `rootfs/overlay/etc/inittab` 的 `tty1::respawn:/sbin/getty 38400 tty1`（`console=tty0` 在 bootargs 中）。
- root 分区设备号：GPT 分区为 p1=uboot / p2=boot / p3=rootfs（真机 `part list mmc 0` 已确认）。`sysboot mmc 0:2` 从 p2 读 extlinux，内核 `root=/dev/mmcblk0p3`；设备可能枚举为 `mmcblk2`，`initramfs/init` 会按 p3→p2→p1 顺序探测 `mmcblk0/1/2`，不依赖固定编号。
- 第 7 次刷机失败（真机验证）：`sysboot mmc 0:1 ...` 报 `Failed to mount ext2 filesystem`——p1 是 uboot 的 raw FIT 镜像，不是 ext4。修正为 `mmc 0:2`（boot），并同步 `root=`、DTS bootargs、initramfs 探测列表、文档分区图。此前 `Failed to load DTB, ret=-19` / `Failed to get kernel dtb, ret=-22` 是 U-Boot 找不到 kernel-dtb 分区的无害告警，sysboot 从 extlinux.conf 的 `FDT /rk3528-cd1000-linux.dtb` 自行加载。
- `rootfs/overlay/etc/fstab` 不再挂载独立 `/data` 分区（单系统无此分区）。
- `aic8800_*`（WiFi）模块在 6.12.69 模块树中可能不存在，`/etc/modules` 里保留为注释，避免启动报错。

## 6. tools/ 私有二进制与分发授权

`tools/afptool`、`tools/rkImageMaker` 来自 Rockchip SocToolKit v2.54，是 x86-64 静态链接的私有二进制（各约 1.9 MB），与双系统固件 `build_firmware.sh` 使用的原件一致。**CI 通过 `70-pack.sh` 直接调用它们封 `update.img`**。

若本仓库计划公开到 GitHub，请先确认这两个工具的分发授权；否则把 `tools/afptool`、`tools/rkImageMaker` 加入 `.gitignore`，并把 `70-pack.sh` 改成从私有位置读取（或设置 `USE_PREBUILT_UBOOT` 之类的开关跳过封包步骤）。
