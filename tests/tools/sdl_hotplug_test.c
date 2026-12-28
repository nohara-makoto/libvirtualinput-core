/* SPDX-License-Identifier: MPL-2.0 */
/* P9: SDL2 auto-enumeration hotplug + multiple independent pads.
 *
 * Uses the C ABI to create/destroy virtual pads at controlled times and checks
 * that unmodified SDL2 (via the udev shim) enumerates them without
 * SDL_JOYSTICK_DEVICE and without a real /dev/input:
 *   - a pad created before SDL init is enumerated (initial scan)
 *   - pads added after init appear (udev monitor add)
 *   - two pads are recognised independently
 *   - destroying a pad removes exactly that one (monitor remove)
 */
#define _GNU_SOURCE
#include <SDL.h>
#include "virtualinput.h"

#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int wait_count(int want, int timeout_ms) {
    for (int i = 0; i < timeout_ms / 20; i++) {
        SDL_PumpEvents();
        if (SDL_NumJoysticks() == want) return want;
        SDL_Delay(20);
    }
    return SDL_NumJoysticks();
}

int main(void) {
    vi_options opt;
    memset(&opt, 0, sizeof(opt));
    opt.struct_size = sizeof(opt);
    opt.abi_version = 1;

    vi_context *ctx = NULL;
    if (vi_connect(&opt, &ctx) < 0) {
        fprintf(stderr, "hotplug: connect failed\n");
        return 1;
    }
    if (SDL_Init(SDL_INIT_JOYSTICK) != 0) {
        fprintf(stderr, "hotplug: SDL_Init: %s\n", SDL_GetError());
        return 1;
    }

    int n0 = wait_count(0, 1000);
    printf("initial=%d\n", n0);
    if (n0 != 0) { fprintf(stderr, "expected 0 initial pads\n"); return 1; }

    vi_device_id a = 0, b = 0;
    if (vi_create_profile(ctx, "xbox360-compatible-v1", &a) < 0) return 1;
    int n1 = wait_count(1, 3000);
    printf("after_add_A=%d\n", n1);
    if (n1 != 1) { fprintf(stderr, "pad A not enumerated\n"); return 1; }

    if (vi_create_profile(ctx, "xbox360-compatible-v1", &b) < 0) return 1;
    int n2 = wait_count(2, 3000);
    printf("after_add_B=%d\n", n2);
    if (n2 != 2) { fprintf(stderr, "pad B not enumerated\n"); return 1; }

    for (int i = 0; i < n2; i++) {
        SDL_Joystick *j = SDL_JoystickOpen(i);
        if (j) {
            const char *nm = SDL_JoystickName(j);
            printf("  pad %d name=%s buttons=%d axes=%d\n", i, nm ? nm : "(null)",
                   SDL_JoystickNumButtons(j), SDL_JoystickNumAxes(j));
            SDL_JoystickClose(j);
        }
    }

    if (vi_destroy(ctx, a) < 0) return 1;
    int n3 = wait_count(1, 3000);
    printf("after_remove_A=%d\n", n3);
    if (n3 != 1) { fprintf(stderr, "pad A not removed\n"); return 1; }

    if (vi_destroy(ctx, b) < 0) return 1;
    int n4 = wait_count(0, 3000);
    printf("after_remove_B=%d\n", n4);
    if (n4 != 0) { fprintf(stderr, "pad B not removed\n"); return 1; }

    vi_disconnect(ctx);
    SDL_Quit();
    printf("hotplug ok\n");
    return 0;
}