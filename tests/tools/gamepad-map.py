#!/usr/bin/env python3
"""Join the improved SDL2 watcher log with vinputctl JSON snapshots.

Usage: gamepad-map.py <sdl2-watch.log> <list.json> <persist-list.json>

The SDL watcher prints OPEN/REMOVE lines with UTC timestamps, idx, SDL
instance ID, path, GUID and name.  This script reconstructs the current SDL
device set and prints it alongside the vinputctl dynamic/persistent descriptors,
with the known Switch Pro / Xbox 360 mappings.  It is read-only and test-only.
"""
import json
import re
import sys
from pathlib import Path


def parse_sdl(path):
    current = {}
    order = []
    p = Path(path)
    if not p.exists():
        return []
    for line in p.read_text(errors="replace").splitlines():
        m = re.match(
            r"OPEN ts=(\S+) idx=(\d+) inst=(\d+) path=(\S+) guid=(\S+) "
            r"name=(.*?) type=(\S+) buttons=(\d+) axes=(\d+) hats=(\d+) sensors=(\S+)$",
            line,
        )
        if m:
            ts, idx, inst, path, guid, name = m.groups()[:6]
            current[int(inst)] = {
                "ts": ts,
                "idx": int(idx),
                "inst": int(inst),
                "path": path,
                "guid": guid,
                "name": name,
            }
            if int(inst) not in order:
                order.append(int(inst))
            continue
        m = re.match(
            r"REMOVE ts=(\S+) inst=(\d+) idx=(\d+) path=(\S+) guid=(\S+) name=(.*)$",
            line,
        )
        if m:
            current.pop(int(m.group(2)), None)
    return [current[i] for i in order if i in current]


def read_json(path):
    try:
        return json.loads(Path(path).read_text())
    except Exception:
        return {"devices": [], "revision": None}


def fmt(devs):
    if not devs:
        return "  (none)"
    return "\n".join(
        f"  id={d.get('id')} kind={d.get('kind')} name={d.get('name')} "
        f"event={d.get('event_node')} hidraw={d.get('hidraw_node')} "
        f"uniq={d.get('uniq')} phys={d.get('phys')}"
        for d in devs
    )


def main():
    if len(sys.argv) != 4:
        print("usage: gamepad-map.py <sdl2-watch.log> <list.json> <persist-list.json>", file=sys.stderr)
        return 2
    sdl_path, list_path, persist_path = sys.argv[1:4]
    sdl = parse_sdl(sdl_path)
    dyn = read_json(list_path).get("devices", [])
    pers = read_json(persist_path).get("devices", [])

    print("# SDL current devices (reconstructed from OPEN/REMOVE in sdl2-watch.log)")
    if not sdl:
        print("  (none)")
    for d in sdl:
        print(
            f"  idx={d['idx']} inst={d['inst']} path={d['path']} guid={d['guid']} "
            f"name={d['name']} open_ts={d['ts']}"
        )

    print("\n# vinputctl dynamic")
    print(fmt(dyn))
    print("\n# vinputctl persistent")
    print(fmt(pers))

    print("\n# Mapping SDL -> vinputctl")
    for d in sdl:
        path = d["path"]
        guid = d["guid"]
        name = d["name"]
        matches = []
        if "hidraw1000" in path or (
            guid.startswith("030056fb7e0500000920000000006803") and "hidraw1000" in path
        ):
            suf = "0"
        elif "hidraw1001" in path:
            suf = "1"
        elif guid.startswith("0300daca5e0400008e02000014010000") or "event200006" in path:
            suf = None
        else:
            suf = None

        if suf is not None:
            switch = [x for x in dyn if "Switch Pro Controller" in (x.get("name") or "")
                      and (x.get("uniq") or "").endswith(f"/sunshine-gamepad-{suf}")]
            motion = [x for x in dyn if "Motion Sensor" in (x.get("name") or "")
                      and (x.get("uniq") or "").endswith(f"/sunshine-gamepad-{suf}")]
            matches = switch + motion
            print(
                f"  SDL idx={d['idx']} inst={d['inst']} {path} ({name}) "
                f"-> " + (fmt(matches) if matches else "  (no vinputctl match; check uniq)")
            )
        elif guid.startswith("0300daca5e0400008e02000014010000") or "event200006" in path:
            pad = [x for x in pers if x.get("id") == 65539]
            print(
                f"  SDL idx={d['idx']} inst={d['inst']} {path} ({name}) "
                f"-> " + (fmt(pad) if pad else "  (persistent 65539 not in persist JSON)")
            )
        else:
            print(f"  SDL idx={d['idx']} inst={d['inst']} {path} ({name}) -> (no known mapping)")

    print("\n# Mapping vinputctl -> SDL")
    for d in dyn + pers:
        name = d.get("name") or ""
        uniq = d.get("uniq") or ""
        did = d.get("id")
        if "Switch Pro Controller" in name:
            suf = uniq.rsplit("-", 1)[-1] if uniq.endswith("/sunshine-gamepad-0") or uniq.endswith("/sunshine-gamepad-1") else "?"
            want = "/dev/hidraw1000" if suf == "0" else "/dev/hidraw1001" if suf == "1" else ""
            hit = [s for s in sdl if want and want in s["path"]]
            print(
                f"  id={did} {name} uniq={uniq} -> "
                + (f"SDL idx={hit[0]['idx']} inst={hit[0]['inst']} path={hit[0]['path']}" if hit else "SDL gamepad not found (path mismatch)")
            )
        elif "Motion Sensor" in name:
            switch = [x for x in dyn + pers if "Switch Pro Controller" in (x.get("name") or "")
                      and (x.get("uniq") or "") == uniq]
            print(
                f"  id={did} {name} uniq={uniq} -> no SDL gamepad; "
                + (f"paired with {switch[0]['id']} ({switch[0]['name']})" if switch else "no paired Switch Pro found")
            )
        elif did == 65539:
            hit = [s for s in sdl if "event200006" in s["path"] or s["guid"].startswith("0300daca5e0400008e02000014010000")]
            print(
                f"  id={did} {name} -> "
                + (f"SDL idx={hit[0]['idx']} inst={hit[0]['inst']} path={hit[0]['path']}" if hit else "SDL Xbox 360 not found")
            )
        else:
            print(f"  id={did} {name} -> no SDL gamepad (keyboard/mouse/touch/pen or other)")


if __name__ == "__main__":
    raise SystemExit(main())