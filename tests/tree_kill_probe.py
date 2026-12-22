"""Probe for test_tree_kill.ps1: does a Task Scheduler stop / time limit end the
program behind run_no_window.py, and what happens to an Excel it drives by COM?

    tree_kill_probe.py <tag> <exit_code> <seconds> [--excel] [--spawn-detached]

Writes one JSON line when it starts and one when it finishes normally to
test_output\\tree_kill\\results.jsonl. A probe that was killed never writes its
"finished" line.

--excel           start a NEW Excel through COM (DispatchEx; needs pywin32), save a scratch workbook and keep it open, record the
                  Excel pid. Shows whether a tree kill also ends COM Excel.
--spawn-detached  start a 60 s sleeper and do not wait for it (normal-finish
                  case: deliberate leftovers must survive).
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
OUTDIR = HERE / "test_output" / "tree_kill"
OUT = OUTDIR / "results.jsonl"
PY = str(Path(sys.executable).with_name("python.exe"))
k32 = ctypes.windll.kernel32


def in_job():
    k32.GetCurrentProcess.restype = wintypes.HANDLE
    k32.IsProcessInJob.argtypes = [wintypes.HANDLE, wintypes.HANDLE, ctypes.POINTER(wintypes.BOOL)]
    flag = wintypes.BOOL()
    k32.IsProcessInJob(k32.GetCurrentProcess(), None, ctypes.byref(flag))
    return bool(flag.value)


def write(record):
    OUTDIR.mkdir(parents=True, exist_ok=True)
    with open(OUT, "a", encoding="utf-8") as fh:
        fh.write(json.dumps(record) + "\n")


def main():
    tag, code, seconds = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
    rest = sys.argv[4:]
    record = {"at": datetime.now().isoformat(timespec="seconds"), "event": "started",
              "tag": tag, "pid": os.getpid(), "ppid": os.getppid(), "in_job": in_job()}
    if "--spawn-detached" in rest:
        p = subprocess.Popen([PY, "-c", "import time; time.sleep(60)"],
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        record["detached_pid"] = p.pid
    app = None
    if "--excel" in rest:
        import win32com.client
        import win32process
        app = win32com.client.DispatchEx("Excel.Application")
        app.Visible = False
        app.DisplayAlerts = False
        _, xl_pid = win32process.GetWindowThreadProcessId(app.Hwnd)
        wb = app.Workbooks.Add()
        wb.Worksheets(1).Range("A1").Value = f"tree kill probe {tag}"
        path = OUTDIR / f"probe_{tag}.xlsx"
        OUTDIR.mkdir(parents=True, exist_ok=True)
        if path.exists():
            path.unlink()
        wb.SaveAs(str(path), 51)
        record["excel_pid"] = xl_pid
        record["workbook"] = str(path)
    write(record)
    print(f"probe {tag} pid={os.getpid()} started", flush=True)
    time.sleep(seconds)
    if app is not None:
        app.Quit()
    write({"at": datetime.now().isoformat(timespec="seconds"), "event": "finished",
           "tag": tag, "pid": os.getpid()})
    print(f"probe {tag} finished rc={code}", flush=True)
    return code


if __name__ == "__main__":
    sys.exit(main())
