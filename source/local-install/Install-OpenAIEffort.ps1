[CmdletBinding()]
param([switch]$Plan, [switch]$PrepareOnly)

$ErrorActionPreference = 'Stop'
$source = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$product = Get-DesktopProductRoot
$app = Join-Path $product 'App'
$work = Join-Path $product 'work\adaptive-effort'
$run = Join-Path $work ([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))
$node = Get-DesktopNode -ProductRoot $product
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$engineScripts = Get-DesktopEngineScripts -ProductRoot $product
. (Join-Path $engineScripts 'common-windows.ps1')
. (Join-Path $engineScripts 'theme-windows.ps1')
$codex = Get-DreamSkinCodexInstall
$native = Join-Path (Split-Path $codex.Executable) 'resources\codex.exe'
$files = @('DreamSkin.OpenAIEffort.Backend.exe','DreamSkin.OpenAIEffort.json')
[pscustomobject]@{ Source=$source; Build=$run; NativeBackend=$native; Deploy=$app; Files=$files; PrepareOnly=[bool]$PrepareOnly }
if ($Plan) { return }

Ensure-DreamSkinManagedDirectory -Path $run -Root (Join-Path $product 'work')
Ensure-DreamSkinManagedDirectory -Path $app -Root $product
$tmp = Join-Path $run 'tmp'
[void][IO.Directory]::CreateDirectory($tmp)
$env:TEMP = $env:TMP = $tmp
$buildLog = Join-Path $run 'build.log'

function Invoke-CheckedBuild {
    param([string]$Executable, [string[]]$ArgumentList)
    Add-Content -LiteralPath $buildLog -Value ("Run: " + $Executable + " " + ($ArgumentList -join ' '))
    & $Executable @ArgumentList 2>&1 | Tee-Object -FilePath $buildLog -Append | Out-Host
    $exitCode = $LASTEXITCODE
    Add-Content -LiteralPath $buildLog -Value ("Exit: " + $exitCode)
    if ($exitCode -ne 0) { throw "Build failed. See $buildLog." }
}

Invoke-CheckedBuild $compiler @('/nologo','/target:winexe',('/out:' + (Join-Path $run $files[0])),(Join-Path $PSScriptRoot 'OpenAIEffortBackend.cs'))
Invoke-CheckedBuild $node @((Join-Path $PSScriptRoot 'openai-effort.mjs'),'--prepare',$native,$run,(Join-Path $run $files[1]))
if ($PrepareOnly) { return }

foreach ($file in $files) {
    $artifact = Join-Path $run $file
    $destination = Join-Path $app $file
    $pending = Join-Path $app ('.effort-' + [guid]::NewGuid().ToString('N'))
    [IO.File]::Copy($artifact, $pending)
    if (Test-Path -LiteralPath $destination -PathType Leaf) {
        $old = Join-Path $run ($file + '.previous')
        [IO.File]::Copy($destination, $old)
        [IO.File]::Replace($pending, $destination, $null)
    } else { [IO.File]::Move($pending, $destination) }
    if ((Get-FileHash -LiteralPath $destination).Hash -cne (Get-FileHash -LiteralPath $artifact).Hash) {
        throw "Deployed file failed verification: $file"
    }
}
