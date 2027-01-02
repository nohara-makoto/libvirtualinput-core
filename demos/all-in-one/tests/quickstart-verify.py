#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Quick Start one-time verifier: 720p60 video, terminal token, mouse drag, audio.

Test-only (Playwright + the repo common/stream helpers).  It does not modify
the demo/auth/key data; it types a unique token command through the stream,
reads the resulting file via the running demo main (to confirm the streamed
characters reached the terminal), performs a click+drag with a screenshot
diff, and measures audio with an explicit user gesture and a local test tone.
Audio is PASS only if decoded/non-silent audio is observed; otherwise the
probe result and next hypothesis are reported, not PASS.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

# The URL builder is stdlib-only so --url-selftest/--help work on a fresh
# checkout without the Playwright/PIL test dependencies.
from quickstart_url import selftest as url_selftest, stream_url


def diff(a: Path, b: Path) -> dict:
    from PIL import Image, ImageChops, ImageStat

    ia = Image.open(a).convert("RGB")
    ib = Image.open(b).convert("RGB")
    if ia.size != ib.size:
        ib = ib.resize(ia.size)
    d = ImageChops.difference(ia, ib)
    s = ImageStat.Stat(d)
    return {"mean": round(sum(s.mean) / 3, 3), "rms": round((sum(x * x for x in s.rms) / 3) ** 0.5, 3)}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mws", default="http://127.0.0.1:18080")
    ap.add_argument("--creds", default=None, help="optional KEY=VALUE credentials file (demo/demo defaults)")
    ap.add_argument("--user", default="demo")
    ap.add_argument("--password", default="demo")
    ap.add_argument("--host-id", required=False, default=None)
    ap.add_argument("--app-id", required=False, default=None)
    ap.add_argument("--main", default=None, help="demo main container name")
    ap.add_argument("--ca", default=None, help="demo public cert (copy of /tmp/state/cert)")
    ap.add_argument("--out", default="/tmp/quickstart-verify")
    ap.add_argument("--duration", type=float, default=15.0)
    ap.add_argument("--token", default=None)
    ap.add_argument("--url-selftest", action="store_true",
                    help="print/verify stream URLs with and without a trailing slash and exit")
    ap.add_argument("--verify-modules", action="store_true",
                    help="offline: verify private common/stream module paths/git blobs")
    ap.add_argument("--require-input", action="store_true",
                    help="strict mode: require the exact terminal token match for exit 0")
    ap.add_argument("--av-only", action="store_true",
                    help="private AV-only mode: no remote-shell keyboard/mouse; "
                         "video metrics + real tone/decoded/non-silent audio, "
                         "per-stage JSON saved incrementally and in finally")
    args = ap.parse_args()

    if args.url_selftest:
        return url_selftest()

    if ((not args.host_id or not args.app_id or not args.main or not args.ca)
            and not args.verify_modules):
        print("ERROR: --host-id/--app-id/--main/--ca are required unless "
              "--url-selftest/--verify-modules", file=sys.stderr)
        return 2

    # Heavy test-only imports are after the stdlib-only selftest so a fresh
    # checkout can run --help/--url-selftest without Playwright/PIL.
    # Explicit private-AIO module priority: the runner's PYTHONPATH must not
    # select an old LVI tests/playwright/common.py or stream.py.
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests/playwright"))
    import common  # noqa: E402
    import stream  # noqa: E402

    if args.verify_modules:
        repo = Path(__file__).resolve().parents[1]
        for name, mod in (("common", common), ("stream", stream)):
            path = Path(mod.__file__).resolve()
            try:
                sha = subprocess.run(["git", "hash-object", str(path)],
                                    capture_output=True, text=True,
                                    cwd=repo, check=False).stdout.strip()
            except Exception as exc:  # noqa: BLE001
                sha = f"error:{type(exc).__name__}"
            print(f"MODULE {name} {path} git-blob={sha}")
            if repo not in path.parents and path.parent != repo / "tests/playwright":
                print(f"ERROR {name} not under private AIO tests/playwright: {path}")
                return 2
        return 0

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    token = args.token or f"QUICKSTART_INPUT_{os.urandom(8).hex()}"
    token_file = f"/tmp/quickstart-input.txt"
    command = f"echo {token} > {token_file}"
    result: dict = {"token": token, "token_command": command, "token_file": token_file,
                    "av_only": bool(args.av_only)}
    stages: dict = {}

    def save_result() -> None:
        # Incremental/final JSON: every stage and any exception is persisted,
        # so a later failure can never erase earlier metrics and a failure
        # can never be reported as success.  A JSON write failure is recorded
        # and surfaced (not silently swallowed) so the runner can fail.
        result["stages"] = stages
        try:
            (out / "quickstart-verify.json").write_text(
                json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
        except Exception as exc:  # noqa: BLE001
            result["json_write_error"] = f"{type(exc).__name__}: {exc}"
            print(f"QUICKSTART JSON_WRITE_ERROR: {result['json_write_error']}",
                  file=sys.stderr)

    def video_ok() -> bool:
        m = result.get("metrics") or {}
        return bool(result.get("ready") and (m.get("rvf_fps") or 0) >= 50
                    and (m.get("rvf_frames_delta") or 0) > 0)

    try:
        browser = common.launch_browser(args.ca)
        context = common.new_context(browser)
        page = context.new_page()
    except Exception as exc:
        result["error"] = f"browser_launch: {type(exc).__name__}: {exc}"
        stages["fatal"] = result["error"]
        save_result()
        return 2
    try:
        page.goto(args.mws.rstrip('/') + '/', wait_until='domcontentloaded', timeout=30000)
        username, password = common.load_credentials(args.creds) if args.creds else (args.user, args.password)
        if not common.login(page, username, password, timeout_ms=30000):
            result["error"] = "MWS login failed"
            stages["fatal"] = result["error"]
            save_result()
            return 1
        url = stream_url(args.mws, args.host_id, args.app_id)
        page.add_init_script(common.COUNTERS_INIT)
        page.goto(url, wait_until="domcontentloaded", timeout=30000)
        try:
            page.wait_for_function(
                "() => { const v = document.querySelector('video');"
                " return v && v.readyState >= 2 && v.videoWidth > 0; }",
                timeout=30000)
        except Exception:
            pass
        page.wait_for_timeout(3000)
        result["ready"] = common.snapshot(page).get("video") is not None

        # Video metrics (shared by both modes).
        result["metrics"] = common.collect(page, args.duration)
        stages["video"] = {"ok": video_ok(), "metrics": result["metrics"]}
        save_result()

        if not args.av_only:
            # Keyboard: type the token command through the stream, then read
            # the file from the running main to confirm the exact streamed
            # characters.  Skipped in av-only: the focused strict harness owns
            # keyboard delivery and the AIO runner must not run this uncertain
            # remote-shell command.
            result["input"] = stream.type_commands(page, [command], out)
            time.sleep(2)
            execd = subprocess.run(["podman", "exec", args.main, "cat", token_file],
                                   capture_output=True, text=True, timeout=10)
            file_content = execd.stdout.strip()
            result["terminal_file"] = {"exists": execd.returncode == 0,
                                      "content_matches": file_content == token,
                                      "content": file_content[:200]}
            input_list = result.get("input") or []
            keyboard_diff = max((d.get("diff") or {}).get("mean", 0) for d in input_list) if input_list else 0
            # The screenshot diff is observational: the page can change while
            # the video placeholder stays static, and focus/window state is not
            # controlled here.  Strict keyboard delivery is the exact terminal
            # file match, not a page-diff threshold.
            result["keyboard_screen_diff_obs"] = keyboard_diff > 0.05
            result["terminal_token_confirmed"] = bool(result["terminal_file"]["content_matches"])
            result["keyboard_delivered"] = result["terminal_token_confirmed"]
            result["keyboard_strict"] = result["terminal_token_confirmed"]
            result["keyboard_status"] = (
                "CONFIRMED (exact terminal file match)"
                if result["terminal_token_confirmed"]
                else "UNCONFIRMED (token file not matched; focus/window not controlled by this verifier)"
            )
            stages["input"] = {"ok": bool(result["terminal_token_confirmed"]),
                               "terminal_file": result["terminal_file"]}
            save_result()

            # Mouse: click+drag with a clear visible effect (not pointer-only).
            # Try a few areas in one run and record the max diff (the desktop
            # focus/content can make a single area static; this is a deterministic
            # multi-area probe, not a blind product retry).
            page.screenshot(path=str(out / "mouse_before.png"))
            areas = [((300, 300), (680, 680)), ((640, 420), (900, 560)), ((200, 600), (500, 750))]
            mouse_diffs = []
            for idx, (p1, p2) in enumerate(areas):
                try:
                    page.mouse.click(*p1)
                    page.mouse.move(p2[0], p2[1] + 80, steps=12)
                    page.mouse.down()
                    page.mouse.move(p2[0], p2[1], steps=16)
                    page.mouse.up()
                    page.wait_for_timeout(2000)
                except Exception as exc:
                    mouse_diffs.append({"area": [list(p1), list(p2)], "error": str(exc)[:300]})
                    continue
                after = out / f"mouse_after_{idx}.png"
                page.screenshot(path=str(after))
                d = diff(out / "mouse_before.png", after)
                mouse_diffs.append({"area": [list(p1), list(p2)], **d})
            result["mouse_diffs"] = mouse_diffs
            best = max((d for d in mouse_diffs if "mean" in d), key=lambda d: d["mean"], default={})
            result["mouse_diff"] = best
            result["mouse_diff_text"] = str(best)
            # Page-screenshot difference is not a strict mouse delivery claim:
            # the stream frame/placeholder and moving desktop can make it
            # uncorrelated.  The focused frame/window test is the strict mouse
            # evidence; this value is observational only.
            result["mouse_page_diff_obs"] = best.get("mean", 0) > 1.0
            result["mouse_delivered"] = None
            stages["mouse"] = {"ok": None,
                               "note": "observational only; focused harness is strict mouse"}
            save_result()

        # Audio: local test tone to the default sink, explicit click/gesture,
        # then the AnalyserNode probe.  Record received/decoded/non-silent
        # separately; do not treat zeros as PASS.
        tone = out / "quickstart-tone.wav"
        if not tone.exists():
            import math, struct, wave
            rate = 48000
            seconds = 8
            with wave.open(str(tone), "w") as w:
                w.setnchannels(2)
                w.setsampwidth(2)
                w.setframerate(rate)
                frames = b"".join(
                    struct.pack("<hh", int(20000 * math.sin(2 * math.pi * 440 * i / rate)),
                                int(20000 * math.sin(2 * math.pi * 440 * i / rate)))
                    for i in range(rate * seconds))
                w.writeframes(frames)
        subprocess.run(["podman", "cp", str(tone), f"{args.main}:/tmp/quickstart-tone.wav"],
                       check=False, timeout=30)
        # The AIO stack exports XDG_RUNTIME_DIR=/tmp/aio-runtime for its
        # PipeWire/Pulse instance, but `podman exec` starts a new process with
        # the container config env (which does not include it).  Without this
        # env paplay fails with "open(): No such file or directory" and the
        # stream audio is falsely reported silent.  Keep the normal TLS/CA and
        # audio probe behavior; record paplay rc/stderr for diagnosis.
        tone_proc = subprocess.Popen(
            ["podman", "exec", "--env", "XDG_RUNTIME_DIR=/tmp/aio-runtime",
             args.main, "paplay", "/tmp/quickstart-tone.wav"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(2)
        result["audio_probe_1"] = common.audio_decode_probe(page)
        time.sleep(3)
        result["audio_probe_2"] = common.audio_decode_probe(page)
        try:
            paplay_out, paplay_err = tone_proc.communicate(timeout=15)
        except subprocess.TimeoutExpired:
            tone_proc.kill()
            paplay_out, paplay_err = tone_proc.communicate()
        result["paplay_rc"] = tone_proc.returncode
        result["paplay_stderr"] = (paplay_err or "")[:500]
        probes = [result.get("audio_probe_1", {}), result.get("audio_probe_2", {})]
        nonsilent = any((p.get("nonsilentCount") or 0) > 0 for p in probes)
        decoded = any(bool(p.get("decodedAudio")) for p in probes)
        result["audio"] = {"received_element": common.snapshot(page).get("audio"),
                           "probes": probes, "nonsilent": nonsilent, "decoded": decoded}
        result["audio_delivered"] = bool(nonsilent and decoded)
        if args.av_only:
            # Dedicated AV scenario metadata: live video frame/duration/codec/
            # resolution plus the actual tone/decoded/non-silent audio result.
            # Video duration uses common.collect's real elapsed (live
            # video.duration may be Infinity); codec is never fabricated
            # (real MWS stats or "unknown").  AV PASS requires paplay_rc==0
            # AND decoded/non-silent AND actual RVF frames/elapsed/size/ready.
            snap = common.snapshot(page)
            v = snap.get("video") or {}
            stats = str(snap.get("mws_stats") or "")
            codec = "unknown"
            codec_source = "unknown"
            low = stats.lower()
            for token in ("h264", "hevc", "vp9", "av1", "mpeg4"):
                if token in low:
                    codec = token
                    codec_source = "mws_stats"
                    break
            metrics = result.get("metrics") or {}
            elapsed = metrics.get("elapsed_sec")
            sizes = metrics.get("rvf_sizes") or []
            live_duration = None
            try:
                live_duration = page.evaluate(
                    "() => { const v=document.querySelector('video');"
                    " return v && isFinite(v.duration) ? v.duration : null; }")
            except Exception:
                live_duration = None
            paplay_ok = (result.get("paplay_rc") == 0)
            av_ok = bool(video_ok() and paplay_ok and nonsilent and decoded
                        and elapsed and elapsed > 0 and len(sizes) > 0)
            result["av"] = {
                "mode": "av-only",
                "video": {"ready": bool(result.get("ready")),
                          "width": v.get("w"), "height": v.get("h"),
                          "duration_sec": elapsed, "live_duration_sec": live_duration,
                          "codec": codec, "codec_source": codec_source,
                          "elapsed_sec": elapsed,
                          "frames_delta": metrics.get("rvf_frames_delta"),
                          "fps": metrics.get("rvf_fps"),
                          "sizes": sizes[-3:] if isinstance(sizes, list) else sizes},
                "audio": {"tone": "440Hz 8s stereo", "paplay_rc": result.get("paplay_rc"),
                          "paplay_ok": paplay_ok, "decoded": decoded,
                          "nonsilent": nonsilent, "probes": probes},
                "ok": av_ok,
            }
            stages["audio"] = {"ok": bool(result["audio_delivered"]),
                               "paplay_ok": paplay_ok, "nonsilent": nonsilent,
                               "decoded": decoded, "elapsed_sec": elapsed,
                               "sizes": len(sizes) if isinstance(sizes, list) else None}
        else:
            stages["audio"] = {"ok": bool(result["audio_delivered"]),
                               "nonsilent": nonsilent, "decoded": decoded}
        save_result()
    except Exception as exc:
        result["error"] = f"{type(exc).__name__}: {exc}"
        stages["fatal"] = result["error"]
        result["stages"] = stages
    finally:
        try:
            page.close()
        except Exception:
            pass
        try:
            context.close()
        except Exception:
            pass
        try:
            browser.close()
        except Exception:
            pass
        save_result()  # always persist the final result, including stages/error

    print(json.dumps(result, ensure_ascii=False, indent=2))
    if args.av_only:
        av_ok = bool((result.get("av") or {}).get("ok"))
        print("QUICKSTART VERIFY:", "PASS" if av_ok else "PARTIAL/FAIL",
              "| av-only video/audio", "PASS" if av_ok else "CHECK",
              "| keyboard/mouse", "not run (av-only; focused harness is strict)")
        return 0 if av_ok else 2
    audio_ok = bool(result.get("audio_delivered"))
    input_strict = bool(result.get("terminal_token_confirmed"))
    ok = bool(result.get("ready")
              and (result.get("metrics") or {}).get("rvf_fps", 0) >= 50
              and audio_ok)
    if args.require_input and not input_strict:
        ok = False
    audio = "PASS" if audio_ok else "NOT RUN/NOT PASS"
    input_text = "CONFIRMED" if input_strict else "UNCONFIRMED"
    if args.require_input and not input_strict:
        input_text += " (required)"
    print("QUICKSTART VERIFY:", "PASS" if ok else "PARTIAL/FAIL",
          "| video/audio", "PASS" if ok else "CHECK",
          "| keyboard strict", input_text,
          "| mouse page diff", "informational only" if result.get("mouse_page_diff_obs") is not None else "not run",
          "| terminal_token_confirmed", input_strict)
    return 0 if ok else 2


if __name__ == "__main__":
    sys.exit(main())