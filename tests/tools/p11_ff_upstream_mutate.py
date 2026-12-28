#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# Apply a log-level mutation to the logs captured by
# tests/integration/p11_ff_upstream_compare.sh.
#
# Usage: p11_ff_upstream_mutate.py WORKDIR <mutation>
# Mutations:
#   amplitude  : x360 adapter log reports lo=30000 hi=0 for the low-only
#                request (40000/0) -> callback/value mismatch.
#   swap       : swap the low-only / high-only SDL requests in timeline.out.
#   drop_callback : remove all rumble entries of the low-only case from
#                both adapter logs (required callback missing).
#   drop_stop  : remove all zero rumble entries from both adapter logs
#                (stop events missing).
#   sdl_error  : set rc=1 on the amp-10 CALL line in both timeline.out.
import re
import sys


def read_lines(path):
    with open(path) as f:
        return f.read().splitlines()


def write_lines(path, lines):
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def mutate_amplitude(w):
    p = w + "/x360/adapter.log"
    out = []
    done = False
    for line in read_lines(p):
        if not done and "rumble 40000 0 raw" in line:
            line = line.replace("rumble 40000 0", "rumble 30000 0")
            done = True
        out.append(line)
    write_lines(p, out)


def mutate_swap(w):
    for prof in ("switch", "x360"):
        p = "%s/%s/timeline.out" % (w, prof)
        out = []
        for line in read_lines(p):
            if line.startswith("CALL low-only"):
                line = re.sub(r"lo=40000 hi=0", "lo=0 hi=40000", line)
            elif line.startswith("CALL high-only"):
                line = re.sub(r"lo=0 hi=40000", "lo=40000 hi=0", line)
            out.append(line)
        write_lines(p, out)


def is_low_only_switch_entry(line):
    m = re.match(r"^\d+ rumble (\d+) (\d+) raw (.+)$", line)
    if not m:
        return False
    if m.group(1) != "40809" or m.group(2) != "40809":
        return False
    hexpart = m.group(3).split()
    if len(hexpart) < 10:
        return False
    # left frame (offset 2..5) = strong, right frame (offset 6..9) = zero
    return hexpart[6:10] == ["00", "01", "40", "40"]


def mutate_drop_callback(w):
    for prof in ("switch", "x360"):
        p = "%s/%s/adapter.log" % (w, prof)
        out = []
        for line in read_lines(p):
            if prof == "x360" and "rumble 40000 0 raw" in line:
                continue
            if prof == "switch" and is_low_only_switch_entry(line):
                continue
            out.append(line)
        write_lines(p, out)


def mutate_drop_stop(w):
    for prof in ("switch", "x360"):
        p = "%s/%s/adapter.log" % (w, prof)
        out = []
        for line in read_lines(p):
            if "rumble 0 0 raw" in line:
                continue
            out.append(line)
        write_lines(p, out)


def mutate_sdl_error(w):
    for prof in ("switch", "x360"):
        p = "%s/%s/timeline.out" % (w, prof)
        out = []
        for line in read_lines(p):
            if line.startswith("CALL amp-10"):
                line = re.sub(r"rc=0$", "rc=1", line)
            out.append(line)
        write_lines(p, out)


MUTATORS = {
    "amplitude": mutate_amplitude,
    "swap": mutate_swap,
    "drop_callback": mutate_drop_callback,
    "drop_stop": mutate_drop_stop,
    "sdl_error": mutate_sdl_error,
}


def main():
    if len(sys.argv) != 3 or sys.argv[2] not in MUTATORS:
        print("usage: p11_ff_upstream_mutate.py WORKDIR <mutation>", file=sys.stderr)
        return 2
    MUTATORS[sys.argv[2]](sys.argv[1])
    return 0


if __name__ == "__main__":
    sys.exit(main())
