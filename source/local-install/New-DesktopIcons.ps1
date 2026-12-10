[CmdletBinding()]
param([string]$OutputDirectory)

$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
if (-not $OutputDirectory) { $OutputDirectory = Join-Path (Get-DesktopStateRoot -ProductRoot $productRoot) 'assets' }
[IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null

Add-Type -AssemblyName System.Drawing

function New-IconBytes {
    param([string]$Letter, [string]$Color, [int[]]$Sizes)

    $frames = @()
    foreach ($size in $Sizes) {
        $bitmap = New-Object Drawing.Bitmap $size, $size
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        $graphics.SmoothingMode = 'AntiAlias'
        $graphics.InterpolationMode = 'HighQualityBicubic'
        $graphics.TextRenderingHint = 'AntiAliasGridFit'
        $graphics.Clear([Drawing.Color]::Transparent)
        try {
            $fill = New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($Color))
            $pad = [Math]::Max(1, [Math]::Round($size * 0.04))
            $graphics.FillEllipse($fill, $pad, $pad, $size - 2 * $pad, $size - 2 * $pad)
            $fill.Dispose()
            $font = New-Object Drawing.Font 'Segoe UI', ($size * 0.62), ([Drawing.FontStyle]::Bold), ([Drawing.GraphicsUnit]::Pixel)
            $format = New-Object Drawing.StringFormat
            $format.Alignment = 'Center'
            $format.LineAlignment = 'Center'
            $bounds = New-Object Drawing.RectangleF 0, 0, $size, $size
            $graphics.DrawString($Letter, $font, [Drawing.Brushes]::White, $bounds, $format)
            $format.Dispose()
            $font.Dispose()
            $stream = New-Object IO.MemoryStream
            $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
            $frames += , [pscustomobject]@{ Size = $size; Data = $stream.ToArray() }
            $stream.Dispose()
        } finally {
            $graphics.Dispose()
            $bitmap.Dispose()
        }
    }

    # ICO container with PNG payloads.
    $count = $frames.Count
    $header = New-Object byte[] 6
    [BitConverter]::GetBytes([uint16]0).CopyTo($header, 0)
    [BitConverter]::GetBytes([uint16]1).CopyTo($header, 2)
    [BitConverter]::GetBytes([uint16]$count).CopyTo($header, 4)
    $offset = 6 + 16 * $count
    $entries = New-Object System.Collections.Generic.List[byte]
    foreach ($frame in $frames) {
        $entry = New-Object byte[] 16
        $entry[0] = [byte]($(if ($frame.Size -ge 256) { 0 } else { $frame.Size }))
        $entry[1] = [byte]($(if ($frame.Size -ge 256) { 0 } else { $frame.Size }))
        $entry[2] = 0
        $entry[3] = 0
        [BitConverter]::GetBytes([uint16]1).CopyTo($entry, 4)
        [BitConverter]::GetBytes([uint16]32).CopyTo($entry, 6)
        [BitConverter]::GetBytes([uint32]$frame.Data.Length).CopyTo($entry, 8)
        [BitConverter]::GetBytes([uint32]$offset).CopyTo($entry, 12)
        foreach ($byte in $entry) { $entries.Add($byte) }
        $offset += $frame.Data.Length
    }
    $result = New-Object byte[] $offset
    $header.CopyTo($result, 0)
    $entries.CopyTo($result, 6)
    $position = 6 + 16 * $count
    foreach ($frame in $frames) {
        $frame.Data.CopyTo($result, $position)
        $position += $frame.Data.Length
    }
    return $result
}

$sizes = @(16, 24, 32, 48, 64, 256)
$targets = @(
    @{ Name = 'codex-dreamskin-openai.ico'; Letter = 'O'; Color = '#2465AB' },
    @{ Name = 'codex-dreamskin-magpie.ico'; Letter = 'M'; Color = '#8043A4' }
)
foreach ($target in $targets) {
    $bytes = New-IconBytes -Letter $target.Letter -Color $target.Color -Sizes $sizes
    $path = Join-Path $OutputDirectory $target.Name
    [IO.File]::WriteAllBytes($path, $bytes)
    Write-Output ("{0}  {1} bytes" -f $path, $bytes.Length)
}
