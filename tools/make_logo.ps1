# Draws the OzoneUV logo (OzoneUV_Logo.svg) with GDI+ and writes
#   assets/logo_256.png  - shown inside the GUI and set as the window icon
#   assets/OzoneUV.ico   - the program's icon (16-256 px), compiled into the exe
#                          through assets/OzoneUV.rc
# Run again whenever the logo changes:  powershell -File tools\make_logo.ps1
#
# The SVG is text in the "Myanmar Text" font (part of Windows) plus two dots.
# Its transforms, worked out into the 1000 x 1000 canvas:
#   "o":  font size 373.511 x 5.01589 = 1873.5 px, baseline at (-48.88, 968.4)
#   "UV": font size 12.46 x 33.1549 = 413.1 px, baseline at (214.4, 642.3)
#   dots: radius 33.054 at (355.29, 568.79) and (627.35, 386.0)
#   colour: rgb(255, 158, 88)

Add-Type -AssemblyName System.Drawing
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$assets = Join-Path $root "assets"
New-Item -ItemType Directory -Force $assets | Out-Null

$S = 1000
$big = New-Object System.Drawing.Bitmap($S, $S, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($big)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)
$brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 255, 158, 88))
$family = New-Object System.Drawing.FontFamily("Myanmar Text")
$style = [System.Drawing.FontStyle]::Regular
$ascent = $family.GetCellAscent($style) / $family.GetEmHeight($style)
$fmt = [System.Drawing.StringFormat]::GenericTypographic

function Add-Text([string]$text, [double]$size, [double]$x, [double]$baseline) {
	$path = New-Object System.Drawing.Drawing2D.GraphicsPath
	$origin = New-Object System.Drawing.PointF([float]$x, [float]($baseline - $size * $ascent))
	$path.AddString($text, $family, [int]$style, [float]$size, $origin, $fmt)
	$g.FillPath($brush, $path)
	$path.Dispose()
}
Add-Text "o" 1873.5 -48.88 968.4
Add-Text "UV" 413.1 214.4 642.3
foreach ($c in @(@(355.29, 568.79), @(627.35, 386.0))) {
	$r = 33.054
	$g.FillEllipse($brush, [float]($c[0] - $r), [float]($c[1] - $r), [float](2 * $r), [float](2 * $r))
}
$g.Dispose()

function Get-Scaled([int]$size) {
	$bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
	$sg = [System.Drawing.Graphics]::FromImage($bmp)
	$sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
	$sg.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
	$sg.Clear([System.Drawing.Color]::Transparent)
	$sg.DrawImage($big, 0, 0, $size, $size)
	$sg.Dispose()
	$ms = New-Object System.IO.MemoryStream
	$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
	$bmp.Dispose()
	return ,$ms.ToArray()
}

[IO.File]::WriteAllBytes((Join-Path $assets "logo_256.png"), (Get-Scaled 256))

# ICO with PNG-compressed images (Windows Vista and later).
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$pngs = @(); foreach ($s in $sizes) { $pngs += ,(Get-Scaled $s) }
$ico = New-Object System.IO.MemoryStream
$w = New-Object System.IO.BinaryWriter($ico)
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
	$s = $sizes[$i]
	$w.Write([byte]($(if ($s -ge 256) { 0 } else { $s }))); $w.Write([byte]($(if ($s -ge 256) { 0 } else { $s })))
	$w.Write([byte]0); $w.Write([byte]0); $w.Write([uint16]1); $w.Write([uint16]32)
	$w.Write([uint32]$pngs[$i].Length); $w.Write([uint32]$offset)
	$offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $w.Write($p) }
$w.Flush()
[IO.File]::WriteAllBytes((Join-Path $assets "OzoneUV.ico"), $ico.ToArray())
$big.Dispose()
"wrote assets\logo_256.png and assets\OzoneUV.ico"
