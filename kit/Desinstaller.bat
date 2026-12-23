@echo off
title RAPIDE HACCP - Desinstallation
set "D=%~dp0"
cd /d "%TEMP%"
powershell -NoProfile -ExecutionPolicy Bypass -File "%D%Desinstaller.ps1" & exit
