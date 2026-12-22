"""Run a scheduled task's program with no console window, using plain Python.

    pythonw.exe run_no_window.py [--log PATTERN] [--latest FILE] [--no-tree-kill]
                                 -- PROGRAM [ARG ...]

Task Scheduler action:
    Execute    C:\\path\\to\\pythonw.exe
    Arguments  -I "C:\\path\\to\\run_no_window.py" -- "<program>" <its arguments>

WHY
  A task that runs python.exe, a .bat/.cmd, cmd.exe or powershell.exe directly
  as the signed-in user opens a real console window on the desktop, and closing
  it ends the run with 0xC000013A. Earlier VBScript launchers were flagged by
  Microsoft Defender and retired. This does the same job in plain, readable
  Python:

  * pythonw.exe is a GUI program, so this launcher never has a console.
  * PROGRAM is started with CREATE_NO_WINDOW: it gets a console that has no
    window. Everything it starts (a batch file's python step, a PowerShell
    script's children) shares that console, so nothing further down can show a
    window unless it explicitly asks for a new one.
  * The task's exit code is PROGRAM's exit code.
  * Stop / time limit: Task Scheduler ends only the action's own process. This
    launcher puts itself and PROGRAM in a kill-on-close job object, so Windows
    ends PROGRAM's whole tree when the launcher is ended. On a normal finish
    the kill flag is cleared first, so anything PROGRAM deliberately left
    running survives. Excel and Outlook started through COM are not our
    children and are never affected.

  Runs stay visible: the task is in Task Scheduler, and the launcher and
  PROGRAM are ordinary processes in Task Manager.

OPTIONS (before the --)
  --log PATTERN   send PROGRAM's stdout+stderr to a NEW file per run. {stamp}
                  becomes YYYYMMDD_HHMMSS. Relative paths resolve against the
                  task's Start In folder. One file per run, so a hung run can
                  never hold a shared log open against the next one.
  --latest FILE   write the log's full path into FILE (a "*_latest.txt").
  --no-tree-kill  no job object: a Stop or time limit ends only this launcher
                  and PROGRAM runs on. For a run known to outlast the task's
                  time limit that must not be cut off part-way.

  Without --log, output goes to the console that has no window, so it is not
  kept.

Problems with the launch itself (bad arguments, PROGRAM not found) are written
to logs\\launch_errors.log beside this file and exit 9009, so an entry there is
a real event. The entry includes the command line, so do not pass secrets as
arguments. Standard library only.
"""
import ctypes
import os
import subprocess
import sys
from ctypes import wintypes
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
ERROR_LOG = HERE / "logs" / "launch_errors.log"

CREATE_NO_WINDOW = 0x08000000
JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS = 9
JOB_OBJECT_LIMIT_BREAKAWAY_OK = 0x00000800
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000


class IO_COUNTERS(ctypes.Structure):
    _fields_ = [(name, ctypes.c_ulonglong) for name in (
        "ReadOperationCount", "WriteOperationCount", "OtherOperationCount",
        "ReadTransferCount", "WriteTransferCount", "OtherTransferCount")]


class JOBOBJECT_BASIC_LIMIT_INFORMATION(ctypes.Structure):
    _fields_ = [("PerProcessUserTimeLimit", ctypes.c_longlong),
                ("PerJobUserTimeLimit", ctypes.c_longlong),
                ("LimitFlags", wintypes.DWORD),
                ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t),
                ("ActiveProcessLimit", wintypes.DWORD),
                ("Affinity", ctypes.c_size_t),
                ("PriorityClass", wintypes.DWORD),
                ("SchedulingClass", wintypes.DWORD)]


class JOBOBJECT_EXTENDED_LIMIT_INFORMATION(ctypes.Structure):
    _fields_ = [("BasicLimitInformation", JOBOBJECT_BASIC_LIMIT_INFORMATION),
                ("IoInfo", IO_COUNTERS),
                ("ProcessMemoryLimit", ctypes.c_size_t),
                ("JobMemoryLimit", ctypes.c_size_t),
                ("PeakProcessMemoryUsed", ctypes.c_size_t),
                ("PeakJobMemoryUsed", ctypes.c_size_t)]


kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
kernel32.CreateJobObjectW.restype = wintypes.HANDLE
kernel32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
kernel32.SetInformationJobObject.restype = wintypes.BOOL
kernel32.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int,
                                             ctypes.c_void_p, wintypes.DWORD]
kernel32.AssignProcessToJobObject.restype = wintypes.BOOL
kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
kernel32.GetCurrentProcess.restype = wintypes.HANDLE


def note_error(message):
    """Append one line to logs\\launch_errors.log; never raise."""
    try:
        ERROR_LOG.parent.mkdir(parents=True, exist_ok=True)
        with open(ERROR_LOG, "a", encoding="utf-8") as fh:
            fh.write(f"[{datetime.now():%Y-%m-%d %H:%M:%S}] pid={os.getpid()} "
                     f"cwd={os.getcwd()} argv={sys.argv[1:]!r}: {message}\n")
    except OSError:
        pass


def set_job_flags(job, flags):
    info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
    info.BasicLimitInformation.LimitFlags = flags
    return kernel32.SetInformationJobObject(job, JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS,
                                            ctypes.byref(info), ctypes.sizeof(info))


def join_kill_on_close_job():
    """Put this process (and so every child) in a kill-on-close job. None on failure."""
    job = kernel32.CreateJobObjectW(None, None)
    if not job:
        note_error(f"warning: CreateJobObject failed ({ctypes.get_last_error()}); "
                   "running without stop protection")
        return None
    if not set_job_flags(job, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_BREAKAWAY_OK):
        note_error(f"warning: SetInformationJobObject failed ({ctypes.get_last_error()}); "
                   "running without stop protection")
        return None
    if not kernel32.AssignProcessToJobObject(job, kernel32.GetCurrentProcess()):
        note_error(f"warning: AssignProcessToJobObject failed ({ctypes.get_last_error()}); "
                   "running without stop protection")
        return None
    return job


def parse(argv):
    log_pattern = latest = None
    tree_kill = True
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--":
            i += 1
            break
        if arg == "--no-tree-kill":
            tree_kill = False
            i += 1
            continue
        if arg in ("--log", "--latest") and i + 1 < len(argv):
            if arg == "--log":
                log_pattern = argv[i + 1]
            else:
                latest = argv[i + 1]
            i += 2
            continue
        break                       # first non-option: the program starts here
    return log_pattern, latest, tree_kill, argv[i:]


def command_line(program_argv):
    """The CreateProcess command line. A .bat/.cmd goes through cmd.exe /c, as
    Task Scheduler itself runs one, with the whole line wrapped in one more pair
    of quotes so cmd keeps the quotes around a path that contains spaces."""
    program = program_argv[0]
    if Path(program).suffix.lower() in (".bat", ".cmd"):
        comspec = os.environ.get("ComSpec", r"C:\Windows\System32\cmd.exe")
        return f'"{comspec}" /c "{subprocess.list2cmdline(program_argv)}"'
    return subprocess.list2cmdline(program_argv)


def main():
    log_pattern, latest, tree_kill, program_argv = parse(sys.argv[1:])
    if not program_argv:
        note_error("no program given")
        return 9009

    log_file = None
    if log_pattern:
        try:
            log_path = Path(log_pattern.replace("{stamp}", f"{datetime.now():%Y%m%d_%H%M%S}"))
            log_path = log_path if log_path.is_absolute() else Path.cwd() / log_path
            log_path.parent.mkdir(parents=True, exist_ok=True)
            log_file = open(log_path, "ab")
            if latest:
                pointer = Path(latest) if Path(latest).is_absolute() else Path.cwd() / latest
                pointer.write_text(str(log_path) + "\n", encoding="utf-8")
        except OSError as exc:
            note_error(f"cannot open log {log_pattern!r}: {exc}; output goes to the console")
            log_file = None

    job = join_kill_on_close_job() if tree_kill else None
    redirect = {}
    if log_file is not None:
        redirect = {"stdin": subprocess.DEVNULL, "stdout": log_file, "stderr": subprocess.STDOUT}
    try:
        child = subprocess.Popen(command_line(program_argv), creationflags=CREATE_NO_WINDOW,
                                 **redirect)
    except OSError as exc:
        note_error(f"could not start {program_argv[0]!r}: {exc}")
        return 9009
    rc = child.wait()
    if job:
        set_job_flags(job, JOB_OBJECT_LIMIT_BREAKAWAY_OK)    # normal finish: no tree kill
    if log_file is not None:
        log_file.close()
    return rc


if __name__ == "__main__":
    code = main()
    # Windows exit codes are unsigned 32-bit (0xC000013A = 3221225786); Python's
    # sys.exit takes a signed C long, so pass the same bits as a negative number.
    sys.exit(code - 0x100000000 if code > 0x7FFFFFFF else code)
