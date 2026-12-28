/* SPDX-License-Identifier: MPL-2.0 */
#include "virtualinput.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>

static int failures;

#define CHECK(cond) do { if (!(cond)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
    failures++; } } while (0)

int main(void) {
    CHECK(vi_abi_version() == 1);
    vi_disconnect(NULL);

    vi_context *ctx = NULL;
    vi_options opt;
    memset(&opt, 0, sizeof(opt));
    opt.struct_size = 4; /* too small */
    opt.abi_version = 1;
    CHECK(vi_connect(&opt, &ctx) == -EINVAL);
    CHECK(ctx == NULL);

    memset(&opt, 0, sizeof(opt));
    opt.struct_size = sizeof(opt);
    opt.abi_version = 2;
    CHECK(vi_connect(&opt, &ctx) == -EINVAL);

    memset(&opt, 0, sizeof(opt));
    opt.struct_size = sizeof(opt);
    opt.abi_version = 1;
    opt.flags = 1;
    CHECK(vi_connect(&opt, &ctx) == -EINVAL);

    if (failures) {
        fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    printf("abi tests passed\n");
    return 0;
}