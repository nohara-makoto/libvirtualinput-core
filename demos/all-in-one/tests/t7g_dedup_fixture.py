#!/usr/bin/env python3
"""Offline fixture for the t7g_entries dedup regression.

RED (before the product fix): two .desktop entries that share the same
executable but differ by argument (Freedoom Phase 1/2) collapse into one,
because the old code keyed the dedup set on the bare executable name.

GREEN (after the product fix): both distinct-argument entries remain, a true
full-command duplicate is excluded, a missing launcher is excluded, a Hidden
entry is excluded, and a different category is not folded into Games.

Run:  python3 tests/t7g_dedup_fixture.py [path-to-labwc-menu-pipe.py]
Exit 0 = PASS, 1 = FAIL.
"""
from __future__ import annotations

import importlib.util
import os
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DEFAULT_MODULE = REPO / "launcher" / "labwc-menu-pipe.py"


def build_fixture(root: Path) -> Path:
    apps = root / "apps"
    apps.mkdir(parents=True, exist_ok=True)
    bin_dir = root / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)

    def executable(name: str) -> Path:
        p = bin_dir / name
        p.write_text("#!/bin/sh\nexit 0\n")
        p.chmod(0o755)
        return p

    consumer = executable("aio-consumer-run")
    other = executable("other-run")

    def desktop(filename: str, name: str, exec_line: str, extra: str = "",
                category: str = "Games") -> None:
        (apps / filename).write_text(
            "[Desktop Entry]\n"
            "Type=Application\n"
            f"Name={name}\n"
            f"Exec={exec_line}\n"
            "Icon=x\n"
            "Terminal=false\n"
            f"Categories=Game;\n"
            f"X-T7G-Category={category}\n"
            f"{extra}"
        )

    # Distinct arguments on the same wrapper: both must survive.
    desktop("10-phase1.desktop", "Freedoom Phase 1", f"{consumer} --phase1")
    desktop("20-phase2.desktop", "Freedoom Phase 2", f"{consumer} --phase2")
    # True full-command duplicate of Phase 1: must be excluded.
    desktop("30-phase1-copy.desktop", "Freedoom Phase 1 copy", f"{consumer} --phase1")
    # Missing launcher: must be excluded.
    desktop("40-missing.desktop", "Missing Launcher",
            "/nonexistent/aio-consumer-run --phase3")
    # Hidden entry: must be excluded.
    desktop("50-hidden.desktop", "Hidden Entry", f"{other} --hidden",
            "Hidden=true\n")
    # Different category: must not be folded into Games.
    desktop("60-glmark2.desktop", "glmark2", f"{other} --glmark2",
            category="Graphics Tests")
    return apps


def load_module(path: Path):
    spec = importlib.util.spec_from_file_location("t7g_pipe_under_test", path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main() -> int:
    module_path = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_MODULE
    with tempfile.TemporaryDirectory(prefix="t7g_fixture_") as tmp:
        apps = build_fixture(Path(tmp))
        os.environ["T7G_APPS_DIR"] = str(apps)
        mod = load_module(module_path)
        games = mod.t7g_entries("Games")
        graphics = mod.t7g_entries("Graphics Tests")

    failures = []
    game_labels = [label for label, _exe, _icon in games]
    game_execs = [exe for _label, exe, _icon in games]

    if len(games) != 2:
        failures.append(f"Games count={len(games)}, expected 2 (got {game_labels})")
    if "Freedoom Phase 1" not in game_labels:
        failures.append("Phase 1 missing")
    if "Freedoom Phase 2" not in game_labels:
        failures.append("Phase 2 missing (distinct-argument dedup bug)")
    if sum(1 for e in game_execs if e.endswith("--phase1")) != 1:
        failures.append("true full-command duplicate not excluded")
    if any("missing" in e or "/nonexistent/" in e for e in game_execs):
        failures.append("missing launcher not excluded")
    if any("hidden" in e for e in game_execs):
        failures.append("Hidden entry not excluded")
    if len(graphics) != 1 or graphics[0][0] != "glmark2":
        failures.append(f"Graphics Tests count/labels={[(l, e) for l, e, _ in graphics]}")
    if any(label in game_labels for label, _e, _i in graphics):
        failures.append("different category leaked into Games")

    if failures:
        print("FAIL")
        for f in failures:
            print(" -", f)
        return 1
    print("PASS")
    print("Games:", game_labels)
    print("Graphics Tests:", [l for l, _e, _i in graphics])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())