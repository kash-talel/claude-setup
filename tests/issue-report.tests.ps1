# How the dispatcher waits: the real issue-report.ps1, with merge-pr.ps1 and agy-gate.ps1 stubbed.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$s = "$dir\.claude\scripts\issue-report.ps1"
foreach ($n in 'merge-pr', 'agy-gate') {
    [IO.File]::WriteAllText("$dir\.claude\scripts\$n.ps1", "param([int]`$Pr, [switch]`$Review, [switch]`$Reviewed) Write-Output `"$n `$Pr `$Review `$Reviewed`"; [Console]::Error.WriteLine('a stderr line'); exit 4")
}
function Report([string[]]$more) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $s -Number 3 @more 2>&1 | Out-String -Width 4096) } finally { $ErrorActionPreference = $old }
    [pscustomobject]@{ Out = $out; Code = $LASTEXITCODE }
}
function Write-Text([string]$text) { $f = "$dir\r.txt"; [IO.File]::WriteAllText($f, $text); return $f }

try {
    . "$dir\.claude\scripts\Policy.ps1"
    . "$dir\.claude\scripts\Claim.ps1"
    [void](Set-Claim 3)

    $r = Report '-Role', 'worker', '-Wait', '-Seconds', '1'
    Check 'nothing yet: it says to run it again' ($r.Code -eq 0 -and $r.Out -match '^WAITING: .*Run this command again') $r.Out
    foreach ($c in @('worker', "SUMMARY: still building"), @('worker', 'VERDICT: APPROVE'), @('review', 'STATUS: DONE'), @('worker', 'STATUS:')) {
        $r = Report '-Role', $c[0], '-Save', (Write-Text $c[1])
        Check "a $($c[0]) report without its result line is refused ($($c[1]))" ($r.Code -eq 1 -and $r.Out -match 'NOT SAVED') $r.Out
    }
    $r = Report '-Role', 'worker', '-Save', "$dir\missing.txt"
    Check 'a missing file is refused' ($r.Code -eq 1 -and $r.Out -match 'NOT SAVED') $r.Out

    # The agent saves from its own worktree while the dispatcher waits.
    $env:CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH = '4'
    Set-OriginMain $dir
    $wt = "$dir-wt"
    Invoke-Git -C $dir worktree add -q --detach $wt | Out-Null
    $f = Write-Text "STATUS: REVIEW`nPR: https://github.com/o/r/pull/7`n"
    $waiter = Start-Process powershell -PassThru -WindowStyle Hidden -RedirectStandardOutput "$dir\wait.txt" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$s`" -Number 3 -Role worker -Wait -Seconds 60"
    $handle = $waiter.Handle   # keeps ExitCode readable
    Start-Sleep -Seconds 3
    Check 'the wait holds while there is no report' (-not $waiter.HasExited)
    & powershell -NoProfile -ExecutionPolicy Bypass -File "$wt\.claude\scripts\issue-report.ps1" -Number 3 -Role worker -Save $f | Out-Null
    Check 'the wait ends when a worktree saves the report' ($waiter.WaitForExit(15000))
    $out = [IO.File]::ReadAllText("$dir\wait.txt")
    Check 'it prints the path and the report' ($out -match "(?m)^READY (.+report-3-worker\.txt)\r?$" -and (Test-Path -LiteralPath $Matches[1]) -and $out -match 'STATUS: REVIEW') $out
    Check 'a worker report can be read again' ((Report '-Role', 'worker', '-Wait', '-Seconds', '1').Out -match '^READY')
    Check 'it is not the review report' ((Report '-Role', 'review', '-Wait', '-Seconds', '1').Out -match '^WAITING')

    # Commands: exit code and output.
    $r = Report '-Role', 'command', '-Run', 'merge-pr.ps1 -Pr 7'
    Check 'a command keeps its exit code' ($r.Code -eq 4) $r.Out
    $r = Report '-Role', 'command', '-Wait', '-Seconds', '1'
    Check 'the wait gets code and output' ($r.Out -match '(?m)^EXIT: 4\r?$' -and $r.Out -match 'merge-pr 7 False False') $r.Out
    Check 'a second wait still gets it' ((Report '-Role', 'command', '-Wait', '-Seconds', '1').Out -match '^READY')
    Check 'a retry does not get the first result' ((Report '-Role', 'retry', '-Wait', '-Seconds', '1').Out -match '^WAITING')
    [void](Report '-Role', 'command', '-Run', 'agy-gate.ps1 -Pr 7 -Review')
    Check 'the gate runs with -Review' ((Report '-Role', 'command', '-Wait', '-Seconds', '1').Out -match 'agy-gate 7 True')
    foreach ($bad in 'merge-pr.ps1 -Pr 7 -Reviewed', 'merge-pr.ps1 -Pr 7; gh pr merge 7', 'issue-finish.ps1 -Pr 7', '..\x.ps1 -Pr 7') {
        $r = Report '-Role', 'command', '-Run', $bad
        Check "-Run refuses: $bad" ($r.Code -eq 1 -and $r.Out -match 'REFUSED') $r.Out
    }

    # A new run does not take the last run's report for its own.
    [IO.File]::WriteAllText((Get-ReportFile 30 'worker'), 'STATUS: DONE')
    Check 'a claim that is refused deletes nothing' (-not (Set-Claim 3) -and (Test-Path (Get-ReportFile 3 'worker')))
    Check 'a new claim deletes the old reports' ((Set-Claim 3 -Force) -and -not (Test-Path (Get-ReportFile 3 'worker')))
    Check 'but not another issue''s' (Test-Path (Get-ReportFile 30 'worker'))

    [IO.File]::WriteAllText((Get-ClaimFile 3), (@{ at = [datetimeoffset]::Now.AddHours(-7.5).ToString('o') } | ConvertTo-Json))
    $r = Report '-Role', 'worker', '-Wait', '-Seconds', '1'
    Check 'after hours of nothing it gives up and names the issue' ($r.Out -match '^LOST: .*#3 ' -and $r.Out -match '/issue 3 force') $r.Out
} finally { Remove-Item -Recurse -Force -LiteralPath $dir, "$dir-wt" -ErrorAction SilentlyContinue }
Complete-Tests
