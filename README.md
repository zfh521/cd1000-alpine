# CD1000 独立 Alpine 固件（无 Android 支持）

为 RK3528 / CD1000 构建**单系统** Alpine Linux 可刷镜像的可复现源码仓库。与之前 `alpine + android` 双系统固件彻底解耦：不再有 Android 分区、不再有 `alpine_flag` 切换分区、不再依赖设备上的任何内容。

## 与双系统固件的区别

| 项目 | 旧双系统固件 | 本仓库 |
|---|---|---|
| 分区 | 22 个（含 system/vendor/oem/userdata/…） | 2 个：`boot`(ext4) + `rootfs`(ext4) |
| 启动触发 | p19 `alpine_flag` 里放 `/f` → sysboot p20 `aboot` | U-Boot 直接 `sysboot mmc 0:1 ... /extlinux/extlinux.conf` |
| U-Boot env | `bootcmd_dhcp` → `boot_android mmc 0` 兜底 | 无 `boot_android`、无 flag 判断 |
| 根文件系统 | 含 `switch-to-*-linux`、`lib/modules/4.19.232`、独立 `/data` 分区 | 只含 Alpine 3.24 + 6.12.69 模块 |
| 打包 | `afptool` + `rkImageMaker`（私有工具，构建机上本地封包） | CI **只交付分包 + `package-file`**；刷机前用 `tools/` 里的同一套工具本地封 `update.img` |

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
configs/                    kernel .config、U-Boot defconfig、parameter/package-file 模板
initramfs/init              initramfs /init（从 cmdline 取 root= 并带 fallback 探测）
boot/extlinux.conf          sysboot 配置
rootfs/overlay/             叠加到 Alpine base 的配置（inittab/tty1/ttyS0/sshd/网络…）
scripts/                    构建流水线（00→40 + 60，由 build.sh 编排）
                            selfcheck.sh 是 CI 预检（bash -n + nounset 反模式）
scripts/50-assemble.sh      可选：离线生成 GPT 整盘镜像（不在默认流水线）
scripts/mkgpt.py            纯标准库 GPT 读写器（供 50-assemble.sh 用，零系统依赖）
tools/                      afptool + rkImageMaker（x86-64 静态二进制，本地封包用）
.github/workflows/build.yml GitHub Actions 全流程构建（只产分包）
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
| `package/Image/` | `MiniLoaderAll.bin`、`uboot.img`、`boot.img`、`rootfs.img`、`parameter.txt` |
| `package/package-file` | afptool 用的清单（纯 `name<TAB>path`，路径相对 `package/`） |
| `PACK.md` | 封包命令 + 分区布局说明 |
| `Image` / `rk3528-cd1000-linux.dtb` / `initramfs` | 内核与启动文件（另存一份便于取用） |
| `MiniLoaderAll.bin` / `uboot.img` | bootloader（另存一份） |
| `SHA256SUMS` / `flash.txt` | 校验与刷机说明 |

**CI 不产出 `update.img`**，也不产出 GPT 整盘镜像；封包是刷机前的一个本地步骤。

## GitHub Actions

`push main` / `v*` tag / `workflow_dispatch` 触发。Ubuntu runner 上：

1. 安装交叉工具链、dtc、e2fsprogs、qemu-user-static、zstd 等（**不需要 `gptfdisk`**）；
2. `docker/setup-qemu-action` 注册 arm64 binfmt；
3. `./scripts/build.sh --ci` 完成源码拉取、打补丁、编译 U-Boot/内核/DTB/模块、构建 Alpine rootfs 与 initramfs、生成分区镜像；最后 `60-package.sh` 只把它们收拢成 `out/package/` 分包 + `package-file` + 动态生成的 `parameter.txt`；
4. 稀疏镜像压缩为 `cd1000-alpine.tar.zst` 上传为 Artifact。

**CI 不调用** `tools/` 里的 `afptool`/`rkImageMaker`（它们只供你本地封包），不依赖设备、不依赖任何私有打包工具或私有镜像；全部构建输入都是公开仓库 + 本仓库文件。`tools/` 的两个静态二进制只是随仓库分发，方便你在任意 x86-64 Linux 上封包。

## 刷机

```bash
# 1) 刷机前本地封包（在仓库根目录，out/package 为 CI 产物解压后的目录）
cd out/package
../../tools/afptool -pack ./ update.raw.img
../../tools/rkImageMaker -RK3528 Image/MiniLoaderAll.bin \
    update.raw.img update.img -os_type:androidos

# 2) 刷机（设备先进 maskrom）
upgrade_tool UF out/package/update.img

# 可选：离线生成 GPT 整盘镜像后用 rkdeveloptool 直刷（不在默认 CI 产物里）
# INCLUDE_GPT=1 ./scripts/build.sh --ci
# rkdeveloptool db out/MiniLoaderAll.bin
# rkdeveloptool wl 0 out/cd1000-alpine-<sha>.img
```

连接：串口 `1500000 8N1`（ttyS0），HDMI 有 tty1 登录终端，网络 `eth0` DHCP，SSH `root / alpine`。

## 状态与限制

见 [KNOWN-ISSUES.md](KNOWN-ISSUES.md)。特别注意：**GitHub Actions 全流程尚未跑通**——首次运行在 `apt-get install gptfdisk` 处失败，现已改为「CI 只产分包」，彻底移除该依赖；改动后仍需重跑一次 CI 确认。
