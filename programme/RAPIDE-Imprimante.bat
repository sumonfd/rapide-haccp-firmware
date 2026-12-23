@echo off
title RAPIDE HACCP - Passerelle d'impression
rem 19/11/2026 - se placer dans le dossier du .bat (version qui a marche a AL MADINAH).
cd /d "%~dp0"
if not exist "%~dp0RAPIDE-Imprimante.ps1" goto pas_extrait
rem 23/12/2026 - Windows 7 / 8 (Nora Paris) : la passerelle ne peut pas y tourner, on dit quoi faire.
powershell -NoProfile -Command "if ($PSVersionTable.PSVersion.Major -lt 5) { exit 7 }"
if "%ERRORLEVEL%"=="7" goto trop_ancien
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0RAPIDE-Imprimante.ps1" %*
rem 99 = relance dans une fenetre administrateur : rien a faire ici.
if "%ERRORLEVEL%"=="99" exit /b 0
echo.
pause
exit /b

:pas_extrait
echo.
echo  Le fichier RAPIDE-Imprimante.ps1 est introuvable a cote de ce .bat.
echo  Faites un clic droit sur le fichier ZIP, puis "Extraire tout...",
echo  et lancez RAPIDE-Imprimante.bat depuis le dossier extrait.
echo.
pause
exit /b 1

:trop_ancien
echo.
echo  Ce Windows est trop ancien pour ce programme : il faut Windows 10 ou 11.
echo  Rien n'a ete installe.
echo.
echo  Les etiquettes s'impriment quand meme depuis ce PC :
echo    1. ouvrez app.rapidehaccp.fr, puis Etiquettes, puis Imprimer
echo    2. dans la fenetre d'impression, choisissez l'imprimante a tickets
echo.
echo  Ne changez pas l'imprimante par defaut du PC : la caisse s'en sert.
echo.
pause
exit /b 1
