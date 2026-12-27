# The real issue-next.ps1 against a fake gh: which issue an unattended run picks.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$cfgPath = "$dir\.claude\project.json"
$template = [IO.File]::ReadAllText($cfgPath)
$harness = @'
$s = [IO.File]::ReadAllText($env:KIT_TEST_CASE) | ConvertFrom-Json
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($a -like 'repo view*') { return 'owner' }
    if ($a -like 'pr list*') { return $s.prs }
    if ($a -like 'issue list*') { return $s.issues }
    if ($a -like 'issue view*') { return $s.one }
    throw "fake gh: unexpected call: $a"
}
& $env:KIT_TEST_SCRIPT -Number $s.number
exit $LASTEXITCODE
'@
[IO.File]::WriteAllText("$dir\harness.ps1", $harness)

function Issue([int]$n, [string[]]$labels) {
    $l = @($labels | Where-Object { $_ } | ForEach-Object { '{"name":"' + $_ + '"}' }) -join ','
    '{"number":' + $n + ',"title":"[UI] t","state":"OPEN","labels":[' + $l + ']}'
}
function Next([string]$Issues, [string]$Prs = '[]', [int]$Number = 0, [string]$One = '') {
    $env:KIT_TEST_CASE = "$dir\case.json"; $env:KIT_TEST_SCRIPT = "$dir\.claude\scripts\issue-next.ps1"
    [IO.File]::WriteAllText($env:KIT_TEST_CASE, (@{ issues = $Issues; prs = $Prs; number = $Number; one = $One } | ConvertTo-Json))
    Remove-Item -Path "$dir\.git\myproject-locks\claim-*.json" -ErrorAction SilentlyContinue   # each case is a new run
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" 2>&1 | Out-String) } finally { $ErrorActionPreference = $old }
    try { return $out | ConvertFrom-Json } catch { return [pscustomobject]@{ action = "broken: $out"; number = 0 } }
}

try {
    $r = Next "[$(Issue 5 @()),$(Issue 3 @())]"
    Check 'without requireLabel the lowest open issue is picked' ($r.action -eq 'dispatch' -and $r.number -eq 3) "$r"

    [IO.File]::WriteAllText($cfgPath, $template.Replace('"id":', '"issues": { "requireLabel": "approved" }, "id":'))
    $r = Next "[$(Issue 3 @()),$(Issue 5 @('approved'))]"
    Check 'only an approved issue is picked' ($r.action -eq 'dispatch' -and $r.number -eq 5) "$r"
    $r = Next "[$(Issue 3 @('severity:critical')),$(Issue 5 @('approved'))]"
    Check 'severity does not replace approval' ($r.number -eq 5) "$r"
    $r = Next "[$(Issue 3 @())]"
    Check 'nothing approved means nothing to do' ($r.action -eq 'none') "$r"
    $r = Next "[$(Issue 3 @('approved', 'blocked')),$(Issue 5 @('approved', 'agent-failed'))]"
    Check 'parked issues stay parked when approved' ($r.action -eq 'none') "$r"

    $review = '[{"number":9,"headRefName":"fix/issue-3-x","labels":[{"name":"ai-review"}],"url":"u"}]'
    $r = Next "[$(Issue 3 @()),$(Issue 5 @('approved'))]" $review
    Check 'an unapproved issue is not resumed at review' ($r.number -eq 5) "$r"
    $r = Next "[$(Issue 3 @('approved')),$(Issue 5 @('approved'))]" $review
    Check 'an approved one is' ($r.action -eq 'review' -and $r.pr -eq 9) "$r"
    $r = Next "[$(Issue 3 @('approved')),$(Issue 5 @('approved'))]" $review.Replace('ai-review', 'needs-review')
    Check 'a PR waiting for the owner is skipped' ($r.action -eq 'dispatch' -and $r.number -eq 5) "$r"

    $r = Next '[]' '[]' 3 (Issue 3 @())
    Check 'naming an issue runs it without the label' ($r.action -eq 'dispatch' -and $r.number -eq 3) "$r"

    . "$dir\.claude\scripts\Policy.ps1"
    Check 'the approval label does not change routing' ((Get-Route ('{"title":"[Docs] x","labels":[{"name":"approved"}]}' | ConvertFrom-Json)).runner -eq 'agy')
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
