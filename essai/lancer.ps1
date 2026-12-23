# Lance un script d'essai et range ses resultats toutes les 40 s (on voit ou il en est, et une image de l'ecran).
param([string]$Script, [string]$Os, [int]$MaxMin = 34)
$ErrorActionPreference = 'Continue'
$ici = Split-Path $MyInvocation.MyCommand.Path -Parent
$sortie = Join-Path $env:GITHUB_WORKSPACE 'sortie'
New-Item -ItemType Directory -Force -Path $sortie | Out-Null
Set-Content (Join-Path $sortie 'commit.txt') $env:GITHUB_SHA
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
function Photo([string]$f) { try { $b = [System.Windows.Forms.SystemInformation]::VirtualScreen; $i = New-Object System.Drawing.Bitmap $b.Width, $b.Height; $g = [System.Drawing.Graphics]::FromImage($i); $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $i.Size); $i.Save($f, [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $i.Dispose() } catch { Set-Content ($f + '.txt') $_.Exception.Message } }
$p = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $ici $Script), '-Sortie', $sortie -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $sortie 'console.txt') -RedirectStandardError (Join-Path $sortie 'erreurs.txt')
$t = Get-Date; $n = 0
while (-not $p.HasExited -and ((Get-Date) - $t).TotalMinutes -lt $MaxMin) {
    for ($i = 0; $i -lt 40 -and -not $p.HasExited; $i++) { Start-Sleep 1 }
    $n++; Photo (Join-Path $sortie 'ecran.png')
    & bash ($ici.Replace('\', '/') + '/pousser.sh') $Os $sortie.Replace('\', '/') $n
}
if (-not $p.HasExited) { Add-Content (Join-Path $sortie 'console.txt') 'ARRET : trop long'; & taskkill /T /F /PID $p.Id | Out-Null }
Set-Content (Join-Path $sortie 'fini.txt') ("code " + $p.ExitCode + " en " + [int]((Get-Date) - $t).TotalSeconds + " s")
& bash ($ici.Replace('\', '/') + '/pousser.sh') $Os $sortie.Replace('\', '/') 'fin'
exit 0
