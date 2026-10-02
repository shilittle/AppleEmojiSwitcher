@echo off
setlocal DisableDelayedExpansion
python "%~dp0..\..\scripts\build-picker.py" %*
exit /b %ERRORLEVEL%
