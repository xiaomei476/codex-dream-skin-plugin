[CmdletBinding()]
param(
    [ValidateSet('OpenAI','Magpie','Both')][string]$Mode = 'Both',
    [switch]$Plan
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$product = Get-DesktopProductRoot
$app = Join-Path $product 'App'
$work = Join-Path $product 'work'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$launcher = Join-Path $app 'DreamSkin.Desktop.exe'
[pscustomobject]@{ Mode=$Mode; ProductRoot=$product; App=$app; Work=$work; Launcher=$launcher }
if ($Plan) { return }
$engine = Get-DesktopEngineScripts -ProductRoot $product
. (Join-Path $engine 'common-windows.ps1')
. (Join-Path $engine 'theme-windows.ps1')
Ensure-DreamSkinManagedDirectory -Path $app -Root $product
$run = Join-Path $work ('desktop-build-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))
Ensure-DreamSkinManagedDirectory -Path $run -Root $work
$tempPath = Join-Path $run 'tmp'
[void][IO.Directory]::CreateDirectory($tempPath)
$oldTemp = $env:TEMP
$oldTmp = $env:TMP
$env:TEMP = $env:TMP = $tempPath
function Publish-DesktopFile([string]$Path) {
    $name = Split-Path -Leaf $Path
    $destination = Join-Path $app $name
    $stage = Join-Path $app ('.desktop-' + [guid]::NewGuid().ToString('N'))
    [IO.File]::Copy($Path, $stage)
    try {
        if (Test-Path -LiteralPath $destination -PathType Leaf) {
            [IO.File]::Copy($destination, (Join-Path $run ($name + '.previous')))
            [IO.File]::Replace($stage, $destination, $null)
        } else { [IO.File]::Move($stage, $destination) }
        if ((Get-FileHash -LiteralPath $destination).Hash -cne (Get-FileHash -LiteralPath $Path).Hash) {
            throw "Deployment verification failed for $name"
        }
    } finally {
        if (Test-Path -LiteralPath $stage -PathType Leaf) { [IO.File]::Delete($stage) }
    }
}

try {
    $pending = Join-Path $run 'DreamSkin.Desktop.exe'
    & $compiler /nologo /target:winexe ('/out:' + $pending) (Join-Path $PSScriptRoot 'DesktopLauncher.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Desktop launcher build failed.' }

    if ($Mode -in @('OpenAI','Both')) {
        & (Join-Path $PSScriptRoot 'Install-OpenAIEffort.ps1')
    }
    if ($Mode -in @('Magpie','Both')) {
        $magpie = Join-Path $run 'DreamSkin.MagpieServer.exe'
        & py -3 (Join-Path $PSScriptRoot 'MagpieAppServer.py') --build $magpie
        if ($LASTEXITCODE -ne 0) { throw 'Magpie adapter build failed.' }
        Publish-DesktopFile $magpie
    }
    $sourcePointer = Join-Path $run 'DreamSkin.Desktop.source.txt'
    [IO.File]::WriteAllText($sourcePointer, $PSScriptRoot, [Text.UTF8Encoding]::new($false))
    Publish-DesktopFile $sourcePointer
    Publish-DesktopFile $pending
    & (Join-Path $PSScriptRoot 'New-DesktopIcons.ps1') -OutputDirectory (Join-Path (Get-DesktopStateRoot -ProductRoot $product) 'assets')
} finally {
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
}
