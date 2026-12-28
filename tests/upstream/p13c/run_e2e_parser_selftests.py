#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Self-tests for e2e_parser.py with synthetic producer/result/raw logs."""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PARSER = os.path.join(HERE, "e2e_parser.py")

PRODUCER_SEQ = """PROD seq 1000
UPLOAD 0 40000 0 20000 1000
PLAY 0 1 1000
UPLOAD 1 0 40000 20000 1500
PLAY 1 1 1500
STOP 0 2000
PLAY 0 1 2500
STOP 1 2950
STOP 0 3400
ERASE 0 3400
CLOSE 3400
"""

RESULT_SEQ_EVDEV = """START 900
ALLOC 901 0 3
READY 902
FB 1000 3 40809 0
FB 1500 3 40809 40809
FB 2000 3 0 40809
FB 2500 3 40809 40809
FB 2950 3 40809 0
FB 3400 3 0 0
END 6000 6
"""

RESULT_SEQ_BASELINE = """START 900
ALLOC 901 0 3
READY 902
FB 1000 3 40809 40809
FB 3400 3 0 0
END 6000 2
"""

def raw_line(t, lo, hi, hx):
    return f"RAW t={t} id=3 gen=1 low={lo} high={hi} hex={hx}\n"

RAW_SEQ = (
    raw_line(1000, 40809, 40809, "1000009d406700014040")
    + raw_line(1500, 40809, 40809, "1000009d4067009d4067")
    + raw_line(2000, 40809, 40809, "100000014040009d4067")
    + raw_line(2500, 40809, 40809, "1000009d4067009d4067")
    + raw_line(2950, 40809, 40809, "1000009d406700014040")
    + raw_line(3400, 0, 0, "10000001404000014040")
)

PRODUCER_CLOSE = """PROD close 1000
UPLOAD 0 40000 0 20000 1000
PLAY 0 1 1000
CLOSE 1500
"""

RESULT_CLOSE = """START 900
ALLOC 901 0 3
READY 902
FB 1000 3 40809 0
FB 1500 3 0 0
END 6000 2
"""

PRODUCER_MULTI = """PROD multi 1000
UPLOAD 0 40000 0 20000 1000
UPLOAD 0 0 40000 20000 1000
PLAY 0 1 1000
PLAY 0 1 1400
STOP 0 1900
STOP 0 1900
CLOSE 1900
"""

RESULT_MULTI_OK = """START 900
ALLOC 901 0 3
ALLOC 902 1 4
READY 903
FB 1000 3 40809 0
FB 1400 4 0 40809
FB 1900 3 0 0
FB 1900 4 0 0
END 6000 4
"""

RESULT_MULTI_SWAPPED = RESULT_MULTI_OK.replace(
    "FB 1000 3 40809 0", "FB 1000 4 40809 0").replace(
    "FB 1400 4 0 40809", "FB 1400 3 0 40809")

def l3_packets(fb_values):
    """Build PLAIN/PKT fixture lines with the production layout.

    Layout: PLAIN = control_rumble_t (14 bytes); PKT = encrypted header
    (type=1, len, seq) + [tag(16)][ciphertext] AES-128-GCM, IV =
    seq_le + 6 zero bytes + b"HC", key = bytes(range(16)).
    """
    import struct as _struct
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    aesgcm = AESGCM(bytes(range(16)))
    lines = []
    for seq, (pid, lo, hi) in enumerate(fb_values):
        plain = _struct.pack("<HHIHHH", 0x010B, 10, 0xC0FFEE, pid, lo, hi)
        iv = _struct.pack("<I", seq) + b"\x00" * 6 + b"HC"
        ct_tag = aesgcm.encrypt(iv, plain, None)
        ct, tag = ct_tag[:-16], ct_tag[-16:]
        pkt = _struct.pack("<HHI", 0x0001, len(ct) + 16 + 4, seq) + tag + ct
        lines.append("PLAIN" + plain.hex())
        lines.append("PKT" + pkt.hex())
    return "\n".join(lines) + "\n"


FB_L3 = [(3, 40809, 0), (3, 40809, 40809), (3, 0, 40809),
         (3, 40809, 40809), (3, 40809, 0), (3, 0, 0)]
PACKETS_L3 = l3_packets(FB_L3)
PACKETS_L3_TAMPERED = PACKETS_L3.replace("PKT0100", "PKT0101", 1)

PRODUCER_DELETE = """PROD single 1000
UPLOAD 0 40000 0 700 1000
PLAY 0 1 1000
CLOSE 4000
PROD pulse 4000
UPLOAD 0 40000 0 20000 4000
PLAY 0 1 4000
STOP 0 4500
ERASE 0 4500
CLOSE 4500
"""

RESULT_DELETE_RACE = """START 900
ALLOC 901 0 3
READY 902
FB 1000 3 40809 0
REGEN 1500
FB 4000 3 40809 0
FB 4500 3 0 0
END 9000 3
"""

RESULT_DELETE_RACE_STALE = RESULT_DELETE_RACE.replace(
    "FB 4000 3 40809 0", "FB 2000 3 40809 0\nFB 4000 3 40809 0").replace("END 9000 3", "END 9000 4")

CASES = [
    ("seq-evdev-pass", "seq_evdev", PRODUCER_SEQ, RESULT_SEQ_EVDEV, RAW_SEQ, "PASS"),
    ("seq-evdev-rejects-baseline", "seq_evdev", PRODUCER_SEQ, RESULT_SEQ_BASELINE, RAW_SEQ, "FAIL"),
    ("seq-baseline-pattern", "seq_baseline", PRODUCER_SEQ, RESULT_SEQ_BASELINE, RAW_SEQ, "PASS"),
    ("seq-baseline-rejects-evdev", "seq_baseline", PRODUCER_SEQ, RESULT_SEQ_EVDEV, RAW_SEQ, "FAIL"),
    ("mid-zero-rejected", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("FB 1500 3 40809 40809", "FB 1500 3 0 0\nFB 1501 3 40809 40809").replace("END 6000 6", "END 6000 7"),
     RAW_SEQ, "FAIL"),
    ("missing-stop-event", "seq_evdev", PRODUCER_SEQ.replace("STOP 0 3400\n", ""),
     RESULT_SEQ_EVDEV, RAW_SEQ, "FAIL"),
    ("missing-final-zero", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("FB 3400 3 0 0\n", "").replace("END 6000 6", "END 6000 5"),
     RAW_SEQ, "FAIL"),
    ("revibration-after-close", "close_evdev", PRODUCER_CLOSE,
     RESULT_CLOSE.replace("END 6000 2", "FB 2000 3 40809 0\nEND 6000 3"), None, "FAIL"),
    ("close-pass", "close_evdev", PRODUCER_CLOSE, RESULT_CLOSE, None, "PASS"),
    ("truncated-result", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("END 6000 6\n", ""), RAW_SEQ, "FAIL"),
    ("end-count-mismatch", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("END 6000 6", "END 6000 99"), RAW_SEQ, "FAIL"),
    ("duplicate-consecutive", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("FB 1500 3 40809 40809\n", "FB 1500 3 40809 40809\nFB 1501 3 40809 40809\n").replace("END 6000 6", "END 6000 7"),
     RAW_SEQ, "FAIL"),
    ("wrong-value", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("FB 2000 3 0 40809", "FB 2000 3 0 40810"), RAW_SEQ, "FAIL"),
    ("time-before-play", "seq_evdev", PRODUCER_SEQ,
     RESULT_SEQ_EVDEV.replace("FB 1000 3 40809 0", "FB 800 3 40809 0"), RAW_SEQ, "FAIL"),
    ("missing-raw", "seq_evdev", PRODUCER_SEQ, RESULT_SEQ_EVDEV, None, "FAIL"),
    ("multi-pass", "multi_evdev", PRODUCER_MULTI, RESULT_MULTI_OK, None, "PASS"),
    ("multi-id-swap", "multi_evdev", PRODUCER_MULTI, RESULT_MULTI_SWAPPED, None, "FAIL"),
    ("unknown-scenario", "nope", PRODUCER_SEQ, RESULT_SEQ_EVDEV, RAW_SEQ, "FAIL"),
    ("delete-race-pass", "delete_race_evdev", PRODUCER_DELETE, RESULT_DELETE_RACE, None, "PASS"),
    ("delete-race-stale-rejected", "delete_race_evdev", PRODUCER_DELETE, RESULT_DELETE_RACE_STALE, None, "FAIL"),
    ("l3-pass", "l3_seq_evdev", PRODUCER_SEQ, RESULT_SEQ_EVDEV, RAW_SEQ, "PASS", PACKETS_L3),
    ("l3-tampered-packet", "l3_seq_evdev", PRODUCER_SEQ, RESULT_SEQ_EVDEV, RAW_SEQ, "FAIL", PACKETS_L3_TAMPERED),
]


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as td:
        for case in CASES:
            name, scenario, producer, result, raw, expected = case[:6]
            packets = case[6] if len(case) > 6 else None
            ppath = os.path.join(td, name + ".producer.log")
            rpath = os.path.join(td, name + ".result.txt")
            open(ppath, "w").write(producer)
            open(rpath, "w").write(result)
            args = [sys.executable, PARSER, scenario, ppath, rpath]
            if raw is not None:
                rawpath = os.path.join(td, name + ".raw.txt")
                open(rawpath, "w").write(raw)
                args.append(rawpath)
            elif packets is not None:
                args.append(os.devnull)
            if packets is not None:
                pktpath = os.path.join(td, name + ".packets.txt")
                open(pktpath, "w").write(packets)
                args.append(pktpath)
            proc = subprocess.run(args, capture_output=True, text=True)
            verdict = None
            for line in proc.stdout.splitlines():
                if line.startswith("VERDICT="):
                    verdict = line.split("=", 1)[1]
            want_rc = 0 if expected == "PASS" else 1
            ok = verdict == expected and proc.returncode == want_rc
            print(f"{'ok' if ok else 'FAIL'}: {name} verdict={verdict} rc={proc.returncode} (expected {expected})")
            if not ok:
                failures += 1
                print(proc.stdout)
                print(proc.stderr)
    if failures:
        print(f"{failures} parser self-test(s) failed")
        return 1
    print("e2e parser self-tests ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
