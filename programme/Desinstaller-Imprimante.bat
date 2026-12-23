@echo off
title RAPIDE HACCP - Desinstaller la passerelle d'impression
rem Enleve tout ce que RAPIDE-Imprimante a ajoute a Windows (la caisse n'est pas touchee).
cd /d "%~dp0"
if not exist "%~dp0RAPIDE-Imprimante.ps1" goto pas_extrait
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0RAPIDE-Imprimante.ps1" -Desinstaller
if "%ERRORLEVEL%"=="99" exit /b 0
echo.
pause
exit /b

:pas_extrait
echo.
echo  Le fichier RAPIDE-Imprimante.ps1 est introuvable a cote de ce .bat.
echo  Faites un clic droit sur le fichier ZIP, puis "Extraire tout...".
echo.
pause
exit /b 1
