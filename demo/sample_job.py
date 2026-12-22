"""A made-up scheduled job for run_demo.py. It does no real work.

    sample_job.py <name> <exit_code> <seconds> [--helper SECONDS]

Prints a few lines, records its own process ids and console state in
demo_output/state/<name>.json, waits, and exits with the code it was given.
--helper starts a second process and does not wait for it, like a job that
drives another program.
"""
import ctypes
import json
import os
import subprocess
import sys
import time
from ctypes import wintypes
from pathlib import Path

STATE = Path(__file__).resolve().parent.parent / "demo_output" / "state"


def console_window_visible():
    ctypes.windll.kernel32.GetConsoleWindow.restype = wintypes.HWND
    hwnd = ctypes.windll.kernel32.GetConsoleWindow()
    return bool(hwnd and ctypes.windll.user32.IsWindowVisible(wintypes.HWND(hwnd)))


def main():
    name, code, seconds = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
    record = {"name": name, "pid": os.getpid(), "console_visible": console_window_visible()}
    if "--helper" in sys.argv:
        nap = float(sys.argv[sys.argv.index("--helper") + 1])
        record["helper_pid"] = subprocess.Popen(
            [sys.executable, "-c", f"import time; time.sleep({nap})"]).pid
    STATE.mkdir(parents=True, exist_ok=True)
    part = STATE / f"{name}.part"
    part.write_text(json.dumps(record), encoding="utf-8")
    part.replace(STATE / f"{name}.json")          # appears complete or not at all
    print(f"{name}: started", flush=True)
    time.sleep(seconds)
    print(f"{name}: finished, exit code {code}", flush=True)
    return code


if __name__ == "__main__":
    sys.exit(main())
