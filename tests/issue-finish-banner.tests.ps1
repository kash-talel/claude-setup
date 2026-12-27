# The real issue-finish.ps1 against a fake gh: the commands its banner tells the owner to run.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$cfgPath = "$dir\.claude\project.json"
$template = [IO.File]::ReadAllText($cfgPath).Replace('"review": {', '"review": { "ownerOnlyPrefixes": ["gate/"],')
[IO.File]::WriteAllText($cfgPath, $template)
Set-OriginMain $dir

$sha = 'a' * 40; $older = 'b' * 40
$env:KIT_TEST_RUNNER = 'claude'
$harness = @'
$s = [IO.File]::ReadAllText($env:KIT_TEST_CASE) | ConvertFrom-Json
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    [IO.File]::AppendAllText($env:KIT_TEST_CASE + '.log', "$a`n")
    if ($env:KIT_TEST_GHDOWN -and $a -like "$($env:KIT_TEST_GHDOWN)*") { $global:LASTEXITCODE = 1; return }
    if ($a -like 'issue edit*' -or $a -like 'issue comment*') { return }
    if ($a -like 'issue view*') { return $s.issue }
    if ($a -like 'pr view*') { return $s.pr }
    if ($a -like 'api*/files*') { if ($s.file) { return $s.file }; $global:LASTEXITCODE = 1; return }
    if ($a -like 'pr edit*') { return }
    throw "fake gh: unexpected call: $a"
}
function global:Start-Sleep { }
& $env:KIT_TEST_SCRIPT -Number 3 -Report $env:KIT_TEST_REPORT -Runner $env:KIT_TEST_RUNNER
exit $LASTEXITCODE
'@
[IO.File]::WriteAllText("$dir\harness.ps1", $harness)

function Finish([string]$Outcome, [string]$Try = '', [string]$File = "src/ui.rs`t`tmodified", [string]$Branch = 'fix/issue-3-x', [string]$Tree = '', [string]$Head = '') {
    $cfg = $template
    if ($Try) { $cfg = $cfg.Replace('"tryCommand": ""', '"tryCommand": "' + $Try + '"') }
    if ($Try -eq 'none') { $cfg = $template.Replace('"finish": { "tryCommand": "" },', '') }   # an older project.json
    [IO.File]::WriteAllText($cfgPath, $cfg)
    $done = $Outcome -eq 'DONE'
    $labels = if ($Outcome -eq 'ESCALATE') { @(@{ name = 'needs-review' }) } else { @() }
    $issue = @{ number = 3; title = 't'; state = $(if ($done) { 'CLOSED' } else { 'OPEN' }); closedByPullRequestsReferences = @() } | ConvertTo-Json -Compress
    $pr = [ordered]@{ number = 7; state = $(if ($done) { 'MERGED' } else { 'OPEN' }); url = 'https://example.invalid/pull/7'; labels = $labels; headRefName = $Branch; headRefOid = $sha } | ConvertTo-Json -Compress -Depth 5
    $env:KIT_TEST_CASE = "$dir\case.json"; $env:KIT_TEST_REPORT = "$dir\report.txt"; $env:KIT_TEST_SCRIPT = "$dir\.claude\scripts\issue-finish.ps1"
    [IO.File]::WriteAllText($env:KIT_TEST_CASE, (@{ issue = $issue; pr = $pr; file = $File } | ConvertTo-Json))
    $status = if ($Outcome -eq 'PENDING_MERGE') { 'VERDICT: APPROVE' } else { 'STATUS: REVIEW' }
    [IO.File]::WriteAllText($env:KIT_TEST_REPORT, "$status`nPR: https://example.invalid/pull/7`n$(if ($Tree) { "WORKTREE: $Tree`n" })$(if ($Head) { "HEAD: $Head`n" })")
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { return (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" 2>&1 | Out-String -Width 4096) } finally { $ErrorActionPreference = $old }
}

$merge = "merge-pr\.ps1 -Pr 7 -Reviewed -Head $sha"
$back = 'send the PR back to review: gh pr edit 7 --remove-label needs-review --add-label ai-review, and run /issue 3'
try {
    foreach ($o in 'DONE', 'ESCALATE', 'PENDING_MERGE') {
        foreach ($t in '', 'none') {
            $out = Finish $o -Try $t
            Check "$o without a try command ($t) prints none" ($out -match 'for the next one' -and $out -notmatch 'Try it|install-main|gh pr merge') $out
        }
    }

    $try = 'run-it -Ref {ref} -Launch'
    $out = Finish 'DONE' -Try $try
    Check 'DONE tries main' ($out -match 'Try it: run-it -Ref origin/main -Launch') $out
    $out = Finish 'ESCALATE' -Try $try
    Check 'ESCALATE tries the PR branch' ($out -match 'Try it: run-it -Ref origin/fix/issue-3-x -Launch') $out
    Check 'ESCALATE merges through the gate' ($out -match $merge -and $out -notmatch 'gh pr merge') $out
    $out = Finish 'ESCALATE' -Try $try -Branch 'fix/issue-3-x;calc'
    Check 'a branch name with shell characters is not printed as a command' ($out -match 'for the next one' -and $out -notmatch 'Try it') $out

    # The command names the commit the reviewer approved, not whatever is at the PR head now (#18).
    foreach ($o in 'ESCALATE', 'PENDING_MERGE') {
        $out = Finish $o -Head $sha
        Check "$o merges the reviewed commit" ($out -match $merge -and $out -notmatch 'newer commits') $out
        $out = Finish $o -Head $older
        Check "$o does not name a commit pushed after the review" ($out -match "-Reviewed -Head $older .*newer commits" -and $out -notmatch $sha) $out
        $out = Finish $o -Head 'unknown'
        Check "$o falls back to the PR head when the report names no commit" ($out -match $merge) $out
    }

    foreach ($o in 'ESCALATE', 'PENDING_MERGE') {
        $out = Finish $o -File "gate/x.ps1`t`tmodified"
        Check "$o sends an owner-only PR to GitHub" ($out -match 'on GitHub: https://example\.invalid/pull/7' -and $out -notmatch $merge) $out
        $out = Finish $o -File ''
        Check "$o still shows the gate command when the files cannot be listed" ($out -match $merge) $out
    }

    # GitHub cannot be read (#22): no guess, no label, nothing removed.
    foreach ($call in 'issue view', 'pr view') {
        Remove-Item -LiteralPath "$dir\case.json.log" -ErrorAction SilentlyContinue
        $env:KIT_TEST_GHDOWN = $call
        $out = Finish 'DONE'
        $env:KIT_TEST_GHDOWN = ''
        $log = [IO.File]::ReadAllText("$dir\case.json.log")
        Check "a failed gh $call is reported, not parked" ($out -match 'SETUP PROBLEM: Issue #3: GitHub could not be read' -and $log -notmatch '(edit|comment)') "$log $out"
        Check "gh $call is tried 3 times" ([regex]::Matches($log, "(?m)^$call").Count -eq 3) $log
    }

    # Own reports: a reviewer without a build slot, and agy out of quota.
    function Finish-Report([string]$text, [string]$state) {
        [IO.File]::WriteAllText($env:KIT_TEST_REPORT, $text)
        $case = [IO.File]::ReadAllText($env:KIT_TEST_CASE) | ConvertFrom-Json
        $case.issue = $case.issue.Replace('CLOSED', 'OPEN')
        $case.pr = $case.pr -replace '"state":"\w+"', ('"state":"' + $state + '"')
        [IO.File]::WriteAllText($env:KIT_TEST_CASE, ($case | ConvertTo-Json))
        Remove-Item -LiteralPath "$dir\case.json.log" -ErrorAction SilentlyContinue
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" 2>&1 | Out-String -Width 4096) } finally { $ErrorActionPreference = $old }
        [pscustomobject]@{ Out = $out; Log = [IO.File]::ReadAllText("$dir\case.json.log") }
    }
    $r = Finish-Report "VERDICT: SETUP`nPR: https://example.invalid/pull/7`nSUMMARY: no slot" 'OPEN'
    Check 'a reviewer without a build slot parks nothing' ($r.Out -match 'SETUP PROBLEM: Issue #3 .*was not reviewed' -and $r.Log -notmatch '(issue|pr) edit') "$($r.Log) $($r.Out)"
    $r = Finish-Report "VERDICT: FAILED`nPR: https://example.invalid/pull/7`nSUMMARY: red" 'OPEN'
    Check 'a failed review is still parked' ($r.Log -match 'issue edit 3 --add-label agent-failed') $r.Log
    $quota = "STATUS: FAILED`nPR: https://example.invalid/pull/7`nError: AI credits balance is too low"
    $r = Finish-Report $quota 'CLOSED'
    Check 'the same text from Claude is an ordinary failure' ($r.Log -match 'agent-failed' -and -not (Test-Path "$dir\.git\myproject-hydrogen\agy-limit.txt")) $r.Log
    $env:KIT_TEST_RUNNER = 'agy'
    $r = Finish-Report $quota 'CLOSED'
    $env:KIT_TEST_RUNNER = 'claude'
    Check 'agy out of quota parks nothing and is remembered' ($r.Out -match 'agy is out of quota' -and $r.Log -notmatch 'issue edit' -and (Test-Path "$dir\.git\myproject-hydrogen\agy-limit.txt")) "$($r.Log) $($r.Out)"
    Remove-Item -LiteralPath "$dir\.git\myproject-hydrogen\agy-limit.txt" -ErrorAction SilentlyContinue

    # A worktree that cannot be removed (someone else's lock) blocks the merge only when it holds unpushed work.
    $tree = "$dir\wt"
    Invoke-Git -C $dir worktree add -q -b fix/issue-3-x $tree refs/remotes/origin/main | Out-Null
    Invoke-Git -C $dir worktree lock --reason test $tree | Out-Null
    foreach ($o in 'ESCALATE', 'PENDING_MERGE') {
        $out = Finish $o -Tree $tree
        Check "$o with a kept but fully pushed worktree can be merged" ($out -match 'kept: .*wt' -and $out -match "Merge it: .*$merge" -and $out -notmatch 'Do not merge yet') $out
    }
    [IO.File]::WriteAllText("$tree\new.txt", 'x')
    foreach ($o in 'ESCALATE', 'PENDING_MERGE') {
        $out = Finish $o -Tree $tree
        Check "$o sends uncommitted kept work back to review" ($out -match "Do not merge yet: .*wt.*$back" -and $out -notmatch '-Reviewed') $out
    }
    Invoke-Git -C $tree add -A | Out-Null
    Invoke-Git -C $tree commit -qm unpushed | Out-Null
    $out = Finish 'ESCALATE' -Tree $tree
    Check 'ESCALATE sends unpushed kept commits back to review' ($out -match "Do not merge yet: .*wt.*$back" -and $out -notmatch '-Reviewed') $out
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
