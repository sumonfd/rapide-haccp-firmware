# RAPIDE HACCP - desinstallation du PC de la caisse
# Retire les icones, le demarrage automatique, la passerelle d'impression et
# le dossier %LOCALAPPDATA%\RAPIDE HACCP. Vos donnees HACCP restent dans votre
# compte (rien n'est stocke sur ce PC).

$ErrorActionPreference = 'Continue'
$Dest = Join-Path $env:LOCALAPPDATA 'RAPIDE HACCP'
Write-Host ""
Write-Host "  RAPIDE HACCP - desinstallation" -ForegroundColor Cyan
Write-Host ""
$r = Read-Host "  Retirer RAPIDE HACCP de ce PC ? [o/N]"
if ($r -notmatch '^[oOyY]') { exit 0 }

# Passerelle d'impression 3.7 (tache Windows, pare-feu, autorisation du navigateur) : elle s'enleve elle-meme
$tache = $null
try { $tache = Get-ScheduledTask -TaskName 'RAPIDE HACCP - Imprimante' -ErrorAction Stop } catch {}
$imp = Join-Path $Dest 'imprimante\RAPIDE-Imprimante.ps1'
if ($tache -and (Test-Path $imp)) {
    Write-Host "  Passerelle d'impression : repondez Oui a Windows..." -ForegroundColor White
    & powershell -NoProfile -ExecutionPolicy Bypass -File $imp -Desinstaller -ConfigOnly
}

# Passerelle d'impression en cours (anciennes versions) : on l'arrete
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*RAPIDE-Imprimante.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

foreach ($dossier in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Startup'))) {
    Get-ChildItem -Path $dossier -Filter 'RAPIDE HACCP*.lnk' -ErrorAction SilentlyContinue | Remove-Item -Force
}
try {
    Start-Process -FilePath 'cmd.exe' -ArgumentList '/c netsh advfirewall firewall delete rule name="RAPIDE HACCP - imprimante"' -Verb RunAs -Wait -WindowStyle Hidden
} catch {}
Set-Location $env:TEMP
Remove-Item -Path $Dest -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "  RAPIDE HACCP a ete retire de ce PC." -ForegroundColor Green
Write-Host ""
Read-Host "  Appuyez sur Entree pour fermer"
