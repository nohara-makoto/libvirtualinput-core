#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Minimal stand-in for the Selkies gamepad server (P0 legacy-IPC fixture).

The upstream README points at ``tests/tools/gamepad/gpserver.py``, but that
file is absent from the pinned tree (see docs/upstream-lock.md).  This script
implements just enough of the legacy wire protocol to exercise the extracted
``input-interposer`` without the Selkies backend, a browser, or Python
dependencies beyond the standard library.

Protocol (see addons/input-interposer/README.md at the pinned SHA):

  * ``AF_UNIX`` / ``SOCK_STREAM`` sockets in ``--socket-dir`` named
    ``selkies_js<N>.sock`` and ``selkies_event100<N>.sock``.
  * Server -> client: one 1360-byte ``js_config_t``.
  * Client -> server: one byte, ``sizeof(long)`` (8 or 4).
  * joydev socket: 19 ``js_event`` INIT records, then live ``js_event``.
  * evdev socket: live ``input_event`` records, each followed by
    ``SYN_REPORT``.

The pad is the ``xbox360-compatible-v1`` profile from the implementation
spec (11 buttons, 8 axes).  Button 0 is toggled and axis 1 moved once per
interval until ``--duration`` elapses.
"""

from __future__ import annotations

import argparse
import os
import socket
import struct
import sys
import threading
import time

# Linux UAPI codes used by the xbox360-compatible-v1 profile.
BTN_SOUTH = 0x130
ABS_X = 0x00
ABS_Y = 0x01
ABS_Z = 0x02
ABS_RX = 0x03
ABS_RY = 0x04
ABS_RZ = 0x05
ABS_HAT0X = 0x10
ABS_HAT0Y = 0x11

BUTTONS = [
    BTN_SOUTH,
    BTN_SOUTH + 1,  # BTN_EAST
    BTN_SOUTH + 2,  # BTN_WEST
    BTN_SOUTH + 3,  # BTN_NORTH
    BTN_SOUTH + 4,  # BTN_TL
    BTN_SOUTH + 5,  # BTN_TR
    BTN_SOUTH + 6,  # BTN_SELECT
    BTN_SOUTH + 7,  # BTN_START
    BTN_SOUTH + 8,  # BTN_MODE
    BTN_SOUTH + 9,  # BTN_THUMBL
    BTN_SOUTH + 10,  # BTN_THUMBR
]
AXES = [ABS_X, ABS_Y, ABS_RX, ABS_RY, ABS_Z, ABS_RZ, ABS_HAT0X, ABS_HAT0Y]

CONFIG_PACK = "=255sxHHHHH512H64B6x"
CONFIG_SIZE = struct.calcsize(CONFIG_PACK)
assert CONFIG_SIZE == 1360, CONFIG_SIZE

JS_EVENT_PACK = "=IhBB"
JS_EVENT_SIZE = struct.calcsize(JS_EVENT_PACK)
assert JS_EVENT_SIZE == 8

JS_EVENT_BUTTON = 0x01
JS_EVENT_AXIS = 0x02
JS_EVENT_INIT = 0x80

EV_SYN = 0x00
SYN_REPORT = 0x00
EV_KEY = 0x01
EV_ABS = 0x03


def config_payload() -> bytes:
    """Build the 1360-byte js_config_t for the standard pad."""
    btn_map = [0] * 512
    for index, code in enumerate(BUTTONS):
        btn_map[index] = code
    axes_map = [0] * 64
    for index, code in enumerate(AXES):
        axes_map[index] = code
    return struct.pack(
        CONFIG_PACK,
        b"Virtual Xbox 360 compatible gamepad",
        0x045E,  # vendor
        0x028E,  # product
        0x0114,  # version
        len(BUTTONS),
        len(AXES),
        *btn_map,
        *axes_map,
    )


def js_event(kind: int, number: int, value: int, init: bool = False) -> bytes:
    return struct.pack(
        JS_EVENT_PACK, 0, value, kind | (JS_EVENT_INIT if init else 0), number
    )


def input_event(sec: int, usec: int, etype: int, code: int, value: int, wide: bool) -> bytes:
    if wide:
        return struct.pack("=qqHHi", sec, usec, etype, code, value)
    return struct.pack("=llHHi", sec, usec, etype, code, value)


def frame(sec: int, usec: int, etype: int, code: int, value: int, wide: bool) -> bytes:
    """One evdev event plus the SYN_REPORT that closes the frame."""
    return input_event(sec, usec, etype, code, value, wide) + input_event(
        sec, usec, EV_SYN, SYN_REPORT, 0, wide
    )


class Slot:
    """One virtual pad: a joydev socket and an evdev socket."""

    def __init__(self, directory: str, slot: int) -> None:
        self.directory = directory
        self.slot = slot
        self.js_path = os.path.join(directory, f"selkies_js{slot}.sock")
        self.ev_path = os.path.join(directory, f"selkies_event{1000 + slot}.sock")
        self.stop = threading.Event()
        self.threads: list[threading.Thread] = []
        self.connections = 0
        self.lock = threading.Lock()

    def _serve(self, path: str, joydev: bool) -> None:
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        server.bind(path)
        server.listen(16)
        server.settimeout(0.2)
        while not self.stop.is_set():
            try:
                client, _ = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with self.lock:
                self.connections += 1
            threading.Thread(
                target=self._handle, args=(client, joydev), daemon=True
            ).start()
        server.close()
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass

    def _handle(self, client: socket.socket, joydev: bool) -> None:
        with client:
            client.sendall(config_payload())
            try:
                arch = client.recv(1)
            except OSError:
                return
            if not arch:
                return
            wide = arch[0] == 8
            try:
                if joydev:
                    for index, code in enumerate(BUTTONS):
                        client.sendall(js_event(JS_EVENT_BUTTON, index, 0, init=True))
                    for index, code in enumerate(AXES):
                        client.sendall(js_event(JS_EVENT_AXIS, index, 0, init=True))
                self._stream(client, wide, joydev)
            except OSError:
                return

    def _stream(self, client: socket.socket, wide: bool, joydev: bool) -> None:
        """Toggle button 0 and move axis 1 until the slot is stopped."""
        state = False
        while not self.stop.is_set():
            now = time.monotonic()
            sec = int(now)
            usec = int((now - sec) * 1_000_000)
            if joydev:
                client.sendall(js_event(JS_EVENT_BUTTON, 0, 1 if state else 0))
                client.sendall(js_event(JS_EVENT_AXIS, 1, 16384 if state else -16384))
            else:
                client.sendall(frame(sec, usec, EV_KEY, BTN_SOUTH, 1 if state else 0, wide))
                client.sendall(
                    frame(sec, usec, EV_ABS, ABS_Y, 16384 if state else -16384, wide)
                )
            state = not state
            self.stop.wait(0.5)

    def start(self) -> None:
        self.threads.append(
            threading.Thread(target=self._serve, args=(self.js_path, True), daemon=True)
        )
        self.threads.append(
            threading.Thread(target=self._serve, args=(self.ev_path, False), daemon=True)
        )
        for thread in self.threads:
            thread.start()

    def stop_all(self) -> None:
        self.stop.set()
        for thread in self.threads:
            thread.join(timeout=1.0)

    @property
    def bound(self) -> bool:
        return os.path.exists(self.js_path) and os.path.exists(self.ev_path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--socket-dir", default=os.environ.get("SELKIES_JS_SOCKET_PATH", "/tmp"))
    parser.add_argument("--slot", type=int, default=0, choices=range(4))
    parser.add_argument("--duration", type=float, default=30.0, help="seconds to serve")
    args = parser.parse_args()

    os.makedirs(args.socket_dir, exist_ok=True)
    slot = Slot(args.socket_dir, args.slot)
    slot.start()
    deadline = time.monotonic() + args.duration
    print(
        f"gpserver: slot {args.slot} on {slot.js_path} / {slot.ev_path} "
        f"for {args.duration:g}s",
        flush=True,
    )
    try:
        while time.monotonic() < deadline and not slot.stop.is_set():
            time.sleep(0.1)
    except KeyboardInterrupt:
        pass
    finally:
        slot.stop_all()
    print(f"gpserver: served {slot.connections} connection(s)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())