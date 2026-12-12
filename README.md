# CD1000 独立 Alpine 固件（无 Android 支持）

为 RK3528 / CD1000 构建**单系统** Alpine Linux 可刷镜像的可复现源码仓库。与之前 `alpine + android` 双系统固件彻底解耦：不再有 Android 分区、不再有 `alpine_flag` 切换分区、不再依赖设备上的任何内容。

## 与双系统固件的区别

| 项目 | 旧双系统固件 | 本仓库 |
|---|---|---|
| 分区 | 22 个（含 system/vendor/oem/userdata/…） | 5 个：`uboot` + `boot`(ext4) + `rootfs`(squashfs 只读 Alpine base) + `vendor`(squashfs 只读板级内容) + `userdata`(ext4，overlayfs 可写层) |
| 启动触发 | p19 `alpine_flag` 里放 `/f` → sysboot p20 `aboot` | U-Boot 直接 `sysboot mmc 0:2 ... /extlinux/extlinux.conf` |
| U-Boot env | `bootcmd_dhcp` → `boot_android mmc 0` 兜底 | 无 `boot_android`、无 flag 判断 |
| 根文件系统 | 含 `switch-to-*-linux`、`lib/modules/4.19.232`、独立 `/data` 分区 | Alpine 3.25 (latest-stable) 只读 squashfs + 独立 `vendor` squashfs 放 6.12.69 模块/固件/板级配置，两层作为 overlayfs lowerdir；`apk add` 与配置写入 userdata 分区，断电不丢 |
| 打包 | `afptool` + `rkImageMaker`（构建机上本地封包） | CI **直接封好 `update.img`**（`tools/` 里的同一套工具在 runner 上运行），下载即刷 |

## 分区与启动链

```
LBA 64        MiniLoaderAll.bin  (TPL+SPL，来自 rkbin)
LBA 16384     GPT p1  uboot     4M    FIT   uboot.img
LBA 32768     GPT p2  boot      128M  ext4  /Image /rk3528-cd1000-linux.dtb
                                      /initramfs /extlinux/extlinux.conf /boot.scr /logo.bmp
LBA 0x48000   GPT p3  rootfs    256M  squashfs 只读（Alpine 官方 minirootfs 原样，零改动）
LBA 0xc8000   GPT p4  vendor    256M  squashfs 只读（全部板级定制内容）
LBA 0x148000  GPT p5  userdata  grow   ext4（首次启动格式化，不封镜像）
```

起始扇区由 `scripts/60-package.sh` 按 `BOOT_SIZE` / `ROOTFS_SIZE` / `VENDOR_SIZE` 动态生成（参考模板 `configs/parameter-single.txt`）；GPT 分区号为 p1=uboot / p2=boot / p3=rootfs / p4=vendor / p5=userdata。U-Boot 的 `bootcmd` 用 `sysboot mmc 0:2` 从 p2 读 extlinux 配置，内核 `root=/dev/mmcblk0p3`（ro，squashfs），initramfs 挂 p3 到 `/lower`、p4 到 `/vendor`，以 `lowerdir=/vendor:/lower` 组成 overlay，把 p5 格式化并作为 upperdir/workdir 挂到 `/`，然后 `switch_root`。

**`vendor` 里放什么**：构建期加进系统的全部内容——`rootfs/overlay/` 配置（含 `cd1000-watchdog`/`cd1000-wireless`/`cd1000-firstboot` 等 OpenRC 服务）、`apk-world.txt`、离线 apk 仓库 `/var/cache/apk`、6.12.69 内核模块、AIC8800 固件、root 密码，以及 **OpenRC 引导**（官方 minirootfs 的 inittab 会调用 `/sbin/openrc`，但镜像本身不带 OpenRC，所以从 vendor 层补齐 `/sbin/openrc` + `/etc/init.d/` + `/etc/rc.conf`）。它作为优先级更高的 lowerdir，同名文件覆盖 Alpine base，同名目录（如 `/etc/init.d`）跨层合并，所以运行期路径完全不用改。p3 是原汁原味的 Alpine 官方镜像；想改板级配置只需重刷 p4，想升级 Alpine 基础只需重刷 p3。

**`apk add` 装的软件和配置放哪**：整个 `/` 都是 overlay，写入 `/usr`、`/etc`、`/lib/apk/db` 的任何文件都会 copy-up 到 p5。重启后仍在；只重刷 p3/p4 而保留 p5，已装软件和配置也还在。`update.img` 不含 userdata 镜像，所以逻辑大小只有约百 MB。

## 目录

```
sources/manifest.env        固定上游 commit / 版本 / 分区尺寸
sources/link-sources.sh     本地构建机软链到已有源码树（src/ 是 link）
                            构建副本在 out/work/src/，补丁只打在副本上，不污染原树
patches/kernel|uboot/       5 个补丁（详见各文件头注释）
board/                      CD1000 板级 DTS；board/logo/ 开机 logo（BMP + 生成脚本 + 说明）
configs/                    kernel .config、U-Boot defconfig、parameter/package-file 模板
initramfs/init              initramfs /init（root= fallback 探测 + vendor/p5 挂载 + overlay 组合）
boot/extlinux.conf          sysboot 配置
boot/boot.cmd               U-Boot 开机脚本源码（显示 logo 后 sysboot；构建时打包成 boot.scr）
rootfs/overlay/             板级配置（inittab/tty1/ttyS0/sshd/网络…）+ OpenRC 服务
                            （cd1000-watchdog 硬件喂狗、cd1000-wireless、cd1000-firstboot），进 vendor 分区
scripts/                    构建流水线（05/06 → 00→30→35 → 40 → 42 → 45 → 60 → 70，由 build.sh 编排）
                            40-rootfs.sh 只解包官方 minirootfs → rootfs.img（p3，零改动）
                            42-boot.sh 产 initramfs + boot.img（启动载荷，p2）
                            45-vendor.sh 独立产 vendor.img（OpenRC 引导 + 板级内容，p4）
                            05-fetch-rootfs.sh 前置下载并校验 minirootfs（幂等，CI 单独一步 fail-fast）
                            selfcheck.sh 是 CI 预检（bash -n + nounset 反模式 + 可执行位）
scripts/50-assemble.sh      可选：离线生成 GPT 整盘镜像（不在默认流水线）
scripts/mkgpt.py            纯标准库 GPT 读写器（供 50-assemble.sh 用，零系统依赖）
scripts/70-pack.sh          afptool + rkImageMaker 在 CI 上直接封出 update.img
tools/                      afptool + rkImageMaker（x86-64 静态二进制，70-pack.sh 调用）
.github/workflows/build.yml GitHub Actions 全流程构建（产出可刷 update.img + 分包）
```

## 本地构建（远端工作机）

构建一律在远端 Linux 主机执行（见项目 `AGENTS.md`），本地只下发命令：

```bash
cd <repo>
./scripts/build.sh --local     # 使用 sources/link-sources.sh 软链的源码树
# 或
./scripts/build.sh --ci        # 按 manifest.env 浅克隆，等价于 GitHub Actions
```

产物在 `out/`：

| 文件 | 说明 |
|---|---|
| `update.img` | **可刷镜像**（70-pack.sh 封好，下载直接用） |
| `package/Image/` | `MiniLoaderAll.bin`、`uboot.img`、`boot.img`、`rootfs.img`、`vendor.img`、`parameter.txt`（分包，供检查/重封） |
| `package/package-file` | afptool 用的清单（纯 `name<TAB>path`，路径相对 `package/`） |
| `PACK.md` | 刷机命令 + 手动重封方法 + 分区布局 |
| `Image` / `rk3528-cd1000-linux.dtb` / `initramfs` | 内核与启动文件（另存一份便于取用） |
| `MiniLoaderAll.bin` / `uboot.img` | bootloader（另存一份） |
| `SHA256SUMS` / `flash.txt` | 校验与刷机说明（含 `update.img`） |

CI 不产出 GPT 整盘镜像；`update.img` 由 `70-pack.sh` 在 runner 上直接封好，无需再本地封包。

## GitHub Actions

**只支持手动触发**（`workflow_dispatch`，不再 push/tag 自动构建）。在 Actions 页点 “Run workflow”，可选参数：

| 参数 | 默认 | 说明 |
|---|---|---|
| `build_kernel` | 勾选 | 取消勾选则复用缓存的 `Image` / DTB / `kernel-release.txt` / `lib/modules`，跳过内核编译 |
| `build_uboot` | 勾选 | 取消勾选则复用缓存的 `MiniLoaderAll.bin` / `uboot.img`，跳过 U-Boot 编译 |
| `rootfs_size` | `256M` | p3 rootfs 分区大小（squashfs 镜像本身按内容大小，不占满分区） |
| `vendor_size` | `256M` | p4 vendor 分区大小（同上，板级内容 squashfs 按内容大小） |

- 缓存按“影响该产物的源码 hash”做 key（`actions/cache`）：`manifest.env`、对应补丁目录、板级 DTS/config、构建脚本任一变化都会使缓存失效并强制重编译；源码未变时可放心复用。
- 取消勾选只是**优先复用缓存**：若对应缓存不存在（例如前几次运行都在 Build 阶段失败、还没来得及存缓存），构建会自动回退到完整编译，不会直接报错，也不会产出缺件镜像。首次成功构建后缓存才会建立，之后取消勾选才真正加速。
- 两个都取消勾选时，源码拉取和打补丁步骤也会跳过，只做 rootfs + 打包。

Ubuntu runner 上：

1. 安装交叉工具链、dtc、e2fsprogs、squashfs-tools、qemu-user-static、zstd 等（**不需要 `gptfdisk`**）；
2. `40-rootfs.sh` 只把官方 minirootfs tarball 解压后原样打成 `rootfs.img`（p3 零改动）；`45-vendor.sh` 从 `alpine-uboot-3.25.0-aarch64.tar.gz` 的 `apks/` 生成本地仓库并放进 vendor 的 `/var/cache/apk`，同时把 OpenRC 引导（`/sbin/openrc` + `/etc/init.d/` + `/etc/rc.conf`）解包进 vendor 层（minirootfs 自带 inittab 会调用 `/sbin/openrc`，但镜像本身不带 OpenRC）；其余包由首启服务 `cd1000-firstboot` 在 p5 overlay 上安装；`42-boot.sh` 直接解包本地 apk 取得 busybox/mke2fs 及依赖构建 initramfs，**不调用 `docker run`**；
3. `05-fetch-rootfs.sh` / `06-fetch-apks.sh` 作为**独立早期步骤**下载并校验 minirootfs 与 alpine-uboot apk 源（后者只保留 `apks/aarch64`，约 14 MB，并进 CI 缓存）——URL 404 / 校验失败立即报错，不用等内核编译；下载的 tarball 留在 `out/work/` 供后续复用；
4. `./scripts/build.sh --ci`：按勾选结果复用/编译 U-Boot 与内核；`30-kernel.sh` / `35-aic8800.sh` 把模块与固件直接装进 `$WORK_DIR/vendor`，`40-rootfs.sh` 打 `rootfs.img`（纯 Alpine 原始镜像），`42-boot.sh` 打 initramfs + `boot.img`，`45-vendor.sh` 打 `vendor.img`（OpenRC 引导 + 板级内容）；`60-package.sh` 收拢成 `out/package/` 分包 + `package-file` + 动态生成的 `parameter.txt`（含 vendor 分区的 mtdparts）；`70-pack.sh` 调用 `tools/` 里的 `afptool` + `rkImageMaker` **直接封出 `out/update.img`**；
5. 上传两个 Artifact：`cd1000-alpine-<sha>-update-img`（可刷 `update.img`，单独下载）和 `cd1000-alpine-<sha>`（稀疏分包压缩的 `cd1000-alpine.tar.zst` + 说明文件）。

CI 不依赖设备、不依赖任何私有镜像或私有打包服务；全部构建输入都是公开仓库 + 本仓库文件。`tools/` 的两个静态二进制随仓库分发，由 `70-pack.sh` 在 x86-64 runner 上直接调用。

## 硬件 watchdog

DTS 里 `&wdt { status = "okay"; }` 启用了 DesignWare watchdog（`watchdog@ffac0000`），内核配置 `CONFIG_WATCHDOG/CORE/DW_WATCHDOG/HANDLE_BOOT_ENABLED/NOWAYOUT=y`。`NOWAYOUT` 表示一旦打开 `/dev/watchdog` 就无法靠 close 停狗，只有硬件复位能停——防止喂狗进程意外退出时把狗一起关掉。`CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y` 负责在内核接管到服务启动之间兜住 bootloader 遗留的狗。

**用户态喂狗 + pretimeout panic**：vendor 层的 OpenRC 服务 `cd1000-watchdog`（`default` runlevel）用自编译的 `cd1000-wdt-feed`（`tools/cd1000-wdt-feed.c`，`45-vendor.sh` 里 `$CROSS_COMPILE gcc -static` 编进 `/usr/local/sbin/`；静态链接以适配 musl）开 `/dev/watchdog`，通过 `WDIOC_SETPRETIMEOUT` 启用 dw_wdt 的两段式 IRQ 模式，每 10 秒喂一次。喂狗停后时序：**① ~30s 第一段超时触发 pretimeout IRQ（GIC SPI 60，边沿触发，独立于 NMI/perf）→ `CONFIG_WATCHDOG_PRETIMEOUT_GOV_PANIC` 默认 governor → `panic()` → `kmsg_dump()` 写完整 `dmesg-ramoops` 进 pstore → `panic=10` 自动重启；② ~60s 第二段硬件复位兜底**（panic 路径自身卡死时）。

**为什么不用 hardlockup**：真机证实 `watchdog: NMI not fully supported` + `Hard watchdog permanently disabled`，且本内核 `kernel/watchdog_hld.c` 只有 perf-NMI 实现、**根本没有 buddy 代码**（`CONFIG_HARDLOCKUP_DETECTOR_PREFER_BUDDY` 是空选项），所以 `hardlockup_panic=1` 永远不会触发——第 4 次冻结后 pstore 只有 `console-ramoops-0`、无 `dmesg-ramoops` 即为证。pretimeout watchdog 是本 SoC 上唯一不依赖 NMI 的自动 panic 抓现场手段。

服务脚本在 `rootfs/overlay/etc/init.d/`，随 overlay 一起进 vendor.img，p3 保持原样。真机验证：`rc-service cd1000-watchdog status`、`cat /sys/class/watchdog/watchdog0/state` 应为 `active`，`options` 含 `0x200`（WDIOF_PRETIMEOUT）、`pretimeout` 非 0、`pretimeout_governor` = `panic`；`timeout` 应为 60。详见 KNOWN-ISSUES 4j。

注意本 SoC 的 dw_wdt `options=0x8380`，`pretimeout` 只读且为 0，**不支持 pretimeout-panic**，所以不能用"狗超时前先 panic"的方案，只能靠加长超时给内核检测留时间。

## 电源键长按强制重启

DTS 里 `gpio-keys` 的 POWER 键（`gpio4 RK_PB2`，active-low，`KEY_POWER`）原本没有任何消费者——精简 Alpine 没有 acpid/logind/powerd，所以按键本来是无效的（安卓下能用是 framework 层在监听 `KEY_POWER`）。vendor 层新增 `cd1000-powerd`（`default` runlevel）用 busybox 工具直接读 `/dev/input/event*`（`CONFIG_INPUT_EVDEV=y` + `CONFIG_KEYBOARD_GPIO=y` 已编译进内核，**不需加包**），检测 `EV_KEY/KEY_POWER` 长按 ≥4 秒后执行 `/sbin/reboot -f`。

这是"内核还活着、用户态卡死"时的手动逃生通道；若整机真凝固（时钟/总线挂死，如 1916s 那几轮连 watchdog 计数都停了），任何用户态守护都跑不起来，此时只能靠硬件 watchdog 复位。真机验证：按住 POWER 键 4 秒应重启，`rc-service cd1000-powerd status` = started。

## 启动速度：无线/蓝牙延迟就绪

inittab 用 `::wait:/sbin/openrc default`，会等 default 里所有服务 `start()` 返回后才起 getty，所以体感启动时间取决于最慢的服务。原先 `cd1000-wireless` 在 `start()` 里最多阻塞 **15 秒**（轮询等 wlan0 10s + 等 hci0 5s），每次开机都吃满。

现在改为**分层就绪**：

- `cd1000-wireless` 只负责 `insmod`（毫秒级）并拉起后台脚本 `cd1000-wifi-ready`，`start()` 立即返回 → getty 不再被 SDIO/serdev 探测延迟挡住。
- `cd1000-wifi-ready`（`/usr/local/sbin/`，vendor 层）在后台依次：等 firstboot 装包完成的 marker → 等 wlan0 出现后 `ifup wlan0` → 等 hci0 出现后按 `dbus → bluetooth → bluealsa` 启动蓝牙栈。所有等待都有界（各 30s 上限），跑完即退出。
- `network/interfaces` 里 wlan0 去掉了 `auto`（改由脚本显式 `ifup`）；蓝牙服务不再注册进 `default` runlevel（改由脚本在 hci0 就绪后拉起，避免 bluetoothd 在设备注册前启动而扫不到 hci0）。
- 之所以用后台轮询而不是 `allow-hotplug`：本系统是无 udev 的精简 Alpine，没有 udev 规则把 net uevent 转成 `ifup`，`allow-hotplug` 不会触发。轮询实现了同样的"设备出现才动作"，且不增加守护进程。

`cd1000-watchdog`、`networking`(eth0)、`sshd` 保留在 default 且不被延迟——远程访问与硬件喂狗要尽早可用。真机验证项见 KNOWN-ISSUES §8 的 4c。

## 周期性冻结：现场抓取与二分定位

设备曾出现每 57s 倍数（113s / 171s）的周期性死机，重启后 `/sys/fs/pstore/` 只有 `console-ramoops-0`、没有 `dmesg-ramoops-*`。根因不是 ramoops 配置：record 区已分配，只是上次重启**没走 kernel panic**（硬件 watchdog 或掉电直接复位），内核没机会调用 `kmsg_dump()`。

三层抓取能力已补进构建（都在 vendor / boot，不动 p3）：

1. **hardlockup → panic**：内核开 `CONFIG_HARDLOCKUP_DETECTOR=y` + `HARDLOCKUP_DETECTOR_PREFER_BUDDY=y` + `BOOTPARAM_HARDLOCKUP_PANIC=y`。本 SoC 打印 `NMI not fully supported`，perf/NMI 模式不可用；buddy 模式靠相邻 CPU 的 hrtimer 计数器互查，不需要 NMI（已确认 4 个 CPU 都 online）。命令行加 `hardlockup_panic=1`，配合 `panic=10` 重启。
2. **手动验证链路**：命令行加 `sysrq_always_enabled=1`（原来 `MAGIC_SYSRQ_DEFAULT_ENABLE=0` 导致 `kernel.sysrq=0`）。冻结可复现时 `echo c > /proc/sysrq-trigger`，重启后应出现带调用栈的 `dmesg-ramoops-0`，用以确认 pstore 链路本身是通的。
3. **黑匣子心跳**：`cd1000-blackbox`（`default` runlevel）每 10s 把 `uptime / CPU 频点+gov / GPU devfreq / 温度 / wlan0 / watchdog timeleft` 写进 `/dev/kmsg`，并追加一行睡眠状态 `pm idle=... sdio_rpm=... sdio_susp_us=... idle_s1/s2=...`（CPU idle driver、SDIO 主机 runtime PM 状态与累计 suspend 时间、cpuidle state1/2 驻留）。`console-ramoops-0` 镜像 printk，所以即使硬件复位也能看到**冻结前最后一行状态**，并带 `diag=` 启动项标记。`sdio_susp_us` 是累计值，两次心跳间若突然大跳就定位到进入 suspend 的时刻。

`extlinux.conf` 另加几个诊断启动项，开机在 `boot:` 提示时输入名字即可：

- `shell`（极简 `initramfs-shell` + `init=/init cd1000.diag=shell`，串口专用）：**把整个用户态从方程式中拿掉**。内核只加载一个最小 cpio（busybox + `/bin/sh` + `/proc`/`/sys`/`/dev`），`/init` 只挂这三个虚拟文件系统就 `exec /bin/sh`——不挂 p3/p4/p5、不做 overlay、不启 OpenRC、没有任何服务/看门狗喂狗进程。内核起来直接掉进 root shell。判定：若 ~1900s 冻结**仍发生**，则与所有用户态服务无关，锁定内核/驱动/硬件层；若**消失**，则问题在某个用户态服务。`42-boot.sh` 构建并与主 initramfs 并存于 boot 分区（不占额外分区）。注意该模式无 watchdog 喂狗，死机后需手动断电（hardlockup panic 仍会触发内核自复位）。
- `nodvfs`（`cpufreq.off=1 cd1000.diag=nodvfs`）：完全关闭 CPU DVFS。若冻结消失，锁定 OPP/DVFS。
- `nosleep`（`nohlt cpuidle.off=1 no_console_suspend=1 consoleblank=0 cd1000.diag=nosleep`）：彻底关闭睡眠/低功耗路径——内核命令行禁止 CPU idle、console suspend 与 VT/fbdev 自动熄屏，`cd1000-nosleep` 服务（`default` runlevel，仅在该 diag 模式下生效）每 20s 把所有 `/sys/**/power/control` 写 `on`、禁用 autosleep，强制 runtime PM 设备与 genpd 电源域保持 active。若该模式下冻结消失，锁定**系统睡眠/电源域门控**方向（SDIO 主机休眠导致时钟/PLL 被 gate 是首要嫌疑）。正常启动项下该服务是 no-op，不影响系统。
- `novop`（专用 DTB `rk3528-cd1000-linux-novop.dtb` + `consoleblank=0 cd1000.diag=novop`，串口专用 console）：从设备树层面把整个显示流水线拿掉——`&vop`/`&vop_mmu`/`&display_subsystem` 全 disabled（HDMI/TVE 继承主 DTS 已 disabled）。针对"3~10 分钟熄屏/DPMS"假设：若 VOP2 在 blank/runtime-suspend 时 gate 掉共用时钟或电源域、随后模块访问寄存器导致 AXI 总线锁死，那么只有把 VOP 整个移除才能排除。判定：若 `novop` 下冻结消失而普通/`nosleep` 项仍冻结 → 锁定显示时钟域；若 `novop` 仍冻结 → 显示流水线彻底排除，转内核 timer/驱动死锁。该 DTB 由 `10-patches.sh` 安装、`make dtbs` 编译、`42-boot.sh` 打进 boot 分区，与主 DTB 并存（不占用额外分区）。

已排除的假设（真机证据，2026-12-13）：**CPUIdle 深度休眠驱动**（`current_driver=none`——但仅排除 cpuidle driver，未排除 runtime PM 设备挂起）、**温控 trip 触发**（thermal_zone0 无任何 trip_point，cooling_device cur=0/8）、**cron 定时服务**（`/etc/periodic/*` 全空）、**CPU DVFS**（运行时锁频 `userspace@1608000` 全程恒定，仍精确死在 ~1907s）、**DHCP**（eth0 改静态 IP、停掉全部 udhcpc 后仍死在 ~1916s）。

内核睡眠配置现状：`CONFIG_SUSPEND/CONFIG_PM_SLEEP/CONFIG_CPU_IDLE/CONFIG_PM_GENERIC_DOMAINS_SLEEP=y`，但 `CONFIG_PM_AUTOSLEEP` 未编译（内核不会主动整机 suspend）。因此"系统睡眠"嫌疑集中在 **runtime PM 设备挂起 + genpd 电源域门控**：这类路径能把某个设备的时钟/PLL 关掉，若误 gate 到 watchdog 的 PCLK 或总线时钟，就表现为本次的瞬间整体凝固。`nosleep` 启动项就是针对这条路径的二分验证。

最新关键证据：崩溃前最后一条心跳 `ctxt/intr` 仍正常递增（+218/+236 每秒），下一秒瞬间全停、`wdt=7`（约 7s 后复位）——是**瞬间整体凝固**而非逐渐卡死。更关键的是有一轮**复位键无效、watchdog 计数也停了、串口完全静默**，说明卡死深到时钟/总线层（连 watchdog 的 PCLK 都没了），普通定时器/进程问题不会如此。四次崩溃点 1906.98 / 1910.55 / 1916.29 / 1915.96s 全部落在 1900~1917s 窄窗口，误差 <17s，指向某个基于 uptime 的确定性定时器到点。第 4 次（2026-12-13 03:31 捕获）还证实：设备跑的是 12/12 旧固件（前述所有诊断改动均未刷入），`bootstatus=0`（手动断电冷启动而非狗复位），且 pstore 只有 `console-ramoops-0`——因为 hardlockup 永远不触发（见 §硬件 watchdog）。现在 pretimeout watchdog 方案让冻结时先 panic 留完整现场，是下一步刷机后定位的关键。

仍存活的嫌疑：**显示流水线熄屏/DPMS**（VOP2 在 blank/runtime-suspend 时关闭共用时钟或电源域，之后模块访问寄存器导致 AXI 总线锁死；HDMI/CVBS 还有独立 PLL DCLK_VP0/DCLK_CVBS/DCLK_4X_CVBS——上次只禁用 HDMI/TVE 但保留了 VOP2，故 `novop` 启动项进一步把 VOP 整个移除）、**SDIO runtime PM**（`ffbf0000.mmc` suspended 223s / active 3.5s，AIC8800 报 `loss_enable/loss_value` 固件错误）、**内核 timer / 驱动死锁**。注：6.12 内核 `blankinterval` 默认为 0（不像老内核默认 600s），VT 不会自动熄屏，且系统无 X11/Wayland，所以"3~10 分钟熄屏"若成立，更可能来自 DRM/fbdev 的 DPMS 或显示驱动自身的 runtime suspend，而非 VT 定时器。

**本轮二分改动**：DTS 末尾禁用 `&hdmi`/`&hdmiphy`/`&hdmi_in_vp0`/`&tve`/`&tve_in_vp1`，并把 `route_hdmi`/`route_tve` 标记 disabled（节点保留，dw-hdmi 的 `get_force_logo_property()` 仍能找到），VOP 保持 okay（framebuffer 控制台不受影响）。下次刷机若冻结消失，即锁定显示 PLL 方向。已用 dtc 编译验证 DTB 中上述节点均为 `disabled`。

## 刷机

```bash
# CI 已封好 update.img，下载 "-update-img" Artifact 后直接在 x86-64 Linux 上刷：
upgrade_tool UF update.img     # 设备先进 maskrom

# 可选：需要用分包重封时（在仓库根目录，out/package 为分包产物）
cd out/package
../../tools/afptool -pack ./ update.raw.img
../../tools/rkImageMaker -RK3528 Image/MiniLoaderAll.bin \
    update.raw.img update.img -os_type:androidos

# 可选：离线生成 GPT 整盘镜像后用 rkdeveloptool 直刷（不在默认 CI 产物里）
# INCLUDE_GPT=1 ./scripts/build.sh --ci
# rkdeveloptool db out/MiniLoaderAll.bin
# rkdeveloptool wl 0 out/cd1000-alpine-<sha>.img
```

连接：串口 `1500000 8N1`（ttyS0），HDMI 有 tty1 登录终端，网络 `eth0` DHCP，SSH `root / alpine`。

## 状态与限制

见 [KNOWN-ISSUES.md](KNOWN-ISSUES.md)。CI 已迭代修复 `gptfdisk` 依赖、`set -u` 自引用、loader 命名、boot 目录权限、脚本可执行位等问题；当前版本在 CI 上直接封 `update.img`，需以最新一次 Actions 结果为准。
