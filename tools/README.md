# Rockchip 固件封包工具（本地封包用）

| 文件 | 来源 | 架构 | SHA256 |
|---|---|---|---|
| `afptool` | SocToolKit_v2.54_20251104_linux | x86-64 ELF，**静态链接** | `81d0efc51923c53d2a2b13e704703b444fa547b4a2ea461fcafddb5deb63131e` |
| `rkImageMaker` | SocToolKit_v2.54_20251104_linux | x86-64 ELF，**静态链接** | `9bc15acaf2f357b74bdfdfe063c2df02dba8364e36d1b367b729bdce5d3d7d58` |

取自远端构建机 `/data/rockchip/cd1000_firmware/tools/SocToolKit_v2.54_20251104_linux/bin/`，与双系统固件 `build_firmware.sh` 实际使用的二进制完全一致。校验和见 `SHA256SUMS`。

## 定位

**CI 不调用这两个工具。** GitHub Actions 只产出分包（`out/package/Image/*`）和 `package-file`；最终 `update.img` 由你在刷机前用本目录的工具本地封包。这样 CI 不依赖任何私有工具、也不需要 `gptfdisk`。

两个二进制静态链接、无动态库依赖，在任意 x86-64 Linux（含 GitHub ubuntu-24.04 runner）上可直接 `chmod +x` 后运行，不需要 `libssl1.1` 之类的旧库。

## 封包命令

在仓库根目录执行（`out/package/` 是 CI 产物解压后的目录）：

```bash
cd out/package
../../tools/afptool -pack ./ update.raw.img
../../tools/rkImageMaker -RK3528 Image/MiniLoaderAll.bin \
    update.raw.img update.img -os_type:androidos
```

然后刷机：

```bash
upgrade_tool UF update.img        # 设备需先进入 maskrom
```

`parameter.txt` 由 `scripts/60-package.sh` 按 `BOOT_SIZE` / `ROOTFS_SIZE` 动态生成，`mtdparts` 的 uboot/boot/rootfs 三段与分包实际尺寸一一对应，封包前**不需要**手工改分区大小。

## 授权提示

这是 Rockchip 官方 SocToolKit 附带的私有二进制，非开源组件。提交到公开 GitHub 仓库前请自行确认分发授权；若仓库需保持纯净，可把 `tools/afptool`、`tools/rkImageMaker` 加入 `.gitignore`，改为本地单独存放（封包命令不变）。
