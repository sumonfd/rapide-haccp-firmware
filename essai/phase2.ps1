# Essai du programme complet sur un vrai Windows, comme le ferait un commercant : la caisse tient le port, on double-clique, on repond O.
param([string]$Sortie = 'sortie')
$ErrorActionPreference = 'Continue'
$ici = Split-Path $MyInvocation.MyCommand.Path -Parent
$racine = Split-Path $ici -Parent
New-Item -ItemType Directory -Force -Path $Sortie | Out-Null
$Sortie = (Resolve-Path $Sortie).Path
$rap = Join-Path $Sortie 'phase2.txt'
function Dit([string]$t) { Write-Host $t; Add-Content -Path $rap -Value $t -Encoding UTF8 }
Set-Content -Path $rap -Value '' -Encoding UTF8
$os = Get-CimInstance Win32_OperatingSystem
Dit ("Windows : " + $os.Caption + " " + $os.Version + "   PowerShell " + $PSVersionTable.PSVersion + "   utilisateur " + $env:USERNAME + "   session " + (Get-Process -Id $PID).SessionId)
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $csc /nologo /platform:x86 /out:"$Sortie\caisse32.exe" "$ici\Caisse.cs" | Out-Null
$port = @([System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object)[0]
Dit ("port serie : " + $port)
# antivirus : allume et sans exception, comme sur le PC d'un commercant (il lit aussi les scripts : AMSI)
try {
    Set-MpPreference -DisableRealtimeMonitoring $false -DisableScriptScanning $false -DisableBehaviorMonitoring $false -ErrorAction Stop
    foreach ($x in @((Get-MpPreference).ExclusionPath)) { if ($x) { Remove-MpPreference -ExclusionPath $x -ErrorAction SilentlyContinue } }
    Start-Sleep 6
    $m = Get-MpComputerStatus; Dit ("antivirus : temps reel " + $m.RealTimeProtectionEnabled + ", scripts " + (-not (Get-MpPreference).DisableScriptScanning) + ", signatures " + $m.AntivirusSignatureVersion + " du " + $m.AntivirusSignatureLastUpdated)
} catch { Dit ("antivirus : " + $_.Exception.Message) }
function Reseau([string]$quand) {
    Dit ("  -- reseau " + $quand)
    foreach ($i in @(Get-NetIPInterface -AddressFamily IPv4 | Where-Object { $_.ConnectionState -eq 'Connected' -and $_.InterfaceAlias -notmatch 'Loopback' })) { Dit ("  carte " + $i.InterfaceAlias + " : DHCP " + $i.Dhcp + ", adresses " + (@(Get-NetIPAddress -InterfaceIndex $i.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.IPAddress + '(' + $_.PrefixOrigin + ')' }) -join ' ')) }
    try { Dit ("  Internet : " + (Invoke-WebRequest 'https://github.com' -UseBasicParsing -TimeoutSec 20).StatusCode) } catch { Dit ("  Internet : NON - " + $_.Exception.Message) }
}
function Files([string]$quand) { Dit ("  -- imprimantes " + $quand + " : " + (@(Get-CimInstance Win32_Printer | ForEach-Object { $_.Name + ' [' + $_.DriverName + ' / ' + $_.PortName + ']' + $(if ($_.Default) { ' PAR DEFAUT' } else { '' }) }) -join ', ')) }
Reseau 'au depart'

# le dossier que le commercant a extrait du ZIP (avec la marque "vient d'Internet")
$dl = Join-Path $env:USERPROFILE 'Downloads\RAPIDE-Imprimante'
New-Item -ItemType Directory -Force -Path $dl | Out-Null
Copy-Item (Join-Path $racine 'programme\*') $dl -Recurse -Force
Get-ChildItem $dl | ForEach-Object { Set-Content -Path $_.FullName -Stream 'Zone.Identifier' -Value "[ZoneTransfer]`r`nZoneId=3" }

function Lancer([string]$titre, [string]$bat, [string[]]$reponses, [int]$maxS = 240) {
    Dit ''; Dit ("=== " + $titre)
    $e = Join-Path $Sortie 'reponses.txt'; [System.IO.File]::WriteAllText($e, (($reponses -join "`r`n") + "`r`n"))
    $o = Join-Path $Sortie ('fenetre-' + ($titre -replace '[^A-Za-z0-9]+', '-') + '.txt')
    $t = Get-Date
    $p = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', ('""' + $bat + '" < "' + $e + '" > "' + $o + '" 2>&1"') -PassThru -WorkingDirectory $env:TEMP -WindowStyle Normal
    if (-not $p.WaitForExit($maxS * 1000)) { Dit ("  !!! pas fini apres $maxS s"); & taskkill /T /F /PID $p.Id | Out-Null }
    Dit ("  duree {0:0} s, code {1}" -f ((Get-Date) - $t).TotalSeconds, $p.ExitCode)
    Get-Content $o -ErrorAction SilentlyContinue | ForEach-Object { if ($_.Trim()) { Dit ("  | " + $_) } }
}
function Etat([string]$quand) {
    Dit ("  -- etat " + $quand)
    try { $s = Invoke-RestMethod 'http://127.0.0.1:9180/status' -TimeoutSec 8; Dit ("  passerelle : " + ($s | ConvertTo-Json -Compress)) } catch { Dit ("  passerelle : ne repond pas (" + $_.Exception.Message + ")") }
    $t = Get-ScheduledTask -TaskName 'RAPIDE HACCP - Imprimante' -ErrorAction SilentlyContinue
    if ($t) { $i = $t | Get-ScheduledTaskInfo; Dit ("  tache : " + $t.State + ", dernier lancement " + $i.LastRunTime + ", resultat " + $i.LastTaskResult + ", groupe " + $t.Principal.GroupId + ", niveau " + $t.Principal.RunLevel) } else { Dit '  tache : absente' }
    foreach ($q in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'RAPIDE-Imprimante\.ps1' })) { Dit ("  programme : " + $q.ProcessId + " session " + $q.SessionId + " " + $q.CommandLine) }
}
function Etiquette([string]$quoi, [string]$fichier = 'etiquette.bin') {
    $t = Get-Date
    try { $r = Invoke-WebRequest 'http://127.0.0.1:9180/print' -Method Post -InFile (Join-Path $ici $fichier) -ContentType 'application/octet-stream' -Headers @{ Origin = 'https://app.rapidehaccp.fr' } -UseBasicParsing -TimeoutSec 200; Dit ("  {0} : HTTP {1} {2} en {3:0.0} s" -f $quoi, $r.StatusCode, $r.Content, ((Get-Date) - $t).TotalSeconds) }
    catch { $c = ''; try { $c = (New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch {}; Dit ("  {0} : ECHEC {1} {2} en {3:0.0} s" -f $quoi, $_.Exception.Message, $c, ((Get-Date) - $t).TotalSeconds) }
}
function Caisse([int]$duree, [int]$periode = 4000) {
    $script:fl = Join-Path $Sortie ('caisse-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.txt')
    return (Start-Process -FilePath "$Sortie\caisse32.exe" -ArgumentList $port, 19200, 'net', $duree, $periode, 0, 'aucun', $script:fl -PassThru -WindowStyle Hidden)
}

# --- une ancienne version (3.6) tourne deja, lancee par l'ancien raccourci de demarrage ---
$vieux = Join-Path $env:LOCALAPPDATA 'ancien'
New-Item -ItemType Directory -Force -Path $vieux | Out-Null
if (Test-Path (Join-Path $racine 'ancien\RAPIDE-Imprimante.ps1')) {
    Copy-Item (Join-Path $racine 'ancien\*') $vieux -Force
    # la 3.6 ajoutait une adresse fixe a la carte reseau : le DHCP est coupe, la machine d'essai disparait (essai n. 6)
    $x = Join-Path $vieux 'RAPIDE-Imprimante.ps1'; [System.IO.File]::WriteAllText($x, ([System.IO.File]::ReadAllText($x).Replace('New-NetIPAddress -InterfaceIndex', 'throw "essai" ; New-NetIPAddress -InterfaceIndex')), (New-Object System.Text.UTF8Encoding $true))
    New-Item -ItemType Directory -Force -Path (Join-Path $env:APPDATA 'RapideHACCP') | Out-Null
    Set-Content (Join-Path $env:APPDATA 'RapideHACCP\imprimante.txt') ($port + '@19200') -Encoding UTF8
    $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'RAPIDE HACCP - Imprimante.lnk'
    $ws = New-Object -ComObject WScript.Shell; $s = $ws.CreateShortcut($lnk); $s.TargetPath = 'powershell.exe'; $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + $vieux + '\RAPIDE-Imprimante.ps1" -Auto'; $s.Save()
    $c = Caisse 60
    Start-Sleep 2
    Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $vieux + '\RAPIDE-Imprimante.ps1"'), '-Auto' -WindowStyle Hidden
    for ($i = 0; $i -lt 60; $i++) { Start-Sleep 1; try { $null = Invoke-RestMethod 'http://127.0.0.1:9180/status' -TimeoutSec 2; break } catch {} }
    Dit ''; Dit '=== AVANT : version 3.6, la caisse tient le port'
    Etat 'ancienne version'
    Etiquette 'etiquette avec la 3.6'
    if (-not $c.HasExited) { $c.WaitForExit(60000) | Out-Null }
}

# --- comme a AL MADINAH : l'imprimante 'RAPIDE Partage' (texte seulement) creee par la 3.4 est restee, par defaut ---
try {
    Start-Service Spooler -ErrorAction Stop
    Add-PrinterDriver -Name 'Generic / Text Only' -ErrorAction Stop
    Add-PrinterPort -Name 'RAPIDE_PARTAGE_9100' -PrinterHostAddress '127.0.0.1' -PortNumber 9100 -ErrorAction Stop
    Add-Printer -Name 'RAPIDE Partage' -DriverName 'Generic / Text Only' -PortName 'RAPIDE_PARTAGE_9100' -ErrorAction Stop
    $null = Get-CimInstance Win32_Printer -Filter "Name='RAPIDE Partage'" | Invoke-CimMethod -MethodName SetDefaultPrinter
} catch { Dit ("  RAPIDE Partage : " + $_.Exception.Message) }
Files 'avant le double-clic'

# --- le commercant double-clique ---
$c = Caisse 200 5000
Start-Sleep 3
Dit ("  la caisse : " + ((Get-Content $script:fl -ErrorAction SilentlyContinue | Select-Object -First 1)) + ", en marche : " + (-not $c.HasExited))
Lancer 'double-clic numero 1' (Join-Path $dl 'RAPIDE-Imprimante.bat') @('o', 'o', 'o', '', '', '')
Etat 'apres le double-clic'
Reseau 'apres le double-clic'
Files 'apres le double-clic'
Dit ("  ancien raccourci encore la : " + (Test-Path (Join-Path ([Environment]::GetFolderPath('Startup')) 'RAPIDE HACCP - Imprimante.lnk')))
foreach ($d in 'C:\ProgramData\RapideHACCP', 'C:\ProgramData\RapideHACCP\passerelle', 'C:\ProgramData\RapideHACCP\reglages') { (& icacls $d 2>&1) | Where-Object { $_.Trim() -and $_ -notmatch 'Successfully' } | ForEach-Object { Dit ("  droits : " + $_.Trim()) } }
Get-ChildItem 'C:\ProgramData\RapideHACCP' -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { Dit ("  fichier : " + $_.FullName + " " + $_.Length) }
foreach ($k in 'HKLM:\SOFTWARE\Policies\Google\Chrome\LocalNetworkAccessAllowedForUrls', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\LocalNetworkAccessAllowedForUrls') { if (Test-Path $k) { $g = Get-Item $k; Dit ("  navigateur : " + $k + " = " + (($g.GetValueNames() | ForEach-Object { $_ + ':' + $g.GetValue($_) }) -join ' ')) } else { Dit ("  navigateur : absent " + $k) } }
Etiquette 'etiquette 1 (la caisse tient le port)' 'neuve.bin'
Etiquette 'etiquette 2 (la caisse tient le port)'
Etiquette '3 etiquettes en un envoi (ancienne application web)' 'etiquettes3.bin'
Dit ("  caisse encore en marche : " + (-not $c.HasExited) + ", dernier evenement : " + (Get-Content $script:fl | Select-Object -Last 1) + ", erreurs : " + @(Get-Content $script:fl | Where-Object { $_ -match 'ERREUR|PLANTAGE' }).Count)
Get-Content 'C:\ProgramData\RapideHACCP\reglages\passerelle.log' -ErrorAction SilentlyContinue | Select-Object -Last 14 | ForEach-Object { Dit ("  journal : " + $_) }
if (-not $c.HasExited) { $c.Kill(); Start-Sleep 1 }

Dit ''; Dit '=== la caisse est fermee (port libre)'
Etiquette 'etiquette, port libre'
$c = Caisse 60 3000; Start-Sleep 2
Dit ("  la caisse rouvre son port juste apres : " + (Get-Content $script:fl | Select-Object -First 2 | Select-Object -Last 1))
Etiquette 'etiquette, caisse rouverte'

Dit ''; Dit '=== la passerelle est arretee de force : la tache la relance'
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'RAPIDE-Imprimante\.ps1' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
$t = Get-Date; $ok = $false
while (((Get-Date) - $t).TotalSeconds -lt 340) { Start-Sleep 5; try { $null = Invoke-RestMethod 'http://127.0.0.1:9180/status' -TimeoutSec 2; $ok = $true; break } catch {} }
Dit ("  revenue : {0} apres {1:0} s" -f $ok, ((Get-Date) - $t).TotalSeconds)
if (-not $c.HasExited) { $c.Kill() }

# --- le vrai Chrome : le site peut-il parler a la passerelle sans question ? ---
Dit ''; Dit '=== Chrome et la passerelle (question « reseau local »)'
function Chrome([string]$titre) {
    try {
        $drv = Start-Process -FilePath (Join-Path $env:CHROMEWEBDRIVER 'chromedriver.exe') -ArgumentList '--port=9515' -PassThru -WindowStyle Hidden; Start-Sleep 3
        $cap = '{"capabilities":{"alwaysMatch":{"goog:chromeOptions":{"args":["--no-first-run","--headless=new"]}}}}'
        $s = Invoke-RestMethod 'http://127.0.0.1:9515/session' -Method Post -Body $cap -ContentType 'application/json' -TimeoutSec 60; $id = $s.value.sessionId
        $u = "http://127.0.0.1:9515/session/$id"
        $null = Invoke-RestMethod "$u/url" -Method Post -Body '{"url":"https://app.rapidehaccp.fr/"}' -ContentType 'application/json' -TimeoutSec 60
        $js = 'const fin=arguments[arguments.length-1];(async()=>{let p={};for(const n of ["loopback-network","local-network-access"]){try{p[n]=(await navigator.permissions.query({name:n})).state}catch(e){p[n]="inconnu"}}const c=new AbortController();setTimeout(()=>c.abort(),6000);let r;try{const x=await fetch("http://127.0.0.1:9180/status",{signal:c.signal,mode:"cors",cache:"no-store",targetAddressSpace:"loopback"});r="repond "+(await x.text())}catch(e){r="refuse "+e.name+" "+e.message}fin(JSON.stringify({origine:location.origin,p,r}))})()'
        $r = Invoke-RestMethod "$u/execute/async" -Method Post -Body (@{ script = $js; args = @() } | ConvertTo-Json -Compress) -ContentType 'application/json' -TimeoutSec 60
        Dit ("  " + $titre + " : Chrome " + $s.value.capabilities.browserVersion + " " + $r.value)
        $null = Invoke-RestMethod $u -Method Delete -TimeoutSec 30
    } catch { Dit ("  " + $titre + " : essai impossible - " + $_.Exception.Message) } finally { try { $drv.Kill() } catch {} }
}
Chrome 'avec le reglage'

Lancer 'double-clic numero 2 (deja installee, caisse fermee)' (Join-Path $dl 'RAPIDE-Imprimante.bat') @('o', '', '', '')
Etat 'apres le 2e double-clic'

# --- Defender ---
$mp = 'C:\Program Files\Windows Defender\MpCmdRun.exe'
if (Test-Path $mp) { Dit ''; Dit '=== Windows Defender'; try { $m = Get-MpComputerStatus; Dit ("  signatures " + $m.AntivirusSignatureVersion + " du " + $m.AntivirusSignatureLastUpdated + ", temps reel " + $m.RealTimeProtectionEnabled) } catch {}; (& $mp -Scan -ScanType 3 -File $dl -DisableRemediation 2>&1) | ForEach-Object { if ("$_".Trim()) { Dit ("  " + $_) } } }

Lancer 'desinstaller' (Join-Path $dl 'Desinstaller-Imprimante.bat') @('o', '', '')
Etat 'apres la desinstallation'
foreach ($k in 'HKLM:\SOFTWARE\Policies\Google\Chrome\LocalNetworkAccessAllowedForUrls', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\LocalNetworkAccessAllowedForUrls', 'C:\ProgramData\RapideHACCP\passerelle', 'C:\ProgramData\RapideHACCP\reglages') { Dit ("  reste " + $k + " : " + (Test-Path $k)) }
Chrome 'sans la passerelle ni le reglage'

# --- un PC tout neuf (aucun reglage), la caisse tient le port ---
Remove-Item (Join-Path $env:APPDATA 'RapideHACCP') -Recurse -Force -ErrorAction SilentlyContinue
$c = Caisse 170 4000; Start-Sleep 3
Lancer 'PC neuf, double-clic' (Join-Path $dl 'RAPIDE-Imprimante.bat') @('o', '', '', '')
Etat 'apres le PC neuf'
Etiquette 'etiquette' 'neuve.bin'
Dit ("  caisse encore en marche : " + (-not $c.HasExited) + ", dernier evenement : " + (Get-Content $script:fl | Select-Object -Last 1) + ", erreurs : " + @(Get-Content $script:fl | Where-Object { $_ -match 'ERREUR|PLANTAGE' }).Count)
Lancer 'desinstaller (PC neuf)' (Join-Path $dl 'Desinstaller-Imprimante.bat') @('o', '', '')
if (-not $c.HasExited) { $c.Kill() }

# --- comme la personne : une vraie fenetre, un vrai clavier, des photos de l'ecran ---
Dit ''; Dit '=== vraie fenetre et vrai clavier'
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
function Photo([string]$nom) { try { $b = [System.Windows.Forms.SystemInformation]::VirtualScreen; $i = New-Object System.Drawing.Bitmap $b.Width, $b.Height; $g = [System.Drawing.Graphics]::FromImage($i); $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $i.Size); $i.Save((Join-Path $Sortie $nom), [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $i.Dispose() } catch { Dit ("  photo : " + $_.Exception.Message) } }
Remove-Item (Join-Path $env:APPDATA 'RapideHACCP') -Recurse -Force -ErrorAction SilentlyContinue
$c = Caisse 170 4000; Start-Sleep 3
# Windows prend d'abord la parole (fichier venu d'Internet) : on clique sur Executer, comme la personne.
# Ce premier Start-Process attend la reponse a l'avertissement : il part donc dans un autre PowerShell.
$bat = Join-Path $dl 'RAPIDE-Imprimante.bat'
$ordre = "Start-Process -FilePath '" + $bat + "' -WorkingDirectory '" + $dl + "'"
$f = Start-Process powershell -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-EncodedCommand', ([Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($ordre))) -PassThru
$ws = New-Object -ComObject WScript.Shell
Start-Sleep 8; Photo 'fenetre-0-avertissement.png'
Dit ("  avertissement de Windows : " + $ws.AppActivate('Open File - Security Warning')); Start-Sleep 1; $ws.SendKeys('%r')
Start-Sleep 18; Dit ("  fenetre du programme : " + $ws.AppActivate('RAPIDE HACCP - Passerelle')); Start-Sleep 1; Photo 'fenetre-1-question.png'
$ws.SendKeys('o~'); Start-Sleep 14; $null = $ws.AppActivate('RAPIDE HACCP - Passerelle'); Start-Sleep 1; Photo 'fenetre-2-pret.png'
Etat 'vraie fenetre'
Etiquette 'etiquette' 'compacte.bin'
$null = $ws.AppActivate('RAPIDE HACCP - Passerelle'); Start-Sleep 1; $ws.SendKeys('~'); Start-Sleep 2; $ws.SendKeys('~'); Start-Sleep 3
Dit ("  fenetre fermee : " + (-not $ws.AppActivate('RAPIDE HACCP - Passerelle')))
Lancer 'desinstaller (vraie fenetre)' (Join-Path $dl 'Desinstaller-Imprimante.bat') @('o', '', '')
if (-not $c.HasExited) { $c.Kill() }

# --- le kit « PC de la caisse » : installation, puis desinstallation ---
function Dialoguer([string]$titre, [string]$bat, [string[]]$reponses, [int]$calme = 6, [int]$maxS = 200) {
    # une reponse a la fois, quand le programme se tait depuis $calme secondes (il attend la personne)
    Dit ''; Dit ("=== " + $titre)
    $i = New-Object System.Diagnostics.ProcessStartInfo 'cmd.exe', ('/c ""' + $bat + '" 2>&1"')
    $i.UseShellExecute = $false; $i.RedirectStandardInput = $true; $i.RedirectStandardOutput = $true; $i.WorkingDirectory = $env:TEMP
    $p = [System.Diagnostics.Process]::Start($i); $tout = New-Object System.Text.StringBuilder; $buf = New-Object char[] 4096; $t = Get-Date; $bouge = Get-Date; $k = 0
    $lit = $p.StandardOutput.ReadAsync($buf, 0, 4096); $fin = $false
    while (((Get-Date) - $t).TotalSeconds -lt $maxS) {
        if ($lit.Wait(200)) { $n = $lit.Result; if ($n -le 0) { $fin = $true; break }; [void]$tout.Append($buf, 0, $n); $lit = $p.StandardOutput.ReadAsync($buf, 0, 4096); $bouge = Get-Date; continue }
        if ($p.HasExited) { $fin = $true; break }
        if (((Get-Date) - $bouge).TotalSeconds -ge $calme -and $k -lt $reponses.Count) { [void]$tout.Append("`n[reponse : " + $reponses[$k] + "]`n"); $p.StandardInput.WriteLine($reponses[$k]); $p.StandardInput.Flush(); $k++; $bouge = Get-Date }
    }
    if (-not $fin) { Dit "  !!! pas fini"; & taskkill /T /F /PID $p.Id | Out-Null }
    Dit ("  duree {0:0} s" -f ((Get-Date) - $t).TotalSeconds)
    $tout.ToString() -split "`r?`n" | ForEach-Object { if ($_.Trim()) { Dit ("  | " + $_) } }
}
$kit = Join-Path $env:USERPROFILE 'Downloads\RAPIDE-HACCP-Caisse'
New-Item -ItemType Directory -Force -Path (Join-Path $kit 'imprimante') | Out-Null
Copy-Item (Join-Path $racine 'kit\*') $kit -Force; Copy-Item (Join-Path $racine 'programme\*') (Join-Path $kit 'imprimante') -Force
Remove-Item (Join-Path $env:APPDATA 'RapideHACCP') -Recurse -Force -ErrorAction SilentlyContinue
$c = Caisse 170 4000; Start-Sleep 3
Dialoguer 'kit PC de la caisse, installation' (Join-Path $kit 'Installer.bat') @('n', 'n', 'o', 'o', '') 12
Etat 'apres le kit'
foreach ($d in 'Desktop', 'Startup') { Dit ("  raccourcis " + $d + " : " + (@(Get-ChildItem ([Environment]::GetFolderPath($d)) -Filter 'RAPIDE*.lnk' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ', ')) }
Etiquette 'etiquette' 'compacte.bin'
Dialoguer 'kit PC de la caisse, desinstallation' (Join-Path $env:LOCALAPPDATA 'RAPIDE HACCP\Desinstaller.bat') @('o', '') 8 90
Etat 'apres la desinstallation du kit'
Dit ("  reste le dossier : " + (Test-Path (Join-Path $env:LOCALAPPDATA 'RAPIDE HACCP')) + ", la tache : " + [bool](Get-ScheduledTask -TaskName 'RAPIDE HACCP - Imprimante' -ErrorAction SilentlyContinue))
if (-not $c.HasExited) { $c.Kill() }
Get-Process msedge, chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Files 'a la fin'
Remove-Item "$Sortie\*.exe" -Force -ErrorAction SilentlyContinue

# --- 2e adresse sur la carte reseau (imprimante Ethernet restee sur son adresse d'usine) : Internet doit rester ---
Dit ''; Dit '=== une 2e adresse sans couper Internet'
Start-Sleep 50      # les resultats deja ecrits sont a l'abri
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $dl 'RAPIDE-Imprimante.ps1'), [ref]$null, [ref]$null)
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and @('Add-AdresseEnPlus', 'Save-AdresseEnPlus', 'Invoke-Netsh', 'Get-Raison', 'ConvertTo-Ascii') -contains $n.Name }, $true)) { Invoke-Expression ($f.Extent.Text -replace '^function ', 'function global:') }
function global:Write-Journal([string]$t) { Dit ("  journal : " + $t) }
$carte = @(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' })[0].InterfaceIndex
try { Add-AdresseEnPlus $carte '192.168.123.250'; Dit '  adresse 192.168.123.250 ajoutee' } catch { Dit ("  refuse : " + $_.Exception.Message) }
Reseau 'avec la 2e adresse'
Save-AdresseEnPlus $carte '192.168.123.250'
Dit ("  gardee apres un redemarrage : " + (@(Get-NetIPAddress -PolicyStore PersistentStore -InterfaceIndex $carte -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.IPAddress + ' source ' + (-not $_.SkipAsSource) }) -join ', '))
$null = & ipconfig /renew 2>&1; Start-Sleep 3; Reseau 'apres renouvellement DHCP'
Dit ''; Dit 'FIN phase 2 (reste la carte reseau debranchee puis rebranchee)'
Start-Sleep 45
Restart-NetAdapter -Name (Get-NetAdapter -InterfaceIndex $carte).Name -Confirm:$false -ErrorAction SilentlyContinue
Start-Sleep 25
Reseau 'carte eteinte puis rallumee'
Remove-NetIPAddress -InterfaceIndex $carte -IPAddress '192.168.123.250' -Confirm:$false -ErrorAction SilentlyContinue
Start-Sleep 2; Reseau 'adresse retiree'
Dit 'FIN'
