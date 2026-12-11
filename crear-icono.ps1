#requires -Version 7
<#
  Dibuja el ícono del widget (un medidor circular) y lo guarda como icono.ico.
  Solo hace falta volver a ejecutarlo si se quiere cambiar el dibujo:
    pwsh -STA -File crear-icono.ps1
#>
param(
    [string]$Salida = (Join-Path $PSScriptRoot 'icono.ico'),
    # Opcional: guarda además un PNG grande para revisar el dibujo.
    [string]$VistaPrevia
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, WindowsBase

function New-Brush([string]$hex) {
    $b = [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.ColorConverter]::ConvertFromString($hex))
    $b.Freeze()
    return $b
}

# Punto sobre el círculo; el ángulo va en grados, en sentido horario desde la derecha.
function Get-ArcPoint([double]$cx, [double]$cy, [double]$r, [double]$deg) {
    $rad = $deg * [math]::PI / 180
    return [System.Windows.Point]::new($cx + $r * [math]::Cos($rad), $cy + $r * [math]::Sin($rad))
}

function New-Arc([double]$cx, [double]$cy, [double]$r, [double]$from, [double]$sweep) {
    $g = [System.Windows.Media.StreamGeometry]::new()
    $ctx = $g.Open()
    $ctx.BeginFigure((Get-ArcPoint $cx $cy $r $from), $false, $false)
    $ctx.ArcTo((Get-ArcPoint $cx $cy $r ($from + $sweep)), [System.Windows.Size]::new($r, $r), 0, ($sweep -gt 180),
        [System.Windows.Media.SweepDirection]::Clockwise, $true, $true)
    $ctx.Close()
    $g.Freeze()
    return $g
}

# El dibujo está pensado en una grilla de 256; se escala a cada tamaño del ícono.
function New-IconPng([int]$size) {
    $visual = [System.Windows.Media.DrawingVisual]::new()
    $dc = $visual.RenderOpen()
    $dc.PushTransform([System.Windows.Media.ScaleTransform]::new($size / 256.0, $size / 256.0))

    # fondo: el mismo gris oscuro del widget, con un borde apenas visible
    $border = [System.Windows.Media.Pen]::new((New-Brush '#40FFFFFF'), 4)
    $dc.DrawRoundedRectangle((New-Brush '#FF1B1C20'), $border, [System.Windows.Rect]::new(10, 10, 236, 236), 54, 54)

    # medidor: 270 grados abiertos hacia abajo, con el tramo usado en verde
    $thick = if ($size -le 24) { 40 } else { 30 }
    $track = [System.Windows.Media.Pen]::new((New-Brush '#38FFFFFF'), $thick)
    $track.StartLineCap = $track.EndLineCap = [System.Windows.Media.PenLineCap]::Round
    $fill = [System.Windows.Media.Pen]::new((New-Brush '#FF5BD38B'), $thick)
    $fill.StartLineCap = $fill.EndLineCap = [System.Windows.Media.PenLineCap]::Round
    $dc.DrawGeometry($null, $track, (New-Arc 128 134 74 135 270))
    $dc.DrawGeometry($null, $fill, (New-Arc 128 134 74 135 176))

    # punto central, como el del encabezado del widget
    $dc.DrawEllipse((New-Brush '#FFD97757'), $null, [System.Windows.Point]::new(128, 134), 24, 24)

    $dc.Pop()
    $dc.Close()

    $rtb = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($visual)
    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $ms = [System.IO.MemoryStream]::new()
    $enc.Save($ms)
    return , $ms.ToArray()
}

$sizes = 16, 20, 24, 32, 48, 64, 256
$images = foreach ($s in $sizes) { , (New-IconPng $s) }

# Archivo .ico: cabecera, una entrada por tamaño y después los PNG.
$out = [System.IO.MemoryStream]::new()
$bw = [System.IO.BinaryWriter]::new($out)
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$images[$i].Length); $bw.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $bw.Write([byte[]]$img) }
$bw.Flush()
[System.IO.File]::WriteAllBytes($Salida, $out.ToArray())
"Ícono guardado en $Salida ($($out.Length) bytes, $($sizes.Count) tamaños)"

if ($VistaPrevia) { [System.IO.File]::WriteAllBytes($VistaPrevia, $images[-1]) }
