# CD1000 boot logos

`logo.bmp` and `logo_kernel.bmp` are the Rockchip U-Boot / kernel splash
images.  The device node in `rk3528-cd1000-linux.dts` references them:

```dts
route_hdmi: route-hdmi {
    logo,uboot  = "logo.bmp";
    logo,kernel = "logo_kernel.bmp";
    logo,mode   = "center";
};
```

## Format (must match)

| property | value | why |
|---|---|---|
| resolution | **1920 x 1080** | CD1000 HDMI output; Rockchip wants logo == panel res |
| bit depth | **8-bit indexed (256 colour)** | matches factory logo.bmp; U-Boot decodes to RGBA8888 |
| container | Windows 3.x BMP, BI_RGB, bottom-up | what the RK BMP decoder accepts |
| size | 2,074,678 bytes each | well under U-Boot's `MAX_IMAGE_BYTES` (8 MiB) |

The factory boot.img carries two such BMPs at offsets `0x18BDE00` /
`0x1AB8600` (confirmed with `binwalk`).  Both files are byte-identical in
size to the factory ones; only the artwork differs (Alpine theme here).

## Regenerate

```bash
/opt/homebrew/bin/python3 board/logo/generate_logo.py
```

Needs Pillow (`/opt/homebrew/bin/python3 -m pip install pillow`).  The script
writes three files:

- `logo.bmp` — U-Boot-stage splash
- `logo_kernel.bmp` — kernel-stage splash (same artwork)
- `logo.img` — Rockchip `logo` partition image:
  `logo.bmp` + zero-pad to 512-byte boundary + `logo_kernel.bmp`

## How the splash is shown on this build (boot.scr)

`rockchip_show_logo()` -> `load_bmp_logo()` -> `rockchip_read_resource_file(name)`
looks the BMP up **by name** in a resource table that only exists in an
Android bootimg or a dedicated `logo` GPT partition.  Neither is present in
this standalone build (boot is plain ext4 + sysboot), so that path is unused.

Instead this build uses the **address form** of the command, which bypasses
the resource table entirely:

```
rockchip_show_bmp logo.bmp <addr>
```

`load_bmp_logo(logo, name, addr)` with a nonzero `addr` `memcpy()`s the BMP
from that RAM address directly (see `drivers/video/drm/rockchip_display.c`).
So the boot flow is (`boot/boot.cmd`, packed into `boot.scr`):

```sh
ext4load mmc 0:2 0x0c000000 /logo.bmp        # p2 = boot, into free RAM
rockchip_show_bmp logo.bmp 0x0c000000        # address parsed as HEX
sysboot mmc 0:2 any 0x8000000 /extlinux/extlinux.conf
```

- Boot partition is **p2** (`mmc 0:2`), confirmed on device; p1 is the raw
  U-Boot FIT image.  Device numbering is decimal here, the *address* argument
  to `rockchip_show_bmp` is hex.
- `0x0c000000` (192 MiB) is above every load address (max `0x0a200000`) and
  stays in range even on 512 MiB RAM; `load_bmp_logo` memcpy()s 8 MiB from it.
- The splash is shown **before** `sysboot` loads the kernel, so there is no
  memory overlap.
- `bootcmd` (in `patches/uboot/0002-single-system-bootenv.patch`) loads and
  `source`s `/boot.scr` and falls back to a plain `sysboot` if it is absent —
  so a missing/corrupt script still boots, just without a logo.

`scripts/40-rootfs.sh` builds `boot.scr` with
`mkimage -A arm64 -O linux -T script -C none -d boot/boot.cmd` and installs
`logo.bmp` into the ext4 boot partition.  Only `logo.bmp` is needed;
`logo_kernel.bmp` is kept for the SDK/resource-img path below.  `BOOT_SIZE`
was raised to 128M to leave headroom for the splash.

**The mkimage version matters.** Use `out/mkimage` — the one built from the
pinned U-Boot tree and saved by `20-uboot.sh` (cached alongside `uboot.img`) —
**never** the host's `u-boot-tools`. Device U-Boot 2017.09 locates the script
body via a u32 size table terminated by `0xffffffff`; mkimage 2025.01 writes
`0x00000000` instead. With a mismatched image `source` scans past the table
into RAM and executes garbage (`Unknown command '<junk>'` + a flood of `=>`),
which is exactly the failure seen on the first flashing. A correct payload
starts `0000 04bf ffff ffff ...` at offset 0x40. See KNOWN-ISSUES.md.

`CONFIG_CMD_EXT4=y`, `CONFIG_CMD_SOURCE=y`, `CONFIG_DRM_ROCKCHIP=y` and hush
scripting (`if/then/fi`, already used by the vendor env) are all enabled in
the pinned U-Boot, so no extra Kconfig changes are needed.

## Alternative: `logo` GPT partition (not used)

With `CONFIG_ANDROID_BOOT_IMAGE=y`, `resource_setup_logo_bmp()` can register
both BMPs from a GPT partition named `logo` laid out as the `logo.img` above.
That requires changing `scripts/mkgpt.py` / `60-package.sh` partitioning, so
it is offered as an option only, not wired in.

## `10-patches.sh`

For reference / compatibility with the stock SDK flow, the build copies the
two BMPs into the kernel source root (`<kernel>/logo.bmp` and
`logo_kernel.bmp`), which is where `scripts/mkimg` / `resource_tool` look for
them.  This is harmless for the standalone build and makes the files
available if the resource-img path is ever enabled.
