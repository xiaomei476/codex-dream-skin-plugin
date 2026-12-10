[CmdletBinding()]
param([switch]$Plan)

$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
$source = Join-Path $sourceRoot 'dreamskin-panel'
$appPlugin = Join-Path $productRoot 'App\codex-dream-skin-panel'
$marketRoot = Join-Path $productRoot 'Cache\Plugins'
$marketPlugin = Join-Path $marketRoot 'dreamskin-panel'
$marketManifest = Join-Path $marketRoot '.agents\plugins\marketplace.json'
$pluginName = 'dreamskin-panel'
$marketName = 'dreamskin-local'

if ($Plan) {
    [pscustomobject]@{
        Source = $source
        AppCopy = $appPlugin
        MarketplaceRoot = $marketRoot
        MarketplacePlugin = $marketPlugin
        MarketplaceManifest = $marketManifest
        MarketplaceSource = $marketRoot
        ConfigEntry = "[marketplaces.$marketName] + [plugins.`"$pluginName@$marketName`"]"
    }
    return
}

foreach ($target in @($appPlugin, $marketPlugin)) {
    [IO.Directory]::CreateDirectory($target) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $target '.codex-plugin')) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $target 'ui')) | Out-Null
    foreach ($file in @('mcp.mjs', 'mcp.json', 'plugin.json', 'verify.mjs', 'panel-core.mjs', 'panel-server.mjs', 'DreamSkinActions.ps1')) {
        Copy-Item -LiteralPath (Join-Path $source $file) -Destination (Join-Path $target $file) -Force
    }
    Copy-Item -LiteralPath (Join-Path $source '.codex-plugin\plugin.json') -Destination (Join-Path $target '.codex-plugin\plugin.json') -Force
    foreach ($file in @('index.html', 'app.css', 'app.js', 'mcp-client.js', 'web-client.js')) {
        Copy-Item -LiteralPath (Join-Path $source "ui\$file") -Destination (Join-Path $target "ui\$file") -Force
    }
    Write-Output "deployed -> $target"
}

[IO.Directory]::CreateDirectory((Split-Path -Parent $marketManifest)) | Out-Null
$manifest = [ordered]@{
    name = $marketName
    interface = [ordered]@{ displayName = 'Dream Skin Local' }
    plugins = @(
        [ordered]@{
            name = $pluginName
            source = [ordered]@{ source = 'local'; path = './dreamskin-panel' }
            policy = [ordered]@{ installation = 'AVAILABLE'; authentication = 'ON_INSTALL' }
            category = 'Productivity'
        }
    )
}
[IO.File]::WriteAllText($marketManifest, ($manifest | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
Write-Output "marketplace manifest -> $marketManifest"
