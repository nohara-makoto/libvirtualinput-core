#!/usr/bin/env python3
"""Exact B4 .dsc Checksums-Sha256 comparison for the recorded source ledger.

Downloads only the 15 small .dsc files from docs/B4-SOURCE-LEDGER.txt, verifies
each .dsc SHA256/size, and compares every recorded orig/debian/l10n entry
(filename, SHA256, size) against the .dsc Checksums-Sha256 stanza.  No tar/l10n
artifacts are downloaded.  Exit 0 only if all 15 packages match.

Usage: python3 tests/compare_dsc_checksums.py
"""
import hashlib, os, re, subprocess, sys, pathlib

ledger = pathlib.Path('docs/B4-SOURCE-LEDGER.txt').read_text(errors='replace')
sections = re.split(r'^=== (.+) ===$', ledger, flags=re.M)
outdir = os.environ.get('AIO_DSC_DIR', '/tmp/aio-dsc-check')
os.makedirs(outdir, exist_ok=True)

def entries_of(body):
    return re.findall(r"^'([^']+)'\s+(\S+)\s+(\d+)\s+SHA256:([0-9a-f]{64})", body, re.M)

def sha256_file(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for c in iter(lambda: f.read(1 << 20), b''):
            h.update(c)
    return h.hexdigest()

def parse_dsc_checksums(text):
    # Collect lines in the Checksums-Sha256 stanza: "<sha> <size> <filename>"
    in_block = False
    rows = []
    for line in text.splitlines():
        if line.startswith('Checksums-Sha256:'):
            in_block = True
            continue
        if in_block:
            if not line.strip():
                if rows:
                    break
                continue
            m = re.match(r'^\s*([0-9a-f]{64})\s+(\d+)\s+(\S+)\s*$', line)
            if m:
                rows.append((m.group(1), int(m.group(2)), m.group(3)))
            elif line.startswith(('Checksums-', 'Files:', 'Directory:', 'Package:', 'Version:', 'Maintainer:')):
                break
    return rows

total_files = 0
problems = []
pkg_count = 0
for i in range(1, len(sections) - 1, 2):
    pkg = sections[i].strip()
    if pkg == 'sources':
        continue
    pkg_count += 1
    body = sections[i + 1]
    entries = entries_of(body)
    dsc = next((e for e in entries if e[1].endswith('.dsc')), None)
    if dsc is None:
        problems.append((pkg, 'NO_DSC'))
        continue
    uri, fn, size, sha = dsc
    local = os.path.join(outdir, pkg.replace('/', '_') + '.dsc')
    r = subprocess.run(['curl', '-fsSL', '--max-time', '60', uri, '-o', local], capture_output=True)
    if r.returncode != 0:
        problems.append((pkg, 'DESC_DOWNLOAD_FAIL', r.stderr[:120].decode(errors='replace')))
        continue
    actual_sha = sha256_file(local)
    actual_size = os.path.getsize(local)
    if actual_sha != sha or actual_size != int(size):
        problems.append((pkg, 'DSC_HASH_OR_SIZE_MISMATCH', actual_sha, sha, actual_size, size))
        continue
    dsc_text = pathlib.Path(local).read_text(errors='replace')
    rows = parse_dsc_checksums(dsc_text)
    dsc_map = {fn: (h, sz) for h, sz, fn in rows}
    ledger_map = {e[1]: (e[3], int(e[2])) for e in entries if e[1] != dsc[1]}
    missing = sorted(set(ledger_map) - set(dsc_map))
    extra = sorted(set(dsc_map) - set(ledger_map))
    mism = []
    for fn in sorted(set(ledger_map) & set(dsc_map)):
        if ledger_map[fn] != dsc_map[fn]:
            mism.append((fn, ledger_map[fn], dsc_map[fn]))
    total_files += len(ledger_map)
    if missing or extra or mism:
        problems.append((pkg, 'DSC_CHECKSUM_DIFF', missing[:5], extra[:5], mism[:3]))
    else:
        print(f'OK {pkg}: dsc {sha[:16]}… files={len(ledger_map)} all sha256+size match')

print('packages', pkg_count, 'files_compared', total_files, 'problems', len(problems))
for p in problems:
    print('PROBLEM', p)
sys.exit(1 if problems else 0)
