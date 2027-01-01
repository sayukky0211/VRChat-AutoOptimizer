#Requires -Version 5.1
<#
.SYNOPSIS
    Builds dist\VRChatAutoOptimizer.exe (and, with -Zip, the release ZIP).

.DESCRIPTION
    Uses the C# compiler that ships with Windows (.NET Framework 4.x csc.exe), so nothing is downloaded.
    Everything under src\ is embedded into the exe; the launcher (launcher\Launcher.cs) extracts it to
    %LOCALAPPDATA%\VRChatAutoOptimizer\app and runs it with Windows PowerShell.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File build\Build-Exe.ps1 -Zip
#>
[CmdletBinding()]
param(
    [string]$OutDir,
    [switch]$Zip
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $root 'dist' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$objDir = Join-Path $OutDir 'obj'
New-Item -ItemType Directory -Force -Path $objDir | Out-Null

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'csc.exe (.NET Framework 4.x) was not found.' }

$source = Join-Path $root 'launcher\Launcher.cs'
$m = [regex]::Match((Get-Content -Raw $source), 'Version = "(\d+\.\d+\.\d+)\.\d+"')
if (-not $m.Success) { throw 'Version constant not found in Launcher.cs.' }
$version = $m.Groups[1].Value

# --- icon: drawn here so the repository holds no binary files ---------------------------------
function New-IconPng {
    param([int]$Size)
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.Clear([System.Drawing.Color]::Transparent)
    $r = [single]($Size * 0.22)
    $w = [single]($Size - 1)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $r, $r, 180, 90)
    $path.AddArc($w - $r, 0, $r, $r, 270, 90)
    $path.AddArc($w - $r, $w - $r, $r, $r, 0, 90)
    $path.AddArc(0, $w - $r, $r, $r, 90, 90)
    $path.CloseFigure()
    $rect = New-Object System.Drawing.RectangleF 0, 0, $Size, $Size
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::FromArgb(255, 32, 178, 170)), ([System.Drawing.Color]::FromArgb(255, 48, 84, 200)), 45.0
    $g.FillPath($brush, $path)
    $font = New-Object System.Drawing.Font 'Segoe UI', ([single]($Size * 0.42)), ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
    $fmt = New-Object System.Drawing.StringFormat
    $fmt.Alignment = 'Center'
    $fmt.LineAlignment = 'Center'
    $g.DrawString('VR', $font, [System.Drawing.Brushes]::White, $rect, $fmt)
    $g.Dispose()
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    return , $ms.ToArray()
}

$icoPath = Join-Path $objDir 'app.ico'
$sizes = @(16, 24, 32, 48, 256)
$pngs = @(foreach ($s in $sizes) { , (New-IconPng -Size $s) })
$fs = [System.IO.File]::Create($icoPath)
$bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset)
    $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write([byte[]]$p) }
$bw.Dispose()

# --- compile -----------------------------------------------------------------------------------
$srcDir = Join-Path $root 'src'
$cscArgs = @('/nologo', '/target:exe', '/platform:anycpu', '/optimize+', '/codepage:65001',
    "/win32icon:$icoPath", "/out:$(Join-Path $OutDir 'VRChatAutoOptimizer.exe')")
foreach ($f in Get-ChildItem -Path $srcDir -Recurse -File) {
    $rel = $f.FullName.Substring($srcDir.Length + 1).Replace('\', '/')
    $cscArgs += "/resource:$($f.FullName),app/$rel"
}
$cscArgs += $source
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "csc.exe failed with exit code $LASTEXITCODE" }
$exe = Join-Path $OutDir 'VRChatAutoOptimizer.exe'
Write-Host "Built $exe (v$version)"

# --- release ZIP -------------------------------------------------------------------------------
if ($Zip) {
    $stage = Join-Path $objDir "VRChat-AutoOptimizer-v$version"
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    New-Item -ItemType Directory -Path $stage | Out-Null
    Copy-Item $exe $stage
    foreach ($item in 'src', 'docs', 'Start-Optimizer.bat', 'Scan-Only.bat', 'Restore-Settings.bat', 'README.md', 'LICENSE', 'CHANGELOG.md') {
        Copy-Item -Recurse (Join-Path $root $item) $stage
    }
    $zipPath = Join-Path $OutDir "VRChat-AutoOptimizer-v$version.zip"
    if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
    Compress-Archive -Path $stage -DestinationPath $zipPath
    Write-Host "Built $zipPath"
}

foreach ($x in Get-ChildItem -Path $OutDir -File | Where-Object { $_.Extension -in '.exe', '.zip' }) {
    Write-Host ('SHA256 {0}  {1}' -f (Get-FileHash $x.FullName -Algorithm SHA256).Hash, $x.Name)
}
