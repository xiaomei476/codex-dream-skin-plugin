[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Apply', 'Import', 'Image', 'Community', 'Pause', 'Resume',
        'Transparency', 'Delete', 'Save', 'OpenThemes', 'OpenImages', 'CheckUpdate',
        'Autostart', 'Language', 'Links', 'Status', 'Close')]
    [string]$Action,
    [string]$ThemeDirectory,
    [string]$ArchivePath,
    [string]$ImagePath,
    [string]$Version,
    [string]$ThemeId,
    [int]$Value = -1,
    [string]$Name,
    [string]$Enabled,
    [string]$Language,
    [int]$Port = 0
)

$ErrorActionPreference = 'Stop'
# The panel runs from <root>\App\codex-dream-skin-panel after deployment and from
# <root>\source\local-install\codex-panel in the repository, so walk up to the
# folder that actually holds the engine.
$productRoot = $env:DREAMSKIN_PRODUCT_ROOT
$anchorState = $env:DREAMSKIN_STATE_ROOT
if ($productRoot -and -not $anchorState -and -not (Test-Path -LiteralPath (Join-Path $productRoot 'Data\engine\scripts\theme-windows.ps1') -PathType Leaf)) {
    $productRoot = $null
}
$probe = $PSScriptRoot
for ($index = 0; -not $productRoot -and $index -lt 4; $index++) {
    $probe = Split-Path -Parent $probe
    if (-not $probe) { break }
    if (Test-Path -LiteralPath (Join-Path $probe 'Data\engine\scripts\theme-windows.ps1') -PathType Leaf) {
        $productRoot = $probe
        break
    }
}
if (-not $productRoot) { throw 'The Dream Skin product root was not found.' }
$sourceRoot = Join-Path $productRoot 'source'
$stateRoot = if ($env:DREAMSKIN_STATE_ROOT) { $env:DREAMSKIN_STATE_ROOT } else { Join-Path $productRoot 'Data' }
$engineScripts = Join-Path $stateRoot 'engine\scripts'
$utf8 = New-Object Text.UTF8Encoding($false)
$env:DREAMSKIN_STATE_ROOT = $stateRoot
try { [Console]::OutputEncoding = $utf8 } catch { }

$result = [ordered]@{ ok = $false; action = $Action; message = ''; details = $null }
try {
    # Keep the module roots so the engine's SHA-256 helper resolves here and in
    # the child processes this bridge starts.
    if ([string]::IsNullOrWhiteSpace($env:PSModulePath)) {
        $env:PSModulePath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules'
    }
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
    . (Join-Path $engineScripts 'localization-windows.ps1')
    $paths = Get-DreamSkinThemePaths -StateRoot $stateRoot
    $preferencesPath = Join-Path $stateRoot 'theme-preferences.json'

    # A watcher exits when its renderer reloads ("original CDP browser identity
    # closed"), and nothing used to bring it back, so the window silently lost
    # its skin and every visible verification afterwards failed. Make sure the
    # live window has a watcher before any action that expects a skinned window.
    function Ensure-DreamSkinWatcher {
        $statePath = Join-Path $stateRoot 'state.json'
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return }
        Sync-DreamSkinLiveState -StatePath $statePath
        $state = $null
        try { $state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
        $port = 0
        if ($state.PSObject.Properties['port']) { [void][int]::TryParse("$($state.port)", [ref]$port) }
        $browserId = if ($state.PSObject.Properties['browserId']) { "$($state.browserId)" } else { '' }
        if ($port -le 0 -or $browserId -notmatch '^[0-9a-fA-F-]{36}$') { return }
        $injector = Join-Path $engineScripts 'injector.mjs'
        $nodeExecutable = Join-Path $productRoot 'Dependencies\Node\node.exe'
        if (-not (Test-Path -LiteralPath $nodeExecutable -PathType Leaf)) {
            $nodeExecutable = (Get-Command node.exe -CommandType Application -TotalCount 1 -ErrorAction Stop).Source
        }
        if (-not (Test-Path -LiteralPath $nodeExecutable -PathType Leaf)) { return }
        $running = Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object {
            $_.CommandLine -and $_.CommandLine -like '*injector.mjs*' -and
            $_.CommandLine -like '*--watch*' -and $_.CommandLine -like "*$browserId*"
        } | Select-Object -First 1
        if ($running) { return }
        $log = Join-Path $productRoot ('work\panel-watcher-' + $port + '.log')
        $arguments = @($injector, '--watch', '--port', "$port", '--browser-id', $browserId,
            '--theme-dir', $paths.Active, '--pause-file', $paths.PauseFile)
        $line = ConvertTo-DreamSkinArgumentLine -Arguments $arguments
        Start-Process -FilePath $nodeExecutable -ArgumentList $line -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $log -RedirectStandardError ($log + '.err') | Out-Null
        Start-Sleep -Milliseconds 1800
    }

    function Sync-DreamSkinLiveState {
        # Parallel desktops only write their own work\parallel-desktops\<mode>\launch.json,
        # so state.json keeps pointing at whichever window the installer opened. A stale
        # identity makes Ensure-DreamSkinWatcher spawn a watcher that can never connect,
        # and it can no longer bring back a watcher that died. Re-point the state at the
        # window that is genuinely serving CDP right now.
        param([Parameter(Mandatory = $true)][string]$StatePath)
        $live = $null
        foreach ($candidate in @(9337, 9338)) {
            try {
                $version = Invoke-RestMethod -Uri ("http://127.0.0.1:$candidate/json/version") -TimeoutSec 2 -ErrorAction Stop
            } catch { continue }
            $debug = $version.PSObject.Properties["webSocketDebuggerUrl"]
            if (-not $debug) { continue }
            $idMatch = [regex]::Match([string]$debug.Value, '([0-9a-fA-F-]{36})')
            if (-not $idMatch.Success) { continue }
            $live = [pscustomobject]@{ Port = $candidate; BrowserId = $idMatch.Groups[1].Value }
            break
        }
        if ($null -eq $live) { return }
        $state = $null
        try { $state = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
        if ($null -eq $state) { return }
        $currentPort = 0
        if ($state.PSObject.Properties["port"]) { [void][int]::TryParse("$($state.port)", [ref]$currentPort) }
        $currentBrowserId = if ($state.PSObject.Properties["browserId"]) { "$($state.browserId)" } else { '' }
        if ($currentPort -eq $live.Port -and $currentBrowserId -ceq $live.BrowserId) { return }
        $watcher = Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandLine -and $_.CommandLine -like '*injector.mjs*' -and $_.CommandLine -like "*$($live.BrowserId)*"
        } | Select-Object -First 1
        $state.port = $live.Port
        $state.browserId = $live.BrowserId
        $state.injectorPid = if ($watcher) { [int]$watcher.ProcessId } else { 0 }
        try {
            $json = $state | ConvertTo-Json -Depth 8
            [IO.File]::WriteAllText($StatePath, $json, $utf8)
        } catch { }
    }

    function Show-DreamSkinLiveWindow {
        # A skin change lands in the renderer but a minimized window shows nothing, so
        # the whole action looks like a no-op. Restore only a minimized window: a
        # visible one keeps the foreground, or dragging the slider would yank the panel
        # out of front on every tick.
        $statePath = Join-Path $stateRoot 'state.json'
        if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return }
        $port = 0
        try {
            $state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($state.PSObject.Properties["port"]) { [void][int]::TryParse("$($state.port)", [ref]$port) }
        } catch { return }
        if ($port -le 0) { return }
        $listener = $null
        try { $listener = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction Stop | Select-Object -First 1 } catch { return }
        if (-not $listener) { return }
        $owner = Get-Process -Id ([int]$listener.OwningProcess) -ErrorAction SilentlyContinue
        if (-not $owner) { return }
        $handle = $owner.MainWindowHandle
        if ([IntPtr]::Zero -eq $handle) { return }
        if (-not ('DreamSkin.WindowRestore' -as [type])) {
            Add-Type -Namespace DreamSkin -Name WindowRestore -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
"@ -ErrorAction Stop
        }
        if ([DreamSkin.WindowRestore]::IsIconic($handle)) {
            [void][DreamSkin.WindowRestore]::ShowWindow($handle, 9)
            Start-Sleep -Milliseconds 700
        }
    }


    switch ($Action) {
        'Apply' {
            if (-not $ThemeDirectory) { throw 'A theme directory is required.' }
            Ensure-DreamSkinWatcher
            # The saved theme becomes the active theme. Both desktops watch the
            # same active directory, so the change reaches them live. A paused
            # skin would swallow the change, so applying always shows it.
            Use-DreamSkinSavedTheme -ThemeDirectory $ThemeDirectory -StateRoot $stateRoot
            Set-DreamSkinPaused -Paused $false -StateRoot $stateRoot
            $active = Read-DreamSkinTheme -ThemeDirectory (Join-Path $stateRoot 'active-theme')
            $result.ok = $true
            $result.message = '已应用并继续显示，OpenAI 与 Magpie 两端同步切换。'
            $result.details = [ordered]@{ id = $active.Theme.id; name = $active.Theme.name }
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
            if (-not $Version) { throw '请填写社区主题版本号或详情页地址。' }
            # The one-click baseline verifies a skinned window, so the watcher
            # has to exist before the engine reaches its verification step.
            Ensure-DreamSkinWatcher
            # Accept a bare ver_ id or a dreamskin.cc detail link.
            $candidate = $Version.Trim()
            if ($candidate -match '/themes/(ver_[a-z0-9]{8,64})') { $candidate = $Matches[1] }
            if ($candidate -notmatch '^ver_[a-z0-9]{8,64}$') { throw '社区主题版本号无效，应为 ver_… 或主题详情页地址。' }
            $uri = 'dreamskin://apply?version=' + $candidate
            $communityScript = Join-Path $engineScripts 'apply-community-theme.ps1'
            if (-not (Test-Path -LiteralPath $communityScript -PathType Leaf)) { throw 'The community apply script is missing.' }
            # The engine script itself points state.json at a live window for the
            # duration of the apply and restores it afterwards. Writing a parallel
            # desktop's port there permanently makes the engine's own start script
            # reuse that port and put its cdp-profile window on it.
            # NonInteractive keeps the confirmation dialog out of this request while
            # still running the engine's download, hash, import and rollback path.
            # Native stderr must not terminate the action: with ErrorActionPreference
            # Stop, merging 2>&1 would throw on the engine's first stderr line and
            # hide the JSON result.
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $raw = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $communityScript `
                    -Uri $uri -NonInteractive -Json 2>&1
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            $text = ($raw | Out-String).Trim()
            $parsed = $null
            foreach ($line in ($text -split "`r?`n")) {
                $trimmed = $line.Trim()
                if (-not $trimmed.StartsWith('{')) { continue }
                try { $parsed = $trimmed | ConvertFrom-Json } catch { }
            }
            if ($null -ne $parsed -and $parsed.ok) {
                if ($parsed.canceled) {
                    $result.message = '已取消应用。'
                    break
                }
                $result.ok = $true
                $result.message = "社区主题已应用：$($parsed.name)。"
                $result.details = $parsed
            } else {
                $detail = if ($null -ne $parsed) {
                    (("$($parsed.message) $($parsed.error)").Trim())
                } else { $text }
                $detail = ($detail -replace '\s+', ' ').Trim()
                if ($detail -match 'not the exact theme currently visible') {
                    throw '当前 Codex 窗口显示的外观和主题库里的当前主题对不上（或桌面端没在运行）。先点一次「应用」刷新，再试社区主题。'
                }
                if ($detail -match 'requires an active, unpaused') {
                    throw '皮肤处于暂停状态，请先点「继续显示」再应用社区主题。'
                }
                throw $detail
            }
        }
        'Pause' {
            Ensure-DreamSkinWatcher
            Set-DreamSkinPaused -Paused $true -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已暂停皮肤显示，两端同时暂停。'
        }
        'Resume' {
            Ensure-DreamSkinWatcher
            Set-DreamSkinPaused -Paused $false -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已恢复皮肤显示。'
        }
        'Transparency' {
            if (-not $ThemeId -or $ThemeId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$') {
                throw 'A valid theme id is required.'
            }
            if ($Value -lt 0 -or $Value -gt 100) { throw 'Transparency must be between 0 and 100.' }
            Ensure-DreamSkinWatcher
            Show-DreamSkinLiveWindow
            $directory = Join-Path $paths.Saved $ThemeId
            if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
                throw 'The theme was not found in the saved library.'
            }
            $data = $null
            if (Test-Path -LiteralPath $preferencesPath -PathType Leaf) {
                $data = Get-Content -LiteralPath $preferencesPath -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            if ($null -eq $data -or $data.schemaVersion -ne 1 -or $null -eq $data.themes) {
                $data = [pscustomobject]@{ schemaVersion = 1; themes = [pscustomobject]@{} }
            }
            $themes = [ordered]@{}
            if ($data.themes) {
                foreach ($property in $data.themes.PSObject.Properties) {
                    $themes[$property.Name] = $property.Value
                }
            }
            $themes[$ThemeId] = [pscustomobject]@{ transparency = [int]$Value }
            $payload = [ordered]@{ schemaVersion = 1; themes = $themes }
            $json = $payload | ConvertTo-Json -Depth 6
            $temporary = $preferencesPath + '.tmp'
            [IO.File]::WriteAllText($temporary, $json, $utf8)
            Move-Item -LiteralPath $temporary -Destination $preferencesPath -Force
            $result.ok = $true
            $result.message = "透明度已设为 $Value%，约一秒内两端刷新。"
            $result.details = [ordered]@{ themeId = $ThemeId; transparency = [int]$Value }
        }
        'Delete' {
            if (-not $ThemeDirectory) { throw 'A theme directory is required.' }
            $leaf = Split-Path -Leaf $ThemeDirectory
            if (-not $leaf -or $leaf -match '[\\/:*?"<>|]' -or $leaf.StartsWith('.')) {
                throw 'The theme directory name is not safe to remove.'
            }
            $target = Join-Path $paths.Saved $leaf
            if (-not (Test-Path -LiteralPath $target -PathType Container)) { throw 'The theme was not found.' }
            $active = $null
            try { $active = Read-DreamSkinTheme -ThemeDirectory $paths.Active -SkipImageMetadata } catch { }
            if ($null -ne $active -and $null -ne $active.Theme -and $active.Theme.id -eq $leaf) {
                throw '这个主题正在使用中，请先切换到别的主题再删除。'
            }
            Remove-DreamSkinManagedDirectoryVerified -Path $target -Root $paths.Root
            $result.ok = $true
            $result.message = "已删除主题 $leaf。"
            $result.details = [ordered]@{ directory = $leaf }
        }
        'Save' {
            if (-not $Name) { throw 'A theme name is required.' }
            $saved = Save-DreamSkinCurrentTheme -Name $Name -StateRoot $stateRoot
            $result.ok = $true
            $result.message = "已保存当前主题：$($saved.Theme.name)。"
            $result.details = [ordered]@{ id = $saved.Theme.id; name = $saved.Theme.name }
        }
        'OpenThemes' {
            Start-Process -FilePath explorer.exe -ArgumentList (ConvertTo-DreamSkinProcessArgument -Value $paths.Saved) | Out-Null
            $result.ok = $true
            $result.message = '已打开主题文件夹。'
        }
        'OpenImages' {
            Start-Process -FilePath explorer.exe -ArgumentList (ConvertTo-DreamSkinProcessArgument -Value $paths.Images) | Out-Null
            $result.ok = $true
            $result.message = '已打开图片文件夹。'
        }
        'CheckUpdate' {
            $script = Join-Path $engineScripts 'check-update.ps1'
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $raw = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $script -Json 2>&1
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            $text = ($raw | Out-String).Trim()
            $update = $null
            try { $update = $text | ConvertFrom-Json } catch { }
            $result.ok = $true
            if ($update) {
                $result.message = if ($update.updateAvailable) { "有新版本 $($update.latestVersion)。" } else { "已是最新版本 $($update.currentVersion)。" }
                $result.details = $update
            } else {
                $result.message = '检查更新完成。'
                $result.details = [ordered]@{ output = $text }
            }
        }
        'Autostart' {
            $startupShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'Codex Dream Skin.lnk'
            $enabled = $Enabled -eq 'true'
            if (-not $enabled) {
                Remove-Item -LiteralPath $startupShortcut -Force -ErrorAction SilentlyContinue
                $result.ok = $true
                $result.message = '已关闭登录时启动。'
            } else {
                $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
                $trayScript = Join-Path $engineScripts 'tray-dream-skin.ps1'
                if (-not (Test-Path -LiteralPath $trayScript -PathType Leaf)) { throw 'The tray script is missing.' }
                $shell = New-Object -ComObject WScript.Shell
                $shortcut = $shell.CreateShortcut($startupShortcut)
                $shortcut.TargetPath = $powershell
                $shortcut.Arguments = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File `"$trayScript`""
                $shortcut.WorkingDirectory = $stateRoot
                $shortcut.Description = 'Start Codex Dream Skin in the notification area'
                $shortcut.Save()
                $result.ok = $true
                $result.message = '已开启登录时启动。'
            }
            $result.details = [ordered]@{ enabled = $enabled }
        }
        'Language' {
            if ($Language -notin @('system', 'en-US', 'zh-CN')) { throw 'Unsupported language selection.' }
            Set-DreamSkinLanguage -Language $Language -StateRoot $stateRoot
            $result.ok = $true
            $result.message = "界面语言已设为 $Language，托盘与面板下次打开时生效。"
            $result.details = [ordered]@{ language = $Language }
        }
        'Close' {
            if ($Port -lt 1024 -or $Port -gt 65535) { throw 'A desktop port is required.' }
            $closeScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'local-install\Close-DreamSkinDesktop.ps1'
            if (-not (Test-Path -LiteralPath $closeScript -PathType Leaf)) {
                $closeScript = Join-Path $sourceRoot 'local-install\Close-DreamSkinDesktop.ps1'
            }
            if (-not (Test-Path -LiteralPath $closeScript -PathType Leaf)) { throw 'The close helper is missing.' }
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $raw = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $closeScript -Port $Port -Force 2>&1
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            $text = (($raw | Out-String).Trim() -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
            if ($text -notmatch 'free') { throw ($text | Out-String).Trim() }
            $result.ok = $true
            $result.message = "已关闭端口 $Port 上的桌面。"
            $result.details = [ordered]@{ port = $Port }
        }
        'Links' {
            $result.ok = $true
            $result.message = '社区入口。'
            $result.details = [ordered]@{
                gallery = 'https://dreamskin.cc/gallery'
                studio  = 'https://dreamskin.cc/studio'
                site    = 'https://dreamskin.cc'
            }
        }
        'Status' {
            $paused = Test-DreamSkinPaused -StateRoot $stateRoot
            $result.ok = $true
            $result.message = if ($paused) { '皮肤已暂停。' } else { '皮肤显示中。' }
            $result.details = [ordered]@{ paused = [bool]$paused }
        }
    }
} catch {
    $result.ok = $false
    $result.message = $_.Exception.Message
}
Write-Output ($result | ConvertTo-Json -Depth 8 -Compress)
