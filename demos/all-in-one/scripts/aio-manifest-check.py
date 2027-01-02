#!/usr/bin/env python3
"""Validate CLEAN-MANIFEST.sha256 and REPRO-MANIFEST.tsv against the tree.

The manifests are a strict current file ledger (plus the directed exclusion of
the manifests themselves):

  CLEAN-MANIFEST.sha256 : "mode sha256 path" for every tracked file except
      CLEAN-MANIFEST.sha256 itself.  It includes REPRO-MANIFEST.tsv.
  REPRO-MANIFEST.tsv    : TSV "kind name path sha256 size_bytes note" for every
      tracked file except REPRO-MANIFEST.tsv and CLEAN-MANIFEST.sha256.  It
      carries an explicit self-exclusion comment and must not list either
      manifest.

This checker proves coverage, exact SHA-256/size, tracked mode, field shape and
the self-exclusion; it does not rely on a self-reported "updated" claim.
Exit 0 only when every check passes.
"""

import argparse
import hashlib
import os
import re
import subprocess
import sys

CLEAN = "CLEAN-MANIFEST.sha256"
REPRO = "REPRO-MANIFEST.tsv"
HEADER = "kind\tname\tpath\tdigest_or_sha\tsize_bytes\tnote"
HEX64 = re.compile(r"^[0-9a-f]{64}$")
MODES = {"100644", "100755", "120000"}
FILE_KINDS = {
    "file", "doc", "recipe", "source", "test", "script", "input", "license",
    "build", "runtime", "payload",
}


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def work_mode(path):
    m = os.stat(path).st_mode
    if (m & 0o170000) == 0o120000:
        return "120000"
    if (m & 0o170000) == 0o100000:
        return "100755" if (m & 0o111) else "100644"
    return None


def git_mode(root, path):
    try:
        out = subprocess.check_output(
            ["git", "-C", root, "ls-files", "-s", "--", path],
            text=True, stderr=subprocess.DEVNULL,
        ).strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None
    if not out:
        return None
    return out.split()[0]


def tracked_files(root, tracked_arg):
    if tracked_arg:
        with open(tracked_arg, encoding="utf-8") as f:
            return [line.strip() for line in f
                    if line.strip() and not line.startswith("#")]
    try:
        inside = subprocess.check_output(
            ["git", "-C", root, "rev-parse", "--is-inside-work-tree"],
            text=True, stderr=subprocess.DEVNULL,
        ).strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        inside = "false"
    if inside == "true":
        out = subprocess.check_output(
            ["git", "-C", root, "ls-files", "--cached", "--others",
             "--exclude-standard"],
            text=True,
        )
        return out.splitlines()
    # Fallback: every regular file under the root except the manifests themselves.
    result = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in {".git"})
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root)
            if rel in {CLEAN, REPRO}:
                continue
            result.append(rel)
    return result


def parse_clean(path):
    entries = {}
    errors = []
    with open(path, encoding="utf-8") as f:
        for lineno, raw in enumerate(f, 1):
            line = raw.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split(" ")
            if len(parts) != 3 or any(p == "" for p in parts):
                errors.append(f"CLEAN line {lineno}: expected 3 fields, got {len(parts)}: {line!r}")
                continue
            mode, digest, rel = parts
            if mode not in MODES:
                errors.append(f"CLEAN line {lineno}: invalid mode {mode!r}")
            if not HEX64.match(digest):
                errors.append(f"CLEAN line {lineno}: invalid sha256 {digest!r}")
            if rel in entries:
                errors.append(f"CLEAN line {lineno}: duplicate path {rel!r}")
            entries[rel] = (mode, digest)
    return entries, errors


def parse_repro(path):
    rows = {}
    errors = []
    header_seen = False
    comment_seen = False
    with open(path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    if not lines or lines[0] != HEADER:
        errors.append("REPRO: missing exact header line")
        return rows, errors
    header_seen = True
    for lineno, line in enumerate(lines[1:], 2):
        if not line:
            continue
        if line.startswith("#"):
            if "self-exclusion" in line and REPRO in line and CLEAN in line:
                comment_seen = True
            continue
        parts = line.split("\t")
        if len(parts) != 6:
            errors.append(f"REPRO line {lineno}: expected 6 TSV fields, got {len(parts)}")
            continue
        kind, name, rel, digest, size_s, note = parts
        if kind not in FILE_KINDS:
            errors.append(f"REPRO line {lineno}: invalid kind {kind!r}")
        if not name or not rel or not note:
            errors.append(f"REPRO line {lineno}: empty name/path/note")
        if not HEX64.match(digest):
            errors.append(f"REPRO line {lineno}: invalid sha256 {digest!r}")
        if not size_s.isdigit():
            errors.append(f"REPRO line {lineno}: invalid size {size_s!r}")
        if rel in {REPRO, CLEAN}:
            errors.append(f"REPRO line {lineno}: manifest self-reference {rel!r}")
        if rel in rows:
            errors.append(f"REPRO line {lineno}: duplicate path {rel!r}")
        rows[rel] = (kind, name, digest, int(size_s), note)
    if not header_seen:
        errors.append("REPRO: missing header")
    if not comment_seen:
        errors.append("REPRO: missing explicit self-exclusion comment")
    return rows, errors


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", default=".", help="repository root (default: .)")
    ap.add_argument("--tracked", help="file listing tracked paths (otherwise git or walk)")
    args = ap.parse_args()

    root = os.path.abspath(args.root)
    clean_path = os.path.join(root, CLEAN)
    repro_path = os.path.join(root, REPRO)
    failures = []

    for p in (clean_path, repro_path):
        if not os.path.isfile(p):
            failures.append(f"missing manifest: {p}")

    tracked = tracked_files(root, args.tracked)
    expected_clean = [p for p in tracked if p != CLEAN]
    expected_repro = [p for p in tracked if p not in {REPRO, CLEAN}]

    clean, clean_err = parse_clean(clean_path) if os.path.isfile(clean_path) else ({}, ["missing CLEAN"])
    repro, repro_err = parse_repro(repro_path) if os.path.isfile(repro_path) else ({}, ["missing REPRO"])
    failures.extend(clean_err)
    failures.extend(repro_err)

    def mode_for(rel):
        gm = git_mode(root, rel)
        if gm:
            return gm
        full = os.path.join(root, rel)
        return work_mode(full) if os.path.isfile(full) else None

    for rel in sorted(set(expected_clean) - set(clean)):
        failures.append(f"CLEAN coverage missing: {rel}")
    for rel in sorted(set(clean) - set(expected_clean)):
        failures.append(f"CLEAN extra path: {rel}")
    for rel in sorted(set(expected_repro) - set(repro)):
        failures.append(f"REPRO coverage missing: {rel}")
    for rel in sorted(set(repro) - set(expected_repro)):
        failures.append(f"REPRO extra path: {rel}")

    for rel in sorted(set(clean) & set(expected_clean)):
        full = os.path.join(root, rel)
        if not os.path.isfile(full) or os.path.islink(full):
            failures.append(f"CLEAN path not a regular file: {rel}")
            continue
        mode, digest = clean[rel]
        want_mode = mode_for(rel)
        if want_mode and mode != want_mode:
            failures.append(f"CLEAN mode mismatch: {rel} manifest={mode} tree={want_mode}")
        want_sha = sha256_file(full)
        if digest != want_sha:
            failures.append(f"CLEAN digest mismatch: {rel} manifest={digest} tree={want_sha}")

    for rel in sorted(set(repro) & set(expected_repro)):
        full = os.path.join(root, rel)
        if not os.path.isfile(full) or os.path.islink(full):
            failures.append(f"REPRO path not a regular file: {rel}")
            continue
        kind, name, digest, size, note = repro[rel]
        if name != os.path.basename(rel):
            failures.append(f"REPRO name mismatch: {rel} name={name!r} basename={os.path.basename(rel)!r}")
        want_sha = sha256_file(full)
        if digest != want_sha:
            failures.append(f"REPRO digest mismatch: {rel} manifest={digest} tree={want_sha}")
        want_size = os.path.getsize(full)
        if size != want_size:
            failures.append(f"REPRO size mismatch: {rel} manifest={size} tree={want_size}")
        clean_entry = clean.get(rel)
        if clean_entry and clean_entry[1] != digest:
            failures.append(f"REPRO/CLEAN digest conflict: {rel}")

    print(f"tracked={len(tracked)} clean_entries={len(clean)} repro_rows={len(repro)}")
    print(f"expected_clean={len(expected_clean)} expected_repro={len(expected_repro)}")
    print(f"excluded_self=CLEAN-MANIFEST.sha256 excluded_from_repro=REPRO-MANIFEST.tsv,CLEAN-MANIFEST.sha256")
    if failures:
        print(f"MANIFEST_CHECK FAIL ({len(failures)} problem(s))")
        for f in failures:
            print(f"  - {f}")
        return 1
    print("MANIFEST_CHECK PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())