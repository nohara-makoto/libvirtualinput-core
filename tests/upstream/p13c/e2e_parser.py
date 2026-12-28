#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""P13c E2E result parser / checker (strict).

Parses the FF producer log, the Sunshine harness result file (feedback
queue observations), the raw UHID report log and (for the L3 scenario)
the captured Moonlight plaintext/encrypted payload log, then checks
each scenario against fixed expected values (P11 kernel evidence /
quantized amplitudes -- never derived from the code under test).

Strictness: exact collapsed feedback sequences are compared (kernel
transient zeros are NOT hidden), required producer events must exist,
the harness END count must match the number of feedback records, raw
records must carry monotonic timestamps/controller id/generation, and
no non-zero feedback may appear after the final stop (beyond grace).

Usage: e2e_parser.py SCENARIO PRODUCER_LOG RESULT_TXT [RAW_TXT] [PACKET_TXT]
Exit status 0 = PASS, 1 = FAIL. Prints CHECK lines and a VERDICT line.
"""
import re
import struct
import sys

AMP = [
    0, 514, 775, 921, 1096, 1303, 1550, 1843, 2192, 2606, 3100, 3686, 4383,
    5213, 6199, 7372, 7698, 8039, 8395, 8767, 9155, 9560, 9984, 10426, 10887,
    11369, 11873, 12398, 12947, 13520, 14119, 14744, 15067, 15397, 15734,
    16079, 16431, 16790, 17158, 17534, 17918, 18310, 18711, 19121, 19540,
    19967, 20405, 20851, 21308, 21775, 22251, 22739, 23236, 23745, 24265,
    24797, 25340, 25894, 26462, 27041, 27633, 28238, 28856, 29488, 30134,
    30794, 31468, 32157, 32861, 33581, 34316, 35068, 35836, 36620, 37422,
    38242, 39079, 39935, 40809, 41703, 42616, 43549, 44503, 45477, 46473,
    47491, 48531, 49593, 50679, 51789, 52923, 54082, 55266, 56476, 57713,
    58977, 60268, 61588, 62936, 64315, 65535,
]

A40000 = 40809
A30000 = 30134
AGAIN = 20405
TEST_KEY = bytes(range(16))
RUMBLE_TYPE = 0x010B


def decode_frame(rep, off):
    hi_idx = (rep[off + 1] & 0xFE) // 2
    low_val = rep[off + 3]
    if hi_idx >= len(AMP) or not (0x40 <= low_val <= 0x72):
        return None
    lo_idx = (low_val - 0x40) * 2 + (1 if rep[off + 2] & 0x80 else 0)
    if lo_idx >= len(AMP):
        return None
    return AMP[lo_idx], AMP[hi_idx]


def decode_raw_hex(hexstr):
    try:
        rep = bytes.fromhex(hexstr)
    except ValueError:
        return None
    if len(rep) < 10 or rep[0] not in (0x01, 0x10):
        return None
    left = decode_frame(rep, 2)
    right = decode_frame(rep, 6)
    if left is None or right is None:
        return None
    return {
        "components": (left[0], left[1], right[0], right[1]),
        "legacy": (max(left), max(right)),
        "bands": (max(left[0], right[0]), max(left[1], right[1])),
    }


def parse_producer(path):
    events = []
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return events
    for line in lines:
        parts = line.split()
        if not parts:
            continue
        kind = parts[0]
        try:
            if kind == "UPLOAD" and len(parts) >= 6:
                events.append(("UPLOAD", int(parts[-1]),
                               {"id": int(parts[1]), "strong": int(parts[2]),
                                "weak": int(parts[3]), "length": int(parts[4])}))
            elif kind in ("PLAY", "STOP", "ERASE") and len(parts) >= 3:
                events.append((kind, int(parts[-1]), {"id": int(parts[1])}))
            elif kind == "GAIN" and len(parts) >= 3:
                events.append(("GAIN", int(parts[-1]), {"value": int(parts[1])}))
            elif kind in ("CLOSE", "KILL") and len(parts) >= 2:
                events.append((kind, int(parts[-1]), {}))
        except ValueError:
            continue
    return events


def parse_result(path):
    fb = []
    regen_t = None
    allocs = []
    end_seen = False
    end_count = None
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return fb, regen_t, allocs, end_seen, end_count
    for line in lines:
        parts = line.split()
        if not parts:
            continue
        try:
            if parts[0] == "FB" and len(parts) >= 5:
                fb.append((int(parts[1]), int(parts[2]), int(parts[3]), int(parts[4])))
            elif parts[0] == "REGEN" and len(parts) >= 2:
                regen_t = int(parts[1])
            elif parts[0] == "ALLOC" and len(parts) >= 4:
                allocs.append((int(parts[1]), int(parts[2]), int(parts[3])))
            elif parts[0] == "END":
                end_seen = True
                if len(parts) >= 3:
                    end_count = int(parts[2])
        except ValueError:
            continue
    return fb, regen_t, allocs, end_seen, end_count


RAW_RE = re.compile(
    r"RAW t=(\d+) id=(\d+) gen=(\d+) low=(\d+) high=(\d+) hex=([0-9a-fA-F]*)")


def parse_raw(path):
    raws = []
    if not path:
        return raws
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return raws
    for line in lines:
        m = RAW_RE.match(line)
        if m:
            t, pid, gen, lo, hi, hx = m.groups()
            raws.append({"t": int(t), "id": int(pid), "gen": int(gen),
                         "low": int(lo), "high": int(hi), "hex": hx,
                         "decoded": decode_raw_hex(hx)})
    return raws


def parse_packets(path):
    plains, pkts = [], []
    if not path:
        return plains, pkts
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return plains, pkts
    for line in lines:
        if line.startswith("PLAIN") and len(line) > 5:
            try:
                plains.append(bytes.fromhex(line[5:]))
            except ValueError:
                plains.append(b"")
        elif line.startswith("PKT") and len(line) > 3:
            try:
                pkts.append(bytes.fromhex(line[3:]))
            except ValueError:
                pkts.append(b"")
    return plains, pkts


class Checker:
    def __init__(self):
        self.failures = []

    def check(self, cond, label, detail=""):
        print(f"CHECK {label} {'ok' if cond else 'FAIL'} {detail}")
        if not cond:
            self.failures.append(label)


def collapsed(seq):
    out = []
    for v in seq:
        if not out or out[-1] != v:
            out.append(v)
    return out


def req_time(c, events, kind, label, occurrence=0):
    seen = [t for k, t, _ in events if k == kind]
    if len(seen) <= occurrence:
        c.check(False, f"missing-producer-event-{label}", f"{kind}#{occurrence} absent")
        return None
    return seen[occurrence]


def check_common(c, fb, events, end_seen, end_count, regen_t=None):
    c.check(end_seen, "result-complete-end-marker")
    c.check(end_count is not None and end_count == len(fb),
            "end-count-matches-fb", f"end={end_count} fb={len(fb)}")
    c.check(len(fb) > 0, "fb-present", f"count={len(fb)}")
    times = [t for t, _, _, _ in fb]
    c.check(times == sorted(times), "fb-time-monotonic")
    by_id = {}
    for t, pid, lo, hi in fb:
        # A device regeneration legitimately breaks consecutiveness: the
        # same value may be reported again by the new device generation.
        segment = 0 if (regen_t is None or t < regen_t) else 1
        by_id.setdefault((pid, segment), []).append((lo, hi))
    dup = any(seq[i] == seq[i - 1] for seq in by_id.values() for i in range(1, len(seq)))
    c.check(not dup, "fb-no-consecutive-duplicates")
    c.check(all(0 <= lo <= 65535 and 0 <= hi <= 65535 for lo, hi in
                [(lo, hi) for _, _, lo, hi in fb]), "fb-values-in-range")
    first_play = next((t for k, t, _ in events if k == "PLAY"), None)
    if first_play is not None and fb:
        c.check(fb[0][0] >= first_play - 100, "fb-not-before-first-play",
                f"first_fb={fb[0][0]} first_play={first_play}")


def check_raw(c, raws, fb, mode):
    if raws is None:
        c.check(False, "raw-present", "raw log required for this scenario")
        return
    c.check(len(raws) > 0, "raw-present", f"count={len(raws)}")
    ts = [r["t"] for r in raws]
    c.check(ts == sorted(ts), "raw-time-monotonic")
    c.check(all(r["decoded"] is not None for r in raws), "raw-decodable")
    c.check(all(r["decoded"] and r["decoded"]["bands"] == (r["low"], r["high"]) for r in raws),
            "raw-bands-match-output-low-high")
    fb_ids = {pid for _, pid, _, _ in fb}
    c.check(all(r["id"] in fb_ids for r in raws), "raw-ids-match-fb")
    if mode == "evdev":
        raw_seq = collapsed([r["decoded"]["legacy"] for r in raws if r["decoded"]])
        fb_seq = collapsed([(lo, hi) for _, _, lo, hi in fb])
        c.check(raw_seq == fb_seq, "raw-legacy-matches-fb-exact",
                f"raw={raw_seq} fb={fb_seq}")


def expect_exact(c, fb, expected, label="exact-sequence"):
    vals = collapsed([(lo, hi) for _, _, lo, hi in fb])
    c.check(vals == expected, label, f"expected={expected} got={vals}")
    return vals


def expect_zero_at(c, fb, t_from, t_to, label):
    zeros = [t for t, _, lo, hi in fb if (lo, hi) == (0, 0) and t_from <= t <= t_to]
    c.check(bool(zeros), label, f"window=[{t_from},{t_to}] zeros={[t for t, _, lo, hi in fb if (lo, hi) == (0, 0)]}")
    return zeros


def check_l3(c, packets_path, fb):
    plains, pkts = parse_packets(packets_path)
    c.check(len(plains) > 0, "l3-plain-present", f"count={len(plains)}")
    c.check(len(plains) == len(pkts), "l3-plain-pkt-paired", f"plain={len(plains)} pkt={len(pkts)}")
    # Each PLAIN is a control_rumble_t (14 bytes): header v2 (type u16,
    # payloadLength u16), useless u32, id/low/high u16. Fields id/low/high
    # are stored little-endian by production code.
    fb_vals = [(pid, lo, hi) for _, pid, lo, hi in fb]
    plain_vals = []
    fmt_ok = True
    for p in plains:
        if len(p) != 14:
            fmt_ok = False
            continue
        typ, plen = struct.unpack_from("<HH", p, 0)
        useless, pid, lo, hi = struct.unpack_from("<IHHH", p, 4)
        if typ != RUMBLE_TYPE or plen != 10 or useless != 0xC0FFEE:
            fmt_ok = False
        plain_vals.append((pid, lo, hi))
    c.check(fmt_ok, "l3-plain-format", "type=0x010b len=10 useless=0xC0FFEE")
    c.check(plain_vals == fb_vals, "l3-plain-matches-fb",
            f"plain={plain_vals} fb={fb_vals}")
    # Encrypted packets: header (type u16=1, len u16, seq u32), then
    # AES-256?/128-GCM ciphertext+tag. Verify structure, seq increment
    # and decrypt with the fixed test key to the captured plaintext.
    enc_ok = True
    dec_ok = True
    try:
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        aesgcm = AESGCM(TEST_KEY)
    except Exception:
        aesgcm = None
        enc_ok = False
    for i, pkt in enumerate(pkts):
        if len(pkt) < 8:
            enc_ok = False
            continue
        typ, plen, seq = struct.unpack_from("<HHI", pkt, 0)
        if typ != 0x0001 or seq != i:
            enc_ok = False
        body = pkt[8:]
        if plen != len(body) + 4:
            enc_ok = False
        if aesgcm is not None and i < len(plains):
            iv = struct.pack("<I", seq) + b"\x00" * 6 + b"HC"
            # Sunshine's GCM tagged layout is [tag(16)][ciphertext]:
            # rearrange to the [ciphertext][tag] order AESGCM expects.
            rearranged = body[16:] + body[:16]
            try:
                dec = aesgcm.decrypt(iv, rearranged, None)
            except Exception:
                dec_ok = False
                continue
            if dec != plains[i]:
                dec_ok = False
    c.check(enc_ok, "l3-pkt-structure", "type=1 seq-increment length-consistent")
    c.check(dec_ok and aesgcm is not None, "l3-pkt-decrypts-to-plain")


def main():
    if len(sys.argv) < 4:
        print("usage: e2e_parser.py SCENARIO PRODUCER_LOG RESULT_TXT [RAW_TXT] [PACKET_TXT]", file=sys.stderr)
        return 2
    scenario = sys.argv[1]
    events = parse_producer(sys.argv[2])
    fb, regen_t, allocs, end_seen, end_count = parse_result(sys.argv[3])
    raws = parse_raw(sys.argv[4]) if len(sys.argv) > 4 else None
    packets_path = sys.argv[5] if len(sys.argv) > 5 else None
    c = Checker()
    check_common(c, fb, events, end_seen, end_count, regen_t)

    if scenario == "seq_evdev":
        expect_exact(c, fb, [(A40000, 0), (A40000, A40000), (0, A40000),
                             (A40000, A40000), (A40000, 0), (0, 0)])
        check_raw(c, raws, fb, "evdev")
        tstop = req_time(c, events, "STOP", "final-stop", 2)
        if tstop is not None:
            expect_zero_at(c, fb, tstop - 100, tstop + 1500, "final-zero-after-stop")
    elif scenario == "seq_rl_evdev":
        expect_exact(c, fb, [(0, A40000), (A40000, A40000), (A40000, 0),
                             (A40000, A40000), (0, A40000), (0, 0)])
        check_raw(c, raws, fb, "evdev")
        tstop = req_time(c, events, "STOP", "final-stop", 2)
        if tstop is not None:
            expect_zero_at(c, fb, tstop - 100, tstop + 1500, "final-zero-after-stop")
    elif scenario == "seq_baseline":
        expect_exact(c, fb, [(A40000, A40000), (0, 0)], "baseline-collapse-sequence")
        check_raw(c, raws, fb, "bands")
    elif scenario == "seq_default":
        expect_exact(c, fb, [(A40000, A40000), (0, 0)], "default-sequence-matches-baseline")
    elif scenario == "asym_evdev":
        expect_exact(c, fb, [(A40000, A30000), (0, 0)])
        check_raw(c, raws, fb, "evdev")
        tstop = req_time(c, events, "STOP", "stop", 0)
        if tstop is not None:
            expect_zero_at(c, fb, tstop - 100, tstop + 1500, "zero-after-stop")
    elif scenario == "gain_evdev":
        expect_exact(c, fb, [(A40000, 0), (AGAIN, 0), (0, 0)])
        gt = req_time(c, events, "GAIN", "gain")
        gained = [t for t, _, lo, hi in fb if (lo, hi) == (AGAIN, 0)]
        c.check(gt is not None and bool(gained) and gained[0] >= gt - 100,
                "gain-applied-after-gain-event", f"gain_t={gt} fb_t={gained[:1]}")
    elif scenario == "explicit_stop_evdev":
        expect_exact(c, fb, [(A40000, 0), (0, 0)])
        tstop = req_time(c, events, "STOP", "explicit-stop", 0)
        terase = req_time(c, events, "ERASE", "erase-after-stop", 0)
        if tstop is not None:
            zeros = expect_zero_at(c, fb, tstop - 100, tstop + 1000, "zero-after-explicit-stop")
            if terase is not None and zeros:
                c.check(zeros[0] < terase, "zero-before-erase",
                        f"zero={zeros[0]} erase={terase}")
    elif scenario == "restart_evdev":
        expect_exact(c, fb, [(A40000, 0), (0, 0), (A40000, 0), (0, 0)])
        check_raw(c, raws, fb, "evdev")
    elif scenario == "erase_evdev":
        expect_exact(c, fb, [(A40000, 0), (0, 0)])
        terase = req_time(c, events, "ERASE", "erase", 0)
        if terase is not None:
            expect_zero_at(c, fb, terase - 100, terase + 1000, "zero-after-erase")
    elif scenario == "close_evdev":
        expect_exact(c, fb, [(A40000, 0), (0, 0)])
        tclose = req_time(c, events, "CLOSE", "close", 0)
        if tclose is not None:
            expect_zero_at(c, fb, tclose - 100, tclose + 1000, "zero-after-close")
    elif scenario == "kill_evdev":
        expect_exact(c, fb, [(A40000, 0), (0, 0)])
        tkill = req_time(c, events, "KILL", "kill", 0)
        if tkill is not None:
            expect_zero_at(c, fb, tkill - 100, tkill + 1500, "zero-after-kill")
    elif scenario == "natural_evdev":
        expect_exact(c, fb, [(A40000, 0), (0, 0)])
        tplay = req_time(c, events, "PLAY", "play", 0)
        tclose = req_time(c, events, "CLOSE", "close", 0)
        zeros = [t for t, _, lo, hi in fb if (lo, hi) == (0, 0)]
        ok = tplay is not None and bool(zeros) and tplay + 200 <= zeros[0] <= tplay + 1200 \
            and (tclose is None or zeros[0] < tclose)
        c.check(ok, "natural-expiry-zero-before-close",
                f"play={tplay} zeros={zeros[:2]} close={tclose}")
    elif scenario == "multi_evdev":
        by_id = {}
        for _, pid, lo, hi in fb:
            by_id.setdefault(pid, []).append((lo, hi))
        c.check(set(by_id.keys()) == {3, 4}, "multi-ids", f"ids={sorted(by_id)}")
        if 3 in by_id:
            c.check(collapsed(by_id[3]) == [(A40000, 0), (0, 0)], "multi-pad3-left", f"got={collapsed(by_id[3])}")
        if 4 in by_id:
            c.check(collapsed(by_id[4]) == [(0, A40000), (0, 0)], "multi-pad4-right", f"got={collapsed(by_id[4])}")
    elif scenario == "regen_evdev":
        c.check(regen_t is not None, "regen-occurred", f"regen_t={regen_t}")
        if regen_t is not None:
            before = [(lo, hi) for t, _, lo, hi in fb if t < regen_t]
            after = [(lo, hi) for t, _, lo, hi in fb if t >= regen_t]
            c.check(collapsed(before) == [(A40000, 0), (0, 0)], "regen-before-sequence", f"got={collapsed(before)}")
            c.check(collapsed(after) == [(A40000, 0), (0, 0)], "regen-after-sequence", f"got={collapsed(after)}")
            if raws:
                gens_before = {r["gen"] for r in raws if r["t"] < regen_t}
                gens_after = {r["gen"] for r in raws if r["t"] >= regen_t}
                c.check(bool(gens_before) and bool(gens_after) and gens_before.isdisjoint(gens_after),
                        "regen-generation-changed", f"before={sorted(gens_before)} after={sorted(gens_after)}")
    elif scenario == "delete_race_evdev":
        c.check(regen_t is not None, "regen-occurred", f"regen_t={regen_t}")
        if regen_t is not None:
            after = [(lo, hi) for t, _, lo, hi in fb if t >= regen_t]
            c.check((A40000, 0) in collapsed(after), "delete-race-post-device-works",
                    f"after={collapsed(after)}")
            # Scope limit (documented): no feedback may appear between the
            # regeneration and the new device's first PLAY -- that would be
            # a stale notification from the deleted generation. (A refire
            # of the old timer after the new PLAY cannot be distinguished
            # from the new device's own report by value alone.)
            plays = [t for k, t, _ in events if k == "PLAY"]
            residual = [x for x in fb if regen_t <= x[0] and (len(plays) < 2 or x[0] < plays[1])]
            c.check(not residual, "delete-race-no-stale-feedback",
                    f"residual={residual} plays={plays}")
    elif scenario == "l3_seq_baseline":
        expect_exact(c, fb, [(A40000, A40000), (0, 0)], "l3-baseline-sequence")
        check_l3(c, packets_path, fb)
    elif scenario == "l3_seq_default":
        expect_exact(c, fb, [(A40000, A40000), (0, 0)], "l3-default-sequence")
        check_l3(c, packets_path, fb)
    elif scenario == "ds_asym":
        # PlayStation FF quantization (both DS5 and DS4):
        # strong 40000 -> byte 156 -> decode 40092; weak 30000 -> 117 -> 30069.
        expect_exact(c, fb, [(40092, 30069), (0, 0)], "ds-asym-quantized")
        tstop = req_time(c, events, "STOP", "stop", 0)
        if tstop is not None:
            expect_zero_at(c, fb, tstop - 100, tstop + 1500, "zero-after-stop")
    elif scenario == "ds5_single":
        # PlayStation FF quantization: byte = magnitude/256, libvirtualhid
        # decode scales byte*257, so 40000 -> 40092 (kernel-faithful).
        expect_exact(c, fb, [(40092, 0), (0, 0)], "ds-single-quantized")
    elif scenario == "multi_ps_evdev":
        # DS5 (slot0/id3) left-only + DS4 (slot1/id4) right-only, both
        # PlayStation-quantized (40092). State must be independent.
        by_id = {}
        for _, pid, lo, hi in fb:
            by_id.setdefault(pid, []).append((lo, hi))
        c.check(set(by_id.keys()) == {3, 4}, "multi-ps-ids", f"ids={sorted(by_id)}")
        if 3 in by_id:
            c.check(collapsed(by_id[3]) == [(40092, 0), (0, 0)], "multi-ps-pad3-ds5-left", f"got={collapsed(by_id[3])}")
        if 4 in by_id:
            c.check(collapsed(by_id[4]) == [(0, 40092), (0, 0)], "multi-ps-pad4-ds4-right", f"got={collapsed(by_id[4])}")
    elif scenario == "multi_mixed_evdev":
        # DS5 (slot0/id3) left-only + Switch Pro (slot1/id4) right-only in
        # evdev mode: different quantization per profile, independent state.
        by_id = {}
        for _, pid, lo, hi in fb:
            by_id.setdefault(pid, []).append((lo, hi))
        c.check(set(by_id.keys()) == {3, 4}, "multi-mixed-ids", f"ids={sorted(by_id)}")
        if 3 in by_id:
            c.check(collapsed(by_id[3]) == [(40092, 0), (0, 0)], "multi-mixed-pad3-ds5-left", f"got={collapsed(by_id[3])}")
        if 4 in by_id:
            c.check(collapsed(by_id[4]) == [(0, 40809), (0, 0)], "multi-mixed-pad4-switch-right", f"got={collapsed(by_id[4])}")
    elif scenario == "x360_single":
        expect_exact(c, fb, [(40000, 0), (0, 0)], "x360-unchanged-magnitudes")
    elif scenario == "l3_seq_evdev":
        expect_exact(c, fb, [(A40000, 0), (A40000, A40000), (0, A40000),
                             (A40000, A40000), (A40000, 0), (0, 0)])
        check_raw(c, raws, fb, "evdev")
        check_l3(c, packets_path, fb)
    else:
        c.check(False, "unknown-scenario", scenario)

    if c.failures:
        print("VERDICT=FAIL")
        print(f"FAILURES={','.join(c.failures)}")
        return 1
    print("VERDICT=PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
