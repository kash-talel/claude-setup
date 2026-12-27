# The real merge-pr.ps1 against a fake gh, a stubbed first pass and a fake clock (no waiting, no network).
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$cfgPath = "$dir\.claude\project.json"
[IO.File]::WriteAllText($cfgPath, [IO.File]::ReadAllText($cfgPath).Replace('"ciRetryJob": ""', '"ciRetryJob": "tests*"').Replace('"review": {', '"review": { "ownerOnlyPrefixes": ["gate/"],'))
$sha = 'a' * 40; $moved = 'b' * 40
[IO.File]::WriteAllText("$dir\.claude\scripts\hydrogen-review.ps1", @'
param([int]$Pr)
$code = [int]$env:KIT_TEST_FIRSTPASS
$word = switch ($code) { 0 { 'CLEAN' } 3 { 'FINDINGS' } 8 { 'skipped (Markdown only)' } default { 'unavailable: stub' } }
if (-not $env:KIT_TEST_SILENT) { Write-Output "HYDROGEN #${Pr}: $word" }
exit $code
'@)
[IO.File]::WriteAllText("$dir\.claude\scripts\ci-digest.ps1", 'param([int]$Pr, [string]$Run) Write-Output "digest runs=$Run"')

# A real origin, because the gate fetches main before it reads the owner's rules from it.
Invoke-Git init -q --bare "$dir\.git\origin.git" | Out-Null
Invoke-Git -C $dir remote add origin "$dir\.git\origin.git" | Out-Null
function Publish-Main { Set-OriginMain $dir; Invoke-Git -C $dir push -qf origin HEAD:refs/heads/main | Out-Null }
Publish-Main

# Runs in the child process. Functions win over gh.exe and over the cmdlets.
$harness = @'
$s = [IO.File]::ReadAllText($env:KIT_TEST_CASE) | ConvertFrom-Json
$global:now = [datetime]'2026-01-01'
$global:poll = 0
function global:Get-Date { $global:now }
function global:Start-Sleep { param([int]$Seconds) $global:now = $global:now.AddSeconds($Seconds) }
function global:gh {
    $a = $args -join ' '
    [IO.File]::AppendAllText($env:KIT_TEST_CASE + '.log', "$a`n")
    $global:LASTEXITCODE = 0
    if ($a -like 'pr view*') { if ($global:mergeTried) { return $s.viewAfter }; return $s.view }
    if ($a -like 'pr checks*') {
        $i = [Math]::Min($global:poll, $s.checks.Count - 1); $global:poll++
        # The owner pushes new rules to main while the gate waits for CI.
        if ($env:KIT_TEST_NEWMAIN) { & git.exe -C $env:KIT_TEST_ORIGIN update-ref refs/heads/main $env:KIT_TEST_NEWMAIN }
        if ($s.checks[$i]) { return $s.checks[$i] }
        $global:LASTEXITCODE = 1; return
    }
    if ($a -like 'api*/files*') { return $s.files }
    if ($a -like 'pr merge*' -and $s.mergeFails) { $global:mergeTried = $true; $global:LASTEXITCODE = 1; return 'refused' }
    if ($a -like 'pr merge*' -or $a -like 'pr edit*' -or $a -like 'run rerun*' -or $a -like 'api -X DELETE*') { return }
    $global:LASTEXITCODE = 1
    throw "fake gh: unexpected call: $a"
}
if ($env:KIT_TEST_FETCHFAILS) {
    $global:fetchFails = [int]$env:KIT_TEST_FETCHFAILS
    function global:git {
        if ($args -contains 'fetch' -and $global:fetchFails -gt 0) { $global:fetchFails--; $global:LASTEXITCODE = 1; return }
        & git.exe @args
    }
}
if ($s.reviewed) { & $env:KIT_TEST_SCRIPT -Pr 7 -Reviewed -Head $s.head } else { & $env:KIT_TEST_SCRIPT -Pr 7 }
exit $LASTEXITCODE
'@
[IO.File]::WriteAllText("$dir\harness.ps1", $harness)

function Invoke-Gate([string[]]$Checks, [string]$File = 'src/ui.rs', [string[]]$Labels = @(), [string]$Mergeable = 'MERGEABLE', [string]$State = 'OPEN', [int]$FirstPass = 0, [switch]$Reviewed, [string]$Approved = '', [string]$HeadAfterFailedMerge = '', [string]$PrHead = $sha) {
    $case = "$dir\case.json"
    Remove-Item -LiteralPath "$case.log" -ErrorAction SilentlyContinue
    $view = [ordered]@{ number = 7; state = $State; url = 'https://example.invalid/pull/7'; headRefName = 'fix/issue-1-x'; headRefOid = $PrHead; mergeable = $Mergeable
        labels = @($Labels | ForEach-Object { @{ name = $_ } }) } | ConvertTo-Json -Compress -Depth 5
    [IO.File]::WriteAllText($case, ([ordered]@{ view = $view; viewAfter = $view.Replace($sha, $HeadAfterFailedMerge); mergeFails = [bool]$HeadAfterFailedMerge; head = $Approved; checks = $Checks; files = "$File`t`tmodified"; reviewed = [bool]$Reviewed } | ConvertTo-Json -Depth 5))
    $env:KIT_TEST_CASE = $case; $env:KIT_TEST_SCRIPT = "$dir\.claude\scripts\merge-pr.ps1"; $env:KIT_TEST_FIRSTPASS = $FirstPass
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" 2>&1 | Out-String) } finally { $ErrorActionPreference = $old }
    $code = $LASTEXITCODE
    $log = if (Test-Path -LiteralPath "$case.log") { [IO.File]::ReadAllText("$case.log") } else { '' }
    [pscustomobject]@{ Code = $code; Out = $out; Log = $log; Merged = ($log -match '(?m)^pr merge ') }
}
function CheckRun([string]$name, [string]$bucket, [int]$run) {
    '{"name":"' + $name + '","bucket":"' + $bucket + '","link":"https://example.invalid/actions/runs/' + $run + '/job/1"}'
}
function Expect([string]$name, $r, [int]$code, [bool]$merged) {
    Check $name ($r.Code -eq $code -and $r.Merged -eq $merged) "exit $($r.Code) (want $code), merged=$($r.Merged) (want $merged): $($r.Out)"
}

try {
    $pass = CheckRun 'lint' 'pass' 11
    $fail = CheckRun 'tests win' 'fail' 22
    $pend = CheckRun 'tests win' 'pending' 22
    $fail2 = CheckRun 'deny' 'fail' 33

    Expect 'green merges' (Invoke-Gate @("[$pass]")) 0 $true
    Expect 'an empty list is not green' (Invoke-Gate @('[]')) 5 $false
    Expect 'no output from gh is not green' (Invoke-Gate @('')) 5 $false
    Expect 'an empty list, then green, merges' (Invoke-Gate @('[]', "[$pass]")) 0 $true
    Expect 'broken JSON is not green' (Invoke-Gate @('{oops')) 5 $false

    $r = Invoke-Gate @("[$pend,$pass]", "[$pass,$pass]")
    Expect 'pending plus pass waits, then merges' $r 0 $true
    Check 'pending plus pass polled twice' ([regex]::Matches($r.Log, 'pr checks').Count -eq 2) $r.Log

    $r = Invoke-Gate @("[$pass,$fail]")
    Expect 'one failure plus one pass is refused' $r 5 $false
    Check 'only the failed check is named' ($r.Out -match 'CI FAILED #7: tests win \(also after one re-run\)') $r.Out
    Check 'the failed run is re-run, not the passing one' ($r.Log -match 'run rerun 22 --failed' -and $r.Log -notmatch 'run rerun 11') $r.Log
    Check 'the digest reads the failed run only' ($r.Out -match 'digest runs=22\s') $r.Out

    $r = Invoke-Gate @("[$fail,$fail2]")
    Expect 'two failures are refused' $r 5 $false
    Check 'two failures are not re-run' ($r.Log -notmatch 'run rerun') $r.Log
    Check 'the digest reads both runs' ($r.Out -match 'digest runs=22,33') $r.Out

    Expect 'a sensitive path needs review' (Invoke-Gate @("[$pass]") -File '.github/workflows/ci.yml') 4 $false
    Expect 'an ai-review label needs review' (Invoke-Gate @("[$pass]") -Labels 'ai-review') 4 $false
    Expect 'a needs-review label waits for the owner' (Invoke-Gate @("[$pass]") -Labels 'needs-review') 4 $false
    Expect 'a first-pass finding needs review' (Invoke-Gate @("[$pass]") -FirstPass 3) 4 $false
    Expect 'a conflict is reported' (Invoke-Gate @("[$pass]") -Mergeable 'CONFLICTING') 6 $false
    Expect 'a closed PR is an error' (Invoke-Gate @("[$pass]") -State 'CLOSED') 1 $false
    Expect 'reviewed and green merges a sensitive path' (Invoke-Gate @("[$pass]") -File 'src/crypto/x.rs' -Reviewed) 0 $true
    $r = Invoke-Gate @("[$pass]") -Labels 'needs-review' -Reviewed
    Expect 'reviewed merges a PR that waited for the owner' $r 0 $true
    Check 'both review labels are cleared' ($r.Log -match '(?m)^pr edit 7 --remove-label ai-review$' -and $r.Log -match '(?m)^pr edit 7 --remove-label needs-review$') $r.Log
    Expect 'reviewed with failed CI is refused' (Invoke-Gate @("[$fail2]") -Reviewed) 5 $false
    Expect 'reviewed with an empty list is refused' (Invoke-Gate @('[]') -Reviewed) 5 $false
    # No first-pass result (#10): CI alone by default, the pr-reviewer when the project asks.
    Expect 'by default an unavailable first pass merges' (Invoke-Gate @("[$pass]") -FirstPass 7) 0 $true
    $plain = [IO.File]::ReadAllText($cfgPath)
    $strict = $plain.Replace('"firstPassUnavailable": "merge"', '"firstPassUnavailable": "review"')
    [IO.File]::WriteAllText($cfgPath, $strict)
    $r = Invoke-Gate @("[$pass]") -FirstPass 7
    Expect 'review policy: unavailable is not merged' $r 4 $false
    Check 'review policy: the PR is labelled ai-review' ($r.Log -match 'pr edit 7 --add-label ai-review') $r.Log
    Expect 'review policy: a crashed first pass is not merged' (Invoke-Gate @("[$pass]") -FirstPass 1) 4 $false
    $env:KIT_TEST_SILENT = '1'
    Expect 'review policy: exit 0 without a result line is not merged' (Invoke-Gate @("[$pass]")) 4 $false
    $env:KIT_TEST_SILENT = ''
    Expect 'review policy: a clean first pass merges' (Invoke-Gate @("[$pass]")) 0 $true
    Expect 'review policy: a skipped first pass merges' (Invoke-Gate @("[$pass]") -FirstPass 8) 0 $true
    Expect 'review policy: an approved PR needs no first pass' (Invoke-Gate @("[$pass]") -FirstPass 7 -Reviewed) 0 $true
    # The PR's own worktree asks for "merge"; origin/main asks for "review".
    Publish-Main
    [IO.File]::WriteAllText($cfgPath, $plain)
    Expect 'a PR cannot switch the review policy off' (Invoke-Gate @("[$pass]") -FirstPass 7) 4 $false
    Invoke-Git -C $dir update-ref refs/remotes/origin/main HEAD~1 | Out-Null
    Expect 'a stale origin/main does not hide the review policy' (Invoke-Gate @("[$pass]") -FirstPass 7) 4 $false
    $env:KIT_TEST_FETCHFAILS = '1'
    Expect 'one failed fetch is retried' (Invoke-Gate @("[$pass]") -FirstPass 7) 4 $false
    $env:KIT_TEST_FETCHFAILS = ''
    Invoke-Git -C $dir remote set-url origin "$dir\.git\missing.git" | Out-Null
    Expect 'nothing merges when main cannot be fetched' (Invoke-Gate @("[$pass]")) 1 $false
    Invoke-Git -C $dir remote set-url origin "$dir\.git\origin.git" | Out-Null
    Publish-Main
    [IO.File]::WriteAllText($cfgPath, $plain.Replace('"firstPassUnavailable": "merge"', '"firstPassUnavailable": "wait"'))
    Expect 'an unknown policy value is refused' (Invoke-Gate @("[$pass]") -FirstPass 7) 1 $false
    [IO.File]::WriteAllText($cfgPath, $plain)

    # Only the commit that was checked is merged (#3).
    $r = Invoke-Gate @("[$pass]")
    Check 'the merge names the checked commit' ($r.Log -match "(?m)^pr merge 7 --squash --match-head-commit $sha$") $r.Log
    $r = Invoke-Gate @("[$pass]") -HeadAfterFailedMerge $moved
    Check 'a push during the wait is exit 8' ($r.Code -eq 8 -and $r.Out -match 'MOVED #7') "exit $($r.Code): $($r.Out)"
    $r = Invoke-Gate @("[$pass]") -HeadAfterFailedMerge $sha
    Check 'another merge failure is still exit 1' ($r.Code -eq 1) "exit $($r.Code): $($r.Out)"
    Expect 'the approved commit merges' (Invoke-Gate @("[$pass]") -Reviewed -Approved $sha) 0 $true
    Expect 'a commit nobody approved is refused' (Invoke-Gate @("[$pass]") -Reviewed -Approved $moved) 8 $false
    Expect 'an unreadable PR head is refused' (Invoke-Gate @("[$pass]") -PrHead '') 1 $false

    # Owner-only paths.
    $r = Invoke-Gate @("[$pass]") -File 'gate/x.ps1' -Reviewed
    Expect 'an approved owner-only path is not merged' $r 7 $false
    Check 'it is handed to the owner' ($r.Log -match 'pr edit 7 --remove-label ai-review --add-label needs-review') $r.Log
    Expect 'an unreviewed owner-only path goes to review first' (Invoke-Gate @("[$pass]") -File 'gate/x.ps1') 4 $false
    Expect 'path case does not matter' (Invoke-Gate @("[$pass]") -File 'GATE/x.ps1' -Reviewed) 7 $false
    Expect '.claude/ is owner-only too' (Invoke-Gate @("[$pass]") -File '.claude/project.json' -Reviewed) 7 $false
    Expect 'a similar name is not owner-only' (Invoke-Gate @("[$pass]") -File 'gateway/x.ps1' -Reviewed) 0 $true
    # A rename out of the folder still counts: the old path is the second column.
    Expect 'moving a file out of an owner-only folder is refused' (Invoke-Gate @("[$pass]") -File "src/x.ps1`tgate/x.ps1`trenamed" -Reviewed) 7 $false
    # Rules the owner adds on main during the CI wait (#26). The PR's worktree stays as it was.
    $env:KIT_TEST_ORIGIN = "$dir\.git\origin.git"
    $before = Invoke-Git -C $dir rev-parse HEAD
    $now = [IO.File]::ReadAllText($cfgPath)
    function New-Main([string]$text) {
        [IO.File]::WriteAllText($cfgPath, $text)
        Invoke-Git -C $dir add -A | Out-Null
        Invoke-Git -C $dir commit -qm rules | Out-Null
        $new = Invoke-Git -C $dir rev-parse HEAD
        Invoke-Git -C $dir push -qf origin HEAD:refs/heads/next | Out-Null
        Invoke-Git -C $dir reset -q --hard $before | Out-Null
        return $new
    }
    function Reset-Main { $env:KIT_TEST_NEWMAIN = ''; Invoke-Git -C $env:KIT_TEST_ORIGIN update-ref refs/heads/main $before | Out-Null }
    Reset-Main
    $env:KIT_TEST_NEWMAIN = New-Main $now.Replace('"gate/"', '"gate/", "src/late/"')
    $r = Invoke-Gate @("[$pass]") -File 'src/late/x.rs' -Reviewed
    Expect 'an owner-only path added during the wait stops an approved PR' $r 7 $false
    Reset-Main
    $env:KIT_TEST_NEWMAIN = New-Main $now.Replace('"gate/"', '"gate/", "src/late/"')
    $r = Invoke-Gate @("[$pass]") -File 'src/late/x.rs'
    Expect 'and sends an unreviewed one to review, not to the owner' $r 4 $false
    Check 'it is labelled ai-review, not needs-review' ($r.Log -match 'pr edit 7 --add-label ai-review' -and $r.Log -notmatch 'needs-review') $r.Log
    Expect 'so does a rule main had from the start' (Invoke-Gate @("[$pass]") -File 'src/late/x.rs') 4 $false
    Reset-Main
    $env:KIT_TEST_NEWMAIN = New-Main $now.Replace('"firstPassUnavailable": "merge"', '"firstPassUnavailable": "review"')
    Expect 'a review policy set during the wait counts' (Invoke-Gate @("[$pass]") -FirstPass 7) 4 $false
    Reset-Main

    # The PR's own worktree drops the entry; origin/main still has it.
    [IO.File]::WriteAllText($cfgPath, [IO.File]::ReadAllText($cfgPath).Replace('"gate/"', ''))
    Expect 'a PR cannot remove its own owner-only rule' (Invoke-Gate @("[$pass]") -File 'gate/x.ps1' -Reviewed) 7 $false
    # No fetch refspec: the fetch succeeds but does not bring the ref back.
    Invoke-Git -C $dir config --unset-all remote.origin.fetch | Out-Null
    Invoke-Git -C $dir update-ref -d refs/remotes/origin/main | Out-Null
    Expect 'an unreadable origin/main is refused' (Invoke-Gate @("[$pass]") -Reviewed) 1 $false
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
