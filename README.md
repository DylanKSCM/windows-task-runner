# Windows Task Runner

**Scheduled jobs that cannot be killed by closing a stray window, and that really stop when you stop them.**

A small Python launcher that sits between Windows Task Scheduler and the program it runs. Standard library only.

---

## The problem

Supply-chain teams often run their daily work as scheduled jobs on a Windows PC: inventory refreshes, purchase-order checks, report builds. When a job runs as the signed-in user, Windows opens a black console window on the desktop. Someone closes it to clear the screen, and the job dies half-way through.

The usual fix is a small launcher script, but that creates a second problem. When a task is stopped or reaches its time limit, Task Scheduler ends only the launcher. The real job keeps running with nothing tracking it, and the next scheduled start can run a second copy on top of the first.

Earlier VBScript launchers had one more weakness: Microsoft Defender flagged them, and they were retired. This version is plain, readable Python.

## What it does

- **No pop-up console window** to close by accident, for Python, batch and PowerShell jobs.
- **Stop means stop.** Ending the task, or reaching its time limit, ends the job and the processes it started.
- **Exit codes pass through,** so Task Scheduler shows the job's real result.
- **One log per run** with `--log`, plus a small pointer file naming the newest log with `--latest`.
- **Launch failures are recorded.** A missing program exits 9009 and adds a line to `launch_errors.log`.
- **A normal finish is left alone.** If a job opens something on purpose, it stays open.

## Architecture

```
Task Scheduler
   |  starts, and on Stop or time limit ends, only this process
   v
launcher/run_no_window.py        (pythonw.exe, so it has no console)
   |  job object: when the launcher is ended, Windows ends everything inside
   v
your program  -->  anything it starts
   |                      |
   +--> one log per run   +--> exit code back to Task Scheduler
        and "latest" pointer
```

## Tech stack

- **Python 3** on Windows, standard library only (`subprocess`, `ctypes`)
- **Windows job objects** for ending the whole process tree
- **Windows PowerShell 5.1** for the optional Task Scheduler scripts

## Demo output

From the included demo, using made-up jobs:

```
1. The task sees the program's own exit code
  PASS  job exits 7 -> launcher exits 7
  PASS  job exits 0xC000013A (console closed) -> launcher exits 0xC000013A
  PASS  batch file with a space in its name exits 5 -> launcher exits 5
...
5. Ending the launcher, the way a task Stop or time limit does
  PASS  tree kill on:  the job and its helper ended too
  PASS  --no-tree-kill: the job and its helper kept running

6. No console window appeared
  PASS  window watcher was running for the whole demo
  PASS  console windows owned by the demo's processes: 0
  PASS  5 sample jobs each report no visible console
```

## How to run the demo

On Windows with Python 3 installed:

```
python demo/run_demo.py
```

It takes a few seconds. It needs no admin rights, creates no scheduled tasks, and ends every process it starts. Logs from the sample jobs are written to `demo_output/`. Add `--control` to also open one minimized window on purpose, which proves the window check would notice one.

### Using it for a real task

Set the task's action to:

| Field | Value |
|---|---|
| Program | `C:\path\to\pythonw.exe` |
| Arguments | `-I "C:\path\to\run_no_window.py" --log "logs\stock_{stamp}.log" --latest "logs\stock_latest.txt" -- "C:\path\to\python.exe" -u "C:\jobs\stock_refresh.py"` |
| Start in | `C:\jobs` |

| Option | What it does |
|---|---|
| `--log PATTERN` | New log file per run; `{stamp}` becomes the date and time |
| `--latest FILE` | Writes the newest log's path into this file (used with `--log`) |
| `--no-tree-kill` | A Stop ends only the launcher and the job runs on. For jobs that must not be cut off part-way |

`scheduler/` has optional scripts that switch an existing task over. They preview by default, change something only with `-Apply`, support `-WhatIf`, save the task's definition first and can roll it back.

## Transparency

This tool removes a distracting window. It does not hide work from anyone:

- Every task and its last result stay visible in Task Scheduler.
- The launcher and the job are ordinary processes in Task Manager.
- Each run's output is kept in a log when `--log` is used. Without it, output is not kept.
- The launcher is one short, commented Python file with no compiled or encoded parts.

If your company manages your PC, follow its rules for scheduled jobs.

## Results and impact

- **Accidental closes are designed out:** there is no console window left to close.
- **No orphaned jobs after a Stop:** in the original tests on a throwaway scheduled task, both a manual Stop and a time limit ended the job. With tree kill off, the job kept running and the next start ran a second copy beside it.
- **Failures stay honest:** the job's own exit code reaches Task Scheduler.

### What was tested, and where

| Check | Original version, on throwaway scheduled tasks | This public copy |
|---|---|---|
| Exit codes, logs, launch error, no visible window | Passed | Passed in the demo, without Task Scheduler |
| Ending the launcher ends the job | Passed for Stop and for a time limit | Passed in the demo by ending the launcher directly |
| Scripts in `scheduler/` | `switch_task.ps1` used on real tasks; `set_tree_kill.ps1` applied and rolled back on a disabled copy of a task | Adapted since; checked only against stand-in commands, **not run on real tasks** |
| Scripts in `tests/` | Passed | Adapted since; **not run** beyond their `-WhatIf` and name checks |

### Known limits

- Programs started through Office automation, such as Excel, are not part of the job's process tree. They stay open after a Stop and need their own clean-up.
- A program that explicitly opens its own new window will still show one.
- Launch errors record the command line, so do not put passwords in a task's arguments.

The design decisions behind this are in [docs/engineering-notes.md](docs/engineering-notes.md).

## Repository layout

```
launcher/run_no_window.py        the launcher
scheduler/switch_task.ps1        move one task to the launcher, with backup and rollback
scheduler/set_tree_kill.ps1      turn tree kill on for one task, with backup and rollback
scheduler/check_task_runs.ps1    read-only: last results and any console windows recorded
tools/window_watch.py            records any console window that appears
tests/                           full tests on a throwaway scheduled task
demo/run_demo.py                 the demo; no Task Scheduler needed
docs/engineering-notes.md        why it works this way
```

---

*Built by Dylan Krpan in a production retail environment; all data here is synthetic.*
