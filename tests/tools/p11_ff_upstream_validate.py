#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# P11 upstream vibration compatibility validator.
#
# Usage: p11_ff_upstream_validate.py WORKDIR
#
# WORKDIR must contain:
#   switch/timeline.out, switch/adapter.log
#   x360/timeline.out,   x360/adapter.log
#
# Logs are produced by tests/integration/p11_ff_upstream_compare.sh using
# the unmodified upstream libvirtualhid 53e1a949 probe (probe output
# carries CLOCK_MONOTONIC timestamps; the SDL timeline logs
# CLOCK_MONOTONIC too).
#
# Checks:
#   * timeline: first line must be a PAD line matching the profile pad;
#     CALL rc must be 0 (SDL API error otherwise); required cases must
#     be present; timeline t must be monotonic; END must cover the CALL
#     duration; STOP handling for stop-during; timeline exit code
#     (timeline.rc, written by the compare script) must be 0.
#   * adapter (switch, UHID 0x10): every rumble entry must carry a raw
#     report (10 bytes).  The raw report is decoded with the upstream
#     101-entry amplitude table and the kernel frame layout; each
#     entry's decoded left/right sides must match the SDL request of
#     the case the entry is attributed to (case ownership by
#     CLOCK_MONOTONIC: the last case with t <= entry ms).
#     The upstream callback (low/high) collapses to the per-band max
#     (known upstream behaviour: the case's lo/hi need not equal the
#     callback); the callback is still verified against the max value.
#   * adapter (x360, uinput FF): every entry's callback must equal the
#     SDL request of the attributed case (set equality).
# The comparison table and the pass/fail decision are generated from
# the logs.
#
# Exit 0 = all checks passed; 1 = at least one check failed.
# This tool does not modify any log.

import os
import re
import sys

TABLE = [
    0, 514, 775, 921, 1096, 1303, 1550, 1843, 2192, 2606,
    3100, 3686, 4383, 5213, 6199, 7372, 7698, 8039, 8395, 8767,
    9155, 9560, 9984, 10426, 10887, 11369, 11873, 12398, 12947, 13520,
    14119, 14744, 15067, 15397, 15734, 16079, 16431, 16790, 17158, 17534,
    17918, 18310, 18711, 19121, 19540, 19967, 20405, 20851, 21308, 21775,
    22251, 22739, 23236, 23745, 24265, 24797, 25340, 25894, 26462, 27041,
    27633, 28238, 28856, 29488, 30134, 30794, 31468, 32157, 32861, 33581,
    34316, 35068, 35836, 36620, 37422, 38242, 39079, 39935, 40809, 41703,
    42616, 43549, 44503, 45477, 46473, 47491, 48531, 49593, 50679, 51789,
    52923, 54082, 55266, 56476, 57713, 58977, 60268, 61588, 62936, 64315,
    65535,
]

CALL_RE = re.compile(r"^CALL\s+(\S+)\s+lo=(\d+)\s+hi=(\d+)\s+dur=(\d+)\s+t=(\d+)\s+rc=(-?\d+)$")
CALL_SHORT_RE = re.compile(r"^CALL\s+(\S+)\s+dur=(\d+)\s+t=(\d+)\s+rc=(-?\d+)$")
END_RE = re.compile(r"^END\s+(\S+)\s+t=(\d+)$")
STOP_RE = re.compile(r"^STOP\s+(\S+)\s+t=(\d+)\s+rc=(-?\d+)$")
CLOSE_BEGIN_RE = re.compile(r"^CLOSE_BEGIN\s+(\S+)\s+t=(\d+)\s+rc=(-?\d+)$")
T_RE = re.compile(r"^T\s+(\S+)\s+t=(\d+)$")
PAD_RE = re.compile(r"^PAD\s+(.+)$")

REQUIRED_LABELS = [
    "amp-0", "amp-10", "amp-25", "amp-50", "amp-75", "amp-100",
    "low-only", "high-only", "both-40000", "asym-10000-20000",
    "asym-20000-10000", "dur-100", "dur-500", "dur-1000", "dur-1500",
    "dur-2500", "dur-3000", "dur-5000", "single-4000", "stop-during",
]

PROFILES = {
    "switch": {"pad": "Nintendo Switch Pro Controller"},
    "x360": {"pad": "Xbox 360 Controller"},
}

SINGLE_4000_LO = 30000
SINGLE_4000_HI = 30000

# Fixed case spec (independent of the logs): (label, lo, hi, dur)
# in required order.  single-4000 and stop-during also record
# their requested amplitude (30000/30000).
CASE_SPEC = [
    ("amp-0", 0, 0, 500),
    ("amp-10", 6554, 6554, 500),
    ("amp-25", 16384, 16384, 500),
    ("amp-50", 32768, 32768, 500),
    ("amp-75", 49152, 49152, 500),
    ("amp-100", 65535, 65535, 500),
    ("low-only", 40000, 0, 500),
    ("high-only", 0, 40000, 500),
    ("both-40000", 40000, 40000, 500),
    ("asym-10000-20000", 10000, 20000, 500),
    ("asym-20000-10000", 20000, 10000, 500),
    ("dur-100", 30000, 30000, 100),
    ("dur-500", 30000, 30000, 500),
    ("dur-1000", 30000, 30000, 1000),
    ("dur-1500", 30000, 30000, 1500),
    ("dur-2500", 30000, 30000, 2500),
    ("dur-3000", 30000, 30000, 3000),
    ("dur-5000", 30000, 30000, 5000),
    ("single-4000", 30000, 30000, 4000),
    ("stop-during", 30000, 30000, 5000),
]
# stop-during's explicit STOP must occur 1000 ms after its CALL.
STOP_DURING_STOP_REL_MS = 1000

# Cases that do not get an END line (single-4000's natural end is
# enforced via its zero callback; stop-during is stopped by an
# explicit STOP).
NO_END_LABELS = ("single-4000", "stop-during")

# Tolerance (ms) for matching adapter entry timestamps to the
# required case start/stop times (observed logs match within a few ms).
TOL = 50


def fail(errors, msg):
    errors.append(msg)


def quant(v):
    """Smallest amplitude-table entry >= v (v > 0); 0 for v <= 0."""
    if v <= 0:
        return 0
    for t in TABLE:
        if t >= v:
            return t
    raise ValueError("no table entry >= %d" % v)


def decode_frame(report, offset):
    """Decode one switch rumble frame (offset points at the frame's
    first byte; high code at offset+1, sign bit at offset+2,
    low value byte at offset+3).  Returns (low, high) or None."""
    if offset + 4 > len(report):
        return None
    high_code = report[offset + 1] & 0xFE
    high_idx = high_code // 2
    low_value = report[offset + 3]
    if high_idx >= len(TABLE) or low_value < 0x40 or low_value > 0x72:
        return None
    low_idx = (low_value - 0x40) * 2 + (1 if (report[offset + 2] & 0x80) else 0)
    if low_idx >= len(TABLE):
        return None
    return (TABLE[low_idx], TABLE[high_idx])


def decode_switch_raw(raw):
    """Decode a switch rumble raw report into ((Llo,Lhi),(Rlo,Rhi))."""
    if not raw:
        return None
    try:
        report = [int(b, 16) for b in raw.split()]
    except ValueError:
        return None
    if len(report) < 10 or report[0] not in (0x01, 0x10):
        return None
    left = decode_frame(report, 2)
    right = decode_frame(report, 6)
    if left is None or right is None:
        return None
    return (left, right)


def expected_sides(c):
    """Expected per-side (low, high) for a case: the left frame encodes
    lo, the right frame encodes hi (each frame carries (v, v) because
    the SDL lo/hi share the amplitude scale)."""
    lo, hi = c["lo"], c["hi"]
    el = (quant(lo), quant(lo)) if lo > 0 else (0, 0)
    er = (quant(hi), quant(hi)) if hi > 0 else (0, 0)
    return (el, er)


def expected_cb(c):
    """Upstream callback (lo, hi) for a case: per-band max collapse."""
    el, er = expected_sides(c)
    return (max(el[0], er[0]), max(el[1], er[1]))


def parse_timeline(path, errors, profile):
    """Parse a timeline.out.  Returns the ordered case list or None."""
    try:
        with open(path) as f:
            lines = f.read().splitlines()
    except OSError as e:
        fail(errors, "%s: cannot read timeline: %s" % (path, e))
        return None
    if not lines:
        fail(errors, "%s: missing PAD line (empty timeline)" % path)
        return None
    m = PAD_RE.match(lines[0])
    if not m:
        fail(errors, "%s: missing PAD line: first line is %r" % (path, lines[0]))
        return None
    pad = m.group(1)
    if pad != PROFILES[profile]["pad"]:
        fail(errors, "%s: missing PAD line: PAD %r does not match expected %r"
             % (path, pad, PROFILES[profile]["pad"]))
    calls = []
    by_label = {}
    ends = {}
    stops = {}
    close_seen = [False]
    close_t = [None]
    last_t = [None]

    def note_t(t):
        if last_t[0] is not None and t < last_t[0]:
            fail(errors, "%s: timeline t=%d goes backwards (last=%d)" % (path, t, last_t[0]))
        if last_t[0] is None or t >= last_t[0]:
            last_t[0] = t

    for line in lines[1:]:
        m = CALL_RE.match(line)
        if m:
            lab = m.group(1)
            lo = int(m.group(2))
            hi = int(m.group(3))
            dur = int(m.group(4))
            t = int(m.group(5))
            rc = m.group(6)
            if rc != "0":
                fail(errors, "%s: SDL API error: CALL %s rc=%s" % (path, lab, rc))
            note_t(t)
            if lab in by_label:
                fail(errors, "%s: duplicate CALL %s" % (path, lab))
                continue
            c = {"label": lab, "lo": lo, "hi": hi, "dur": dur, "t": t, "kind": "call"}
            calls.append(c)
            by_label[lab] = c
            continue
        m = CALL_SHORT_RE.match(line)
        if m:
            lab = m.group(1)
            dur = int(m.group(2))
            t = int(m.group(3))
            rc = m.group(4)
            # The fixed case spec requires every case (including
            # single-4000 and stop-during) to record its requested
            # amplitude in the CALL line.
            fail(errors, "%s: CALL %s must record lo= and hi= (required by fixed case spec)" % (path, lab))
            if rc != "0":
                fail(errors, "%s: SDL API error: CALL %s rc=%s" % (path, lab, rc))
            note_t(t)
            if lab in by_label:
                fail(errors, "%s: duplicate CALL %s" % (path, lab))
                continue
            c = {"label": lab, "lo": SINGLE_4000_LO, "hi": SINGLE_4000_HI,
                 "dur": dur, "t": t, "kind": "short"}
            calls.append(c)
            by_label[lab] = c
            continue
        m = END_RE.match(line)
        if m:
            lab = m.group(1)
            t = int(m.group(2))
            note_t(t)
            c = by_label.get(lab)
            if c is None or c["kind"] != "call":
                fail(errors, "%s: END without matching CALL %s" % (path, lab))
            else:
                if t < c["t"]:
                    fail(errors, "%s: END t=%d before CALL t=%d for %s" % (path, t, c["t"], lab))
                elif t - c["t"] < c["dur"]:
                    fail(errors, "%s: END t=%d before CALL dur=%d elapsed for %s" % (path, t, c["dur"], lab))
                ends[lab] = t
            continue
        m = STOP_RE.match(line)
        if m:
            lab = m.group(1)
            t = int(m.group(2))
            rc = m.group(3)
            if rc != "0":
                fail(errors, "%s: SDL API error: STOP %s rc=%s" % (path, lab, rc))
            note_t(t)
            stops[lab] = t
            continue
        m = T_RE.match(line)
        if m:
            note_t(int(m.group(2)))
            continue
        m = CLOSE_BEGIN_RE.match(line)
        if m:
            # Consumer close record: recorded evidence, but it does
            # not satisfy the explicit STOP requirement for
            # stop-during.
            close_seen[0] = True
            close_t[0] = int(m.group(2))
            continue
        fail(errors, "%s: unrecognized timeline line: %r" % (path, line))
    if not close_seen[0]:
        fail(errors, "%s: missing CLOSE_BEGIN in timeline" % path)
    for lab in REQUIRED_LABELS:
        if lab not in by_label:
            fail(errors, "%s: missing required case %s" % (path, lab))
    for c in calls:
        if c["label"] in NO_END_LABELS:
            if c["label"] in ends:
                fail(errors, "%s: unexpected END for case %s (no END required)" % (path, c["label"]))
        else:
            if c["label"] not in ends:
                fail(errors, "%s: missing END for case %s" % (path, c["label"]))
    if "stop-during" not in stops:
        fail(errors, "%s: missing STOP for case stop-during" % path)
    return calls, stops, close_t[0]


def parse_adapter(path, errors):
    """Parse adapter.log rumble lines.  Returns a list of entries or
    None on unreadable file."""
    try:
        with open(path) as f:
            lines = f.read().splitlines()
    except OSError as e:
        fail(errors, "%s: cannot read adapter log: %s" % (path, e))
        return None
    entries = []
    for line in lines:
        if not line.strip():
            continue
        if "Holding" in line:
            continue
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "rumble":
            if len(parts) < 5 or parts[4] != "raw":
                fail(errors, "%s: malformed rumble line: %r" % (path, line))
                continue
            try:
                ms = int(parts[0])
                lo = int(parts[2])
                hi = int(parts[3])
            except (ValueError, IndexError):
                fail(errors, "%s: malformed rumble line: %r" % (path, line))
                continue
            raw = " ".join(parts[5:])
            entries.append({"ms": ms, "lo": lo, "hi": hi, "raw": raw if raw else None})
            continue
        fail(errors, "%s: unrecognized adapter line: %r" % (path, line))
    return entries


def is_zero_entry(e):
    return e["lo"] == 0 and e["hi"] == 0


def check_case_spec(calls, stops, path, errors):
    """Compare the parsed calls against the fixed case spec:
    case names/order, requested amplitudes, required durations,
    and the stop-during STOP required time."""
    if len(calls) != len(CASE_SPEC):
        fail(errors, "%s: case count %d, expected %d (fixed case spec)"
             % (path, len(calls), len(CASE_SPEC)))
    for i, c in enumerate(calls):
        if i >= len(CASE_SPEC):
            break
        lab, lo, hi, dur = CASE_SPEC[i]
        if c["label"] != lab:
            fail(errors, "%s: case spec mismatch: case %d label %s (expected %s)"
                 % (path, i, c["label"], lab))
        if c["lo"] != lo or c["hi"] != hi or c["dur"] != dur:
            fail(errors, "%s: case spec mismatch for case %s: got lo=%d hi=%d dur=%d, expected lo=%d hi=%d dur=%d"
                 % (path, c["label"], c["lo"], c["hi"], c["dur"], lo, hi, dur))
    # Only stop-during may have an explicit STOP; its time must be
    # CALL t + 1000 ms (within TOL).
    for lab in stops:
        if lab != "stop-during":
            fail(errors, "%s: unexpected STOP for case %s (only stop-during may stop)" % (path, lab))
    sd = None
    for c in calls:
        if c["label"] == "stop-during":
            sd = c
            break
    if sd is not None and "stop-during" in stops:
        rel = stops["stop-during"] - sd["t"]
        if abs(rel - STOP_DURING_STOP_REL_MS) > TOL:
            fail(errors, "%s: stop-during STOP time mismatch: STOP t=%d, CALL t=%d (expected t+1000, tolerance %d)"
                 % (path, stops["stop-during"], sd["t"], TOL))


def check_profile(profile, workdir, errors):
    """Validate one profile.  Returns (calls, rows) or None."""
    tpath = workdir + "/timeline.out"
    apath = workdir + "/adapter.log"
    parsed = parse_timeline(tpath, errors, profile)
    if parsed is None:
        return None
    calls, stops, close_t = parsed
    check_case_spec(calls, stops, tpath, errors)
    rcpath = workdir + "/timeline.rc"
    if not os.path.exists(rcpath):
        fail(errors, "%s: missing timeline.rc (required)" % rcpath)
    else:
        try:
            with open(rcpath) as f:
                rc = int(f.read().strip())
        except (OSError, ValueError):
            fail(errors, "%s: cannot parse timeline exit code" % rcpath)
        else:
            if rc != 0:
                fail(errors, "%s: timeline exit code %d (expected 0)" % (rcpath, rc))
    entries = parse_adapter(apath, errors)
    if entries is None:
        return None
    n = len(calls)
    ts = [c["t"] for c in calls]
    per_case = [[] for _ in range(n)]
    for e in entries:
        idx = 0
        for i in range(n):
            if ts[i] <= e["ms"]:
                idx = i
            else:
                break
        per_case[idx].append(e)
    rows = []
    for i, c in enumerate(calls):
        el, er = expected_sides(c)
        exp_cb = expected_cb(c)
        zero_req = (c["lo"] == 0 and c["hi"] == 0)
        has_nonzero = any(not is_zero_entry(e) for e in per_case[i])
        if not zero_req:
            if not has_nonzero:
                fail(errors, "%s: missing rumble callback for case %s" % (apath, c["label"]))
        else:
            if profile == "switch" and not any(is_zero_entry(e) for e in per_case[i]):
                fail(errors, "%s: missing zero rumble callback for case %s" % (apath, c["label"]))
        # Stop-time verification for non-zero vibration cases.
        exp_stop = None
        explicit_stop = False
        if not zero_req:
            if c["label"] in stops:
                exp_stop = stops[c["label"]]
                explicit_stop = True
            else:
                exp_stop = c["t"] + c["dur"]
            zeros = [e for e in per_case[i] if is_zero_entry(e)]
            if not zeros:
                fail(errors, "%s: missing zero rumble callback for case %s" % (apath, c["label"]))
            else:
                zs = sorted(zeros, key=lambda e: e["ms"])
                z0 = zs[0]
                if explicit_stop:
                    # Strict causality for explicit stops: the first
                    # zero must not be before the STOP time (no negative
                    # tolerance), must be within TOL of it, and must
                    # be before CLOSE_BEGIN.
                    if z0["ms"] < exp_stop:
                        fail(errors, "%s: zero callback before case stop for case %s: zero at ms=%d, expected ms>=%d (no negative tolerance for explicit stop)"
                             % (apath, c["label"], z0["ms"], exp_stop))
                    if abs(z0["ms"] - exp_stop) > TOL:
                        fail(errors, "%s: zero callback time mismatch for case %s: zero at ms=%d, expected ms=%d (tolerance %d)"
                             % (apath, c["label"], z0["ms"], exp_stop, TOL))
                    if close_t is not None and z0["ms"] >= close_t:
                        fail(errors, "%s: zero callback not before CLOSE_BEGIN for case %s: zero at ms=%d, close at ms=%d"
                             % (apath, c["label"], z0["ms"], close_t))
                    # Vibration must be running at the STOP time.
                    if not any((not is_zero_entry(e)) and e["ms"] <= exp_stop for e in per_case[i]):
                        fail(errors, "%s: no vibration before STOP for case %s (STOP t=%d)" % (apath, c["label"], exp_stop))
                else:
                    # Natural end: tolerance applies to the end time.
                    for z in zs:
                        if z["ms"] < exp_stop - TOL:
                            fail(errors, "%s: zero callback before case stop for case %s: zero at ms=%d, expected ms>=%d (tolerance %d)"
                                 % (apath, c["label"], z["ms"], exp_stop, TOL))
                    if not any(abs(z["ms"] - exp_stop) <= TOL for z in zs):
                        fail(errors, "%s: zero callback time mismatch for case %s: zero at ms=%s, expected ms=%d (tolerance %d)"
                             % (apath, c["label"], ", ".join(str(z["ms"]) for z in zs), exp_stop, TOL))
            # Start delay and post-zero behavior for non-zero cases.
            if per_case[i]:
                first_ms = min(e["ms"] for e in per_case[i])
                if first_ms < c["t"]:
                    fail(errors, "%s: first rumble callback before case start for case %s: ms=%d, t=%d (no negative tolerance)"
                         % (apath, c["label"], first_ms, c["t"]))
                if first_ms - c["t"] > TOL:
                    fail(errors, "%s: first rumble callback start delay exceeds tolerance for case %s: ms=%d, t=%d (tolerance %d)"
                         % (apath, c["label"], first_ms, c["t"], TOL))
                # No nonzero may appear after the case's stop zero.
                sz_ms = None
                if zeros:
                    if explicit_stop:
                        cands = [z for z in zeros if z["ms"] >= exp_stop]
                    else:
                        cands = [z for z in zeros if abs(z["ms"] - exp_stop) <= TOL]
                    if cands:
                        sz_ms = min(z["ms"] for z in cands)
                for e in sorted(per_case[i], key=lambda e: e["ms"]):
                    if sz_ms is not None and not is_zero_entry(e) and e["ms"] > sz_ms:
                        fail(errors, "%s: nonzero after zero for case %s: ms=%d (zero at ms=%d already seen)"
                             % (apath, c["label"], e["ms"], sz_ms))
                        break
        for e in per_case[i]:
            if is_zero_entry(e):
                if profile == "switch":
                    if not e["raw"]:
                        fail(errors, "%s: switch raw missing for case %s" % (apath, c["label"]))
                    else:
                        d = decode_switch_raw(e["raw"])
                        if d is None or d != ((0, 0), (0, 0)):
                            fail(errors, "%s: switch raw L/R mismatch for case %s: zero callback with raw %s"
                                 % (apath, c["label"], e["raw"]))
                continue
            if profile == "x360":
                if (e["lo"], e["hi"]) != (c["lo"], c["hi"]):
                    fail(errors, "%s: x360 callback set mismatch for case %s: got lo=%d hi=%d expected lo=%d hi=%d"
                         % (apath, c["label"], e["lo"], e["hi"], c["lo"], c["hi"]))
            else:
                if not e["raw"]:
                    fail(errors, "%s: switch raw missing for case %s" % (apath, c["label"]))
                else:
                    d = decode_switch_raw(e["raw"])
                    if d is None:
                        fail(errors, "%s: switch raw decode failed for case %s: %s"
                             % (apath, c["label"], e["raw"]))
                    elif d != (el, er):
                        fail(errors, "%s: switch raw L/R mismatch for case %s: got L=(%d,%d) R=(%d,%d) expected L=(%d,%d) R=(%d,%d)"
                             % (apath, c["label"], d[0][0], d[0][1], d[1][0], d[1][1],
                                el[0], el[1], er[0], er[1]))
                if (e["lo"], e["hi"]) != exp_cb:
                    fail(errors, "%s: switch callback mismatch for case %s: got lo=%d hi=%d expected lo=%d hi=%d"
                         % (apath, c["label"], e["lo"], e["hi"], exp_cb[0], exp_cb[1]))
        # Row data for the comparison table: observed values only.
        # No expected value is substituted for a missing observation.
        start_ms = "-"
        stop_ms = "-"
        sw_txt = "-"
        sw_cb_txt = "-"
        x_txt = "-"
        if per_case[i]:
            start_ms = str(min(e["ms"] for e in per_case[i]))
            first = per_case[i][0]
            if profile == "switch" and first["raw"]:
                d = decode_switch_raw(first["raw"])
                if d is not None:
                    sw_txt = "L=(%d,%d) R=(%d,%d)" % (d[0][0], d[0][1], d[1][0], d[1][1])
            if profile == "x360":
                x_txt = "%d/%d" % (first["lo"], first["hi"])
            # Observed switch callback (lo/hi) of the first entry.
            if profile == "switch":
                sw_cb_txt = "%d/%d" % (first["lo"], first["hi"])
        if not zero_req and exp_stop is not None:
            for e in per_case[i]:
                if is_zero_entry(e) and abs(e["ms"] - exp_stop) <= TOL:
                    stop_ms = str(e["ms"])
                    break
        elif zero_req:
            for e in per_case[i]:
                if is_zero_entry(e):
                    stop_ms = str(e["ms"])
                    break
        # Derived timing columns (observed values).  Only
        # non-zero vibration cases have a vibration time and stop
        # delay (amp-0 is zero throughout).
        start_delay = "-"
        vib_time = "-"
        stop_delay = "-"
        if not zero_req:
            if start_ms != "-":
                start_delay = str(int(start_ms) - c["t"])
            if start_ms != "-" and stop_ms != "-":
                vib_time = str(int(stop_ms) - int(start_ms))
            if stop_ms != "-" and exp_stop is not None:
                stop_delay = str(int(stop_ms) - exp_stop)
        rows.append({
            "label": c["label"],
            "sdl": "%d/%d" % (c["lo"], c["hi"]),
            "sw": sw_txt,
            "x": x_txt,
            "sw_cb": sw_cb_txt,
            "start_ms": start_ms,
            "stop_ms": stop_ms,
            "start_delay": start_delay,
            "vib_time": vib_time,
            "stop_delay": stop_delay,
        })
    return calls, rows


def print_table(tables):
    print("## Comparison table (generated from logs)")
    print("| Case | SDL lo/hi | Switch raw L/R | Switch cb lo/hi | Xbox360 callback lo/hi | start ms | stop ms | Switch start delay | Switch vib time | Switch stop delay | Xbox360 start delay | Xbox360 vib time | Xbox360 stop delay |")
    print("|------|-----------|--------------------------|-----------------|------------------------|----------|---------|----------------|--------------|-----------------|--------------------------|---------------|")
    count = max(len(tables["switch"]) if tables.get("switch") else 0,
                len(tables["x360"]) if tables.get("x360") else 0)
    for i in range(count):
        s = tables["switch"][i] if tables.get("switch") and i < len(tables["switch"]) else None
        x = tables["x360"][i] if tables.get("x360") and i < len(tables["x360"]) else None
        row = s or x
        if row is None:
            continue
        print("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            row["label"], row["sdl"],
            (s or row)["sw"], (s or row)["sw_cb"],
            (x or row)["x"],
            (s or row)["start_ms"], (s or row)["stop_ms"],
            (s or row)["start_delay"], (s or row)["vib_time"], (s or row)["stop_delay"],
            (x or row)["start_delay"], (x or row)["vib_time"], (x or row)["stop_delay"]))


def main():
    if len(sys.argv) < 2:
        print("usage: p11_ff_upstream_validate.py WORKDIR", file=sys.stderr)
        return 2
    workdir = sys.argv[1]
    errors = []
    tables = {}
    for profile in ("switch", "x360"):
        res = check_profile(profile, workdir + "/" + profile, errors)
        if res is not None:
            tables[profile] = res[1]
    if errors:
        for e in errors:
            print("FAIL: " + e)
        return 1
    print_table(tables)
    print()
    print("RESULT: PASS (all checks passed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
