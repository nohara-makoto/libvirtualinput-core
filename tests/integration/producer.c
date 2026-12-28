/* SPDX-License-Identifier: MPL-2.0 */
/* P1 integration producer: create the standard pad, emit frames, destroy. */
#include "virtualinput.h"

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int frames = argc > 1 ? atoi(argv[1]) : 20;
    vi_options opt;
    opt.struct_size = sizeof(opt);
    opt.abi_version = 1;
    opt.socket_path = NULL;
    opt.flags = 0;
    opt.timeout_ms = 0;

    vi_context *ctx = NULL;
    if (vi_connect(&opt, &ctx) < 0) {
        fprintf(stderr, "producer: connect failed\n");
        return 1;
    }
    vi_device_id pad = 0;
    if (vi_create_profile(ctx, "xbox360-compatible-v1", &pad) < 0) {
        fprintf(stderr, "producer: create failed\n");
        vi_disconnect(ctx);
        return 1;
    }
    printf("ready %u\n", (unsigned)pad);
    fflush(stdout);

    for (int i = 0; i < frames; i++) {
        vi_event ev[2];
        ev[0].type = 1; /* EV_KEY */
        ev[0].code = 304; /* BTN_SOUTH */
        ev[0].value = (i % 2) ? 0 : 1;
        ev[1].type = 3; /* EV_ABS */
        ev[1].code = 1; /* ABS_Y */
        ev[1].value = (i % 2) ? 16384 : -16384;
        if (vi_submit(ctx, pad, ev, 2) < 0) {
            fprintf(stderr, "producer: submit failed\n");
            vi_destroy(ctx, pad);
            vi_disconnect(ctx);
            return 1;
        }
        usleep(50 * 1000);
    }
    if (vi_destroy(ctx, pad) < 0) {
        fprintf(stderr, "producer: destroy failed\n");
        vi_disconnect(ctx);
        return 1;
    }
    vi_disconnect(ctx);
    printf("done\n");
    return 0;
}