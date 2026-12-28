/* SPDX-License-Identifier: MPL-2.0 */
/* Test-only minimal port of libvirtualhid PR #114 report packing (commit
 * 70f98435ba1381d397507d7bfe7497413c3dc3a6, src/core/report.cpp).  See header.
 */
#include "switch_pro_pack.h"

#include <math.h>
#include <string.h>

static float clamp_axis(float v) {
    if (v != v) return 0.0f;
    return v < -1.0f ? -1.0f : (v > 1.0f ? 1.0f : v);
}

static int16_t scale_i16(float v, float m) {
    float s = v * m;
    if (s < -32768.0f) s = -32768.0f;
    if (s > 32767.0f) s = 32767.0f;
    return (int16_t)lroundf(s);
}

static uint16_t norm_switch_stick(float v) {
    return (uint16_t)lroundf((clamp_axis(v) + 1.0f) * 2047.5f);
}

static void write_u16(uint8_t *r, size_t o, uint16_t v) {
    r[o] = (uint8_t)(v & 0xFFu);
    r[o + 1] = (uint8_t)(v >> 8);
}
static void write_i16(uint8_t *r, size_t o, int16_t v) { write_u16(r, o, (uint16_t)v); }

static void write_switch_stick(uint8_t *r, size_t o, uint16_t x, uint16_t y) {
    r[o] = (uint8_t)(x & 0xFFu);
    r[o + 1] = (uint8_t)(((x >> 8) & 0x0Fu) | ((y & 0x0Fu) << 4));
    r[o + 2] = (uint8_t)((y >> 4) & 0xFFu);
}

static void write_imu(uint8_t *r, size_t o, const sp_vec3 *a, const sp_vec3 *g) {
    const float sa = 4096.0f / 9.80665f;
    const float sg = 14.2842f;
    write_i16(r, o, scale_i16(-a->z, sa));
    write_i16(r, o + 2, scale_i16(-a->x, sa));
    write_i16(r, o + 4, scale_i16(a->y, sa));
    write_i16(r, o + 6, scale_i16(-g->z, sg));
    write_i16(r, o + 8, scale_i16(-g->x, sg));
    write_i16(r, o + 10, scale_i16(g->y, sg));
}

/* Function-local static packet timer (NOT per-device), matching upstream. */
static uint8_t next_packet_timer(void) {
    static uint8_t t = 0;
    return ++t;
}

static void add_flag(uint8_t *r, size_t o, uint8_t f) { r[o] |= f; }

void sp_pack_input_report(const sp_state *s, uint8_t out[64]) {
    memset(out, 0, 64);
    out[0] = 0x30;
    out[1] = next_packet_timer();
    out[2] = 0x81; /* battery/connection */

    if (s->buttons & (1u << SP_BTN_X)) add_flag(out, 3, 0x02);
    if (s->buttons & (1u << SP_BTN_Y)) add_flag(out, 3, 0x01);
    if (s->buttons & (1u << SP_BTN_A)) add_flag(out, 3, 0x08);
    if (s->buttons & (1u << SP_BTN_B)) add_flag(out, 3, 0x04);
    if (s->buttons & (1u << SP_BTN_RIGHT_SHOULDER)) add_flag(out, 3, 0x40);
    if (s->right_trigger > 0.0f) add_flag(out, 3, 0x80);

    if (s->buttons & (1u << SP_BTN_BACK)) add_flag(out, 4, 0x01);
    if (s->buttons & (1u << SP_BTN_START)) add_flag(out, 4, 0x02);
    if (s->buttons & (1u << SP_BTN_RIGHT_STICK)) add_flag(out, 4, 0x04);
    if (s->buttons & (1u << SP_BTN_LEFT_STICK)) add_flag(out, 4, 0x08);
    if (s->buttons & (1u << SP_BTN_GUIDE)) add_flag(out, 4, 0x10);
    if (s->buttons & (1u << SP_BTN_MISC1)) add_flag(out, 4, 0x20);

    if (s->buttons & (1u << SP_BTN_DPAD_DOWN)) add_flag(out, 5, 0x01);
    if (s->buttons & (1u << SP_BTN_DPAD_UP)) add_flag(out, 5, 0x02);
    if (s->buttons & (1u << SP_BTN_DPAD_RIGHT)) add_flag(out, 5, 0x04);
    if (s->buttons & (1u << SP_BTN_DPAD_LEFT)) add_flag(out, 5, 0x08);
    if (s->buttons & (1u << SP_BTN_LEFT_SHOULDER)) add_flag(out, 5, 0x40);
    if (s->left_trigger > 0.0f) add_flag(out, 5, 0x80);

    write_switch_stick(out, 6, norm_switch_stick(s->left_stick.x),
                       norm_switch_stick(s->left_stick.y));
    write_switch_stick(out, 9, norm_switch_stick(s->right_stick.x),
                       norm_switch_stick(s->right_stick.y));

    sp_vec3 a = s->has_accel ? s->accel : (sp_vec3){ 0.0f, 9.80665f, 0.0f };
    sp_vec3 g = s->has_gyro ? s->gyro : (sp_vec3){ 0.0f, 0.0f, 0.0f };
    for (size_t o = 13; o <= 37; o += 12) write_imu(out, o, &a, &g);
}

/* ---- Stage 3e: 0x01 subcommand -> 0x21 reply (make_switch_pro_reply) ---- */

static uint32_t rd_u32(const uint8_t *d, size_t o) {
    return (uint32_t)d[o] | ((uint32_t)d[o + 1] << 8) | ((uint32_t)d[o + 2] << 16) |
           ((uint32_t)d[o + 3] << 24);
}

static void copy_spi(uint8_t *reply, uint32_t req_addr, uint8_t req_size,
                     uint32_t data_addr, const uint8_t *data, size_t dlen) {
    const size_t reply_off = 20;
    uint64_t req_end = (uint64_t)req_addr + req_size;
    uint64_t data_end = (uint64_t)data_addr + dlen;
    uint64_t begin = req_addr > data_addr ? req_addr : data_addr;
    uint64_t end = req_end < data_end ? req_end : data_end;
    if (begin >= end) return;
    size_t src = (size_t)(begin - data_addr);
    size_t dst = reply_off + (size_t)(begin - req_addr);
    if (dst >= 64) return;
    size_t n = (size_t)(end - begin);
    if (n > 64 - dst) n = 64 - dst;
    memcpy(reply + dst, data + src, n);
}

int sp_make_reply(const uint8_t *out, size_t len, uint8_t reply[64]) {
    static const uint8_t mac[6] = { 0x02, 0x00, 0x00, 0x00, 0x00, 0x01 };
    static const uint8_t stick_cal[18] = {
        0xFF, 0xF7, 0x7F, 0x00, 0x08, 0x80, 0xFF, 0xF7, 0x7F,
        0x00, 0x08, 0x80, 0xFF, 0xF7, 0x7F, 0xFF, 0xF7, 0x7F,
    };
    static const uint8_t imu_cal[24] = {
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x40, 0x00, 0x40,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3B, 0x34, 0x3B, 0x34, 0x3B, 0x34,
    };
    static uint8_t timer = 0;
    memset(reply, 0, 64);
    if (len == 0) return 0;
    if (out[0] == 0x80) {
        if (len < 2 || out[1] == 0x04) return 0;
        reply[0] = 0x81;
        reply[1] = out[1];
        if (out[1] == 0x01) {
            reply[3] = 0x03;
            memcpy(reply + 4, mac, 6);
        }
        return 1;
    }
    if (out[0] != 0x01 || len < 11) return 0;
    uint8_t sub = out[10];
    if (sub == 0x10 && len < 16) return 0;
    reply[0] = 0x21;
    reply[1] = ++timer;
    reply[2] = 0x81;
    reply[6] = 0x00;
    reply[7] = 0x08;
    reply[8] = 0x80;
    reply[9] = 0x00;
    reply[10] = 0x08;
    reply[11] = 0x80;
    reply[13] = sub == 0x10 ? 0x90 : (sub == 0x02 ? 0x82 : 0x80);
    reply[14] = sub;
    if (sub == 0x10) {
        uint32_t addr = rd_u32(out, 11);
        uint8_t size = out[15];
        memcpy(reply + 15, out + 11, 5);
        copy_spi(reply, addr, size, 0x603D, stick_cal, sizeof(stick_cal));
        copy_spi(reply, addr, size, 0x6020, imu_cal, sizeof(imu_cal));
    } else if (sub == 0x02) {
        reply[15] = 0x04;
        reply[16] = 0x33;
        reply[17] = 0x03;
        reply[18] = 0x02;
        memcpy(reply + 19, mac, 6);
        reply[25] = 0x01;
        reply[26] = 0x01;
    }
    return 1;
}
/* ---- Stage 3e: rumble decode (decode_switch_rumble_report) ---- */

static const unsigned short sp_amps[101] = {
    0, 514, 775, 921, 1096, 1303, 1550, 1843, 2192, 2606, 3100, 3686, 4383, 5213, 6199,
    7372, 7698, 8039, 8395, 8767, 9155, 9560, 9984, 10426, 10887, 11369, 11873, 12398,
    12947, 13520, 14119, 14744, 15067, 15397, 15734, 16079, 16431, 16790, 17158, 17534,
    17918, 18310, 18711, 19121, 19540, 19967, 20405, 20851, 21308, 21775, 22251, 22739,
    23236, 23745, 24265, 24797, 25340, 25894, 26462, 27041, 27633, 28238, 28856, 29488,
    30134, 30794, 31468, 32157, 32861, 33581, 34316, 35068, 35836, 36620, 37422, 38242,
    39079, 39935, 40809, 41703, 42616, 43549, 44503, 45477, 46473, 47491, 48531, 49593,
    50679, 51789, 52923, 54082, 55266, 56476, 57713, 58977, 60268, 61588, 62936, 64315,
    65535,
};

static int sp_decode_frame(const uint8_t *r, size_t o, int *low, int *high) {
    unsigned hi_code = r[o + 1] & 0xFE;
    unsigned hi_idx = hi_code / 2;
    unsigned lo_code = r[o + 3];
    if (lo_code < 0x40 || lo_code > 0x72) return 0;
    unsigned lo_idx = (lo_code - 0x40) * 2 + ((r[o + 2] & 0x80) ? 1u : 0u);
    if (hi_idx >= 101 || lo_idx >= 101) return 0;
    *low = sp_amps[lo_idx];
    *high = sp_amps[hi_idx];
    return 1;
}

int sp_decode_rumble(const uint8_t *r, size_t len, int *low, int *high) {
    if (len < 10 || (r[0] != 0x01 && r[0] != 0x10)) return 0;
    int llo, lhi, rlo, rhi;
    if (!sp_decode_frame(r, 2, &llo, &lhi)) return 0;
    if (!sp_decode_frame(r, 6, &rlo, &rhi)) return 0;
    *low = llo > rlo ? llo : rlo;
    *high = lhi > rhi ? lhi : rhi;
    return 1;
}
