# 可选的预编译 bootloader（默认不使用）

正常情况下 `scripts/20-uboot.sh` 从 `src/u-boot` 源码编译 `uboot.img`，并由 vendor Makefile 借助 `src/rkbin` 生成 `MiniLoaderAll.bin`。

如果 GitHub runner 上的 U-Boot 编译因工具链版本受阻（见 `KNOWN-ISSUES.md` 第 2 节），可以把远端已验证的两个文件放到本目录：

```
prebuilt/MiniLoaderAll.bin   (rk3528_loader_v1.13.107.bin, 547264 bytes)
prebuilt/uboot.img           (4194304 bytes)
prebuilt/mkimage             (用同一 U-Boot 树 tools/mkimage 编译出的宿主工具)
```

然后设置 `USE_PREBUILT_UBOOT=1` 运行构建脚本，跳过 U-Boot 编译步骤。

⚠️ `prebuilt/mkimage` 不能省：`40-rootfs.sh` 需要它把 `boot.cmd` 打包成设备 U-Boot 2017.09 能识别的 `boot.scr`（宿主 mkimage 2025.01 产出的格式会让 `source` 执行乱码，见 KNOWN-ISSUES.md）。运行前把它拷到 `out/mkimage`，或设置 `BOOT_MKIMAGE` 指向它。

这两个文件是 Rockchip 闭源 blob 与编译产物，**默认不提交**（`.gitignore` 已忽略 `prebuilt/*.bin` / `*.img`）。仅在需要应急时手动放入，不要 push 到公开仓库。
