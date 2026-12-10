# Draws the app icon (the same design as make_icon.swift) and writes a Windows .ico holding
# 16-256 px images. Used by build_windows.ps1.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\make_icon.ps1 -Out build\PlasmaCutCam.ico [-Png icon.png]
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Png
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$Out = [System.IO.Path]::GetFullPath($Out)
foreach ($f in @($Out, $Png)) {
    if ($f) { $dir = Split-Path -Parent ([System.IO.Path]::GetFullPath($f)); if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null } }
}

function C([double]$r, [double]$g, [double]$b, [double]$a = 1) {
    [System.Drawing.Color]::FromArgb([int]($a * 255), [int]($r * 255), [int]($g * 255), [int]($b * 255))
}
function Brush($color) { New-Object System.Drawing.SolidBrush $color }
function Pen($color, [float]$width) {
    $p = New-Object System.Drawing.Pen $color, $width
    $p.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    $p
}

# Drawn on a 1024 canvas. make_icon.swift draws with y up; the coordinates here are flipped (y down).
$S = 1024
$big = New-Object System.Drawing.Bitmap $S, $S, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($big)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)

# rounded square background with a dark gradient
$bg = New-Object System.Drawing.Drawing2D.GraphicsPath
$x = 100; $w = $S - 200; $d = 360
$bg.AddArc($x, $x, $d, $d, 180, 90)
$bg.AddArc($x + $w - $d, $x, $d, $d, 270, 90)
$bg.AddArc($x + $w - $d, $x + $w - $d, $d, $d, 0, 90)
$bg.AddArc($x, $x + $w - $d, $d, $d, 90, 90)
$bg.CloseFigure()
$rect = New-Object System.Drawing.RectangleF $x, $x, $w, $w
$grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, (C 0.16 0.18 0.22), (C 0.07 0.08 0.1), ([System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
$g.FillPath($grad, $bg)
$g.SetClip($bg)

# steel plate
$g.FillRectangle((Brush (C 0.55 0.58 0.62)), 190, 434, 644, 360)

# cut part outline (gear-like) in glowing orange
$cx = 512; $cy = 614
$teeth = 10
$pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
for ($k = 0; $k -lt $teeth * 2; $k++) {
    $r = if ($k % 2 -eq 0) { 150.0 } else { 118.0 }
    $a = $k * [Math]::PI / $teeth
    $pts.Add((New-Object System.Drawing.PointF ([float]($cx + $r * [Math]::Cos($a))), ([float]($cy - $r * [Math]::Sin($a)))))
}
$gear = New-Object System.Drawing.Drawing2D.GraphicsPath   # alternate fill: the centre hole stays open
$gear.AddPolygon($pts.ToArray())
$gear.AddEllipse($cx - 45, $cy - 45, 90, 90)
$g.FillPath((Brush (C 0.2 0.22 0.25)), $gear)
for ($k = 8; $k -ge 1; $k--) { $g.DrawPath((Pen (C 1 0.5 0 0.07) (14 + 7 * $k)), $gear) }   # glow
$g.DrawPath((Pen (C 1 0.55 0.1) 14), $gear)

# torch
$tx = $cx + 150; $ty = $cy
$steel = Brush (C 0.85 0.87 0.9)
$g.FillRectangle($steel, $tx - 34, $ty - 390, 68, 300)
$nozzle = [System.Drawing.PointF[]]@(
    (New-Object System.Drawing.PointF ($tx - 34), ($ty - 90)),
    (New-Object System.Drawing.PointF ($tx + 34), ($ty - 90)),
    (New-Object System.Drawing.PointF $tx, ($ty - 20)))
$g.FillPolygon($steel, $nozzle)

# arc spark
for ($k = 10; $k -ge 1; $k--) {
    $r = 22 + 4 * $k
    $g.FillEllipse((Brush (C 0.6 0.85 1 0.07)), $tx - $r, $ty - $r, 2 * $r, 2 * $r)
}
$g.FillEllipse((Brush (C 0.85 0.95 1)), $tx - 22, $ty - 22, 44, 44)
$g.Dispose()

if ($Png) { $big.Save([System.IO.Path]::GetFullPath($Png), [System.Drawing.Imaging.ImageFormat]::Png) }

# Windows icons use less padding than macOS ones: crop to the background plus a small margin.
$src = New-Object System.Drawing.Rectangle 64, 64, 896, 896
$images = @()
foreach ($size in 256, 128, 64, 48, 32, 24, 16) {
    $bmp = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $gs = [System.Drawing.Graphics]::FromImage($bmp)
    $gs.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $gs.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $gs.DrawImage($big, (New-Object System.Drawing.Rectangle 0, 0, $size, $size), $src, [System.Drawing.GraphicsUnit]::Pixel)
    $gs.Dispose()
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $images += , @{ Size = $size; Bytes = $ms.ToArray() }
}
$big.Dispose()

# .ico: header, directory, then PNG-compressed images (supported since Windows Vista)
$fs = [System.IO.File]::Create($Out)
$bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]$images.Count)
$offset = 6 + 16 * $images.Count
foreach ($im in $images) {
    $b = if ($im.Size -ge 256) { 0 } else { $im.Size }
    $bw.Write([byte]$b); $bw.Write([byte]$b); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([UInt16]1); $bw.Write([UInt16]32)
    $bw.Write([UInt32]$im.Bytes.Length); $bw.Write([UInt32]$offset)
    $offset += $im.Bytes.Length
}
foreach ($im in $images) { $bw.Write([byte[]]$im.Bytes) }
$bw.Close()
Write-Host "Wrote $Out"
