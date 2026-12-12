/*
 * cd1000-wdt-feed - hardware watchdog feeder with pretimeout panic.
 *
 * Why not busybox `watchdog`: the DesignWare watchdog on RK3528 supports a
 * two-stage mode. A first-stage expiry raises an IRQ (pretimeout) and a
 * second-stage expiry resets the SoC. We set a non-zero pretimeout so the
 * first stage fires the kernel's panic governor, which dumps a FULL
 * dmesg-ramoops into pstore before the reset. This is the NMI-independent
 * replacement for the hardlockup detector (permanently disabled here:
 * "NMI not fully supported").
 *
 * This SoC cannot be trusted to reach the hardlockup path, but the watchdog
 * IRQ is edge-triggered on GIC SPI 60 and works independently of perf/NMI.
 *
 * Usage: cd1000-wdt-feed [device] [timeout_s] [ping_s] [pretimeout_s]
 *   device       default /dev/watchdog
 *   timeout_s    hardware reset deadline (default 60)
 *   ping_s       keepalive interval (default 10)
 *   pretimeout_s first-stage IRQ / panic deadline (default 30)
 *
 * Statically linked so it runs on the musl-based Alpine rootfs.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <linux/watchdog.h>

static volatile sig_atomic_t run = 1;

static void on_signal(int sig)
{
    (void)sig;
    run = 0;
}

int main(int argc, char **argv)
{
    const char *dev = argc > 1 ? argv[1] : "/dev/watchdog";
    int timeout = argc > 2 ? atoi(argv[2]) : 60;
    int ping = argc > 3 ? atoi(argv[3]) : 10;
    int pretimeout = argc > 4 ? atoi(argv[4]) : 30;
    int fd, rc;

    if (ping < 1 || timeout < 2 || pretimeout < 1 || pretimeout >= timeout) {
        fprintf(stderr, "bad args: timeout=%d ping=%d pretimeout=%d\n",
                timeout, ping, pretimeout);
        return 2;
    }

    fd = open(dev, O_WRONLY);
    if (fd < 0) {
        fprintf(stderr, "open %s: %s\n", dev, strerror(errno));
        return 1;
    }

    /* Set pretimeout first (switches dw_wdt into two-stage IRQ mode), then
     * set timeout. dw_wdt recomputes pretimeout = timeout/2 in IRQ mode. */
    rc = ioctl(fd, WDIOC_SETPRETIMEOUT, &pretimeout);
    if (rc < 0)
        fprintf(stderr, "WDIOC_SETPRETIMEOUT: %s (continuing)\n", strerror(errno));
    rc = ioctl(fd, WDIOC_SETTIMEOUT, &timeout);
    if (rc < 0)
        fprintf(stderr, "WDIOC_SETTIMEOUT: %s (continuing)\n", strerror(errno));

    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);

    /* In IRQ mode dw_wdt ignores the exact pretimeout value and uses TOP/2,
     * so the effective panic deadline is about timeout/2. Keep the actual
     * ping well below that so normal operation never reaches stage 1. */
    while (run) {
        int dummy = 0;
        if (ioctl(fd, WDIOC_KEEPALIVE, &dummy) < 0) {
            fprintf(stderr, "WDIOC_KEEPALIVE: %s\n", strerror(errno));
            break;
        }
        sleep(ping);
    }

    /* NO_WAYOUT is set: closing without magic would keep the device armed
     * and reset the board, which is the intended fail-safe on exit. */
    close(fd);
    return 0;
}
