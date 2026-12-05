# CD1000 独立 Alpine 固件（无 Android 支持）

为 RK3528 / CD1000 构建**单系统** Alpine Linux 可刷镜像的可复现源码仓库。与之前 `alpine + android` 双系统固件彻底解耦：不再有 Android 分区、不再有 `alpine_flag` 切换分区、不再依赖设备上的任何内容。

## 与双系统固件的区别

| 项目 | 旧双系统固件 | 本仓库 |
|---|---|---|
| 分区 | 22 个（含 system/vendor/oem/userdata/…） | 2 个：`boot`(ext4) + `rootfs`(ext4) |
| 启动触发 | p19 `alpine_flag` 里放 `/f` → sysboot p20 `aboot` | U-Boot 直接 `sysboot mmc 0:1 ... /extlinux/extlinux.conf` |
| U-Boot env | `bootcmd_dhcp` → `boot_android mmc 0` 兜底 | 无 `boot_android`、无 flag 判断 |
| 根文件系统 | 含 `switch-to-*-linux`、`lib/modules/4.19.232`、独立 `/data` 分区 | 只含 Alpine 3.24 + 6.12.69 模块 |
| 打包 | `afptool` + `rkImageMaker`（ Rockchip 私有工具，需本地） | 开源 `sgdisk` + `dd` 组装 GPT 整盘镜像，CI 可独立完成 |

## 分区与启动链

```
LBA 64        MiniLoaderAll.bin  (TPL+SPL，来自 rkbin)
LBA 16384     uboot.img          (U-Boot proper，FIT with trust)
LBA 32768     GPT p1  boot      256M  ext4  /Image /rk3528-cd1000-linux.dtb
                                      /initramfs /extlinux/extlinux.conf
GPT p2        rootfs            1.5G  ext4  Alpine 3.24 (默认，可覆盖)
```

`boot` 与 `rootfs` 的起始扇区与 `configs/parameter-single.txt` 一致；U-Boot 的 `bootcmd` 用 sysboot 从 p1 读 extlinux 配置，initramfs 挂载 p2 后 `switch_root`。

## 目录

```
sources/manifest.env        固定上游 commit / 版本 / 分区尺寸
sources/link-sources.sh     本地构建机软链到已有源码树（src/ 是 link）
                            构建副本在 out/work/src/，补丁只打在副本上，不污染原树
patches/kernel|uboot/       5 个补丁（详见各文件头注释）
board/                      CD1000 板级 DTS
configs/                    kernel .config、U-Boot defconfig、parameter 参考
initramfs/init              initramfs /init（从 cmdline 取 root= 并带 fallback 探测）
boot/extlinux.conf          sysboot 配置
rootfs/overlay/             叠加到 Alpine base 的配置（inittab/tty1/ttyS0/sshd/网络…）
scripts/                    构建流水线（00→50，由 build.sh 编排）
.github/workflows/build.yml GitHub Actions 全流程构建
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
| `cd1000-alpine-<sha>.img` | GPT 整盘镜像，直接写入 eMMC/SD |
| `boot.img` / `rootfs.img` | 单独分区镜像 |
| `Image` / `rk3528-cd1000-linux.dtb` / `initramfs` | 内核与启动文件 |
| `MiniLoaderAll.bin` / `uboot.img` | bootloader |
| `SHA256SUMS` / `flash.txt` | 校验与刷机说明 |

## GitHub Actions

`push main` / `v*` tag / `workflow_dispatch` 触发。Ubuntu runner 上：

1. 安装交叉工具链、dtc、e2fsprogs、gptfdisk、qemu-user-static、zstd 等；
2. `docker/setup-qemu-action` 注册 arm64 binfmt；
3. `./scripts/build.sh --ci` 完成源码拉取、打补丁、编译 U-Boot/内核/DTB/模块、构建 Alpine rootfs 与 initramfs、生成分区镜像、组装 GPT 整盘镜像；
4. 稀疏镜像压缩为 `cd1000-alpine.tar.zst` 上传为 Artifact。

**CI 不依赖** Rockchip 私有 `afptool`/`rkImageMaker`、不依赖设备、不依赖本地私有镜像，全部输入都是公开仓库 + 本仓库文件。

## 刷机

```bash
# 方式 A：整盘镜像（推荐，rkdeveloptool 开源）
rkdeveloptool db out/MiniLoaderAll.bin
rkdeveloptool wl 0 out/cd1000-alpine-<sha>.img
rkdeveloptool rd

# 方式 B：SD 卡 / eMMC 直接写
sudo dd if=out/cd1000-alpine-<sha>.img of=/dev/sdX bs=4M status=progress conv=fsync
```

连接：串口 `1500000 8N1`（ttyS0），HDMI 有 tty1 登录终端，网络 `eth0` DHCP，SSH `root / alpine`。

## 状态与限制

见 [KNOWN-ISSUES.md](KNOWN-ISSUES.md)。特别注意：**GitHub Actions 流程尚未在真实 runner 上实跑**，本地只做了补丁可应用性、脚本语法与关键步骤的等价验证；首次推送后请以 workflow 运行结果为准。
