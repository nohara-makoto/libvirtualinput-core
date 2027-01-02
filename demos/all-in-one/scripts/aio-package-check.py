#!/usr/bin/env python3
"""Host-side package ledger checker for the AIO image.

Contract:
  - docs/aio-package-delta.txt lists the delta packages (432 -> 448) with
    version/size/SHA-256/signed-snapshot URI; rows must be unique, have a
    numeric size, 64-hex SHA-256 and a snapshot URI.
  - The image's main_packages/aio_packages labels must be present and integers;
    aio_packages must equal the runtime count of genuinely installed packages
    (dpkg status ii, not all dpkg-query records / not held or residual entries).
  - Runtime installed count must equal main_packages + ledger rows; every delta
    package must be installed (ii) with the ledger version; sudo must be in the
    ledger and installed with the ledger version.
  - The base apt sources must show the signed snapshot pin
    (20261231T000000Z, Debian archive keyring, Check-Valid-Until: no).
  - The previous pre-SSH candidate is 448/453 with static label 448 and
    runtime 448 (old-candidate-specific); use --expect-count 448 and
    --allow-label-mismatch to document that state, or run the next final build
    with label 448 and default mode (which must pass).

No build, demo start, GPU/SSH listener, host publish, or network use.
"""

import argparse
import json
import re
import subprocess
import sys

DELTA = "docs/aio-package-delta.txt"
HEX64 = re.compile(r"^[0-9a-f]{64}$")
SNAPSHOT = "20261231T000000Z"
SIGNED_BY = "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg"
CVI = "Check-Valid-Until: no"
FORBIDDEN = {
    "wine", "wine64", "wine-stable", "wine32", "wine32:i386", "wine64:i386",
    "dosbox", "dosbox-x", "emulators", "gens", "mednafen", "snes9x", "mgba",
    "duckstation",
}


def run(cmd):
    return subprocess.run(cmd, text=True, capture_output=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("image")
    ap.add_argument("--expect-count", type=int,
                    help="expected runtime installed count (overrides label comparison)")
    ap.add_argument("--allow-label-mismatch", action="store_true",
                    help="document the fixed old candidate's stale 447 label vs runtime 448")
    args = ap.parse_args()

    problems = []
    rows = []
    with open(DELTA, encoding="utf-8") as f:
        for lineno, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) != 5:
                problems.append(f"delta line {lineno}: expected 5 TSV fields, got {len(parts)}")
                continue
            pkg, ver, size, sha, uri = parts
            if not size.isdigit():
                problems.append(f"delta line {lineno}: invalid size {size!r}")
            if not HEX64.match(sha):
                problems.append(f"delta line {lineno}: invalid sha256 {sha!r}")
            if not uri.startswith("https://snapshot.debian.org/"):
                problems.append(f"delta line {lineno}: URI is not a snapshot URI: {uri!r}")
            rows.append((pkg, ver))

    seen = set()
    for pkg, _ver in rows:
        if pkg in seen:
            problems.append(f"duplicate delta package row: {pkg}")
        seen.add(pkg)

    labels = run(["podman", "image", "inspect", args.image, "--format",
                  '{{json .Config.Labels}}'])
    if labels.returncode != 0:
        print(f"PACKAGE_CHECK FAIL: cannot inspect image: {labels.stderr.strip()}")
        return 1
    try:
        label_obj = json.loads(labels.stdout.strip() or "{}")
    except json.JSONDecodeError:
        print("PACKAGE_CHECK FAIL: image labels are not valid JSON")
        return 1
    main_pkgs = label_obj.get("org.libvirtualinput.main_packages")
    aio_label = label_obj.get("org.libvirtualinput.aio_packages")
    if main_pkgs is None:
        problems.append("main_packages label missing")
    if aio_label is None:
        problems.append("aio_packages label missing")
    try:
        main_pkgs_i = int(main_pkgs)
    except (TypeError, ValueError):
        problems.append(f"main_packages label missing/invalid: {main_pkgs!r}")
        main_pkgs_i = None
    try:
        aio_label_i = int(aio_label)
    except (TypeError, ValueError):
        problems.append(f"aio_packages label missing/invalid: {aio_label!r}")
        aio_label_i = None

    query = (
        "dpkg-query -W -f='${Package} ${Version} ${db:Status-Abbrev}\\n' 2>/dev/null; "
        "printf 'RECORDS '; dpkg -l 2>/dev/null | wc -l; "
        "printf 'SUDOVERSION '; dpkg-query -W -f='${Version}' sudo 2>/dev/null || echo missing; printf '\\n'; "
        "printf 'SOURCES\\n'; "
        "grep -RhE 'snapshot.debian.org|20261231T000000Z|Signed-By|Check-Valid-Until' "
        "/etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null || true"
    )
    q = run(["podman", "run", "--rm", "--pull=never", "--network", "none",
             "--entrypoint", "/bin/sh", args.image, "-c", query])
    if q.returncode != 0:
        print(f"PACKAGE_CHECK FAIL: container query failed: {q.stderr.strip()}")
        return 1

    entries = []
    records = None
    sudo_version = None
    sources = []
    in_sources = False
    for line in q.stdout.splitlines():
        if line.startswith("RECORDS "):
            try:
                records = int(line.split()[1])
            except (IndexError, ValueError):
                problems.append("bad RECORDS output")
        elif line.startswith("SUDOVERSION "):
            sudo_version = line.split(None, 1)[1] if len(line.split()) > 1 else "missing"
        elif line == "SOURCES":
            in_sources = True
        elif in_sources:
            if line.startswith(("URIs:", "Signed-By:", "Check-Valid-Until:")):
                sources.append(line)
        elif " " in line:
            parts = line.split()
            if len(parts) >= 3:
                entries.append((parts[0], parts[1], parts[2][:2]))

    installed = [e for e in entries if e[2] == "ii"]
    total = len(installed)
    print(f"runtime_installed={total} dpkg_records={records} "
          f"main_packages={main_pkgs} aio_packages_label={aio_label} "
          f"sudo_version={sudo_version} delta_members={len(rows)}")

    if main_pkgs_i is not None and total != main_pkgs_i + len(rows):
        problems.append(f"runtime {total} != main {main_pkgs_i} + delta {len(rows)} "
                        f"({main_pkgs_i + len(rows)})")
    if args.expect_count is not None and total != args.expect_count:
        problems.append(f"--expect-count {args.expect_count} != runtime {total}")
    if aio_label_i is not None and aio_label_i != total:
        msg = f"aio_packages label {aio_label_i} != runtime installed {total}"
        if args.allow_label_mismatch:
            print(f"WARNING: {msg} (allowed by --allow-label-mismatch; "
                  f"old-candidate-specific, next final build must use {total})")
        else:
            problems.append(msg)

    sudo_row = next((r for r in rows if r[0] == "sudo"), None)
    if sudo_row is None:
        problems.append("ledger has no sudo row")
    elif sudo_version != sudo_row[1]:
        problems.append(f"sudo version {sudo_version!r} != ledger {sudo_row[1]!r}")

    for pkg, ver in rows:
        got = [e for e in entries if e[0] == pkg]
        if not got:
            problems.append(f"delta member {pkg} missing")
            continue
        good = [e for e in got if e[2] == "ii" and e[1] == ver]
        if not good:
            detail = "; ".join(f"{e[0]} {e[1]} {e[2]}" for e in got)
            problems.append(f"delta member {pkg} not cleanly installed with ledger "
                            f"version {ver!r} (entries: {detail})")

    src_text = "\n".join(sources)
    for required in (SNAPSHOT, SIGNED_BY, CVI):
        if required not in src_text:
            problems.append(f"base apt sources missing signed-snapshot pin: {required}")

    for pkg in FORBIDDEN:
        base = pkg.split(":", 1)[0]
        if any(e[2] == "ii" and (e[0] == pkg or e[0].split(":", 1)[0] == base)
               for e in installed):
            problems.append(f"forbidden Wine/Emulators package present: {pkg}")

    if problems:
        print("PACKAGE_CHECK FAIL")
        for p in problems:
            print(f"  - {p}")
        return 1
    print("PACKAGE_CHECK PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())