@echo off
REM Stand-in for a task's .cmd wrapper: a python step whose output is appended to a log.
REM Uses the python.exe on PATH.
setlocal
set "HERE=%~dp0"
python.exe "%HERE%..\probe.py" "batch %~nx0" 0 0 %* >> "%HERE%..\test_output\probe_batch.log" 2>&1
set "RC=%ERRORLEVEL%"
echo [%DATE% %TIME%] batch done rc=%RC% args=%*>> "%HERE%..\test_output\probe_batch.log"
exit /b 5
