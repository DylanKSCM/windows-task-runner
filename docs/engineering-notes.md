# Engineering notes

Why the launcher works the way it does, and how to choose its settings. Task names here are made up.

## 1. Why a launcher at all

A task that runs `python.exe`, a batch file or PowerShell as the signed-in user gets a real console window. Closing that window ends the run with `0xC000013A`.

`pythonw.exe` has no console, so the launcher never shows one. It starts the program with `CREATE_NO_WINDOW`, which gives the program a console that has no window. Child processes share that console, so a batch file's Python step or a nested PowerShell stays windowless too.

## 2. Why not VBScript

The first launchers were small VBScript files. Microsoft Defender flagged them, and the scheduled tasks that used them were removed as part of that detection. They were replaced with a plain Python file that anyone can open and read.

## 3. The orphan problem

Task Scheduler ends only the process it started. With a launcher in between, that is the launcher, not the job.

These cases were run with the original version on a throwaway scheduled task:

| Case | Tree kill | Result |
|---|---|---|
| Stop the task | off | Task shows Ready with `0x41306` (stopped), but the program kept running |
| Time limit reached | off | Same, and the next start ran a second copy on top of the first |
| Stop the task | on | Program ended, no launcher left |
| Time limit reached | on | Program ended, no launcher left |
| Normal finish | on | Exit code, log and latest pointer correct; a helper started on purpose survived |
| Stop while driving Excel | on | Program ended, but Excel stayed open and kept the workbook locked |

The second row matters most. "Do not start a new instance" only checks the process Task Scheduler knows about, so it cannot see a program whose launcher has gone.

## 4. How tree kill works

The launcher puts itself in a Windows job object with the kill-on-close flag, and its children join automatically. The launcher holds the only handle. When the launcher ends for any reason, Windows closes the handle and ends everything in the job.

On a normal finish the launcher clears the flag first, so anything the program left running on purpose survives.

**A trap when testing this:** checking whether a process is "in a job" proves nothing, because Task Scheduler puts every task in a job of its own. The only real proof is to end the launcher and see what is still running.

## 5. Excel is outside the tree

Excel started through COM automation is launched by a Windows service, not by the program. It is never in the job, so a Stop leaves it open with no window, holding the workbook.

That has a good side: a save already running inside Excel is not cut off by the Stop. But a job that drives Excel needs its own clean-up at the start of each run. A careful rule is to end only Excel processes that were started for automation, have no window, and are older than a set age.

## 6. Choosing the settings for a task

Turning tree kill on makes the time limit real. Before that, a job that ran past its limit could still finish, because only the launcher was ended. So check the limit first:

1. Look at past run times and find the longest healthy run.
2. Set the limit clearly above it, so only a stuck run reaches it.
3. For a job that repeats often, keep the limit below the repeat interval, so a stuck run is gone before the next start.
4. If the job has its own "is another copy running?" check with an age cut-off, raise that cut-off above the new limit. Otherwise a slow but healthy run can be treated as dead.
5. Then turn tree kill on.

| Example task | Job type | Suggested setting |
|---|---|---|
| Demo Status Collector | Read-only, repeats often | Tree kill on, limit just under the repeat interval |
| Demo Daily Stock Report | Writes files at the end, short | Tree kill on, normal limit |
| Demo Vendor Sync | Long, drives Excel | Tree kill on once the limit is above the longest healthy run; clean up Excel at start |

`--no-tree-kill` remains for a job that must be allowed to finish even after its task is stopped.

## 7. Changing a scheduled task safely

`scheduler/switch_task.ps1` and `scheduler/set_tree_kill.ps1` follow the same steps:

1. Preview by default; `-Apply` is needed to change anything, and `-WhatIf` always wins.
2. Refuse a task that is running.
3. Export the task's XML first, and never overwrite the first backup.
4. Change only the intended fields.
5. Compare the new definition with the backup, and check that the start folder and next run time did not move.

Step 5 earned its place. `Set-ScheduledTask` refused a task with a monthly trigger, and on another task it added default idle settings that were not there before. In both cases the script falls back to re-registering the original XML with only the action changed.

## 8. Known edges in the launcher

- **Log names are to the second.** Two runs of one task in the same second would share a log file.
- **Python buffers its output.** Add `-u` to a Python job's command to see its log fill up live.
- **Options go before `--`.** An unknown option is treated as the program name, so a typo exits 9009 and is written to `launch_errors.log`.
- **Batch files go through `cmd.exe`,** so characters such as `&` and `%` in their arguments can keep their special meaning. Do not pass untrusted text to a batch job.
- **If Windows refuses the job object,** the program still runs, without stop protection, and a warning is written to `launch_errors.log`.
