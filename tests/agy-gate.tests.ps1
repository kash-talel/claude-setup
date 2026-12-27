# The real agy-gate.ps1 against a fake gh and a stubbed merge-pr.ps1: which commit may be merged.
# Also policy-selfcheck.ps1, which must notice an owner-only entry that a PR drops.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$cfgPath = "$dir\.claude\project.json"
$config = [IO.File]::ReadAllText($cfgPath).Replace('"review": {', '"review": { "ownerOnlyPrefixes": ["gate/"],').Replace('"mustBeRoutine"', '"mustBeOwnerOnly": ["gate/x.ps1"], "mustBeRoutine"')
[IO.File]::WriteAllText($cfgPath, $config)
Set-OriginMain $dir
[IO.File]::WriteAllText("$dir\.claude\scripts\merge-pr.ps1", 'param([int]$Pr, [string]$Head) Write-Output "GATE pr=$Pr head=$Head"; exit 8')
$sha = 'a' * 40
$harness = @'
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($a -like 'pr view*') { $global:viewed = $true; return '{"number":7,"state":"OPEN","baseRefName":"main","headRefName":"fix/issue-3-x","headRefOid":"' + $env:KIT_TEST_HEAD + '","url":"u"}' }
    if ($a -like 'api*/files*') { if (-not $global:viewed) { throw 'the files were read before the head' }; return $env:KIT_TEST_FILE + "`t`tmodified" }
    if ($a -like 'pr comment*' -or $a -like 'pr close*' -or $a -like 'pr edit*' -or $a -like 'issue edit*') { return }
    throw "fake gh: unexpected call: $a"
}
& "$PSScriptRoot\.claude\scripts\agy-gate.ps1" -Pr 7
exit $LASTEXITCODE
'@
[IO.File]::WriteAllText("$dir\harness.ps1", $harness)
function Run([string]$script) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $script 2>&1 | Out-String) } finally { $ErrorActionPreference = $old }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}
function Gate([string]$File = 'docs/a.md', [string]$Head = $sha) {
    $env:KIT_TEST_FILE = $File; $env:KIT_TEST_HEAD = $Head
    Run "$dir\harness.ps1"
}

try {
    $r = Gate
    Check 'the merge gate gets the commit whose files were checked' ($r.Out -match "GATE pr=7 head=$sha") $r.Out
    Check 'its exit code is passed on' ($r.Code -eq 8) "exit $($r.Code)"
    $r = Gate -Head ''
    Check 'an unreadable head is not merged' ($r.Code -eq 1 -and $r.Out -notmatch 'GATE') "exit $($r.Code): $($r.Out)"
    $r = Gate -File '.gitattributes'
    Check 'a file that is not Markdown is rejected' ($r.Code -eq 3 -and $r.Out -notmatch 'GATE') "exit $($r.Code): $($r.Out)"

    $selfcheck = "$dir\.claude\scripts\policy-selfcheck.ps1"
    $r = Run $selfcheck
    Check 'the self-check passes with the entry' ($r.Code -eq 0) $r.Out
    [IO.File]::WriteAllText($cfgPath, $config.Replace('"ownerOnlyPrefixes": ["gate/"]', '"ownerOnlyPrefixes": ["other/"]'))
    $r = Run $selfcheck
    Check 'the self-check fails when the entry is dropped, though main has it' ($r.Code -eq 1 -and $r.Out -match 'not owner-only: gate/x\.ps1') "exit $($r.Code): $($r.Out)"
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
