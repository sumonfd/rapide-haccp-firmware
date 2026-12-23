# =====================================================================
#  RAPIDE HACCP - diagnostic imprimante  (version 2)
#
#  Ecrit dans un fichier texte sur le bureau tout ce que la passerelle
#  voit : imprimante enregistree, pare-feu, port 9100, adresses du PC,
#  files d'impression, ports USB / COM (libres, occupes, vitesse), imprimantes
#  reseau, appareils USB sans pilote, et les 50 dernieres lignes du journal.
#  A envoyer au support RAPIDE HACCP.
#
#  N'imprime rien et ne modifie rien. (Seul un signal d'etat ESC/POS de
#  3 octets, DLE EOT 1, est envoye aux ports COM libres pour savoir si une
#  imprimante y repond.)
# =====================================================================

$ErrorActionPreference = 'Continue'
$out = Join-Path ([Environment]::GetFolderPath('Desktop')) 'RAPIDE-diagnostic-imprimante.txt'
$l = New-Object System.Collections.Generic.List[string]
function T($x) { $l.Add([string]$x) }

Write-Host ""
Write-Host "  RAPIDE HACCP - diagnostic imprimante" -ForegroundColor Cyan
Write-Host "  Analyse en cours (environ 20 secondes)..." -ForegroundColor White

# Fonctions communes avec la passerelle.
$libErreur = ''
try {
    . (Join-Path $PSScriptRoot 'RAPIDE-Imprimante.ps1') -Bibliotheque
} catch {
    $libErreur = [string]$_.Exception.Message
}
$ErrorActionPreference = 'Continue'
$libOk = [bool](Get-Command Get-Decouverte -ErrorAction SilentlyContinue)

$os = ''
try { $os = (Get-CimInstance Win32_OperatingSystem).Caption } catch {}
T "RAPIDE HACCP - diagnostic imprimante - $(Get-Date -Format 'dd/MM/yyyy HH:mm')"
T "PC : $env:COMPUTERNAME   Windows : $os   PowerShell : $($PSVersionTable.PSVersion)"
if ($libOk) {
    $admin = Test-Admin
    T ("Passerelle version : {0}   Lance en administrateur : {1}" -f $Script:Version, $admin)
} else {
    T "!! Impossible de charger RAPIDE-Imprimante.ps1 : $libErreur"
    T "   (RAPIDE-Imprimante.ps1 doit etre dans le meme dossier que ce diagnostic)"
}
T ""

if ($libOk) {
    # ---------------- Configuration ----------------
    T "== Passerelle =="
    $va = Get-VersionActive
    if ($va) { T "  En marche sur ce PC : version $va" } else { T "  !! Pas en marche : relancez RAPIDE-Imprimante.bat et repondez Oui" }
    T ("  Installee en arriere-plan (tache Windows) : {0}" -f (Test-TacheFond))
    if (-not $Script:PortsOk) { T ("  !! Ports serie : " + $Script:ErreurPorts) }
    T ""
    T "== Imprimante enregistree =="
    $cfgInstallee = Join-Path $Script:DossierReglages 'imprimante.txt'
    $cfg = Read-ConfigDe $cfgInstallee
    if ($cfg) { T "  Fichier : $cfgInstallee" } else { T "  Fichier : $cfgFile"; $cfg = Read-Config }
    if ($cfg) {
        T ("  Valeur  : {0}   ({1})" -f $cfg, (Get-LibelleCible $cfg))
        T ("  Presente maintenant : {0}" -f (Test-CiblePresente $cfg))
    } else {
        T "  (aucune : lancez RAPIDE-Imprimante.bat)"
    }
    T ""

    # ---------------- Pare-feu ----------------
    T "== Pare-feu Windows =="
    if (Test-RegleParefeu) { T ("  Regle '{0}' : PRESENTE" -f $Script:NomRegle) }
    else { T ("  Regle '{0}' : ABSENTE (l'iPad peut etre bloque ; relancez RAPIDE-Imprimante.bat et acceptez la demande de Windows)" -f $Script:NomRegle) }
    try {
        $sortie = & netsh advfirewall firewall show rule name="$($Script:NomRegle)" 2>&1
        foreach ($s in $sortie) { $t = ConvertTo-Ascii ([string]$s); if ($t) { T ("    " + $t) } }
    } catch {}
    $blocs = @(Get-BlocagesPowershell)
    if ($blocs.Count -gt 0) {
        T ("  !! {0} regle(s) qui BLOQUENT powershell.exe en entree (clic sur 'Annuler' un jour) :" -f $blocs.Count)
        foreach ($b in $blocs) { T ("     - " + (ConvertTo-Ascii ([string]$b.DisplayName)) + "  profil " + [string]$b.Profile) }
        T "     -> RAPIDE-Imprimante.bat (lance en administrateur) les desactive."
    } else {
        T "  Aucune regle qui bloque powershell.exe."
    }
    try {
        foreach ($p in @(Get-NetConnectionProfile -ErrorAction Stop)) {
            T ("  Reseau '{0}' ({1}) : profil {2}" -f (ConvertTo-Ascii ([string]$p.Name)), (ConvertTo-Ascii ([string]$p.InterfaceAlias)), [string]$p.NetworkCategory)
        }
    } catch {}
    T ""

    # ---------------- Port 9100 ----------------
    T "== Port 9100 sur ce PC =="
    $prop = Get-ProprietairePort
    if ($prop) {
        if ($prop -match '(?i)^powershell') { T "  Utilise par $prop : la passerelle est probablement en marche." }
        else { T "  !! Utilise par '$prop' : la passerelle ne pourra pas ecouter." }
    } else {
        T "  Libre : la passerelle n'est PAS en marche en ce moment."
    }
    T ""

    # ---------------- Adresses ----------------
    T "== Adresses IP de ce PC (la premiere est celle a saisir dans l'application) =="
    $res = @(Get-ReseauxLocaux | Sort-Object -Property @{ Expression = { Get-ScoreIp $_ }; Descending = $true })
    if ($res.Count -eq 0) { T "  (aucune : PC non connecte ?)" }
    foreach ($r in $res) {
        T ("  {0}   masque {1}   passerelle {2}   {3}   (note {4})" -f $r.Ip, $r.Masque, $r.Passerelle, $r.Description, (Get-ScoreIp $r))
    }
    T ""

    # ---------------- Decouverte ----------------
    Write-Host "  Recherche des imprimantes (USB, COM, reseau)..." -ForegroundColor White
    $d = Get-Decouverte -EstAdmin $admin -AvecReseau $true -Afficher $false -SonderCom $true

    T "== Files d'impression Windows (nom | port | pilote | note) =="
    if ($d.Files.Count -eq 0) { T "  (aucune)" }
    foreach ($f in $d.Files) {
        $def = ''
        if ($f.Defaut) { $def = '  [par defaut]' }
        T ("  {0} | {1} | {2} | note {3} {4}{5}" -f (ConvertTo-Ascii $f.Name), $f.Port, (ConvertTo-Ascii $f.Driver), $f.Score, $f.Note, $def)
    }
    T ""

    T "== Ports d'imprimante =="
    try {
        foreach ($p in @(Get-PrinterPort -ErrorAction Stop)) {
            $h = ''
            if ($p.PrinterHostAddress) { $h = '  -> ' + [string]$p.PrinterHostAddress }
            T ("  {0}   {1}{2}" -f $p.Name, (ConvertTo-Ascii ([string]$p.Description)), $h)
        }
    } catch { T "  (Get-PrinterPort indisponible)" }
    if ($d.UsbLibres.Count -gt 0) { T ("  Ports USB SANS file d'impression : {0}" -f ($d.UsbLibres -join ', ')) }
    T ""

    T "== Ports COM (libre / OCCUPE / vitesse) =="
    if ($d.Com.Count -eq 0) { T "  (aucun)" }
    foreach ($c in $d.Com) {
        $etat = $c.Etat
        if ($etat -eq 'repond') { $etat = "IMPRIMANTE DETECTEE a $($c.Baud) bauds" }
        elseif ($etat -eq 'occupe') { $etat = 'OCCUPE : ' + $c.Raison }
        elseif ($etat -eq 'muet') { $etat = 'libre, pas de reponse ESC/POS' }
        $ligne = "  {0} | {1} | {2}" -f $c.Port, $c.Nom, $etat
        if ($c.Raison -and $c.Etat -ne 'occupe') { $ligne += ' | ' + $c.Raison }
        if ($c.File) { $ligne += " | file Windows sur ce port : '" + (ConvertTo-Ascii $c.File) + "'" }
        T $ligne
    }
    try {
        $modes = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports' -ErrorAction Stop
        foreach ($pp in $modes.PSObject.Properties) {
            if ($pp.Name -match '^COM\d+:$' -and $pp.Value) { T ("  Reglage Windows de {0} : {1}" -f $pp.Name, $pp.Value) }
        }
    } catch {}
    T ""

    T "== Imprimantes reseau (port 9100 ouvert) =="
    if ($d.Reseau.Count -eq 0) { T "  (aucune trouvee sur les reseaux locaux)" }
    foreach ($ip in $d.Reseau) { T "  $ip" }
    T ""

    T "== Ce que la passerelle essaierait, dans l'ordre =="
    $liste = @($d.Candidats | Where-Object { $_.Score -gt 0 } |
        Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Ordre'; Ascending = $true })
    if ($liste.Count -eq 0) { T "  (rien : aucune imprimante utilisable vue par Windows)" }
    $i = 0
    foreach ($c in $liste) {
        $i++
        $conf = ''
        if ($c.Confirme) { $conf = '  [confirmee par l''imprimante]' }
        T ("  {0}. note {1}  {2}{3}" -f $i, $c.Score, $c.Libelle, $conf)
    }
    T ""
}

# ---------------- Appareils USB ----------------
T "== Appareils USB (classe | nom | erreur | identifiant | fabricant probable) =="
try {
    Get-CimInstance Win32_PnPEntity -ErrorAction Stop |
        Where-Object { $_.PNPDeviceID -like 'USB*' -or $_.PNPClass -in @('Printer', 'Ports', 'USB') } |
        Sort-Object PNPClass, Name |
        ForEach-Object {
            $fab = ''
            if ($libOk) { $fab = Get-NomFabricant (Get-VidUsb ([string]$_.PNPDeviceID)) }
            $err = [string]$_.ConfigManagerErrorCode
            if ($_.ConfigManagerErrorCode -ne 0) { $err = $err + ' !! SANS PILOTE / EN ERREUR' }
            $nom = [string]$_.Name
            if ($libOk) { $nom = ConvertTo-Ascii $nom }
            T ("  [{0}] {1} | erreur {2} | {3} | {4}" -f $_.PNPClass, $nom, $err, $_.PNPDeviceID, $fab)
        }
} catch { T "  (liste indisponible)" }
T ""

# ---------------- Journal ----------------
T "== Journal de la passerelle (50 dernieres lignes) =="
$journaux = @(Join-Path (Join-Path $env:APPDATA 'RapideHACCP') 'passerelle.log')
if ($libOk) { $journaux = @((Join-Path $Script:DossierReglages 'passerelle.log'), $logFile) | Select-Object -Unique }
foreach ($journal in $journaux) {
    T "  -- $journal"
    if (Test-Path $journal) {
        try { Get-Content -Path $journal -Tail 50 | ForEach-Object { T ("  " + $_) } } catch { T "  (illisible)" }
    } else {
        T "  (pas encore de journal)"
    }
}

$l | Set-Content -Path $out -Encoding UTF8
Write-Host ""
Write-Host "  Rapport enregistre sur le bureau : RAPIDE-diagnostic-imprimante.txt" -ForegroundColor Green
$envoye = $false
if ($libOk -and (Get-Command Send-RapportSupport -ErrorAction SilentlyContinue)) {
    Write-Host ""
    $rep = Read-Host "  Envoyer ce rapport au support RAPIDE HACCP maintenant ? [O/n]"
    if (-not $rep -or $rep.Trim().ToUpper() -ne 'N') {
        $commerce = Read-Host "  Nom de votre commerce (facultatif)"
        if (Send-RapportSupport ($l -join "`r`n") $commerce) {
            $envoye = $true
            Write-Host "  Rapport envoye. Merci ! Le support vous repondra avec la solution." -ForegroundColor Green
        } else {
            Write-Host ("  Envoi impossible : " + $Script:DerniereErreur) -ForegroundColor Yellow
        }
    }
}
if (-not $envoye) { Write-Host "  Envoyez le fichier du bureau a contact@rapidehaccp.fr (ou une photo de l'ecran)." -ForegroundColor White }
Start-Process notepad.exe $out
