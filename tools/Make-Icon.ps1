<#
.SYNOPSIS
    Draws Audiobook Shelf's icon: white headphones round an open book, on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Audiobook-Shelf.ico (16, 20, 24, 32, 40, 48, 64 and 256 pixels, each drawn at its own size so
    small ones stay sharp) and assets\Audiobook-Shelf.png (256 pixels, for the README and About box). The tile
    fills the whole square, so the taskbar icon is full size and solid. Run it again with -Colour when the app's
    colour changes ($script:AccentColour in src\Audiobook-Shelf.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#5F8A68'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#5F8A68',
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    if ($R -le 0.5) { $p.AddRectangle((New-Object Drawing.RectangleF $X, $Y, $W, $H)); return $p }
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $s = [single]$Size
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top  = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 30), [Math]::Min(255, $base.G + 30), [Math]::Min(255, $base.B + 30))
    $dark = [Drawing.Color]::FromArgb(255, [int]($base.R * 0.6), [int]($base.G * 0.6), [int]($base.B * 0.6))
    $small = $Size -le 24

    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($small) { $s * 0.16 } else { $s * 0.2 }
    $tile = New-RoundRect 0 0 $s $s $r
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $s, $s), $top, $base, 90.0
    $g.FillPath($brush, $tile)

    # The headphones' band: a thick white arc over the top.
    $band = if ($small) { [Math]::Max(1.6, $s * 0.11) } else { $s * 0.075 }
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]$band)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $cx = $s * 0.5; $cy = $s * 0.5; $rad = $s * 0.33
    if ($small) { $cy = $s * 0.52; $rad = $s * 0.34 }
    $g.DrawArc($pen, [single]($cx - $rad), [single]($cy - $rad), [single](2 * $rad), [single](2 * $rad), 180, 180)

    # The ear cups: white rounded blocks at each end of the band.
    $cw = $s * 0.17; $ch = $s * 0.30; $cyTop = $cy - $s * 0.04
    if ($small) { $cw = $s * 0.22; $ch = $s * 0.34; $cyTop = $cy - $s * 0.06 }
    $cr = [single]([Math]::Max(0.5, $cw * 0.35))
    $g.FillPath([Drawing.Brushes]::White, (New-RoundRect ([single]($cx - $rad - $cw / 2)) ([single]$cyTop) ([single]$cw) ([single]$ch) $cr))
    $g.FillPath([Drawing.Brushes]::White, (New-RoundRect ([single]($cx + $rad - $cw / 2)) ([single]$cyTop) ([single]$cw) ([single]$ch) $cr))

    # The open book between the cups: two white pages with a dark spine.
    if ($small) {
        $bx = $s * 0.34; $bw = $s * 0.32; $by = $s * 0.50; $bh = $s * 0.30
        $g.FillRectangle([Drawing.Brushes]::White, [single]$bx, [single]$by, [single]$bw, [single]$bh)
        if ($Size -ge 20) { $g.FillRectangle((New-Object Drawing.SolidBrush $dark), [single]($cx - 0.5), [single]$by, [single]1, [single]$bh) }
    } else {
        $bx = $s * 0.315; $bw = $s * 0.37; $by = $s * 0.50; $bh = $s * 0.29; $dip = $s * 0.035
        $left = New-Object Drawing.Drawing2D.GraphicsPath
        $left.AddLines([Drawing.PointF[]]@(
                (New-Object Drawing.PointF ([single]$bx), ([single]$by)),
                (New-Object Drawing.PointF ([single]($cx - $s * 0.01)), ([single]($by + $dip))),
                (New-Object Drawing.PointF ([single]($cx - $s * 0.01)), ([single]($by + $bh + $dip))),
                (New-Object Drawing.PointF ([single]$bx), ([single]($by + $bh)))))
        $left.CloseFigure()
        $right = New-Object Drawing.Drawing2D.GraphicsPath
        $right.AddLines([Drawing.PointF[]]@(
                (New-Object Drawing.PointF ([single]($bx + $bw)), ([single]$by)),
                (New-Object Drawing.PointF ([single]($cx + $s * 0.01)), ([single]($by + $dip))),
                (New-Object Drawing.PointF ([single]($cx + $s * 0.01)), ([single]($by + $bh + $dip))),
                (New-Object Drawing.PointF ([single]($bx + $bw)), ([single]($by + $bh)))))
        $right.CloseFigure()
        $g.FillPath([Drawing.Brushes]::White, $left); $g.FillPath([Drawing.Brushes]::White, $right)
        # Lines of writing on the pages, in the dark shade.
        if ($Size -ge 40) {
            $lp = New-Object Drawing.Pen $dark, ([single][Math]::Max(1, $s * 0.014))
            for ($i = 1; $i -le 3; $i++) {
                $ly = $by + $bh * (0.22 + 0.22 * ($i - 1))
                $g.DrawLine($lp, [single]($bx + $s * 0.035), [single]($ly + $dip * 0.3), [single]($cx - $s * 0.04), [single]($ly + $dip * 0.9))
                $g.DrawLine($lp, [single]($cx + $s * 0.04), [single]($ly + $dip * 0.9), [single]($bx + $bw - $s * 0.035), [single]($ly + $dip * 0.3))
            }
        }
    }
    $g.Dispose()
    return $bmp
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$pngs = foreach ($sz in $sizes) {
    $img = New-IconImage $sz
    $ms = New-Object IO.MemoryStream
    $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    if ($sz -eq 256) { $img.Save((Join-Path $OutDir 'Audiobook-Shelf.png'), [Drawing.Imaging.ImageFormat]::Png) }
    $img.Dispose()
    , $ms.ToArray()
}
# An .ico with a PNG for every size (Windows Vista and later read these).
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $pngs[$i].Length
    $bw.Write([byte]($sz % 256)); $bw.Write([byte]($sz % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($pn in $pngs) { $bw.Write($pn) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'Audiobook-Shelf.ico'), $out.ToArray())
Write-Output "Audiobook-Shelf.ico ($($sizes -join ', ') px) and Audiobook-Shelf.png in $OutDir, colour $Colour"
