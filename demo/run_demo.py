"""Shows run_no_window.py working on small sample jobs, without Task Scheduler.

    python demo/run_demo.py [--control]

Windows only. No admin rights, no scheduled tasks, no packages. It starts the
launcher the way a scheduled task would (pythonw.exe, no console) and checks:
exit codes, one log per run, the latest pointer, a launch error, that no console
window appears, and what ending the launcher does with tree kill on and off.

--control  also open one minimized console window on purpose, to prove that the
           window check would notice one.

Only processes this demo started are ever ended. The demo also holds itself in a
kill-on-close job, so they are cleaned up even if it is closed half-way.
"""
import ctypes
import json
import shutil
import subprocess
import sys
import time
from ctypes import wintypes
from pathlib import Path

if sys.platform != "win32":
    sys.exit("This demo needs Windows: the launcher uses Windows job objects.")

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "demo_output"
LAUNCHER = ROOT / "launcher" / "run_no_window.py"
ERROR_LOG = ROOT / "launcher" / "logs" / "launch_errors.log"
JOB = ROOT / "demo" / "sample_job.py"
WATCH_LOG = OUT / "window_watch.jsonl"
PYTHON = Path(sys.base_prefix) / "python.exe"
if not PYTHON.exists():
    PYTHON = Path(sys.executable)
PYTHONW = PYTHON.with_name("pythonw.exe")

sys.path.insert(0, str(LAUNCHER.parent))
import run_no_window as launcher  # noqa: E402  (its job-object helpers)

SYNCHRONIZE, PROCESS_TERMINATE = 0x00100000, 0x0001
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
kernel32.OpenProcess.restype = wintypes.HANDLE
kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
kernel32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]

started = {}          # pid -> open handle; a held handle means the pid cannot be reused
seen_pids = set()     # every pid the demo knows about, for matching windows to it
results = []


def check(ok, text):
    results.append(bool(ok))
    print(f"  {'PASS' if ok else 'FAIL'}  {text}")


def track(pid):
    """Hold a handle to a process we started. Only call it while that process is running."""
    seen_pids.add(pid)
    if pid not in started:
        started[pid] = kernel32.OpenProcess(SYNCHRONIZE | PROCESS_TERMINATE, False, pid)
    return pid


def alive(pid, wait_ms=0):
    """True if the process is still running after wait_ms."""
    handle = started[pid]
    return bool(handle) and kernel32.WaitForSingleObject(handle, wait_ms) == 0x102  # WAIT_TIMEOUT


def launch(*args):
    proc = subprocess.Popen([str(PYTHONW), "-I", str(LAUNCHER), *map(str, args)], cwd=OUT)
    track(proc.pid)
    return proc


def job(name, code, seconds, *extra):
    return ["--", PYTHON, "-u", JOB, name, code, seconds, *extra]


def job_state(name, running=(), timeout=15):
    """The ids a sample job recorded; `running` names the ones that are still alive."""
    path = OUT / "state" / f"{name}.json"
    deadline = time.time() + timeout
    while not path.exists():
        if time.time() > deadline:
            raise RuntimeError(f"{name} did not start; see {ERROR_LOG}")
        time.sleep(0.05)
    state = json.loads(path.read_text(encoding="utf-8"))
    seen_pids.add(state["pid"])
    for key in running:
        track(state[key])
    return state


def watch_records():
    if not WATCH_LOG.exists():
        return []
    return [json.loads(line) for line in WATCH_LOG.read_text(encoding="utf-8").splitlines()]


def demo_exit_codes():
    print("\n1. The task sees the program's own exit code")
    rc = launch(*job("nightly_report", 7, 0)).wait(30)
    job_state("nightly_report")
    check(rc == 7, f"job exits 7 -> launcher exits {rc}")
    rc = launch("--", "cmd.exe", "/c", "exit -1073741510").wait(30)
    check(rc == 0xC000013A, f"job exits 0xC000013A (console closed) -> launcher exits 0x{rc:08X}")
    wrapper = OUT / "price sync.cmd"
    wrapper.write_text("@echo off\r\nexit /b 5\r\n", encoding="ascii")
    rc = launch("--", wrapper, "a b").wait(30)
    check(rc == 5, f"batch file with a space in its name exits 5 -> launcher exits {rc}")


def demo_logs():
    print("\n2. One log per run, and a pointer to the newest")
    options = ["--log", r"logs\stock_refresh_{stamp}.log", "--latest", r"logs\stock_refresh_latest.txt"]
    for _ in range(2):
        launch(*options, *job("stock_refresh", 0, 0)).wait(30)
        job_state("stock_refresh")
        time.sleep(1.1)                            # the stamp is to the second
    logs = sorted((OUT / "logs").glob("stock_refresh_*.log"))
    latest = (OUT / "logs" / "stock_refresh_latest.txt").read_text(encoding="utf-8").strip()
    check(len(logs) == 2, f"2 runs wrote {len(logs)} logs: {', '.join(p.name for p in logs)}")
    check(Path(latest) == logs[-1], f"latest pointer names {Path(latest).name}")
    check("exit code 0" in logs[-1].read_text(encoding="utf-8"), "the log holds the job's own output")


def demo_launch_error():
    print("\n3. A launch that cannot start is reported, not lost")
    before = ERROR_LOG.stat().st_size if ERROR_LOG.exists() else 0
    rc = launch("--", OUT / "no_such_program.exe").wait(30)
    check(rc == 9009, f"missing program -> launcher exits {rc}")
    with open(ERROR_LOG, encoding="utf-8") as fh:
        fh.seek(before)
        check("could not start" in fh.read(), "launch_errors.log has a new 'could not start' line")


def demo_leftover():
    print("\n4. A normal finish leaves a helper the job started on purpose")
    proc = launch(*job("open_dashboard", 0, 0, "--helper", 60))
    state = job_state("open_dashboard", running=["helper_pid"])
    proc.wait(30)
    check(alive(state["helper_pid"], 1000), "job finished, its helper is still running")


def demo_stop(tree_kill):
    name = "vendor_sync_on" if tree_kill else "vendor_sync_off"
    options = [] if tree_kill else ["--no-tree-kill"]
    proc = launch(*options, *job(name, 0, 60, "--helper", 60))
    state = job_state(name, running=["pid", "helper_pid"])
    both = alive(state["pid"]) and alive(state["helper_pid"])
    proc.kill()                     # end only the launcher, as Task Scheduler does
    proc.wait(10)
    wait_ms = 5000 if tree_kill else 1500
    left = [alive(state["pid"], wait_ms), alive(state["helper_pid"], wait_ms)]
    if tree_kill:
        check(both and left == [False, False], "tree kill on:  the job and its helper ended too")
    else:
        check(both and left == [True, True], "--no-tree-kill: the job and its helper kept running")


def demo_windows(control):
    print("\n6. No console window appeared")
    time.sleep(0.5)
    records = watch_records()
    check(records and records[0].get("hook_ok"), "window watcher was running for the whole demo")
    shown = [r for r in records if "class" in r]
    ours = [r for r in shown if r["pid"] in seen_pids or r["ppid"] in seen_pids]
    states = [json.loads(p.read_text(encoding="utf-8")) for p in (OUT / "state").glob("*.json")]
    check(not ours, f"console windows owned by the demo's processes: {len(ours)}")
    check(states and not any(s["console_visible"] for s in states),
          f"{len(states)} sample jobs each report no visible console")
    if len(shown) > len(ours):
        print(f"        ({len(shown) - len(ours)} console or terminal window event(s) could not be tied to this "
              "demo; close other terminals and rerun to rule them out)")
    if control:
        startup = subprocess.STARTUPINFO(dwFlags=subprocess.STARTF_USESHOWWINDOW, wShowWindow=7)
        proc = subprocess.Popen([str(PYTHON), "-c", "import time; time.sleep(2)"], startupinfo=startup,
                                creationflags=subprocess.CREATE_NEW_CONSOLE)   # 7: minimized, no focus
        track(proc.pid)
        proc.wait(15)
        time.sleep(0.5)
        check(len(watch_records()) > len(records), "control: a window opened on purpose was noticed")


def clean_up():
    for pid, handle in started.items():
        if alive(pid):
            kernel32.TerminateProcess(handle, 1)
    return [pid for pid in started if alive(pid, 5000)]


def main():
    began = time.time()
    if OUT.exists():
        shutil.rmtree(OUT)
    OUT.mkdir()
    safety_job = launcher.join_kill_on_close_job()
    print("Windows task runner demo (sample jobs only, no scheduled tasks)")
    watcher = subprocess.Popen([str(PYTHON), str(ROOT / "tools" / "window_watch.py"), "5", str(WATCH_LOG)],
                               creationflags=subprocess.CREATE_NO_WINDOW)
    track(watcher.pid)
    try:
        while not watch_records():
            if watcher.poll() is not None:
                raise RuntimeError("the window watcher did not start")
            time.sleep(0.05)
        demo_exit_codes()
        demo_logs()
        demo_launch_error()
        demo_leftover()
        print("\n5. Ending the launcher, the way a task Stop or time limit does")
        demo_stop(tree_kill=True)
        demo_stop(tree_kill=False)
        demo_windows("--control" in sys.argv[1:])
    finally:
        print("\n7. Clean up")
        left = clean_up()
        check(not left, f"{len(started)} processes tracked by the demo, {len(left)} still running")
        if safety_job and not left:
            launcher.set_job_flags(safety_job, launcher.JOB_OBJECT_LIMIT_BREAKAWAY_OK)
    failed = results.count(False)
    print(f"\n{len(results) - failed} of {len(results)} checks passed in {time.time() - began:.0f} s. "
          f"Logs: {OUT.name}\\logs")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
