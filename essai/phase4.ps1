# Essai du partage du port de la caisse sur un vrai Windows (com0com = cable serie virtuel).
param([string]$Sortie = 'sortie')
$ErrorActionPreference = 'Stop'
$ici = Split-Path $MyInvocation.MyCommand.Path -Parent
New-Item -ItemType Directory -Force -Path $Sortie | Out-Null
$Sortie = (Resolve-Path $Sortie).Path
$rap = Join-Path $Sortie 'phase4.txt'
function Dit([string]$t) { Write-Host $t; Add-Content -Path $rap -Value $t -Encoding UTF8 }
Set-Content -Path $rap -Value '' -Encoding UTF8
$os = Get-CimInstance Win32_OperatingSystem
Dit ("Windows : " + $os.Caption + " " + $os.Version + "   PowerShell " + $PSVersionTable.PSVersion + "   .NET " + [Environment]::Version)
Dit ("Ports avant : " + (([System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object) -join ', '))
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $csc /nologo /platform:x64 /out:"$Sortie\caisse64.exe" "$ici\Caisse.cs" | Out-Null
& $csc /nologo /platform:x86 /out:"$Sortie\caisse32.exe" "$ici\Caisse.cs" | Out-Null
& $csc /nologo /platform:x64 /out:"$Sortie\imprimante.exe" "$ici\Imprimante.cs" | Out-Null
Add-Type -Path "$ici\RapidePort.cs"
$etq = [System.IO.File]::ReadAllBytes("$ici\etiquette.bin")
$etq3 = [System.IO.File]::ReadAllBytes("$ici\etiquettes3.bin")

# ============ 2. com0com = cable serie virtuel : on relit ce que l'imprimante recoit ============
$c0c = Join-Path $env:RUNNER_TEMP 'com0com'
New-Item -ItemType Directory -Force -Path $c0c | Out-Null
$exe = ''
foreach ($u in @('https://sourceforge.net/projects/com0com/files/com0com/2.2.2.0/com0com-2.2.2.0-x64-fre-signed.zip/download','https://sourceforge.net/projects/com0com/files/com0com/3.0.0.0/com0com-3.0.0.0-i386-and-x64-signed.zip/download')) {
    try {
        $z = Join-Path $c0c ([guid]::NewGuid().ToString('N') + '.zip')
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $u -OutFile $z -UserAgent 'Wget/1.21.4' -UseBasicParsing -TimeoutSec 120
        $d = $z -replace '\.zip$', ''
        Expand-Archive -Path $z -DestinationPath $d -Force
        $inst = @(Get-ChildItem $d -Recurse -Filter '*.exe' | Where-Object { $_.Name -notmatch 'x86' })[0].FullName
        $f = Join-Path $d 'fichiers'
        & 7z x $inst ("-o" + $f) -y | Out-Null
        Dit ("com0com : " + $u.Split('/')[-2] + " : " + ((Get-ChildItem $f -Recurse -File | ForEach-Object { $_.FullName.Substring($f.Length) }) -join ' | '))
        $e = @(Get-ChildItem $f -Recurse -Filter 'setupc.exe')
        if (-not $e.Count) { continue }
        $exe = $e[0].FullName
        foreach ($x in Get-ChildItem $f -Include '*.cat','*.sys' -Recurse) { $s = Get-AuthenticodeSignature $x.FullName; Dit ("  " + $x.Name + " : " + $s.Status + " / " + $s.SignerCertificate.Subject + " / valable jusqu'au " + $s.SignerCertificate.NotAfter)
            if ($s.SignerCertificate) { $st = New-Object System.Security.Cryptography.X509Certificates.X509Store 'TrustedPublisher','LocalMachine'; $st.Open('ReadWrite'); $st.Add($s.SignerCertificate); $st.Close() } }
        $ps = Start-Process -FilePath $exe -ArgumentList '--silent', 'install', 'PortName=COM31,EmuBR=yes', 'PortName=COM32,EmuBR=yes' -WorkingDirectory (Split-Path $exe -Parent) -PassThru -NoNewWindow -RedirectStandardOutput "$Sortie\setupc.txt" -RedirectStandardError "$Sortie\setupc.err.txt"
        if (-not $ps.WaitForExit(120000)) { Dit '    setupc ne rend pas la main (fenetre de Windows ?)'; & taskkill /T /F /PID $ps.Id | Out-Null } else { Dit ("    setupc : code " + $ps.ExitCode) }
        foreach ($q in @("$Sortie\setupc.txt", "$Sortie\setupc.err.txt")) { Get-Content $q -ErrorAction SilentlyContinue | ForEach-Object { if ($_.Trim()) { Dit ("    " + $_) } } }
        Start-Sleep 5
        Dit ("  ports : " + ([System.IO.Ports.SerialPort]::GetPortNames() -join ', '))
        Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'com0com|COM3[12]' -or $_.InstanceId -match 'COM0COM' } | ForEach-Object { Dit ("  " + $_.Status + " " + $_.Class + " " + $_.FriendlyName + " " + $_.InstanceId + " probleme " + $_.Problem) }
        $ok = $false; try { $sp = New-Object System.IO.Ports.SerialPort 'COM31', 19200; $sp.Open(); $sp.Close(); $ok = $true } catch { Dit ("  ouverture COM31 : " + $_.Exception.Message) }
        if ($ok) { break }
        $exe = ''
    } catch { Dit ("  echec : " + $_.Exception.Message); $exe = '' }
}
if (-not $exe) { Dit 'com0com ne marche pas ici'; Remove-Item "$Sortie\*.exe" -Force -ErrorAction SilentlyContinue; Dit 'FIN phase 4'; exit 3 }
$A = 'COM31'; $B = 'COM32'
Dit ("nom Windows de " + $A + " : " + [RapidePort]::NomNt($A))

function Compter([string]$f, [byte[]]$modele) {
    # etiquettes intactes (memes octets a la suite) et tickets de caisse entiers
    $o = [System.IO.File]::ReadAllBytes($f); $t = [System.Text.Encoding]::GetEncoding(28591).GetString($o); $m = [System.Text.Encoding]::GetEncoding(28591).GetString($modele)
    # les questions d'etat de la caisse (DLE EOT 1) passent entre deux envois : elles ne font pas partie de l'etiquette
    $dle = [string][char]0x10 + [char]4 + [char]1; $t = $t.Replace($dle, ''); $m = $m.Replace($dle, '')
    $n = 0; $i = $t.IndexOf($m, [StringComparison]::Ordinal); while ($i -ge 0) { $n++; $i = $t.IndexOf($m, $i + $m.Length, [StringComparison]::Ordinal) }
    $k = [regex]::Matches($t, 'TICKET CAISSE (\d+)\n\x1ba\x00(?:article [^\n]*\n){12}FIN TICKET \1\n\x1bp\x00\x19\xFA\x1bd\x04\x1dVA\x03').Count
    return ("recu {0} octets, etiquettes intactes {1}, tickets de caisse entiers {2}, debuts de ticket {3}" -f $o.Length, $n, $k, [regex]::Matches($t, 'TICKET CAISSE').Count)
}
function Modele([byte[]]$f, [int]$max) { $m = New-Object System.IO.MemoryStream; foreach ($e in [RapideTrame]::Etiquettes($f, $max, $true)) { foreach ($b in $e) { $m.Write($b, 0, $b.Length) }; break }; return ,$m.ToArray() }

# Comme la passerelle (Complete-Images) : une etiquette arretee parce que la caisse ferme son port est terminee des que possible.
$script:aFinir = $null
function Suivre($proc, [int]$maxS) {
    $t = Get-Date; $prochain = Get-Date
    while (-not $proc.HasExited -and ((Get-Date) - $t).TotalSeconds -lt $maxS) {
        $x = [RapidePort]::Attendue()
        if ($x) {
            Dit ("  apres l'attente : " + $x.Port + " " + $x.Statut + " " + $x.Raison + " " + $x.Faites + "/" + $x.Etiquettes + ", reste " + $x.Reste.Length)
            if ($x.Reste.Length) { $script:aFinir = @{ o = [byte[]]$x.Reste; b = $x.Bauds; t = (Get-Date); n = 0 } }
        }
        if ($script:aFinir -and (Get-Date) -ge $prochain) {
            $f = [RapidePort]::Finir($A, $script:aFinir.b, $script:aFinir.o); $script:aFinir.n++
            if ($f.Statut -eq 'ok') { Dit ("  suite envoyee : " + $script:aFinir.o.Length + " octets " + $(if ($f.Partage) { 'par la caisse' } else { 'par le port libre' }) + " en " + $f.MsTotal + " ms, essai " + $script:aFinir.n + ", " + [int]((Get-Date) - $script:aFinir.t).TotalSeconds + " s apres l'arret"); $script:aFinir = $null }
            elseif ($f.Octets -gt 0 -and $f.Octets -lt $script:aFinir.o.Length) { Dit ("  suite, un bout : " + $f.Octets + " octets, " + $f.Statut + " " + $f.Raison); $script:aFinir.o = [byte[]]$script:aFinir.o[$f.Octets..($script:aFinir.o.Length - 1)] }
            $prochain = (Get-Date).AddSeconds(3)
        }
        Start-Sleep -Milliseconds 200
    }
}

function Essai([string]$nom, [string]$prog, [int]$baud, [string]$mode, [int]$delai, [string]$flux, [int]$nb, [int]$duree, [int]$periode, [int]$papier = 0, [int]$revient = 0, [byte[]]$etiq = $etq) {
    Dit ''; Dit ("=== " + $nom)
    $fi = Join-Path $Sortie ($nom + '.recu'); $fl = Join-Path $Sortie ($nom + '.caisse.txt')
    $pi = Start-Process -FilePath "$Sortie\imprimante.exe" -ArgumentList $B, $baud, $fi, ($duree + [int]($periode / 1000) + 25), $papier, $revient -PassThru -NoNewWindow -RedirectStandardOutput "$Sortie\$nom.impr.txt"
    Start-Sleep -Milliseconds 700
    $pc = Start-Process -FilePath "$Sortie\$prog.exe" -ArgumentList $A, $baud, $mode, $duree, $periode, $delai, $flux, $fl -PassThru -NoNewWindow
    Start-Sleep -Milliseconds 2500
    $d = [RapidePort]::Direct($A, $baud, [byte[]](0x1B, 0x61, 0)); Dit ("  ouverture directe : " + $d.Statut + " " + $d.Raison)
    $v = [RapidePort]::Voir($A); Dit ("  qui garde le port : " + $v.Statut + " " + $v.Raison + " | " + $v.Programme + " (" + $v.Pid + " attendu " + $pc.Id + ") " + $v.Bauds + " bauds " + $v.Bits + " bits, delai " + $v.DelaiMs + " ms, trouve en " + $v.MsRecherche + " ms, refuses : " + $v.Refuses)
    for ($i = 1; $i -le $nb; $i++) {
        $r = [RapidePort]::Partager($A, $etiq)
        Dit ("  etiquette {0} : {1} {2} | {3}/{4} faites, {5} octets, recherche {6} ms, total {7} ms, reste a finir {8}, compteur {9}{10}" -f $i, $r.Statut, $r.Raison, $r.Faites, $r.Etiquettes, $r.Octets, $r.MsRecherche, $r.MsTotal, $r.Reste.Length, $r.Compteur, $(if ($r.Promis) { ', PROMISE (sortira toute seule)' } else { '' }))
    }
    Suivre $pc ($duree + 30)
    if (-not $pc.HasExited) { Dit '  !!! la caisse ne se ferme pas'; $pc.Kill() } else { Dit ("  caisse : code de sortie " + $pc.ExitCode) }
    Start-Sleep 2; Suivre $pi 90; if (-not $pi.HasExited) { $pi.Kill() }
    while ($x = [RapidePort]::Attendue()) { Dit ("  apres l'attente : " + $x.Port + " " + $x.Statut + " " + $x.Raison + " " + $x.Faites + "/" + $x.Etiquettes + ", reste " + $x.Reste.Length) }
    if ($script:aFinir) { Dit ("  !!! suite jamais partie : " + $script:aFinir.o.Length + " octets"); $script:aFinir = $null }
    $l = @(Get-Content $fl); $l | Where-Object { $_ -match 'ferme en|rouvert|bloquee|^\s*\d+ questions' } | Select-Object -First 6 | ForEach-Object { Dit ("  caisse : " + $_) }
    Dit ("  caisse : " + ($l | Select-Object -Last 1)); $er = @($l | Where-Object { $_ -match 'ERREUR|PLANTAGE|recu|lecture' }); Dit ("  caisse, lignes a regarder : " + $er.Count + " " + (($er | Select-Object -First 4) -join ' / '))
    $max = 1000000; Dit ("  imprimante : " + (Compter $fi (Modele $etiq $max)))
    Move-Item $fi (Join-Path $Sortie ($nom + '.flux')) -Force
}
$neuve = [System.IO.File]::ReadAllBytes((Join-Path $ici 'neuve.bin'))        # etiquette de la nouvelle application web
$compacte = [System.IO.File]::ReadAllBytes((Join-Path $ici 'compacte.bin'))
Essai 'ferme-rouvre'    'caisse64' 19200 'rouvre' 0 'cts'   1 95  20000 9000 45000
Essai 'ferme-quitte'    'caisse32' 19200 'quitte' 0 'cts'   1 80  20000 9000 45000
Essai 'ferme-usb'       'caisse32' 19200 'quitte' 0 'aucun' 1 80  20000 9000 45000
Essai 'ferme-usb-rouvre' 'caisse64' 19200 'rouvre' 0 'aucun' 1 95 20000 9000 45000
Essai 'sync-2min'       'caisse32' 19200 'sync'   0 'cts'   1 240 900000 9000 200000
Dit ''; Dit '=== tuee-relancee : caisse arretee de force pendant que l''etiquette attend, relancee 2 s apres'
$fi = Join-Path $Sortie 'tuee-relancee.recu'
$pi = Start-Process -FilePath "$Sortie\imprimante.exe" -ArgumentList $B, 19200, $fi, 140, 9000, 45000 -PassThru -NoNewWindow -RedirectStandardOutput "$Sortie\tuee.txt"
$pc = Start-Process -FilePath "$Sortie\caisse64.exe" -ArgumentList $A, 19200, 'net', 90, 60000, 0, 'cts', "$Sortie\tuee-1.caisse.txt" -PassThru -NoNewWindow
Start-Sleep 2
$r = [RapidePort]::Partager($A, $etq); Dit ("  etiquette : " + $r.Statut + " " + $r.Raison + ", promise " + $r.Promis + ", " + $r.MsTotal + " ms")
Start-Sleep 3
$pc.Kill(); Start-Sleep 2
$pc = Start-Process -FilePath "$Sortie\caisse64.exe" -ArgumentList $A, 19200, 'net', 60, 45000, 0, 'cts', "$Sortie\tuee-2.caisse.txt" -PassThru -NoNewWindow
Suivre $pc 110; if (-not $pc.HasExited) { Dit '  !!! la caisse ne se ferme pas'; $pc.Kill() }; Suivre $pi 110; Start-Sleep 2
if ($script:aFinir) { Dit ("  !!! suite jamais partie : " + $script:aFinir.o.Length + " octets"); $script:aFinir = $null }
Dit ("  imprimante : " + (Compter $fi (Modele $etq 1000000))); foreach ($k in 1, 2) { Get-Content "$Sortie\tuee-$k.caisse.txt" | ForEach-Object { Dit ("  caisse " + $k + " : " + $_) } }
Move-Item $fi (Join-Path $Sortie 'tuee-relancee.flux') -Force
Remove-Item "$Sortie\*.exe" -Force
Dit ''; Dit 'FIN phase 4'
