[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('OpenAI', 'Magpie', 'OpenAIEffort')][string]$Mode,
    [switch]$Plan
)

$ErrorActionPreference = 'Stop'
# Preserve older shortcuts as aliases to the official desktop.
if ($Mode -eq 'OpenAIEffort') { $Mode = 'OpenAI' }
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
$stateRoot = Get-DesktopStateRoot -ProductRoot $productRoot
$runRoot = Join-Path $productRoot ('work\parallel-desktops\' + $Mode)
$engine = Get-DesktopEngineScripts -ProductRoot $productRoot -AllowMissing
$launcher = Join-Path $productRoot 'App\DreamSkin.Desktop.exe'
$desktopId = 'CodexDreamSkin.Desktop.' + $Mode
$port = if ($Mode -eq 'Magpie') { 9338 } else { 9337 }
$profileName = if ($Mode -eq 'OpenAI') { 'OpenAIEffort' } else { $Mode }
$profilePath = Join-Path $stateRoot ('desktop-profiles\' + $profileName)
$codexHome = if ($Mode -eq 'Magpie') {
    # The backup desktop runs signed out on its own home, so it never shows the
    # official account and is never held back by the official usage allowance.
    # Its chat history still points at the official home.
    Join-Path $env:USERPROFILE '.codex-magpie-live'
} else {
    Join-Path $env:USERPROFILE '.codex'
}
$officialCodexHome = Join-Path $env:USERPROFILE '.codex'
$assetRoot = Join-Path $stateRoot 'assets'
if ($Plan) {
    [pscustomobject]@{ Mode=$Mode; Port=$port; ProductRoot=$productRoot; StateRoot=$stateRoot; CodexHome=$codexHome; WorkRoot=$runRoot }
    return
}
$openaiIcon = Join-Path $assetRoot 'codex-dreamskin-openai.ico'
$magpieIcon = Join-Path $assetRoot 'codex-dreamskin-magpie.ico'
$utf8 = New-Object Text.UTF8Encoding($false)

function Start-DesktopTray {
    $hostPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $scriptPath = Join-Path $PSScriptRoot 'Manage-DesktopWindows.ps1'
    $arguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' +
        $scriptPath + '" -TrayMode ' + $Mode
    Start-Process -FilePath $hostPath -ArgumentList $arguments -WindowStyle Hidden
}

# The skin panel is also a local page, so the browser tab panel can open it by
# URL. One instance per machine; the second desktop finds the port taken.
function Start-SkinPanel {
    $panelRoot = Join-Path $productRoot 'App\codex-dream-skin-panel'
    $server = Join-Path $panelRoot 'panel-server.mjs'
    if (-not (Test-Path -LiteralPath $server -PathType Leaf)) {
        $server = Join-Path $sourceRoot 'dreamskin-panel\panel-server.mjs'
    }
    if (-not (Test-Path -LiteralPath $server -PathType Leaf)) { return }
    $port = 9339
    if (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue) { return }
    $nodePath = Get-DesktopNode -ProductRoot $productRoot
    $line = '"' + $server + '" "' + $productRoot + '"'
    Start-Process -FilePath $nodePath -ArgumentList $line -WindowStyle Hidden `
        -RedirectStandardError (Join-Path $runRoot 'panel-server.log') `
        -RedirectStandardOutput (Join-Path $runRoot 'panel-server.out') | Out-Null
}

function Get-ScopedDesktopProcess {
    param([object]$Codex)

    $matchingProcesses = @(Get-DreamSkinCodexProcesses -Codex $Codex | Where-Object {
        $profileArgument = [regex]::Escape("--user-data-dir=$profilePath")
        $_.CommandLine -match ('(?:^|\s)"?' + $profileArgument + '"?(?:\s|$)') -and
        $_.CommandLine -match "(?:^|\s)--remote-debugging-port=$port(?:\s|$)" -and
        $_.CommandLine -notmatch '(?:^|\s)--type='
    })
    if ($matchingProcesses.Count -gt 1) { throw 'Multiple launch processes match the same Codex profile.' }
    if ($matchingProcesses.Count -eq 1) { return [int]$matchingProcesses[0].ProcessId }
}

function Get-DesktopEndpoint {
    param([object]$Codex, [int]$ScopedProcessId)

    $identity = Get-DreamSkinVerifiedCdpIdentity -Port $port -Codex $Codex
    if ($null -eq $identity) { return }
    $owners = @(Get-DreamSkinPortListeners -Port $port | ForEach-Object OwningProcess | Sort-Object -Unique)
    if ($owners.Count -ne 1 -or $owners[0] -ne $ScopedProcessId) {
        throw 'The debugging port belongs to a different Codex profile.'
    }
    return $identity
}

function Start-SyncedDesktop {
    param([object]$Codex)

    # Both shortcuts must share the process check through process creation.
    $syncLockPath = Join-Path (Split-Path $runRoot -Parent) 'sidebar-start.lock'
    $syncDeadline = [DateTime]::UtcNow.AddSeconds(20)
    while ($true) {
        try {
            $sidebarLock = [IO.File]::Open($syncLockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            break
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $syncDeadline) { throw 'The other Codex desktop is still starting.' }
            Start-Sleep -Milliseconds 250
        }
    }
    try {
        $threadSync = Join-Path $PSScriptRoot 'Sync-MagpieThreads.py'
        if (Test-Path -LiteralPath $threadSync -PathType Leaf) {
            try {
                $syncArgs = @()
                $magpieProfile = [regex]::Escape((Join-Path $stateRoot 'desktop-profiles\Magpie'))
                $magpieProcess = '(?:^|\s)"?--user-data-dir="?' + $magpieProfile + '"?(?:\s|$)'
                $desktopProcesses = @(Get-DreamSkinCodexProcesses -Codex $Codex | Where-Object {
                    $_.CommandLine -notmatch '(?:^|\s)--type='
                })
                # Stock and other Codex profiles may use the official home.
                if ($desktopProcesses | Where-Object { $_.CommandLine -notmatch $magpieProcess }) {
                    $syncArgs += @('--running', 'official')
                }
                if ($desktopProcesses | Where-Object { -not $_.CommandLine -or $_.CommandLine -match $magpieProcess }) {
                    $syncArgs += @('--running', 'magpie')
                }
                & py -3 $threadSync @syncArgs 2>&1 | ForEach-Object { Write-Host $_ }
            } catch {
                Write-Warning ('sidebar sync skipped: ' + $_.Exception.GetType().Name)
            }
        }
        return Start-Process -FilePath $Codex.Executable -ArgumentList $launchArguments -WindowStyle Normal -PassThru
    } finally {
        $sidebarLock.Dispose()
    }
}

$lock = $null
try {
    $env:DREAMSKIN_STATE_ROOT = $stateRoot
    $env:DREAMSKIN_DESKTOP_SOURCE = $PSScriptRoot
    $env:PATH = (Join-Path $productRoot 'Dependencies\Node') + ';' + $env:PATH
    . (Join-Path $engine 'common-windows.ps1')
    . (Join-Path $engine 'theme-windows.ps1')
    Ensure-DreamSkinManagedDirectory -Path $runRoot -Root (Join-Path $productRoot 'work')
    # A double click, or a click while the previous launch is still starting,
    # used to fail with a raw sharing-violation message on start.lock. Wait for
    # the other launch to finish instead.
    $lockPath = Join-Path $runRoot 'start.lock'
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    while ($true) {
        try {
            $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            break
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $deadline) {
                throw 'Another Dream Skin launch is still in progress. Wait a few seconds and try again.'
            }
            Start-Sleep -Milliseconds 500
        }
    }
    if ($Mode -eq 'Magpie') {
        & (Join-Path $PSScriptRoot 'Prepare-MagpieHome.ps1') | Out-Null
    }
    if (-not (Test-Path -LiteralPath (Join-Path $codexHome 'config.toml') -PathType Leaf)) {
        throw 'The Codex configuration for this desktop is missing.'
    }
    Add-Type -Path (Join-Path $PSScriptRoot 'DesktopShell.cs')
    $codex = Get-DreamSkinCodexInstall
    $launchArguments = ConvertTo-DreamSkinArgumentLine -Arguments @(
        '--remote-debugging-address=127.0.0.1', "--remote-debugging-port=$port", "--user-data-dir=$profilePath")

    # A second activation lets Electron restore its own hidden renderer.
    # Enumerating Env: throws "an item with the same key has already been added"
    # when the environment block contains names that differ only by case, so the
    # variables this launcher owns are listed explicitly instead.
    $managedVariables = @(
        'CODEX_HOME', 'CODEX_SQLITE_HOME', 'CODEX_CLI_PATH',
        'CODEX_APP_SERVER_FORCE_CLI', 'CODEX_APP_SERVER_USE_LOCAL_DAEMON',
        'CODEX_ELECTRON_USER_DATA_PATH', 'CODEX_ELECTRON_RENDERER_URL'
    )
    foreach ($name in $managedVariables) {
        if (-not [Environment]::GetEnvironmentVariable($name, 'User') -and
            -not [Environment]::GetEnvironmentVariable($name, 'Machine')) {
            [Environment]::SetEnvironmentVariable($name, $null, 'Process')
        }
    }
    $env:CODEX_HOME = $codexHome
    if ($Mode -eq 'Magpie') {
        # The backup desktop keeps its own database. The official database also
        # carries the official account usage, and that allowance must not stop
        # this desktop from talking to the local gateway.
        $env:CODEX_SQLITE_HOME = $officialCodexHome
    }
    if ($Mode -eq 'OpenAI') {
        $env:CODEX_CLI_PATH = Join-Path $productRoot 'App\DreamSkin.OpenAIEffort.Backend.exe'
        $env:CODEX_APP_SERVER_FORCE_CLI = '1'
        $env:CODEX_APP_SERVER_USE_LOCAL_DAEMON = '0'
        $env:CODEX_ELECTRON_USER_DATA_PATH = $profilePath
    } else {
        $env:CODEX_CLI_PATH = Join-Path $productRoot 'App\DreamSkin.MagpieServer.exe'
        # Same local app-server wiring as the official desktop. Without this the
        # desktop treats the workspace as a remote host: the project folder picker
        # silently refuses local folders and remote targets are never connected.
        $env:CODEX_APP_SERVER_FORCE_CLI = '1'
        $env:CODEX_APP_SERVER_USE_LOCAL_DAEMON = '0'
    }
    $env:DREAMSKIN_OFFICIAL_CLI = Join-Path (Split-Path $codex.Executable) 'resources\codex.exe'
    if (-not (Test-Path -LiteralPath $env:CODEX_CLI_PATH -PathType Leaf)) { throw 'The desktop server adapter is missing.' }
    Assert-DreamSkinCodexDirectLaunchTarget -Codex $codex

    $node = Get-DreamSkinNodeRuntime
    $env:DREAMSKIN_NODE_EXE = $node.Path
    $desktopProcessId = Get-ScopedDesktopProcess -Codex $codex
    if ($desktopProcessId) {
        # The desktop already runs. Restore its own window instead of starting a
        # second browser on the same profile: that second browser only forwards
        # the request, leaves an orphan behind and breaks the debug port check.
        $existing = Get-Process -Id $desktopProcessId -ErrorAction SilentlyContinue
        $restored = $false
        if ($existing) {
            try {
                $window = [CodexDreamSkin.DesktopShell]::FindWindow($desktopProcessId)
                if ($window -ne [IntPtr]::Zero) {
                    [CodexDreamSkin.DesktopShell]::Focus($window)
                    Start-Sleep -Milliseconds 300
                    $restored = [CodexDreamSkin.DesktopShell]::IsVisible($window)
                }
            } finally { $existing.Dispose() }
        }
        if (-not $restored) {
            # The instance runs without a visible window. Ask the same profile to open one.
            Start-Process -FilePath $codex.Executable -ArgumentList $launchArguments -WindowStyle Normal | Out-Null
        }
        Start-DesktopTray
        return
    }
    if ($Mode -eq 'OpenAI') {
        # Keep the current official conversation usable until its window exits.
        $stock = @(Get-DreamSkinCodexProcesses -Codex $codex | Where-Object {
            $_.CommandLine -and $_.CommandLine.Trim().Trim('"') -ieq $codex.Executable
        })
        if ($stock.Count -gt 1) { throw 'Multiple stock OpenAI desktop instances are running.' }
        if ($stock.Count -eq 1) {
            $existing = Get-Process -Id $stock[0].ProcessId
            try {
                $window = $existing.MainWindowHandle
                if ($window -ne [IntPtr]::Zero) { [CodexDreamSkin.DesktopShell]::Focus($window) }
                else { [void](Start-DreamSkinCodex -Codex $codex) }
            } finally { $existing.Dispose() }
            Start-DesktopTray
            return
        }
    }

    if (-not (Test-DreamSkinPortAvailable -Port $port)) {
        # Only this mode's own profile counts as "already running". A window
        # with another profile on this port (for example the engine's own
        # cdp-profile window) is a different desktop and must never be shown in
        # its place; say which one holds the port instead of silently focusing it.
        $holder = ''
        foreach ($listener in @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)) {
            $owner = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $listener.OwningProcess) -ErrorAction SilentlyContinue
            if (-not $owner -or $owner.Name -ne 'ChatGPT.exe' -or -not $owner.CommandLine) { continue }
            $profileMatch = [regex]::Match($owner.CommandLine, '--user-data-dir=(.+?)(?="|\s--|$)')
            $holderProfile = if ($profileMatch.Success) { $profileMatch.Groups[1].Value.Trim() } else { '' }
            if ($holderProfile -and [string]::Equals($holderProfile, $profilePath, [System.StringComparison]::OrdinalIgnoreCase)) {
                # The same desktop on the same profile: bring it forward.
                $window = [CodexDreamSkin.DesktopShell]::FindWindow([int]$owner.ProcessId)
                if ($window -ne [IntPtr]::Zero) { [CodexDreamSkin.DesktopShell]::Focus($window) }
                Start-DesktopTray
                return
            }
            $holder = "PID $($owner.ProcessId)" + $(if ($holderProfile) { " (profile $holderProfile)" } else { '' })
        }
        if ($holder) {
            throw "端口 $port 被另一个 Codex 窗口占用（$holder），它不是本桌面。请先在换肤面板里关闭它，再启动。"
        }
        throw "端口 $port 被其它程序占用，未停止任何进程。"
    }
    Ensure-DreamSkinManagedDirectory -Path $profilePath -Root $stateRoot
    # Refresh before the backup server reads its catalog. A gateway outage
    # leaves the last verified model list available for the next attempt.
    $catalogPython = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'
    if ($Mode -eq 'Magpie' -and (Test-Path -LiteralPath $catalogPython -PathType Leaf)) {
        try {
            & $catalogPython -B (Join-Path $PSScriptRoot 'RefreshMagpieCatalog.py') *> $null
            if ($LASTEXITCODE -ne 0) { throw 'Refresh failed.' }
        } catch { Write-Warning 'Magpie catalog refresh failed; using saved catalog.' }
    }
    if ($Mode -eq 'OpenAI') {
        $env:DREAMSKIN_OPENAI_EFFORT_LOG = Join-Path $runRoot ('effort-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ') + '.jsonl')
    }
    $child = Start-SyncedDesktop -Codex $codex
    try { $desktopProcessId = $child.Id } finally { $child.Dispose() }
    Start-DesktopTray
    Start-SkinPanel

    $window = [IntPtr]::Zero
    $deadline = [DateTime]::UtcNow.AddSeconds(40)
    do {
        $running = Get-Process -Id $desktopProcessId -ErrorAction SilentlyContinue
        if (-not $running) {
            $replacement = Get-ScopedDesktopProcess -Codex $codex
            if ($replacement) { $desktopProcessId = $replacement }
            Start-Sleep -Milliseconds 350
            continue
        }
        try { $window = $running.MainWindowHandle } finally { $running.Dispose() }
        if ($window -eq [IntPtr]::Zero) {
            $window = [CodexDreamSkin.DesktopShell]::FindWindow($desktopProcessId)
        }
        if ($window -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 350
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($window -eq [IntPtr]::Zero) { throw 'The scoped Codex desktop did not create a main window.' }

    $iconFile = if ($Mode -eq 'Magpie') { $magpieIcon } else { $openaiIcon }
    $icon = if (Test-Path -LiteralPath $iconFile -PathType Leaf) {
        $iconFile + ',0'
    } elseif ($Mode -eq 'Magpie') {
        $launcher + ',0'
    } else {
        $codex.Executable + ',0'
    }
    $launchCommand = '"' + $launcher + '" ' + $Mode
    $assignedId = [CodexDreamSkin.DesktopShell]::SetWindowId($window, $desktopId, $launchCommand, $icon, '')
    if ($assignedId -cne $desktopId) { throw 'The Windows taskbar identity did not verify.' }
    [CodexDreamSkin.DesktopShell]::Focus($window)

    $deadline = [DateTime]::UtcNow.AddSeconds(22)
    do {
        $endpoint = Get-DesktopEndpoint -Codex $codex -ScopedProcessId $desktopProcessId
        if ($endpoint) { break }
        Start-Sleep -Milliseconds 400
    } while ([DateTime]::UtcNow -lt $deadline)
    if (-not $endpoint) { throw 'The desktop opened, but Dream Skin could not connect to its debug port.' }

    $injector = Join-Path $engine 'injector.mjs'
    $themePaths = Get-DreamSkinThemePaths -StateRoot $stateRoot
    $browserId = $endpoint.BrowserId
    $watcher = Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" | Where-Object {
        $_.ExecutablePath -ieq $node.Path -and $_.CommandLine -like "*$injector*" -and
        $_.CommandLine -like "*--watch*--browser-id $browserId*"
    } | Select-Object -First 1
    $watchPid = if ($watcher) { $watcher.ProcessId } else {
        $arguments = @($injector, '--watch', '--port', "$port", '--browser-id', $browserId,
            '--theme-dir', $themePaths.Active, '--pause-file', $themePaths.PauseFile)
        $line = ConvertTo-DreamSkinArgumentLine -Arguments $arguments
        # .NET builds a child environment through a case-insensitive dictionary and
        # throws when the environment holds both http_proxy and HTTP_PROXY. Drop the
        # proxy variables for the instant the watcher is spawned, then put them back.
        $proxyNames = @('http_proxy', 'https_proxy', 'no_proxy', 'all_proxy')
        $savedProxy = @{}
        foreach ($proxyName in $proxyNames) {
            $proxyValue = [Environment]::GetEnvironmentVariable($proxyName, 'Process')
            if ($proxyValue) {
                $savedProxy[$proxyName] = $proxyValue
                [Environment]::SetEnvironmentVariable($proxyName, $null, 'Process')
            }
        }
        try {
            (Start-Process -FilePath $node.Path -ArgumentList $line -WindowStyle Hidden -PassThru `
                -RedirectStandardOutput (Join-Path $runRoot 'skin.stdout.log') `
                -RedirectStandardError (Join-Path $runRoot 'skin.stderr.log')).Id
        } finally {
            foreach ($proxyName in $savedProxy.Keys) {
                [Environment]::SetEnvironmentVariable($proxyName, $savedProxy[$proxyName], 'Process')
            }
        }
    }
    $record = [ordered]@{
        mode = $Mode; port = $port; processId = $desktopProcessId; browserId = $browserId
        profile = $profilePath; taskbarId = $assignedId; watcherProcessId = $watchPid
    }
    [IO.File]::WriteAllText((Join-Path $runRoot 'launch.json'), ($record | ConvertTo-Json), $utf8)
} catch {
    $message = $_.Exception.Message
    if (Test-Path -LiteralPath $runRoot -PathType Container) {
        # The stack trace is what makes a bare message actionable next time.
        $detail = $message + [Environment]::NewLine + $_.ScriptStackTrace
        [IO.File]::WriteAllText((Join-Path $runRoot 'launch-error.log'), $detail, $utf8)
    }
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($message, "Codex - $Mode", 'OK', 'Error')
    exit 1
} finally {
    if ($lock) { $lock.Dispose() }
}
