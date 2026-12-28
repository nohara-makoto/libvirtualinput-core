#!/usr/bin/env python3
"""Compare SDL state samples: real kernel vs libvirtualinput preload.

Usage: compare_sdl_state.py LABEL REAL_CREATOR REAL_SDL PRE_CREATOR PRE_SDL

Creator MARK timestamps (same monotonic clock as SDL samples) delimit the
probe phases. For each phase one representative sample is extracted and
compared: axes/buttons/touch counts exactly, sensor floats within 0.05.
SDLINFO field sets (vendor/product/type, sensor availability, touchpad
count) and rumble rc are compared as well. Exit 0 = PASS, 1 = FAIL.
"""
import re
import sys

SAMPLE_RE = re.compile(
    r"SDLSAMPLE t=(\d+) axes=([-\d,]+) buttons=0x([0-9a-f]+) "
    r"gyro=([-\d.,]+) accel=([-\d.,]+) touch=(-?\d+)")


def marks(path):
    out = {}
    for line in open(path, encoding="utf-8", errors="replace"):
        m = re.match(r"MARK (\S+) (\d+)", line)
        if m:
            out[m.group(1)] = int(m.group(2))
    return out


def samples(path):
    out = []
    info = {}
    rumble = {}
    for line in open(path, encoding="utf-8", errors="replace"):
        m = SAMPLE_RE.match(line)
        if m:
            out.append({
                "t": int(m.group(1)),
                "axes": m.group(2),
                "buttons": int(m.group(3), 16),
                "gyro": [float(x) for x in m.group(4).split(",")],
                "accel": [float(x) for x in m.group(5).split(",")],
                "touch": int(m.group(6)),
            })
            continue
        m = re.match(r"SDLINFO opened vendor=0x([0-9a-f]+) product=0x([0-9a-f]+) type=(\d+) name=(\S+(?: \S+)*?) guid=(\S+)", line)
        if m:
            info["id"] = (int(m.group(1), 16), int(m.group(2), 16), int(m.group(3)), m.group(5))
            continue
        m = re.match(r"SDLINFO sensors enable_gyro=(-?\d+) enable_accel=(-?\d+) (.*)", line)
        if m:
            rest = m.group(3)
            has_g = re.search(r"(?:has_gyro|rate_gyro)=([-\d.]+)", rest)
            has_a = re.search(r"(?:has_accel|rate_accel)=([-\d.]+)", rest)
            touch = re.search(r"touchpads=(\d+)", rest)
            info["sensors"] = (int(m.group(1)), int(m.group(2)),
                               float(has_g.group(1)) > 0 if has_g else None,
                               float(has_a.group(1)) > 0 if has_a else None,
                               int(touch.group(1)) if touch else None)
            continue
        m = re.match(r"SDLRUMBLE rc=(-?\d+)", line)
        if m:
            rumble["rc"] = int(m.group(1))
        m = re.match(r"SDLRUMBLESTOP rc=(-?\d+)", line)
        if m:
            rumble["stop_rc"] = int(m.group(1))
    return out, info, rumble


def pick(ss, lo, hi, mode):
    cand = [s for s in ss if lo <= s["t"] <= hi]
    if not cand:
        return None
    if mode == "last":
        return cand[-1]
    if mode == "first":
        return cand[0]
    if mode == "mid":
        mid = (lo + hi) // 2
        return min(cand, key=lambda s: abs(s["t"] - mid))
    if mode == "motion":
        return max(cand, key=lambda s: sum(abs(x) for x in s["gyro"]))
    return cand[0]


def phases(mk, ss):
    t1 = mk.get("state1-buttons-sticks-trigger")
    t2 = mk.get("state2-motion-touch")
    t3 = mk.get("state3-neutral")
    t4 = mk.get("done")
    if None in (t1, t2, t3) or not ss:
        return {}
    out = {
        "neutral_pre": pick(ss, 0, t1 - 100, "last"),
        "state1": pick(ss, t1 + 400, t2 - 400, "mid"),
        "motion": pick(ss, t2, t3, "motion"),
        "neutral_post": pick(ss, t3 + 150, (t4 or t3 + 2000), "last")
        or pick(ss, t3 + 150, ss[-1]["t"], "first"),
    }
    # max touch fingers seen during the motion/touch window
    tw = [s["touch"] for s in ss if t2 <= s["t"] <= t3]
    out["touch_max"] = max(tw) if tw else None
    return out


def close_vec(a, b, tol=0.05):
    return a is not None and b is not None and len(a) == len(b) and \
        all(abs(x - y) <= tol for x, y in zip(a, b))


def main():
    if len(sys.argv) != 6:
        print("usage: compare_sdl_state.py LABEL REAL_CREATOR REAL_SDL PRE_CREATOR PRE_SDL", file=sys.stderr)
        return 2
    label = sys.argv[1]
    failures = []
    data = {}
    for side, cpath, spath in (("kernel", sys.argv[2], sys.argv[3]),
                               ("preload", sys.argv[4], sys.argv[5])):
        try:
            mk = marks(cpath)
            ss, info, rumble = samples(spath)
        except OSError as e:
            failures.append(f"{label}:{side} unreadable log: {e}")
            continue
        data[side] = (phases(mk, ss), info, rumble)
    if len(data) == 2:
        kp, ki, kr = data["kernel"]
        pp, pi, pr = data["preload"]
        for phase in ("neutral_pre", "state1", "neutral_post"):
            k, p = kp.get(phase), pp.get(phase)
            if not k or not p:
                failures.append(f"{label}:{phase} missing (kernel={'y' if k else 'n'} preload={'y' if p else 'n'})")
                continue
            if k["axes"] != p["axes"] or k["buttons"] != p["buttons"]:
                failures.append(f"{label}:{phase} mismatch axes kernel={k['axes']} preload={p['axes']} "
                                f"buttons kernel=0x{k['buttons']:x} preload=0x{p['buttons']:x}")
        k, p = kp.get("motion"), pp.get("motion")
        if not k or not p:
            failures.append(f"{label}:motion missing (kernel={'y' if k else 'n'} preload={'y' if p else 'n'})")
        else:
            for key in ("gyro", "accel"):
                if not close_vec(k[key], p[key]):
                    failures.append(f"{label}:motion {key} mismatch kernel={k[key]} preload={p[key]}")
            kz = all(abs(x) < 1e-9 for x in k["gyro"]) and all(abs(x) < 1e-9 for x in p["gyro"])
            if kz:
                failures.append(f"{label}:motion all-zero gyro on both paths (probe motion not observed)")
        if kp.get("touch_max") != pp.get("touch_max"):
            failures.append(f"{label}:touch-max mismatch kernel={kp.get('touch_max')} preload={pp.get('touch_max')}")
        if ki.get("id") != pi.get("id"):
            failures.append(f"{label}:SDLINFO id mismatch kernel={ki.get('id')} preload={pi.get('id')}")
        if ki.get("sensors") != pi.get("sensors"):
            failures.append(f"{label}:SDLINFO sensors mismatch kernel={ki.get('sensors')} preload={pi.get('sensors')}")
        if kr != pr:
            failures.append(f"{label}:rumble mismatch kernel={kr} preload={pr}")
        for side, (ph, info, rumble) in data.items():
            for phase, s in ph.items():
                if isinstance(s, dict):
                    print(f"{label} {side} {phase}: t={s['t']} axes={s['axes']} buttons=0x{s['buttons']:x} "
                          f"gyro={s['gyro']} accel={s['accel']} touch={s['touch']}")
            print(f"{label} {side} touch_max={ph.get('touch_max')} info_id={info.get('id')} "
                  f"sensors={info.get('sensors')} rumble={rumble}")
            # Functional success recorded separately from cross-path
            # consistency: a feature can behave identically (and wrongly)
            # on both paths, e.g. SDL2 evdev rumble rc=-1 on kernel too.
            mot = ph.get("motion")
            motion_nonzero = bool(mot) and (any(abs(x) > 1e-9 for x in mot["gyro"])
                                            or any(abs(x) > 1e-9 for x in mot["accel"]))
            sens = info.get("sensors") or ()
            sensors_enabled = bool(sens) and sens[0] == 0 and sens[1] == 0 or bool(sens) and sens[0] == 1 and sens[1] == 1
            # Per-API success conditions differ: SDL2 returns 0 on success
            # (-1 on error); SDL3 returns bool true (1) on success.
            if label == "sdl3":
                rumble_ok = rumble.get('rc') not in (None, 0)
                stop_ok = rumble.get('stop_rc') not in (None, 0)
            else:
                rumble_ok = rumble.get('rc') == 0
                stop_ok = rumble.get('stop_rc') == 0
            print(f"FUNCTIONAL {label} {side}: motion_nonzero={motion_nonzero} "
                  f"sensors_enabled={sensors_enabled} rumble_ok={rumble_ok} stop_ok={stop_ok}")
    for f in failures:
        print(f"DIFF {f}")
    print("VERDICT=" + ("FAIL" if failures else "PASS"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
