/* SPDX-License-Identifier: MPL-2.0 */
// P10 Stage 3d/3e: Switch Pro (0x30) report -> Gamepad + Motion Sensor events,
// plus the 0x01 subcommand -> 0x21 reply handshake (Stage 3e).
//
// Encoding is the inverse of libvirtualhid PR #114 (commit 70f9843):
//   - report packing: src/core/report.cpp (pack_switch_pro_input_report)
//   - descriptor    : src/core/profiles.cpp (make_switch_pro_report_descriptor)
//   - replies       : src/shared/switch_pro_protocol.hpp (make_switch_pro_reply)
// evdev resolution follows hid-nintendo (accel 4096, gyro 14247).  No
// profile-specific logic lives in the C preload.
#![allow(dead_code)]
use std::collections::VecDeque;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;

pub const SWITCH_PRO_INPUT_REPORT_ID: u8 = 0x30;
pub const SWITCH_PRO_VENDOR: u32 = 0x057e;
pub const SWITCH_PRO_PRODUCT: u32 = 0x2009;
pub const SWITCH_PRO_VERSION: u32 = 0x8001;
pub const SWITCH_PRO_REPORT_SIZE: usize = 64;

// evdev codes (subset).
pub(crate) const EV_KEY: u16 = 0x01;
pub(crate) const EV_ABS: u16 = 0x03;
pub(crate) const EV_MSC: u16 = 0x04;
pub(crate) const BTN_SOUTH: u16 = 0x130;
pub(crate) const BTN_EAST: u16 = 0x131;
pub(crate) const BTN_NORTH: u16 = 0x133;
pub(crate) const BTN_WEST: u16 = 0x134;
const BTN_Z: u16 = 0x135;
pub(crate) const BTN_TL: u16 = 0x136;
pub(crate) const BTN_TR: u16 = 0x137;
pub(crate) const BTN_TL2: u16 = 0x138;
pub(crate) const BTN_TR2: u16 = 0x139;
pub(crate) const BTN_SELECT: u16 = 0x13a;
pub(crate) const BTN_START: u16 = 0x13b;
pub(crate) const BTN_MODE: u16 = 0x13c;
pub(crate) const BTN_THUMBL: u16 = 0x13d;
pub(crate) const BTN_THUMBR: u16 = 0x13e;
pub(crate) const ABS_X: u16 = 0x00;
pub(crate) const ABS_Y: u16 = 0x01;
pub(crate) const ABS_Z: u16 = 0x02;
pub(crate) const ABS_RX: u16 = 0x03;
pub(crate) const ABS_RY: u16 = 0x04;
pub(crate) const ABS_RZ: u16 = 0x05;
pub(crate) const ABS_HAT0X: u16 = 0x10;
pub(crate) const ABS_HAT0Y: u16 = 0x11;

const ACCEL_SCALE: f32 = 4096.0 / 9.80665; // digits per (m/s^2)
const GYRO_SCALE: f32 = 14.2842; // digits per (deg/s)
const GYRO_EVDEV_RES: f32 = 14247.0;
// hid-nintendo JC_IMU_PREC_RANGE_SCALE: gyro evdev values are scaled by 1000
// (with resolution 14247) so SDL reproduces rad/s from the native report.
const GYRO_PREC_SCALE: f32 = 1000.0;

// Exact HID report descriptor from libvirtualhid make_switch_pro_report_descriptor()
// (commit 70f9843).  Used to identify the profile, not to drive parsing.
pub const SWITCH_PRO_DESCRIPTOR: [u8; 203] = [
    0x05, 0x01, 0x15, 0x00, 0x09, 0x04, 0xa1, 0x01, 0x85, 0x30, 0x05, 0x01,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0a, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01,
    0x95, 0x0a, 0x55, 0x00, 0x65, 0x00, 0x81, 0x02, 0x05, 0x09, 0x19, 0x0b,
    0x29, 0x0e, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x04, 0x81, 0x02,
    0x75, 0x01, 0x95, 0x02, 0x81, 0x03, 0x0b, 0x01, 0x00, 0x01, 0x00, 0xa1,
    0x00, 0x0b, 0x30, 0x00, 0x01, 0x00, 0x0b, 0x31, 0x00, 0x01, 0x00, 0x0b,
    0x32, 0x00, 0x01, 0x00, 0x0b, 0x35, 0x00, 0x01, 0x00, 0x15, 0x00, 0x27,
    0xff, 0xff, 0x00, 0x00, 0x75, 0x10, 0x95, 0x04, 0x81, 0x02, 0xc0, 0x0b,
    0x39, 0x00, 0x01, 0x00, 0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3b,
    0x01, 0x65, 0x14, 0x75, 0x04, 0x95, 0x01, 0x81, 0x02, 0x05, 0x09, 0x19,
    0x0f, 0x29, 0x12, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x04, 0x81,
    0x02, 0x75, 0x08, 0x95, 0x34, 0x81, 0x03, 0x06, 0x00, 0xff, 0x85, 0x21,
    0x09, 0x01, 0x75, 0x08, 0x95, 0x3f, 0x81, 0x03, 0x85, 0x81, 0x09, 0x02,
    0x75, 0x08, 0x95, 0x3f, 0x81, 0x03, 0x85, 0x01, 0x09, 0x03, 0x75, 0x08,
    0x95, 0x3f, 0x91, 0x83, 0x85, 0x10, 0x09, 0x04, 0x75, 0x08, 0x95, 0x3f,
    0x91, 0x83, 0x85, 0x80, 0x09, 0x05, 0x75, 0x08, 0x95, 0x3f, 0x91, 0x83,
    0x85, 0x82, 0x09, 0x06, 0x75, 0x08, 0x95, 0x3f, 0x91, 0x83, 0xc0,
];

// Button bit masks (button_status, 3 bytes little-endian -> u32).
const BTN_Y: u32 = 1 << 0;
const BTN_X: u32 = 1 << 1;
const BTN_B: u32 = 1 << 2;
const BTN_A: u32 = 1 << 3;
const BTN_R: u32 = 1 << 6;
const BTN_ZR: u32 = 1 << 7;
const BTN_MINUS: u32 = 1 << 8;
const BTN_PLUS: u32 = 1 << 9;
const BTN_RSTICK: u32 = 1 << 10;
const BTN_LSTICK: u32 = 1 << 11;
const BTN_HOME: u32 = 1 << 12;
const BTN_CAP: u32 = 1 << 13;
const BTN_DOWN: u32 = 1 << 16;
const BTN_UP: u32 = 1 << 17;
const BTN_RIGHT: u32 = 1 << 18;
const BTN_LEFT: u32 = 1 << 19;
const BTN_L: u32 = 1 << 22;
const BTN_ZL: u32 = 1 << 23;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RawState {
    pub buttons: u32,
    pub left_stick: (u16, u16),  // raw 0..4095
    pub right_stick: (u16, u16), // raw 0..4095
    // Native HID IMU samples (raw int16, as hid-nintendo exposes them to evdev).
    pub accel: [[f32; 3]; 3], // [a_x, a_y, a_z] per sample
    pub gyro: [[f32; 3]; 3],  // [g_x, g_y, g_z] per sample
}

fn i16_at(d: &[u8], o: usize) -> i16 {
    i16::from_le_bytes([d[o], d[o + 1]])
}

fn decode_sample(d: &[u8], o: usize) -> (f32, f32, f32, f32, f32, f32) {
    // Native order per Linux v6.12 hid-nintendo joycon_input_report_parse_imu_data():
    // accel X@0, Y@2, Z@4, gyro X@6, Y@8, Z@10 (little-endian int16).
    // No permutation/negation (portable->native conversion is the packer's job).
    let a_x = i16_at(d, o) as f32;
    let a_y = i16_at(d, o + 2) as f32;
    let a_z = i16_at(d, o + 4) as f32;
    let g_x = i16_at(d, o + 6) as f32;
    let g_y = i16_at(d, o + 8) as f32;
    let g_z = i16_at(d, o + 10) as f32;
    (a_x, a_y, a_z, g_x, g_y, g_z)
}

/// Parse a 0x30 input report (64 bytes).  Decodes all 3 IMU slots independently.
pub fn parse_input_report(data: &[u8]) -> Option<RawState> {
    if data.len() < SWITCH_PRO_REPORT_SIZE || data[0] != SWITCH_PRO_INPUT_REPORT_ID {
        return None;
    }
    let buttons = (data[3] as u32) | ((data[4] as u32) << 8) | ((data[5] as u32) << 16);
    let lx = (data[6] as u16) | (((data[7] & 0x0F) as u16) << 8);
    let ly = ((data[7] >> 4) as u16) | ((data[8] as u16) << 4);
    let rx = (data[9] as u16) | (((data[10] & 0x0F) as u16) << 8);
    let ry = ((data[10] >> 4) as u16) | ((data[11] as u16) << 4);

    let mut accel = [[0f32; 3]; 3];
    let mut gyro = [[0f32; 3]; 3];
    for (i, o) in [13usize, 25, 37].iter().enumerate() {
        let (ax, ay, az, gx, gy, gz) = decode_sample(data, *o);
        accel[i] = [ax, ay, az];
        gyro[i] = [gx, gy, gz];
    }
    Some(RawState { buttons, left_stick: (lx, ly), right_stick: (rx, ry), accel, gyro })
}

/// Match the CREATE2 identity + descriptor of a Switch Pro controller.
pub fn is_switch_pro_identity(vendor: u32, product: u32) -> bool {
    vendor == SWITCH_PRO_VENDOR && product == SWITCH_PRO_PRODUCT
}

pub fn is_switch_pro_descriptor(rd: &[u8]) -> bool {
    rd == SWITCH_PRO_DESCRIPTOR
}

fn stick_axis(raw: u16) -> i32 {
    let v = (raw as f32) / 2047.5 - 1.0;
    (v * 32767.0).round() as i32
}

/// Gamepad events (EV_KEY / EV_ABS).  Provides the portable-coordinate mapping
/// (upstream GamepadState convention): X/Y/RX/RY in [-1,1] -> [-32768,32767],
/// native Nintendo button layout.  (hid-nintendo additionally inverts the Y
/// axis; see docs/p10-stage3d-spec.md for the distinction.)
pub fn to_gamepad_events(s: &RawState) -> Vec<(u16, u16, i32)> {
    let mut ev = Vec::new();
    let mut key = |code: u16, on: bool, ev: &mut Vec<(u16, u16, i32)>| {
        ev.push((EV_KEY, code, if on { 1 } else { 0 }));
    };
    // Linux hid-nintendo procon_button_mappings[] (standard evdev):
    // A -> BTN_EAST, B -> BTN_SOUTH, X -> BTN_NORTH, Y -> BTN_WEST.
    key(BTN_EAST, s.buttons & BTN_A != 0, &mut ev);
    key(BTN_SOUTH, s.buttons & BTN_B != 0, &mut ev);
    key(BTN_NORTH, s.buttons & BTN_X != 0, &mut ev);
    key(BTN_WEST, s.buttons & BTN_Y != 0, &mut ev);
    key(BTN_TL, s.buttons & BTN_L != 0, &mut ev);
    key(BTN_TR, s.buttons & BTN_R != 0, &mut ev);
    key(BTN_TL2, s.buttons & BTN_ZL != 0, &mut ev);
    key(BTN_TR2, s.buttons & BTN_ZR != 0, &mut ev);
    key(BTN_SELECT, s.buttons & BTN_MINUS != 0, &mut ev);
    key(BTN_START, s.buttons & BTN_PLUS != 0, &mut ev);
    key(BTN_THUMBL, s.buttons & BTN_LSTICK != 0, &mut ev);
    key(BTN_THUMBR, s.buttons & BTN_RSTICK != 0, &mut ev);
    key(BTN_MODE, s.buttons & BTN_HOME != 0, &mut ev);
    key(BTN_Z, s.buttons & BTN_CAP != 0, &mut ev);

    let up = s.buttons & BTN_UP != 0;
    let down = s.buttons & BTN_DOWN != 0;
    let left = s.buttons & BTN_LEFT != 0;
    let right = s.buttons & BTN_RIGHT != 0;
    let hx = if left == right { 0 } else if right { 1 } else { -1 };
    let hy = if up == down { 0 } else if down { 1 } else { -1 };
    ev.push((EV_ABS, ABS_HAT0X, hx));
    ev.push((EV_ABS, ABS_HAT0Y, hy));

    ev.push((EV_ABS, ABS_X, stick_axis(s.left_stick.0)));
    ev.push((EV_ABS, ABS_Y, -stick_axis(s.left_stick.1))); // hid-nintendo inverts Y
    ev.push((EV_ABS, ABS_RX, stick_axis(s.right_stick.0)));
    ev.push((EV_ABS, ABS_RY, -stick_axis(s.right_stick.1))); // hid-nintendo inverts Y
    ev
}

/// Sensor events: 3 IMU samples, each its own frame (caller appends SYN_REPORT
/// and an EV_MSC timestamp).  Returns (frame, timestamp_us) per sample.
pub fn to_sensor_frames(s: &RawState, ts_base_us: i64, step_us: i64) -> Vec<(Vec<(u16, u16, i32)>, i64)> {
    let mut out = Vec::with_capacity(3);
    for i in 0..3 {
        // Native HID accel -> evdev (resolution 4096, identity cal).
        let ax = s.accel[i][0].round() as i32;
        let ay = s.accel[i][1].round() as i32;
        let az = s.accel[i][2].round() as i32;
        // Gyro: apply hid-nintendo JC_IMU_PREC_RANGE_SCALE (x1000); the evdev
        // resolution 14247 then yields rad/s via SDL.
        let gx = (s.gyro[i][0] * GYRO_PREC_SCALE).round() as i32;
        let gy = (s.gyro[i][1] * GYRO_PREC_SCALE).round() as i32;
        let gz = (s.gyro[i][2] * GYRO_PREC_SCALE).round() as i32;
        let ts = ts_base_us.wrapping_add((i as i64) * step_us);
        out.push((
            vec![
                (EV_ABS, ABS_X, ax),
                (EV_ABS, ABS_Y, ay),
                (EV_ABS, ABS_Z, az),
                (EV_ABS, ABS_RX, gx),
                (EV_ABS, ABS_RY, gy),
                (EV_ABS, ABS_RZ, gz),
            ],
            ts,
        ));
    }
    out
}

// ---- Stage 3e: 0x01 subcommand -> 0x21 reply ----

static PACKET_TIMER: AtomicU32 = AtomicU32::new(0);

fn next_packet_timer() -> u8 {
    PACKET_TIMER.fetch_add(1, Ordering::Relaxed) as u8
}

const CONTROLLER_MAC: [u8; 6] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01];
const FACTORY_STICK_CAL: [u8; 18] = [
    0xFF, 0xF7, 0x7F, 0x00, 0x08, 0x80, 0xFF, 0xF7, 0x7F, 0x00, 0x08, 0x80, 0xFF, 0xF7, 0x7F,
    0xFF, 0xF7, 0x7F,
];
const FACTORY_IMU_CAL: [u8; 24] = [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x40, 0x00, 0x40, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x3B, 0x34, 0x3B, 0x34, 0x3B, 0x34,
];

fn read_u32(d: &[u8], o: usize) -> u32 {
    u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]])
}

fn copy_spi_data(reply: &mut [u8; 64], req_addr: u32, req_size: u8, data_addr: u32, data: &[u8]) {
    let reply_off = 20usize;
    let req_end = req_addr as u64 + req_size as u64;
    let data_end = data_addr as u64 + data.len() as u64;
    let begin = req_addr.max(data_addr) as u64;
    let end = req_end.min(data_end);
    if begin >= end {
        return;
    }
    let src = (begin - data_addr as u64) as usize;
    let dst = reply_off + (begin - req_addr as u64) as usize;
    if dst >= reply.len() {
        return;
    }
    let n = ((end - begin) as usize).min(reply.len() - dst);
    reply[dst..dst + n].copy_from_slice(&data[src..src + n]);
}

fn set_spi_reply(reply: &mut [u8; 64], out: &[u8]) {
    let sub_off = 11usize;
    let addr = read_u32(out, sub_off);
    let size = out[sub_off + 4];
    reply[15..20].copy_from_slice(&out[sub_off..sub_off + 5]);
    copy_spi_data(reply, addr, size, 0x603D, &FACTORY_STICK_CAL);
    copy_spi_data(reply, addr, size, 0x6020, &FACTORY_IMU_CAL);
}

/// Build the 0x21 reply for a Switch Pro 0x01 output report, mirroring
/// libvirtualhid make_switch_pro_reply() (commit 70f9843).  Returns None if the
/// output report is not a recognised subcommand.
pub fn make_switch_pro_reply(out: &[u8]) -> Option<[u8; 64]> {
    if out.is_empty() {
        return None;
    }
    if out[0] == 0x80 {
        if out.len() < 2 || out[1] == 0x04 {
            return None;
        }
        let mut reply = [0u8; 64];
        reply[0] = 0x81;
        reply[1] = out[1];
        if out[1] == 0x01 {
            reply[3] = 0x03;
            reply[4..10].copy_from_slice(&CONTROLLER_MAC);
        }
        return Some(reply);
    }
    if out[0] != 0x01 || out.len() < 11 {
        return None;
    }
    let sub = out[10];
    if sub == 0x10 && out.len() < 16 {
        return None;
    }
    let mut reply = [0u8; 64];
    reply[0] = 0x21;
    reply[1] = next_packet_timer();
    reply[2] = 0x81;
    reply[6] = 0x00;
    reply[7] = 0x08;
    reply[8] = 0x80;
    reply[9] = 0x00;
    reply[10] = 0x08;
    reply[11] = 0x80;
    let ack = if sub == 0x10 {
        0x90
    } else if sub == 0x02 {
        0x82
    } else {
        0x80
    };
    reply[13] = ack;
    reply[14] = sub;
    if sub == 0x10 {
        set_spi_reply(&mut reply, out);
    } else if sub == 0x02 {
        let d = 15usize;
        reply[d] = 0x04;
        reply[d + 1] = 0x33;
        reply[d + 2] = 0x03;
        reply[d + 3] = 0x02;
        reply[d + 4..d + 10].copy_from_slice(&CONTROLLER_MAC);
        reply[d + 10] = 0x01;
        reply[d + 11] = 0x01;
    }
    Some(reply)
}

/// Pending subcommand replies (0x21) from the producer, keyed by subcommand id.
#[derive(Default)]
pub struct ReplyQueue {
    inner: Mutex<VecDeque<(u8, [u8; 64])>>,
}
impl ReplyQueue {
    pub fn new() -> ReplyQueue {
        ReplyQueue::default()
    }
    pub fn push(&self, sub: u8, reply: [u8; 64]) {
        self.inner.lock().unwrap().push_back((sub, reply));
    }
    pub fn pop(&self) -> Option<(u8, [u8; 64])> {
        self.inner.lock().unwrap().pop_front()
    }
}

// ---- Stage 3e: FF -> UHID_OUTPUT 0x10 (rumble) ----
// Kernel-exact encoding per Linux v6.12 drivers/hid/hid-nintendo.c:
// joycon_play_effect -> joycon_set_rumble(weak, strong); the left frame
// carries the strong magnitude and the right frame the weak magnitude.
// Each magnitude is scaled amp = mag * 1003 / 65535 and quantized through
// joycon_rumble_amplitudes; frequencies are the fixed defaults
// (JC_RUMBLE_DFLT_LOW_FREQ=160, JC_RUMBLE_DFLT_HIGH_FREQ=320).  See
// docs/p11-ff-rumble-audit.md for the golden vectors and the (documented)
// lossy projection in libvirtualhid's normalized decoder.

/// (high, low, amp) entries of hid-nintendo `joycon_rumble_amplitudes`.
const KERNEL_RUMBLE_AMPS: [(u8, u16, u16); 101] = [
    (0x00, 0x0040, 0), (0x02, 0x8040, 10), (0x04, 0x0041, 12), (0x06, 0x8041, 14), (0x08, 0x0042, 17),
    (0x0a, 0x8042, 20), (0x0c, 0x0043, 24), (0x0e, 0x8043, 28), (0x10, 0x0044, 33), (0x12, 0x8044, 40),
    (0x14, 0x0045, 47), (0x16, 0x8045, 56), (0x18, 0x0046, 67), (0x1a, 0x8046, 80), (0x1c, 0x0047, 95),
    (0x1e, 0x8047, 112), (0x20, 0x0048, 117), (0x22, 0x8048, 123), (0x24, 0x0049, 128), (0x26, 0x8049, 134),
    (0x28, 0x004a, 140), (0x2a, 0x804a, 146), (0x2c, 0x004b, 152), (0x2e, 0x804b, 159), (0x30, 0x004c, 166),
    (0x32, 0x804c, 173), (0x34, 0x004d, 181), (0x36, 0x804d, 189), (0x38, 0x004e, 198), (0x3a, 0x804e, 206),
    (0x3c, 0x004f, 215), (0x3e, 0x804f, 225), (0x40, 0x0050, 230), (0x42, 0x8050, 235), (0x44, 0x0051, 240),
    (0x46, 0x8051, 245), (0x48, 0x0052, 251), (0x4a, 0x8052, 256), (0x4c, 0x0053, 262), (0x4e, 0x8053, 268),
    (0x50, 0x0054, 273), (0x52, 0x8054, 279), (0x54, 0x0055, 286), (0x56, 0x8055, 292), (0x58, 0x0056, 298),
    (0x5a, 0x8056, 305), (0x5c, 0x0057, 311), (0x5e, 0x8057, 318), (0x60, 0x0058, 325), (0x62, 0x8058, 332),
    (0x64, 0x0059, 340), (0x66, 0x8059, 347), (0x68, 0x005a, 355), (0x6a, 0x805a, 362), (0x6c, 0x005b, 370),
    (0x6e, 0x805b, 378), (0x70, 0x005c, 387), (0x72, 0x805c, 395), (0x74, 0x005d, 404), (0x76, 0x805d, 413),
    (0x78, 0x005e, 422), (0x7a, 0x805e, 431), (0x7c, 0x005f, 440), (0x7e, 0x805f, 450), (0x80, 0x0060, 460),
    (0x82, 0x8060, 470), (0x84, 0x0061, 480), (0x86, 0x8061, 491), (0x88, 0x0062, 501), (0x8a, 0x8062, 512),
    (0x8c, 0x0063, 524), (0x8e, 0x8063, 535), (0x90, 0x0064, 547), (0x92, 0x8064, 559), (0x94, 0x0065, 571),
    (0x96, 0x8065, 584), (0x98, 0x0066, 596), (0x9a, 0x8066, 609), (0x9c, 0x0067, 623), (0x9e, 0x8067, 636),
    (0xa0, 0x0068, 650), (0xa2, 0x8068, 665), (0xa4, 0x0069, 679), (0xa6, 0x8069, 694), (0xa8, 0x006a, 709),
    (0xaa, 0x806a, 725), (0xac, 0x006b, 741), (0xae, 0x806b, 757), (0xb0, 0x006c, 773), (0xb2, 0x806c, 790),
    (0xb4, 0x006d, 808), (0xb6, 0x806d, 825), (0xb8, 0x006e, 843), (0xba, 0x806e, 862), (0xbc, 0x006f, 881),
    (0xbe, 0x806f, 900), (0xc0, 0x0070, 920), (0xc2, 0x8070, 940), (0xc4, 0x0071, 960), (0xc6, 0x8071, 981),
    (0xc8, 0x0072, 1003),
];

const KERNEL_MAX_RUMBLE_AMP: u32 = 1003;
// joycon_rumble_frequencies entries for the fixed defaults:
// freq 160 Hz -> (high=0x8000, low=0x40); freq 320 Hz -> (high=0x0001, low=0x60).
const KERNEL_RUMBLE_FREQ_LOW_LOW: u8 = 0x40;
const KERNEL_RUMBLE_FREQ_HIGH_HIGH: u16 = 0x0001;
// (high-frequency entry's low byte is unused by joycon_encode_rumble.)

/// hid-nintendo `joycon_find_rumble_amp`: first entry with amp in
/// (prev.amp, entry.amp]; amp 0 selects entry 0.
fn kernel_find_rumble_amp(amp: u16) -> (u8, u16) {
    let data = &KERNEL_RUMBLE_AMPS;
    let mut i = 0usize;
    if amp > data[0].2 {
        for j in 1..data.len() - 1 {
            if amp > data[j - 1].2 && amp <= data[j].2 {
                i = j;
                break;
            }
            i = data.len() - 1;
        }
    }
    (data[i].0, data[i].1)
}

/// hid-nintendo `joycon_encode_rumble` for one motor frame at the fixed
/// default frequencies (low=160 Hz, high=320 Hz).
fn kernel_encode_frame(magnitude: u16) -> [u8; 4] {
    let amp = (magnitude as u32 * KERNEL_MAX_RUMBLE_AMP / 65535) as u16;
    let (amp_high, amp_low) = kernel_find_rumble_amp(amp);
    [
        (KERNEL_RUMBLE_FREQ_HIGH_HIGH >> 8) as u8,
        (KERNEL_RUMBLE_FREQ_HIGH_HIGH & 0xFF) as u8 + amp_high,
        KERNEL_RUMBLE_FREQ_LOW_LOW + ((amp_low >> 8) as u8),
        (amp_low & 0xFF) as u8,
    ]
}

// Encode a 0x10 rumble-only output report (10 bytes, no type) from
// strong/weak magnitudes (0..65535), kernel layout: left frame = strong
// (offset 2), right frame = weak (offset 6).
pub fn encode_rumble_output(strong: u16, weak: u16) -> [u8; 10] {
    let mut r = [0u8; 10];
    r[0] = 0x10;
    r[1] = 0; // packet number
    r[2..6].copy_from_slice(&kernel_encode_frame(strong));
    r[6..10].copy_from_slice(&kernel_encode_frame(weak));
    r
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_report() -> [u8; 64] {
        let mut d = [0u8; 64];
        d[0] = 0x30;
        d[1] = 0x05;
        d[2] = 0x81;
        d[3] = 0x0C; // A + B
        d[6] = 0xFF;
        d[7] = 0x0B;
        d[8] = 0x40;
        // 3 distinct IMU samples: accel.y = 4096, 8192, -4096 (raw at o+4)
        let vals = [4096i16, 8192, -4096];
        for (i, o) in [13usize, 25, 37].iter().enumerate() {
            d[*o + 4] = (vals[i] & 0xFF) as u8;
            d[*o + 5] = (vals[i] >> 8) as u8;
        }
        d
    }

    #[test]
    fn parses_three_distinct_samples() {
        let s = parse_input_report(&sample_report()).unwrap();
        // Native order: sample_report sets a_z at o+4 -> accel[i][2].
        assert_eq!(s.accel[0][2], 4096.0);
        assert_eq!(s.accel[1][2], 8192.0);
        assert_eq!(s.accel[2][2], -4096.0);
    }

    #[test]
    fn descriptor_matches_upstream() {
        assert!(is_switch_pro_descriptor(&SWITCH_PRO_DESCRIPTOR));
        assert!(!is_switch_pro_descriptor(&[0x05, 0x01]));
    }

    #[test]
    fn sensor_frames_have_increasing_timestamps() {
        let s = parse_input_report(&sample_report()).unwrap();
        let f = to_sensor_frames(&s, 1000, 5000);
        assert_eq!(f.len(), 3);
        assert_eq!(f[0].1, 1000);
        assert_eq!(f[1].1, 6000);
        assert_eq!(f[2].1, 11000);
    }

    #[test]
    fn sensor_frames_are_native_raw() {
        let s = parse_input_report(&sample_report()).unwrap();
        let f = &to_sensor_frames(&s, 0, 0)[0].0;
        // ABS_Z == native a_z raw (4096, set at o+4).
        assert_eq!(f[2].2, 4096);
    }

    #[test]
    fn gyro_scaled_by_1000() {
        // Native gyro x raw = -1286 (at o+6) -> evdev ABS_RX = -1286 * 1000.
        let mut d = [0u8; 64];
        d[0] = 0x30;
        let gx = -1286i16;
        for o in [13usize, 25, 37] {
            d[o + 6] = (gx & 0xFF) as u8;
            d[o + 7] = (gx >> 8) as u8;
        }
        let s = parse_input_report(&d).unwrap();
        let f = &to_sensor_frames(&s, 0, 0)[0].0;
        assert_eq!(f[3].2, -1286000);
    }

    #[test]
    fn gyro_scaled_all_axes_and_signs() {
        // g_x=1000, g_y=-2000, g_z=3000 (multiple rates, both signs).
        let (gx, gy, gz) = (1000i16, -2000i16, 3000i16);
        let mut d = [0u8; 64];
        d[0] = 0x30;
        for o in [13usize, 25, 37] {
            d[o + 6] = (gx & 0xFF) as u8;
            d[o + 7] = (gx >> 8) as u8;
            d[o + 8] = (gy & 0xFF) as u8;
            d[o + 9] = (gy >> 8) as u8;
            d[o + 10] = (gz & 0xFF) as u8;
            d[o + 11] = (gz >> 8) as u8;
        }
        let s = parse_input_report(&d).unwrap();
        let f = &to_sensor_frames(&s, 0, 0)[0].0;
        assert_eq!(f[3].2, (gx as i32) * 1000); // ABS_RX
        assert_eq!(f[4].2, (gy as i32) * 1000); // ABS_RY
        assert_eq!(f[5].2, (gz as i32) * 1000); // ABS_RZ
    }

    #[test]
    fn reply_device_info() {
        let mut out = [0u8; 11];
        out[0] = 0x01;
        out[10] = 0x02;
        let r = make_switch_pro_reply(&out).unwrap();
        assert_eq!(r[0], 0x21);
        assert_eq!(r[13], 0x82);
        assert_eq!(r[14], 0x02);
        assert_eq!(r[15], 0x04);
    }

    #[test]
    fn identity_match() {
        assert!(is_switch_pro_identity(0x057e, 0x2009));
        assert!(!is_switch_pro_identity(0x045e, 0x028e));
    }

    #[test]
    fn golden_a_button_maps_to_east() {
        // hid-nintendo standard: A -> BTN_EAST.
        let mut d = [0u8; 64];
        d[0] = 0x30;
        d[3] = 0x08;
        let s = parse_input_report(&d).unwrap();
        let ev = to_gamepad_events(&s);
        assert!(ev.contains(&(EV_KEY, BTN_EAST, 1)));
        assert!(ev.contains(&(EV_KEY, BTN_SOUTH, 0)));
    }

    fn report_with_button(bit: u32) -> [u8; 64] {
        let mut d = [0u8; 64];
        d[0] = 0x30;
        d[3 + (bit / 8) as usize] = 1u8 << (bit % 8);
        d
    }

    #[test]
    fn golden_all_buttons_hid_nintendo() {
        // (bit, expected BTN) per hid-nintendo procon_button_mappings[].
        let cases: [(u32, u16); 14] = [
            (0, BTN_WEST), (1, BTN_NORTH), (2, BTN_SOUTH), (3, BTN_EAST),
            (6, BTN_TR), (7, BTN_TR2), (8, BTN_SELECT), (9, BTN_START),
            (10, BTN_THUMBR), (11, BTN_THUMBL), (12, BTN_MODE), (13, BTN_Z),
            (22, BTN_TL), (23, BTN_TL2),
        ];
        for (bit, code) in cases {
            let s = parse_input_report(&report_with_button(bit)).unwrap();
            let ev = to_gamepad_events(&s);
            assert!(ev.contains(&(EV_KEY, code, 1)), "bit {bit} -> {code}");
            // no other EV_KEY pressed
            for (t, c, v) in &ev {
                if *t == EV_KEY && *c != code {
                    assert_eq!(*v, 0, "bit {bit} leaked {c}");
                }
            }
        }
    }

    #[test]
    fn golden_all_axes_range_and_independence() {
        // left stick raw (x,y), right stick raw (x,y).
        let mk = |lx: u16, ly: u16, rx: u16, ry: u16| {
            let mut d = [0u8; 64];
            d[0] = 0x30;
            d[6] = (lx & 0xFF) as u8;
            d[7] = (((lx >> 8) & 0x0F) | ((ly & 0x0F) << 4)) as u8;
            d[8] = ((ly >> 4) & 0xFF) as u8;
            d[9] = (rx & 0xFF) as u8;
            d[10] = (((rx >> 8) & 0x0F) | ((ry & 0x0F) << 4)) as u8;
            d[11] = ((ry >> 4) & 0xFF) as u8;
            parse_input_report(&d).unwrap()
        };
        let axis = |ev: &Vec<(u16, u16, i32)>, c: u16| ev.iter().find(|(t, cc, _)| *t == EV_ABS && *cc == c).unwrap().2;
        // min/center/max for left X (raw 0/2047/4095)
        let s = mk(0, 2047, 2047, 2047);
        let ev = to_gamepad_events(&s);
        assert!(axis(&ev, ABS_X) < 0);
        assert!(axis(&ev, ABS_Y).abs() < 200);
        // max left X
        let s = mk(4095, 2047, 2047, 2047);
        assert!(axis(&to_gamepad_events(&s), ABS_X) > 0);
        // right stick independence: only right changed
        let s = mk(2047, 2047, 4095, 0);
        let ev = to_gamepad_events(&s);
        assert!(axis(&ev, ABS_RX) > 0);
        assert!(axis(&ev, ABS_RY) > 0); // Y inverted (raw 0 -> positive)
        assert!(axis(&ev, ABS_X).abs() < 200);
    }

    #[test]
    fn golden_imu_axis_order() {
        // Asymmetric accel (a_x=100,a_y=200,a_z=300), gyro (g_x=-400,g_y=500,g_z=-600).
        // Native order per hid-nintendo: ABS_X=a_x, ABS_Y=a_y, ABS_Z=a_z.
        let mut d = [0u8; 64];
        d[0] = 0x30;
        let o = 13;
        let vals = [100i16, 200, 300, -400, 500, -600];
        for i in 0..6 {
            d[o + i * 2] = (vals[i] & 0xFF) as u8;
            d[o + i * 2 + 1] = (vals[i] >> 8) as u8;
        }
        let s = parse_input_report(&d).unwrap();
        let f = &to_sensor_frames(&s, 0, 0)[0].0;
        assert_eq!(f[0].2, 100); // ABS_X
        assert_eq!(f[1].2, 200); // ABS_Y
        assert_eq!(f[2].2, 300); // ABS_Z
        assert_eq!(f[3].2, -400 * 1000); // ABS_RX
        assert_eq!(f[4].2, 500 * 1000);  // ABS_RY
        assert_eq!(f[5].2, -600 * 1000); // ABS_RZ
    }

    #[test]
    fn golden_all_axes_min_center_max() {
        let mk = |lx: u16, ly: u16, rx: u16, ry: u16| {
            let mut d = [0u8; 64];
            d[0] = 0x30;
            d[6] = (lx & 0xFF) as u8;
            d[7] = (((lx >> 8) & 0x0F) | ((ly & 0x0F) << 4)) as u8;
            d[8] = ((ly >> 4) & 0xFF) as u8;
            d[9] = (rx & 0xFF) as u8;
            d[10] = (((rx >> 8) & 0x0F) | ((ry & 0x0F) << 4)) as u8;
            d[11] = ((ry >> 4) & 0xFF) as u8;
            parse_input_report(&d).unwrap()
        };
        let axis = |ev: &Vec<(u16, u16, i32)>, c: u16| ev.iter().find(|(t, cc, _)| *t == EV_ABS && *cc == c).unwrap().2;
        let chk = |v: i32, want: i32, what: &str| {
            if want < 0 { assert!(v < 0, "{what} {v}"); }
            else if want > 0 { assert!(v > 0, "{what} {v}"); }
            else { assert!(v.abs() < 200, "{what} {v}"); }
        };
        // X axes: raw 0 -> -, 2047 -> ~0, 4095 -> +.
        for (raw, want) in [(0u16, -1i32), (2047, 0), (4095, 1)] {
            let ev = to_gamepad_events(&mk(raw, 2047, raw, 2047));
            chk(axis(&ev, ABS_X), want, "LX");
            chk(axis(&ev, ABS_RX), want, "RX");
        }
        // Y axes inverted: raw 0 -> +, 2047 -> ~0, 4095 -> -.
        for (raw, want) in [(0u16, 1i32), (2047, 0), (4095, -1)] {
            let ev = to_gamepad_events(&mk(2047, raw, 2047, raw));
            chk(axis(&ev, ABS_Y), want, "LY");
            chk(axis(&ev, ABS_RY), want, "RY");
        }
    }

    #[test]
    fn golden_all_buttons_released_by_default() {
        let mut d = [0u8; 64];
        d[0] = 0x30;
        let s = parse_input_report(&d).unwrap();
        let ev = to_gamepad_events(&s);
        for (t, _c, v) in &ev {
            if *t == EV_KEY {
                assert_eq!(*v, 0, "no button pressed");
            }
        }
    }

    #[test]
    fn golden_dpad() {
        let hat = |bit: u32| {
            let s = parse_input_report(&report_with_button(bit)).unwrap();
            let ev = to_gamepad_events(&s);
            let x = ev.iter().find(|(t, c, _)| *t == EV_ABS && *c == ABS_HAT0X).unwrap().2;
            let y = ev.iter().find(|(t, c, _)| *t == EV_ABS && *c == ABS_HAT0Y).unwrap().2;
            (x, y)
        };
        assert_eq!(hat(17), (0, -1)); // up
        assert_eq!(hat(16), (0, 1));  // down
        assert_eq!(hat(19), (-1, 0)); // left
        assert_eq!(hat(18), (1, 0));  // right
        // up-right: bits 17 and 18 set together
        let mut d = [0u8; 64];
        d[0] = 0x30;
        d[3 + (17 / 8) as usize] = 1u8 << (17 % 8);
        d[3 + (18 / 8) as usize] |= 1u8 << (18 % 8);
        let s = parse_input_report(&d).unwrap();
        let ev = to_gamepad_events(&s);
        let x = ev.iter().find(|(t, c, _)| *t == EV_ABS && *c == ABS_HAT0X).unwrap().2;
        let y = ev.iter().find(|(t, c, _)| *t == EV_ABS && *c == ABS_HAT0Y).unwrap().2;
        assert_eq!((x, y), (1, -1)); // up-right
        assert_eq!(hat(0), (0, 0)); // neutral (Y only, no dpad)
    }

    #[test]
    fn golden_stick_y_inverted() {
        // left stick raw x=3071 (~+0.5 up), y=1024 (below center) -> ABS_X>0, ABS_Y>0 (down positive).
        let mut d = [0u8; 64];
        d[0] = 0x30;
        d[6] = 0xFF;
        d[7] = 0x0B;
        d[8] = 0x40;
        let s = parse_input_report(&d).unwrap();
        let ev = to_gamepad_events(&s);
        let ax = ev.iter().find(|(t, c, _)| *t == EV_ABS && *c == ABS_X).unwrap().2;
        let ay = ev.iter().find(|(t, c, _)| *t == EV_ABS && *c == ABS_Y).unwrap().2;
        assert!(ax > 0);
        assert!(ay > 0); // Y inverted: below-center raw -> positive evdev
    }

    // Golden vectors computed from Linux v6.12 hid-nintendo.c (independent ref;
    // docs/p11-ff-rumble-audit.md).  Kernel: joycon_play_effect ->
    // joycon_set_rumble(weak, strong) with left frame = strong, right frame =
    // weak, amp = val*1003/65535 via joycon_rumble_amplitudes, freq 160/320 Hz.
    // Enabled as the RED acceptance test for kernel-exact encode_rumble_output.
    #[test]
    fn kernel_golden_rumble_vectors() {
        // (strong, weak, expected 8-byte kernel rumble_data)
        let vectors: &[(u16, u16, [u8; 8])] = &[
            (65535, 0, [0x00,0xc9,0x40,0x72, 0x00,0x01,0x40,0x40]),
            (0, 65535, [0x00,0x01,0x40,0x40, 0x00,0xc9,0x40,0x72]),
            (32768, 32768, [0x00,0x89,0x40,0x62, 0x00,0x89,0x40,0x62]),
            (65535, 32768, [0x00,0xc9,0x40,0x72, 0x00,0x89,0x40,0x62]),
            (32768, 65535, [0x00,0x89,0x40,0x62, 0x00,0xc9,0x40,0x72]),
            (10000, 20000, [0x00,0x2f,0xc0,0x4b, 0x00,0x5d,0x40,0x57]),
            (60000, 1000, [0x00,0xc1,0x40,0x70, 0x00,0x09,0x40,0x42]),
            (0, 0, [0x00,0x01,0x40,0x40, 0x00,0x01,0x40,0x40]),
        ];
        for &(s, w, exp) in vectors {
            let r = encode_rumble_output(s, w);
            assert_eq!(&r[2..10], &exp, "strong={s} weak={w}");
        }
    }

    #[test]
    fn kernel_rumble_motor_independence() {
        // Kernel semantics: the left frame depends only on strong, the right
        // frame only on weak (hid-nintendo joycon_set_rumble).  A change to
        // one motor's magnitude must not leak into the other motor's frame.
        for &(s, w) in &[
            (65535u16, 0u16),
            (0, 65535),
            (40000, 10000),
            (10000, 40000),
            (32768, 32768),
            (60000, 1000),
            (0, 0),
        ] {
            let combined = encode_rumble_output(s, w);
            let left_only = encode_rumble_output(s, 0);
            let right_only = encode_rumble_output(0, w);
            assert_eq!(
                &combined[2..6],
                &left_only[2..6],
                "left frame must depend only on strong (s={s} w={w})"
            );
            assert_eq!(
                &combined[6..10],
                &right_only[6..10],
                "right frame must depend only on weak (s={s} w={w})"
            );
        }
    }

    // libvirtualhid report.cpp switch_rumble_amplitudes (101 entries); used
    // only by the decoder simulation below.
    const SWITCH_RUMBLE_AMPS: [u16; 101] = [
        0, 514, 775, 921, 1096, 1303, 1550, 1843, 2192, 2606, 3100, 3686, 4383, 5213, 6199,
        7372, 7698, 8039, 8395, 8767, 9155, 9560, 9984, 10426, 10887, 11369, 11873, 12398,
        12947, 13520, 14119, 14744, 15067, 15397, 15734, 16079, 16431, 16790, 17158, 17534,
        17918, 18310, 18711, 19121, 19540, 19967, 20405, 20851, 21308, 21775, 22251, 22739,
        23236, 23745, 24265, 24797, 25340, 25894, 26462, 27041, 27633, 28238, 28856, 29488,
        30134, 30794, 31468, 32157, 32861, 33581, 34316, 35068, 35836, 36620, 37422, 38242,
        39079, 39935, 40809, 41703, 42616, 43549, 44503, 45477, 46473, 47491, 48531, 49593,
        50679, 51789, 52923, 54082, 55266, 56476, 57713, 58977, 60268, 61588, 62936, 64315,
        65535,
    ];

    // Independent simulation of the *unmodified* libvirtualhid 70f9843 decoder
    // (src/core/report.cpp decode_switch_rumble_frame/report): per frame it
    // extracts a low-band and a high-band index via SWITCH_RUMBLE_AMPS, then
    // the report-level decode keeps the per-band MAX across the two frames.
    // Returns (low_frequency, high_frequency) like GamepadOutput.
    fn lvh_decode_frame(r: &[u8; 10], off: usize) -> (u16, u16) {
        let hi_idx = ((r[off + 1] & 0xFE) / 2) as usize;
        let lo_idx = ((r[off + 3].wrapping_sub(0x40)) * 2
            + if r[off + 2] & 0x80 != 0 { 1 } else { 0 }) as usize;
        (SWITCH_RUMBLE_AMPS[lo_idx], SWITCH_RUMBLE_AMPS[hi_idx])
    }

    fn lvh_decode_report(r: &[u8; 10]) -> (u16, u16) {
        let l = lvh_decode_frame(r, 2);
        let rr = lvh_decode_frame(r, 6);
        (l.0.max(rr.0), l.1.max(rr.1))
    }

    #[test]
    fn libvirtualhid_frame_decode_shows_per_motor_amplitudes() {
        // Through libvirtualhid's own per-frame decoder, a kernel-exact report
        // carries the strong magnitude in BOTH bands of the left frame and
        // the weak magnitude in both bands of the right frame (quantized to
        // the shared 101-step table; values derived from hid-nintendo.c).
        let r = encode_rumble_output(65535, 0);
        assert_eq!(lvh_decode_frame(&r, 2), (65535, 65535), "left = strong");
        assert_eq!(lvh_decode_frame(&r, 6), (0, 0), "right = weak");
        let r = encode_rumble_output(0, 65535);
        assert_eq!(lvh_decode_frame(&r, 2), (0, 0), "left = strong");
        assert_eq!(lvh_decode_frame(&r, 6), (65535, 65535), "right = weak");
        let r = encode_rumble_output(32768, 10000);
        assert_eq!(lvh_decode_frame(&r, 2), (32861, 32861), "left = strong");
        assert_eq!(lvh_decode_frame(&r, 6), (10426, 10426), "right = weak");
    }

    #[test]
    fn libvirtualhid_report_decode_collapses_to_per_band_max() {
        // Characterization of the upstream inconsistency (NOT a band-
        // independence claim): libvirtualhid's report-level decode projects
        // the two motor frames onto (low, high) bands by per-band max, so a
        // kernel-exact report collapses to (max(q(s),q(w)), max(q(s),q(w))).
        // Low/high band independence is therefore lost *downstream in
        // libvirtualhid's normalized API* even though the motor frames are
        // independent (see kernel_rumble_motor_independence).  Per AGENTS.md
        // we do not distort kernel semantics to compensate for a library's
        // projection; docs/p11-ff-rumble-audit.md documents this.
        let cases: &[(u16, u16, (u16, u16))] = &[
            (65535, 0, (65535, 65535)),
            (0, 65535, (65535, 65535)),
            (32768, 10000, (32861, 32861)),
            (10000, 32768, (32861, 32861)),
            (0, 0, (0, 0)),
        ];
        for &(s, w, exp) in cases {
            let r = encode_rumble_output(s, w);
            assert_eq!(lvh_decode_report(&r), exp, "strong={s} weak={w}");
        }
    }
}