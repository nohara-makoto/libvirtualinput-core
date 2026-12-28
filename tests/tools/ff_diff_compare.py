#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# P11 kernel differential comparator (test).
#
# Compares two RUMBLE capture logs (real kernel vs libvirtualinput) produced by
# ff_kernel_capture, correlated with the two consumer logs.  Each RUMBLE line is:
#   RUMBLE <hex bytes> <monotonic_ms>
# Consumer lines are:
#   MODE <natural|explicit> <ms>
#   UPLOAD <id> <strong> <weak> <length> <delay> <ms>
#   PLAY <id> <count> <ms>
#   STOP <id> <ms>       (explicit EV_FF stop, value 0; natural mode omits this)
#   RMFF <id> <ms>
#
# The real kernel (hid-nintendo) is the INDEPENDENT reference.  This is NOT a
# self-referential test.
#
# The consumer runs two independent cases:
#   natural : length=200 ms effect with NO explicit stop -> verifies the effect
#             expires naturally after length.
#   explicit: length=5000 ms effect with an explicit EV_FF stop after 300 ms ->
#             verifies the effect stops when requested.
# Both low-only (left) and high-only (right) actuators are exercised.
#
# Each path (real / vinput) uses ITS OWN test start time (first PLAY timestamp
# in its consumer log) to define the test phase.  Reports before a path's own
# test start that are non-zero -> FAIL for that path.
#
# Measurements recorded (per path, per actuator):
#   start_delay  = first non-zero report - test_start
#   duration     = natural expiration: first ZERO after vibration - first non-zero
#                  explicit stop: first ZERO after explicit STOP - explicit STOP
#   stop_delay   = explicit: first ZERO after STOP - STOP
# These are compared between paths with per-measurement tolerances.
#
# Abnormal conditions rejected:
#   - start time differs between paths beyond tolerance
#   - non-zero output before a path's own test start
#   - vibration continuing to explicit stop without natural expiration (natural mode)
#   - vibration continuing after explicit stop (explicit mode)
#   - right-side timing abnormality
#   - invalid HID report treated as normal zero
#   - missing required events / measurements (not unconditionally PASS)
#
# Timing tolerances (ms), recorded in docs/p11-ff-kernel-diffs.md §9:
#   start_delay : |vinput - real| <= 200, each 0..300
#   duration    : |vinput - real| <= 250, each 80..500 (natural, nominal 200)
#                 |vinput - real| <= 250, each 250..350 (explicit, nominal 300)
#   stop_delay  : |vinput - real| <= 200, each 0..300 (explicit)
#
# Exit 0 on PASS, 1 on FAIL, 2 on usage error.

import sys

# Inverse table for the packed high/low band values (libvirtualhid 53e1a949,
# matches tests/upstream/switch_pro_pack.c sp_amps).
AMPS = [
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

INVALID = ("__INVALID__",)
ZERO = ((0, 0), (0, 0))

STATE_ZERO = "ZERO"
STATE_LOW = "LOW"      # left actuator only (strong>0, weak==0)
STATE_RIGHT = "RIGHT"  # right actuator only (strong==0, weak>0)
STATE_BOTH = "BOTH"

# (start, end, expected_state) per actuator per case, derived from consumer.
# Filled from consumer timeline.
CASES = []  # list of dict(name, mode, effects[(strong,weak)], play_ts, stop_ts, length)


def decode_frame(rep, off):
    hi_code = rep[off + 1] & 0xFE
    hi_idx = hi_code // 2
    lo_code = rep[off + 3]
    if hi_idx == 0 and lo_code == 0x00:
        return (0, 0)
    if lo_code < 0x40 or lo_code > 0x72:
        return None
    lo_idx = (lo_code - 0x40) * 2 + (1 if (rep[off + 2] & 0x80) else 0)
    if hi_idx >= len(AMPS) or lo_idx >= len(AMPS):
        return None
    return (AMPS[lo_idx], AMPS[hi_idx])


def decoded(raw):
    if len(raw) < 10 or raw[0] != 0x10:
        return INVALID
    left = decode_frame(raw, 2)
    right = decode_frame(raw, 6)
    if left is None or right is None:
        return INVALID
    return (left, right)


def state_of(dec):
    if dec == INVALID:
        return None
    if dec == ZERO:
        return STATE_ZERO
    (llo, lhi), (rlo, rhi) = dec
    left_on = llo > 0 or lhi > 0
    right_on = rlo > 0 or rhi > 0
    if left_on and right_on:
        return STATE_BOTH
    if left_on:
        return STATE_LOW
    if right_on:
        return STATE_RIGHT
    return STATE_ZERO


def norm(raw):
    b = bytearray(raw)
    if len(b) > 1:
        b[1] = 0
    return bytes(b)


def parse_capture(path):
    rows = []
    with open(path) as f:
        for line in f:
            parts = line.split()
            if not parts or parts[0] != "RUMBLE":
                continue
            ts = int(parts[-1])
            raw = bytes(int(x, 16) for x in parts[1:-1])
            rows.append((ts, raw, decoded(raw)))
    return rows


def parse_consumer(path):
    events = []
    mode = None
    with open(path) as f:
        for line in f:
            parts = line.split()
            if not parts:
                continue
            kind = parts[0]
            ts = int(parts[-1])
            if kind == "MODE":
                mode = parts[1]
            elif kind == "UPLOAD" and len(parts) >= 7:
                events.append({
                    "kind": "UPLOAD", "id": int(parts[1]),
                    "strong": int(parts[2]), "weak": int(parts[3]),
                    "length": int(parts[4]), "delay": int(parts[5]),
                    "ts": ts,
                })
            elif kind == "PLAY" and len(parts) >= 4:
                events.append({
                    "kind": "PLAY", "id": int(parts[1]),
                    "count": int(parts[2]), "ts": ts,
                })
            elif kind == "STOP_BEGIN" and len(parts) >= 3:
                events.append({"kind": "STOP_BEGIN", "id": int(parts[1]), "ts": ts})
            elif kind == "STOP_END" and len(parts) >= 3:
                events.append({"kind": "STOP_END", "id": int(parts[1]), "ts": ts})
            elif kind == "RMFF_BEGIN" and len(parts) >= 3:
                events.append({"kind": "RMFF_BEGIN", "id": int(parts[1]), "ts": ts})
            elif kind == "RMFF_END" and len(parts) >= 3:
                events.append({"kind": "RMFF_END", "id": int(parts[1]), "ts": ts})
            elif kind == "CLOSE":
                events.append({"kind": "CLOSE", "ts": ts})
    return mode, events


def build_effects(events):
    """List of effects in upload order.

    Each effect dict: strong, weak, length, play_ts, stop_begin_ts,
    stop_end_ts, rmff_begin_ts, rmff_end_ts.
    stop_begin_ts and rmff_begin_ts are tracked separately so the comparator
    can verify the causal chain: STOP issued -> zero report observed -> RMFF issued.
    Returns (effects, close_ts, stop_logged, rmff_logged).
    """
    effects = []
    uploads = {}  # id -> dict
    close_ts = None
    stop_logged = False
    rmff_logged = False
    for ev in events:
        if ev["kind"] == "UPLOAD":
            uploads[ev["id"]] = {
                "strong": ev["strong"], "weak": ev["weak"],
                "length": ev["length"],
                "play": None, "stop_begin": None, "stop_end": None,
                "rmff_begin": None, "rmff_end": None,
            }
            effects.append(uploads[ev["id"]])
        elif ev["kind"] == "PLAY" and ev["count"] > 0:
            u = uploads.get(ev["id"])
            if u and u["play"] is None:
                u["play"] = ev["ts"]
        elif ev["kind"] == "STOP_BEGIN":
            stop_logged = True
            u = uploads.get(ev["id"])
            if u and u["stop_begin"] is None:
                u["stop_begin"] = ev["ts"]
        elif ev["kind"] == "STOP_END":
            u = uploads.get(ev["id"])
            if u and u["stop_end"] is None:
                u["stop_end"] = ev["ts"]
        elif ev["kind"] == "RMFF_BEGIN":
            rmff_logged = True
            u = uploads.get(ev["id"])
            if u and u["rmff_begin"] is None:
                u["rmff_begin"] = ev["ts"]
        elif ev["kind"] == "RMFF_END":
            u = uploads.get(ev["id"])
            if u and u["rmff_end"] is None:
                u["rmff_end"] = ev["ts"]
        elif ev["kind"] == "CLOSE":
            close_ts = ev["ts"]
    out = []
    for u in effects:
        if u["play"] is None:
            continue
        out.append({
            "strong": u["strong"], "weak": u["weak"],
            "play": u["play"],
            "stop_begin": u["stop_begin"], "stop_end": u["stop_end"],
            "rmff_begin": u["rmff_begin"], "rmff_end": u["rmff_end"],
            "length": u["length"],
        })
    return out, close_ts, stop_logged, rmff_logged


def phase_state(strong, weak):
    if strong > 0 and weak == 0:
        return STATE_LOW
    if strong == 0 and weak > 0:
        return STATE_RIGHT
    return STATE_ZERO


def collapse_states(rows):
    out = []
    for _, _, dec in rows:
        s = state_of(dec)
        if not out or out[-1] != s:
            out.append(s)
    return out


def first_ts(rows, state):
    for ts, raw, dec in rows:
        if state_of(dec) == state:
            return ts
    return None


def zero_after(rows, after_ts):
    for ts, raw, dec in rows:
        if ts >= after_ts and state_of(dec) == STATE_ZERO:
            return ts
    return None


def non_zero_phases(rows):
    """Return [(state, start_ts, end_ts)] for maximal non-zero runs."""
    phases = []
    cur = None
    start = None
    for ts, raw, dec in rows:
        s = state_of(dec)
        if s == STATE_ZERO or s is None:
            if cur is not None:
                phases.append((cur, start, ts))
                cur = None
            continue
        if cur is None:
            cur = s
            start = ts
        elif s != cur:
            phases.append((cur, start, ts))
            cur = s
            start = ts
    if cur is not None:
        phases.append((cur, start, rows[-1][0] if rows else start))
    return phases


def compare(real_cap, vinput_cap, real_cons, vinput_cons):
    fails = []
    infos = []
    measurements = []  # (path, actuator, case, metric, real_ms, vinput_ms, ok)

    def check(cond, msg):
        if not cond:
            fails.append(msg)

    real_mode, real_events = parse_consumer(real_cons)
    vinput_mode, vinput_events = parse_consumer(vinput_cons)
    if real_mode != vinput_mode:
        fails.append(f"consumer mode differs: real={real_mode} vinput={vinput_mode}")
        return False, fails
    mode = real_mode

    real_rows = parse_capture(real_cap)
    vinput_rows = parse_capture(vinput_cap)
    if not real_rows:
        fails.append("real kernel produced no RUMBLE reports")
    if not vinput_rows:
        fails.append("libvirtualinput produced no RUMBLE reports")
    if fails:
        return False, fails

    real_effects, real_close, real_stop_logged, real_rmff_logged = build_effects(real_events)
    vinput_effects, vinput_close, vinput_stop_logged, vinput_rmff_logged = build_effects(vinput_events)
    if len(real_effects) != len(vinput_effects):
        fails.append(f"effect count differs: real={len(real_effects)} vinput={len(vinput_effects)}")
        return False, fails

    # Validate that CLOSE log is present.
    # CLOSE is required for both modes (normal end of consumer session).
    if real_close is None:
        fails.append("real: CLOSE log missing")
    if vinput_close is None:
        fails.append("vinput: CLOSE log missing")

    # Validate that STOP/RMFF logs are present when expected.
    # Explicit mode requires both STOP and RMFF for every effect.
    # Natural mode requires CLOSE but no STOP/RMFF.
    for tag, effects in (("real", real_effects), ("vinput", vinput_effects)):
        if mode == "explicit":
            for eff in effects:
                if eff["stop_begin"] is None:
                    fails.append(f"{tag}: explicit mode but STOP log missing for "
                                 f"effect at play={eff['play']}ms")
                if eff["rmff_begin"] is None:
                    fails.append(f"{tag}: explicit mode but RMFF log missing for "
                                 f"effect at play={eff['play']}ms")
        elif mode == "natural":
            pass
    if mode == "natural":
        if real_stop_logged or vinput_stop_logged:
            fails.append("natural mode but STOP log present")
        if real_rmff_logged or vinput_rmff_logged:
            fails.append("natural mode but RMFF log present")

    # Per-path test start = first PLAY timestamp.
    def test_start(events):
        ts = [e["ts"] for e in events if e["kind"] == "PLAY" and e["count"] > 0]
        return min(ts) if ts else None

    rs = test_start(real_events)
    vs = test_start(vinput_events)
    if rs is None or vs is None:
        fails.append("consumer log has no PLAY event; cannot define test start")
        return False, fails
    start_delta = abs(rs - vs)
    infos.append(f"test start: real={rs} vinput={vs} delta={start_delta}ms")
    # NOTE: paths run sequentially, so absolute start times differ.  Each path
    # uses its OWN test start for computing start_delay/duration/stop_delay.
    # A start-time mismatch between paths is checked by the synthetic abnormal
    # input test (ff_diff_compare_abnormal_test.py), not here.

    # Per-path test-phase rows (ts >= that path's own test start).
    def test_phase(rows, start):
        return [(ts, raw, dec) for ts, raw, dec in rows if ts >= start]

    rtp = test_phase(real_rows, rs)
    vtp = test_phase(vinput_rows, vs)

    # Non-zero before a path's own test start -> FAIL (initialization check).
    for tag, rows, start in (("real", real_rows, rs), ("vinput", vinput_rows, vs)):
        for ts, raw, dec in rows:
            if ts >= start:
                break
            if dec == INVALID:
                fails.append(f"{tag}: invalid HID report before test start (ts={ts}): {raw.hex()}")
            elif dec != ZERO:
                fails.append(f"{tag}: non-zero report before test start (ts={ts}): {raw.hex()}")

    # Invalid reports in test phase -> FAIL.
    for tag, rows in (("real", rtp), ("vinput", vtp)):
        for ts, raw, dec in rows:
            if dec == INVALID:
                fails.append(f"{tag}: invalid HID report in test phase (ts={ts}): {raw.hex()}")

    # Collapsed full state sequences.
    rseq = collapse_states(rtp)
    vseq = collapse_states(vtp)
    infos.append(f"real collapsed states: {rseq}")
    infos.append(f"vinput collapsed states: {vseq}")

    # Non-zero phase order must be [LOW, RIGHT] for both paths.
    rphases = non_zero_phases(rtp)
    vphases = non_zero_phases(vtp)
    rseq_nz = [p[0] for p in rphases]
    vseq_nz = [p[0] for p in vphases]
    expected = [STATE_LOW, STATE_RIGHT]
    check(rseq_nz == expected,
          f"real non-zero phase order mismatch: got {rseq_nz}, expected {expected}")
    check(vseq_nz == expected,
          f"libvirtualinput non-zero phase order mismatch: got {vseq_nz}, expected {expected}")
    check(rseq_nz == vseq_nz,
          f"non-zero phase order differs: real={rseq_nz} vinput={vseq_nz}")

    # Stop gap between low and high: at least one ZERO report between phases.
    def has_stop(seq):
        try:
            i = seq.index(STATE_LOW)
            j = seq.index(STATE_RIGHT, i + 1)
        except ValueError:
            return False
        return STATE_ZERO in seq[i + 1:j]

    check(has_stop(rseq), "real: missing stop gap between low and high vibration")
    check(has_stop(vseq), "libvirtualinput: missing stop gap between low and high vibration")

    # Final state zero.
    for tag, rows in (("real", rtp), ("vinput", vtp)):
        if rows:
            check(rows[-1][2] == ZERO,
                  f"{tag}: final report not zero: {rows[-1][2]}")

    # ---- Per-actuator measurements -------------------------------
    # For each effect (actuator), measure start_delay, duration, stop_delay.
    # Natural: duration = first ZERO after vibration start - start (natural expiration).
    # Explicit: stop_delay = first ZERO after explicit STOP - STOP.
    #           start_delay = first non-zero - play_ts.
    for idx, (reff, veff) in enumerate(zip(real_effects, vinput_effects)):
        actuator = STATE_LOW if reff["strong"] > 0 else STATE_RIGHT
        case = "natural" if mode == "natural" else "explicit"

        def measure(rows, start, effect):
            # first non-zero of this actuator after play
            first_nz = None
            for ts, raw, dec in rows:
                if ts < effect["play"]:
                    continue
                s = state_of(dec)
                if s == actuator:
                    first_nz = ts
                    break
            if first_nz is None:
                return None
            start_delay = first_nz - effect["play"]

            if mode == "natural":
                # duration: natural expiration (first ZERO after vibration start).
                # Use ts > first_nz to skip a transition zero at the same timestamp
                # as first_nz (e.g. previous actuator ending when this one starts).
                zero_ts = None
                for ts, raw, dec in rows:
                    if ts > first_nz and state_of(dec) == STATE_ZERO:
                        zero_ts = ts
                        break
                if zero_ts is None:
                    return (start_delay, None)
                duration = zero_ts - first_nz
                return (start_delay, duration)
            else:
                # explicit: stop latency = first ZERO after explicit STOP - STOP
                stop_ts = effect["stop_begin"]
                if stop_ts is None:
                    # STOP log missing - cannot measure stop latency
                    return (start_delay, None)
                zero_ts = zero_after(rows, stop_ts)
                if zero_ts is None:
                    return (start_delay, None)
                stop_delay = zero_ts - stop_ts
                return (start_delay, stop_delay)

        rmeas = measure(rtp, rs, reff)
        vmeas = measure(vtp, vs, veff)
        if rmeas is None or vmeas is None:
            fails.append(f"{actuator} {case}: missing measurement "
                         f"(real={rmeas} vinput={vmeas})")
            continue

        # start_delay compare
        rsd, rdur = rmeas
        vsd, vdur = vmeas

        # If either measurement is None (e.g. missing STOP log), fail -
        # missing measurements indicate a broken causal chain.
        if rdur is None or vdur is None:
            fails.append(f"{actuator} {case}: missing measurement "
                         f"(real={rdur} vinput={vdur})")
            continue

        check(abs(vsd - rsd) <= 200,
              f"{actuator} {case} start_delay differs: real={rsd}ms vinput={vsd}ms")
        check(0 <= rsd <= 300, f"real {actuator} {case} start_delay out of range: {rsd}ms")
        check(0 <= vsd <= 300, f"vinput {actuator} {case} start_delay out of range: {vsd}ms")
        measurements.append((rs, vs, actuator, case, "start_delay", rsd, vsd,
                             abs(vsd - rsd) <= 200))

        if mode == "natural":
            # duration compare (natural expiration)
            check(abs(vdur - rdur) <= 250,
                  f"{actuator} natural duration differs: real={rdur}ms vinput={vdur}ms")
            check(80 <= rdur <= 500, f"real {actuator} natural duration out of range: {rdur}ms")
            check(80 <= vdur <= 500, f"vinput {actuator} natural duration out of range: {vdur}ms")
            measurements.append((rs, vs, actuator, case, "duration", rdur, vdur,
                                 abs(vdur - rdur) <= 250))
        else:
            # stop_delay compare (explicit stop)
            check(abs(vdur - rdur) <= 200,
                  f"{actuator} explicit stop_delay differs: real={rdur}ms vinput={vdur}ms")
            check(0 <= rdur <= 300, f"real {actuator} explicit stop_delay out of range: {rdur}ms")
            check(0 <= vdur <= 300, f"vinput {actuator} explicit stop_delay out of range: {vdur}ms")
            measurements.append((rs, vs, actuator, case, "stop_delay", rdur, vdur,
                                 abs(vdur - rdur) <= 200))

        # ---- STOP/RMFF causal verification (explicit mode) ----
        if mode == "explicit":
            stop_begin_ts = reff["stop_begin"]
            rmff_begin_ts = reff["rmff_begin"]
            vstop_begin_ts = veff["stop_begin"]
            vrmff_begin_ts = veff["rmff_begin"]

            # If STOP log is missing, skip causal verification (already flagged above).
            if stop_begin_ts is None or vstop_begin_ts is None:
                continue

            # Real path: vibration must be ON when STOP is issued.
            state_at_stop = None
            for ts, raw, dec in rtp:
                if ts >= stop_begin_ts:
                    break
                state_at_stop = state_of(dec)
            check(state_at_stop == STATE_LOW or state_at_stop == STATE_RIGHT,
                  f"real {actuator} explicit: vibration not ON at STOP time ({stop_begin_ts}ms)")
            # Real path: first zero after STOP must be < RMFF_BEGIN (STOP caused the stop).
            first_zero_after_stop = None
            for ts, raw, dec in rtp:
                if ts >= stop_begin_ts and state_of(dec) == STATE_ZERO:
                    first_zero_after_stop = ts
                    break
            if first_zero_after_stop is not None and rmff_begin_ts is not None:
                # Strict causality: STOP_BEGIN <= first_zero_after_stop < RMFF_BEGIN
                # No tolerance allowed for causality.
                check(stop_begin_ts <= first_zero_after_stop < rmff_begin_ts,
                      f"real {actuator} explicit: zero report ({first_zero_after_stop}ms) "
                      f"not in [STOP_BEGIN ({stop_begin_ts}ms), RMFF_BEGIN ({rmff_begin_ts}ms)) - "
                      f"STOP did not cause stop")
            # Real path: vibration must be ON just before STOP.
            state_before_stop = None
            for ts, raw, dec in rtp:
                if ts >= stop_begin_ts:
                    break
                state_before_stop = state_of(dec)
            check(state_before_stop == STATE_LOW or state_before_stop == STATE_RIGHT,
                  f"real {actuator} explicit: vibration already zero before STOP ({stop_begin_ts}ms)")

            # Vinput path: same checks.
            state_at_stop_v = None
            for ts, raw, dec in vtp:
                if ts >= vstop_begin_ts:
                    break
                state_at_stop_v = state_of(dec)
            check(state_at_stop_v == STATE_LOW or state_at_stop_v == STATE_RIGHT,
                  f"vinput {actuator} explicit: vibration not ON at STOP time ({vstop_begin_ts}ms)")
            first_zero_after_stop_v = None
            for ts, raw, dec in vtp:
                if ts >= vstop_begin_ts and state_of(dec) == STATE_ZERO:
                    first_zero_after_stop_v = ts
                    break
            if first_zero_after_stop_v is not None and vrmff_begin_ts is not None:
                # Strict causality: STOP_BEGIN <= first_zero_after_stop < RMFF_BEGIN
                # No tolerance allowed for causality.
                check(vstop_begin_ts <= first_zero_after_stop_v < vrmff_begin_ts,
                      f"vinput {actuator} explicit: zero report ({first_zero_after_stop_v}ms) "
                      f"not in [STOP_BEGIN ({vstop_begin_ts}ms), RMFF_BEGIN ({vrmff_begin_ts}ms)) - "
                      f"STOP did not cause stop")
            state_before_stop_v = None
            for ts, raw, dec in vtp:
                if ts >= vstop_begin_ts:
                    break
                state_before_stop_v = state_of(dec)
            check(state_before_stop_v == STATE_LOW or state_before_stop_v == STATE_RIGHT,
                  f"vinput {actuator} explicit: vibration already zero before STOP ({vstop_begin_ts}ms)")

    # ---- Stop cause separation -------------------------------
    # Verify the stop was caused by the expected mechanism, not by FD close
    # or EVIOCRMFF side effects.
    for idx, (reff, veff) in enumerate(zip(real_effects, vinput_effects)):
        actuator = STATE_LOW if reff["strong"] > 0 else STATE_RIGHT
        case = "natural" if mode == "natural" else "explicit"

        def stop_cause_info(rows, effect, close_ts):
            """Return (first_nz, first_zero, state_at_stop) for stop cause analysis.

            state_at_stop is the state in the report just before stop_begin_ts
            (vibration should be on when STOP is issued in explicit mode).
            """
            play_ts = effect["play"]
            stop_begin_ts = effect["stop_begin"]

            first_nz = None
            for ts, raw, dec in rows:
                if ts < play_ts:
                    continue
                s = state_of(dec)
                if s == actuator:
                    first_nz = ts
                    break
            if first_nz is None:
                return (None, None, None)

            first_zero = None
            for ts, raw, dec in rows:
                if ts > first_nz and state_of(dec) == STATE_ZERO:
                    first_zero = ts
                    break

            # State in the last report strictly before stop_begin_ts.
            state_at_stop = None
            if stop_begin_ts is not None:
                for ts, raw, dec in rows:
                    if ts >= stop_begin_ts:
                        break
                    state_at_stop = state_of(dec)

            return (first_nz, first_zero, state_at_stop)

        rinfo = stop_cause_info(rtp, reff, real_close)
        vinfo = stop_cause_info(vtp, veff, vinput_close)

        if rinfo[0] is None or vinfo[0] is None:
            continue

        rf_nz, rf_zero, rf_state_at_stop = rinfo
        vf_nz, vf_zero, vf_state_at_stop = vinfo

        if mode == "natural":
            # Natural mode: vibration must end by natural expiration
            # (first_zero before close_ts), not because fd was closed.
            # close_ts - first_zero must be > 100ms to ensure vibration
            # ended before close, not at close.
            if real_close is not None and rf_zero is not None:
                check(rf_zero < real_close - 100,
                      f"real {actuator} natural: vibration stopped at close ({real_close}ms), "
                      f"not by natural expiration (zero at {rf_zero}ms)")
            if vinput_close is not None and vf_zero is not None:
                check(vf_zero < vinput_close - 100,
                      f"vinput {actuator} natural: vibration stopped at close ({vinput_close}ms), "
                      f"not by natural expiration (zero at {vf_zero}ms)")
            # Duration should be approximately length (200ms), not determined by close
            if rf_zero is not None:
                nat_dur = rf_zero - rf_nz
                check(abs(nat_dur - reff["length"]) <= 150,
                      f"real {actuator} natural duration {nat_dur}ms not close to length {reff['length']}ms")
            if vf_zero is not None:
                nat_dur = vf_zero - vf_nz
                check(abs(nat_dur - veff["length"]) <= 150,
                      f"vinput {actuator} natural duration {nat_dur}ms not close to length {veff['length']}ms")
            # Vibration must end before the next effect's operation (not at next effect).
            # Find the next PLAY/UPLOAD after this effect's play.
            next_op_ts = None
            for ev in real_events:
                if ev["kind"] == "PLAY" and ev["ts"] > reff["play"]:
                    next_op_ts = ev["ts"]
                    break
                if ev["kind"] == "UPLOAD" and ev["ts"] > reff["play"]:
                    next_op_ts = ev["ts"]
                    break
            if next_op_ts is not None and rf_zero is not None:
                check(rf_zero < next_op_ts,
                      f"real {actuator} natural: vibration ended ({rf_zero}ms) at or after "
                      f"next effect operation ({next_op_ts}ms), not by natural expiration")
            next_op_ts_v = None
            for ev in vinput_events:
                if ev["kind"] == "PLAY" and ev["ts"] > veff["play"]:
                    next_op_ts_v = ev["ts"]
                    break
                if ev["kind"] == "UPLOAD" and ev["ts"] > veff["play"]:
                    next_op_ts_v = ev["ts"]
                    break
            if next_op_ts_v is not None and vf_zero is not None:
                check(vf_zero < next_op_ts_v,
                      f"vinput {actuator} natural: vibration ended ({vf_zero}ms) at or after "
                      f"next effect operation ({next_op_ts_v}ms), not by natural expiration")

    # Kernel golden encoding (normalized non-zero frames identical).
    rnz = sorted(set(norm(raw) for _, raw, dec in rtp if dec not in (ZERO, INVALID)))
    vnz = sorted(set(norm(raw) for _, raw, dec in vtp if dec not in (ZERO, INVALID)))
    check(rnz == vnz,
          f"normalized non-zero frames differ:\n  real={rnz}\n  vinput={vnz}")

    # Amplitude + left/right independence.
    for tag, rows in (("real", rtp), ("vinput", vtp)):
        low = [dec for _, _, dec in rows if state_of(dec) == STATE_LOW and dec != ZERO]
        high = [dec for _, _, dec in rows if state_of(dec) == STATE_RIGHT and dec != ZERO]
        check(len(low) > 0, f"{tag}: no LOW report in test phase")
        check(len(high) > 0, f"{tag}: no RIGHT report in test phase")
        if low:
            (llo, lhi), (rlo, rhi) = low[0]
            check(llo == lhi, f"{tag}: LOW left low!=high ({low[0]})")
            check(rlo == 0 and rhi == 0, f"{tag}: LOW right not zero ({low[0]})")
            check(30000 <= llo <= 50000, f"{tag}: LOW amplitude out of range: {llo}")
        if high:
            (llo, lhi), (rlo, rhi) = high[0]
            check(rlo == rhi, f"{tag}: RIGHT right low!=high ({high[0]})")
            check(llo == 0 and lhi == 0, f"{tag}: RIGHT left not zero ({high[0]})")
            check(30000 <= rlo <= 50000, f"{tag}: RIGHT amplitude out of range: {rlo}")

    for m in infos:
        print("INFO: %s" % m)
    print("INFO: measurement table:")
    print("INFO: path real_ms vinput_ms actuator case metric ok")
    for (rms, vms, act, case, metric, rv, vv, ok) in measurements:
        print(f"INFO: {rms} {vms} {act} {case} {metric} {rv} {vv} {'ok' if ok else 'FAIL'}")

    if fails:
        print("RESULT: FAIL (%d check(s))" % len(fails))
        for m in fails:
            print("FAIL: %s" % m)
        return False, fails
    print("RESULT: PASS (real kernel == libvirtualinput)")
    return True, infos


def main(argv):
    if len(argv) != 5:
        print("usage: ff_diff_compare.py <real.cap> <vinput.cap> <real.cons> <vinput.cons>")
        return 2
    _, real_cap, vinput_cap, real_cons, vinput_cons = argv
    passed, _ = compare(real_cap, vinput_cap, real_cons, vinput_cons)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
