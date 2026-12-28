/* SPDX-License-Identifier: MPL-2.0 */
/* Minimal, test-only re-implementation of libvirtualhid PR #114
 * `pack_switch_pro_input_report()` (commit 70f98435ba1381d397507d7bfe7497413c3dc3a6,
 * src/core/report.cpp).  Only the 0x30 packing path is reproduced, to generate
 * independent known-good reports for the broker test.  Upstream is MIT /
 * LizardByte SAL; this copy is minimal and used solely for testing.
 */
#ifndef VINPUT_TEST_SWITCH_PRO_PACK_H
#define VINPUT_TEST_SWITCH_PRO_PACK_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    float x, y, z;
} sp_vec3;

/* GamepadButton bit positions (upstream enum order). */
enum {
    SP_BTN_A = 0,
    SP_BTN_B = 1,
    SP_BTN_X = 2,
    SP_BTN_Y = 3,
    SP_BTN_LEFT_SHOULDER = 4,
    SP_BTN_RIGHT_SHOULDER = 5,
    SP_BTN_BACK = 6,
    SP_BTN_START = 7,
    SP_BTN_LEFT_STICK = 8,
    SP_BTN_RIGHT_STICK = 9,
    SP_BTN_GUIDE = 10,
    SP_BTN_MISC1 = 11,
    SP_BTN_DPAD_UP = 12,
    SP_BTN_DPAD_DOWN = 13,
    SP_BTN_DPAD_LEFT = 14,
    SP_BTN_DPAD_RIGHT = 15,
};

typedef struct {
    sp_vec3 left_stick;  /* [-1,1] */
    sp_vec3 right_stick; /* [-1,1] */
    float left_trigger;  /* [0,1] */
    float right_trigger; /* [0,1] */
    uint32_t buttons;    /* bitmask of SP_BTN_* */
    int has_accel;
    sp_vec3 accel; /* m/s^2 */
    int has_gyro;
    sp_vec3 gyro; /* deg/s */
} sp_state;

/* Writes a 64-byte 0x30 input report. */
void sp_pack_input_report(const sp_state *s, uint8_t out[64]);

/* Builds the 0x21 reply for a Switch Pro 0x01 output report (port of
 * make_switch_pro_reply, commit 70f9843).  Returns 1 and fills reply[64] on
 * success, 0 if the output report is not a recognised subcommand. */
int sp_make_reply(const uint8_t *out, size_t len, uint8_t reply[64]);

/* Decodes a 0x10/0x01 Switch Pro rumble output report (port of
 * decode_switch_rumble_report).  Returns 1 and sets *low/*high on success. */
int sp_decode_rumble(const uint8_t *report, size_t len, int *low, int *high);

#endif