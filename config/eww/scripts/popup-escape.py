#!/usr/bin/env python3
"""Close Eww pop-ups when Escape is pressed.

Escape is grabbed on the X root window only while at least one pop-up is
open, so applications keep receiving Escape normally the rest of the time.
Started lazily by toggle-popup.sh and kept alive in the background.
"""
import atexit
import fcntl
import os
import signal
import subprocess
import sys
import time

from Xlib import X, XK, display

POPUPS = (
    "network-popup",
    "audio-popup",
    "media-popup",
    "battery-popup",
    "calendar-popup",
)

runtime_dir = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
lock_path = os.path.join(runtime_dir, "eww-popup-escape.lock")
pid_path = os.path.join(runtime_dir, "eww-popup-escape.pid")

# Single instance: a second launch exits immediately.
lock_file = open(lock_path, "w")
try:
    fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(0)


def cleanup():
    try:
        with open(pid_path) as handle:
            if handle.read().strip() == str(os.getpid()):
                os.unlink(pid_path)
    except OSError:
        pass


atexit.register(cleanup)

with open(pid_path, "w") as handle:
    handle.write(str(os.getpid()))

wake = False


def on_signal(_signum, _frame):
    global wake
    wake = True


def on_term(_signum, _frame):
    sys.exit(0)


signal.signal(signal.SIGUSR1, on_signal)
signal.signal(signal.SIGTERM, on_term)
signal.signal(signal.SIGINT, on_term)

try:
    dpy = display.Display()
except Exception:
    cleanup()
    sys.exit(1)

root = dpy.screen().root


def popups_open():
    try:
        result = subprocess.run(
            ["eww", "active-windows"],
            capture_output=True,
            text=True,
            timeout=2,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    return any(name in result.stdout for name in POPUPS)


def close_popups():
    try:
        subprocess.run(
            ["eww", "close", *POPUPS],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2,
        )
    except (OSError, subprocess.SubprocessError):
        pass


def ignore_error(*_args):
    return None


def modifier_bit(name, mapping):
    code = dpy.keysym_to_keycode(XK.string_to_keysym(name))
    if not code:
        return 0
    for index, row in enumerate(mapping):
        if code in row:
            return 1 << index
    return 0


def ungrab_all():
    for mask in esc_masks:
        root.ungrab_key(keycode, mask)


keycode = dpy.keysym_to_keycode(XK.string_to_keysym("Escape"))

# Grab plain Escape only, including the lock-modifier variants. Using
# AnyModifier here would conflict with existing shortcuts such as
# Super+Escape bound by the window manager.
modifier_bits = {X.LockMask}
mapping = dpy.get_modifier_mapping()
for name in ("Num_Lock", "Scroll_Lock"):
    bit = modifier_bit(name, mapping)
    if bit:
        modifier_bits.add(bit)

esc_masks = [0]
for bit in modifier_bits:
    esc_masks += [mask | bit for mask in esc_masks]

grabbed = False
last_check = 0.0

try:
    while True:
        # Check often while a pop-up is open so a close done by other means
        # releases the grab quickly; signals handle the idle-to-open case.
        check_interval = 0.2 if grabbed else 1.0
        if wake or time.monotonic() - last_check >= check_interval:
            wake = False
            last_check = time.monotonic()
            if popups_open():
                # Re-grabbing is harmless and retries after a transient
                # BadAccess caused by another client holding the key.
                for mask in esc_masks:
                    root.grab_key(
                        keycode,
                        mask,
                        False,
                        X.GrabModeAsync,
                        X.GrabModeAsync,
                        onerror=ignore_error,
                    )
                grabbed = True
            elif grabbed:
                ungrab_all()
                grabbed = False

        while dpy.pending_events():
            event = dpy.next_event()
            if event.type == X.KeyPress:
                close_popups()
                if grabbed:
                    ungrab_all()
                    grabbed = False

        time.sleep(0.05)
finally:
    if grabbed:
        ungrab_all()
    cleanup()
