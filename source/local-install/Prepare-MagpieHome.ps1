[CmdletBinding()]
param([switch]$Plan)

$ErrorActionPreference = 'Stop'
$officialHome = Join-Path $env:USERPROFILE '.codex'
$magpieHome = Join-Path $env:USERPROFILE '.codex-magpie-live'
$template = if ($env:DREAMSKIN_MAGPIE_TEMPLATE_HOME) {
    if ($env:DREAMSKIN_MAGPIE_TEMPLATE_HOME -notmatch '^[A-Za-z]:[\\/]') {
        throw 'DREAMSKIN_MAGPIE_TEMPLATE_HOME must be an absolute local path.'
    }
    [IO.Path]::GetFullPath($env:DREAMSKIN_MAGPIE_TEMPLATE_HOME)
} else { Join-Path $env:USERPROFILE '.codex-magpie-backup' }

$shared = @(
    @{ Name = 'sessions'; Kind = 'Junction' }
    @{ Name = 'archived_sessions'; Kind = 'Junction' }
    @{ Name = 'history.jsonl'; Kind = 'SymbolicLink' }
    @{ Name = 'session_index.jsonl'; Kind = 'SymbolicLink' }
)
if ($Plan) {
    [pscustomobject]@{ OfficialHome=$officialHome; MagpieHome=$magpieHome; Template=$template; Shared=$shared.Name }
    return
}

foreach ($name in @('config.toml', 'models.json')) {
    $destination = Join-Path $magpieHome $name
    $source = Join-Path $template $name
    if (-not (Test-Path -LiteralPath $destination -PathType Leaf) -and
        -not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Prepare a private Magpie Codex profile containing $name before starting."
    }
}
[void][IO.Directory]::CreateDirectory($magpieHome)
foreach ($name in @('config.toml', 'models.json')) {
    $destination = Join-Path $magpieHome $name
    if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
        [IO.File]::Copy((Join-Path $template $name), $destination)
    }
}

foreach ($item in $shared) {
    $path = Join-Path $magpieHome $item.Name
    $target = Join-Path $officialHome $item.Name
    if (Test-Path -LiteralPath $path) { continue }
    if (-not (Test-Path -LiteralPath $target)) { continue }
    [void](New-Item -ItemType $item.Kind -Path $path -Target $target -ErrorAction Stop)
}
