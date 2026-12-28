/* SPDX-License-Identifier: MPL-2.0 */
/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */
#ifndef VIRTUALINPUT_H
#define VIRTUALINPUT_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct vi_context vi_context;
typedef uint32_t vi_device_id;

typedef struct {
    uint32_t struct_size;
    uint32_t abi_version;  /* 1 */
    const char *socket_path;
    uint32_t flags;        /* v1: 0 */
    uint32_t timeout_ms;   /* 0 = default */
} vi_options;

typedef struct {
    uint16_t type;
    uint16_t code;
    int32_t value;
} vi_event;

typedef struct {
    uint16_t code;
    int32_t min, max, fuzz, flat, resolution, initial;
} vi_abs_desc;

typedef struct {
    uint32_t struct_size;
    uint32_t abi_version;
    uint32_t kind;         /* v1: 1=gamepad */
    uint16_t bustype, vendor, product, version;
    const char *name;
    const char *phys;      /* NULL allowed */
    const char *uniq;      /* NULL allowed */
    const uint16_t *keys;
    size_t key_count;
    const vi_abs_desc *abs; size_t abs_count;
    const uint16_t *rel; size_t rel_count;
    const uint16_t *msc; size_t msc_count;
    const uint16_t *props; size_t prop_count;
    const uint16_t *ff; size_t ff_count;
    const uint16_t *joy_buttons; size_t joy_button_count;
    const uint16_t *joy_axes; size_t joy_axis_count;
    uint32_t ff_effects_max;
} vi_device_desc;

typedef struct {
    uint32_t struct_size;
    uint32_t kind;
    uint32_t device_id;
    uint16_t strong, weak;
    uint64_t seq;
} vi_feedback;

uint32_t vi_abi_version(void);
int vi_connect(const vi_options *options, vi_context **out);
int vi_create(vi_context *ctx, const vi_device_desc *desc, vi_device_id *out);
int vi_create_profile(vi_context *ctx, const char *profile, vi_device_id *out);
int vi_submit(vi_context *ctx, vi_device_id device,
              const vi_event *events, size_t count);
int vi_destroy(vi_context *ctx, vi_device_id device);
int vi_get_poll_fd(vi_context *ctx); /* borrowed notification fd */
int vi_next_feedback(vi_context *ctx, vi_feedback *out, uint32_t out_size);
void vi_disconnect(vi_context *ctx);

#ifdef __cplusplus
}
#endif
#endif