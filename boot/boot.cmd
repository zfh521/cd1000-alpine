# CD1000 standalone Alpine -- U-Boot boot script (source form)
#
# This file is turned into boot.scr by scripts/40-rootfs.sh using
# `mkimage -T script`, then placed in the root of the ext4 boot partition.
# The default bootcmd (patches/uboot/0002-single-system-bootenv.patch) loads
# and `source`s it from mmc 0:2 before falling back to a plain sysboot.
#
# Why a script instead of extlinux.conf: extlinux.conf has no image-display
# directive. U-Boot's `rockchip_show_bmp <name> <addr>` decodes a BMP directly
# from RAM (bypassing the Android resource partition), so we ext4load the
# splash into RAM first, show it, then continue with the normal sysboot path.

# Show the U-Boot splash. The address argument is parsed in HEX and the
# loader memcpy()s up to 8 MiB from it, so pick a high, unused window:
# 0x0c000000 (192 MiB) is above every load address (max 0x0a200000) and
# stays in bounds even on 512 MiB RAM. Logo display happens before sysboot
# loads the kernel, so there is no overlap.
if ext4load mmc 0:2 $logo_addr /logo.bmp; then
    rockchip_show_bmp logo.bmp $logo_addr
fi

# Boot the normal extlinux configuration (kernel / dtb / initramfs).
sysboot mmc 0:2 any 0x8000000 /extlinux/extlinux.conf
