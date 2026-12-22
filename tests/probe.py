"""Test probe for run_no_window.py and pythonw task actions, run from a throwaway
scheduled task (test_no_window.ps1). Records what the scheduled process got and
exits with the code it was told to.

    probe.py <tag> <exit_code> <seconds> [--spawn-child] [--spawn-detached] [extra ...]

--spawn-child     run a console python.exe child with CREATE_NO_WINDOW and
                  record the child.
--spawn-detached  start a 40 s sleeper and do not wait for it, to prove a normal
                  finish through the launcher leaves deliberate leftovers alone.
"""
import ctypes
import json
import os
import subprocess
import sys
import time
from ctypes import wintypes
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "test_output" / "probe_results.jsonl"
PY = str(Path(sys.executable).with_name("python.exe"))
k32 = ctypes.windll.kernel32
u32 = ctypes.windll.user32


def console_state():
    hwnd = k32.GetConsoleWindow()
    if not hwnd:
        return {"hwnd": 0, "visible": False}
    return {"hwnd": hwnd, "visible": bool(u32.IsWindowVisible(hwnd))}


def visible_console_titles():
    found = []

    @ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    def on_window(hwnd, _):
        if u32.IsWindowVisible(hwnd):
            cls = ctypes.create_unicode_buffer(128)
            u32.GetClassNameW(ctypes.c_void_p(hwnd), cls, 128)
            if cls.value in ("ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS"):
                title = ctypes.create_unicode_buffer(256)
                u32.GetWindowTextW(ctypes.c_void_p(hwnd), title, 256)
                found.append(title.value)
        return True

    u32.EnumWindows(on_window, None)
    return found


def in_job():
    # explicit types: GetCurrentProcess's pseudo-handle (-1) is truncated to 32 bits otherwise
    k32.GetCurrentProcess.restype = wintypes.HANDLE
    k32.IsProcessInJob.argtypes = [wintypes.HANDLE, wintypes.HANDLE, ctypes.POINTER(wintypes.BOOL)]
    flag = wintypes.BOOL()
    k32.IsProcessInJob(k32.GetCurrentProcess(), None, ctypes.byref(flag))
    return bool(flag.value)


def main():
    tag, code, seconds = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
    rest = sys.argv[4:]
    OUT.parent.mkdir(parents=True, exist_ok=True)
    record = {
        "at": datetime.now().isoformat(timespec="seconds"),
        "tag": tag, "pid": os.getpid(), "ppid": os.getppid(),
        "exe": sys.executable, "cwd": os.getcwd(), "passed": rest,
        "stdout_none": sys.stdout is None,
        "stdout_isatty": bool(sys.stdout is not None and sys.stdout.isatty()),
        "stdout_encoding": getattr(sys.stdout, "encoding", None),
        "console": console_state(), "visible_consoles": visible_console_titles(),
        "in_job": in_job(),
    }
    if "--spawn-child" in rest:
        r = subprocess.run([PY, str(HERE / "probe.py"), tag + "-child", "0", "0"],
                           capture_output=True, text=True,
                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        record["child_rc"] = r.returncode
        record["child_stdout"] = r.stdout.strip()
    if "--spawn-detached" in rest:
        p = subprocess.Popen([PY, "-c", "import time; time.sleep(40)"],
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        record["detached_pid"] = p.pid
    with open(OUT, "a", encoding="utf-8") as fh:
        fh.write(json.dumps(record) + "\n")
    print(f"probe {tag} pid={os.getpid()} console={record['console']}", flush=True)
    time.sleep(seconds)
    return code


if __name__ == "__main__":
    sys.exit(main())
