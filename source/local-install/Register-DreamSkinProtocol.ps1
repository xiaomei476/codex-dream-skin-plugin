[CmdletBinding()]
param([switch]$Plan)

# dreamskin.cc hands a one-click apply to the installed client through the
# dreamskin:// scheme. Older installs registered a launcher that never learned
# that URI, so the browser hand-off silently did nothing.
$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
$launcher = Join-Path $productRoot 'App\DreamSkin.Desktop.exe'
$schemeRoot = 'HKCU:\Software\Classes\dreamskin'
$commandKey = Join-Path $schemeRoot 'shell\open\command'
$command = '"' + $launcher + '" "%1"'

if ($Plan) {
    [pscustomobject]@{
        Launcher = $launcher
        Exists   = Test-Path -LiteralPath $launcher -PathType Leaf
        Key      = $schemeRoot
        Command  = $command
    }
    return
}

if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
    throw 'The Dream Skin launcher is missing.'
}

[void](New-Item -Path $schemeRoot -Force)
[void](New-Item -Path $commandKey -Force)
Set-ItemProperty -Path $schemeRoot -Name '(default)' -Value 'URL:DreamSkin Protocol'
Set-ItemProperty -Path $schemeRoot -Name 'URL Protocol' -Value ''
Set-ItemProperty -Path $commandKey -Name '(default)' -Value $command
Write-Output ('dreamskin:// -> ' + $command)
