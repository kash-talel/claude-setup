# verify.ps1: steps run, failures are reported, and "parallel" steps really run beside the others.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
[IO.File]::WriteAllText("$dir\code.txt", 'x')   # not docs-only
Set-OriginMain $dir
$utf8 = New-Object Text.UTF8Encoding($false)

# Waits up to 30 s for a file that another step creates.
$wait = 'powershell -NoProfile -Command "foreach ($i in 1..150) { if (Test-Path {0}) { exit 0 }; Start-Sleep -Milliseconds 200 }; exit 3"'

function Invoke-Verify($steps, [string[]]$more = @()) {
    $cfg = [IO.File]::ReadAllText("$KitRoot\templates\project.json") | ConvertFrom-Json
    $cfg.verify = @{ steps = @($steps); quickTest = @{ cmd = 'echo quick {filter}' } }
    [IO.File]::WriteAllText("$dir\.claude\project.json", ($cfg | ConvertTo-Json -Depth 8), $utf8)
    Remove-Item "$dir\*.flag" -ErrorAction SilentlyContinue
    Push-Location $dir
    try { $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File .claude\scripts\verify.ps1 -Full @more) } finally { Pop-Location }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n") }
}

$r = Invoke-Verify @(@{ name = 'one'; cmd = 'echo a' }, @{ name = 'two'; cmd = 'echo b' })
Check 'plain steps pass' ($r.Code -eq 0 -and $r.Text -match 'ok   one' -and $r.Text -match 'ok   two' -and $r.Text -match 'verify: all passed') $r.Text

# Each step waits for the other's file, so this passes only when both run at once.
$r = Invoke-Verify @(
    @{ name = 'main'; cmd = 'echo x> a.flag & ' + $wait.Replace('{0}', 'b.flag') },
    @{ name = 'side'; cmd = 'echo x> b.flag & ' + $wait.Replace('{0}', 'a.flag'); parallel = $true })
Check 'a parallel step runs beside the others' ($r.Code -eq 0 -and $r.Text -match 'ok   side') $r.Text

$r = Invoke-Verify @(@{ name = 'side'; cmd = 'echo the reason& exit 4'; parallel = $true }, @{ name = 'main'; cmd = 'echo fine' })
Check 'a failing parallel step fails verify' ($r.Code -eq 1 -and $r.Text -match 'FAIL side \(\d+s, exit 4\)' -and $r.Text -match 'verify: FAILED') $r.Text
Check 'a failing parallel step shows its output' ($r.Text -match 'the reason') $r.Text

$r = Invoke-Verify @(@{ name = 'main'; cmd = 'exit 5' }, @{ name = 'side'; cmd = 'echo fine'; parallel = $true })
Check 'a parallel pass does not hide another failure' ($r.Code -eq 1 -and $r.Text -match 'FAIL main' -and $r.Text -match 'ok   side') $r.Text

New-Item -ItemType Directory "$dir\sub dir" | Out-Null
$r = Invoke-Verify @(@{ name = 'side'; cmd = 'cd'; dir = 'sub dir'; parallel = $true; filter = 'head' }, @{ name = 'bad'; cmd = 'cd & exit 1'; dir = 'sub dir'; parallel = $true })
Check 'a parallel step runs in its dir' ($r.Text -match 'sub dir') $r.Text

$r = Invoke-Verify @(@{ name = 'side'; cmd = 'echo one) two& echo oops 1>&2& exit 2'; parallel = $true })
Check 'a parallel command may hold a bracket, and its errors are shown' ($r.Text -match 'exit 2\)' -and $r.Text -match 'one\) two' -and $r.Text -match 'oops') $r.Text

# The other step cannot even start (no such dir): the parallel one must not live on. The odd address finds it.
$r = Invoke-Verify @(@{ name = 'side'; cmd = 'ping -n 60 127.0.0.77 >nul'; parallel = $true }, @{ name = 'main'; cmd = 'echo a'; dir = 'missing' })
$left = @(Get-CimInstance Win32_Process -Filter "CommandLine LIKE '%127.0.0.77%'" | Where-Object { $_.Name -in 'ping.exe', 'cmd.exe' })
Check 'a step that cannot run leaves nothing behind' ($r.Code -ne 0 -and -not $left.Count) "exit $($r.Code), $($left.Count) left"
$left | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$r = Invoke-Verify @(@{ name = 'side'; cmd = 'exit 1'; parallel = $true }) @('-Test', 'abc')
Check '-Test runs only the quick test' ($r.Code -eq 0 -and $r.Text -match 'quick test abc' -and $r.Text -notmatch 'side') $r.Text

Remove-Item -Recurse -Force -LiteralPath $dir
Complete-Tests
