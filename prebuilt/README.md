# 可选的预编译 bootloader（默认不使用）

正常情况下 `scripts/20-uboot.sh` 从 `src/u-boot` 源码编译 `uboot.img`，并由 vendor Makefile 借助 `src/rkbin` 生成 `MiniLoaderAll.bin`。

如果 GitHub runner 上的 U-Boot 编译因工具链版本受阻（见 `KNOWN-ISSUES.md` 第 2 节），可以把远端已验证的两个文件放到本目录：

```
prebuilt/MiniLoaderAll.bin   (rk3528_loader_v1.13.107.bin, 547264 bytes)
prebuilt/uboot.img           (4194304 bytes)
```

然后设置 `USE_PREBUILT_UBOOT=1` 运行构建脚本，跳过 U-Boot 编译步骤。

这两个文件是 Rockchip 闭源 blob 与编译产物，**默认不提交**（`.gitignore` 已忽略 `prebuilt/*.bin` / `*.img`）。仅在需要应急时手动放入，不要 push 到公开仓库。
