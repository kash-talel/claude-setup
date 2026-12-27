# The real issue-finish.ps1 against a fake gh: the commands its banner tells the owner to run.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$cfgPath = "$dir\.claude\project.json"
$template = [IO.File]::ReadAllText($cfgPath).Replace('"review": {', '"review": { "ownerOnlyPrefixes": ["gate/"],')
[IO.File]::WriteAllText($cfgPath, $template)
Set-OriginMain $dir

$sha = 'a' * 40; $older = 'b' * 40
$harness = @'
$s = [IO.File]::ReadAllText($env:KIT_TEST_CASE) | ConvertFrom-Json
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($a -like 'issue view*') { return $s.issue }
    if ($a -like 'pr view*') { return $s.pr }
    if ($a -like 'api*/files*') { if ($s.file) { return $s.file }; $global:LASTEXITCODE = 1; return }
    if ($a -like 'pr edit*') { return }
    throw "fake gh: unexpected call: $a"
}
& $env:KIT_TEST_SCRIPT -Number 3 -Report $env:KIT_TEST_REPORT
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
            Check "$o without a try command ($t) prints none" ($out -match 'ACTION REQUIRED' -and $out -notmatch 'Try it|install-main|gh pr merge') $out
        }
    }

    $try = 'run-it -Ref {ref} -Launch'
    $out = Finish 'DONE' -Try $try
    Check 'DONE tries main' ($out -match 'Try it: run-it -Ref origin/main -Launch') $out
    $out = Finish 'ESCALATE' -Try $try
    Check 'ESCALATE tries the PR branch' ($out -match 'Try it: run-it -Ref origin/fix/issue-3-x -Launch') $out
    Check 'ESCALATE merges through the gate' ($out -match $merge -and $out -notmatch 'gh pr merge') $out
    $out = Finish 'ESCALATE' -Try $try -Branch 'fix/issue-3-x;calc'
    Check 'a branch name with shell characters is not printed as a command' ($out -match 'ACTION REQUIRED' -and $out -notmatch 'Try it') $out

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
