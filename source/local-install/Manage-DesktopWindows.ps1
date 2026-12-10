[CmdletBinding()]
param(
    [switch]$List,
    [ValidateSet('OpenAI','Magpie')][string]$TrayMode,
    [ValidateSet('OpenAI','Magpie')][string]$AuditTargets
)

$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
. (Join-Path (Get-DesktopEngineScripts -ProductRoot $productRoot) 'common-windows.ps1')
$install = Get-DreamSkinCodexInstall
$profileRoles = @{
    (Join-Path $productRoot 'Data\desktop-profiles\Magpie') = 'Magpie 备用桌面'
    (Join-Path $productRoot 'Data\desktop-profiles\OpenAIEffort') = 'OpenAI 官方桌面'
    (Join-Path $productRoot 'Data\desktop-profiles\OpenAI') = '旧 OpenAI 测试窗口'
    (Join-Path $productRoot 'work\parallel-desktops-20261203\magpie-renderer-probe') = '旧 Magpie 测试窗口'
}
$roleProfiles = @{
    'OpenAI 官方桌面' = (Join-Path $productRoot 'Data\desktop-profiles\OpenAIEffort')
    'Magpie 备用桌面' = (Join-Path $productRoot 'Data\desktop-profiles\Magpie')
}

# Chromium quotes --user-data-dir differently between process generations.
# Read the value instead of matching the whole token.
function Get-ProfileFromCommandLine {
    param([AllowNull()][string]$CommandLine)
    if (-not $CommandLine) { return $null }
    $index = $CommandLine.IndexOf('--user-data-dir=')
    if ($index -lt 0) { return $null }
    $rest = $CommandLine.Substring($index + '--user-data-dir='.Length)
    if ($rest.StartsWith('"')) {
        $end = $rest.IndexOf('"', 1)
        if ($end -lt 0) { return $null }
        return $rest.Substring(1, $end - 1)
    }
    # The whole option may be quoted, so the value ends at the next quote.
    $end = $rest.IndexOf('"')
    if ($end -ge 0) { return $rest.Substring(0, $end).Trim() }
    $space = $rest.IndexOf(' ')
    if ($space -ge 0) { return $rest.Substring(0, $space).Trim() }
    return $rest.Trim()
}

function Test-SamePath {
    param([AllowNull()][string]$Left, [AllowNull()][string]$Right)
    if (-not $Left -or -not $Right) { return $false }
    try {
        $a = [IO.Path]::GetFullPath($Left).TrimEnd('\')
        $b = [IO.Path]::GetFullPath($Right).TrimEnd('\')
    } catch { return $false }
    return [string]::Equals($a, $b, [StringComparison]::OrdinalIgnoreCase)
}

function Get-DesktopRows {
    $rows = @()
    foreach ($instance in (Get-DreamSkinCodexProcesses -Codex $install)) {
        $cmd = $instance.CommandLine
        if (-not $cmd -or $cmd -match '(?:^|\s)"?--type(?:=|\s)') { continue }
        $profile = Get-ProfileFromCommandLine $cmd
        $role = $null
        $scoped = $false
        foreach ($candidate in $profileRoles.Keys) {
            if (Test-SamePath -Left $profile -Right $candidate) {
                $role = $profileRoles[$candidate]
                $scoped = $true
                break
            }
        }
        if (-not $role -and $cmd.Trim().Trim('"') -ieq $install.Executable) { $role = 'OpenAI 官方桌面' }
        if (-not $role) { continue }
        $process = Get-Process -Id $instance.ProcessId -ErrorAction SilentlyContinue
        if (-not $process) { continue }
        try {
            $rows += [pscustomobject]@{
                Role = $role
                ProcessId = $process.Id
                Started = $process.StartTime
                State = $(if ($process.MainWindowHandle -eq 0) { '后台' } else { '有窗口' })
                Profile = $profile
                Scoped = $scoped
            }
        } catch [InvalidOperationException] { continue } finally { $process.Dispose() }
    }
    return $rows
}

# A role can match a skinned profile instance and a plain Store instance at the
# same time. The tray always follows the skinned one.
function Get-RoleRow {
    param([Parameter(Mandatory = $true)][string]$Role)
    $rows = @(Get-DesktopRows | Where-Object Role -ceq $Role)
    if ($rows.Count -eq 0) { return $null }
    $scoped = @($rows | Where-Object Scoped)
    if ($scoped.Count -ge 1) { $rows = $scoped }
    return (@($rows | Sort-Object Started -Descending)[0])
}

function Get-DescendantProcessIds {
    param([Parameter(Mandatory = $true)][int]$RootProcessId)
    $children = @{}
    foreach ($process in (Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)) {
        $parent = [int]$process.ParentProcessId
        # Processes without a live parent would pull the whole system tree in.
        if ($parent -le 0) { continue }
        if (-not $children.ContainsKey($parent)) { $children[$parent] = @() }
        $children[$parent] += $process
    }
    $result = @()
    $seen = @{}
    $queue = @($RootProcessId)
    $seen[$RootProcessId] = $true
    $guard = 0
    while ($queue.Count -gt 0 -and $guard -lt 512) {
        $guard++
        $current = $queue[0]
        $queue = @($queue | Select-Object -Skip 1)
        $next = $children[$current]
        if (-not $next) { continue }
        foreach ($child in @($next)) {
            if (-not $child) { continue }
            $childId = [int]$child.ProcessId
            if ($childId -le 0 -or $seen.ContainsKey($childId)) { continue }
            $seen[$childId] = $true
            $result += $childId
            $queue += $childId
        }
    }
    return $result
}

# Every process that belongs to one desktop. Nothing outside this set is ever
# stopped, so the other desktop and the shared gateway stay untouched.
function Get-DesktopStopTargets {
    param([Parameter(Mandatory = $true)]$Row)
    $targets = @{}
    $targets[[int]$Row.ProcessId] = $true
    foreach ($item in (Get-DreamSkinCodexProcesses -Codex $install)) {
        $cmd = $item.CommandLine
        if (-not $cmd -or -not $Row.Profile) { continue }
        $profile = Get-ProfileFromCommandLine $cmd
        if ($profile -and (Test-SamePath -Left $profile -Right $Row.Profile)) {
            $targets[[int]$item.ProcessId] = $true
        }
    }
    foreach ($childId in (Get-DescendantProcessIds -RootProcessId ([int]$Row.ProcessId))) {
        $targets[[int]$childId] = $true
    }
    return @($targets.Keys | Sort-Object -Descending)
}

# Closing only the browser process leaves renderers and the app-server behind.
# They keep the profile lock and the debug port, so the next launch fails.
function Stop-DesktopProcesses {
    param([Parameter(Mandatory = $true)]$Row)
    foreach ($targetId in (Get-DesktopStopTargets -Row $Row)) {
        try { Stop-Process -Id $targetId -Force -ErrorAction SilentlyContinue } catch { }
    }
}

# Ends one desktop without any confirmation dialog. Returns $null on success.
function Stop-Desktop {
    param([Parameter(Mandatory = $true)]$Row)
    $process = $null
    try {
        $process = Get-Process -Id $Row.ProcessId -ErrorAction Stop
        [void]$process.Handle
        if ($process.HasExited) { return $null }
        if ($Row.Started -and $process.StartTime -ne $Row.Started) { return '窗口状态已变化，请刷新后重试。' }
        [void]$process.CloseMainWindow()
        [void]$process.WaitForExit(1500)
        Stop-DesktopProcesses -Row $Row
        $deadline = [DateTime]::UtcNow.AddSeconds(5)
        while ([DateTime]::UtcNow -lt $deadline) {
            if (-not (Get-Process -Id $Row.ProcessId -ErrorAction SilentlyContinue)) { return $null }
            Start-Sleep -Milliseconds 200
        }
        return '桌面进程仍在运行。'
    } catch {
        return '无法完成退出：' + $_.Exception.Message
    } finally {
        if ($process) { $process.Dispose() }
    }
}

if ($List) { Get-DesktopRows; return }

if ($AuditTargets) {
    # Read-only preview of what a tray exit would stop.
    $auditRole = if ($AuditTargets -eq 'Magpie') { 'Magpie 备用桌面' } else { 'OpenAI 官方桌面' }
    $auditRow = Get-RoleRow -Role $auditRole
    if (-not $auditRow) { Write-Output "no running desktop for $auditRole"; return }
    Write-Output ("target desktop: {0} pid {1} profile {2}" -f $auditRow.Role, $auditRow.ProcessId, $auditRow.Profile)
    $targets = @(Get-DesktopStopTargets -Row $auditRow)
    Write-Output ("processes that would be stopped: {0}" -f $targets.Count)
    foreach ($targetId in $targets) {
        $info = Get-CimInstance Win32_Process -Filter "ProcessId = $targetId" -ErrorAction SilentlyContinue
        if ($info) {
            Write-Output ("  {0,-7} {1,-34} parent {2}" -f $targetId, $info.Name, $info.ParentProcessId)
        } else {
            Write-Output ("  {0,-7} (already gone)" -f $targetId)
        }
    }
    return
}

if (-not $TrayMode) {
    Write-Output 'This helper only runs as a tray icon. Use -List or -AuditTargets to inspect the desktops.'
    return
}

if ($TrayMode) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $role = switch ($TrayMode) {
        OpenAI { 'OpenAI 官方桌面' }
        Magpie { 'Magpie 备用桌面' }
    }
    $runRoot = Join-Path $productRoot ('work\parallel-desktops\' + $TrayMode)
    $logPath = Join-Path $runRoot 'tray.log'
    $logEncoding = New-Object Text.UTF8Encoding($false)
    function Write-TrayLog {
        param([string]$Message)
        try {
            if (-not (Test-Path -LiteralPath $runRoot -PathType Container)) { return }
            $line = '[{0}] {1}{2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message, [Environment]::NewLine
            [IO.File]::AppendAllText($logPath, $line, $logEncoding)
        } catch { }
    }

    $mutex = [Threading.Mutex]::new($false, "Local\DreamSkin.DesktopTray.$TrayMode")
    $owned = $false
    $notify = $null
    $menu = $null
    $timer = $null
    $icon = $null
    $script:boundRow = $null
    $script:boundProcess = $null
    try {
        # One helper per desktop. A helper that outlived its desktop is replaced
        # instead of blocking the new one and leaving the tray empty.
        foreach ($old in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and
                $_.CommandLine -match 'Manage-DesktopWindows\.ps1' -and
                $_.CommandLine -match ('-TrayMode\s+' + $TrayMode + '(\s|$)') })) {
            Write-TrayLog "replacing stale tray helper pid $($old.ProcessId)"
            try { Stop-Process -Id $old.ProcessId -Force -ErrorAction Stop } catch { }
        }
        $mutexDeadline = [DateTime]::UtcNow.AddSeconds(10)
        while ([DateTime]::UtcNow -lt $mutexDeadline) {
            try { $owned = $mutex.WaitOne(500) } catch [Threading.AbandonedMutexException] { $owned = $true }
            if ($owned) { break }
        }
        if (-not $owned) { Write-TrayLog 'the tray mutex stayed busy'; return }

        $deadline = [DateTime]::UtcNow.AddSeconds(120)
        $row = $null
        while (-not $row) {
            $row = Get-RoleRow -Role $role
            if ($row) { break }
            if ([DateTime]::UtcNow -ge $deadline) {
                Write-TrayLog "no running desktop matched $role"
                return
            }
            Start-Sleep -Milliseconds 500
        }
        $desktop = Get-Process -Id $row.ProcessId -ErrorAction SilentlyContinue
        if (-not $desktop) { Write-TrayLog 'the matched desktop already exited'; return }
        [void]$desktop.Handle
        if ($desktop.HasExited -or $desktop.StartTime -ne $row.Started) {
            Write-TrayLog 'the matched desktop changed while binding'
            return
        }
        $script:boundRow = $row
        $script:boundProcess = $desktop
        Write-TrayLog "bound to pid $($row.ProcessId) profile $($row.Profile)"

        Add-Type -Path (Join-Path $PSScriptRoot 'DesktopShell.cs')
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class DesktopTrayIcon { [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon); }'
        $spec = if ($TrayMode -eq 'Magpie') { @('Magpie','M','#8043A4') } else { @('OpenAI','O','#2465AB') }
        $bitmap = [Drawing.Bitmap]::new(32,32)
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        $font = [Drawing.Font]::new('Segoe UI',18,[Drawing.FontStyle]::Bold,[Drawing.GraphicsUnit]::Pixel)
        $brush = [Drawing.SolidBrush]::new([Drawing.ColorTranslator]::FromHtml($spec[2]))
        $format = [Drawing.StringFormat]::new()
        $format.Alignment = $format.LineAlignment = 'Center'
        try {
            $graphics.SmoothingMode = 'AntiAlias'
            $graphics.FillEllipse($brush,0,0,32,32)
            $graphics.DrawString($spec[1],$font,[Drawing.Brushes]::White,[Drawing.RectangleF]::new(0,0,32,32),$format)
            $handle = $bitmap.GetHicon()
            try { $icon = [Drawing.Icon]::FromHandle($handle).Clone() }
            finally { [void][DesktopTrayIcon]::DestroyIcon($handle) }
        } finally { $format.Dispose(); $brush.Dispose(); $font.Dispose(); $graphics.Dispose(); $bitmap.Dispose() }

        $menu = [Windows.Forms.ContextMenuStrip]::new()
        $restoreItem = $menu.Items.Add('恢复窗口')
        $restoreItem.add_Click({
            $bound = $script:boundProcess
            if (-not $bound -or $bound.HasExited) { return }
            $bound.Refresh()
            $window = [CodexDreamSkin.DesktopShell]::FindWindow($bound.Id)
            if ($window -eq [IntPtr]::Zero) { $window = $bound.MainWindowHandle }
            if ($window -ne [IntPtr]::Zero) {
                [CodexDreamSkin.DesktopShell]::Focus($window)
                Start-Sleep -Milliseconds 300
                if (-not [CodexDreamSkin.DesktopShell]::IsVisible($window)) {
                    Write-TrayLog 'the window stayed hidden, waking the profile'
                    $launcher = Join-Path $productRoot 'App\DreamSkin.Desktop.exe'
                    Start-Process -FilePath $launcher -ArgumentList $TrayMode -WindowStyle Hidden
                }
            } else {
                $launcher = Join-Path $productRoot 'App\DreamSkin.Desktop.exe'
                Start-Process -FilePath $launcher -ArgumentList $TrayMode -WindowStyle Hidden
            }
        })
        $exitItem = $menu.Items.Add("退出 $role")
        # Right-click exit ends the desktop straight away: no confirmation, no
        # second prompt, and no leftover processes for the task manager.
        $exitItem.add_Click({
            $bound = $script:boundRow
            if (-not $bound) { return }
            $problem = Stop-Desktop -Row $bound
            if ($problem) {
                $notify.ShowBalloonTip(3500, "Codex · $role", $problem, 'Error')
                Write-TrayLog "exit failed: $problem"
            } else {
                Write-TrayLog "exited pid $($bound.ProcessId)"
            }
        })
        $notify = [Windows.Forms.NotifyIcon]::new()
        $notify.Icon = $icon
        $notify.Text = "Codex · $role"
        $notify.ContextMenuStrip = $menu
        $notify.add_MouseClick({
            param($sender,$eventArgs)
            if ($eventArgs.Button -ne 'Left') { return }
            $bound = $script:boundProcess
            if (-not $bound -or $bound.HasExited) { return }
            $bound.Refresh()
            $window = [CodexDreamSkin.DesktopShell]::FindWindow($bound.Id)
            if ($window -eq [IntPtr]::Zero) { $window = $bound.MainWindowHandle }
            if ($window -ne [IntPtr]::Zero) {
                Write-TrayLog "left click: window $window iconic=$([CodexDreamSkin.DesktopShell]::IsIconicState($window))"
                [CodexDreamSkin.DesktopShell]::Focus($window)
                Start-Sleep -Milliseconds 300
                if (-not [CodexDreamSkin.DesktopShell]::IsVisible($window)) {
                    Write-TrayLog 'the window stayed hidden, waking the profile'
                    $launcher = Join-Path $productRoot 'App\DreamSkin.Desktop.exe'
                    Start-Process -FilePath $launcher -ArgumentList $TrayMode -WindowStyle Hidden
                }
            } else {
                Write-TrayLog 'left click: no window, waking the profile'
                # Activate the same Electron profile so it can restore its hidden renderer.
                $launcher = Join-Path $productRoot 'App\DreamSkin.Desktop.exe'
                Start-Process -FilePath $launcher -ArgumentList $TrayMode -WindowStyle Hidden
            }
        })
        $timer = [Windows.Forms.Timer]::new()
        $timer.Interval = 500
        $script:refreshNativeTrayAfter = [DateTime]::MinValue
        $timer.add_Tick({
            $bound = $script:boundProcess
            if (-not $bound -or $bound.HasExited) {
                # The desktop may have been replaced by a new launch. Follow it
                # instead of leaving the tray empty.
                $next = Get-RoleRow -Role $role
                if ($next -and $script:boundRow -and $next.ProcessId -ne $script:boundRow.ProcessId) {
                    $process = Get-Process -Id $next.ProcessId -ErrorAction SilentlyContinue
                    if ($process) {
                        [void]$process.Handle
                        if (-not $process.HasExited -and $process.StartTime -eq $next.Started) {
                            if ($script:boundProcess) { $script:boundProcess.Dispose() }
                            $script:boundRow = $next
                            $script:boundProcess = $process
                            Write-TrayLog "rebound to pid $($next.ProcessId)"
                            return
                        }
                        $process.Dispose()
                    }
                }
                $notify.Visible = $false
                [Windows.Forms.Application]::ExitThread()
                return
            }
            if ([DateTime]::UtcNow -ge $script:refreshNativeTrayAfter) {
                [CodexDreamSkin.DesktopShell]::RemoveNativeTrayIcon($bound.Id)
                $script:refreshNativeTrayAfter = [DateTime]::UtcNow.AddSeconds(5)
            }
        })
        $notify.Visible = $true
        $timer.Start()
        Write-TrayLog 'tray icon visible'
        [Windows.Forms.Application]::Run()
    } catch {
        Write-TrayLog ('tray helper failed: ' + $_.Exception.Message)
    } finally {
        if ($timer) { $timer.Dispose() }
        if ($notify) { $notify.Visible = $false; $notify.Dispose() }
        if ($menu) { $menu.Dispose() }
        if ($icon) { $icon.Dispose() }
        if ($script:boundProcess) { $script:boundProcess.Dispose() }
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
    return
}
