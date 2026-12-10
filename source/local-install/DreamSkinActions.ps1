[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Apply', 'Import', 'Image', 'Community', 'Pause', 'Resume')]
    [string]$Action,
    [string]$ThemeDirectory,
    [string]$ArchivePath,
    [string]$ImagePath,
    [string]$Version
)

$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
$stateRoot = Get-DesktopStateRoot -ProductRoot $productRoot
$engineScripts = Join-Path $stateRoot 'engine\scripts'
$utf8 = New-Object Text.UTF8Encoding($false)
$env:DREAMSKIN_STATE_ROOT = $stateRoot

$result = [ordered]@{ ok = $false; action = $Action; message = ''; details = $null }
try {
    # The engine validates image metadata through the bundled Node runtime.
    $nodeRoot = Join-Path $productRoot 'Dependencies\Node'
    if (Test-Path -LiteralPath (Join-Path $nodeRoot 'node.exe') -PathType Leaf) {
        $env:PATH = $nodeRoot + ';' + $env:PATH
    }
    if (-not (Test-Path -LiteralPath (Join-Path $engineScripts 'theme-windows.ps1') -PathType Leaf)) {
        throw 'The Dream Skin engine is not prepared on this machine.'
    }
    . (Join-Path $engineScripts 'common-windows.ps1')
    . (Join-Path $engineScripts 'theme-windows.ps1')

    switch ($Action) {
        'Apply' {
            if (-not $ThemeDirectory) { throw 'A theme directory is required.' }
            # The saved theme becomes the active theme. Both desktops watch the
            # same active directory, so the change reaches them live.
            Use-DreamSkinSavedTheme -ThemeDirectory $ThemeDirectory -StateRoot $stateRoot
            $active = Read-DreamSkinTheme -ThemeDirectory (Join-Path $stateRoot 'active-theme')
            $result.ok = $true
            $result.message = '已应用，OpenAI 与 Magpie 两端同步切换。'
            $result.details = [ordered]@{ id = $active.id; name = $active.name }
        }
        'Import' {
            if (-not $ArchivePath) { throw 'A ZIP path is required.' }
            if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf)) { throw 'The ZIP file was not found.' }
            $imported = Import-DreamSkinThemeZip -ArchivePath $ArchivePath -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已导入主题库，选中后才会应用。'
            $result.details = $imported
        }
        'Image' {
            if (-not $ImagePath) { throw 'An image path is required.' }
            if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) { throw 'The image file was not found.' }
            Set-DreamSkinActiveThemeImage -ImagePath $ImagePath -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '壁纸已更新，两端同步生效。'
        }
        'Community' {
            if (-not $Version -or $Version -notmatch '^ver_[a-z0-9]{8,64}$') { throw 'Invalid community theme version.' }
            $uri = 'dreamskin://apply?version=' + $Version
            & (Join-Path $sourceRoot 'local-install\Invoke-LocalDreamSkin.ps1') -Action Community -Uri $uri
            $result.ok = $true
            $result.message = '社区主题已应用。'
        }
        'Pause' {
            Set-DreamSkinPaused -Paused $true -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已暂停皮肤显示，两端同时暂停。'
        }
        'Resume' {
            Set-DreamSkinPaused -Paused $false -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已恢复皮肤显示。'
        }
    }
} catch {
    $result.ok = $false
    $result.message = $_.Exception.Message
}
Write-Output ($result | ConvertTo-Json -Depth 6 -Compress)
