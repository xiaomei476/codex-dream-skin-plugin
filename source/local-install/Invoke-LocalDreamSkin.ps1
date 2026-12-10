[CmdletBinding()]
param(
    [ValidateSet('Prepare','Install','Tray','Start','Verify','Restore','Status','Community')]
    [string]$Action = 'Tray',
    [string]$Uri,
    [ValidateRange(1024,65535)][int]$Port = 9335,
    [switch]$Plan
)
$ErrorActionPreference = 'Stop'
# A browser protocol launch starts with a minimal environment; keep the module
# roots so the engine's SHA-256 helper resolves in this process and its children.
if ([string]::IsNullOrWhiteSpace($env:PSModulePath)) {
    $env:PSModulePath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules'
}
if ($Action -eq 'Community' -and $Uri -cnotmatch '\Adreamskin://apply/?\?version=ver_[a-z0-9]{8,64}\z') {
    throw 'Invalid DreamSkin community URI; only a canonical theme version is accepted.'
}
if ($Action -ne 'Community' -and $PSBoundParameters.ContainsKey('Uri')) {
    throw 'A community URI is accepted only for the Community action.'
}
$sourceRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$productRoot = Get-DesktopProductRoot
$stateRoot = Get-DesktopStateRoot -ProductRoot $productRoot
$workRoot = Join-Path $productRoot 'work'
$nodeRoot = Join-Path $productRoot 'Dependencies\Node'
$engine = Join-Path $stateRoot 'engine'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$scripts = if ($Action -in @('Prepare','Install')) { Join-Path $sourceRoot 'windows\scripts' } else { Join-Path $engine 'scripts' }
$entry = switch ($Action) {
    'Prepare' { 'install-dream-skin.ps1' }
    'Install' { 'install-dream-skin.ps1' }
    'Tray' { 'tray-dream-skin.ps1' }
    'Start' { 'start-dream-skin.ps1' }
    'Verify' { 'verify-dream-skin.ps1' }
    'Restore' { 'restore-dream-skin.ps1' }
    'Community' { 'apply-community-theme.ps1' }
    'Status' { '' }
}
$scriptPath = if ($entry) { Join-Path $scripts $entry } else { '' }
$commandArguments = @('-NoProfile','-STA','-WindowStyle','Hidden','-ExecutionPolicy','RemoteSigned','-File',$scriptPath)
if ($Action -notin @('Status','Community')) { $commandArguments += @('-Port',"$Port") }
switch ($Action) {
    'Prepare' { $commandArguments += @('-PrepareOnly','-NoShortcuts') }
    'Install' { $commandArguments += '-NoShortcuts' }
    'Tray' { $commandArguments += '-ShowWindow' }
    'Start' { $commandArguments += '-PromptRestart' }
    'Verify' { $commandArguments += @('-ScreenshotPath',(Join-Path $workRoot 'theme-verification.png')) }
    'Restore' { $commandArguments += @('-RestoreBaseTheme','-PromptRestart') }
    'Community' { $commandArguments += @('-Uri',$Uri) }
}
$planValue = [ordered]@{
    Action=$Action; WorkingDirectory=$productRoot; StateRoot=$stateRoot
    Executable=$powershell; Arguments=$commandArguments
    TemporaryDirectory=(Join-Path $workRoot 'temp')
    Note='源码配置版本：仅进程级环境；不修改全局 LOCALAPPDATA。Tray 不自动应用皮肤。Start/Restore 可能由应用向用户询问重启。'
}
if ($Plan) { $planValue | ConvertTo-Json -Depth 5; return }
if ($Action -eq 'Status') {
    [ordered]@{
        Prepared=(Test-Path -LiteralPath (Join-Path $engine 'scripts\start-dream-skin.ps1'))
        NativeManagerPresent=(Test-Path -LiteralPath (Join-Path $engine 'assets\theme-manager\DreamSkin.ThemeManager.exe'))
        SkillLinked=(Test-Path -LiteralPath (Join-Path $env:USERPROFILE '.agents\skills\codex-dream-skin\SKILL.md'))
        StateRoot=$stateRoot
        ThemeAppliedState=(Test-Path -LiteralPath (Join-Path $stateRoot 'state.json'))
        Note='state.json 存在不等于当前主题已通过可见性验收；使用 Verify 并人工核对。'
    } | ConvertTo-Json -Depth 4
    return
}
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw '运行文件尚未准备完成。请先完成构建并运行 Prepare。' }
foreach ($directory in @($workRoot,(Join-Path $workRoot 'temp'),(Join-Path $productRoot 'Cache\dotnet-bundle'))) {
    [System.IO.Directory]::CreateDirectory($directory) | Out-Null
}
$savedEnvironment = @{}
$names = @('DREAMSKIN_STATE_ROOT','DOTNET_BUNDLE_EXTRACT_BASE_DIR','TEMP','TMP','PATH')
foreach ($name in $names) { $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name,'Process') }
try {
    $env:DREAMSKIN_STATE_ROOT = $stateRoot
    $env:DOTNET_BUNDLE_EXTRACT_BASE_DIR = Join-Path $productRoot 'Cache\dotnet-bundle'
    $env:TEMP = Join-Path $workRoot 'temp'
    $env:TMP = $env:TEMP
    $env:PATH = $nodeRoot + ';' + $env:PATH
    Push-Location $productRoot
    try {
        if ($Action -eq 'Tray') {
            # Start-Process takes one command line; quote only fixed, locally constructed paths.
            $line = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' + $scriptPath + '" -Port ' + $Port + ' -ShowWindow'
            $child = Start-Process -FilePath $powershell -ArgumentList $line -WorkingDirectory $productRoot -WindowStyle Hidden -RedirectStandardOutput (Join-Path $workRoot 'tray.stdout.log') -RedirectStandardError (Join-Path $workRoot 'tray.stderr.log') -PassThru
            [ordered]@{Action='Tray';Pid=$child.Id;StateRoot=$stateRoot;ThemeApplication='not-requested'} |
                ConvertTo-Json | Set-Content -LiteralPath (Join-Path $workRoot 'tray-launch.json') -Encoding utf8
            Write-Output 'Dream Skin 托盘已启动；此操作没有要求应用主题或重启 Codex。'
        } else {
            # Explicitly avoid allocating a console, including with Windows Terminal
            # selected as the system's default terminal application.
            $startInfo = New-Object System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = $powershell
            $startInfo.WorkingDirectory = $productRoot
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = $true
            $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            $quotedArguments = foreach ($argument in $commandArguments) {
                if ($argument -match '["\r\n\x00]' -or $argument.EndsWith('\')) { throw 'Unsafe process argument.' }
                '"' + $argument + '"'
            }
            $startInfo.Arguments = $quotedArguments -join ' '
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            $child = New-Object System.Diagnostics.Process
            $child.StartInfo = $startInfo
            try {
                if (-not $child.Start()) { throw 'Dream Skin child process did not start.' }
                $stdoutTask = $child.StandardOutput.ReadToEndAsync()
                $stderrTask = $child.StandardError.ReadToEndAsync()
                $child.WaitForExit()
                $stdoutText = $stdoutTask.GetAwaiter().GetResult()
                $stderrText = $stderrTask.GetAwaiter().GetResult()
                $exitStatus = $child.ExitCode
                [IO.File]::WriteAllText((Join-Path $workRoot ($Action.ToLower()+'.log')),($stdoutText+$stderrText),(New-Object Text.UTF8Encoding($false)))
                if ($stdoutText) { Write-Output $stdoutText.TrimEnd() }
                if ($stderrText) { Write-Output $stderrText.TrimEnd() }
            } finally { $child.Dispose() }
            [ordered]@{Action=$Action;ExitCode=$exitStatus;StateRoot=$stateRoot;Time=(Get-Date -Format o)} |
                ConvertTo-Json | Set-Content -LiteralPath (Join-Path $workRoot 'last-operation.json') -Encoding utf8
            if ($exitStatus -ne 0) { throw "Dream Skin 操作失败：$Action，退出码 $exitStatus。详见产品 work 日志。" }
        }
    } finally { Pop-Location }
} finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name,$savedEnvironment[$name],'Process') }
}
