[CmdletBinding()]
param([ValidateSet(9335,9337,9338)][int]$Port = 9337, [switch]$Force)

# Close a Dream Skin desktop the way a user expects: close its window, then make
# sure the process is gone. Codex keeps running in the background after its
# window closes, which leaves the debug port busy for the next launch.
$ErrorActionPreference = 'Stop'
$listener = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $listener) { Write-Output "port $Port is free"; return }
$processId = [int]$listener.OwningProcess
. (Join-Path $PSScriptRoot 'DesktopPaths.ps1')
$product = Get-DesktopProductRoot
. (Join-Path (Get-DesktopEngineScripts -ProductRoot $product) 'common-windows.ps1')
$codex = Get-DreamSkinCodexInstall
$expected = @(Get-DreamSkinCodexProcesses -Codex $codex | Where-Object { $_.ProcessId -eq $processId -and $_.CommandLine -match "(?:^|\s)--remote-debugging-port=$Port(?:\s|$)" })
if ($expected.Count -ne 1 -or $null -eq (Get-DreamSkinVerifiedCdpIdentity -Port $Port -Codex $codex)) {
    throw 'The listener does not match a verified Dream Skin Codex desktop.'
}
$process = Get-Process -Id $processId -ErrorAction SilentlyContinue
if (-not $process) { Write-Output "port $Port is free"; return }
if ($process.ProcessName -ne 'ChatGPT') { throw "Port $Port is held by $($process.ProcessName), not a Codex desktop." }

if ($process.MainWindowHandle -ne 0) {
    [void]$process.CloseMainWindow()
    $deadline = [DateTime]::UtcNow.AddSeconds(6)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 300
        if (-not (Get-Process -Id $processId -ErrorAction SilentlyContinue)) { break }
    }
}
$still = Get-Process -Id $processId -ErrorAction SilentlyContinue
if ($still) {
    if (-not $Force) {
        Write-Output "window closed, but the app is still running in the background (pid $processId). Re-run with -Force to stop it."
        return
    }
    Stop-Process -Id $processId -Force
}
$deadline = [DateTime]::UtcNow.AddSeconds(6)
while ([DateTime]::UtcNow -lt $deadline) {
    if (-not (Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 300
}
$remaining = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
if ($remaining) { throw "Port $Port is still in use." }
Write-Output "closed; port $Port is free"
