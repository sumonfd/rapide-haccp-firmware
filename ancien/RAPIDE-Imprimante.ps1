# =====================================================================
#  RAPIDE HACCP - Passerelle d'impression  (version 2)
#
#  Partage l'imprimante thermique de la caisse sur le reseau local, pour
#  que l'application RAPIDE HACCP imprime les etiquettes DLC sans
#  imprimante supplementaire.
#
#  L'application envoie des commandes ESC/POS brutes sur le port TCP 9100.
#  Ce script ecoute ce port et transmet les octets, tels quels, a
#  l'imprimante : file Windows (mode RAW), port COM, ou imprimante reseau.
#
#  Version 2 : le script trouve tout seul le bon chemin vers l'imprimante.
#    - demande une fois les droits administrateur (pare-feu, pilote)
#    - ouvre le port 9100 dans le pare-feu Windows (reseau local)
#    - cherche : files Windows, ports USB sans pilote, ports COM (avec
#      detection automatique de la vitesse), imprimantes reseau (port 9100)
#    - imprime "TEST 1", "TEST 2"... et demande seulement :
#      "Un ticket 'TEST n' est-il sorti ? [o/N]"  (Entree = non)
#    - attend que le logiciel de caisse libere le port COM (20 s maxi)
#    - verifie toute la chaine en s'envoyant un ticket "Passerelle OK"
#
#  Lancement : double-cliquez sur RAPIDE-Imprimante.bat
#  Arret     : fermez la fenetre, ou Ctrl + C
#
#  Version 3.4 (10/11/2026) : on ne derange jamais le logiciel de caisse.
#    - l'imprimante a tickets est cherchee D'ABORD sur le reseau (sa prise
#      Ethernet) : la caisse garde son port COM / USB, rien a regler chez elle
#    - 'RAPIDE Partage' n'est plus cree tout seul (dernier recours, sur demande)
#
#  Version 3.6 (20/11/2026) : PORT VIRTUEL (com0com) quand la caisse garde le
#    port COM d'une imprimante sans prise reseau : la caisse garde son reglage,
#    la passerelle se place entre elle et l'imprimante. Retirer-Port-Virtuel.bat
#    remet tout comme avant. Etat : %ProgramData%\RapideHACCP\port-virtuel.txt
#
#  Options (utilisees par l'installateur RAPIDE HACCP Caisse) :
#    -Auto        demarrage automatique avec Windows : pas de question,
#                 pas d'essai, pas de demande d'autorisation
#    -ConfigOnly  trouver l'imprimante + ticket de test, puis quitter
#    -Manuel      ancienne recherche avec questions (par defaut, depuis le
#                 08/11/2026 : reglage TOUT AUTOMATIQUE, imprimante a tickets
#                 seulement, aucune question)
#  Options internes :
#    -ConfigDir   dossier de configuration (transmis lors de la relance en
#                 administrateur, pour garder celui de l'utilisateur)
#    -NoElevate   ne pas demander les droits administrateur
#    -Bibliotheque  charge seulement les fonctions (Diagnostic-Imprimante)
#
#  Fichiers : %APPDATA%\RapideHACCP\imprimante.txt   imprimante choisie
#             %APPDATA%\RapideHACCP\passerelle.log   journal (1 Mo maxi)
#  Valeurs possibles dans imprimante.txt :
#    POS-80               nom d'une file d'impression Windows (mode RAW)
#    COM3@115200          port serie (ou USB virtuel) et sa vitesse
#    COM3                 idem, 9600 bauds (ancien format)
#    ip:192.168.1.50      imprimante reseau, port 9100
#    ip:192.168.1.50:9101 imprimante reseau, autre port
#
#  Ecrit pour Windows PowerShell 5.1 (Windows 10 / 11).
#  Textes en ASCII seulement : la console Windows abime les accents.
# =====================================================================

param(
    [switch]$Auto,
    [switch]$ConfigOnly,
    [string]$ConfigDir = '',
    [switch]$NoElevate,
    [switch]$Manuel,
    [switch]$Bibliotheque,
    [switch]$RetirerPortVirtuel
)

$ErrorActionPreference = 'Stop'
$Script:Version   = '3.6'
$Port             = 9100
$Script:NomRegle  = 'RAPIDE HACCP - imprimante'
$Script:NomFileCreee = 'Imprimante thermique RAPIDE'
# Mode partage (v2.1) : une imprimante Windows "RAPIDE Partage" dont le port
# est 127.0.0.1:9100, c'est-a-dire cette passerelle. Le logiciel de caisse
# imprime dessus, la passerelle transmet a la vraie imprimante, et le port
# COM n'est plus garde ouvert par personne : caisse et etiquettes passent
# l'un apres l'autre par le meme chemin.
$Script:NomPartage  = 'RAPIDE Partage'
# Envoi du rapport de diagnostic au support RAPIDE HACCP (cle publique, lecture
# seule cote serveur pour l'administrateur ; 100 Ko max, 20 par heure).
$Script:UrlSupport  = 'http://127.0.0.1:9/essai'
$Script:CleSupport  = 'essai'
$Script:PortPartage = 'RAPIDE_PARTAGE_9100'
$Script:Vitesses  = @(9600, 19200, 38400, 57600, 115200)
$Script:MaxEssais = 6
$Script:DerniereErreur = ''
$Script:PortsOccupes = @{}
# v3.4 : la caisse garde son port COM et aucune route reseau n'existe.
$Script:CaisseGardePort = $false
$Script:ProchaineRechercheReseau = (Get-Date)

if (-not $ConfigDir) { $ConfigDir = Join-Path $env:APPDATA 'RapideHACCP' }
$cfgDir  = $ConfigDir
$cfgFile = Join-Path $cfgDir 'imprimante.txt'
$logFile = Join-Path $cfgDir 'passerelle.log'
try { if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null } } catch {}

# ---------------------------------------------------------------------
# Envoi RAW au spouleur Windows (winspool)
# ---------------------------------------------------------------------
if (-not ('RapideRawPrinter' -as [type])) {
Add-Type @'
using System;
using System.Runtime.InteropServices;

public class RapideRawPrinter
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public class DOCINFO
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string pDocName;
        [MarshalAs(UnmanagedType.LPWStr)] public string pOutputFile;
        [MarshalAs(UnmanagedType.LPWStr)] public string pDataType;
    }

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool OpenPrinter(string src, out IntPtr hPrinter, IntPtr pd);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool ClosePrinter(IntPtr hPrinter);
    // StartDocPrinter renvoie le numero du travail (0 = echec).
    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern int StartDocPrinter(IntPtr hPrinter, int level,
        [In, MarshalAs(UnmanagedType.LPStruct)] DOCINFO di);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool EndDocPrinter(IntPtr hPrinter);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool StartPagePrinter(IntPtr hPrinter);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool EndPagePrinter(IntPtr hPrinter);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool WritePrinter(IntPtr hPrinter, IntPtr pBytes,
        int dwCount, out int dwWritten);

    public static int LastError = 0;
    public static int LastJobId = 0;

    // Envoie les octets bruts (ESC/POS) directement au spouleur, en mode RAW.
    // Le pilote ne doit rien reinterpreter : l'etiquette est deja une trame
    // raster "GS v 0" produite par l'application.
    public static bool SendBytes(string printerName, byte[] bytes)
    {
        LastError = 0;
        LastJobId = 0;
        IntPtr hPrinter;
        if (!OpenPrinter(printerName, out hPrinter, IntPtr.Zero))
        {
            LastError = Marshal.GetLastWin32Error();
            return false;
        }

        DOCINFO di = new DOCINFO();
        di.pDocName  = "RAPIDE HACCP - etiquette DLC";
        di.pDataType = "RAW";

        bool ok = false;
        try
        {
            int job = StartDocPrinter(hPrinter, 1, di);
            if (job != 0)
            {
                LastJobId = job;
                if (StartPagePrinter(hPrinter))
                {
                    IntPtr p = Marshal.AllocCoTaskMem(bytes.Length);
                    try
                    {
                        Marshal.Copy(bytes, 0, p, bytes.Length);
                        int written;
                        ok = WritePrinter(hPrinter, p, bytes.Length, out written);
                        if (!ok) LastError = Marshal.GetLastWin32Error();
                        else if (written != bytes.Length) { ok = false; LastError = 0; }
                    }
                    finally { Marshal.FreeCoTaskMem(p); }
                    EndPagePrinter(hPrinter);
                }
                else LastError = Marshal.GetLastWin32Error();
                EndDocPrinter(hPrinter);
            }
            else LastError = Marshal.GetLastWin32Error();
        }
        finally { ClosePrinter(hPrinter); }
        return ok;
    }
}
'@
}

# ---------------------------------------------------------------------
# Outils : console, journal, texte
# ---------------------------------------------------------------------
function Say([string]$Texte = '', [string]$Couleur = 'White') {
    Write-Host $Texte -ForegroundColor $Couleur
}

# Retire les accents (la console et l'imprimante en mode texte les abiment).
function ConvertTo-Ascii([string]$s) {
    if (-not $s) { return '' }
    $d = $s.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $d.ToCharArray()) {
        $cat = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($c)
        if ($cat -eq [System.Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        $n = [int]$c
        if ($n -ge 32 -and $n -lt 127) { [void]$sb.Append($c) }
        elseif ($n -eq 0x2019 -or $n -eq 0x2018) { [void]$sb.Append("'") }
        else { [void]$sb.Append(' ') }
    }
    return $sb.ToString().Trim()
}

# Message lisible d'une erreur PowerShell ou d'une exception .NET.
function Get-Raison($x) {
    try {
        if ($x -is [System.Management.Automation.ErrorRecord]) { $x = $x.Exception }
        if ($x -is [System.Exception]) { return (ConvertTo-Ascii $x.GetBaseException().Message) }
        return (ConvertTo-Ascii ([string]$x))
    } catch { return 'erreur inconnue' }
}

function Test-AccesRefuse($x) {
    try {
        if ($x -is [System.Management.Automation.ErrorRecord]) { $x = $x.Exception }
        if ($x -is [System.Exception]) { return ($x.GetBaseException() -is [System.UnauthorizedAccessException]) }
    } catch {}
    return $false
}

# Journal %APPDATA%\RapideHACCP\passerelle.log, renomme en .log.1 a 1 Mo.
function Write-Journal([string]$Message) {
    try {
        if (Test-Path $logFile) {
            if ((Get-Item $logFile).Length -gt 1MB) {
                $ancien = $logFile + '.1'
                if (Test-Path $ancien) { [System.IO.File]::Delete($ancien) }
                [System.IO.File]::Move($logFile, $ancien)
            }
        }
        $ligne = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + (ConvertTo-Ascii $Message) + "`r`n"
        [System.IO.File]::AppendAllText($logFile, $ligne, [System.Text.Encoding]::UTF8)
    } catch {}
}

function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-MessageWin32([int]$Code) {
    if ($Code -eq 0) { return 'envoi incomplet ou erreur inconnue' }
    $m = ''
    try { $m = (New-Object System.ComponentModel.Win32Exception $Code).Message } catch {}
    $aide = ''
    if ($Code -eq 1801) { $aide = 'file d''impression introuvable' }
    elseif ($Code -eq 1804) { $aide = 'le pilote refuse le mode RAW (pilote type v4 / XPS)' }
    elseif ($Code -eq 5) { $aide = 'acces refuse' }
    elseif ($Code -eq 1722 -or $Code -eq 1706) { $aide = 'service Spouleur d''impression arrete' }
    elseif ($Code -eq 1797) { $aide = 'pilote d''imprimante inconnu' }
    $t = "code $Code"
    if ($aide) { $t += " - $aide" }
    if ($m) { $t += " ($m)" }
    return (ConvertTo-Ascii $t)
}

# ---------------------------------------------------------------------
# Tickets ESC/POS
# ---------------------------------------------------------------------
# Construit une etiquette de test en ESC/POS.
# Texte en ASCII uniquement : le mode texte ESC/POS ne gere pas les accents
# de maniere fiable d'une imprimante a l'autre. Les vraies etiquettes, elles,
# sont envoyees par l'application sous forme d'image raster (GS v 0), ou les
# accents et le rouge de la DLC sortent parfaitement.
function Get-EtiquetteTest {
    param([string]$Imprimante, [string[]]$Adresses, [int]$Port, [string]$Message = 'Impression OK')

    $octets = New-Object System.Collections.Generic.List[byte]
    function Ajouter([byte[]]$b) { $octets.AddRange($b) }
    function Texte([string]$t) {
        Ajouter ([System.Text.Encoding]::ASCII.GetBytes((ConvertTo-Ascii $t) + "`n"))
    }

    Ajouter @(0x1B,0x40)            # ESC @   initialisation
    Ajouter @(0x1B,0x61,0x01)       # ESC a 1 centre
    Ajouter @(0x1D,0x21,0x11)       # GS ! 11 double hauteur + largeur
    Texte "RAPIDE HACCP"
    Ajouter @(0x1D,0x21,0x00)       # GS ! 00 taille normale
    Texte "Passerelle d'impression"
    Texte "------------------------"
    Ajouter @(0x1B,0x61,0x00)       # ESC a 0 aligne a gauche
    Texte ("Imprimante : " + $Imprimante)
    foreach ($a in $Adresses) {
        Texte ("Adresse    : " + $a + "  port " + $Port)
    }
    Texte ("Date       : " + (Get-Date).ToString('dd/MM/yyyy HH:mm'))
    Ajouter @(0x1B,0x61,0x01)
    Texte ""
    Ajouter @(0x1B,0x45,0x01)       # ESC E 1 gras
    Ajouter @(0x1D,0x21,0x11)
    Texte $Message
    Ajouter @(0x1D,0x21,0x00)
    Ajouter @(0x1B,0x45,0x00)       # ESC E 0 fin gras
    Texte ""
    Texte "Saisissez l'adresse ci-dessus dans"
    Texte "Reglages > Imprimante thermique"

    Ajouter @(0x1B,0x64,0x04)       # ESC d 4 avance papier
    Ajouter @(0x1D,0x56,0x41,0x03)  # GS V A 3 coupe partielle (ignore si pas de massicot)

    # La virgule empeche PowerShell de "derouler" le tableau : sans elle,
    # byte[] arriverait en object[] et la trame ESC/POS serait corrompue.
    return ,$octets.ToArray()
}

# Ticket d'essai court : un gros "TEST n" et le chemin essaye.
function Get-TicketEssai([int]$Numero, [string]$Methode) {
    $o = New-Object System.Collections.Generic.List[byte]
    $o.AddRange([byte[]](0x1B,0x40))           # ESC @ (vide aussi le tampon)
    $o.AddRange([byte[]](0x1B,0x61,0x01))      # centre
    $o.AddRange([byte[]](0x1D,0x21,0x33))      # GS ! 33 : 4 x largeur, 4 x hauteur
    $o.AddRange([System.Text.Encoding]::ASCII.GetBytes("TEST $Numero`n"))
    $o.AddRange([byte[]](0x1D,0x21,0x00))
    $o.AddRange([System.Text.Encoding]::ASCII.GetBytes("RAPIDE HACCP`n" + (ConvertTo-Ascii $Methode) + "`n"))
    $o.AddRange([byte[]](0x1B,0x64,0x03))      # avance 3 lignes
    $o.AddRange([byte[]](0x1D,0x56,0x41,0x03)) # coupe
    return ,$o.ToArray()
}

# ---------------------------------------------------------------------
# Decouverte : files Windows
# ---------------------------------------------------------------------
$Script:RegexVirtuelle = '(?i)Microsoft Print to PDF|Microsoft XPS|XPS Document|OneNote|\bFax\b|Send To|Envoyer vers|Adobe PDF|\bPDF|PDFCreator|CutePDF|doPDF|Bullzip|Foxit|AnyDesk|TeamViewer|Snagit|Remote Desktop|Bureau a distance|redirig|redirected|Root Print Queue|Nitro'
$Script:RegexPortVirtuel = '(?i)^(PORTPROMPT:|SHRFAX:|nul:?$|XPSPort:|FILE:|TS\d+|AnyDesk|Microsoft\.Office|Ne\d\d:)'
$Script:RegexThermique = '(?i)\bPOS\b|POS[- ]?(58|80)|\b(58|80)\s?mm\b|\b(58|80)\b|thermal|thermique|receipt|ticket|caisse|\bTM-|Epson TM|Xprinter|\bXP-|\bStar\b|\bTSP|Rongta|\bRP\d{3}|HPRT|Bixolon|\bSRP-|Citizen|\bCT-S|Sewoo|Munbyn|Netum|Posiflex|Aures|SNBC|Generic\s*/\s*Text Only|Text Only|Texte seul|ESC/?POS'
$Script:RegexBureau = '(?i)LaserJet|OfficeJet|DeskJet|\bENVY\b|\bHP\b|Canon|Brother|Lexmark|Kyocera|Ricoh|Samsung|Xerox|Konica|Sharp|\bDell\b|\bOKI\b|Pantum|EPSON\s+(XP|ET|WF|L)-?\d'
$Script:RegexPortUsb = '(?i)^(USB\d|TMUSB|ESDPRT|USBPRN|DOT4)'

# Toutes les files d'impression, avec port, pilote et "par defaut".
# Deux methodes, car sur certains PC l'une des deux echoue (WMI en panne,
# ou module PrintManagement absent).
function Get-FilesImpression {
    $f = @()
    $defaut = ''
    try {
        $d = Get-CimInstance Win32_Printer -Filter 'Default=TRUE' -ErrorAction Stop | Select-Object -First 1
        if ($d) { $defaut = [string]$d.Name }
    } catch {}
    try {
        $f = @(Get-Printer -ErrorAction Stop | ForEach-Object {
            [pscustomobject]@{ Name = [string]$_.Name; Port = [string]$_.PortName; Driver = [string]$_.DriverName; Defaut = ([string]$_.Name -eq $defaut) } })
    } catch {}
    if ($f.Count -eq 0) {
        try {
            $f = @(Get-CimInstance Win32_Printer -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; Port = [string]$_.PortName; Driver = [string]$_.DriverName; Defaut = [bool]$_.Default } })
        } catch {}
    }
    return $f
}

# Note de 0 (ignoree) a ~95 pour une file Windows.
function Get-EvaluationFile($f) {
    $txt  = [string]$f.Name + ' ' + [string]$f.Driver
    $port = [string]$f.Port
    if ([string]$f.Name -eq $Script:NomPartage -or $port -eq $Script:PortPartage -or $port -match '^127\.0\.0\.1') {
        return [pscustomobject]@{ Score = 0; Note = 'c''est la passerelle elle-meme (mode partage)' }
    }
    if ($txt -match $Script:RegexVirtuelle -or $port -match $Script:RegexPortVirtuel) {
        return [pscustomobject]@{ Score = 0; Note = 'imprimante virtuelle, ignoree' }
    }
    $therm = ($txt -match $Script:RegexThermique)
    if (($txt -match $Script:RegexBureau) -and ($txt -notmatch '(?i)\bTM-|\bTSP|thermal|thermique|receipt|\bPOS\b')) {
        return [pscustomobject]@{ Score = 0; Note = 'imprimante de bureau, ignoree' }
    }
    $s = 10
    $notes = @()
    if ($therm) { $s += 45; $notes += 'nom d''imprimante a tickets' }
    if ($port -match $Script:RegexPortUsb) { $s += 20; $notes += 'USB' }
    elseif ($port -match '(?i)^COM\d+') { $s += 25; $notes += 'port serie' }
    elseif ($port -match '(?i)^LPT\d') { $s += 5; $notes += 'port parallele' }
    elseif ($port -match '\d{1,3}(\.\d{1,3}){3}|(?i)^IP_|^WSD') { $s += 10; $notes += 'reseau' }
    if ($f.Defaut) { $s += 10; $notes += 'imprimante par defaut' }
    return [pscustomobject]@{ Score = $s; Note = ($notes -join ', ') }
}

# Imprimante USB branchee mais SANS file d'impression : Windows la voit
# (port USB001, USB002...) mais aucun pilote n'a ete installe, donc elle
# n'apparait nulle part. On peut lui creer une file avec le pilote
# "Generic / Text Only" : il transmet les octets tels quels.
function Get-PortsUsbLibres {
    $utilises = @(Get-FilesImpression | ForEach-Object { $_.Port })
    $ports = @()
    try { $ports = @(Get-PrinterPort -ErrorAction Stop | Where-Object { $_.Name -like 'USB*' } | ForEach-Object { [string]$_.Name }) } catch {}
    if ($ports.Count -eq 0) {
        try { $ports += @((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports' -ErrorAction Stop).PSObject.Properties | Where-Object { $_.Name -like 'USB*' } | ForEach-Object { [string]$_.Name }) } catch {}
    }
    return @($ports | Sort-Object -Unique | Where-Object { $utilises -notcontains $_ })
}

# 09/11/2026 - AL MADINAH (Windows 10 IoT LTSC) : le pilote "Generic / Text Only"
# n'etait pas installe -> "The specified driver does not exist", le mode partage
# echouait. On l'installe depuis les fichiers de Windows, de 3 facons.
function Install-PiloteTexte {
    $nomPilote = 'Generic / Text Only'
    $ok = { try { return [bool](Get-PrinterDriver -Name $nomPilote -ErrorAction Stop) } catch { return $false } }
    if (& $ok) { return $true }
    try { Add-PrinterDriver -Name $nomPilote -ErrorAction Stop } catch { Write-Journal ("Pilote texte (1) : " + (Get-Raison $_)) }
    if (& $ok) { Write-Journal "Pilote 'Generic / Text Only' installe"; return $true }
    # 2. Depuis le magasin de pilotes de Windows (ntprint.inf / prnge001.inf).
    $infs = @()
    try {
        $infs = @(Get-ChildItem -Path (Join-Path $env:windir 'System32\DriverStore\FileRepository') -Recurse -Include 'prnge001.inf', 'ntprint.inf' -ErrorAction SilentlyContinue |
                  Select-Object -ExpandProperty FullName)
    } catch {}
    $infs += (Join-Path $env:windir 'inf\ntprint.inf')
    foreach ($inf in $infs) {
        if (-not (Test-Path $inf)) { continue }
        try { Add-PrinterDriver -Name $nomPilote -InfPath $inf -ErrorAction Stop } catch {}
        if (& $ok) { Write-Journal ("Pilote 'Generic / Text Only' installe depuis " + $inf); return $true }
    }
    # 3. L'assistant d'installation d'imprimante de Windows.
    $arg = 'printui.dll,PrintUIEntry /ia /m "{0}" /f "{1}"' -f $nomPilote, (Join-Path $env:windir 'inf\ntprint.inf')
    try { Start-Process -FilePath 'rundll32.exe' -ArgumentList $arg -Wait | Out-Null } catch {}
    Start-Sleep -Seconds 2
    if (& $ok) { Write-Journal "Pilote 'Generic / Text Only' installe (printui)"; return $true }
    Write-Journal "Pilote 'Generic / Text Only' introuvable sur ce PC"
    return $false
}

function New-FileThermique([string]$PortUsb) {
    $nom = $Script:NomFileCreee
    [void](Install-PiloteTexte)
    $existe = $null
    try { $existe = Get-Printer -Name $nom -ErrorAction Stop } catch {}
    if ($existe) {
        Set-Printer -Name $nom -PortName $PortUsb -ErrorAction Stop
        return $nom
    }
    try {
        Add-Printer -Name $nom -DriverName 'Generic / Text Only' -PortName $PortUsb -ErrorAction Stop
    } catch {
        $premiere = Get-Raison $_
        # Deuxieme methode : l'assistant d'installation de Windows (printui).
        $inf = Join-Path $env:windir 'inf\ntprint.inf'
        $arg = 'printui.dll,PrintUIEntry /if /b "{0}" /f "{1}" /r "{2}" /m "Generic / Text Only"' -f $nom, $inf, $PortUsb
        try { Start-Process -FilePath 'rundll32.exe' -ArgumentList $arg -Wait | Out-Null } catch {}
        Start-Sleep -Seconds 2
        $existe = $null
        try { $existe = Get-Printer -Name $nom -ErrorAction Stop } catch {}
        if (-not $existe) { throw ("creation de la file impossible : " + $premiere) }
    }
    return $nom
}

# ---------------------------------------------------------------------
# Decouverte : ports COM
# ---------------------------------------------------------------------
# Beaucoup d'imprimantes thermiques "sans marque" (POS-58, POS-80, Xprinter,
# Munbyn, Netum...) se presentent a Windows comme un port COM virtuel
# (puces CH340, PL2303, CP210x, ou USB CDC) et non comme une imprimante.
$Script:RegexComAutre = '(?i)Bluetooth|Modem|Active Management|\bAMT\b|\bSOL\b|Ingenico|Verifone|\bPAX\b|Worldline|\bTPE\b|paiement|payment|Balance|\bScale|Mettler|Bizerba|Dibal|Scanner|Douchette|Honeywell|Datalogic|\bGPS\b|Arduino|com0com'

function Get-PortsSerie {
    $r = @()
    $noms = @()
    try { $noms = @([System.IO.Ports.SerialPort]::GetPortNames() | ForEach-Object { ([string]$_).Trim([char]0).Trim() } | Sort-Object -Unique) } catch {}
    $pnp = @()
    try { $pnp = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.Name -match '\(COM\d+\)' }) } catch {}
    foreach ($n in $noms) {
        if (-not $n) { continue }
        $d = $pnp | Where-Object { $_.Name -match ('\(' + $n + '\)') } | Select-Object -First 1
        $nom = $n
        $id = ''
        if ($d) { $nom = [string]$d.Name; $id = [string]$d.PNPDeviceID }
        $r += [pscustomobject]@{ Port = $n; Nom = (ConvertTo-Ascii $nom); Id = $id }
    }
    return $r
}

function New-PortSerie([string]$Nom, [int]$Baud) {
    $sp = New-Object System.IO.Ports.SerialPort -ArgumentList $Nom, $Baud, ([System.IO.Ports.Parity]::None), 8, ([System.IO.Ports.StopBits]::One)
    $sp.Handshake = [System.IO.Ports.Handshake]::None
    $sp.DtrEnable = $true
    $sp.RtsEnable = $true
    $sp.ReadTimeout = 400
    $sp.WriteTimeout = 3000
    return $sp
}

# Envoie DLE EOT 1 (etat en temps reel). Une imprimante ESC/POS repond un
# octet de la forme 0xx1xx10 : (octet AND 0x93) = 0x12. Rien ne s'imprime.
function Test-StatutEscPos($sp) {
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write([byte[]](0x10, 0x04, 0x01), 0, 3)
    $fin = (Get-Date).AddMilliseconds(450)
    while ((Get-Date) -lt $fin) {
        if ($sp.BytesToRead -gt 0) {
            $b = $sp.ReadByte()
            if (($b -band 0x93) -eq 0x12) { return $true }
        } else {
            Start-Sleep -Milliseconds 20
        }
    }
    return $false
}

# Ouvre le port et cherche la vitesse a laquelle l'imprimante repond.
# Etat : 'repond' (Baud trouve), 'muet', 'occupe' (garde ouvert par un autre
# programme), 'erreur'.
function Find-BaudCom([string]$Nom) {
    $sp = $null
    try { $sp = New-PortSerie $Nom 9600 } catch {
        return [pscustomobject]@{ Etat = 'erreur'; Baud = 0; Raison = (Get-Raison $_) }
    }
    try {
        $sp.Open()
    } catch {
        $err = $_
        try { $sp.Dispose() } catch {}
        if (Test-AccesRefuse $err) {
            return [pscustomobject]@{ Etat = 'occupe'; Baud = 0; Raison = 'garde ouvert par un autre programme (logiciel de caisse ?)' }
        }
        return [pscustomobject]@{ Etat = 'erreur'; Baud = 0; Raison = (Get-Raison $err) }
    }
    try {
        foreach ($baud in $Script:Vitesses) {
            try { $sp.BaudRate = $baud } catch { continue }
            Start-Sleep -Milliseconds 60
            $ok = $false
            try { $ok = Test-StatutEscPos $sp } catch { $ok = $false }
            if ($ok) {
                # ESC @ : efface les octets parasites recus aux mauvaises vitesses.
                try { $sp.Write([byte[]](0x1B, 0x40), 0, 2); Start-Sleep -Milliseconds 100 } catch {}
                return [pscustomobject]@{ Etat = 'repond'; Baud = $baud; Raison = '' }
            }
        }
        return [pscustomobject]@{ Etat = 'muet'; Baud = 0; Raison = 'aucune reponse au signal d''etat ESC/POS' }
    } finally {
        try { $sp.Close() } catch {}
        try { $sp.Dispose() } catch {}
    }
}

# ---------------------------------------------------------------------
# Decouverte : reseau
# ---------------------------------------------------------------------
function Get-ReseauxLocaux {
    $r = @()
    $cfgs = @()
    try { $cfgs = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' -ErrorAction Stop) } catch {}
    foreach ($c in $cfgs) {
        $ips = @($c.IPAddress)
        $masques = @($c.IPSubnet)
        $gw = ''
        if ($c.DefaultIPGateway) { $gw = [string](@($c.DefaultIPGateway)[0]) }
        for ($i = 0; $i -lt $ips.Count; $i++) {
            $ip = [string]$ips[$i]
            if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { continue }
            if ($ip -like '127.*' -or $ip -like '169.254.*') { continue }
            $m = ''
            if ($i -lt $masques.Count) { $m = [string]$masques[$i] }
            $r += [pscustomobject]@{ Ip = $ip; Masque = $m; Passerelle = $gw; Description = (ConvertTo-Ascii ([string]$c.Description)) }
        }
    }
    return $r
}

# Plus la note est haute, plus l'adresse est probablement celle du Wi-Fi /
# reseau de la boutique (celle a saisir dans l'application).
function Get-ScoreIp($r) {
    $s = 0
    if ($r.Passerelle) { $s += 50 }
    if ($r.Ip -like '192.168.*') { $s += 30 }
    elseif ($r.Ip -like '10.*') { $s += 20 }
    elseif ($r.Ip -match '^172\.(1[6-9]|2\d|3[01])\.') { $s += 10 }
    if ($r.Description -match '(?i)virtual|vEthernet|Hyper-V|VMware|VirtualBox|\bTAP\b|Tailscale|ZeroTier|Hamachi|Loopback|WAN Miniport|Bluetooth|VPN') { $s -= 100 }
    if ($r.Ip -like '192.168.56.*') { $s -= 50 }
    # 09/11/2026 - adresse ajoutee par la passerelle pour joindre une imprimante
    # restee sur son adresse d'usine : jamais l'adresse a saisir dans l'app.
    if ($r.Ip -match '^192\.168\.(123|192)\.250$') { $s -= 60 }
    return $s
}

function Get-AdressesPc {
    return @(Get-ReseauxLocaux | Sort-Object -Property @{ Expression = { Get-ScoreIp $_ }; Descending = $true } | ForEach-Object { $_.Ip } | Select-Object -Unique)
}

# Cherche les appareils qui acceptent une connexion sur le port 9100 dans
# les reseaux /24 du PC. Toutes les connexions partent en meme temps
# (asynchrones) ; on attend au plus $DelaiMs.
function Find-ImprimantesReseau([int]$DelaiMs = 700) {
    $locaux = @(Get-ReseauxLocaux | Where-Object { (Get-ScoreIp $_) -gt -50 })
    $miennes = @($locaux | ForEach-Object { $_.Ip })
    $bases = @($locaux | ForEach-Object { (($_.Ip -split '\.')[0..2]) -join '.' } | Select-Object -Unique)
    if ($bases.Count -gt 4) { $bases = $bases[0..3] }
    $essais = New-Object System.Collections.ArrayList
    foreach ($b in $bases) {
        for ($h = 1; $h -le 254; $h++) {
            $ip = "$b.$h"
            if ($miennes -contains $ip) { continue }
            $c = New-Object System.Net.Sockets.TcpClient
            try {
                $ar = $c.BeginConnect([System.Net.IPAddress]::Parse($ip), $Port, $null, $null)
                [void]$essais.Add([pscustomobject]@{ Ip = $ip; Client = $c; Ar = $ar })
            } catch {
                try { $c.Close() } catch {}
            }
        }
    }
    $fin = (Get-Date).AddMilliseconds($DelaiMs)
    while ((Get-Date) -lt $fin) {
        $tous = $true
        foreach ($e in $essais) { if (-not $e.Ar.IsCompleted) { $tous = $false; break } }
        if ($tous) { break }
        Start-Sleep -Milliseconds 50
    }
    $trouves = @()
    foreach ($e in $essais) {
        if ($e.Ar.IsCompleted) {
            try {
                $e.Client.EndConnect($e.Ar)
                if ($e.Client.Connected) { $trouves += $e.Ip }
            } catch {}
        }
        try { $e.Client.Close() } catch {}
    }
    return $trouves
}

# ---------------------------------------------------------------------
# Decouverte : appareils USB sans pilote (information)
# ---------------------------------------------------------------------
$Script:FabricantsUsb = @{
    '04B8' = 'Epson'; '0519' = 'Star Micronics'; '1504' = 'Bixolon'; '0DD4' = 'Custom';
    '154F' = 'SNBC'; '0416' = 'Winbond (imprimantes POS-58 / POS-80 generiques)';
    '0483' = 'STMicroelectronics (imprimantes generiques)'; '28E9' = 'GigaDevice (imprimantes generiques)';
    '1FC9' = 'NXP (imprimantes generiques)'; '0FE6' = 'puce courante d''imprimantes generiques';
    '1A86' = 'QinHeng CH340 (USB-serie)'; '067B' = 'Prolific (USB-serie)';
    '10C4' = 'Silicon Labs (USB-serie)'; '0403' = 'FTDI (USB-serie)'
}

function Get-VidUsb([string]$Id) {
    if ($Id -match 'VID_([0-9A-Fa-f]{4})') { return $Matches[1].ToUpper() }
    return ''
}

function Get-NomFabricant([string]$Vid) {
    if ($Vid -and $Script:FabricantsUsb.ContainsKey($Vid)) { return $Script:FabricantsUsb[$Vid] }
    return ''
}

function Get-UsbSansPilote {
    try {
        return @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object {
            $_.PNPDeviceID -like 'USB*' -and $_.ConfigManagerErrorCode -ne 0 })
    } catch { return @() }
}

# ---------------------------------------------------------------------
# Decouverte complete -> candidats notes
# ---------------------------------------------------------------------
function New-Candidat([string]$Type, [string]$Libelle, [int]$Score, [string]$Cible) {
    return [pscustomobject]@{
        Type = $Type; Libelle = $Libelle; Score = $Score; Cible = $Cible
        Confirme = $false; Port = ''; Baud = 0; Ordre = 0
    }
}

function Get-Decouverte([bool]$EstAdmin, [bool]$AvecReseau = $true, [bool]$Afficher = $true, [bool]$SonderCom = $true) {
    $d = @{
        Candidats = New-Object System.Collections.ArrayList
        Files = @(); Com = @(); UsbLibres = @(); SansPilote = @(); Reseau = @()
    }
    $ordre = 0
    if ($Afficher) { Say "  Recherche de l'imprimante..." 'White' }

    # 1. Files Windows
    $comCouverts = @{}
    foreach ($f in @(Get-FilesImpression)) {
        $ev = Get-EvaluationFile $f
        $d.Files += [pscustomobject]@{ Name = $f.Name; Port = $f.Port; Driver = $f.Driver; Defaut = $f.Defaut; Score = $ev.Score; Note = $ev.Note }
        if ($ev.Score -le 0) { continue }
        if ($f.Port -match '(?i)^(COM\d+):?$') { $comCouverts[$Matches[1].ToUpper()] = $f.Name }
        $lib = "File Windows '{0}' ({1})" -f (ConvertTo-Ascii $f.Name), $f.Port
        $c = New-Candidat 'file' $lib $ev.Score $f.Name
        $ordre++; $c.Ordre = $ordre
        [void]$d.Candidats.Add($c)
    }
    if ($Afficher) { Say ("    - files d'impression Windows : {0} (dont {1} utilisable(s))" -f $d.Files.Count, @($d.Files | Where-Object { $_.Score -gt 0 }).Count) 'Gray' }

    # 2. Ports USB d'imprimante sans file
    $d.UsbLibres = @(Get-PortsUsbLibres)
    foreach ($p in $d.UsbLibres) {
        $lib = "Imprimante USB sans pilote sur $p : creer sa file 'Generic / Text Only'"
        if (-not $EstAdmin) { $lib += ' (droits administrateur necessaires)' }
        $c = New-Candidat 'usbport' $lib 45 ''
        $c.Port = $p
        $ordre++; $c.Ordre = $ordre
        [void]$d.Candidats.Add($c)
    }
    if ($Afficher -and $d.UsbLibres.Count -gt 0) { Say ("    - port(s) USB d'imprimante sans pilote : {0}" -f ($d.UsbLibres -join ', ')) 'Gray' }

    # 3. Ports COM
    foreach ($sp in @(Get-PortsSerie)) {
        $info = [pscustomobject]@{ Port = $sp.Port; Nom = $sp.Nom; Etat = ''; Baud = 0; Raison = ''; File = '' }
        if ($comCouverts.ContainsKey($sp.Port.ToUpper())) { $info.File = $comCouverts[$sp.Port.ToUpper()] }
        if ($sp.Nom -match $Script:RegexComAutre) {
            $info.Etat = 'ignore'; $info.Raison = 'pas une imprimante (Bluetooth, modem, terminal de paiement, balance...)'
            $d.Com += $info
            if ($Afficher) { Say ("    - {0} : ignore ({1})" -f $sp.Nom, $info.Raison) 'DarkGray' }
            continue
        }
        if ($SonderCom) {
            $p = Find-BaudCom $sp.Port
            $info.Etat = $p.Etat; $info.Baud = $p.Baud; $info.Raison = $p.Raison
        } else {
            $info.Etat = 'non teste'
        }
        $d.Com += $info
        $couvert = ($info.File -ne '')
        if ($info.Etat -eq 'repond') {
            $s = 100
            if ($couvert) { $s = 80 }
            $c = New-Candidat 'com' ("{0} a {1} bauds (l'imprimante a repondu)" -f $sp.Nom, $info.Baud) $s ("{0}@{1}" -f $sp.Port, $info.Baud)
            $c.Port = $sp.Port; $c.Baud = $info.Baud; $c.Confirme = $true
            $ordre++; $c.Ordre = $ordre
            [void]$d.Candidats.Add($c)
            if ($Afficher) { Say ("    - {0} : imprimante detectee a {1} bauds" -f $sp.Nom, $info.Baud) 'Green' }
        } elseif ($info.Etat -eq 'occupe') {
            $Script:PortsOccupes[$sp.Port] = $true
            $s = 50
            if ($couvert) { $s = 40 }
            $c = New-Candidat 'com' ("{0} (occupe par un autre programme : on attendra qu'il le libere)" -f $sp.Nom) $s $sp.Port
            $c.Port = $sp.Port; $c.Baud = 0
            $ordre++; $c.Ordre = $ordre
            [void]$d.Candidats.Add($c)
            if ($Afficher) { Say ("    - {0} : OCCUPE par un autre programme (logiciel de caisse ?)" -f $sp.Nom) 'Yellow' }
        } elseif ($info.Etat -eq 'muet' -or $info.Etat -eq 'non teste') {
            $bonus = 0
            if ($sp.Nom -match '(?i)CH340|CH341|Prolific|PL2303|CP210|Silicon Labs|FTDI|USB Serial|USB-SERIAL|serie USB|Serial Device|POS|Printer|Imprimante') { $bonus = 5 }
            foreach ($vb in @(@(9600, 22), @(115200, 18))) {
                $c = New-Candidat 'com' ("{0} a {1} bauds" -f $sp.Nom, $vb[0]) ($vb[1] + $bonus) ("{0}@{1}" -f $sp.Port, $vb[0])
                $c.Port = $sp.Port; $c.Baud = $vb[0]
                $ordre++; $c.Ordre = $ordre
                [void]$d.Candidats.Add($c)
            }
            if ($Afficher) { Say ("    - {0} : libre, pas de reponse (sera essaye)" -f $sp.Nom) 'Gray' }
        } else {
            if ($Afficher) { Say ("    - {0} : erreur ({1})" -f $sp.Nom, $info.Raison) 'DarkGray' }
        }
    }

    # 4. Reseau
    if ($AvecReseau) {
        if ($Afficher) { Say "    - recherche d'imprimantes reseau (port 9100)..." 'Gray' }
        $d.Reseau = @(Find-ImprimantesReseau 700)
        foreach ($ip in $d.Reseau) {
            $c = New-Candidat 'ip' "Imprimante reseau $ip (port $Port)" 35 "ip:$ip"
            $ordre++; $c.Ordre = $ordre
            [void]$d.Candidats.Add($c)
        }
        if ($Afficher) {
            if ($d.Reseau.Count -gt 0) { Say ("      trouve : {0}" -f ($d.Reseau -join ', ')) 'Gray' }
            else { Say "      aucune" 'DarkGray' }
        }
    }

    # 5. Information : appareils USB sans pilote
    $d.SansPilote = @(Get-UsbSansPilote)
    if ($Afficher -and $d.SansPilote.Count -gt 0) {
        Say ""
        Say "  Appareils USB branches mais SANS PILOTE (Windows ne sait pas s'en servir) :" 'Yellow'
        foreach ($u in $d.SansPilote) {
            $vid = Get-VidUsb ([string]$u.PNPDeviceID)
            $fab = Get-NomFabricant $vid
            $t = "     - {0}   (identifiant USB {1})" -f (ConvertTo-Ascii ([string]$u.Name)), $vid
            if ($fab) { $t += " - $fab" }
            Say $t 'Yellow'
        }
    }
    return $d
}

# ---------------------------------------------------------------------
# Envoi des octets a la cible enregistree
# ---------------------------------------------------------------------
# Port COM : si le port est occupe (le logiciel de caisse imprime un ticket),
# on reessaie toutes les 300 ms pendant $AttenteSec secondes.
function Send-Com([string]$Nom, [int]$Baud, [byte[]]$Octets, [int]$AttenteSec = 20) {
    $debut = Get-Date
    $limite = $debut.AddSeconds($AttenteSec)
    $signale = $false
    $msTransfert = [int]([double]$Octets.Length * 10000.0 / [double]$Baud) + 5000
    while ($true) {
        $sp = New-PortSerie $Nom $Baud
        $sp.WriteTimeout = $msTransfert
        try {
            $sp.Open()
        } catch {
            $err = $_
            try { $sp.Dispose() } catch {}
            if (Test-AccesRefuse $err) {
                if ((Get-Date) -lt $limite) {
                    if (-not $signale) {
                        $signale = $true
                        Write-Journal ("{0} occupe par un autre programme (logiciel de caisse ?) : attente jusqu'a {1} s" -f $Nom, $AttenteSec)
                        Say ("     {0} occupe (la caisse imprime ?) : attente..." -f $Nom) 'DarkYellow'
                    }
                    Start-Sleep -Milliseconds 300
                    continue
                }
                $Script:PortsOccupes[$Nom] = $true
                $Script:DerniereErreur = "$Nom reste occupe par un autre programme (logiciel de caisse ?) apres $AttenteSec s"
            } else {
                $Script:DerniereErreur = "$Nom : " + (Get-Raison $err)
            }
            Write-Journal $Script:DerniereErreur
            return $false
        }
        try {
            if ($signale) { Write-Journal ("{0} libere apres {1} s" -f $Nom, [int]((Get-Date) - $debut).TotalSeconds) }
            $sp.Write($Octets, 0, $Octets.Length)
            $fin = (Get-Date).AddMilliseconds($msTransfert)
            while ($sp.BytesToWrite -gt 0 -and (Get-Date) -lt $fin) { Start-Sleep -Milliseconds 50 }
            Start-Sleep -Milliseconds 300
            return $true
        } catch {
            $Script:DerniereErreur = "$Nom : " + (Get-Raison $_)
            Write-Journal $Script:DerniereErreur
            return $false
        } finally {
            try { $sp.Close() } catch {}
            try { $sp.Dispose() } catch {}
        }
    }
}

function Send-File([string]$Nom, [byte[]]$Octets, [int]$Essais = 3) {
    for ($i = 1; $i -le $Essais; $i++) {
        $ok = $false
        $msg = ''
        try { $ok = [RapideRawPrinter]::SendBytes($Nom, $Octets) } catch { $msg = Get-Raison $_ }
        if ($ok) {
            if ($i -gt 1) { Write-Journal ("file '{0}' : reussi au essai {1}" -f $Nom, $i) }
            return $true
        }
        if (-not $msg) { $msg = Get-MessageWin32 ([RapideRawPrinter]::LastError) }
        $Script:DerniereErreur = "file Windows '" + (ConvertTo-Ascii $Nom) + "' : " + $msg
        if ($i -eq 1 -and $Essais -gt 1) { Write-Journal ($Script:DerniereErreur + ' - nouvel essai') }
        if ($i -lt $Essais) { Start-Sleep -Milliseconds 1000 }
    }
    Write-Journal $Script:DerniereErreur
    return $false
}

function Send-Ip([string]$Hote, [int]$P, [byte[]]$Octets) {
    for ($i = 1; $i -le 2; $i++) {
        $c = New-Object System.Net.Sockets.TcpClient
        try {
            $ar = $c.BeginConnect($Hote, $P, $null, $null)
            if (-not $ar.AsyncWaitHandle.WaitOne(3000)) { throw "pas de reponse de ${Hote} port $P" }
            $c.EndConnect($ar)
            $st = $c.GetStream()
            $st.WriteTimeout = 15000
            $st.Write($Octets, 0, $Octets.Length)
            $st.Flush()
            Start-Sleep -Milliseconds 200
            return $true
        } catch {
            $Script:DerniereErreur = "reseau ${Hote}:${P} : " + (Get-Raison $_)
        } finally {
            try { $c.Close() } catch {}
        }
        Start-Sleep -Milliseconds 500
    }
    Write-Journal $Script:DerniereErreur
    return $false
}

# Cible :
#   "COM3@9600" / "COM3"   imprimante sur port serie / USB virtuel
#   "ip:192.168.1.50[:p]"  imprimante reseau (port 9100 par defaut)
#   autre                  nom d'une file d'impression Windows (mode RAW)
function Send-Octets([string]$cible, [byte[]]$octets, [int]$AttenteCom = 20) {
    $Script:DerniereErreur = ''
    try {
        if ($cible -like 'pont:*') {
            # v3.6 : port virtuel (la caisse et les etiquettes partagent le meme port)
            if ($Script:CiblePont -ne $cible) { Close-Pont; $Script:CiblePont = $cible; $Script:PontRouvrir = (Get-Date) }
            return (Send-Pont $octets)
        }
        if ($cible -match '^(COM\d+)(@(\d+))?$') {
            $nom = $Matches[1]
            $baud = 9600
            if ($Matches[3]) { $baud = [int]$Matches[3] }
            return (Send-Com $nom $baud $octets $AttenteCom)
        }
        if ($cible -match '^ip:(.+)$') {
            $h = $Matches[1]
            $p = $Port
            if ($h -match '^(.+):(\d+)$') { $h = $Matches[1]; $p = [int]$Matches[2] }
            return (Send-Ip $h $p $octets)
        }
        return (Send-File $cible $octets 3)
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Erreur d'envoi : " + $Script:DerniereErreur)
        return $false
    }
}

function Get-LibelleCible([string]$c) {
    if (-not $c) { return 'aucune' }
    if ($c -match '^pont:(COM\d+)>(COM\d+)\|(COM\d+)@(\d+)$') { return ("port virtuel : caisse sur {0}, imprimante sur {1} a {2} bauds" -f $Matches[1], $Matches[3], $Matches[4]) }
    if ($c -match '^(COM\d+)@(\d+)$') { return ("port {0} a {1} bauds" -f $Matches[1], $Matches[2]) }
    if ($c -match '^(COM\d+)$') { return ("port {0} a 9600 bauds" -f $Matches[1]) }
    if ($c -match '^ip:(.+)$') { return ("imprimante reseau " + $Matches[1]) }
    return ("file Windows '" + (ConvertTo-Ascii $c) + "'")
}

# ---------------------------------------------------------------------
# Configuration enregistree
# ---------------------------------------------------------------------
function Read-Config {
    try {
        if (Test-Path $cfgFile) {
            $v = [string](Get-Content $cfgFile -Raw -ErrorAction Stop)
            if ($v) { return $v.Trim().TrimStart([char]0xFEFF).Trim() }
        }
    } catch {}
    return ''
}

function Save-Config([string]$Valeur) {
    Set-Content -Path $cfgFile -Value $Valeur -Encoding UTF8
    Write-Journal ("Imprimante enregistree : " + $Valeur)
}

# Port COM enregistre qui ne repond pas (rien de branche ?) alors qu'un AUTRE
# port COM est garde par un programme (le logiciel de caisse) : c'est presque
# toujours le mauvais port. Renvoie la liste des ports occupes, sinon @().
function Get-ComSuspect([string]$c) {
    if ($c -notmatch '^(COM\d+)') { return @() }
    $nom = $Matches[1]
    $p = Find-BaudCom $nom
    if ($p.Etat -ne 'muet') { return @() }
    $occ = @()
    foreach ($sp in @(Get-PortsSerie)) {
        if ($sp.Port -eq $nom) { continue }
        if ($sp.Nom -match $Script:RegexComAutre) { continue }
        if ((Find-BaudCom $sp.Port).Etat -eq 'occupe') { $occ += $sp.Port }
    }
    return $occ
}

function Test-CiblePresente([string]$c) {
    if ($c -like 'pont:*') {
        $pc = ConvertFrom-CiblePont $c
        if (-not $pc) { return $false }
        return (@(Get-NomsPortsSysteme) -contains $pc.Nous)
    }
    if ($c -match '^(COM\d+)') {
        $n = $Matches[1]
        $noms = @()
        try { $noms = @([System.IO.Ports.SerialPort]::GetPortNames() | ForEach-Object { ([string]$_).Trim([char]0).Trim() }) } catch {}
        return ($noms -contains $n)
    }
    if ($c -like 'ip:*') { return $true }
    return (@(Get-FilesImpression | ForEach-Object { $_.Name }) -contains $c)
}

# ---------------------------------------------------------------------
# Pare-feu Windows
# ---------------------------------------------------------------------
function Set-RegleParefeu {
    $ErrorActionPreference = 'Continue'
    $nom = $Script:NomRegle
    $null = & netsh advfirewall firewall delete rule name="$nom" 2>&1
    $sortie = & netsh advfirewall firewall add rule name="$nom" dir=in action=allow protocol=TCP localport=$Port profile=any remoteip=localsubnet 2>&1
    $ok = ($LASTEXITCODE -eq 0)
    if (-not $ok) { Write-Journal ("netsh : " + (($sortie | ForEach-Object { [string]$_ }) -join ' ')) }
    return $ok
}

function Test-RegleParefeu {
    $ErrorActionPreference = 'Continue'
    $nom = $Script:NomRegle
    $null = & netsh advfirewall firewall show rule name="$nom" 2>&1
    return ($LASTEXITCODE -eq 0)
}

# Si quelqu'un a clique "Annuler" sur la fenetre du pare-feu, Windows a cree
# des regles qui BLOQUENT powershell.exe ; elles passent avant notre regle.
function Get-BlocagesPowershell {
    $r = @()
    try {
        foreach ($regle in @(Get-NetFirewallRule -Direction Inbound -Action Block -Enabled True -ErrorAction Stop)) {
            $app = $null
            try { $app = Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $regle -ErrorAction Stop } catch {}
            if ($app -and ([string]$app.Program) -match '(?i)\\powershell\.exe$') { $r += $regle }
        }
    } catch {}
    return $r
}

function Disable-BlocagesPowershell {
    $n = 0
    foreach ($regle in @(Get-BlocagesPowershell)) {
        try { Disable-NetFirewallRule -InputObject $regle -ErrorAction Stop; $n++ } catch {}
    }
    return $n
}

function Get-ProprietairePort {
    try {
        $c = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop)
        if ($c.Count -gt 0) {
            $p = Get-Process -Id $c[0].OwningProcess -ErrorAction Stop
            return [string]$p.ProcessName
        }
    } catch {}
    return ''
}

# ---------------------------------------------------------------------
# Essais automatiques
# ---------------------------------------------------------------------
# Attend que le travail quitte la file Windows. Renvoie '' s'il est parti
# (imprime), sinon son etat (il est alors supprime de la file).
function Wait-TravailImprime([string]$File, [int]$JobId, [int]$DelaiSec = 6) {
    if ($JobId -le 0) { return '' }
    if (-not (Get-Command Get-PrintJob -ErrorAction SilentlyContinue)) { return '' }
    $fin = (Get-Date).AddSeconds($DelaiSec)
    $statut = ''
    do {
        $j = $null
        try { $j = Get-PrintJob -PrinterName $File -ID $JobId -ErrorAction Stop } catch { return '' }
        if (-not $j) { return '' }
        $statut = [string]$j.JobStatus
        if ($statut -match '(?i)Printed|Complete') { return '' }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $fin)
    try { Remove-PrintJob -PrinterName $File -ID $JobId -ErrorAction Stop } catch {}
    if (-not $statut) { $statut = 'en attente' }
    return (ConvertTo-Ascii $statut)
}

function Invoke-EssaiFile([string]$NomFile, [int]$Numero) {
    $t = [byte[]](Get-TicketEssai $Numero ("file Windows " + $NomFile))
    if (-not (Send-File $NomFile $t 2)) { return $Script:DerniereErreur }
    $bloque = Wait-TravailImprime $NomFile ([RapideRawPrinter]::LastJobId) 6
    if ($bloque) {
        return ("le ticket reste bloque dans la file Windows (etat : $bloque) - imprimante hors ligne ou file reliee au mauvais port")
    }
    return ''
}

# Renvoie un objet : Statut 'confirme' | 'envoye' | 'echec', Cible, Raison,
# FileCreee (file creee pour l'essai, a supprimer si rien ne sort).
function Invoke-Essai($Cand, [int]$Numero, [bool]$EstAdmin) {
    $res = [pscustomobject]@{ Statut = 'echec'; Cible = $Cand.Cible; Raison = ''; FileCreee = '' }
    try {
        if ($Cand.Type -eq 'file') {
            $e = Invoke-EssaiFile $Cand.Cible $Numero
            if ($e) { $res.Raison = $e; return $res }
            $res.Statut = 'envoye'
            return $res
        }
        if ($Cand.Type -eq 'usbport') {
            if (-not $EstAdmin) { $res.Raison = 'droits administrateur necessaires pour creer la file (relancez et acceptez la demande de Windows)'; return $res }
            $avant = @(Get-FilesImpression | ForEach-Object { $_.Name }) -contains $Script:NomFileCreee
            $nom = New-FileThermique $Cand.Port
            if (-not $avant) { $res.FileCreee = $nom }
            $res.Cible = $nom
            $e = Invoke-EssaiFile $nom $Numero
            if ($e) { $res.Raison = $e; return $res }
            $res.Statut = 'envoye'
            return $res
        }
        if ($Cand.Type -eq 'com') {
            $nom = $Cand.Port
            $baud = $Cand.Baud
            $confirme = $Cand.Confirme
            if ($baud -eq 0) {
                # Le port etait occupe pendant la recherche : on attend 8 s qu'il
                # se libere, puis on cherche sa vitesse.
                $limite = (Get-Date).AddSeconds(8)
                $p = $null
                do {
                    $p = Find-BaudCom $nom
                    if ($p.Etat -ne 'occupe') { break }
                    Start-Sleep -Milliseconds 300
                } while ((Get-Date) -lt $limite)
                if ($p.Etat -eq 'occupe') {
                    $Script:PortsOccupes[$nom] = $true
                    $res.Raison = "$nom toujours garde ouvert par un autre programme (logiciel de caisse ?)"
                    return $res
                }
                if ($p.Etat -eq 'repond') { $baud = $p.Baud; $confirme = $true }
                elseif ($p.Etat -eq 'muet') { $baud = 9600 }
                else { $res.Raison = "$nom : " + $p.Raison; return $res }
            }
            $cible = "$nom@$baud"
            $res.Cible = $cible
            $t = [byte[]](Get-TicketEssai $Numero ("$nom a $baud bauds"))
            if (-not (Send-Octets $cible $t 8)) { $res.Raison = $Script:DerniereErreur; return $res }
            if ($confirme) { $res.Statut = 'confirme' } else { $res.Statut = 'envoye' }
            return $res
        }
        if ($Cand.Type -eq 'ip') {
            $t = [byte[]](Get-TicketEssai $Numero ("reseau " + $Cand.Cible.Substring(3)))
            if (-not (Send-Octets $Cand.Cible $t 0)) { $res.Raison = $Script:DerniereErreur; return $res }
            $res.Statut = 'envoye'
            return $res
        }
        $res.Raison = 'type inconnu'
    } catch {
        $res.Raison = Get-Raison $_
    }
    return $res
}

function Read-OuiNon([string]$Question) {
    $r = Read-Host $Question
    if ($null -eq $r) { return $true }
    $r = $r.Trim()
    return ($r -eq '' -or $r -match '^[oOyY]')
}

# Question "un ticket est-il sorti ?" : la reponse par defaut est NON.
# Avant, Entree valait Oui : un port COM vide (rien de branche) etait
# enregistre comme "l'imprimante" et la caisse ne recevait jamais rien.
function Read-OuiNonStrict([string]$Question) {
    $r = Read-Host $Question
    if ($null -eq $r) { return $false }
    return ($r.Trim() -match '^[oOyY]')
}

function Remove-FileCreee([string]$Nom) {
    if (-not $Nom) { return }
    try { Remove-Printer -Name $Nom -ErrorAction Stop; Write-Journal "File '$Nom' supprimee (rien n'est sorti)" } catch {}
}

# Essaie les candidats dans l'ordre. Renvoie le gagnant ou $null.
# $Script:Essais garde la liste de tout ce qui a ete essaye.
function Invoke-Essais($d, [bool]$EstAdmin) {
    $Script:Essais = New-Object System.Collections.ArrayList
    $Script:NonEssayes = 0
    $liste = @($d.Candidats | Where-Object { $_.Score -gt 0 } |
        Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Ordre'; Ascending = $true })
    if ($liste.Count -gt $Script:MaxEssais) { $Script:NonEssayes = $liste.Count - $Script:MaxEssais }
    $n = 0
    foreach ($c in $liste) {
        if ($n -ge $Script:MaxEssais) { break }
        $n++
        Say ""
        Say ("  Essai {0} : {1}" -f $n, $c.Libelle) 'Cyan'
        $r = Invoke-Essai $c $n $EstAdmin
        $trace = [pscustomobject]@{ Numero = $n; Libelle = $c.Libelle; Resultat = '' }
        [void]$Script:Essais.Add($trace)
        if ($r.Statut -eq 'echec') {
            $trace.Resultat = 'echec : ' + $r.Raison
            Say ("     -> impossible : " + $r.Raison) 'Red'
            Write-Journal ("Essai {0} ({1}) : echec - {2}" -f $n, $c.Libelle, $r.Raison)
            Remove-FileCreee $r.FileCreee
            continue
        }
        if ($r.Statut -eq 'confirme') {
            $trace.Resultat = 'OK (l''imprimante a repondu)'
            Say "     -> l'imprimante a repondu : c'est elle." 'Green'
            Write-Journal ("Essai {0} ({1}) : confirme par l'imprimante" -f $n, $c.Libelle)
            return $r
        }
        Start-Sleep -Milliseconds 1500
        $oui = Read-OuiNonStrict ("  Un ticket 'TEST {0}' est-il VRAIMENT sorti ? Tapez O pour oui [o/N]" -f $n)
        if ($oui) {
            $trace.Resultat = 'OK (ticket sorti)'
            Write-Journal ("Essai {0} ({1}) : ticket sorti" -f $n, $c.Libelle)
            return $r
        }
        $trace.Resultat = 'envoye, mais aucun ticket'
        Write-Journal ("Essai {0} ({1}) : envoye, aucun ticket" -f $n, $c.Libelle)
        Remove-FileCreee $r.FileCreee
    }
    return $null
}

# ---------------------------------------------------------------------
# Mode partage : la caisse imprime via la passerelle
# ---------------------------------------------------------------------
function Test-ImprimantePartage {
    try { return [bool](Get-Printer -Name $Script:NomPartage -ErrorAction Stop) } catch { return $false }
}

# Cree le port TCP 127.0.0.1:9100 (RAW, sans SNMP) et l'imprimante Windows
# "RAPIDE Partage" avec le pilote Generic / Text Only. Droits administrateur.
function New-ImprimantePartage {
    if (Test-ImprimantePartage) { return $true }
    try {
        $existe = $false
        try { $existe = [bool](Get-PrinterPort -Name $Script:PortPartage -ErrorAction Stop) } catch {}
        if (-not $existe) {
            Add-PrinterPort -Name $Script:PortPartage -PrinterHostAddress '127.0.0.1' -PortNumber $Port -ErrorAction Stop
        }
        # SNMP coupe : sans agent SNMP sur 127.0.0.1, Windows croirait l'imprimante "hors ligne".
        try {
            $cle = 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Monitors\Standard TCP/IP Port\Ports\' + $Script:PortPartage
            if (Test-Path $cle) { Set-ItemProperty -Path $cle -Name 'SNMP Enabled' -Value 0 -Type DWord -ErrorAction Stop }
        } catch { Write-Journal ("Partage : SNMP non modifie - " + (Get-Raison $_)) }
        if (-not (Install-PiloteTexte)) {
            # Sans pilote texte : la caisse peut quand meme imprimer via la passerelle si
            # elle accepte une imprimante reseau (127.0.0.1, port 9100) - voir le message.
            throw "pilote Windows 'Generic / Text Only' absent de ce PC : dans le logiciel de caisse, choisissez une imprimante RESEAU / TCP-IP, adresse 127.0.0.1, port 9100"
        }
        Add-Printer -Name $Script:NomPartage -DriverName 'Generic / Text Only' -PortName $Script:PortPartage -ErrorAction Stop
        try { Set-Printer -Name $Script:NomPartage -Comment 'Passerelle RAPIDE HACCP : transmet les tickets a l''imprimante de la caisse' -ErrorAction SilentlyContinue } catch {}
        try { Restart-Service -Name Spooler -Force -ErrorAction Stop; Start-Sleep -Seconds 2 } catch { Write-Journal ("Partage : spouleur non redemarre - " + (Get-Raison $_)) }
        Write-Journal ("Partage : imprimante '" + $Script:NomPartage + "' creee sur " + $Script:PortPartage)
        return $true
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Partage : echec - " + $Script:DerniereErreur)
        return $false
    }
}

# En mode partage la passerelle DOIT tourner : raccourci de demarrage automatique.
function New-RaccourciDemarrage {
    try {
        $dossier = [Environment]::GetFolderPath('Startup')
        $lnk = Join-Path $dossier 'RAPIDE HACCP - Imprimante.lnk'
        $ws = New-Object -ComObject WScript.Shell
        $s = $ws.CreateShortcut($lnk)
        $s.TargetPath = 'powershell.exe'
        $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + $PSCommandPath + '" -Auto'
        $s.WorkingDirectory = Split-Path $PSCommandPath -Parent
        $s.Description = 'Passerelle d''impression RAPIDE HACCP'
        $s.Save()
        Write-Journal ("Demarrage automatique : " + $lnk)
        return $true
    } catch {
        Write-Journal ("Demarrage automatique : echec - " + (Get-Raison $_))
        return $false
    }
}

function Show-ModeEmploiPartage([string[]]$PortsOccupes) {
    Say ""
    Say "  =====================================================" 'Cyan'
    Say "   Mode partage : la caisse imprime via la passerelle" 'Cyan'
    Say "  =====================================================" 'Cyan'
    Say ("  L'imprimante Windows '" + $Script:NomPartage + "' existe maintenant sur ce PC.") 'White'
    Say "  Dans le LOGICIEL DE CAISSE (reglages > imprimante tickets), choisissez :" 'White'
    Say ("   - l'imprimante Windows '" + $Script:NomPartage + "'") 'Green'
    Say "   - ou, s'il propose 'imprimante reseau / TCP-IP' : adresse 127.0.0.1, port 9100" 'Green'
    if ($PortsOccupes -and $PortsOccupes.Count -gt 0) {
        Say ("   (a la place du port " + ($PortsOccupes -join ', ') + " qu'il utilisait)") 'Gray'
    }
    Say "  Puis redemarrez le logiciel de caisse : il ne garde plus le port pour lui." 'White'
    Say "  La passerelle recevra ses tickets et les enverra a l'imprimante, avec les etiquettes." 'White'
    Say "  Elle demarre avec Windows : laissez-la tourner (fenetre reduite)." 'Yellow'
}

# Attend qu'un port COM se libere (la caisse a ete reconfiguree et redemarree).
function Wait-PortLibre([string]$Nom, [int]$MaxSec = 600) {
    $fin = (Get-Date).AddSeconds($MaxSec)
    $i = 0
    while ((Get-Date) -lt $fin) {
        $sp = $null
        try {
            $sp = New-PortSerie $Nom 9600
            $sp.Open(); $sp.Close()
            return $true
        } catch {
            if (-not (Test-AccesRefuse $_)) { return $true }   # autre erreur : ce n'est plus "occupe"
        } finally { try { if ($sp) { $sp.Dispose() } } catch {} }
        if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true); if ($k.Key -eq 'Escape') { return $false } }
        $i++
        if ($i % 6 -eq 0) { Say ("     ... " + $Nom + " toujours occupe (Echap pour arreter d'attendre)") 'DarkGray' }
        Start-Sleep -Seconds 5
    }
    return $false
}

# Propose le mode partage quand un port est garde par la caisse (ou que rien
# n'a marche). Rend $true si une nouvelle recherche doit etre lancee.
function Invoke-ProposerPartage($d, [bool]$EstAdmin) {
    $occupes = @($Script:PortsOccupes.Keys)
    Say ""
    Say "  -----------------------------------------------------" 'Cyan'
    Say "   Solution sans changer de materiel : le mode partage" 'Cyan'
    Say "  -----------------------------------------------------" 'Cyan'
    Say "  On cree une imprimante Windows 'RAPIDE Partage' qui pointe vers cette passerelle." 'White'
    Say "  Le logiciel de caisse imprime dessus ; la passerelle transmet tout a la vraie" 'White'
    Say "  imprimante, tickets de caisse ET etiquettes, l'un apres l'autre. Plus de port bloque." 'White'
    if (-not $EstAdmin) {
        Say "  (il faut l'autorisation de Windows : relancez ce programme et repondez Oui)" 'Yellow'
        return $false
    }
    Say "  ATTENTION - dernier recours : il faudra changer un reglage du logiciel de caisse." 'Yellow'
    Say "  Certaines caisses se bloquent ou n'ouvrent plus le tiroir avec cette imprimante." 'Yellow'
    Say "  Si la caisse n'imprime plus comme avant : remettez son ANCIEN reglage d'imprimante." 'Yellow'
    Say "  Plus sur : brancher la prise RESEAU de l'imprimante sur la box, puis relancer." 'Green'
    if (-not (Read-OuiNonStrict "  Creer l'imprimante 'RAPIDE Partage' quand meme ? Tapez O pour oui [o/N]")) { return $false }
    if (-not (New-ImprimantePartage)) {
        Say ("  Impossible de creer l'imprimante : " + $Script:DerniereErreur) 'Red'
        return $false
    }
    Say ("  Imprimante '" + $Script:NomPartage + "' creee.") 'Green'
    if (New-RaccourciDemarrage) { Say "  La passerelle demarrera avec Windows (dossier Demarrage)." 'Green' }
    Show-ModeEmploiPartage $occupes
    Say ""
    if ($occupes.Count -gt 0) {
        $p = $occupes[0]
        Say ("  Quand c'est fait, j'attends que " + $p + " se libere (10 min max, Echap pour passer)...") 'Yellow'
        if (Wait-PortLibre $p 600) {
            Say ("  " + $p + " est libre : nouvelle recherche.") 'Green'
            Write-Journal ("Partage : " + $p + " libere, nouvelle recherche")
            $Script:PortsOccupes = @{}
            return $true
        }
        Say ("  " + $p + " est toujours occupe. Reconfigurez la caisse, puis relancez ce programme.") 'Yellow'
        return $false
    }
    Read-Host "  Reconfigurez la caisse, puis appuyez sur Entree pour chercher a nouveau" | Out-Null
    return $true
}

# ---------------------------------------------------------------------
# Reglage TOUT AUTOMATIQUE (par defaut depuis le 08/11/2026) : aucune question.
# On ne retient QU'UNE imprimante a tickets reconnue :
#  1. port COM qui repond au signal d'etat ESC/POS (DLE EOT) ;
#  2. file Windows dont le nom ou le pilote est celui d'une imprimante a
#     tickets (HP, Canon, Brother, Epson jet d'encre... sont ecartees) ;
#  3. imprimante USB sans pilote : file 'Generic / Text Only' creee.
# Jamais un port COM muet au hasard, jamais une imprimante reseau de bureau.
# Port COM garde par le logiciel de caisse : 'RAPIDE Partage' est cree tout
# seul ; il ne reste qu'UNE consigne (la choisir dans le logiciel de caisse).
# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
# 09/11/2026 - AL MADINAH : imprimante a tickets branchee en serie (COM1, la
# caisse) ET en Ethernet, mais restee sur son adresse d'USINE (192.168.123.100)
# alors que la boutique est en 192.168.1.x : injoignable. La passerelle donne au
# PC une 2e adresse dans ce reseau (192.168.123.250, jamais utilisee comme
# source pour Internet), verifie que c'est bien une imprimante a tickets
# (signal d'etat ESC/POS) et l'utilise : la caisse garde COM1, rien a changer.
# ---------------------------------------------------------------------
$Script:AdressesUsine = @('192.168.123.100', '192.168.192.168')

# $Reelle = $true (v3.4) : ecarte une AUTRE passerelle RAPIDE (un 2e PC de
# caisse) qui repond aussi au signal d'etat. La passerelle ferme la connexion
# juste apres sa reponse ; une vraie imprimante la garde ouverte. Sans cela,
# deux PC de caisse pourraient se renvoyer les etiquettes l'un a l'autre.
function Test-EscPosIp([string]$Ip, [int]$P = 9100, [bool]$Reelle = $false) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Ip, $P, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $c.EndConnect($ar)
        $s = $c.GetStream()
        $s.ReadTimeout = 1500
        $s.Write([byte[]](0x10, 0x04, 0x01), 0, 3); $s.Flush()
        $b = $s.ReadByte()
        if (-not ($b -ge 0 -and (($b -band 0x93) -eq 0x12))) { return $false }
        if (-not $Reelle) { return $true }
        Start-Sleep -Milliseconds 300
        try {
            $s.ReadTimeout = 800
            $s.Write([byte[]](0x10, 0x04, 0x04), 0, 3); $s.Flush()
            $b2 = $s.ReadByte()
            return ($b2 -ge 0)          # -1 = connexion fermee : c'est une passerelle
        } catch {
            # Delai depasse = connexion toujours ouverte (imprimante qui ne connait
            # pas ce 2e signal) : vraie imprimante. Autre erreur = connexion coupee.
            $ex = $_.Exception
            while ($ex.InnerException) { $ex = $ex.InnerException }
            if ($ex -is [System.Net.Sockets.SocketException]) {
                return ($ex.SocketErrorCode -eq [System.Net.Sockets.SocketError]::TimedOut)
            }
            return $false
        }
    } catch {
        return $false
    } finally {
        try { $c.Close() } catch {}
    }
}

function Test-Port9100([string]$Ip) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Ip, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $c.EndConnect($ar)
        return [bool]$c.Connected
    } catch {
        return $false
    } finally {
        try { $c.Close() } catch {}
    }
}

# v3.4 - Rend 'etat' (signal d'etat ESC/POS recu), 'port' (le port 9100 repond
# mais sans signal d'etat : certaines cartes reseau d'imprimante ne le renvoient
# pas) ou ''. A une adresse d'USINE d'imprimante a tickets, sur un reseau a part,
# un port 9100 ouvert est forcement l'imprimante a tickets.
function Test-AdresseUsine([string]$Ip) {
    for ($i = 0; $i -lt 2; $i++) {
        if (Test-EscPosIp $Ip) { return 'etat' }
        Start-Sleep -Milliseconds 400
    }
    if (Test-Port9100 $Ip) { return 'port' }
    return ''
}

function Find-ImprimanteUsine([bool]$EstAdmin) {
    $locaux = @(Get-ReseauxLocaux | Where-Object { (Get-ScoreIp $_) -gt -50 })
    $bases = @($locaux | ForEach-Object { (($_.Ip -split '\.')[0..2]) -join '.' })
    foreach ($ip in $Script:AdressesUsine) {
        $base = (($ip -split '\.')[0..2]) -join '.'
        if ($bases -contains $base) {
            # deja joignable (reseau de la boutique, ou adresse .250 ajoutee avant)
            $t0 = Test-AdresseUsine $ip
            $parAlias = (@($locaux | ForEach-Object { $_.Ip }) -contains "$base.250")
            if ($t0 -eq 'etat' -or ($t0 -eq 'port' -and $parAlias)) {
                Write-Journal ("Imprimante a tickets a son adresse d'usine $ip (reponse : $t0)")
                return $ip
            }
            Write-Journal ("Adresse d'usine $ip : pas d'imprimante a tickets (reponse : '$t0')")
            continue
        }
        if (-not $EstAdmin) { continue }
        # Carte reseau principale (celle qui a une passerelle et qui est connectee).
        $carte = $null
        try {
            $carte = Get-NetIPConfiguration -ErrorAction Stop |
                Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
        } catch {}
        if (-not $carte) { continue }
        $alias = "$base.250"
        $ajoutee = $false
        try {
            New-NetIPAddress -InterfaceIndex $carte.InterfaceIndex -IPAddress $alias -PrefixLength 24 -SkipAsSource $true -ErrorAction Stop | Out-Null
            $ajoutee = $true
            Start-Sleep -Seconds 3
        } catch {
            Write-Journal ("Adresse d'usine : ajout de $alias impossible - " + (Get-Raison $_))
            continue
        }
        Say ("    - imprimante a l'adresse d'usine $ip ?") 'Gray'
        $t1 = Test-AdresseUsine $ip
        if ($t1) {
            Write-Journal ("Imprimante a tickets trouvee a son adresse d'usine $ip (le PC a recu l'adresse $alias ; reponse : $t1)")
            return $ip
        }
        Write-Journal ("Adresse d'usine $ip : aucune reponse (cable reseau de l'imprimante branche sur la box / le switch ?)")
        if ($ajoutee) {
            try { Remove-NetIPAddress -InterfaceIndex $carte.InterfaceIndex -IPAddress $alias -Confirm:$false -ErrorAction Stop } catch {}
        }
    }
    return $null
}

# ---------------------------------------------------------------------
# v3.4 (10/11/2026) - REGLE : on ne derange JAMAIS le logiciel de caisse.
# Chaque commerce a sa caisse et son imprimante : la seule route qui marche
# partout sans rien changer a la caisse est la prise RESEAU de l'imprimante.
# Elle est donc cherchee EN PREMIER (meme reseau, puis adresse d'usine),
# avant les ports COM. Rend l'adresse IP, ou $null.
# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
# v3.5 (14/11/2026) - L'imprimante est joignable seulement a son adresse d'usine
# (autre reseau que la boutique) : l'iPad / l'iPhone ne peuvent pas l'atteindre
# directement. On lui donne une adresse LIBRE du reseau de la boutique avec la
# commande des imprimantes Xprinter et compatibles (1F 1B 1F 91 00 49 50 + IP).
# Si l'imprimante n'accepte pas la commande, rien ne change : la passerelle
# continue par l'adresse d'usine. Jamais en mode -Auto (question posee).
# ---------------------------------------------------------------------
function Move-ImprimanteVersBoutique([string]$Ip) {
    $pc = @(Get-AdressesPc | Where-Object { $_ -notmatch '\.250$' }) | Select-Object -First 1
    if (-not $pc) { return $null }
    $base = (($pc -split '\.')[0..2]) -join '.'
    if ($Ip -like "$base.*") { return $null }
    $nouvelle = $null
    foreach ($h in 240..201) {
        $c = "$base.$h"
        $repond = $false
        try { $repond = [bool](Test-Connection -ComputerName $c -Count 1 -Quiet -ErrorAction SilentlyContinue) } catch {}
        if (-not $repond -and -not (Test-Port9100 $c)) { $nouvelle = $c; break }
    }
    if (-not $nouvelle) { return $null }
    Say ""
    Say ("  L'imprimante est a son adresse d'usine ($Ip), hors du reseau de la boutique ($base.x).") 'Yellow'
    Say ("  Je peux lui donner l'adresse $nouvelle : l'iPad / l'iPhone imprimeront alors directement,") 'White'
    Say  "  meme si ce PC est eteint. Le logiciel de caisse n'est pas touche." 'White'
    if (-not (Read-OuiNonStrict ("  Donner a l'imprimante l'adresse $nouvelle ? Tapez O pour oui [o/N]"))) { return $null }
    $octets = [byte[]](0x1F, 0x1B, 0x1F, 0x91, 0x00, 0x49, 0x50) + [byte[]]($nouvelle -split '\.' | ForEach-Object { [byte]$_ })
    if (-not (Send-Ip $Ip $Port $octets)) { Write-Journal ("Changement d'adresse : envoi impossible - " + $Script:DerniereErreur); return $null }
    Say "  Commande envoyee : l'imprimante redemarre (bip). Attente (1 minute maxi)..." 'Gray'
    $fin = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $fin) {
        Start-Sleep -Seconds 3
        if ((Test-EscPosIp $nouvelle) -or (Test-Port9100 $nouvelle)) {
            Say ("  Reussi : l'imprimante repond a $nouvelle") 'Green'
            Write-Journal ("Imprimante deplacee de $Ip vers $nouvelle (reseau de la boutique)")
            return $nouvelle
        }
    }
    Say "  L'imprimante n'a pas pris la nouvelle adresse : on continue par l'adresse d'usine." 'Yellow'
    Write-Journal ("Changement d'adresse vers $nouvelle sans effet (imprimante non compatible ?) : on garde $Ip")
    return $null
}

function Find-ThermiqueReseau([bool]$EstAdmin, $Ips = $null, [string]$Preferee = '') {
    if ($null -eq $Ips) { $Ips = @(Find-ImprimantesReseau 700) }
    $bons = @()
    foreach ($ip in @($Ips)) {
        $ok = Test-EscPosIp ([string]$ip) $Port $true
        if (-not $ok) { Start-Sleep -Milliseconds 400; $ok = Test-EscPosIp ([string]$ip) $Port $true }
        if ($ok) { $bons += [string]$ip }
    }
    if ($bons.Count -gt 1) { Write-Journal ("Plusieurs imprimantes a tickets en reseau : " + ($bons -join ', ')) }
    if ($Preferee -and ($bons -contains $Preferee)) { return $Preferee }
    if ($bons.Count -gt 0) { return $bons[0] }
    $u = Find-ImprimanteUsine $EstAdmin
    if ($u) { return $u }
    return $null
}

# La caisse a-t-elle imprime a travers 'RAPIDE Partage' ces 7 derniers jours ?
# (un ticket arrive alors a la passerelle depuis 127.0.0.1)
function Test-PartageUtilise {
    try {
        $limite = (Get-Date).AddDays(-7)
        foreach ($f in @($logFile, ($logFile + '.1'))) {
            if (-not (Test-Path $f)) { continue }
            foreach ($l in @(Get-Content -Path $f -ErrorAction Stop | Where-Object { $_ -match 'imprimee \(.*depuis 127\.0\.0\.1\)' })) {
                if ($l -match '^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})') {
                    $quand = [datetime]::MinValue
                    if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$quand)) {
                        if ($quand -gt $limite) { return $true }
                    }
                }
            }
        }
    } catch { return $true }    # dans le doute : on considere qu'elle sert
    return $false
}

# Route reseau trouvee : 'RAPIDE Partage' ne sert plus a rien. On ne l'enleve
# QUE si la caisse ne s'en sert pas (sinon elle ne pourrait plus imprimer).
function Remove-PartageInutile([bool]$EstAdmin) {
    if (-not (Test-ImprimantePartage)) { return }
    if (Test-PartageUtilise) {
        Say ("     ('" + $Script:NomPartage + "' est conservee : la caisse s'en est servie recemment)") 'Gray'
        Write-Journal "Partage : imprimante conservee (utilisee ces 7 derniers jours)"
        return
    }
    if (-not $EstAdmin) { return }
    try {
        Remove-Printer -Name $Script:NomPartage -ErrorAction Stop
        try { Remove-PrinterPort -Name $Script:PortPartage -ErrorAction Stop } catch {}
        Say ("     ('" + $Script:NomPartage + "' n'est plus utile : enlevee de Windows)") 'Gray'
        Write-Journal "Partage : imprimante inutile enlevee (route reseau trouvee)"
    } catch {
        Write-Journal ("Partage : non enlevee - " + (Get-Raison $_))
    }
}

# La caisse garde le port COM et l'imprimante n'est pas joignable par le
# reseau : on n'y touche pas, on explique la solution qui ne change rien a la caisse.
function Show-ConseilCaisse([string[]]$Ports) {
    Say ""
    Say "  =====================================================" 'Cyan'
    Say ("   Le logiciel de caisse garde l'imprimante (" + ($Ports -join ', ') + ")") 'Cyan'
    Say "  =====================================================" 'Cyan'
    Say "  On ne touche PAS au logiciel de caisse : il continue d'imprimer comme avant." 'Green'
    Say "  Pour imprimer AUSSI les etiquettes sur cette imprimante :" 'White'
    Say "   1. Regardez l'arriere de l'imprimante a tickets. S'il y a une prise RESEAU" 'White'
    Say "      (Ethernet, comme celle de la box), reliez-la a la box ou au switch" 'White'
    Say "      avec un cable reseau. Laissez le cable de la caisse en place." 'White'
    Say "   2. Relancez RAPIDE-Imprimante.bat : l'imprimante est trouvee toute seule." 'White'
    Say "  Pas de prise reseau ? S'il y a une prise USB libre sur l'imprimante, reliez-la" 'Gray'
    Say "  au PC avec un cable USB (en plus du cable de la caisse), puis relancez." 'Gray'
    Say "  Besoin d'aide : Diagnostic-Imprimante.bat (meme dossier) envoie un rapport au support." 'DarkGray'
}

# =====================================================================
# v3.6 (20/11/2026) - PORT VIRTUEL (com0com) : imprimante a tickets SANS prise
# reseau, sur un port COM garde en permanence par le logiciel de caisse
# (Nora Paris COM6, AL MADINAH COM1). Le vrai port est renomme (COM6 -> COM20)
# et un port virtuel "COM6" prend sa place : la caisse garde EXACTEMENT son
# reglage. La passerelle relie le COM6 virtuel au vrai port (octets intacts :
# tiroir, coupe) et glisse les etiquettes entre deux tickets de caisse.
# Propose seulement sur demande (O), caisse fermee ; tout est remis comme avant
# si un essai echoue ; Retirer-Port-Virtuel.bat annule a la main.
# =====================================================================
$Script:NomTache       = 'RAPIDE HACCP - Imprimante (port virtuel)'
$Script:DossierMachine = Join-Path $env:ProgramData 'RapideHACCP'
$Script:DossierCom0com = Join-Path $Script:DossierMachine 'com0com'
$Script:DossierProg    = Join-Path $Script:DossierMachine 'passerelle'
$Script:FichierPont    = Join-Path $Script:DossierMachine 'port-virtuel.txt'
$Script:CleComDb       = 'HKLM:\SYSTEM\CurrentControlSet\Control\COM Name Arbiter'
$Script:UrlsCom0com = @(
    'https://sourceforge.net/projects/com0com/files/com0com/2.2.2.0/com0com-2.2.2.0-x64-fre-signed.zip/download',
    'https://sourceforge.net/projects/com0com/files/com0com/3.0.0.0/com0com-3.0.0.0-i386-and-x64-signed.zip/download'
)
$Script:Pont = $null
$Script:CiblePont = ''
$Script:PontRouvrir = (Get-Date)
$Script:PontVerifie = $false
$Script:PontDernierMessage = ''

function Read-EtatPont {
    try {
        if (Test-Path $Script:FichierPont) { return (Get-Content -Path $Script:FichierPont -Raw -ErrorAction Stop | ConvertFrom-Json) }
    } catch {}
    return $null
}

function Save-EtatPont($e) {
    if (-not (Test-Path $Script:DossierMachine)) { New-Item -ItemType Directory -Path $Script:DossierMachine -Force | Out-Null }
    Set-Content -Path $Script:FichierPont -Value ($e | ConvertTo-Json -Compress) -Encoding UTF8
}

function Get-NomsPortsSysteme {
    $r = @()
    try { $r += @([System.IO.Ports.SerialPort]::GetPortNames() | ForEach-Object { ([string]$_).Trim([char]0).Trim() }) } catch {}
    return @($r | Where-Object { $_ } | Sort-Object -Unique)
}

function Get-ComDb {
    try { return ,([byte[]]((Get-ItemProperty -Path $Script:CleComDb -Name ComDB -ErrorAction Stop).ComDB)) } catch {}
    return ,(New-Object byte[] 32)
}

function Set-BitComDb([int]$Num, [bool]$Pris) {
    if ($Num -lt 1 -or $Num -gt 256) { return }
    $db = Get-ComDb
    $i = [int][math]::Floor(($Num - 1) / 8)
    if ($db.Length -le $i) { $n = New-Object byte[] 32; [Array]::Copy($db, $n, $db.Length); $db = $n }
    $bit = 1 -shl (($Num - 1) % 8)
    if ($Pris) { $db[$i] = [byte]($db[$i] -bor $bit) } else { $db[$i] = [byte]($db[$i] -band (255 - $bit)) }
    Set-ItemProperty -Path $Script:CleComDb -Name ComDB -Value $db -Type Binary -ErrorAction Stop
}

function Get-ComLibre([int]$Min, [int[]]$Exclus = @()) {
    $pris = @{}
    foreach ($n in @(Get-NomsPortsSysteme)) { if ($n -match '^COM(\d+)$') { $pris[[int]$Matches[1]] = $true } }
    $db = Get-ComDb
    for ($k = $Min; $k -le 250; $k++) {
        if ($pris.ContainsKey($k) -or ($Exclus -contains $k)) { continue }
        $i = [int][math]::Floor(($k - 1) / 8)
        if ($i -lt $db.Length -and (($db[$i] -band (1 -shl (($k - 1) % 8))) -ne 0)) { continue }
        return $k
    }
    return 0
}

# Le port existe (libre, ou garde par un programme).
function Test-PortExiste([string]$Nom) {
    $sp = $null
    try {
        $sp = New-PortSerie $Nom 9600
        $sp.Open()
        return $true
    } catch {
        return (Test-AccesRefuse $_)
    } finally {
        try { if ($sp) { $sp.Close(); $sp.Dispose() } } catch {}
    }
}

function Get-IdPeripheriqueCom([string]$Nom) {
    $d = $null
    try {
        $d = Get-CimInstance Win32_PnPEntity -ErrorAction Stop |
            Where-Object { $_.Name -match ('\(' + [regex]::Escape($Nom) + '\)') -and $_.Name -notmatch '(?i)com0com' } |
            Select-Object -First 1
    } catch {}
    if ($d) { return [string]$d.PNPDeviceID }
    return ''
}

# Renomme le VRAI port (COM6 -> COM20, ou l'inverse pour annuler).
function Rename-PortReel([string]$Id, [string]$Ancien, [string]$Nouveau) {
    $cle = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $Id + '\Device Parameters'
    $actuel = [string](Get-ItemProperty -Path $cle -Name PortName -ErrorAction Stop).PortName
    if ($actuel -eq $Nouveau) { return }
    if ($actuel -ne $Ancien) { throw ("le port s'appelle " + $actuel + " et non " + $Ancien) }
    Set-ItemProperty -Path $cle -Name PortName -Value $Nouveau -ErrorAction Stop
    try {
        $cleDev = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $Id
        $fn = [string](Get-ItemProperty -Path $cleDev -Name FriendlyName -ErrorAction Stop).FriendlyName
        if ($fn) { Set-ItemProperty -Path $cleDev -Name FriendlyName -Value ($fn -replace ('\(' + [regex]::Escape($Ancien) + '\)'), ('(' + $Nouveau + ')')) -ErrorAction Stop }
    } catch {}
    try {
        Set-BitComDb ([int]($Nouveau -replace '^COM', '')) $true
        Set-BitComDb ([int]($Ancien -replace '^COM', '')) $false
    } catch { Write-Journal ("ComDB non modifiee : " + (Get-Raison $_)) }
    Disable-PnpDevice -InstanceId $Id -Confirm:$false -ErrorAction Stop
    Start-Sleep -Seconds 2
    Enable-PnpDevice -InstanceId $Id -Confirm:$false -ErrorAction Stop
    $fin = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $fin) {
        Start-Sleep -Seconds 1
        $noms = @(Get-NomsPortsSysteme)
        if (($noms -contains $Nouveau) -and -not ($noms -contains $Ancien)) {
            Write-Journal ("Port renomme : " + $Ancien + " -> " + $Nouveau + " (" + $Id + ")")
            return
        }
    }
    throw ("Windows n'a pas renomme " + $Ancien + " en " + $Nouveau)
}

function Invoke-Setupc([string]$Exe, [string[]]$Arguments) {
    $o = Join-Path $env:TEMP ('rapide-setupc-' + [guid]::NewGuid().ToString('N') + '.txt')
    $e = $o + '.err'
    $p = Start-Process -FilePath $Exe -ArgumentList (@('--silent') + $Arguments) -WorkingDirectory (Split-Path $Exe -Parent) -Wait -PassThru -NoNewWindow -RedirectStandardOutput $o -RedirectStandardError $e
    $t = ''
    try { $t = ([string](Get-Content -Path $o -Raw -ErrorAction SilentlyContinue) + ' ' + [string](Get-Content -Path $e -Raw -ErrorAction SilentlyContinue)).Trim() } catch {}
    Remove-Item -Path $o, $e -Force -ErrorAction SilentlyContinue
    $code = 0
    try { $code = [int]$p.ExitCode } catch {}
    Write-Journal ("setupc " + ($Arguments -join ' ') + " -> code " + $code + " : " + ($t -replace '\s+', ' '))
    return [pscustomobject]@{ Code = $code; Texte = $t }
}

function Get-PairesCom0com([string]$Exe) {
    $r = @()
    $l = Invoke-Setupc $Exe @('list')
    foreach ($ligne in ($l.Texte -split "`r?`n")) {
        if ($ligne -match 'CNC[AB](\d+)\s+(\S+)') {
            $num = [int]$Matches[1]
            $prm = [string]$Matches[2]
            $nom = ''
            if ($prm -match 'RealPortName=([^,\s]+)') { $nom = $Matches[1] }
            elseif ($prm -match 'PortName=([^,\s#]+)') { $nom = $Matches[1] }
            $r += [pscustomobject]@{ Num = $num; Nom = $nom }
        }
    }
    return $r
}

function Find-SetupcLocal {
    $tous = @(Get-ChildItem -Path $Script:DossierCom0com -Recurse -Filter 'setupc.exe' -ErrorAction SilentlyContinue)
    if ($tous.Count -eq 0) { return '' }
    $voulu = '(?i)\\(i386|x86)\\'
    if ([Environment]::Is64BitOperatingSystem) { $voulu = '(?i)\\(x64|amd64)\\' }
    $b = @($tous | Where-Object { $_.FullName -match $voulu })
    if ($b.Count -gt 0) { return $b[0].FullName }
    return $tous[0].FullName
}

# Pilote com0com (gratuit, GPL) : deja la, zip pose a cote du programme ou dans
# Telechargements, sinon telecharge sur sourceforge.net.
function Get-Com0com {
    $exe = Find-SetupcLocal
    if ($exe) { return $exe }
    if (-not (Test-Path $Script:DossierCom0com)) { New-Item -ItemType Directory -Path $Script:DossierCom0com -Force | Out-Null }
    $zip = ''
    foreach ($d in @($PSScriptRoot, (Join-Path $env:USERPROFILE 'Downloads'))) {
        if (-not $d -or -not (Test-Path $d)) { continue }
        $z = @(Get-ChildItem -Path $d -Filter 'com0com*.zip' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        if ($z.Count -gt 0) { $zip = $z[0].FullName; break }
    }
    if (-not $zip) {
        try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12 } catch {}
        $tmp = Join-Path $env:TEMP 'rapide-com0com.zip'
        foreach ($u in $Script:UrlsCom0com) {
            Say "     telechargement du pilote com0com (gratuit, sourceforge.net)..." 'Gray'
            try {
                Invoke-WebRequest -Uri $u -OutFile $tmp -UserAgent 'Wget/1.21.4' -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop
                $fs = [System.IO.File]::OpenRead($tmp)
                $a = $fs.ReadByte(); $b = $fs.ReadByte(); $fs.Close()
                if ($a -eq 0x50 -and $b -eq 0x4B) { $zip = $tmp; break }
                Write-Journal ("com0com : " + $u + " n'a pas renvoye un zip")
            } catch {
                Write-Journal ("com0com : telechargement impossible depuis " + $u + " - " + (Get-Raison $_))
            }
        }
    }
    if (-not $zip) { throw "telechargement du pilote com0com impossible (Internet coupe ?)" }
    Expand-Archive -Path $zip -DestinationPath $Script:DossierCom0com -Force
    $exe = Find-SetupcLocal
    if (-not $exe) { throw "setupc.exe absent du zip com0com" }
    return $exe
}

# Le pilote doit etre signe et intact (sinon Windows le refuserait ou il a ete modifie).
function Test-SignatureCom0com([string]$Exe) {
    $ok = $false
    foreach ($x in @(Get-ChildItem -Path (Join-Path (Split-Path $Exe -Parent) '*') -Include '*.cat', '*.sys' -ErrorAction SilentlyContinue)) {
        $s = Get-AuthenticodeSignature -FilePath $x.FullName
        if ([string]$s.Status -eq 'HashMismatch') { Write-Journal ("com0com : " + $x.Name + " modifie (HashMismatch)"); return $false }
        if ($s.SignerCertificate) {
            $ok = $true
            Write-Journal ("com0com : " + $x.Name + " signe par " + (ConvertTo-Ascii ([string]$s.SignerCertificate.Subject)) + " (" + [string]$s.Status + ")")
        }
    }
    return $ok
}

# Arrete toute autre passerelle (tache, demarrage automatique) : elles
# gardent les ports ouverts.
function Stop-AutresPasserelles {
    try { Stop-ScheduledTask -TaskName $Script:NomTache -ErrorAction Stop } catch {}
    try {
        foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop)) {
            if ($p.ProcessId -ne $PID -and ([string]$p.CommandLine) -match 'RAPIDE-Imprimante\.ps1') {
                try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {}
            }
        }
    } catch {}
    Start-Sleep -Seconds 1
}

# La passerelle doit tourner AVANT la caisse et tout le temps : tache Windows
# au demarrage (compte SYSTEME), relancee toutes les 5 minutes si elle s'arrete.
function Install-TachePont {
    if (-not (Test-Path $Script:DossierProg)) { New-Item -ItemType Directory -Path $Script:DossierProg -Force | Out-Null }
    $src = Split-Path $PSCommandPath -Parent
    if ($src -ne $Script:DossierProg) {
        foreach ($f in @('RAPIDE-Imprimante.ps1', 'RAPIDE-Imprimante.bat', 'Retirer-Port-Virtuel.bat', 'Diagnostic-Imprimante.bat', 'Diagnostic-Imprimante.ps1', 'LISEZ-MOI.txt')) {
            $p = Join-Path $src $f
            if (Test-Path $p) { Copy-Item -Path $p -Destination $Script:DossierProg -Force }
        }
    }
    $ps1 = Join-Path $Script:DossierProg 'RAPIDE-Imprimante.ps1'
    $arg = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $ps1 + '" -Auto -ConfigDir "' + $cfgDir + '"'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $Script:DossierProg
    $t1 = New-ScheduledTaskTrigger -AtStartup
    $t2 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
    $pr = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $Script:NomTache -Action $action -Trigger @($t1, $t2) -Principal $pr -Settings $st -Force -ErrorAction Stop | Out-Null
    Write-Journal ("Tache Windows '" + $Script:NomTache + "' : " + $ps1)
}

function Show-ConseilMateriel {
    Say ""
    Say "  Solution sure (materiel) : une imprimante RESEAU (Wi-Fi ou Ethernet) pour les" 'White'
    Say "  etiquettes, ou une imprimante a tickets avec prise reseau. Environ 50 a 100 EUR." 'White'
    Say "  La caisse garde la sienne ; l'iPhone / l'iPad imprime directement sur la nouvelle." 'White'
    Say "  Conseil : contact@rapidehaccp.fr" 'DarkGray'
}

function Install-PortVirtuel([string[]]$Ports, [bool]$EstAdmin) {
    $e = $null
    try {
        Stop-AutresPasserelles
        Say ""
        Say "  1. FERMEZ completement le logiciel de caisse maintenant." 'Yellow'
        Say ("     J'attends que " + ($Ports -join ', ') + " se libere (15 min maxi, Echap pour annuler)...") 'Yellow'
        if (-not (Wait-PortLibre $Ports[0] 900)) { Say "  Annule : le port est toujours garde. Rien n'a ete change." 'Yellow'; return $null }
        Start-Sleep -Seconds 2
        Say "  2. Recherche de l'imprimante..." 'White'
        $port = ''
        $baud = 0
        foreach ($p in $Ports) {
            $b = Find-BaudCom $p
            if ($b.Etat -eq 'repond') { $port = $p; $baud = [int]$b.Baud; break }
        }
        if (-not $port) {
            $port = $Ports[0]
            $baud = 9600
            $v = Read-Host ("     L'imprimante ne repond pas. Vitesse (bauds) reglee dans la caisse pour " + $port + " [9600]")
            if ($v -and ($v.Trim() -match '^\d+$') -and ($Script:Vitesses -contains [int]$v.Trim())) { $baud = [int]$v.Trim() }
        }
        Say ("     -> imprimante sur " + $port + " a " + $baud + " bauds") 'Green'
        $id = Get-IdPeripheriqueCom $port
        if (-not $id) { throw ("peripherique Windows de " + $port + " introuvable") }
        Say "  3. Pilote du port virtuel (com0com)..." 'White'
        $exe = Get-Com0com
        if (-not (Test-SignatureCom0com $exe)) { throw "pilote com0com non signe ou abime : installation refusee" }
        $nReel = Get-ComLibre 20 @()
        $nNous = Get-ComLibre ($nReel + 1) @($nReel)
        if ($nReel -eq 0 -or $nNous -eq 0) { throw "aucun numero de port COM libre" }
        $e = [pscustomobject]@{ PortCaisse = $port; PortReel = "COM$nReel"; PortNous = "COM$nNous"; Baud = $baud; Id = $id; Etape = 'renommage'; Setupc = $exe; Date = (Get-Date).ToString('s') }
        Save-EtatPont $e
        Say ("  4. Le vrai port " + $port + " devient " + $e.PortReel + "...") 'White'
        Rename-PortReel $id $port $e.PortReel
        $e.Etape = 'renomme'
        Save-EtatPont $e
        Say ("  5. Creation du port virtuel " + $port + " pour la caisse...") 'White'
        $r = Invoke-Setupc $exe @('install', ('PortName=COM#,RealPortName=' + $port), ('PortName=COM#,RealPortName=' + $e.PortNous + ',EmuOverrun=yes'))
        $e.Etape = 'installe'
        Save-EtatPont $e
        $fin = (Get-Date).AddSeconds(40)
        $ok = $false
        while ((Get-Date) -lt $fin) {
            Start-Sleep -Seconds 2
            if ((Test-PortExiste $port) -and (Test-PortExiste $e.PortNous)) { $ok = $true; break }
        }
        if (-not $ok) { throw ("Windows n'a pas cree le port virtuel (pilote bloque ?) " + $r.Texte) }
        $cible = 'pont:' + $port + '>' + $e.PortNous + '|' + $e.PortReel + '@' + $baud
        Save-Config $cible
        Say "  6. Demarrage de la passerelle avec Windows (avant la caisse)..." 'White'
        Install-TachePont
        Start-ScheduledTask -TaskName $Script:NomTache -ErrorAction Stop
        $fin = (Get-Date).AddSeconds(45)
        $ecoute = $false
        while ((Get-Date) -lt $fin) {
            Start-Sleep -Seconds 2
            if (Test-Port9100 '127.0.0.1') { $ecoute = $true; break }
        }
        if (-not $ecoute) { throw "la passerelle ne demarre pas (voir passerelle.log)" }
        Start-Sleep -Seconds 2
        if (-not (Send-AutoTest $cible @(Get-AdressesPc))) { throw ("ticket de test impossible : " + $Script:DerniereErreur) }
        if (-not (Read-OuiNonStrict "  Un ticket 'Passerelle OK' est-il sorti ? Tapez O pour oui [o/N]")) { throw "aucun ticket 'Passerelle OK'" }
        Say ""
        Say "  7. ROUVREZ le logiciel de caisse (sans rien changer a son reglage)," 'Yellow'
        Say "     imprimez un ticket de caisse et ouvrez le tiroir-caisse." 'Yellow'
        if (-not (Read-OuiNonStrict "  Ticket de caisse sorti ET tiroir ouvert ? Tapez O pour oui [o/N]")) { throw "la caisse n'imprime pas par le port virtuel" }
        $e.Etape = 'verifie'
        Save-EtatPont $e
        $Script:PontVerifie = $true
        Write-Journal ("Port virtuel en place : caisse " + $port + " (virtuel) -> passerelle " + $e.PortNous + " -> imprimante " + $e.PortReel + "@" + $baud)
        Say "  Port virtuel en place : la caisse imprime comme avant, les etiquettes aussi." 'Green'
        return $cible
    } catch {
        $raison = Get-Raison $_
        Write-Journal ("Port virtuel : echec - " + $raison)
        Say ("  Port virtuel impossible : " + $raison) 'Red'
        if ($e) {
            Say "  On remet tout comme avant..." 'Yellow'
            if (Remove-PortVirtuel) { Say "  C'est fait : la caisse est comme avant." 'Green' }
        }
        Show-ConseilMateriel
        return $null
    }
}

# Annule tout (aussi utilise quand un essai echoue). Rend $true si tout est remis.
function Remove-PortVirtuel {
    $e = Read-EtatPont
    if (-not $e) { Say "  Aucun port virtuel RAPIDE HACCP sur ce PC." 'Gray'; return $true }
    Stop-AutresPasserelles
    try { Unregister-ScheduledTask -TaskName $Script:NomTache -Confirm:$false -ErrorAction Stop } catch {}
    if ([string]$e.Etape -eq 'installe' -or [string]$e.Etape -eq 'verifie') {
        Say ("  FERMEZ le logiciel de caisse (il utilise " + $e.PortCaisse + "). J'attends...") 'Yellow'
        [void](Wait-PortLibre ([string]$e.PortCaisse) 600)
    }
    $exe = [string]$e.Setupc
    if (-not $exe -or -not (Test-Path $exe)) { $exe = Find-SetupcLocal }
    if ($exe) {
        $faits = @{}
        foreach ($p in @(Get-PairesCom0com $exe)) {
            if (($p.Nom -eq [string]$e.PortCaisse -or $p.Nom -eq [string]$e.PortNous) -and -not $faits.ContainsKey($p.Num)) {
                $faits[$p.Num] = $true
                [void](Invoke-Setupc $exe @('remove', [string]$p.Num))
            }
        }
    }
    try { Set-BitComDb ([int](([string]$e.PortNous) -replace '^COM', '')) $false } catch {}
    $ok = $true
    try {
        $fin = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $fin -and (@(Get-NomsPortsSysteme) -contains [string]$e.PortCaisse) -and (@(Get-NomsPortsSysteme) -contains [string]$e.PortReel)) { Start-Sleep -Seconds 1 }
        Rename-PortReel ([string]$e.Id) ([string]$e.PortReel) ([string]$e.PortCaisse)
        Say ("  " + $e.PortCaisse + " est de nouveau le vrai port de l'imprimante.") 'Green'
    } catch {
        $ok = $false
        Write-Journal ("Port virtuel : retrait incomplet - " + (Get-Raison $_))
        Say ("  ATTENTION : " + (Get-Raison $_)) 'Red'
        Say "  Redemarrez le PC puis lancez Retirer-Port-Virtuel.bat une 2e fois." 'Red'
    }
    if ($ok) {
        Remove-Item -Path $Script:FichierPont -Force -ErrorAction SilentlyContinue
        if ((Read-Config) -like 'pont:*') { Save-Config (([string]$e.PortCaisse) + '@' + [string]$e.Baud) }
        Write-Journal "Port virtuel retire : tout est comme avant"
    }
    return $ok
}

function Invoke-ProposerPortVirtuel([bool]$EstAdmin) {
    $occ = @($Script:PortsOccupes.Keys | Sort-Object)
    if ($occ.Count -eq 0) { return $null }
    Say ""
    Say "  -----------------------------------------------------" 'Cyan'
    Say "   Solution sans materiel : le PORT VIRTUEL" 'Cyan'
    Say "  -----------------------------------------------------" 'Cyan'
    Say ("  Le logiciel de caisse garde son reglage (" + ($occ -join ', ') + ") : on n'y touche pas.") 'White'
    Say "  Un pilote gratuit (com0com) place la passerelle ENTRE la caisse et l'imprimante :" 'White'
    Say "  tickets de caisse intacts (tiroir, coupe), etiquettes glissees entre deux tickets." 'White'
    Say "  Environ 5 minutes, logiciel de caisse FERME. Si un essai echoue, tout est remis" 'White'
    Say "  comme avant automatiquement (et Retirer-Port-Virtuel.bat l'enleve a tout moment)." 'White'
    if (-not $EstAdmin) { Say "  (il faut l'autorisation de Windows : relancez et repondez Oui)" 'Yellow'; return $null }
    if (-not (Read-OuiNonStrict "  Installer le port virtuel maintenant ? Tapez O pour oui [o/N]")) { Show-ConseilMateriel; return $null }
    $c = Install-PortVirtuel $occ $EstAdmin
    if ($c) { return [pscustomobject]@{ Statut = 'confirme'; Cible = $c; Raison = ''; FileCreee = '' } }
    return $null
}

# --- fonctionnement : la passerelle relie la caisse et l'imprimante ---
function ConvertFrom-CiblePont([string]$c) {
    if ($c -match '^pont:(COM\d+)>(COM\d+)\|(COM\d+)@(\d+)$') {
        return [pscustomobject]@{ Caisse = $Matches[1]; Nous = $Matches[2]; Reel = $Matches[3]; Baud = [int]$Matches[4] }
    }
    return $null
}

function Close-Pont {
    if ($Script:Pont) {
        try { $Script:Pont.Caisse.Close() } catch {}
        try { $Script:Pont.Reel.Close() } catch {}
        try { $Script:Pont.Caisse.Dispose() } catch {}
        try { $Script:Pont.Reel.Dispose() } catch {}
    }
    $Script:Pont = $null
}

function Open-Pont {
    if ($Script:Pont) { return $true }
    if ((Get-Date) -lt $Script:PontRouvrir) { return $false }
    $Script:PontRouvrir = (Get-Date).AddSeconds(5)
    $c = ConvertFrom-CiblePont $Script:CiblePont
    if (-not $c) { return $false }
    $a = $null
    $b = $null
    try {
        $a = New-PortSerie $c.Nous 115200
        $a.ReadBufferSize = 1048576
        $a.ReadTimeout = 200
        $a.WriteTimeout = 2000
        $a.Open()
        $b = New-PortSerie $c.Reel $c.Baud
        $b.ReadTimeout = 200
        $b.WriteTimeout = 120000
        $b.Open()
        $Script:Pont = [pscustomobject]@{ Caisse = $a; Reel = $b; Derniere = (Get-Date).AddMinutes(-1) }
        $Script:PontDernierMessage = ''
        Write-Journal ("Port virtuel ouvert : caisse " + $c.Caisse + " -> " + $c.Nous + ", imprimante " + $c.Reel + " a " + $c.Baud + " bauds")
        return $true
    } catch {
        $Script:DerniereErreur = 'port virtuel : ' + (Get-Raison $_)
        if ($Script:DerniereErreur -ne $Script:PontDernierMessage) { Write-Journal $Script:DerniereErreur; $Script:PontDernierMessage = $Script:DerniereErreur }
        try { if ($a) { $a.Dispose() } } catch {}
        try { if ($b) { $b.Dispose() } } catch {}
        return $false
    }
}

# Relaie la caisse -> imprimante (tickets) et imprimante -> caisse (etat).
function Invoke-PompePont {
    if (-not $Script:Pont) { if (-not (Open-Pont)) { return } }
    $P = $Script:Pont
    try {
        $n = $P.Caisse.BytesToRead
        if ($n -gt 0) {
            $t = New-Object byte[] $n
            $lu = $P.Caisse.Read($t, 0, $n)
            if ($lu -gt 0) { $P.Reel.Write($t, 0, $lu); $P.Derniere = Get-Date }
        }
        $m = $P.Reel.BytesToRead
        if ($m -gt 0) {
            $t = New-Object byte[] $m
            $lu = $P.Reel.Read($t, 0, $m)
            if ($lu -gt 0) { $P.Caisse.Write($t, 0, $lu) }
        }
    } catch {
        Write-Journal ("Port virtuel : " + (Get-Raison $_) + " (reouverture dans 5 s)")
        Close-Pont
        $Script:PontRouvrir = (Get-Date).AddSeconds(5)
    }
}

# Etiquette : attend que la caisse ait fini son ticket (0,8 s de silence),
# puis l'envoie d'un bloc (jamais melangee a un ticket de caisse).
function Send-Pont([byte[]]$Octets) {
    if (-not $Script:Pont) { $Script:PontRouvrir = (Get-Date); [void](Open-Pont) }
    if (-not $Script:Pont) { if (-not $Script:DerniereErreur) { $Script:DerniereErreur = 'port virtuel ferme' }; return $false }
    $fin = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $fin) {
        Invoke-PompePont
        if (-not $Script:Pont) { $Script:DerniereErreur = 'port virtuel ferme'; return $false }
        if (((Get-Date) - $Script:Pont.Derniere).TotalMilliseconds -ge 800) { break }
        Start-Sleep -Milliseconds 10
    }
    try {
        $i = 0
        while ($i -lt $Octets.Length) {
            $n = [Math]::Min(4096, $Octets.Length - $i)
            $Script:Pont.Reel.Write($Octets, $i, $n)
            $i += $n
        }
        return $true
    } catch {
        $Script:DerniereErreur = 'port virtuel : ' + (Get-Raison $_)
        Write-Journal $Script:DerniereErreur
        Close-Pont
        return $false
    }
}

function Select-ThermiqueAuto($d, [bool]$EstAdmin) {
    $com = @($d.Candidats | Where-Object { $_.Type -eq 'com' -and $_.Confirme } | Sort-Object -Property Score -Descending)
    if ($com.Count -gt 0) {
        Say ("  -> imprimante a tickets : " + $com[0].Libelle) 'Green'
        Write-Journal ("Tout auto : " + $com[0].Libelle)
        return [pscustomobject]@{ Statut = 'confirme'; Cible = $com[0].Cible; Raison = ''; FileCreee = '' }
    }
    foreach ($f in @($d.Candidats | Where-Object { $_.Type -eq 'file' -and $_.Score -ge 55 } | Sort-Object -Property Score -Descending)) {
        $e = Invoke-EssaiFile $f.Cible 1
        if (-not $e) {
            Say ("  -> imprimante a tickets : " + $f.Libelle) 'Green'
            Write-Journal ("Tout auto : " + $f.Libelle)
            return [pscustomobject]@{ Statut = 'envoye'; Cible = $f.Cible; Raison = ''; FileCreee = '' }
        }
        Write-Journal ("Tout auto : " + $f.Libelle + " ecartee - " + $e)
    }
    if ($EstAdmin) {
        foreach ($u in @($d.Candidats | Where-Object { $_.Type -eq 'usbport' })) {
            $r = Invoke-Essai $u 1 $EstAdmin
            if ($r.Statut -ne 'echec') {
                Say ("  -> imprimante USB installee : " + $r.Cible) 'Green'
                Write-Journal ("Tout auto : file creee " + $r.Cible)
                return $r
            }
            Remove-FileCreee $r.FileCreee
        }
    }
    return $null
}

function Invoke-ToutAuto($d, [bool]$EstAdmin) {
    Say ""
    Say "  Reglage automatique : recherche de l'imprimante a tickets..." 'White'
    # v3.4 - 1. La prise reseau de l'imprimante d'abord : la caisse garde son
    #           port (COM, USB...) et n'est jamais derangee.
    $n = Find-ThermiqueReseau $EstAdmin $d.Reseau
    if ($n -and ($Script:AdressesUsine -contains $n)) {
        $dep = Move-ImprimanteVersBoutique $n      # v3.5
        if ($dep) { $n = $dep }
    }
    if ($n) {
        Say ("  -> imprimante a tickets en reseau : $n") 'Green'
        Say "     Le logiciel de caisse n'est pas touche : laissez-le sur son reglage habituel." 'Green'
        Write-Journal ("Tout auto : imprimante a tickets en reseau $n (la caisse garde son port)")
        Remove-PartageInutile $EstAdmin
        return [pscustomobject]@{ Statut = 'confirme'; Cible = "ip:$n"; Raison = ''; FileCreee = '' }
    }
    # 2. Port COM libre qui repond, file Windows a tickets, USB sans pilote.
    $r = Select-ThermiqueAuto $d $EstAdmin
    if ($r) { return $r }
    # 3. La caisse garde le port COM : on ne cree PLUS 'RAPIDE Partage' tout seul
    #    (10/11/2026 : une caisse reglee dessus s'est bloquee). On explique.
    $occupes = @($Script:PortsOccupes.Keys)
    if ($occupes.Count -eq 0) { return $null }
    $Script:CaisseGardePort = $true
    Write-Journal ("Tout auto : " + ($occupes -join ', ') + " garde par la caisse, pas de route reseau : caisse laissee telle quelle")
    Show-ConseilCaisse $occupes
    return $null
}

function Show-Bilan($d, [bool]$EstAdmin) {
    Say ""
    Say "  =====================================================" 'DarkYellow'
    Say "   Aucune imprimante n'a fonctionne. Resume :" 'Yellow'
    Say "  =====================================================" 'DarkYellow'
    if ($Script:Essais -and $Script:Essais.Count -gt 0) {
        foreach ($e in $Script:Essais) { Say ("   TEST {0} - {1}" -f $e.Numero, $e.Libelle) 'White'; Say ("            {0}" -f $e.Resultat) 'Gray' }
    } else {
        Say "   Rien a essayer : Windows ne voit aucune imprimante utilisable." 'White'
    }
    if ($Script:NonEssayes -gt 0) { Say ("   ({0} autre(s) possibilite(s) non essayee(s))" -f $Script:NonEssayes) 'DarkGray' }
    Say ""
    Say "  Cause probable et solution :" 'Yellow'
    $rien = $true
    foreach ($p in @($Script:PortsOccupes.Keys)) {
        $rien = $false
        Say ("  * Le port {0} est garde ouvert par un autre programme, tres probablement" -f $p) 'White'
        Say  "    le logiciel de caisse. Tant qu'il le garde, personne d'autre ne peut l'utiliser." 'White'
        Say  "    -> Le mieux : reliez la prise RESEAU (Ethernet) de l'imprimante a la box," 'Green'
        Say  "       puis relancez. Rien a changer dans la caisse." 'Green'
        Say  "    -> Sinon : installez le pilote Windows du fabricant, reglez la caisse sur cette" 'Green'
        Say ("       imprimante Windows (et non plus sur {0}), puis relancez ce programme." -f $p) 'Green'
    }
    if ($d.SansPilote.Count -gt 0) {
        $rien = $false
        Say "  * Un appareil USB n'a pas de pilote (liste en jaune plus haut)." 'White'
        Say "    -> Installez le pilote du fabricant (CD fourni ou site : Xprinter, Munbyn, Rongta," 'Green'
        Say "       HPRT, Epson, Star...), puis relancez ce programme." 'Green'
    }
    if ($d.UsbLibres.Count -gt 0 -and -not $EstAdmin) {
        $rien = $false
        Say "  * Une imprimante USB sans pilote a ete vue, mais il faut l'autorisation de Windows" 'White'
        Say "    pour l'installer. -> Relancez et repondez Oui a la demande de Windows." 'Green'
    }
    if ($rien) {
        Say "  * Le logiciel de caisse parle peut-etre a l'imprimante avec son propre pilote USB." 'White'
        Say "    -> Installez le pilote Windows du fabricant de l'imprimante (CD ou site du" 'Green'
        Say "       fabricant), reglez la caisse sur cette imprimante Windows, puis relancez." 'Green'
    }
    Say "  * Imprimante reseau (cable Ethernet) : allumez-la ; elle est trouvee toute seule si" 'White'
    Say "    elle est sur le meme reseau. Son adresse IP est sur son ticket d'auto-test" 'White'
    Say "    (bouton FEED maintenu en allumant l'imprimante)." 'White'
    Say ""
    Say "  Besoin d'aide ? Double-cliquez Diagnostic-Imprimante.bat et envoyez le fichier" 'DarkGray'
    Say "  du bureau a contact@rapidehaccp.fr" 'DarkGray'
}

# Mode -Auto sans configuration : meilleur candidat sans question.
function Find-CibleSilencieuse([bool]$EstAdmin) {
    $n = Find-ThermiqueReseau $EstAdmin
    if ($n) { return [pscustomobject]@{ Cible = "ip:$n"; Confirme = $true; Libelle = "imprimante a tickets en reseau $n" } }
    $d = Get-Decouverte -EstAdmin $EstAdmin -AvecReseau $false -Afficher $false -SonderCom $true
    $conf = @($d.Candidats | Where-Object { $_.Confirme } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true })
    if ($conf.Count -gt 0) { return [pscustomobject]@{ Cible = $conf[0].Cible; Confirme = $true; Libelle = $conf[0].Libelle } }
    $files = @($d.Candidats | Where-Object { $_.Type -eq 'file' -and $_.Score -ge 55 } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true })
    if ($files.Count -gt 0) { return [pscustomobject]@{ Cible = $files[0].Cible; Confirme = $false; Libelle = $files[0].Libelle } }
    return $null
}

# ---------------------------------------------------------------------
# Affichage de l'adresse IP en grand
# ---------------------------------------------------------------------
$Script:Police = @{
    '0' = @('###', '# #', '# #', '# #', '###'); '1' = @(' # ', '## ', ' # ', ' # ', '###')
    '2' = @('###', '  #', '###', '#  ', '###'); '3' = @('###', '  #', '###', '  #', '###')
    '4' = @('# #', '# #', '###', '  #', '  #'); '5' = @('###', '#  ', '###', '  #', '###')
    '6' = @('###', '#  ', '###', '# #', '###'); '7' = @('###', '  #', '  #', '  #', '  #')
    '8' = @('###', '# #', '###', '# #', '###'); '9' = @('###', '# #', '###', '  #', '###')
    '.' = @(' ', ' ', ' ', ' ', '#')
}

function Write-GrandTexte([string]$Texte, [string]$Couleur = 'Yellow') {
    for ($ligne = 0; $ligne -lt 5; $ligne++) {
        $s = '    '
        foreach ($ch in $Texte.ToCharArray()) {
            $k = [string]$ch
            if ($Script:Police.ContainsKey($k)) { $s += $Script:Police[$k][$ligne] + ' ' }
        }
        Write-Host $s -ForegroundColor $Couleur
    }
}

function Show-Adresses([string[]]$Ips) {
    Say ""
    Say "  Dans l'application RAPIDE HACCP : Reglages > Imprimante thermique" 'White'
    if (-not $Ips -or $Ips.Count -eq 0) {
        Say "   Aucune adresse IP detectee. Ce PC est-il connecte au reseau ?" 'Red'
        return
    }
    Say ("  Adresse a saisir (port {0}) :" -f $Port) 'White'
    Say ""
    Write-GrandTexte $Ips[0] 'Yellow'
    Say ""
    Say ("     {0}   port {1}" -f $Ips[0], $Port) 'Yellow'
    if ($Ips.Count -gt 1) {
        Say ("  Autres adresses de ce PC (si la premiere ne marche pas) : {0}" -f (($Ips[1..($Ips.Count - 1)]) -join ', ')) 'DarkGray'
    }
    Say "  L'iPad ou l'iPhone doit etre sur le meme reseau (Wi-Fi de la boutique)." 'DarkGray'
}

# ---------------------------------------------------------------------
# Ecoute du port 9100
# ---------------------------------------------------------------------
function Start-Ecoute {
    try {
        $l = New-Object System.Net.Sockets.TcpListener -ArgumentList ([System.Net.IPAddress]::Any), $Port
        $l.Start()
        return $l
    } catch {
        Write-Journal ("Impossible d'ouvrir le port $Port : " + (Get-Raison $_))
        return $null
    }
}

# ---------------------------------------------------------------------
# v3.0 (16/10/2026) : serveur web local pour l'application web
# ---------------------------------------------------------------------
# Un navigateur ne sait pas ouvrir une connexion brute sur le port 9100.
# L'application web (PC de caisse, https://app.rapidehaccp.fr) parle donc a
# cette passerelle en HTTP sur 127.0.0.1:9180 - uniquement depuis ce PC
# (adresse de bouclage) et uniquement depuis les sites RAPIDE HACCP :
#   GET  /status            passerelle presente ? imprimante reglee ?
#   POST /print             corps = octets ESC/POS -> imprimante reglee
#   GET  /scan              imprimantes reseau (port 9100) trouvees
#   POST /test?cible=...    ticket "TEST" sur une imprimante trouvee
#   POST /use?cible=...     enregistre cette imprimante
# Chrome / Edge demandent une fois l'autorisation "reseau local" : les
# en-tetes Access-Control-Allow-Private-Network la rendent possible.
$Script:PortWeb = 9180
$Script:OriginesWeb = @('https://app.rapidehaccp.fr', 'https://rapidehaccp.fr', 'http://localhost:5173', 'http://127.0.0.1:5173')
$Script:CorpsMaxWeb = 4MB
$Script:NumeroTestWeb = 0

function Start-EcouteWeb {
    try {
        $l = New-Object System.Net.Sockets.TcpListener -ArgumentList ([System.Net.IPAddress]::Loopback), $Script:PortWeb
        $l.Start()
        return $l
    } catch {
        Write-Journal ("Impossible d'ouvrir le port web $($Script:PortWeb) : " + (Get-Raison $_))
        return $null
    }
}

function ConvertTo-JsonWeb($Objet) {
    return (ConvertTo-Json -InputObject $Objet -Compress -Depth 4)
}

function Send-ReponseWeb($Flux, [int]$Code, [string]$Origine, [string]$Json) {
    $libelles = @{ 200 = 'OK'; 204 = 'No Content'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'; 413 = 'Payload Too Large'; 502 = 'Bad Gateway' }
    $corps = [System.Text.Encoding]::UTF8.GetBytes([string]$Json)
    $h = "HTTP/1.1 $Code " + $libelles[$Code] + "`r`n"
    if ($Origine) {
        $h += "Access-Control-Allow-Origin: $Origine`r`nVary: Origin`r`n"
        $h += "Access-Control-Allow-Methods: GET, POST, OPTIONS`r`nAccess-Control-Allow-Headers: Content-Type`r`n"
        $h += "Access-Control-Allow-Private-Network: true`r`nAccess-Control-Max-Age: 600`r`n"
    }
    $h += "Content-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`nConnection: close`r`n"
    $h += ("Content-Length: {0}`r`n`r`n" -f $corps.Length)
    $tete = [System.Text.Encoding]::ASCII.GetBytes($h)
    $Flux.Write($tete, 0, $tete.Length)
    if ($corps.Length -gt 0) { $Flux.Write($corps, 0, $corps.Length) }
    $Flux.Flush()
}

# Lit une requete HTTP/1.1 simple : ligne de requete, en-tetes, corps
# (Content-Length). Rend $null si la requete est illisible.
function Read-RequeteWeb($Flux) {
    $Flux.ReadTimeout = 5000
    $tampon = New-Object byte[] 16384
    $mem = New-Object System.IO.MemoryStream
    try {
        $finTete = -1
        $debut = 0
        while ($finTete -lt 0) {
            $n = 0
            try { $n = $Flux.Read($tampon, 0, $tampon.Length) } catch { return $null }
            if ($n -le 0) { return $null }
            $mem.Write($tampon, 0, $n)
            if ($mem.Length -gt 65536) { return $null }
            $tout = $mem.ToArray()
            for ($i = [Math]::Max(3, $debut); $i -lt $tout.Length; $i++) {
                if ($tout[$i - 3] -eq 13 -and $tout[$i - 2] -eq 10 -and $tout[$i - 1] -eq 13 -and $tout[$i] -eq 10) { $finTete = $i + 1; break }
            }
            $debut = [Math]::Max(3, $tout.Length - 3)
        }
        $tout = $mem.ToArray()
        $lignes = [System.Text.Encoding]::ASCII.GetString($tout, 0, $finTete) -split "`r`n"
        $premiere = $lignes[0] -split ' '
        if ($premiere.Count -lt 2) { return $null }
        $entetes = @{}
        foreach ($l in $lignes[1..($lignes.Count - 1)]) {
            $k = $l.IndexOf(':')
            if ($k -gt 0) { $entetes[$l.Substring(0, $k).Trim().ToLowerInvariant()] = $l.Substring($k + 1).Trim() }
        }
        $longueur = 0
        if ($entetes.ContainsKey('content-length')) { [void][int]::TryParse($entetes['content-length'], [ref]$longueur) }
        if ($longueur -gt $Script:CorpsMaxWeb) { return [pscustomobject]@{ Methode = $premiere[0]; Chemin = $premiere[1]; Entetes = $entetes; Corps = $null; TropGros = $true } }
        $corps = New-Object System.IO.MemoryStream
        $deja = $tout.Length - $finTete
        if ($deja -gt 0) { $corps.Write($tout, $finTete, [Math]::Min($deja, $longueur)) }
        while ($corps.Length -lt $longueur) {
            $n = 0
            try { $n = $Flux.Read($tampon, 0, [Math]::Min($tampon.Length, $longueur - $corps.Length)) } catch { break }
            if ($n -le 0) { break }
            $corps.Write($tampon, 0, $n)
        }
        return [pscustomobject]@{ Methode = $premiere[0].ToUpperInvariant(); Chemin = $premiere[1]; Entetes = $entetes; Corps = $corps.ToArray(); TropGros = $false }
    } finally {
        $mem.Dispose()
    }
}

function Get-ParametreWeb([string]$Chemin, [string]$Nom) {
    $q = $Chemin.IndexOf('?')
    if ($q -lt 0) { return '' }
    foreach ($paire in $Chemin.Substring($q + 1) -split '&') {
        $kv = $paire -split '=', 2
        if ($kv[0] -eq $Nom -and $kv.Count -eq 2) { return [System.Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
    }
    return ''
}

# Une cible proposee par la page doit etre une imprimante reseau, un port
# COM ou une file Windows existante - jamais une adresse hors du reseau local.
function Test-CibleWeb([string]$c) {
    if ($c -match '^ip:(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(:\d{2,5})?$') {
        $a = [int]$Matches[1]; $b = [int]$Matches[2]
        return ($a -eq 10 -or ($a -eq 192 -and $b -eq 168) -or ($a -eq 172 -and $b -ge 16 -and $b -le 31))
    }
    if ($c -match '^COM\d+(@\d+)?$') { return $true }
    if ($c -and $c -ne $Script:NomPartage) { return (@(Get-FilesImpression | ForEach-Object { $_.Name }) -contains $c) }
    return $false
}

function Get-TypeCible([string]$c) {
    if (-not $c) { return 'aucune' }
    if ($c -like 'ip:*') { return 'reseau' }
    if ($c -match '^COM') { return 'serie' }
    return 'windows'
}

# Traite une requete de l'application web. Rend la cible d'impression
# (eventuellement nouvelle) a utiliser ensuite.
function Invoke-RequeteWeb($Client, [string]$Imprimante) {
    $flux = $Client.GetStream()
    $req = Read-RequeteWeb $flux
    if (-not $req) { return $Imprimante }
    $origine = [string]$req.Entetes['origin']
    $permise = (-not $origine) -or ($Script:OriginesWeb -contains $origine)
    if (-not $permise) {
        Write-Journal ("Requete web refusee depuis l'origine " + $origine)
        Send-ReponseWeb $flux 403 '' (ConvertTo-JsonWeb @{ ok = $false; error = 'origine non autorisee' })
        return $Imprimante
    }
    if ($req.Methode -eq 'OPTIONS') { Send-ReponseWeb $flux 204 $origine ''; return $Imprimante }
    if ($req.TropGros) { Send-ReponseWeb $flux 413 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'trop gros' }); return $Imprimante }

    $nouvelle = Read-Config
    if ($nouvelle) { $Imprimante = $nouvelle }
    $route = ($req.Chemin -split '\?')[0].ToLowerInvariant()
    $heure = (Get-Date).ToString('HH:mm:ss')

    switch ("$($req.Methode) $route") {
        'GET /status' {
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{
                ok = $true; app = 'rapide-passerelle'; version = $Script:Version
                configured = [bool]$Imprimante; printer = (Get-LibelleCible $Imprimante); kind = (Get-TypeCible $Imprimante)
                pc = $env:COMPUTERNAME
            })
        }
        'POST /print' {
            if (-not $Imprimante) { Send-ReponseWeb $flux 502 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'aucune imprimante reglee' }); break }
            if (-not $req.Corps -or $req.Corps.Length -eq 0) { Send-ReponseWeb $flux 400 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'rien a imprimer' }); break }
            $ok = Send-Octets $Imprimante ([byte[]]$req.Corps) 20
            if ($ok) {
                Write-Journal ("Etiquette web imprimee ({0} octets)" -f $req.Corps.Length)
                Say ("  [{0}]  Etiquette (application web) imprimee  ({1} octets)" -f $heure, $req.Corps.Length) 'Green'
                Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $true; printer = (Get-LibelleCible $Imprimante) })
            } else {
                Write-Journal ("Etiquette web : ECHEC - " + $Script:DerniereErreur)
                Say ("  [{0}]  ECHEC (application web) : {1}" -f $heure, $Script:DerniereErreur) 'Red'
                Send-ReponseWeb $flux 502 $origine (ConvertTo-JsonWeb @{ ok = $false; error = (ConvertTo-Ascii $Script:DerniereErreur) })
            }
        }
        'GET /scan' {
            Say ("  [{0}]  Recherche d'imprimantes reseau demandee par l'application web..." -f $heure) 'Gray'
            $ips = @(Find-ImprimantesReseau 900)
            $liste = @($ips | ForEach-Object { @{ target = "ip:$_"; label = "imprimante reseau $_" } })
            Write-Journal ("Recherche web : {0} imprimante(s) reseau" -f $liste.Count)
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $true; current = $Imprimante; found = $liste })
        }
        'POST /test' {
            $cible = Get-ParametreWeb $req.Chemin 'cible'
            if (-not (Test-CibleWeb $cible)) { Send-ReponseWeb $flux 400 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'cible invalide' }); break }
            $Script:NumeroTestWeb++
            $ok = Send-Octets $cible ([byte[]](Get-TicketEssai $Script:NumeroTestWeb (Get-LibelleCible $cible))) 10
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $ok; number = $Script:NumeroTestWeb; error = (ConvertTo-Ascii $Script:DerniereErreur) })
        }
        'POST /use' {
            $cible = Get-ParametreWeb $req.Chemin 'cible'
            if (-not (Test-CibleWeb $cible)) { Send-ReponseWeb $flux 400 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'cible invalide' }); break }
            Save-Config $cible
            $Imprimante = $cible
            Say ("  [{0}]  Imprimante choisie depuis l'application web : {1}" -f $heure, (Get-LibelleCible $cible)) 'Green'
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $true; printer = (Get-LibelleCible $cible) })
        }
        default {
            Send-ReponseWeb $flux 404 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'inconnu' })
        }
    }
    return $Imprimante
}

function Read-Client($client) {
    $flux = $client.GetStream()
    # L'application ferme la connexion apres l'envoi ; le delai couvre
    # le cas ou elle la laisse ouverte un instant de plus.
    $flux.ReadTimeout = 4000
    $memoire = New-Object System.IO.MemoryStream
    $tampon = New-Object byte[] 8192
    try {
        while ($true) {
            $n = 0
            try { $n = $flux.Read($tampon, 0, $tampon.Length) } catch { break }
            if ($n -le 0) { break }
            $memoire.Write($tampon, 0, $n)
            # 08/11/2026 - L'application cherche les imprimantes a tickets en
            # envoyant seulement DLE EOT 1 (10 04 01) et attend un octet d'etat.
            # La passerelle repond 0x12 ("imprimante en ligne") : le PC de caisse
            # est ainsi trouve et regle automatiquement. Rien n'est imprime.
            if ($memoire.Length -eq 3) {
                $d = $memoire.ToArray()
                if ($d[0] -eq 0x10 -and $d[1] -eq 0x04 -and $d[2] -eq 0x01) {
                    try { $flux.Write([byte[]](0x12), 0, 1); $flux.Flush() } catch {}
                    return ,([byte[]]@())
                }
            }
        }
        return ,$memoire.ToArray()
    } finally {
        $memoire.Dispose()
    }
}

# Envoie un petit ticket "Passerelle OK" a 127.0.0.1:9100, comme le ferait
# l'iPad : verifie l'ecoute + le chemin vers l'imprimante.
function Send-AutoTest([string]$Cible, [string[]]$Ips) {
    $t = [byte[]](Get-EtiquetteTest -Imprimante (Get-LibelleCible $Cible) -Adresses $Ips -Port $Port -Message 'Passerelle OK')
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $c.Connect('127.0.0.1', $Port)
        $s = $c.GetStream()
        $s.Write($t, 0, $t.Length)
        $s.Flush()
        return $true
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        return $false
    } finally {
        try { $c.Close() } catch {}
    }
}

# Envoie un rapport texte au support. Rend $true si le serveur l'a accepte.
function Send-RapportSupport([string]$Rapport, [string]$Commerce = '') {
    try {
        if ($Rapport.Length -gt 100000) { $Rapport = $Rapport.Substring(0, 100000) }
        try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12 } catch {}
        $corps = @{ p_pc = [string]$env:COMPUTERNAME; p_version = [string]$Script:Version; p_shop = [string]$Commerce; p_report = $Rapport } | ConvertTo-Json -Compress
        $octets = [System.Text.Encoding]::UTF8.GetBytes($corps)
        $entetes = @{ 'apikey' = $Script:CleSupport; 'Authorization' = ('Bearer ' + $Script:CleSupport); 'Content-Type' = 'application/json; charset=utf-8' }
        $r = Invoke-RestMethod -Method Post -Uri $Script:UrlSupport -Headers $entetes -Body $octets -TimeoutSec 20 -ErrorAction Stop
        Write-Journal ("Rapport envoye au support : " + [string]$r)
        return $true
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Rapport non envoye : " + $Script:DerniereErreur)
        return $false
    }
}

# Rapport court construit par la passerelle elle-meme (quand rien n'a marche).
function Get-RapportCourt($d) {
    $l = New-Object System.Collections.Generic.List[string]
    $l.Add("RAPIDE HACCP - rapport de la passerelle v" + $Script:Version + " - " + (Get-Date -Format 'dd/MM/yyyy HH:mm'))
    $os = ''
    try { $os = (Get-CimInstance Win32_OperatingSystem).Caption } catch {}
    $l.Add("PC : " + $env:COMPUTERNAME + "   Windows : " + $os + "   admin : " + (Test-Admin))
    $l.Add("== Files d'impression ==")
    foreach ($f in @($d.Files)) { $l.Add(("  {0} | port {1} | pilote {2} | defaut {3}" -f $f.Name, $f.Port, $f.Driver, $f.Defaut)) }
    $l.Add("== Ports COM ==")
    foreach ($c in @($d.Com)) { $l.Add(("  {0} | {1} | etat {2} | baud {3} | {4}" -f $c.Port, $c.Nom, $c.Etat, $c.Baud, $c.Raison)) }
    $l.Add("== Ports USB sans file : " + (@($d.UsbLibres) -join ', '))
    $l.Add("== USB sans pilote ==")
    foreach ($u in @($d.SansPilote)) { $l.Add(("  {0} | erreur {1} | {2}" -f (ConvertTo-Ascii ([string]$u.Name)), $u.ConfigManagerErrorCode, $u.PNPDeviceID)) }
    $l.Add("== Reseau (port 9100) : " + (@($d.Reseau | ForEach-Object { [string]$_ }) -join ', '))
    try { if (Test-Path $Script:FichierPont) { $l.Add("== Port virtuel : " + [string](Get-Content -Path $Script:FichierPont -Raw)) } } catch {}
    $l.Add("== Candidats ==")
    foreach ($c in @($d.Candidats)) { $l.Add(("  note {0} | {1} | {2} | confirme {3}" -f $c.Score, $c.Libelle, $c.Cible, $c.Confirme)) }
    $l.Add("== Essais ==")
    foreach ($e in @($Script:Essais)) { $l.Add(("  TEST {0} | {1} | {2}" -f $e.Numero, $e.Libelle, $e.Resultat)) }
    $l.Add("== Journal (50 dernieres lignes) ==")
    try { if (Test-Path $logFile) { Get-Content -Path $logFile -Tail 50 | ForEach-Object { $l.Add("  " + $_) } } } catch {}
    return ($l -join "`r`n")
}

function Write-Titre {
    Say ""
    Say "  =====================================================" 'DarkCyan'
    Say ("   RAPIDE HACCP - Passerelle d'impression  v" + $Script:Version) 'Cyan'
    Say "  =====================================================" 'DarkCyan'
    Say ""
}

# Fin de la partie "bibliotheque" (utilisee par Diagnostic-Imprimante.ps1).
if ($Bibliotheque) { return }

# =====================================================================
#  PROGRAMME PRINCIPAL
# =====================================================================
try { $Host.UI.RawUI.WindowTitle = 'RAPIDE HACCP - Passerelle d''impression' } catch {}

# Erreur imprevue : on la note et on laisse le temps de la lire.
# (Un trap vaut pour tout le script, meme place ici : en mode -Bibliotheque
#  on rend l'erreur a Diagnostic-Imprimante.ps1 au lieu de quitter.)
trap {
    if ($Bibliotheque) { break }
    $m = [string]$_.Exception.Message
    try { $m = Get-Raison $_ } catch {}
    try { Write-Journal ("ERREUR imprevue : " + $m) } catch {}
    if (-not $Auto) {
        Say ""
        Say ("  Erreur imprevue : " + $m) 'Red'
        Say "  Lancez Diagnostic-Imprimante.bat et envoyez le fichier a contact@rapidehaccp.fr" 'Red'
        try { Read-Host "  Appuyez sur Entree pour fermer" | Out-Null } catch {}
    }
    exit 2
}

$estAdmin = Test-Admin
$mode = 'normal'
if ($Auto) { $mode = 'auto' } elseif ($ConfigOnly) { $mode = 'configuration' }
Write-Journal ("--- Demarrage v{0}, mode {1}, administrateur : {2}" -f $Script:Version, $mode, $estAdmin)

# ---------------------------------------------------------------------
# 1. Droits administrateur (une seule demande, jamais en mode -Auto)
# ---------------------------------------------------------------------
if (-not $estAdmin -and -not $Auto -and -not $NoElevate) {
    Write-Titre
    Say "  Windows va demander une autorisation (une seule fois) pour :" 'Yellow'
    Say "   - ouvrir le port 9100 dans le pare-feu (sinon l'iPad est bloque)" 'Yellow'
    Say "   - installer l'imprimante si elle n'a pas de pilote" 'Yellow'
    $arg = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -NoElevate -ConfigDir "' + $cfgDir + '"'
    if ($ConfigOnly) { $arg += ' -ConfigOnly' }
    if ($Manuel) { $arg += ' -Manuel' }
    if ($RetirerPortVirtuel) { $arg += ' -RetirerPortVirtuel' }
    try {
        if ($ConfigOnly) {
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -Verb RunAs -PassThru -Wait -ErrorAction Stop
            Write-Journal "Relance en administrateur (configuration)"
            $code = 0
            try { $code = [int]$p.ExitCode } catch {}
            exit $code
        } else {
            $null = Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -Verb RunAs -ErrorAction Stop
            Write-Journal "Relance en administrateur"
            # 99 = "relance dans une autre fenetre" : le .bat se ferme sans pause.
            exit 99
        }
    } catch {
        Write-Journal ("Autorisation administrateur refusee : " + (Get-Raison $_))
        Say ""
        Say "  Autorisation refusee : on continue quand meme, avec deux limites :" 'Yellow'
        Say "   - le pare-feu de Windows peut empecher l'iPad de joindre ce PC ;" 'Yellow'
        Say "   - une imprimante USB sans pilote ne pourra pas etre installee." 'Yellow'
        Say ""
    }
} else {
    if (-not $Auto) { Write-Titre }
}

# v3.6 : Retirer-Port-Virtuel.bat
if ($RetirerPortVirtuel) {
    if (-not $estAdmin) { Say "  Il faut l'autorisation de Windows : relancez et repondez Oui." 'Red'; exit 1 }
    Say "  Retrait du port virtuel RAPIDE HACCP..." 'White'
    if (Remove-PortVirtuel) { Say "  Termine : la caisse et l'imprimante sont comme avant." 'Green' }
    try { Read-Host "  Appuyez sur Entree pour fermer" | Out-Null } catch {}
    exit 0
}

# ---------------------------------------------------------------------
# 2. Pare-feu
# ---------------------------------------------------------------------
if ($estAdmin) {
    if (Set-RegleParefeu) {
        $msg = "Pare-feu : regle '" + $Script:NomRegle + "' (TCP 9100, reseau local) creee."
        Write-Journal $msg
        if (-not $Auto) { Say ("  " + $msg) 'Green' }
    } else {
        Write-Journal "Pare-feu : echec de la creation de la regle"
        if (-not $Auto) { Say "  Pare-feu : impossible de creer la regle (voir le journal)." 'Red' }
    }
    $nb = Disable-BlocagesPowershell
    if ($nb -gt 0) {
        Write-Journal "Pare-feu : $nb regle(s) qui bloquaient PowerShell desactivee(s)"
        if (-not $Auto) { Say "  Pare-feu : $nb ancienne(s) regle(s) qui bloquaient la passerelle desactivee(s)." 'Green' }
    }
} elseif (-not $Auto) {
    if (Test-RegleParefeu) { Say "  Pare-feu : regle deja en place." 'Gray' }
    else { Say "  Pare-feu : pas de regle (sans droits administrateur). Si Windows demande," 'Yellow'; Say "  cliquez 'Autoriser l'acces'." 'Yellow' }
}

# ---------------------------------------------------------------------
# 3. Choix de l'imprimante
# ---------------------------------------------------------------------
$imprimante = Read-Config

# v3.4 - Un port COM est enregistre alors que l'imprimante a tickets repond sur
# le reseau : on passe par le reseau, le port COM reste a la caisse.
if ($imprimante -match '^COM\d+') {
    $nReseau = Find-ThermiqueReseau $estAdmin
    if ($nReseau) {
        Write-Journal ("Imprimante enregistree " + $imprimante + " remplacee par la route reseau " + $nReseau + " (le port COM reste a la caisse)")
        if (-not $Auto) {
            Say ""
            Say ("  L'imprimante a tickets repond sur le reseau (" + $nReseau + ") : on passe par la.") 'Green'
            Say "  Le port COM reste au logiciel de caisse, qui n'est pas touche." 'Green'
            Remove-PartageInutile $estAdmin
        }
        $imprimante = "ip:$nReseau"
        Save-Config $imprimante
    }
}

if ($Auto) {
    if ($imprimante) {
        if (-not (Test-CiblePresente $imprimante)) {
            # On garde la configuration : l'imprimante est peut-etre eteinte.
            Write-Journal ("Imprimante enregistree non detectee pour l'instant (conservee) : " + $imprimante)
        } else {
            $occA = @(Get-ComSuspect $imprimante)
            if ($occA.Count -gt 0) {
                Write-Journal ("ATTENTION : " + $imprimante + " ne repond pas et " + ($occA -join ', ') + " est garde par le logiciel de caisse : relancez RAPIDE-Imprimante.bat (mode partage)")
            }
        }
    } else {
        $s = Find-CibleSilencieuse $estAdmin
        if ($s) {
            $imprimante = $s.Cible
            if ($s.Confirme) { Save-Config $imprimante }
            Write-Journal ("Mode auto : imprimante choisie sans question : {0} (confirmee : {1})" -f $s.Libelle, $s.Confirme)
        } else {
            Write-Journal "Mode auto : aucune imprimante configuree ni detectee. Lancez RAPIDE-Imprimante.bat."
        }
    }
} else {
    $garder = $false
    if ($imprimante) {
        $occSuspect = @()
        if (Test-CiblePresente $imprimante) { $occSuspect = @(Get-ComSuspect $imprimante) }
        if ($occSuspect.Count -gt 0) {
            foreach ($o in $occSuspect) { $Script:PortsOccupes[$o] = $true }
            Say ""
            Say ("  ATTENTION : l'imprimante enregistree (" + (Get-LibelleCible $imprimante) + ") ne repond pas,") 'Yellow'
            Say ("  alors que " + ($occSuspect -join ', ') + " est garde par un autre programme (le logiciel de caisse).") 'Yellow'
            Say "  L'imprimante a tickets est donc tres probablement sur ce port-la. Nouvelle recherche..." 'Yellow'
            Write-Journal ("Imprimante enregistree suspecte : " + $imprimante + " muet, occupe(s) : " + ($occSuspect -join ', '))
        } elseif (Test-CiblePresente $imprimante) {
            Say ""
            Say ("  Imprimante enregistree : " + (Get-LibelleCible $imprimante)) 'Green'
            if (Test-ImprimantePartage) { Say ("  Mode partage actif : la caisse imprime via '" + $Script:NomPartage + "' -> cette passerelle.") 'Cyan' }
            Say "  Appuyez sur C dans les 10 secondes pour en chercher une autre (sinon on la garde)." 'Gray'
            $touche = ''
            try {
                while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
                $fin = (Get-Date).AddSeconds(10)
                while ((Get-Date) -lt $fin) {
                    if ([Console]::KeyAvailable) { $touche = ([string]([Console]::ReadKey($true).KeyChar)).ToUpper(); break }
                    Start-Sleep -Milliseconds 100
                }
            } catch {}
            if ($touche -ne 'C') { $garder = $true }
            elseif ($imprimante -like 'pont:*') {
                Say "  Port virtuel en place : pour changer d'imprimante, lancez d'abord Retirer-Port-Virtuel.bat." 'Yellow'
                $garder = $true
            }
        } else {
            Say ""
            Say ("  L'imprimante enregistree (" + (Get-LibelleCible $imprimante) + ") n'est plus detectee.") 'Yellow'
            Say "  Nouvelle recherche..." 'Yellow'
        }
    }

    if (-not $garder) {
        Say ""
        $dec = Get-Decouverte -EstAdmin $estAdmin -AvecReseau $true -Afficher $true -SonderCom $true
        $nbC = @($dec.Candidats | Where-Object { $_.Score -gt 0 }).Count
        Write-Journal ("Recherche : {0} file(s), {1} port(s) COM, {2} USB sans file, {3} reseau, {4} candidat(s)" -f $dec.Files.Count, $dec.Com.Count, $dec.UsbLibres.Count, $dec.Reseau.Count, $nbC)
        Say ""
        $g = $null
        $guidee = $true
        if (-not $Manuel) {
            $g = Invoke-ToutAuto $dec $estAdmin
            if ($g) {
                if (-not $ConfigOnly) { [void](New-RaccourciDemarrage) }   # l'installateur Caisse cree son propre lancement
            } elseif ($Script:CaisseGardePort) {
                # v3.4 : la caisse garde son port. v3.6 : port virtuel propose (O), sinon on s'arrete.
                $g = Invoke-ProposerPortVirtuel $estAdmin
                if ($g) {
                    $guidee = $false
                } else {
                    if (Send-RapportSupport (Get-RapportCourt $dec) '') {
                        Say "  (Un rapport technique - materiel seulement - a ete envoye au support RAPIDE HACCP.)" 'DarkGray'
                    }
                    Say ""
                    $guidee = Read-OuiNonStrict "  Essayer quand meme les autres solutions (questions, mode partage) ? Tapez O pour oui [o/N]"
                }
            } else {
                Say ""; Say "  Reglage automatique impossible : recherche guidee (quelques questions)." 'Yellow'
            }
        }
        if (-not $g -and $guidee) {
        if ($Script:PortsOccupes.Count -gt 0 -and -not (Test-ImprimantePartage)) {
            Say ""
            Say ("  " + (@($Script:PortsOccupes.Keys) -join ', ') + " est garde par le logiciel de caisse : c'est sans doute l'imprimante a tickets.") 'Yellow'
            Say "  Windows ne laisse qu'UN programme a la fois utiliser un port COM : il faut le mode partage." 'Yellow'
            if (Invoke-ProposerPartage $dec $estAdmin) {
                Say ""
                $dec = Get-Decouverte -EstAdmin $estAdmin -AvecReseau $true -Afficher $true -SonderCom $true
            }
        }
        Say ""
        Say "  On imprime des petits tickets 'TEST 1', 'TEST 2'... jusqu'a trouver le bon chemin." 'White'
        $g = Invoke-Essais $dec $estAdmin
        $tours = 0
        while (-not $g -and $tours -lt 2) {
            $tours++
            Show-Bilan $dec $estAdmin
            if (-not (Invoke-ProposerPartage $dec $estAdmin)) { break }
            Say ""
            $dec = Get-Decouverte -EstAdmin $estAdmin -AvecReseau $false -Afficher $true -SonderCom $true
            Say ""
            $g = Invoke-Essais $dec $estAdmin
        }
        if (-not $g) {
            Say ""
            $ipm = Read-Host "  Imprimante reseau sur un autre reseau ? Tapez son adresse IP (sinon Entree)"
            if ($ipm) { $ipm = $ipm.Trim() }
            if ($ipm -match '^\d{1,3}(\.\d{1,3}){3}(:\d+)?$') {
                $c = New-Candidat 'ip' "Imprimante reseau $ipm" 1 "ip:$ipm"
                $num = 1
                if ($Script:Essais) { $num = $Script:Essais.Count + 1 }
                $r = Invoke-Essai $c $num $estAdmin
                if ($r.Statut -eq 'echec') { Say ("     -> impossible : " + $r.Raison) 'Red' }
                elseif (Read-OuiNonStrict ("  Un ticket 'TEST {0}' est-il VRAIMENT sorti ? Tapez O pour oui [o/N]" -f $num)) { $g = $r }
            }
        }
        if (-not $g) {
            Say ""
            if (Read-OuiNon "  Envoyer un rapport au support RAPIDE HACCP pour qu'il trouve la cause ? [O/n]") {
                $commerce = Read-Host "  Nom de votre commerce (facultatif)"
                if (Send-RapportSupport (Get-RapportCourt $dec) $commerce) { Say "  Rapport envoye. Merci ! Le support vous repondra avec la solution." 'Green' }
                else { Say ("  Envoi impossible (" + $Script:DerniereErreur + "). Lancez Diagnostic-Imprimante.bat.") 'Yellow' }
            }
        }
        }
        if ($g) {
            $imprimante = $g.Cible
            Save-Config $imprimante
            Say ""
            Say ("  Imprimante trouvee et enregistree : " + (Get-LibelleCible $imprimante)) 'Green'
        } elseif ($imprimante) {
            Say ""
            Say ("  On garde l'imprimante enregistree avant : " + (Get-LibelleCible $imprimante)) 'Yellow'
        } else {
            Write-Journal "Aucune imprimante trouvee"
            Say ""
            Read-Host "  Appuyez sur Entree pour fermer" | Out-Null
            exit 1
        }
    }
}

# v3.4 : le raccourci de demarrage pointe toujours vers CE dossier (un ancien
# dossier telecharge a pu etre supprime : la passerelle ne demarrerait plus).
if (-not $Auto -and -not $ConfigOnly -and $imprimante -and $imprimante -notlike 'pont:*') { [void](New-RaccourciDemarrage) }

# ---------------------------------------------------------------------
# 4. Adresse IP a saisir dans l'application
# ---------------------------------------------------------------------
$ips = @(Get-AdressesPc)
Show-Adresses $ips
Write-Journal ("Adresses de ce PC : " + ($ips -join ', '))

# ---------------------------------------------------------------------
# 5. Ecoute + test de bout en bout
# ---------------------------------------------------------------------
$listener = Start-Ecoute
if (-not $listener) {
    $prop = Get-ProprietairePort
    if ($Auto) {
        Write-Journal ("Port $Port deja utilise par : " + $prop + " - arret")
        exit 1
    }
    Say ""
    if ($prop -match '(?i)^powershell') {
        Say "  La passerelle tourne deja en arriere-plan (demarrage avec Windows)." 'Green'
        Say "  Elle utilise automatiquement l'imprimante choisie ici." 'Green'
        if ($Script:PontVerifie) {
            Say "  Port virtuel verifie : rien d'autre a faire." 'Green'
        } else {
            Say "  Envoi d'un ticket 'Passerelle OK' a travers elle..." 'White'
            if (Send-AutoTest $imprimante $ips) { Say "  Envoye : un ticket 'Passerelle OK' doit sortir." 'Green' }
            else { Say ("  Echec : " + $Script:DerniereErreur) 'Red' }
        }
        Write-Journal "Passerelle deja active en arriere-plan : test envoye a travers elle"
        if (-not $ConfigOnly) { Say ""; Say "  Vous pouvez fermer cette fenetre." 'White'; Read-Host "  Appuyez sur Entree pour fermer" | Out-Null }
        exit 0
    }
    Say ("  Impossible d'ouvrir le port $Port : il est utilise par '" + $prop + "'.") 'Red'
    Say "  Fermez ce logiciel, ou contactez RAPIDE HACCP." 'Red'
    if ($ConfigOnly) {
        $t = [byte[]](Get-EtiquetteTest -Imprimante (Get-LibelleCible $imprimante) -Adresses $ips -Port $Port)
        [void](Send-Octets $imprimante $t 20)
        exit 1
    }
    Read-Host "  Appuyez sur Entree pour fermer" | Out-Null
    exit 1
}

# v3.6 : port virtuel ouvert tout de suite (la caisse imprime par la passerelle).
if ($imprimante -like 'pont:*' -and -not $ConfigOnly) {
    $Script:CiblePont = $imprimante
    if (-not (Open-Pont)) { Say ("  " + $Script:DerniereErreur + " (nouvel essai toutes les 5 s)") 'Red' }
}

if ($ConfigOnly) {
    # Ecoute temporaire : on s'envoie le ticket, on le transmet, on s'arrete.
    $okBout = $false
    try {
        Say ""
        Say "  Test de bout en bout (ticket 'Passerelle OK')..." 'White'
        if (Send-AutoTest $imprimante $ips) {
            $fin = (Get-Date).AddSeconds(5)
            while (-not $listener.Pending() -and (Get-Date) -lt $fin) { Start-Sleep -Milliseconds 100 }
            if ($listener.Pending()) {
                $cl = $listener.AcceptTcpClient()
                $o = $null
                try { $o = [byte[]](Read-Client $cl) } finally { try { $cl.Close() } catch {} }
                if ($o -and $o.Length -gt 0) { $okBout = Send-Octets $imprimante $o 20 }
            }
        }
    } catch {
        $Script:DerniereErreur = Get-Raison $_
    } finally {
        try { $listener.Stop() } catch {}
    }
    if ($okBout) {
        Say "  Passerelle OK : un ticket 'Passerelle OK' doit sortir." 'Green'
        Write-Journal ("Test de bout en bout : ticket transmis a " + $imprimante + " (a confirmer : le ticket 'Passerelle OK' doit etre sorti)")
    } else {
        Say ("  Test de bout en bout en echec : " + $Script:DerniereErreur) 'Red'
        Write-Journal ("Test de bout en bout en echec : " + $Script:DerniereErreur)
    }
    Say ""
    Say "  Imprimante reglee. La passerelle demarrera toute seule avec Windows." 'Green'
    exit 0
}

$autoTestAttendu = $false
if (-not $Auto) {
    Say ""
    if (Send-AutoTest $imprimante $ips) { $autoTestAttendu = $true }
    else { Say ("  Test de bout en bout impossible : " + $Script:DerniereErreur) 'Red' }
}

Write-Journal ("Passerelle active sur le port {0}, imprimante : {1}" -f $Port, $imprimante)
Say ""
Say "  Passerelle active. Laissez cette fenetre ouverte." 'Green'
Say ("  Imprimante : " + (Get-LibelleCible $imprimante)) 'Gray'
Say "  (Ctrl + C pour arreter)" 'DarkGray'
Say ""

$compteur = 0
$erreursEcoute = 0
# v3.0 : le serveur web local (application web du PC de caisse).
$web = Start-EcouteWeb
if ($web) {
    Write-Journal ("Serveur web local actif sur 127.0.0.1:{0}" -f $Script:PortWeb)
    Say ("  Application web : http://127.0.0.1:{0} (etiquettes depuis le navigateur)" -f $Script:PortWeb) 'Gray'
}
try {
    while ($true) {
        if (-not $listener) {
            Start-Sleep -Seconds 5
            $listener = Start-Ecoute
            continue
        }
        # Les deux ecoutes a tour de role : une requete web n'attend pas
        # une etiquette 9100, et inversement.
        if ($web -and $web.Pending()) {
            $wc = $null
            try {
                $wc = $web.AcceptTcpClient()
                $imprimante = Invoke-RequeteWeb $wc $imprimante
            } catch {
                Write-Journal ("Erreur web : " + (Get-Raison $_))
            } finally {
                try { if ($wc) { $wc.Close() } } catch {}
            }
            continue
        }
        if ($Script:CiblePont) { Invoke-PompePont }
        if (-not $listener.Pending()) { if ($Script:CiblePont) { Start-Sleep -Milliseconds 10 } else { Start-Sleep -Milliseconds 40 }; continue }
        $client = $null
        try {
            $client = $listener.AcceptTcpClient()
            $erreursEcoute = 0
        } catch {
            $erreursEcoute++
            Write-Journal ("Erreur d'ecoute : " + (Get-Raison $_))
            Start-Sleep -Seconds 1
            if ($erreursEcoute -ge 5) {
                try { $listener.Stop() } catch {}
                $listener = Start-Ecoute
                $erreursEcoute = 0
            }
            continue
        }

        $depuis = '?'
        $octets = $null
        try {
            $depuis = ([System.Net.IPEndPoint]$client.Client.RemoteEndPoint).Address.ToString()
            $octets = [byte[]](Read-Client $client)
        } catch {
            Write-Journal ("Erreur de reception depuis {0} : {1}" -f $depuis, (Get-Raison $_))
        } finally {
            try { $client.Close() } catch {}
        }
        if (-not $octets -or $octets.Length -eq 0) { continue }

        # La configuration a peut-etre change (nouvelle recherche lancee a cote).
        $nouvelle = Read-Config
        if ($nouvelle -and $nouvelle -ne $imprimante) {
            Write-Journal ("Nouvelle imprimante enregistree prise en compte : " + $nouvelle)
            $imprimante = $nouvelle
            if ($imprimante -notlike 'pont:*' -and $Script:CiblePont) { Close-Pont; $Script:CiblePont = '' }
        }
        $heure = (Get-Date).ToString('HH:mm:ss')
        if (-not $imprimante) {
            Write-Journal ("Etiquette recue depuis {0} mais aucune imprimante configuree" -f $depuis)
            Say ("  [{0}]  Aucune imprimante configuree : lancez RAPIDE-Imprimante.bat" -f $heure) 'Red'
            continue
        }

        $envoye = Send-Octets $imprimante $octets 20
        if (-not $envoye -and $imprimante -match '^COM\d+' -and (Get-Date) -ge $Script:ProchaineRechercheReseau) {
            # v3.4 : le port COM est pris par la caisse. L'imprimante est-elle sur le reseau ?
            $Script:ProchaineRechercheReseau = (Get-Date).AddMinutes(10)
            $erreurCom = $Script:DerniereErreur
            $nReseau = Find-ThermiqueReseau $false
            if ($nReseau) {
                Write-Journal ("Envoi sur " + $imprimante + " en echec (" + $erreurCom + ") : route reseau " + $nReseau + " utilisee et enregistree")
                $imprimante = "ip:$nReseau"
                Save-Config $imprimante
                $envoye = Send-Octets $imprimante $octets 20
            } else {
                $Script:DerniereErreur = $erreurCom
            }
        }
        $estAutoTest = ($autoTestAttendu -and $depuis -eq '127.0.0.1')
        if ($estAutoTest) {
            $autoTestAttendu = $false
            if ($envoye) {
                Say ("  [{0}]  Test de bout en bout OK : un ticket 'Passerelle OK' doit sortir." -f $heure) 'Green'
                Write-Journal ("Test de bout en bout : ticket transmis a " + $imprimante + " (a confirmer : le ticket 'Passerelle OK' doit etre sorti)")
            } else {
                Say ("  [{0}]  Test de bout en bout en ECHEC : {1}" -f $heure, $Script:DerniereErreur) 'Red'
                Write-Journal ("Test de bout en bout en echec : " + $Script:DerniereErreur)
            }
            Say ""
            continue
        }
        $compteur++
        if ($envoye) {
            Write-Journal ("Etiquette #{0} imprimee ({1} octets, depuis {2})" -f $compteur, $octets.Length, $depuis)
            Say ("  [{0}]  Etiquette #{1} imprimee  ({2} octets, depuis {3})" -f $heure, $compteur, $octets.Length, $depuis) 'Green'
        } else {
            Write-Journal ("Etiquette #{0} : ECHEC - {1}" -f $compteur, $Script:DerniereErreur)
            Say ("  [{0}]  ECHEC de l'impression : {1}" -f $heure, $Script:DerniereErreur) 'Red'
        }
    }
} finally {
    try { if ($listener) { $listener.Stop() } } catch {}
    try { if ($web) { $web.Stop() } } catch {}
    try { Close-Pont } catch {}
    Write-Journal "Passerelle arretee"
}
