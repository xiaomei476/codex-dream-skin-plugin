from pathlib import Path
import json, shutil, subprocess, time, uuid

root = Path(__file__).resolve().parents[3]
fixture = root / 'work/launcher-tests' / uuid.uuid4().hex
for item in ('App', 'source/local-install', 'Data/engine/scripts', 'work'):
    (fixture / item).mkdir(parents=True, exist_ok=True)
shutil.copy2(root/'App/DreamSkin.Launcher.exe', fixture/'App/DreamSkin.Launcher.exe')
shutil.copy2(root/'source/local-install/Invoke-LocalDreamSkin.ps1', fixture/'source/local-install/Invoke-LocalDreamSkin.ps1')
probe = r'''param([int]$Port,[string]$ScreenshotPath,[string]$Uri)
$ErrorActionPreference='Stop'
Add-Type 'using System; using System.Runtime.InteropServices; public static class ConsoleProbe { [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); }'
$record = [ordered]@{ConsoleWindow=[ConsoleProbe]::GetConsoleWindow().ToInt64();StateRoot=$env:DREAMSKIN_STATE_ROOT;Uri=$Uri;Port=$Port}
$record | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $env:DREAMSKIN_STATE_ROOT '..\work\probe.json') -Encoding utf8
Write-Output 'probe-output'
[Console]::Error.WriteLine('probe-stderr')
'''
for name in ('verify-dream-skin.ps1', 'apply-community-theme.ps1'):
    (fixture/'Data/engine/scripts'/name).write_text(probe, encoding='utf-8-sig')
exe = str(fixture/'App/DreamSkin.Launcher.exe')
def invoke(argument):
    probe_path = fixture/'work/probe.json'
    before = probe_path.stat().st_mtime_ns if probe_path.exists() else 0
    result = subprocess.run([exe, argument], timeout=10)
    assert result.returncode == 0
    deadline = time.monotonic()+15
    while time.monotonic()<deadline:
        if probe_path.exists() and probe_path.stat().st_mtime_ns != before:
            data = json.loads(probe_path.read_text(encoding='utf-8-sig'))
            assert data['ConsoleWindow'] == 0, data
            assert data['StateRoot'] == str(fixture/'Data'), data
            return data
        time.sleep(.1)
    raise AssertionError('No child execution proof')

assert invoke('Verify')['Port'] == 9335
for value in ('dreamskin://apply?version=ver_1234abcd', 'dreamskin://apply/?version=ver_1234abcd'):
    assert invoke(value)['Uri'] == value
for value in ('dreamskin://apply?version=ver_1234abcd&extra=1', 'dreamskin://apply?version=ver_1234abcd" -Action Restore', 'dreamskin://apply?url=https://example.com', 'Start;exit', 'DREAMSKIN://apply?version=ver_1234abcd'):
    assert subprocess.run([exe,value], timeout=10).returncode == 2, value
assert subprocess.run([exe,'Start','extra'], timeout=10).returncode == 2
print('PASS GUI launcher: no child console, E-drive state propagation, both canonical URI forms, six invalid/smuggled requests rejected')
