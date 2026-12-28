/* SPDX-License-Identifier: MPL-2.0 */
/* P4 human vibration test: 2s both motors, stop, 2s left (strong) only,
 * 2s right (weak) only. Run against the virtual gamepad evdev node with
 * VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int upload(int fd, int *out_id, uint16_t strong, uint16_t weak, uint16_t length_ms) {
    struct ff_effect fx;
    memset(&fx, 0, sizeof(fx));
    fx.id = -1;
    fx.type = FF_RUMBLE;
    fx.u.rumble.strong_magnitude = strong;
    fx.u.rumble.weak_magnitude = weak;
    fx.replay.length = length_ms;
    if (ioctl(fd, EVIOCSFF, &fx) < 0) {
        fprintf(stderr, "EVIOCSFF(strong=%u weak=%u): %s\n", strong, weak, strerror(errno));
        return -1;
    }
    *out_id = fx.id;
    return 0;
}

static int play(int fd, uint16_t id, int value) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = EV_FF;
    ev.code = id;
    ev.value = value;
    return write(fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev) ? 0 : -1;
}

static int run(int fd, const char *label, uint16_t strong, uint16_t weak, int ms) {
    int id = -1;
    if (upload(fd, &id, strong, weak, (uint16_t)ms) < 0) return -1;
    printf(">>> %s: strong=%u weak=%u for %dms (effect id=%d)\n", label, strong, weak, ms, id);
    fflush(stdout);
    if (play(fd, (uint16_t)id, 1) < 0) {
        fprintf(stderr, "play %s: %s\n", label, strerror(errno));
        return -1;
    }
    usleep((useconds_t)ms * 1000);
    if (play(fd, (uint16_t)id, 0) < 0) {
        fprintf(stderr, "stop %s: %s\n", label, strerror(errno));
        return -1;
    }
    printf("<<< %s: STOP\n", label);
    fflush(stdout);
    usleep(400000);
    if (ioctl(fd, EVIOCRMFF, id) < 0) {
        fprintf(stderr, "EVIOCRMFF %s: %s\n", label, strerror(errno));
        return -1;
    }
    return 0;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    const char *node = argc > 1 ? argv[1] : "/dev/input/event1000";
    int fd = open(node, O_RDWR);
    if (fd < 0) {
        fprintf(stderr, "open %s: %s\n", node, strerror(errno));
        return 1;
    }
    printf("vibration test node=%s\n", node);
    fflush(stdout);
    int failures = 0;
    failures += run(fd, "BOTH", 24576, 4096, 2000) < 0;
    failures += run(fd, "LEFT(strong)", 24576, 0, 2000) < 0;
    failures += run(fd, "RIGHT(weak)", 0, 4096, 2000) < 0;
    close(fd);
    if (failures) {
        fprintf(stderr, "%d vibration step(s) failed\n", failures);
        return 1;
    }
    printf("done\n");
    return 0;
}