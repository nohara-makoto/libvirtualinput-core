//! DualShock 4 / DualSense UHID profile support (P14).
//!
//! Independent implementation following the external behavior of the
//! Linux kernel `hid-playstation` driver: device enumeration (gamepad /
//! motion sensors / touchpad), input report decoding (buttons, sticks,
//! triggers, calibrated gyro/accel, touch contacts), and FF output
//! report encoding (motor bytes are magnitude/256, strong=left,
//! weak=right; Bluetooth packets carry CRC32 with seed 0xA2).
//!
//! Only the profiles libvirtualhid actually emits are recognized, and
//! only with an exact VID/PID/bus + report-descriptor match; unknown
//! descriptors are never treated as gamepads.

include!("playstation_data.rs");

use crate::switch_pro::{
    ABS_HAT0X, ABS_HAT0Y, ABS_RX, ABS_RY, ABS_RZ, ABS_X, ABS_Y, ABS_Z, BTN_EAST, BTN_MODE,
    BTN_NORTH, BTN_SELECT, BTN_SOUTH, BTN_START, BTN_THUMBL, BTN_THUMBR, BTN_TL, BTN_TL2, BTN_TR,
    BTN_TR2, BTN_WEST, EV_ABS, EV_KEY, EV_MSC,
};

pub const MSC_TIMESTAMP: u16 = 5;
pub const ABS_MT_SLOT: u16 = 0x2F;
pub const ABS_MT_POSITION_X: u16 = 0x35;
pub const ABS_MT_POSITION_Y: u16 = 0x36;
pub const ABS_MT_TRACKING_ID: u16 = 0x39;
pub const BTN_LEFT: u16 = 272;
pub const BTN_TOOL_FINGER: u16 = 325;
pub const BTN_TOUCH: u16 = 330;
pub const BTN_TOOL_DOUBLETAP: u16 = 333;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PsKind {
    DualSenseBt,
    DualSenseUsb,
    DualShock4Bt,
    DualShock4Usb,
}

impl PsKind {
    pub fn is_bt(self) -> bool {
        matches!(self, PsKind::DualSenseBt | PsKind::DualShock4Bt)
    }
    pub fn is_dualsense(self) -> bool {
        matches!(self, PsKind::DualSenseBt | PsKind::DualSenseUsb)
    }
    pub fn descriptor(self) -> &'static [u8] {
        match self {
            PsKind::DualSenseBt => DS5_BT_DESCRIPTOR,
            PsKind::DualSenseUsb => DS5_USB_DESCRIPTOR,
            PsKind::DualShock4Bt => DS4_BT_DESCRIPTOR,
            PsKind::DualShock4Usb => DS4_USB_DESCRIPTOR,
        }
    }
    pub fn bustype(self) -> u16 {
        // BUS_USB = 3, BUS_BLUETOOTH = 5 (linux/input.h).
        if self.is_bt() { 5 } else { 3 }
    }
    pub fn vendor(self) -> u16 {
        0x054C
    }
    pub fn product(self) -> u16 {
        if self.is_dualsense() { 0x0CE6 } else { 0x05C4 }
    }
    pub fn version(self) -> u16 {
        // Real-kernel captures: DS5 = 0x8111, DS4 (BT and USB) = 0x8100.
        if self.is_dualsense() { 0x8111 } else { 0x8100 }
    }
}

/// Identify a PlayStation profile from a UHID_CREATE2 identity +
/// descriptor. Exact descriptor match is required.
pub fn detect_ps_profile(vendor: u32, product: u32, bus: u16, rd: &[u8]) -> Option<PsKind> {
    let candidates: &[(u32, u32, u16, PsKind)] = &[
        (0x054C, 0x0CE6, 5, PsKind::DualSenseBt),
        (0x054C, 0x0CE6, 3, PsKind::DualSenseUsb),
        (0x054C, 0x05C4, 5, PsKind::DualShock4Bt),
        (0x054C, 0x05C4, 3, PsKind::DualShock4Usb),
    ];
    for &(vid, pid, b, kind) in candidates {
        if vendor == vid && product == pid && bus == b && rd == kind.descriptor() {
            return Some(kind);
        }
    }
    None
}

/// Standard CRC32 (IEEE, reflected) as used by hid-playstation, with a
/// seed chained from a single seed byte: crc = crc32(seed_byte) then
/// crc32(data, crc) — see ps_check_crc32 in the kernel driver.
pub fn ps_crc32(data: &[u8], seed: u32) -> u32 {
    let mut crc = seed ^ 0xFFFF_FFFFu32;
    for &value in data {
        crc ^= value as u32;
        for _ in 0..8 {
            let mask = 0u32.wrapping_sub(crc & 1);
            crc = (crc >> 1) ^ (0xEDB8_8320u32 & mask);
        }
    }
    crc ^ 0xFFFF_FFFFu32
}

fn ps_crc_seed(seed_byte: u8) -> u32 {
    ps_crc32(&[seed_byte], 0)
}

fn write_ps_crc(report: &mut [u8], seed_byte: u8) {
    if report.len() < 4 {
        return;
    }
    let offset = report.len() - 4;
    let crc = ps_crc32(&report[..offset], ps_crc_seed(seed_byte));
    report[offset..offset + 4].copy_from_slice(&crc.to_le_bytes());
}

fn mult_frac(numer: i32, value: i32, denom: i32) -> i32 {
    ((numer as i64 * value as i64) / denom as i64) as i32
}

#[derive(Clone, Copy)]
struct Calib {
    bias: i32,
    numer: i32,
    denom: i32,
}

fn get_i16(buf: &[u8], off: usize) -> i32 {
    i16::from_le_bytes([buf[off], buf[off + 1]]) as i32
}

/// Gyro/accel calibration exactly as dualsense_get_calibration_data()
/// and dualshock4_get_calibration_data() compute it in hid-playstation.
/// Returns (gyro[3], accel[3]) in report axis order (pitch/yaw/roll for
/// gyro -> ABS_RX/RY/RZ, x/y/z for accel -> ABS_X/Y/Z).
fn calibration(kind: PsKind) -> ([Calib; 3], [Calib; 3]) {
    const GYRO_RES: i32 = 1024;
    const GYRO_RANGE: i32 = 2048 * 1024;
    const ACC_RES: i32 = 8192;
    const ACC_RANGE: i32 = 4 * 8192;
    let buf: &[u8] = match kind {
        PsKind::DualSenseBt | PsKind::DualSenseUsb => DS5_CALIB,
        PsKind::DualShock4Bt => DS4_BT_CALIB,
        PsKind::DualShock4Usb => DS4_USB_CALIB,
    };
    let is_ds4_bt = kind == PsKind::DualShock4Bt;
    let gyro_bias = [get_i16(buf, 1), get_i16(buf, 3), get_i16(buf, 5)];
    // DS4 Bluetooth lays out plus values first, then minus values.
    let (gyro_plus, gyro_minus) = if is_ds4_bt {
        (
            [get_i16(buf, 7), get_i16(buf, 9), get_i16(buf, 11)],
            [get_i16(buf, 13), get_i16(buf, 15), get_i16(buf, 17)],
        )
    } else {
        (
            [get_i16(buf, 7), get_i16(buf, 11), get_i16(buf, 15)],
            [get_i16(buf, 9), get_i16(buf, 13), get_i16(buf, 17)],
        )
    };
    let speed_2x = get_i16(buf, 19) + get_i16(buf, 21);
    let mut gyro = [Calib { bias: 0, numer: 0, denom: 0 }; 3];
    for i in 0..3 {
        let denom = (gyro_plus[i] - gyro_bias[i]).abs() + (gyro_minus[i] - gyro_bias[i]).abs();
        gyro[i] = if denom == 0 {
            Calib { bias: 0, numer: GYRO_RANGE, denom: 32767 }
        } else {
            Calib { bias: 0, numer: speed_2x * GYRO_RES, denom }
        };
    }
    let acc_plus = [get_i16(buf, 23), get_i16(buf, 27), get_i16(buf, 31)];
    let acc_minus = [get_i16(buf, 25), get_i16(buf, 29), get_i16(buf, 33)];
    let mut accel = [Calib { bias: 0, numer: 0, denom: 0 }; 3];
    for i in 0..3 {
        let range_2g = acc_plus[i] - acc_minus[i];
        accel[i] = if range_2g == 0 {
            Calib { bias: 0, numer: ACC_RANGE, denom: 32767 }
        } else {
            Calib { bias: acc_plus[i] - range_2g / 2, numer: 2 * ACC_RES, denom: range_2g }
        };
    }
    (gyro, accel)
}

/// Per-session state surviving across reports.
#[derive(Clone, Copy, Default)]
pub struct PsSession {
    /// DualSense Bluetooth output seq_tag (increments by 0x10).
    pub seq_tag: u8,
    pub ts_prev: u32,
    pub ts_us: u32,
    pub ts_init: bool,
    // Type-B multi-touch state (kernel input-mt semantics).
    pub mt_current_slot: usize,
    pub mt_tracking: [Option<i32>; 2],
    pub mt_pos: [(i32, i32); 2],
    pub mt_order: [u64; 2],
    pub mt_next_tracking: i32,
    pub mt_activation_seq: u64,
    pub mt_any_active: bool,
    pub mt_finger: bool,
    pub mt_doubletap: bool,
    pub touch_btn_left: bool,
}

pub struct PsParsed {
    pub gamepad: Vec<(u16, u16, i32)>,
    pub motion: Vec<(u16, u16, i32)>,
    pub touchpad: Vec<(u16, u16, i32)>,
}

const HAT_MAP: [(i32, i32); 9] = [
    (0, -1),
    (1, -1),
    (1, 0),
    (1, 1),
    (0, 1),
    (-1, 1),
    (-1, 0),
    (-1, -1),
    (0, 0),
];

fn push_key(out: &mut Vec<(u16, u16, i32)>, code: u16, on: bool) {
    out.push((EV_KEY, code, if on { 1 } else { 0 }));
}

/// Parse one DS5/DS4 input report into per-node evdev event lists.
/// Mirrors hid-playstation's parse: sticks/triggers are raw bytes,
/// D-pad is the hat mapping, gyro/accel are calibrated, touch points
/// become MT slot events (plus ABS_X/Y mirror of slot 0).
pub fn parse_input(report: &[u8], kind: PsKind, session: &mut PsSession) -> Option<PsParsed> {
    let (offset, gyro_off, accel_off, ts_off, ts_size, touch_off): (usize, usize, usize, usize, usize, usize) =
        if kind.is_dualsense() {
            let o = if kind.is_bt() { 2 } else { 1 };
            (o, o + 15, o + 21, o + 27, 4, o + 32)
        } else {
            let o = if kind.is_bt() { 3 } else { 1 };
            (o, o + 12, o + 18, o + 9, 2, o + 34)
        };
    let min_len = touch_off + 8;
    if report.len() < min_len {
        return None;
    }
    // Exact report-id/length acceptance, mirroring hid-playstation:
    // DS5 BT 0x31/78, DS5 USB 1/64, DS4 BT 0x11/78, DS4 USB 1/64.
    let (want_id, want_len): (u8, usize) = match kind {
        PsKind::DualSenseBt => (0x31, 78),
        PsKind::DualSenseUsb => (0x01, 64),
        PsKind::DualShock4Bt => (0x11, 78),
        PsKind::DualShock4Usb => (0x01, 64),
    };
    if report[0] != want_id || report.len() != want_len {
        return None;
    }
    // Bluetooth CRC validation (kernel rejects on mismatch).
    if kind.is_bt() {
        let seed = 0xA1u8;
        let expected = ps_crc32(&report[..report.len() - 4], ps_crc_seed(seed));
        let actual = u32::from_le_bytes([
            report[report.len() - 4],
            report[report.len() - 3],
            report[report.len() - 2],
            report[report.len() - 1],
        ]);
        if expected != actual {
            return None;
        }
    }
    let r = |i: usize| report[offset + i] as i32;
    let mut gamepad: Vec<(u16, u16, i32)> = Vec::new();
    gamepad.push((EV_ABS, ABS_X, r(0)));
    gamepad.push((EV_ABS, ABS_Y, r(1)));
    gamepad.push((EV_ABS, ABS_RX, r(2)));
    gamepad.push((EV_ABS, ABS_RY, r(3)));
    if kind.is_dualsense() {
        gamepad.push((EV_ABS, ABS_Z, r(4)));
        gamepad.push((EV_ABS, ABS_RZ, r(5)));
    } else {
        gamepad.push((EV_ABS, ABS_Z, r(7)));
        gamepad.push((EV_ABS, ABS_RZ, r(8)));
    }
    let b0 = report[offset + if kind.is_dualsense() { 7 } else { 4 }];
    let b1 = report[offset + if kind.is_dualsense() { 8 } else { 5 }];
    let b2 = report[offset + if kind.is_dualsense() { 9 } else { 6 }];
    let hat_idx = (b0 & 0x0F) as usize;
    let (hat_x, hat_y) = if hat_idx < 8 { HAT_MAP[hat_idx] } else { HAT_MAP[8] };
    gamepad.push((EV_ABS, ABS_HAT0X, hat_x));
    gamepad.push((EV_ABS, ABS_HAT0Y, hat_y));
    push_key(&mut gamepad, BTN_WEST, b0 & 0x10 != 0); // square
    push_key(&mut gamepad, BTN_SOUTH, b0 & 0x20 != 0); // cross
    push_key(&mut gamepad, BTN_EAST, b0 & 0x40 != 0); // circle
    push_key(&mut gamepad, BTN_NORTH, b0 & 0x80 != 0); // triangle
    push_key(&mut gamepad, BTN_TL, b1 & 0x01 != 0);
    push_key(&mut gamepad, BTN_TR, b1 & 0x02 != 0);
    push_key(&mut gamepad, BTN_TL2, b1 & 0x04 != 0);
    push_key(&mut gamepad, BTN_TR2, b1 & 0x08 != 0);
    push_key(&mut gamepad, BTN_SELECT, b1 & 0x10 != 0);
    push_key(&mut gamepad, BTN_START, b1 & 0x20 != 0);
    push_key(&mut gamepad, BTN_THUMBL, b1 & 0x40 != 0);
    push_key(&mut gamepad, BTN_THUMBR, b1 & 0x80 != 0);
    push_key(&mut gamepad, BTN_MODE, b2 & 0x01 != 0);

    // Motion with kernel calibration.
    let (gyro_cal, accel_cal) = calibration(kind);
    let mut motion: Vec<(u16, u16, i32)> = Vec::new();
    let gyro_codes = [ABS_RX, ABS_RY, ABS_RZ];
    let accel_codes = [ABS_X, ABS_Y, ABS_Z];
    for i in 0..3 {
        let raw = i16::from_le_bytes([report[gyro_off + 2 * i], report[gyro_off + 2 * i + 1]]) as i32;
        let v = mult_frac(gyro_cal[i].numer, raw - gyro_cal[i].bias, gyro_cal[i].denom);
        motion.push((EV_ABS, gyro_codes[i], v));
    }
    for i in 0..3 {
        let raw = i16::from_le_bytes([report[accel_off + 2 * i], report[accel_off + 2 * i + 1]]) as i32;
        let v = mult_frac(accel_cal[i].numer, raw - accel_cal[i].bias, accel_cal[i].denom);
        motion.push((EV_ABS, accel_codes[i], v));
    }
    // Sensor timestamp -> microseconds (kernel conversion).
    let ts_raw: u32 = if ts_size == 4 {
        u32::from_le_bytes([report[ts_off], report[ts_off + 1], report[ts_off + 2], report[ts_off + 3]])
    } else {
        u16::from_le_bytes([report[ts_off], report[ts_off + 1]]) as u32
    };
    if !session.ts_init {
        session.ts_us = if ts_size == 4 {
            (ts_raw + 1) / 3 // DIV_ROUND_CLOSEST(us,3) without remainder tie handling differences are <1us
        } else {
            (ts_raw * 16 + 1) / 3
        };
        session.ts_init = true;
    } else {
        let delta = if ts_size == 4 {
            ts_raw.wrapping_sub(session.ts_prev)
        } else if ts_raw < session.ts_prev {
            (0xFFFF - session.ts_prev) + ts_raw + 1
        } else {
            ts_raw - session.ts_prev
        };
        session.ts_us = session.ts_us.wrapping_add(if ts_size == 4 {
            (delta + 1) / 3
        } else {
            (delta * 16 + 1) / 3
        });
    }
    session.ts_prev = ts_raw;
    motion.push((EV_MSC, MSC_TIMESTAMP, session.ts_us as i32));

    // Touchpad: Type-B multi-touch with kernel input-mt semantics:
    // ABS_MT_SLOT is emitted only on slot switches, tracking IDs are
    // assigned by the MT core (not copied from the HID contact id),
    // position/BTN events only on change, and no SYN_MT_REPORT is
    // emitted (current kernels separate frames with SYN_REPORT only).
    let mut touchpad: Vec<(u16, u16, i32)> = Vec::new();
    let mut any_active = false;
    let mut count_active: i32 = 0;
    let mut mirror: Option<(u64, i32, i32)> = None; // (activation order, x, y)
    for slot in 0..2 {
        let base = touch_off + slot * 4;
        let contact = report[base];
        let active = contact & 0x80 == 0;
        if active {
            any_active = true;
            count_active += 1;
            let x = (((report[base + 2] & 0x0F) as i32) << 8) | report[base + 1] as i32;
            let y = ((report[base + 3] as i32) << 4) | ((report[base + 2] >> 4) & 0x0F) as i32;
            let newly = session.mt_tracking[slot].is_none();
            if newly {
                session.mt_tracking[slot] = Some(session.mt_next_tracking & 0xFFFF);
                session.mt_next_tracking = session.mt_next_tracking.wrapping_add(1) & 0xFFFF;
                session.mt_activation_seq += 1;
                session.mt_order[slot] = session.mt_activation_seq;
            }
            if session.mt_current_slot != slot {
                touchpad.push((EV_ABS, ABS_MT_SLOT, slot as i32));
                session.mt_current_slot = slot;
            }
            if newly {
                touchpad.push((EV_ABS, ABS_MT_TRACKING_ID, session.mt_tracking[slot].unwrap()));
            }
            if newly || session.mt_pos[slot] != (x, y) {
                touchpad.push((EV_ABS, ABS_MT_POSITION_X, x));
                touchpad.push((EV_ABS, ABS_MT_POSITION_Y, y));
                session.mt_pos[slot] = (x, y);
            }
            let cand = (session.mt_order[slot], x, y);
            mirror = Some(match mirror {
                Some(old) if old.0 <= cand.0 => old,
                _ => cand,
            });
        } else if session.mt_tracking[slot].is_some() {
            if session.mt_current_slot != slot {
                touchpad.push((EV_ABS, ABS_MT_SLOT, slot as i32));
                session.mt_current_slot = slot;
            }
            touchpad.push((EV_ABS, ABS_MT_TRACKING_ID, -1));
            session.mt_tracking[slot] = None;
        }
    }
    // Kernel finger-count reporting (input_mt_report_finger_count):
    // BTN_TOUCH tracks any-contact, BTN_TOOL_FINGER is count==1 and
    // BTN_TOOL_DOUBLETAP is count==2, each emitted only on change by the
    // input core. We emulate that change-only behavior here.
    let active_count = count_active;
    if any_active != session.mt_any_active {
        session.mt_any_active = any_active;
        push_key(&mut touchpad, BTN_TOUCH, any_active);
    }
    let finger = active_count == 1;
    if finger != session.mt_finger {
        session.mt_finger = finger;
        push_key(&mut touchpad, BTN_TOOL_FINGER, finger);
    }
    let doubletap = active_count == 2;
    if doubletap != session.mt_doubletap {
        session.mt_doubletap = doubletap;
        push_key(&mut touchpad, BTN_TOOL_DOUBLETAP, doubletap);
    }
    let btn_left = b2 & 0x02 != 0;
    if btn_left != session.touch_btn_left {
        session.touch_btn_left = btn_left;
        push_key(&mut touchpad, BTN_LEFT, btn_left);
    }
    if let Some((_, x, y)) = mirror {
        // Pointer emulation mirrors the oldest active contact. Values are
        // emitted unconditionally like the rest of our internal devices;
        // the input core in the kernel filters unchanged values.
        touchpad.push((EV_ABS, ABS_X, x));
        touchpad.push((EV_ABS, ABS_Y, y));
    }

    Some(PsParsed { gamepad, motion, touchpad })
}

/// Encode a classic-rumble output report (hid-playstation layout):
/// motor byte = magnitude / 256, strong = left, weak = right.
/// Bluetooth variants carry CRC32 (seed 0xA2) in the last 4 bytes.
pub fn encode_rumble_output(kind: PsKind, strong: u16, weak: u16, session: &mut PsSession) -> Vec<u8> {
    let motor_left = (strong / 256) as u8;
    let motor_right = (weak / 256) as u8;
    match kind {
        PsKind::DualSenseUsb => {
            // Kernel USB output report is 63 bytes (id + common[47] + reserved[15]);
            // valid_flag0 = haptics select, compatible vibration via flag2
            // (vibration-v2 path taken for this device, as captured on the
            // real kernel in P14a).
            let mut r = vec![0u8; 63];
            r[0] = 0x02;
            r[1] = 0x02; // valid_flag0: haptics select
            r[3] = motor_right;
            r[4] = motor_left;
            r[39] = 0x04; // valid_flag2: compatible vibration2 (common offset 38)
            r
        }
        PsKind::DualSenseBt => {
            let mut r = vec![0u8; 78];
            r[0] = 0x31;
            r[1] = session.seq_tag;
            session.seq_tag = session.seq_tag.wrapping_add(0x10);
            r[2] = 0x10; // DS_OUTPUT_TAG
            r[3] = 0x02; // valid_flag0: haptics select (vibration-v2 path)
            r[5] = motor_right;
            r[6] = motor_left;
            r[41] = 0x04; // valid_flag2: compatible vibration2 (common offset 38)
            write_ps_crc(&mut r, 0xA2);
            r
        }
        PsKind::DualShock4Usb => {
            let mut r = vec![0u8; 32];
            r[0] = 0x05;
            r[1] = 0x03; // valid_flag0: rumble | lightbar (kernel also sets default lightbar)
            r[4] = motor_right;
            r[5] = motor_left;
            r[8] = 0x40; // lightbar blue default (kernel ds4 default)
            r
        }
        PsKind::DualShock4Bt => {
            let mut r = vec![0u8; 78];
            r[0] = 0x11;
            r[1] = 0xC0; // hw_control: CRC enable (0x40) + led/rumble defaults as in kernel reports
            r[3] = 0x03; // valid_flag0: rumble | lightbar
            r[6] = motor_right;
            r[7] = motor_left;
            r[10] = 0x40; // lightbar blue default
            write_ps_crc(&mut r, 0xA2);
            r
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detect_requires_exact_descriptor() {
        let mut rd = DS5_BT_DESCRIPTOR.to_vec();
        assert_eq!(detect_ps_profile(0x054C, 0x0CE6, 5, &rd), Some(PsKind::DualSenseBt));
        rd[10] ^= 0xFF;
        assert_eq!(detect_ps_profile(0x054C, 0x0CE6, 5, &rd), None);
        assert_eq!(
            detect_ps_profile(0x054C, 0x0CE6, 3, DS5_USB_DESCRIPTOR),
            Some(PsKind::DualSenseUsb)
        );
        assert_eq!(
            detect_ps_profile(0x057E, 0x2009, 3, DS5_USB_DESCRIPTOR),
            None
        );
    }

    #[test]
    fn ds5_bt_crc_roundtrip() {
        let mut session = PsSession::default();
        let out = encode_rumble_output(PsKind::DualSenseBt, 40000, 30000, &mut session);
        assert_eq!(out.len(), 78);
        assert_eq!(out[0], 0x31);
        assert_eq!(out[5], 117); // weak 30000/256
        assert_eq!(out[6], 156); // strong 40000/256
        let expected = ps_crc32(&out[..74], ps_crc_seed(0xA2));
        let actual = u32::from_le_bytes([out[74], out[75], out[76], out[77]]);
        assert_eq!(expected, actual);
        assert_eq!(session.seq_tag, 0x10);
    }

    #[test]
    fn ds4_usb_encode_layout() {
        let mut session = PsSession::default();
        let out = encode_rumble_output(PsKind::DualShock4Usb, 40000, 0, &mut session);
        assert_eq!(out.len(), 32);
        assert_eq!(out[0], 0x05);
        assert_eq!(out[1], 0x03);
        assert_eq!(out[4], 0);
        assert_eq!(out[5], 156);
    }
}

// ---------------------------------------------------------------------------
// Internal device descriptors (mirroring hid-playstation's input devices:
// gamepad, motion sensors, touchpad — names/ranges from the kernel driver
// and the P14a real-kernel reference capture).
// ---------------------------------------------------------------------------

use crate::{AbsDescIn, DescIn, KIND_GAMEPAD};

fn abs_desc(code: u16, min: i32, max: i32, fuzz: i32, resolution: i32) -> AbsDescIn {
    AbsDescIn { code, min, max, fuzz, flat: 0, resolution, initial: 0 }
}

pub fn gamepad_desc(kind: PsKind, uniq: String) -> DescIn {
    // Kernel EVIOCGBIT(EV_KEY) list for hid-playstation gamepads:
    // 304,305,307,308,310..318 (BTN_WEST=308; 306 is BTN_C and is not
    // advertised). Square still reports BTN_WEST events like the kernel.
    let keys = vec![
        BTN_SOUTH, BTN_EAST, BTN_NORTH, BTN_WEST, BTN_TL, BTN_TR, BTN_TL2, BTN_TR2,
        BTN_SELECT, BTN_START, BTN_MODE, BTN_THUMBL, BTN_THUMBR,
    ];
    let abs = vec![
        abs_desc(ABS_X, 0, 255, 0, 0),
        abs_desc(ABS_Y, 0, 255, 0, 0),
        abs_desc(ABS_RX, 0, 255, 0, 0),
        abs_desc(ABS_RY, 0, 255, 0, 0),
        abs_desc(ABS_Z, 0, 255, 0, 0),
        abs_desc(ABS_RZ, 0, 255, 0, 0),
        abs_desc(ABS_HAT0X, -1, 1, 0, 0),
        abs_desc(ABS_HAT0Y, -1, 1, 0, 0),
    ];
    DescIn {
        kind: KIND_GAMEPAD,
        name: "Wireless Controller".to_string(),
        phys: None,
        uniq: Some(uniq),
        bustype: kind.bustype(),
        vendor: kind.vendor(),
        product: kind.product(),
        version: kind.version(),
        keys,
        abs,
        rel: Vec::new(),
        msc: Vec::new(),
        props: Vec::new(),
        ff: vec![0x50, 0x60],
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 16,
        uinput: false,
    }
}

pub fn motion_desc(kind: PsKind, uniq: String) -> DescIn {
    // hid-playstation sensor ranges: accel ±4g at 8192/g, gyro ±2048 deg/s
    // at 1024 per deg/s, fuzz 16 (values from the kernel driver).
    let abs = vec![
        abs_desc(ABS_X, -32768, 32768, 16, 8192),
        abs_desc(ABS_Y, -32768, 32768, 16, 8192),
        abs_desc(ABS_Z, -32768, 32768, 16, 8192),
        abs_desc(ABS_RX, -2097152, 2097152, 16, 1024),
        abs_desc(ABS_RY, -2097152, 2097152, 16, 1024),
        abs_desc(ABS_RZ, -2097152, 2097152, 16, 1024),
    ];
    DescIn {
        kind: KIND_GAMEPAD,
        name: "Wireless Controller Motion Sensors".to_string(),
        phys: None,
        uniq: Some(uniq),
        bustype: kind.bustype(),
        vendor: kind.vendor(),
        product: kind.product(),
        version: kind.version(),
        keys: Vec::new(),
        abs,
        rel: Vec::new(),
        msc: vec![MSC_TIMESTAMP],
        props: vec![6], // INPUT_PROP_ACCELEROMETER
        ff: Vec::new(),
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 0,
        uinput: false,
    }
}

pub fn touchpad_desc(kind: PsKind, uniq: String) -> DescIn {
    let (width, height) = if kind.is_dualsense() { (1920, 1080) } else { (1920, 942) };
    let abs = vec![
        abs_desc(ABS_X, 0, width - 1, 0, 0),
        abs_desc(ABS_Y, 0, height - 1, 0, 0),
        abs_desc(ABS_MT_SLOT, 0, 1, 0, 0),
        abs_desc(ABS_MT_POSITION_X, 0, width - 1, 0, 0),
        abs_desc(ABS_MT_POSITION_Y, 0, height - 1, 0, 0),
        abs_desc(ABS_MT_TRACKING_ID, 0, 65535, 0, 0),
    ];
    DescIn {
        kind: KIND_GAMEPAD,
        name: "Wireless Controller Touchpad".to_string(),
        phys: None,
        uniq: Some(uniq),
        bustype: kind.bustype(),
        vendor: kind.vendor(),
        product: kind.product(),
        version: kind.version(),
        keys: vec![BTN_TOUCH, BTN_TOOL_FINGER, BTN_LEFT, 333],
        abs,
        rel: Vec::new(),
        msc: Vec::new(),
        props: vec![0, 2], // INPUT_PROP_POINTER | INPUT_PROP_BUTTONPAD
        ff: Vec::new(),
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 0,
        uinput: false,
    }
}

#[cfg(test)]
mod reference_tests {
    use super::*;

    fn crc_wrap(mut report: Vec<u8>) -> Vec<u8> {
        write_ps_crc(&mut report, 0xA1);
        report
    }

    #[test]
    fn ds5bt_parse_matches_kernel_reference() {
        // BT report: id 0x31, reserved 0, then common payload at offset 2.
        let mut r = vec![0u8; 78];
        r[0] = 0x31;
        let o = 2;
        r[o] = 191; // ABS_X (x=0.5)
        r[o + 1] = 159; // ABS_Y (y=-0.25, inverted on the wire)
        r[o + 2] = 0; // ABS_RX (x=-1)
        r[o + 3] = 0; // ABS_RY (y=1, inverted)
        r[o + 4] = 191; // ABS_Z (LT 0.75)
        r[o + 5] = 0; // ABS_RZ
        r[o + 7] = 0x28; // hat center (8) | cross (0x20)
        r[o + 8] = 0x05; // L1 (0x01) | L2 digital (0x04)
        let r = crc_wrap(r);
        let mut session = PsSession::default();
        let parsed = parse_input(&r, PsKind::DualSenseBt, &mut session).expect("parse ds5 bt");
        let has = |list: &[(u16, u16, i32)], t: u16, c: u16, v: i32| list.contains(&(t, c, v));
        assert!(has(&parsed.gamepad, EV_ABS, ABS_X, 191));
        assert!(has(&parsed.gamepad, EV_ABS, ABS_Y, 159));
        assert!(has(&parsed.gamepad, EV_ABS, ABS_RX, 0));
        assert!(has(&parsed.gamepad, EV_ABS, ABS_Z, 191));
        assert!(has(&parsed.gamepad, EV_KEY, BTN_SOUTH, 1));
        assert!(has(&parsed.gamepad, EV_KEY, BTN_TL, 1));
        assert!(has(&parsed.gamepad, EV_KEY, BTN_TL2, 1));
        assert!(has(&parsed.gamepad, EV_ABS, ABS_HAT0X, 0));
    }

    #[test]
    fn ds5_motion_calibration_matches_reference() {
        // Raw values as packed by libvirtualhid for gyro (0.5,-0.25,1.0)
        // and accel (1.0, 9.80665, -2.0); expected outputs are the kernel
        // values captured in P14a (ds5bt.log state2 window).
        let mut r = vec![0u8; 78];
        r[0] = 0x31;
        let o = 2;
        let gyro = [10i16, -5, 20];
        let accel = [981i16, 9617, -1961];
        for i in 0..3 {
            r[o + 15 + 2 * i..o + 15 + 2 * i + 2].copy_from_slice(&gyro[i].to_le_bytes());
            r[o + 21 + 2 * i..o + 21 + 2 * i + 2].copy_from_slice(&accel[i].to_le_bytes());
        }
        let r = crc_wrap(r);
        let mut session = PsSession::default();
        let parsed = parse_input(&r, PsKind::DualSenseBt, &mut session).expect("parse");
        let has = |list: &[(u16, u16, i32)], t: u16, c: u16, v: i32| list.contains(&(t, c, v));
        assert!(has(&parsed.motion, EV_ABS, ABS_RX, 512), "{:?}", parsed.motion);
        assert!(has(&parsed.motion, EV_ABS, ABS_RY, -256));
        assert!(has(&parsed.motion, EV_ABS, ABS_RZ, 1024));
        assert!(has(&parsed.motion, EV_ABS, ABS_X, 803), "{:?}", parsed.motion);
        assert!(has(&parsed.motion, EV_ABS, ABS_Y, 7878));
        assert!(has(&parsed.motion, EV_ABS, ABS_Z, -1606));
    }

    #[test]
    fn ds5_touch_matches_reference() {
        let mut r = vec![0u8; 78];
        r[0] = 0x31;
        let o = 2;
        // contact 0: id 5 active, x=480, y=809 (reference state2)
        let base = o + 32;
        r[base] = 5;
        r[base + 1] = (480u32 & 0xFF) as u8;
        r[base + 2] = (((480u32 >> 8) & 0x0F) | ((809u32 & 0x0F) << 4)) as u8;
        r[base + 3] = (809u32 >> 4) as u8;
        // contact 1 inactive
        r[base + 4] = 0x80;
        let r = crc_wrap(r);
        let mut session = PsSession::default();
        let parsed = parse_input(&r, PsKind::DualSenseBt, &mut session).expect("parse");
        let has = |list: &[(u16, u16, i32)], t: u16, c: u16, v: i32| list.contains(&(t, c, v));
        // Kernel MT core assigns tracking IDs (first contact -> 0); the HID
        // contact id (5) is not copied through.
        assert!(has(&parsed.touchpad, EV_ABS, ABS_MT_TRACKING_ID, 0));
        assert!(has(&parsed.touchpad, EV_ABS, ABS_MT_POSITION_X, 480));
        assert!(has(&parsed.touchpad, EV_ABS, ABS_MT_POSITION_Y, 809));
        assert!(has(&parsed.touchpad, EV_ABS, ABS_X, 480));
        assert!(has(&parsed.touchpad, EV_ABS, ABS_Y, 809));
    }

    #[test]
    fn ds5bt_bad_crc_rejected() {
        let mut r = vec![0u8; 78];
        r[0] = 0x31;
        r[10] = 0xFF;
        let mut session = PsSession::default();
        assert!(parse_input(&r, PsKind::DualSenseBt, &mut session).is_none());
    }
}

#[cfg(test)]
mod usb_bt_tests {
    use super::*;

    #[test]
    fn ds5usb_parse_no_crc() {
        // USB: id 1, payload at offset 1, no reserved byte, no CRC.
        let mut r = vec![0u8; 64];
        r[0] = 1;
        let o = 1;
        r[o] = 191;
        r[o + 1] = 159;
        r[o + 4] = 191; // LT analog
        r[o + 7] = 0x28; // hat center | cross
        r[o + 8] = 0x05; // L1 | L2 digital
        let mut session = PsSession::default();
        let parsed = parse_input(&r, PsKind::DualSenseUsb, &mut session).expect("parse ds5 usb");
        assert!(parsed.gamepad.contains(&(EV_ABS, ABS_X, 191)));
        assert!(parsed.gamepad.contains(&(EV_KEY, BTN_SOUTH, 1)));
        assert!(parsed.gamepad.contains(&(EV_KEY, BTN_TL2, 1)));
    }

    #[test]
    fn ds4bt_parse_offsets_and_touch() {
        // DS4 BT: id 0x11, byte1 hid-present, payload offset 3.
        let mut r = vec![0u8; 78];
        r[0] = 0x11;
        r[1] = 0x80;
        let o = 3;
        r[o] = 191;
        r[o + 1] = 159;
        r[o + 7] = 191; // LT analog (DS4 triggers at payload+7/+8)
        r[o + 4] = 0x28; // hat | cross
        // touch contact 0 at payload+34: id 5, x=480, y=706 (DS4 height 941)
        let base = o + 34;
        r[base] = 5;
        r[base + 1] = (480u32 & 0xFF) as u8;
        r[base + 2] = (((480u32 >> 8) & 0x0F) | ((706u32 & 0x0F) << 4)) as u8;
        r[base + 3] = (706u32 >> 4) as u8;
        r[base + 4] = 0x80;
        let mut r = r;
        write_ps_crc(&mut r, 0xA1);
        let mut session = PsSession::default();
        let parsed = parse_input(&r, PsKind::DualShock4Bt, &mut session).expect("parse ds4 bt");
        assert!(parsed.gamepad.contains(&(EV_ABS, ABS_X, 191)));
        assert!(parsed.gamepad.contains(&(EV_ABS, ABS_Z, 191)), "{:?}", parsed.gamepad);
        assert!(parsed.touchpad.contains(&(EV_ABS, ABS_MT_POSITION_Y, 706)), "{:?}", parsed.touchpad);
    }

    #[test]
    fn ds5usb_encode_layout() {
        let mut session = PsSession::default();
        let out = encode_rumble_output(PsKind::DualSenseUsb, 40000, 30000, &mut session);
        assert_eq!(out.len(), 63);
        assert_eq!(out[0], 0x02);
        assert_eq!(out[3], 117); // motor_right = weak/256
        assert_eq!(out[4], 156); // motor_left = strong/256
    }
}

#[cfg(test)]
mod validation_tests {
    use super::*;

    fn ds5bt_report(ts: u32) -> Vec<u8> {
        let mut r = vec![0u8; 78];
        r[0] = 0x31;
        let o = 2;
        r[o + 27..o + 31].copy_from_slice(&ts.to_le_bytes());
        write_ps_crc(&mut r, 0xA1);
        r
    }

    #[test]
    fn ds5_timestamp_wraps_without_panic() {
        let mut session = PsSession::default();
        let r1 = ds5bt_report(0xFFFF_FFF0);
        let p1 = parse_input(&r1, PsKind::DualSenseBt, &mut session).expect("parse1");
        let ts1 = p1.motion.iter().find(|e| e.0 == EV_MSC && e.1 == MSC_TIMESTAMP).map(|e| e.2);
        let r2 = ds5bt_report(0x0000_0010);
        let p2 = parse_input(&r2, PsKind::DualSenseBt, &mut session).expect("parse2");
        let ts2 = p2.motion.iter().find(|e| e.0 == EV_MSC && e.1 == MSC_TIMESTAMP).map(|e| e.2);
        assert!(ts1.is_some() && ts2.is_some());
        // delta = 0x20 ticks of 1/3 us -> +11 us (32/3 rounded), no wrap panic.
        assert_eq!(ts2.unwrap() - ts1.unwrap(), 11);
        // Long-running accumulation stays monotonic (wrapping u32 state).
        let r3 = ds5bt_report(0x0000_1000);
        let p3 = parse_input(&r3, PsKind::DualSenseBt, &mut session).expect("parse3");
        let ts3 = p3.motion.iter().find(|e| e.0 == EV_MSC && e.1 == MSC_TIMESTAMP).map(|e| e.2).unwrap();
        assert!(ts3 > ts2.unwrap());
    }

    #[test]
    fn ds4_timestamp_wraps() {
        let mut r = vec![0u8; 78];
        r[0] = 0x11;
        r[1] = 0x80;
        let o = 3;
        r[o + 9..o + 11].copy_from_slice(&0xFFF0u16.to_le_bytes());
        write_ps_crc(&mut r, 0xA1);
        let mut session = PsSession::default();
        let p1 = parse_input(&r, PsKind::DualShock4Bt, &mut session).expect("parse1");
        let ts1 = p1.motion.iter().find(|e| e.0 == EV_MSC && e.1 == MSC_TIMESTAMP).map(|e| e.2).unwrap();
        let mut r2 = vec![0u8; 78];
        r2[0] = 0x11;
        r2[1] = 0x80;
        r2[o + 9..o + 11].copy_from_slice(&0x0010u16.to_le_bytes());
        write_ps_crc(&mut r2, 0xA1);
        let p2 = parse_input(&r2, PsKind::DualShock4Bt, &mut session).expect("parse2");
        let ts2 = p2.motion.iter().find(|e| e.0 == EV_MSC && e.1 == MSC_TIMESTAMP).map(|e| e.2).unwrap();
        // delta = 0x20 ticks * 16/3 us = 171 us (rounded)
        assert_eq!(ts2 - ts1, 171);
    }

    #[test]
    fn report_id_and_length_validation() {
        let mut session = PsSession::default();
        // Wrong id
        let mut r = ds5bt_report(0);
        r[0] = 0x01;
        write_ps_crc(&mut r, 0xA1);
        assert!(parse_input(&r, PsKind::DualSenseBt, &mut session).is_none());
        // Short report
        let short = ds5bt_report(0)[..40].to_vec();
        assert!(parse_input(&short, PsKind::DualSenseBt, &mut session).is_none());
        // Overlong report for the profile
        let mut long = ds5bt_report(0);
        long.push(0);
        assert!(parse_input(&long, PsKind::DualSenseBt, &mut session).is_none());
        // USB profile rejects BT-length report
        let mut usb_short = vec![0u8; 64];
        usb_short[0] = 1;
        assert!(parse_input(&usb_short, PsKind::DualSenseUsb, &mut session).is_some());
        assert!(parse_input(&usb_short, PsKind::DualSenseBt, &mut session).is_none());
    }
}

#[cfg(test)]
mod button_reference_tests {
    use super::*;

    fn ds5bt_with_buttons(b0: u8, b1: u8, b2: u8) -> Vec<u8> {
        let mut r = vec![0u8; 78];
        r[0] = 0x31;
        let o = 2;
        r[o + 7] = b0;
        r[o + 8] = b1;
        r[o + 9] = b2;
        write_ps_crc(&mut r, 0xA1);
        r
    }

    #[test]
    fn every_button_maps_to_kernel_code() {
        // (buttons byte index, mask, expected evdev code) from the P14a
        // per-button real-kernel capture (ds5bt buttons mode).
        let cases: &[(bool, u8, u16)] = &[
            (true, 0x20, BTN_SOUTH),   // cross -> 304
            (true, 0x40, BTN_EAST),    // circle -> 305
            (true, 0x10, BTN_WEST),    // square -> 308 (not 306)
            (true, 0x80, BTN_NORTH),   // triangle -> 307
        ];
        let mut session = PsSession::default();
        for &(_, mask, code) in cases {
            let r = ds5bt_with_buttons(mask | 8, 0, 0);
            let p = parse_input(&r, PsKind::DualSenseBt, &mut session).unwrap();
            assert!(p.gamepad.contains(&(EV_KEY, code, 1)), "mask {mask:#x} code {code}");
            assert!(!p.gamepad.contains(&(EV_KEY, 306, 1)), "306 must never be emitted");
        }
        // buttons[1] bits
        let b1_cases: &[(u8, u16)] = &[
            (0x01, BTN_TL),
            (0x02, BTN_TR),
            (0x04, BTN_TL2),
            (0x08, BTN_TR2),
            (0x10, BTN_SELECT),
            (0x20, BTN_START),
            (0x40, BTN_THUMBL),
            (0x80, BTN_THUMBR),
        ];
        for &(mask, code) in b1_cases {
            let r = ds5bt_with_buttons(8, mask, 0);
            let p = parse_input(&r, PsKind::DualSenseBt, &mut session).unwrap();
            assert!(p.gamepad.contains(&(EV_KEY, code, 1)), "b1 mask {mask:#x} code {code}");
        }
        // buttons[2]: PS home -> BTN_MODE on gamepad; touchpad click -> BTN_LEFT on touchpad node
        let r = ds5bt_with_buttons(8, 0, 0x01);
        let p = parse_input(&r, PsKind::DualSenseBt, &mut session).unwrap();
        assert!(p.gamepad.contains(&(EV_KEY, BTN_MODE, 1)));
        let r = ds5bt_with_buttons(8, 0, 0x02);
        let p = parse_input(&r, PsKind::DualSenseBt, &mut session).unwrap();
        assert!(p.touchpad.contains(&(EV_KEY, BTN_LEFT, 1)), "{:?}", p.touchpad);
        // mic mute bit (0x04) produces no key event, like the kernel.
        let r = ds5bt_with_buttons(8, 0, 0x04);
        let p = parse_input(&r, PsKind::DualSenseBt, &mut session).unwrap();
        assert!(p.gamepad.iter().all(|e| !(e.0 == EV_KEY && e.2 == 1)));
    }

    #[test]
    fn emitted_key_codes_are_advertised() {
        // Every key the parser can emit on the gamepad node must be in the
        // advertised capability list (kernel caps from P14a capture).
        let advertised = gamepad_desc(PsKind::DualSenseBt, "x".into()).keys;
        let mut session = PsSession::default();
        let r = ds5bt_with_buttons(0xF8, 0xFF, 0x01);
        let p = parse_input(&r, PsKind::DualSenseBt, &mut session).unwrap();
        for &(t, c, _) in &p.gamepad {
            if t == EV_KEY {
                assert!(advertised.contains(&c), "code {c} not advertised");
            }
        }
    }
}
