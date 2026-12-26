# Runs every tests/*.tests.ps1 in its own Windows PowerShell 5.1 process, all at the same time.
#
# Usage:  powershell -NoProfile -File tests/run.ps1 [-Only <part of a test file name>]
# Exit:   0 all passed   1 a test file failed, or nothing matched
param([string]$Only = '')
$ErrorActionPreference = 'Stop'
$files = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.tests.ps1' | Where-Object { $_.Name -like "*$Only*" })
if (-not $files.Count) { Write-Output "tests: no test file matches '$Only'"; exit 1 }
$runs = foreach ($f in $files) {
    $out = [IO.Path]::GetTempFileName()
    $p = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$($f.FullName)`"" `
        -RedirectStandardOutput $out -RedirectStandardError "$out.err" -NoNewWindow -PassThru
    $null = $p.Handle   # without this, PowerShell 5.1 loses the exit code
    [pscustomobject]@{ Name = $f.Name; Process = $p; Out = $out }
}
$failed = 0
foreach ($r in $runs) {
    $r.Process.WaitForExit()
    $ok = $r.Process.ExitCode -eq 0
    if (-not $ok) { $failed++ }
    Write-Output "$(if ($ok) { 'ok  ' } else { 'FAIL' }) $($r.Name)"
    Get-Content -LiteralPath $r.Out, "$($r.Out).err" | ForEach-Object { Write-Output "     $_" }
    Remove-Item -LiteralPath $r.Out, "$($r.Out).err" -ErrorAction SilentlyContinue
}
if ($failed) { Write-Output "tests: $failed file(s) FAILED"; exit 1 }
Write-Output 'tests: all passed'
exit 0
