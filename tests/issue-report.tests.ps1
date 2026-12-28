# How the dispatcher waits: the real issue-report.ps1, with merge-pr.ps1 and agy-gate.ps1 stubbed.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$s = "$dir\.claude\scripts\issue-report.ps1"
# The real parameters with another body: how PowerShell reads an option depends on what they are called.
foreach ($n in 'merge-pr', 'agy-gate') {
    $f = "$dir\.claude\scripts\$n.ps1"
    $param = [Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$null).ParamBlock.Extent.Text
    [IO.File]::WriteAllText($f, "$param`nWrite-Output `"$n Pr=`$Pr Review=`$Review Reviewed=`$Reviewed.`"; [Console]::Error.WriteLine('a stderr line'); exit 4")
}
function Report([string[]]$more) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $s -Number 3 -Claim $script:run @more 2>&1 | Out-String -Width 4096) } finally { $ErrorActionPreference = $old }
    [pscustomobject]@{ Out = $out; Code = $LASTEXITCODE }
}
function Write-Text([string]$text) { $f = "$dir\r.txt"; [IO.File]::WriteAllText($f, $text); return $f }

try {
    . "$dir\.claude\scripts\Policy.ps1"
    . "$dir\.claude\scripts\Claim.ps1"
    [void](Set-Claim 3); $script:run = Get-ClaimRun 3

    $r = Report '-Role', 'worker', '-Wait', '-Seconds', '1'
    Check 'nothing yet: it says to run it again' ($r.Code -eq 0 -and $r.Out -match '^WAITING: .*Run this command again') $r.Out
    foreach ($c in @('worker', "SUMMARY: still building"), @('worker', 'VERDICT: APPROVE'), @('review', 'STATUS: DONE'), @('worker', 'STATUS:'), @('worker', "STATUS: DONE`nISSUE: #30"), @('review', "VERDICT: APPROVE`nISSUE: #4 `"x`"")) {
        $r = Report '-Role', $c[0], '-Save', (Write-Text $c[1])
        Check "a $($c[0]) report without its result, or about another issue, is refused ($($c[1]))" ($r.Code -eq 1 -and $r.Out -match 'NOT SAVED') $r.Out
    }
    $r = Report '-Role', 'worker', '-Save', "$dir\missing.txt"
    Check 'a missing file is refused' ($r.Code -eq 1 -and $r.Out -match 'NOT SAVED') $r.Out

    # The agent saves from its own worktree while the dispatcher waits.
    $env:CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH = '4'
    Set-OriginMain $dir
    $wt = "$dir-wt"
    Invoke-Git -C $dir worktree add -q --detach $wt | Out-Null
    $f = Write-Text "STATUS: REVIEW`nISSUE: #3 `"t`"`nPR: https://github.com/o/r/pull/7`n"
    $waiter = Start-Process powershell -PassThru -WindowStyle Hidden -RedirectStandardOutput "$dir\wait.txt" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$s`" -Number 3 -Claim $script:run -Role worker -Wait -Seconds 60"
    $handle = $waiter.Handle   # keeps ExitCode readable
    Start-Sleep -Seconds 3
    Check 'the wait holds while there is no report' (-not $waiter.HasExited)
    & powershell -NoProfile -ExecutionPolicy Bypass -File "$wt\.claude\scripts\issue-report.ps1" -Number 3 -Claim $script:run -Role worker -Save $f | Out-Null
    Check 'the wait ends when a worktree saves the report' ($waiter.WaitForExit(15000))
    $out = [IO.File]::ReadAllText("$dir\wait.txt")
    Check 'it prints the path and the report' ($out -match "(?m)^READY (.+report-3-[0-9a-f]{8}-worker\.txt)\r?$" -and (Test-Path -LiteralPath $Matches[1]) -and $out -match 'STATUS: REVIEW') $out
    Check 'a worker report can be read again' ((Report '-Role', 'worker', '-Wait', '-Seconds', '1').Out -match '^READY')
    Check 'it is not the review report' ((Report '-Role', 'review', '-Wait', '-Seconds', '1').Out -match '^WAITING')

    # Commands: exit code and output.
    $r = Report '-Role', 'command', '-Run', 'merge-pr.ps1 -Pr 7'
    Check 'a command keeps its exit code' ($r.Code -eq 4) $r.Out
    $r = Report '-Role', 'command', '-Wait', '-Seconds', '1'
    Check 'the wait gets code and output' ($r.Out -match '(?m)^EXIT: 4\r?$' -and $r.Out -match 'merge-pr Pr=7 Review= Reviewed=False\.') $r.Out
    Check 'a second wait still gets it' ((Report '-Role', 'command', '-Wait', '-Seconds', '1').Out -match '^READY')
    Check 'a retry does not get the first result' ((Report '-Role', 'retry', '-Wait', '-Seconds', '1').Out -match '^WAITING')
    [void](Report '-Role', 'command', '-Run', 'agy-gate.ps1 -Pr 7 -Review')
    Check 'the gate runs with -Review' ((Report '-Role', 'command', '-Wait', '-Seconds', '1').Out -match 'agy-gate Pr=7 Review=True')
    foreach ($bad in 'merge-pr.ps1 -Pr 7 -Reviewed', 'merge-pr.ps1 -Pr 7 -Review', 'merge-pr.ps1 -Pr 7 -R', 'merge-pr.ps1 -Pr 7; gh pr merge 7', 'issue-finish.ps1 -Pr 7', '..\x.ps1 -Pr 7') {
        $r = Report '-Role', 'command', '-Run', $bad
        Check "-Run refuses: $bad" ($r.Code -eq 1 -and $r.Out -match 'REFUSED') $r.Out
        Check "and the wait hears of it: $bad" ((Report '-Role', 'command', '-Wait', '-Seconds', '1').Out -match 'EXIT: 1\s+REFUSED')
    }

    # A new run does not take the last run's report for its own.
    $old = $script:run
    [IO.File]::WriteAllText((Get-ReportFile 30 $old 'worker'), 'STATUS: DONE')
    Check 'a claim that is refused deletes nothing' (-not (Set-Claim 3) -and (Test-Path (Get-ReportFile 3 $old 'worker')))
    Check 'a new claim deletes the old reports' ((Set-Claim 3 -Force) -and -not (Test-Path (Get-ReportFile 3 $old 'worker')))
    Check 'but not another issue''s' (Test-Path (Get-ReportFile 30 $old 'worker'))
    $r = Report '-Role', 'worker', '-Save', (Write-Text 'STATUS: DONE')
    Check 'an agent of the old run cannot save' ($r.Code -eq 1 -and $r.Out -match 'no longer holds issue #3') $r.Out
    Check 'the old run stops waiting' ((Report '-Role', 'worker', '-Wait', '-Seconds', '1').Out -match '^LOST: ')
    $r = Report '-Role', 'command', '-Run', 'merge-pr.ps1 -Pr 7'
    Check 'and cannot merge' ($r.Code -eq 1 -and $r.Out -match 'REFUSED') $r.Out
    $script:run = Get-ClaimRun 3
    Check 'the new run has nothing yet' ((Report '-Role', 'worker', '-Wait', '-Seconds', '1').Out -match '^WAITING')

    [IO.File]::WriteAllText((Get-ReportFile 3 $script:run 'worker-since'), [datetimeoffset]::Now.AddHours(-7.5).ToString('o'))
    Check 'a long first step leaves the next one its time' ((Report '-Role', 'review', '-Wait', '-Seconds', '1').Out -match '^WAITING')
    $r = Report '-Role', 'worker', '-Wait', '-Seconds', '1'
    Check 'after hours of nothing it gives up and names the issue' ($r.Out -match '^LOST: .*#3 ' -and $r.Out -match '/issue 3 force') $r.Out
    Remove-Claim 3
    Check 'a run without a claim is lost too' ((Report '-Role', 'review', '-Wait', '-Seconds', '1').Out -match '^LOST: ')
} finally { Remove-Item -Recurse -Force -LiteralPath $dir, "$dir-wt" -ErrorAction SilentlyContinue }
Complete-Tests
