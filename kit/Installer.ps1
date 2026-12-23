# =====================================================================
#  RAPIDE HACCP - Installation sur le PC de la caisse
#
#  Ce que fait ce programme (sans droits administrateur, sauf l'etape 4) :
#   1. Copie RAPIDE HACCP dans  %LOCALAPPDATA%\RAPIDE HACCP
#   2. Cree l'icone "RAPIDE HACCP" (bureau + menu Demarrer) : l'application
#      s'ouvre dans sa propre fenetre (Edge ou Chrome, mode application).
#   3. Au choix : ouverture automatique au demarrage du PC, et l'ecran
#      mural (temperatures en grand) sur un 2e ecran / une television.
#   4. Au choix : partage de l'imprimante thermique de la caisse pour les
#      etiquettes DLC (passerelle, demarre avec Windows).
#  Desinstallation : Desinstaller.bat (meme dossier), ou
#  Parametres > Applications n'est pas utilise : rien n'est installe dans Windows.
# =====================================================================

$ErrorActionPreference = 'Stop'
$App    = 'https://app.rapidehaccp.fr/'
$Source = $PSScriptRoot
$Dest   = Join-Path $env:LOCALAPPDATA 'RAPIDE HACCP'

function Titre {
    Clear-Host
    Write-Host ""
    Write-Host "  ==============================================" -ForegroundColor Cyan
    Write-Host "   RAPIDE HACCP  -  installation sur la caisse" -ForegroundColor Cyan
    Write-Host "  ==============================================" -ForegroundColor Cyan
    Write-Host ""
}
function Oui([string]$question) {
    $r = Read-Host "  $question [O/n]"
    return ($r -eq '' -or $r -match '^[oOyY]')
}
function Lien([string]$chemin, [string]$cible, [string]$arguments, [string]$icone, [int]$style = 1, [string]$dossier = '') {
    $ws = New-Object -ComObject WScript.Shell
    $l = $ws.CreateShortcut($chemin)
    $l.TargetPath = $cible
    $l.Arguments = $arguments
    if ($icone -and (Test-Path $icone)) { $l.IconLocation = "$icone,0" }
    $l.WindowStyle = $style
    if ($dossier) { $l.WorkingDirectory = $dossier }
    $l.Save()
}

Titre

# ------------------------------------------------------------ 1. copie
New-Item -ItemType Directory -Force -Path $Dest | Out-Null
Copy-Item -Path (Join-Path $Source '*') -Destination $Dest -Recurse -Force
$Icone = Join-Path $Dest 'rapide.ico'
Write-Host "  [1/4] Fichiers copies dans $Dest" -ForegroundColor Green

# ------------------------------------------------------------ 2. navigateur + icones
$candidats = @(
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
    "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
    "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
)
$Nav = $candidats | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $Nav) {
    Write-Host "  Microsoft Edge ou Google Chrome est necessaire (introuvable sur ce PC)." -ForegroundColor Red
    Write-Host "  Installez Chrome (google.com/chrome) puis relancez l'installation." -ForegroundColor Red
    Read-Host "  Appuyez sur Entree pour fermer"; exit 1
}
$Bureau    = [Environment]::GetFolderPath('Desktop')
$Programmes = [Environment]::GetFolderPath('Programs')
$Demarrage = [Environment]::GetFolderPath('Startup')

$argsApp = "--app=$App"
Lien (Join-Path $Bureau 'RAPIDE HACCP.lnk') $Nav $argsApp $Icone
Lien (Join-Path $Programmes 'RAPIDE HACCP.lnk') $Nav $argsApp $Icone
Write-Host "  [2/4] Icone RAPIDE HACCP creee (bureau + menu Demarrer)" -ForegroundColor Green
Write-Host ""

if (Oui "Ouvrir RAPIDE HACCP automatiquement quand le PC demarre ?") {
    Lien (Join-Path $Demarrage 'RAPIDE HACCP.lnk') $Nav $argsApp $Icone
    Write-Host "        -> ouverture automatique au demarrage : oui" -ForegroundColor Green
}

# ------------------------------------------------------------ 3. ecran mural
Write-Host ""
Add-Type -AssemblyName System.Windows.Forms
$ecrans = [System.Windows.Forms.Screen]::AllScreens
$second = $ecrans | Where-Object { -not $_.Primary } | Select-Object -First 1
if ($second) {
    Write-Host "  Un 2e ecran est branche sur ce PC." -ForegroundColor White
    $q = "Y afficher l'ecran mural (temperatures en grand, alertes) ?"
} else {
    Write-Host "  Astuce : une vieille television ou un moniteur branche en HDMI sur ce PC" -ForegroundColor DarkGray
    Write-Host "  peut afficher les temperatures en grand, comme un ecran mural." -ForegroundColor DarkGray
    $q = "Creer quand meme l'icone 'Ecran mural' (pour plus tard) ?"
}
if (Oui $q) {
    $x = 0; $y = 0
    if ($second) { $x = $second.Bounds.X + 40; $y = $second.Bounds.Y + 40 }
    $profilMur = Join-Path $Dest 'profil-ecran-mural'
    $argsMur = "--app=${App}?wall=1 --user-data-dir=`"$profilMur`" --window-position=$x,$y --start-fullscreen"
    Lien (Join-Path $Bureau 'RAPIDE HACCP - Ecran mural.lnk') $Nav $argsMur $Icone
    if ($second -and (Oui "Ouvrir l'ecran mural automatiquement au demarrage ?")) {
        Lien (Join-Path $Demarrage 'RAPIDE HACCP - Ecran mural.lnk') $Nav $argsMur $Icone
    }
    Write-Host "  [3/4] Ecran mural pret (connectez-vous une fois dans sa fenetre)" -ForegroundColor Green
} else {
    Write-Host "  [3/4] Ecran mural : non" -ForegroundColor DarkGray
}

# ------------------------------------------------------------ 4. imprimante
Write-Host ""
Write-Host "  Etiquettes DLC : l'imprimante a tickets de la caisse peut imprimer les" -ForegroundColor White
Write-Host "  etiquettes pour tous vos appareils. Le logiciel de caisse n'est pas touche." -ForegroundColor White
if (Oui "Partager l'imprimante de la caisse ?") {
    $dossierImp = Join-Path $Dest 'imprimante'
    $ps1 = Join-Path $dossierImp 'RAPIDE-Imprimante.ps1'
    # a) recherche automatique de l'imprimante + ticket de test + pare-feu (une seule fois)
    & powershell -NoProfile -ExecutionPolicy Bypass -File $ps1 -ConfigOnly
    # b) pare-feu : ouvert par RAPIDE-Imprimante.ps1 lui-meme (regle "RAPIDE HACCP - imprimante")
    # c) demarrage automatique. 23/12/2026 : la passerelle 3.7 s'installe elle-meme (tache Windows,
    #    sans fenetre) ; l'ancien raccourci ne sert que si l'autorisation de Windows a ete refusee.
    $tache = $null
    try { $tache = Get-ScheduledTask -TaskName 'RAPIDE HACCP - Imprimante' -ErrorAction Stop } catch {}
    if ($tache) {
        foreach ($d in @($Demarrage, $Bureau)) { Remove-Item -Path (Join-Path $d 'RAPIDE HACCP - Imprimante.lnk') -Force -ErrorAction SilentlyContinue }
        Write-Host "  [4/4] Passerelle d'impression active (tourne toute seule, demarre avec Windows)" -ForegroundColor Green
    } else {
        $argsImp = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$ps1`" -Auto"
        Lien (Join-Path $Demarrage 'RAPIDE HACCP - Imprimante.lnk') 'powershell.exe' $argsImp $Icone 7 $dossierImp
        Lien (Join-Path $Bureau 'RAPIDE HACCP - Imprimante.lnk') 'powershell.exe' $argsImp $Icone 7 $dossierImp
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argsImp -WindowStyle Minimized
        Write-Host "  [4/4] Passerelle d'impression active (demarre avec Windows)" -ForegroundColor Green
    }
} else {
    Write-Host "  [4/4] Imprimante : non" -ForegroundColor DarkGray
}

# ------------------------------------------------------------ fin
Write-Host ""
Write-Host "  ============================================================" -ForegroundColor Cyan
Write-Host "   Termine !  RAPIDE HACCP va s'ouvrir." -ForegroundColor Cyan
Write-Host "   1. Connectez-vous (memes identifiants que sur l'iPhone)." -ForegroundColor White
Write-Host "   2. Page 'Aujourd'hui' > Point de controle > Activer les notifications." -ForegroundColor White
Write-Host "   3. Laissez la fenetre ouverte (reduite si vous voulez) :" -ForegroundColor White
Write-Host "      toutes les 30 min, l'app verifie les risques et vous previent." -ForegroundColor White
Write-Host "  ============================================================" -ForegroundColor Cyan
Write-Host ""
Start-Process -FilePath $Nav -ArgumentList $argsApp
Read-Host "  Appuyez sur Entree pour fermer"
