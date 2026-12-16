@echo off
title RE2 Horde Mode - relay (keep open while playing)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0host-relay.ps1" %*
echo.
pause
