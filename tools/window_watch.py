"""Records every console or terminal window that appears on the desktop.

    python window_watch.py <minutes> [out.jsonl]

Used to prove a scheduled task runs with no visible window: start this, let the
task fire, then read the log. A brief flash counts too, because this listens for
the window-show event itself (SetWinEventHook, EVENT_OBJECT_SHOW) instead of
polling. A 250 ms EnumWindows sweep runs alongside as a backstop.

Each line: time, event source, window class, title, owning pid and exe, plus
the owner's parent pid/exe so a console can be traced back to the task.

Read-only: it never touches, moves or closes a window.
"""
import ctypes
import json
import sys
import time
from ctypes import wintypes
from datetime import datetime
from pathlib import Path

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

CONSOLE_CLASSES = {"ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS",
                   "PseudoConsoleWindow"}
EVENT_OBJECT_SHOW = 0x8002
WINEVENT_OUTOFCONTEXT = 0x0000
OBJID_WINDOW = 0
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
TH32CS_SNAPPROCESS = 0x2

WINEVENTPROC = ctypes.WINFUNCTYPE(None, wintypes.HANDLE, wintypes.DWORD, wintypes.HWND,
                                  wintypes.LONG, wintypes.LONG, wintypes.DWORD, wintypes.DWORD)
user32.SetWinEventHook.restype = wintypes.HANDLE
user32.SetWinEventHook.argtypes = [wintypes.DWORD, wintypes.DWORD, wintypes.HMODULE,
                                   WINEVENTPROC, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD]
kernel32.OpenProcess.restype = wintypes.HANDLE
kernel32.CreateToolhelp32Snapshot.restype = wintypes.HANDLE


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [("dwSize", wintypes.DWORD), ("cntUsage", wintypes.DWORD),
                ("th32ProcessID", wintypes.DWORD), ("th32DefaultHeapID", ctypes.c_size_t),
                ("th32ModuleID", wintypes.DWORD), ("cntThreads", wintypes.DWORD),
                ("th32ParentProcessID", wintypes.DWORD), ("pcPriClassBase", ctypes.c_long),
                ("dwFlags", wintypes.DWORD), ("szExeFile", ctypes.c_wchar * 260)]


def process_table():
    snap = kernel32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    table = {}
    entry = PROCESSENTRY32W()
    entry.dwSize = ctypes.sizeof(entry)
    ok = kernel32.Process32FirstW(snap, ctypes.byref(entry))
    while ok:
        table[entry.th32ProcessID] = (entry.szExeFile, entry.th32ParentProcessID)
        ok = kernel32.Process32NextW(snap, ctypes.byref(entry))
    kernel32.CloseHandle(snap)
    return table


def window_info(hwnd):
    cls = ctypes.create_unicode_buffer(256)
    user32.GetClassNameW(hwnd, cls, 256)
    title = ctypes.create_unicode_buffer(512)
    user32.GetWindowTextW(hwnd, title, 512)
    pid = wintypes.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return cls.value, title.value, pid.value


def main():
    minutes = float(sys.argv[1]) if len(sys.argv) > 1 else 60
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else (
        Path(__file__).resolve().parent / "watch_output" / "window_watch.jsonl")
    out.parent.mkdir(parents=True, exist_ok=True)
    seen = set()

    def record(source, hwnd):
        cls, title, pid = window_info(hwnd)
        if cls not in CONSOLE_CLASSES:
            return
        key = (hwnd, source == "sweep")
        if source == "sweep" and key in seen:
            return
        seen.add(key)
        procs = process_table()
        exe, ppid = procs.get(pid, ("?", 0))
        pexe = procs.get(ppid, ("?", 0))[0]
        rec = {"at": datetime.now().isoformat(timespec="milliseconds"), "source": source,
               "hwnd": hwnd, "class": cls, "title": title, "pid": pid, "exe": exe,
               "ppid": ppid, "parent_exe": pexe,
               "visible_now": bool(user32.IsWindowVisible(hwnd))}
        with open(out, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec) + "\n")

    @WINEVENTPROC
    def on_event(_hook, _event, hwnd, id_object, id_child, _thread, _time):
        if hwnd and id_object == OBJID_WINDOW and id_child == 0:
            if user32.GetAncestor(hwnd, 2) == hwnd:      # GA_ROOT: top-level only
                record("show-event", hwnd)

    hook = user32.SetWinEventHook(EVENT_OBJECT_SHOW, EVENT_OBJECT_SHOW, None, on_event,
                                  0, 0, WINEVENT_OUTOFCONTEXT)
    with open(out, "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"at": datetime.now().isoformat(timespec="seconds"),
                             "source": "watch-start", "minutes": minutes,
                             "hook_ok": bool(hook)}) + "\n")

    @ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)
    def on_window(hwnd, _):
        if user32.IsWindowVisible(hwnd):
            record("sweep", hwnd)
        return True

    msg = wintypes.MSG()
    deadline = time.time() + minutes * 60
    next_sweep = 0.0
    while time.time() < deadline:
        while user32.PeekMessageW(ctypes.byref(msg), None, 0, 0, 1):   # PM_REMOVE
            user32.TranslateMessage(ctypes.byref(msg))
            user32.DispatchMessageW(ctypes.byref(msg))
        if time.time() >= next_sweep:
            user32.EnumWindows(on_window, 0)
            next_sweep = time.time() + 0.25
        time.sleep(0.02)
    user32.UnhookWinEvent(hook)
    with open(out, "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"at": datetime.now().isoformat(timespec="seconds"),
                             "source": "watch-end"}) + "\n")


if __name__ == "__main__":
    main()
