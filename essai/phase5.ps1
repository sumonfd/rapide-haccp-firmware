# Essai du partage du port de la caisse sur un vrai Windows (com0com = cable serie virtuel).
param([string]$Sortie = 'sortie')
$ErrorActionPreference = 'Stop'
$ici = Split-Path $MyInvocation.MyCommand.Path -Parent
New-Item -ItemType Directory -Force -Path $Sortie | Out-Null
$Sortie = (Resolve-Path $Sortie).Path
$rap = Join-Path $Sortie 'phase5.txt'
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

# Le vrai pilote serie de Microsoft (serial.sys, celui de COM1 a la caisse), suspendu (« break ») pendant qu'une etiquette est en file.
function Modele([byte[]]$f, [int]$max) { $m = New-Object System.IO.MemoryStream; foreach ($e in [RapideTrame]::Etiquettes($f, $max, $true)) { foreach ($b in $e) { $m.Write($b, 0, $b.Length) }; break }; return ,$m.ToArray() }
$script:aFinir = $null
function Suivre($proc, [int]$maxS) {
    $t = Get-Date; $prochain = Get-Date
    while (-not $proc.HasExited -and ((Get-Date) - $t).TotalSeconds -lt $maxS) {
        $x = [RapidePort]::Attendue()
        if ($x) { Dit ("  apres l'attente : " + $x.Port + " " + $x.Statut + " " + $x.Raison + " " + $x.Faites + "/" + $x.Etiquettes + ", reste " + $x.Reste.Length); if ($x.Reste.Length) { $script:aFinir = @{ o = [byte[]]$x.Reste; b = $x.Bauds; n = 0 } } }
        if ($script:aFinir -and (Get-Date) -ge $prochain) {
            $f = [RapidePort]::Finir($vp, $script:aFinir.b, $script:aFinir.o); $script:aFinir.n++
            Dit ("  suite : " + $f.Statut + " " + $f.Raison + ", " + $f.Octets + "/" + $script:aFinir.o.Length + " octets " + $(if ($f.Partage) { 'par la caisse' } else { 'par le port libre' }) + ", essai " + $script:aFinir.n)
            if ($f.Statut -eq 'ok') { $script:aFinir = $null } elseif ($f.Octets -gt 0 -and $f.Octets -lt $script:aFinir.o.Length) { $script:aFinir.o = [byte[]]$script:aFinir.o[$f.Octets..($script:aFinir.o.Length - 1)] }
            $prochain = (Get-Date).AddSeconds(3)
        }
        Start-Sleep -Milliseconds 200
    }
}
$vp = @([System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object)[0]
Dit ("port : " + $vp + " " + [RapidePort]::NomNt($vp) + ", pilote " + (Get-CimInstance Win32_SystemDriver -Filter "Name='Serial'").PathName)
$m = Modele $etq 1000000; Dit ("taille de l'etiquette envoyee : " + $m.Length + " octets")
foreach ($c in @(@('caisse64', 'vraiferme'), @('caisse32', 'vraiferme'), @('caisse64', 'vraireprend'), @('caisse32', 'vraireprend'))) {
    Dit ''; Dit ("=== " + $vp + ' ' + $c[0] + ' ' + $c[1])
    $fl = Join-Path $Sortie ('vrai-' + $c[0] + '-' + $c[1] + '.caisse.txt')
    $pc = Start-Process -FilePath ("$Sortie\" + $c[0] + '.exe') -ArgumentList $vp, 19200, $c[1], 60, 25000, 4000, 'aucun', $fl -PassThru -NoNewWindow
    for ($i = 0; $i -lt 60 -and -not ((Test-Path $fl) -and (Get-Content $fl -Raw) -match 'ouvert'); $i++) { Start-Sleep -Milliseconds 250 }
    $r = [RapidePort]::Partager($vp, $etq)
    Dit ("  etiquette : " + $r.Statut + " " + $r.Raison + " " + $r.Faites + "/" + $r.Etiquettes + ", promise " + $r.Promis + ", " + $r.Octets + " octets, " + $r.MsTotal + " ms")
    Suivre $pc 90
    if (-not $pc.HasExited) { Dit '  !!! la caisse ne se ferme pas'; $pc.Kill() }
    while ($x = [RapidePort]::Attendue()) { Dit ("  apres l'attente : " + $x.Statut + " " + $x.Raison + " " + $x.Faites + "/" + $x.Etiquettes + ", reste " + $x.Reste.Length) }
    if ($script:aFinir) { Dit ("  !!! suite jamais partie : " + $script:aFinir.o.Length); $script:aFinir = $null }
    Get-Content $fl | ForEach-Object { Dit ("  caisse : " + $_) }
}
Remove-Item "$Sortie\*.exe" -Force
Dit ''; Dit 'FIN phase 5'
