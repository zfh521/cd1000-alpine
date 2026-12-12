# 源码 link 关系

本仓库**不包含**内核、U-Boot、rkbin 的代码副本，只保存「指向它们的 link」以及需要打上去的补丁。三份源码都是公开仓库，commit 固定，保证本地构建与 GitHub 构建等价。

| 目录（link） | 上游仓库 | 固定 commit | 版本 |
|---|---|---|---|
| `src/kernel` | `https://github.com/rockchip-linux/kernel.git` | `470f9dccbdc42e7b8a824d0a5c5640a10e9457d2` | Linux 6.12.69 (Rockchip vendor) |
| `src/u-boot` | `https://github.com/rockchip-linux/u-boot.git` | `1c535d65b8509f388d09e49fb6961f49fda35a1d` | U-Boot 2017.09 (Rockchip vendor) |
| `src/rkbin` | `https://github.com/rockchip-linux/rkbin.git` | `eb1fa0e6fb66cd77a122e94a9e30f24abbde0018` | DDR/SPL/BL31 blob + 打包工具（rk3528 **BL31 v1.21 + BL32 v1.08**） |

> rk3528 BL31 版本由 `RKTRUST/RK3528TRUST.ini` 决定。旧的 pin `74213af1` 指向
> `rk3528_bl31_v1.20.elf` + `bl32 v1.06`（已确认是设备上原厂固件在跑的版本）；
> `eb1fa0e6` 的 TRUST.ini 指向 `bl31 v1.21` + `bl32 v1.08`。两个 blob 均已用
> `git fetch --depth 1 origin <sha>` 验证可完整获取。

仓库根的 `src/` 是**link（软链）**；真正编译、打补丁用的是 `out/work/src/` 下的**构建副本**。这样 `--local` 构建不会污染你已有的、带未提交修改的源码树。两种模式都会让根 `src/` 指向本次构建实际使用的树。

## 三种 link 方式

1. **本地/远端构建机（已有源码树）** — 先建立软链，再由 `00-sources.sh` 复制到构建副本：

   ```bash
   ./sources/link-sources.sh
   # 等价于在仓库根建立：
   # src/kernel  -> $KERNEL_SRC（默认 /data/rockchip/kernel612/vendor-6.12）
   # src/u-boot  -> $UBOOT_SRC（默认 /data/rockchip/cd1000_armbian/work/u-boot）
   # src/rkbin   -> $RKBIN_SRC（默认 /data/rockchip/cd1000_armbian/work/rkbin）
   ./scripts/build.sh --local
   # -> rsync -aL 复制到 out/work/src/{kernel,u-boot,rkbin}，补丁只打在副本上
   ```

   路径可用环境变量覆盖；`src/` 与 `out/` 都被 `.gitignore` 忽略，不会进版本库。

2. **GitHub Actions / 干净机器** — 按 commit 浅克隆到 `out/work/src`，并把根 `src/` 软链指向副本：

   ```bash
   ./scripts/00-sources.sh --ci
   ```

   `git fetch --depth 1 origin <commit>` + `checkout FETCH_HEAD`；若某 commit 在公开仓库不可达，自动退回默认分支并打印告警（不会静默使用错版本）。

3. **Git submodule（可选）** — 若希望把 link 写进 git 元数据，可执行：

   ```bash
   git submodule add -b develop https://github.com/rockchip-linux/kernel.git src/kernel
   git -C src/kernel checkout "$KERNEL_COMMIT"
   ```

   本仓库默认不启用 submodule：内核仓库体积大，浅克隆 + 固定 commit 对 CI 更快、更可控。

## 补丁与板级文件

- `patches/kernel/` → 打到 `src/kernel`
- `patches/uboot/` → 打到 `src/u-boot`
- `board/rk3528-cd1000-linux.dts` → 复制到内核 `arch/arm64/boot/dts/rockchip/`（新增板级文件，配合 `0001-dts-makefile-add-cd1000.patch` 加入构建）
- `configs/kernel-6.12.69.config` → 复制为内核 `.config`
- `configs/rk3528_defconfig` → 复制为 U-Boot defconfig

所有补丁都已在远端用 `git apply --check` 对 **pristine HEAD** 验证通过（2026-12-05）。
