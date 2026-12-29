# The real issue-finish.ps1 against a fake gh, with real git worktrees and a local bare origin.
# issue-worktree.ps1 and route-issue.ps1 are stubbed: the script runs them as child processes.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$origin = New-TempDir
$box = New-TempDir   # case files, reports and worktrees, outside the project

[IO.File]::WriteAllText("$dir\.claude\scripts\issue-worktree.ps1", @'
param([switch]$Remove, [switch]$Status, [string]$Path)
if ($Status) { Write-Output 'slot stub: all leased'; exit 0 }
[IO.File]::AppendAllText($env:KIT_TEST_CASE + '.log', "remove $Path`n")
if ($env:KIT_TEST_REMOVE_FAILS) { exit 1 }
$ErrorActionPreference = 'Continue'
& git -C (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) worktree remove --force $Path 2>$null
exit $LASTEXITCODE
'@)
[IO.File]::WriteAllText("$dir\.claude\scripts\route-issue.ps1", 'param([int]$Number) Write-Output ''{"runner":"claude","target":"sonnet","merge":"auto"}''')

$harness = @'
$s = [IO.File]::ReadAllText($env:KIT_TEST_CASE) | ConvertFrom-Json
function global:gh {
    $a = $args -join ' '
    [IO.File]::AppendAllText($env:KIT_TEST_CASE + '.log', "$a`n")
    $global:LASTEXITCODE = 0
    if ($a -like 'issue view*') { return $s.issue }
    if ($a -like 'pr list*') { return $s.prs }
    if ($s.linked -and $a -like 'pr view https*') { return $s.linked }   # the PR GitHub links to the issue
    if ($a -like 'pr view*') { return $s.pr }
    if ($a -like 'api graphql*') { return '{"data":{"repository":{"issue":{"timelineItems":{"nodes":[{"closer":' + $(if ($s.closer) { '{"state":"' + $s.closer + '"}' } else { 'null' }) + '}]}}}}}' }
    if ($a -like 'issue comment*') { [IO.File]::AppendAllText($env:KIT_TEST_CASE + '.log', [IO.File]::ReadAllText($args[-1]) + "`n"); return }
    if ($a -like 'issue edit*' -or $a -like 'issue reopen*' -or $a -like 'pr edit*') { return }
    throw "fake gh: unexpected call: $a"
}
& $env:KIT_TEST_SCRIPT -Number 1 -Report $s.reports -Worktree $s.worktree
exit $LASTEXITCODE
'@
[IO.File]::WriteAllText("$box\harness.ps1", $harness)

Invoke-Git -C $dir symbolic-ref HEAD refs/heads/main | Out-Null
Set-OriginMain $dir
Invoke-Git -C $origin init -q --bare | Out-Null
Invoke-Git -C $dir remote add origin $origin | Out-Null
Invoke-Git -C $dir push -q origin main | Out-Null

$url = 'https://github.com/o/r/pull/7'
function IssueJson([string]$state = 'OPEN', [switch]$ClosedByPr, [string]$RefUrl = '', [string]$reason = '', [string]$label = 'bug') {
    $refs = if ($RefUrl) { '[{"number":9,"url":"' + $RefUrl + '"}]' } elseif ($ClosedByPr) { '[{"number":7}]' } else { '[]' }
    '{"number":1,"title":"the title","labels":[{"name":"' + $label + '"}],"state":"' + $state + '","stateReason":"' + $reason + '","closedByPullRequestsReferences":' + $refs + '}'
}
function PrJson([string]$state = 'OPEN', [string[]]$labels = @()) {
    $l = @($labels | ForEach-Object { '{"name":"' + $_ + '"}' }) -join ','
    '{"number":7,"state":"' + $state + '","url":"' + $url + '","labels":[' + $l + '],"headRefName":"fix/issue-1-x","headRefOid":"' + ('a' * 40) + '"}'
}
function Finish([string[]]$Reports = @(), [string]$Issue = (IssueJson), [string]$Pr = '', [string]$Prs = '[]', [string]$Worktree = '', [string[]]$ReportNames = @(), [switch]$Lost, [string]$Linked = '', [string]$Closer = '') {
    $case = "$box\case.json"
    Remove-Item -LiteralPath "$case.log" -ErrorAction SilentlyContinue
    $files = @(for ($i = 0; $i -lt $Reports.Count; $i++) { $f = "$box\$(if ($ReportNames.Count) { $ReportNames[$i] } else { "report$i.txt" })"; [IO.File]::WriteAllText($f, $Reports[$i]); $f })
    # One comma-joined string, as -File hands the dispatcher's two paths over.
    [IO.File]::WriteAllText($case, (@{ issue = $Issue; pr = $Pr; linked = $Linked; closer = $Closer; prs = $Prs; reports = ($files -join ','); worktree = $Worktree } | ConvertTo-Json))
    $env:KIT_TEST_CASE = $case; $env:KIT_TEST_SCRIPT = "$dir\.claude\scripts\issue-finish.ps1"
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$box\harness.ps1" 2>&1 | Out-String -Width 4096) } finally { $ErrorActionPreference = $old }
    $code = $LASTEXITCODE
    $log = if (Test-Path -LiteralPath "$case.log") { [IO.File]::ReadAllText("$case.log") } else { '' }
    Check 'exits 0 with a banner' ($code -eq 0 -and ($Lost -or $out.Contains('for the next one'))) "exit ${code}: $out"
    [pscustomobject]@{ Out = $out; Log = $log }
}
function Labelled($r) { if ($r.Log -match '(?m)^issue edit 1 --add-label (\S+)') { $Matches[1] } else { '' } }
# A worktree on a new fix branch, with a commit of its own unless -Empty.
function New-Worktree([string]$name, [switch]$Push, [switch]$Dirty, [switch]$Empty) {
    $wt = "$box\$name"
    Invoke-Git -C $dir worktree add -q -b "fix/issue-1-$name" $wt main | Out-Null
    if (-not $Empty) {
        [IO.File]::WriteAllText("$wt\$name.txt", 'work')
        Invoke-Git -C $wt add -A | Out-Null
        Invoke-Git -C $wt commit -qm $name | Out-Null
    }
    if ($Push) { Invoke-Git -C $wt push -q origin HEAD | Out-Null }
    if ($Dirty) { [IO.File]::WriteAllText("$wt\unsaved.txt", 'unsaved') }
    return $wt
}
function Test-Branch([string]$name) { [bool](Invoke-Git -C $dir branch --list "fix/issue-1-$name") }

try {
    # --- DONE, and only when GitHub says so ---
    $other = "$box\other"
    Invoke-Git clone -q -b main $origin $other | Out-Null
    [IO.File]::WriteAllText("$other\merged.txt", 'merged')
    Invoke-Git -C $other add -A | Out-Null
    Invoke-Git -C $other commit -qm merged | Out-Null
    Invoke-Git -C $other push -q origin main | Out-Null

    $wt = New-Worktree 'done' -Dirty
    $r = Finish @("STATUS: DONE`nPR: $url`nWORKTREE: $wt`nFILED: 12, #13") -Issue (IssueJson 'CLOSED' -ClosedByPr) -Pr (PrJson 'MERGED')
    Check 'done: completed' ($r.Out.Contains('COMPLETED: Issue #1 ("the title") resolved by claude/')) $r.Out
    Check 'done: nothing is labelled or commented' ($r.Log -notmatch '(issue|pr) (edit|comment)') $r.Log
    Check 'done: the worktree and its branch are removed' (-not (Test-Path $wt) -and -not (Test-Branch 'done')) $r.Out
    Check 'done: main is fast-forwarded' ((Test-Path "$dir\merged.txt") -and $r.Out.Contains('main fast-forwarded')) $r.Out
    Check 'done: filed issues show their route' ($r.Out.Contains('#12 -> claude/sonnet, auto; #13 -> claude/sonnet, auto')) $r.Out

    $r = Finish @('STATUS: DONE')
    Check 'a DONE report with an open issue is a failure' ((Labelled $r) -eq 'agent-failed' -and -not $r.Out.Contains('COMPLETED')) $r.Out
    $r = Finish @("STATUS: DONE`nPR: $url") -Issue (IssueJson 'CLOSED') -Pr (PrJson 'CLOSED')
    Check 'an issue closed without a merged PR is not done' (-not $r.Out.Contains('COMPLETED')) $r.Out
    $r = Finish @('STATUS: DONE') -Issue (IssueJson 'CLOSED') -Prs '[{"number":7,"headRefName":"fix/issue-1-x"},{"number":8,"headRefName":"fix/issue-10-y"}]' -Pr (PrJson 'MERGED')
    Check 'the PR is found by its branch when the report names none' ($r.Log -match '(?m)^pr view 7 ' -and $r.Out.Contains('COMPLETED')) "$($r.Log) $($r.Out)"

    # --- DONE without a PR: main already had the fix ---
    $none = "STATUS: DONE`nPR: none`nSUMMARY: main already has it"
    $wt = New-Worktree 'nochange' -Empty
    $r = Finish @("$none`nWORKTREE: $wt") -Issue (IssueJson 'CLOSED' -reason 'COMPLETED')
    Check 'no change needed: a success with the reason, not parked' ($r.Out.Contains('no code change needed') -and $r.Out.Contains('main already has it') -and $r.Log -notmatch '(issue|pr) (edit|comment)') "$($r.Log) $($r.Out)"
    Check 'no change needed: the clean worktree goes' (-not (Test-Path $wt)) $r.Out
    $wt = New-Worktree 'nochange2' -Dirty
    $r = Finish @("$none`nWORKTREE: $wt") -Issue (IssueJson 'CLOSED' -reason 'COMPLETED')
    Check 'no change needed: a worktree that holds work is kept' ((Test-Path $wt) -and $r.Out.Contains("kept: $wt")) $r.Out
    Invoke-Git -C $dir worktree remove --force $wt | Out-Null
    Invoke-Git -C $dir branch -D fix/issue-1-nochange2 | Out-Null
    foreach ($c in @(
            @{ why = 'the issue is open';          issue = (IssueJson) },
            @{ why = 'it was closed as not planned'; issue = (IssueJson 'CLOSED' -reason 'NOT_PLANNED') },
            @{ why = 'a PR is still open';         issue = (IssueJson 'CLOSED' -reason 'COMPLETED'); prs = '[{"number":7,"headRefName":"fix/issue-1-x"}]' })) {
        $r = Finish @($none) -Issue $c.issue -Prs $(if ($c.prs) { $c.prs } else { '[]' }) -Pr (PrJson)
        Check "DONE without a PR still fails when $($c.why)" ((Labelled $r) -eq 'agent-failed' -and -not $r.Out.Contains('COMPLETED:')) $r.Out
    }
    # GitHub lists an open PR as closing the issue: neither a merge nor a finished issue.
    $wt = New-Worktree 'linked' -Dirty
    $r = Finish @("$none`nWORKTREE: $wt") -Issue (IssueJson 'CLOSED' -RefUrl 'https://github.com/o/r/pull/9' -reason 'COMPLETED') -Pr (PrJson)
    Check 'a linked PR that is open is not a merge' (-not $r.Out.Contains('COMPLETED:') -and $r.Log -match 'pr view https://github.com/o/r/pull/9') "$($r.Log) $($r.Out)"
    Check 'and its unsaved work is kept' (Test-Path $wt) $r.Out
    Invoke-Git -C $dir worktree remove --force $wt | Out-Null
    Invoke-Git -C $dir branch -D fix/issue-1-linked | Out-Null
    $r = Finish @('STATUS: DONE') -Issue (IssueJson 'CLOSED' -RefUrl 'https://github.com/o/r/pull/9') -Pr (PrJson 'MERGED')
    Check 'a linked PR that is merged is' ($r.Out.Contains('PR merged')) $r.Out
    # Reopened after an earlier merge, then closed again without a change.
    $wt = New-Worktree 'reopened' -Dirty
    $r = Finish @("$none`nWORKTREE: $wt") -Issue (IssueJson 'CLOSED' -RefUrl 'https://github.com/o/r/pull/9' -reason 'COMPLETED') -Pr (PrJson 'MERGED')
    Check 'an old merge is not this run''s merge' ($r.Out.Contains('no code change needed') -and -not $r.Out.Contains('PR merged')) $r.Out
    Check 'and this run''s unsaved work is kept' (Test-Path $wt) $r.Out
    Invoke-Git -C $dir worktree remove --force $wt | Out-Null
    Invoke-Git -C $dir branch -D fix/issue-1-reopened | Out-Null
    $r = Finish @("STATUS: FAILED`nPR: none") -Issue (IssueJson 'OPEN' -RefUrl 'https://github.com/other/private/pull/9') -Pr 'not readable'
    Check 'an open issue does not depend on its linked PRs' ((Labelled $r) -eq 'agent-failed' -and $r.Log -notmatch 'pr view') "$($r.Log) $($r.Out)"
    $r = Finish @("STATUS: FAILED`nPR: none") -Issue (IssueJson 'CLOSED' -reason 'COMPLETED')
    Check 'a FAILED report is not a success because the issue was closed' (-not $r.Out.Contains('COMPLETED:')) $r.Out

    # An old merge beside an open PR, or a report that names a PR that was not merged: not done.
    $wt = New-Worktree 'oldmerge' -Dirty
    $r = Finish @("$none`nWORKTREE: $wt") -Issue (IssueJson 'CLOSED' -RefUrl 'https://github.com/o/r/pull/9' -reason 'COMPLETED') -Prs '[{"number":7,"headRefName":"fix/issue-1-x"}]' -Pr (PrJson) -Linked '{"state":"MERGED"}'
    Check 'an old merge beside an open PR is not done, and unsaved work is kept' ($r.Log -match 'pr view https://github.com/o/r/pull/9' -and -not $r.Out.Contains('COMPLETED:') -and (Test-Path $wt)) $r.Out
    Invoke-Git -C $dir worktree remove --force $wt | Out-Null
    Invoke-Git -C $dir branch -D fix/issue-1-oldmerge | Out-Null
    # Merged, but the report does not say this run did it: unsaved work stays.
    $wt = New-Worktree 'unnamed' -Dirty
    $r = Finish @("STATUS: DONE`nWORKTREE: $wt") -Issue (IssueJson 'CLOSED' -ClosedByPr) -Prs '[{"number":7,"headRefName":"fix/issue-1-x"}]' -Pr (PrJson 'MERGED')
    Check 'a merge the report does not name: done, but unsaved work is kept' ($r.Out.Contains('PR merged') -and (Test-Path $wt)) $r.Out
    Invoke-Git -C $dir worktree remove --force $wt | Out-Null
    Invoke-Git -C $dir branch -D fix/issue-1-unnamed | Out-Null

    # The run died without a PR line. An abandoned PR of an earlier try does not hide the merge that closed the issue.
    $r = Finish @('STATUS: FAILED') -Issue (IssueJson 'CLOSED' -RefUrl 'https://github.com/o/r/pull/9') -Prs '[{"number":7,"headRefName":"fix/issue-1-x"}]' -Pr (PrJson 'CLOSED') -Linked '{"state":"MERGED"}'
    Check 'an abandoned PR does not hide a merge' ($r.Out.Contains('PR merged') -and (Labelled $r) -eq '') "$($r.Log) $($r.Out)"
    $r = Finish @("STATUS: FAILED`nPR: none") -Issue (IssueJson 'CLOSED' -RefUrl 'https://github.com/o/r/pull/9' -reason 'NOT_PLANNED') -Linked '{"state":"MERGED"}'
    Check 'a run that says it has no PR merged nothing' (-not $r.Out.Contains('PR merged')) $r.Out

    # --- a high-risk issue closed as already fixed: nobody checked that ---
    $r = Finish @($none) -Issue (IssueJson 'CLOSED' -reason 'COMPLETED' -label 'severity:critical')
    Check 'high-risk without a PR: reopened and parked' ($r.Log -match '(?m)^issue reopen 1' -and (Labelled $r) -eq 'blocked' -and -not $r.Out.Contains('COMPLETED:')) "$($r.Log) $($r.Out)"
    Check 'high-risk without a PR: the owner reads why, with the evidence' ($r.Log.Contains('nobody checked that') -and $r.Log.Contains('main already has it') -and $r.Out.Contains('It was reopened')) "$($r.Log) $($r.Out)"
    $r = Finish @($none) -Issue (IssueJson 'CLOSED' -reason 'COMPLETED' -label 'severity:critical') -Closer 'MERGED'
    Check 'high-risk, closed by another merged PR meanwhile: not reopened' ($r.Out.Contains('no code change needed') -and $r.Log -notmatch 'reopen|issue edit') "$($r.Log) $($r.Out)"
    $r = Finish @("STATUS: DONE`nPR: $url") -Issue (IssueJson 'CLOSED' -ClosedByPr -label 'severity:critical') -Pr (PrJson 'MERGED')
    Check 'high-risk with a merged PR: done' ($r.Out.Contains('PR merged') -and $r.Log -notmatch 'reopen') $r.Out

    # --- a run that lost its issue to another one ---
    . "$dir\.claude\scripts\Policy.ps1"
    . "$dir\.claude\scripts\Claim.ps1"
    [void](Set-Claim 1); $mine = Get-ClaimRun 1
    $r = Finish @('STATUS: FAILED') -ReportNames "report-1-00000000-worker.txt" -Lost
    Check 'a displaced run changes nothing' ($r.Out -match '^LOST: ' -and -not $r.Log -and (Get-ClaimRun 1) -eq $mine) "$($r.Log) $($r.Out)"
    $r = Finish @('STATUS: FAILED') -ReportNames "report-1-$mine-worker.txt"
    Check 'the run that holds the issue finishes and releases it' ((Labelled $r) -eq 'agent-failed' -and -not (Get-ClaimRun 1)) $r.Out

    # --- ESCALATE ---
    $wt = New-Worktree 'ask' -Dirty
    $r = Finish @("STATUS: REVIEW`nPR: $url`nWORKTREE: $wt", "VERDICT: ESCALATE`nQUESTION: keep the old format?") -Pr (PrJson -labels 'needs-review')
    Check 'escalate: the question is shown' ($r.Out.Contains('YOUR DECISION NEEDED') -and $r.Out.Contains('keep the old format?')) $r.Out
    Check 'escalate: nothing is parked, the worktree goes' ($r.Log -notmatch '(issue|pr) (edit|comment)' -and -not (Test-Path $wt)) $r.Log

    # The report has no PR: the open one is from an earlier run and does not hold this run's work.
    $wt = New-Worktree 'olderpr' -Dirty
    $r = Finish @("STATUS: FAILED`nPR: none`nWORKTREE: $wt") -Prs '[{"number":7,"headRefName":"fix/issue-1-x"}]' -Pr (PrJson -labels 'needs-review')
    Check 'escalate: work the open PR does not have is kept' ($r.Out.Contains('YOUR DECISION NEEDED') -and (Test-Path "$wt\unsaved.txt") -and $r.Out.Contains('Do not merge yet')) $r.Out
    if (Test-Path $wt) { Invoke-Git -C $dir worktree remove --force $wt | Out-Null; Invoke-Git -C $dir branch -D fix/issue-1-olderpr | Out-Null }

    # --- approved, not merged ---
    $approve = @("STATUS: REVIEW`nPR: $url", 'VERDICT: APPROVE')
    $r = Finish $approve -Pr (PrJson -labels 'ai-review')
    Check 'pending merge: the reviewer report wins' ($r.Out.Contains('APPROVED, NOT MERGED')) $r.Out
    Check 'pending merge: the PR waits for the owner' ($r.Log -match 'pr edit 7 --remove-label ai-review --add-label needs-review' -and (Labelled $r) -eq '') $r.Log
    Check 'pending merge: the merge command is offered' ($r.Out.Contains('merge-pr.ps1 -Pr 7 -Reviewed') -and -not $r.Out.Contains('Do not merge yet')) $r.Out
    $wt = New-Worktree 'fixes'
    $r = Finish $approve -Pr (PrJson -labels 'ai-review') -Worktree $wt
    Check 'pending merge: unpushed work is kept and warned about' ((Test-Path $wt) -and $r.Out.Contains('Do not merge yet: unpushed work was kept')) $r.Out

    # --- parked ---
    $r = Finish @("STATUS: BLOCKED`nSUMMARY: which one?")
    Check 'blocked: labelled blocked with the reason' ((Labelled $r) -eq 'blocked' -and $r.Log.Contains('which one?')) $r.Log
    $r = Finish @()
    Check 'no report: agent-failed' ((Labelled $r) -eq 'agent-failed' -and $r.Log.Contains('the runner returned no report')) $r.Log
    $r = Finish @('')
    Check 'an empty report: agent-failed' ((Labelled $r) -eq 'agent-failed') $r.Log

    # --- setup problems are not the issue's fault ---
    foreach ($report in "STATUS: SETUP`nSUMMARY: no slot", 'error: all 4 build slots are leased') {
        $r = Finish @($report) -Pr (PrJson 'CLOSED') -Prs '[{"number":7,"headRefName":"fix/issue-1-x"}]'
        Check "setup: not labelled ($report)" ((Labelled $r) -eq '' -and $r.Log.Contains('issue comment 1') -and $r.Out.Contains('SETUP PROBLEM')) "$($r.Log) $($r.Out)"
    }
    Check 'setup: the slots are listed' ($r.Out.Contains('slot stub: all leased')) $r.Out
    $r = Finish @("STATUS: FAILED`nSUMMARY: build slots were all leased, then tests failed")
    Check 'a FAILED runner that mentions slots is parked' ((Labelled $r) -eq 'agent-failed') $r.Log
    $r = Finish @("STATUS: SETUP`nPR: $url") -Pr (PrJson)
    Check 'SETUP with an open PR is parked' ((Labelled $r) -eq 'agent-failed') $r.Log

    # --- a failed run keeps every worktree that holds work nobody else has ---
    foreach ($c in @(
            @{ name = 'dirty';    keep = $true;  wt = (New-Worktree 'dirty' -Push -Dirty) },
            @{ name = 'unpushed'; keep = $true;  wt = (New-Worktree 'unpushed') },
            @{ name = 'pushed';   keep = $false; wt = (New-Worktree 'pushed' -Push) })) {
        $r = Finish @("STATUS: FAILED`nWORKTREE: $($c.wt)")
        Check "failed: $($c.name) worktree kept=$($c.keep)" ((Test-Path $c.wt) -eq $c.keep -and (Test-Branch $c.name) -eq $c.keep) $r.Out
    }
    $broken = "$box\broken"
    New-Item -ItemType Directory -Path $broken | Out-Null
    [IO.File]::WriteAllText("$broken\.git", 'gitdir: nowhere')
    $r = Finish @('STATUS: FAILED') -Worktree $broken
    Check 'a worktree git cannot read is kept' (-not $r.Log.Contains("remove $broken") -and $r.Out.Contains("kept: $broken")) "$($r.Log) $($r.Out)"
    $wt = New-Worktree 'locked' -Push
    $env:KIT_TEST_REMOVE_FAILS = '1'
    try { $r = Finish @('STATUS: FAILED') -Worktree $wt } finally { $env:KIT_TEST_REMOVE_FAILS = $null }
    Check 'a failed removal is reported as kept' ($r.Out.Contains('Worktrees removed: 0; kept: ') -and $r.Out.Contains($wt)) $r.Out

    # --- the main checkout is only ever fast-forwarded ---
    [IO.File]::WriteAllText("$other\second.txt", 'second')
    Invoke-Git -C $other add -A | Out-Null
    Invoke-Git -C $other commit -qm second | Out-Null
    Invoke-Git -C $other push -q origin main | Out-Null
    Invoke-Git -C $dir checkout -q -b mine | Out-Null
    $r = Finish @('STATUS: FAILED')
    Check 'another branch is left alone' ($r.Out.Contains('main not updated: main checkout is on mine') -and -not (Test-Path "$dir\second.txt")) $r.Out
    Invoke-Git -C $dir checkout -q main | Out-Null
    Invoke-Git -C $dir commit -q --allow-empty -m local | Out-Null
    $head = Invoke-Git -C $dir rev-parse HEAD
    $r = Finish @('STATUS: FAILED')
    Check 'a diverged main is left alone' ($r.Out.Contains('block a fast-forward') -and (Invoke-Git -C $dir rev-parse HEAD) -eq $head) $r.Out
} finally { Remove-Item -Recurse -Force -LiteralPath $dir, $origin, $box -ErrorAction SilentlyContinue }
Complete-Tests
