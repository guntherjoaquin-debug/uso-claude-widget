@echo off
rem Abre el widget de uso de Claude sin dejar una consola abierta.
start "" "%SystemRoot%\System32\conhost.exe" --headless pwsh.exe -NoProfile -STA -File "%~dp0widget.ps1" %*
