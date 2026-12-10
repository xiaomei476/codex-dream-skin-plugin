function Get-DesktopProductRoot {
    if ($env:DREAMSKIN_PRODUCT_ROOT) {
        if ($env:DREAMSKIN_PRODUCT_ROOT -notmatch '^[A-Za-z]:[\\/]') {
            throw 'DREAMSKIN_PRODUCT_ROOT must be an absolute local path.'
        }
        return [IO.Path]::GetFullPath($env:DREAMSKIN_PRODUCT_ROOT)
    }
    return (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
}

function Get-DesktopStateRoot {
    param([string]$ProductRoot)
    if ($env:DREAMSKIN_STATE_ROOT) {
        if ($env:DREAMSKIN_STATE_ROOT -notmatch '^[A-Za-z]:[\\/]') {
            throw 'DREAMSKIN_STATE_ROOT must be an absolute local path.'
        }
        return [IO.Path]::GetFullPath($env:DREAMSKIN_STATE_ROOT)
    }
    return (Join-Path $ProductRoot 'Data')
}

function Get-DesktopEngineScripts {
    param([string]$ProductRoot, [switch]$AllowMissing)
    $root = Get-DesktopStateRoot -ProductRoot $ProductRoot
    $scripts = Join-Path $root 'engine\scripts'
    if (-not $AllowMissing -and -not (Test-Path -LiteralPath (Join-Path $scripts 'common-windows.ps1') -PathType Leaf)) {
        throw "Install the compatible Dream Skin engine first. Missing engine scripts: $scripts"
    }
    return $scripts
}

function Get-DesktopNode {
    param([string]$ProductRoot)
    $bundled = Join-Path $ProductRoot 'Dependencies\Node\node.exe'
    if (Test-Path -LiteralPath $bundled -PathType Leaf) { return $bundled }
    return (Get-Command node.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
}
