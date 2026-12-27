# The agy quota marker (#27) with a fake agy on PATH: what sets it, for how long, and who obeys it.
# Also: git notices on stderr must not crash the shared loaders, and a review score without level=.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$bin = New-TempDir
Set-OriginMain $dir
[IO.File]::WriteAllText("$bin\agy.cmd", "@echo off`r`ntype `"%KIT_TEST_OUT%`"`r`ntype `"%KIT_TEST_ERR%`" 1>&2`r`nexit /b 1`r`n")
$env:KIT_TEST_OUT = "$bin\out.txt"; $env:KIT_TEST_ERR = "$bin\err.txt"
$oldPath = $env:PATH
$marker = "$dir\.git\myproject-hydrogen\agy-limit.txt"
$phrase = 'AI credits balance is too low'

[IO.File]::WriteAllText("$dir\harness.ps1", @'
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($a -like 'repo view*') { return 'owner' }
    if ($a -like 'pr list*') { return '[]' }
    if ($a -like 'issue list*') { return '[{"number":3,"title":"[Docs] t","labels":[]}]' }
    if ($a -like 'api*issues/comments*') { return $env:KIT_TEST_COMMENT }
    if ($a -like 'api*') { return }
    throw "fake gh: unexpected call: $a"
}
if ($env:KIT_TEST_NOISY) {   # git that prints a notice on stderr first
    function global:git { & cmd /c 'echo warning: a notice 1>&2'; & git.exe @args }
}
& "$PSScriptRoot\.claude\scripts\$($env:KIT_TEST_RUN)" @args
exit $LASTEXITCODE
'@)
function Run([string]$script, [string[]]$more = @()) {
    $env:KIT_TEST_RUN = $script
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" @more 2>&1 | Out-String) } finally { $ErrorActionPreference = $old }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

try {
    $env:PATH = "$bin;$oldPath"
    . "$dir\.claude\scripts\Hydrogen.ps1"
    function Ask([string]$Out, [string]$Err = '') {
        Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue
        [IO.File]::WriteAllText($env:KIT_TEST_OUT, $Out); [IO.File]::WriteAllText($env:KIT_TEST_ERR, $Err)
        $work = New-TempDir
        New-Item -ItemType Directory -Path "$work\repo" | Out-Null
        try { $r = Invoke-HydrogenAgent -Work $work -Prompt 'x' -Model 'm' -TimeoutMinutes 1 } finally { Remove-Item -Recurse -Force -LiteralPath $work }
        [pscustomobject]@{ Limited = (Test-Path -LiteralPath $marker); Error = $r.Error }
    }
    foreach ($c in @(
            @{ name = 'the phrase in the error field'; limited = $true; out = "{`"error`":`"$phrase`"}" },
            @{ name = 'the phrase in an error object'; limited = $true; out = "{`"error`":{`"message`":`"$phrase`"}}" },
            @{ name = 'the phrase on stderr'; limited = $true; out = ''; err = "Error: $phrase" },
            @{ name = 'a cut-off answer that quotes it'; limited = $false; out = "{`"steps`":[`"the log says $phrase" },
            @{ name = 'a cut-off answer, even with it on stderr'; limited = $false; out = '{"steps":["x'; err = $phrase },
            @{ name = 'another field that quotes it'; limited = $false; out = "{`"steps`":[`"$phrase`"]}" },
            @{ name = 'denied actions'; limited = $false; out = "{`"error`":`"$phrase`",`"denied_actions`":[{`"action`":`"shell`"}]}" })) {
        $r = Ask $c.out ([string]$c.err)
        Check "$($c.name): marker set=$($c.limited)" ($r.Limited -eq $c.limited -and ($r.Error -like 'agy limit reached*') -eq $c.limited) $r.Error
    }

    Ask '' $phrase | Out-Null
    $until = [datetime]::Parse([IO.File]::ReadAllText($marker), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
    $minutes = ($until - (Get-Date).ToUniversalTime()).TotalMinutes
    Check 'agy is tried again within an hour' ($minutes -gt 50 -and $minutes -le 60) "$minutes minutes"

    $r = Run 'issue-next.ps1'
    Check 'a docs issue goes to Claude while agy is out' ($r.Out -match '"runner":"claude","target":"sonnet"' -and $r.Out -match 'agy limit reached') $r.Out
    Remove-Item -LiteralPath $marker
    Remove-Item -Path "$dir\.git\myproject-locks\claim-*.json"
    $r = Run 'issue-next.ps1'
    Check 'and to agy otherwise' ($r.Out -match '"runner":"agy"') $r.Out

    $env:KIT_TEST_NOISY = '1'
    [IO.File]::WriteAllText("$dir\.claude\scripts\loaders.ps1", '$ErrorActionPreference = ''Stop''; . "$PSScriptRoot\Guard.ps1"; Invoke-Exclusive -Name ''t'' -Action { Write-Output "locked for $($Project.id)" }')
    $r = Run 'loaders.ps1'
    Check 'a git notice on stderr does not stop Project.ps1 or Guard.ps1' ($r.Code -eq 0 -and $r.Out -match 'locked for myproject') $r.Out
    $env:KIT_TEST_NOISY = ''

    function Decide([string]$when, [string]$level) {
        $env:KIT_TEST_COMMENT = '{"u":"https://x/issues/9","a":"OWNER","b":"<!-- review-score v1 ' + $level + 'confirmed=1 cr=1 -->","t":"' + $when + '"}'
        # issue list answers with one issue without a body: no escapes
        (Run 'hydrogen-stats.ps1' '-Decision').Out
    }
    $out = Decide '2026-12-01T00:00:00Z' ''
    Check 'a score that forgot level= is named' ($out -match 'KEEP.*missing or unknown level= \(PR #9\)') $out
    $out = Decide '2026-11-20T00:00:00Z' ''
    Check 'a score from before level= existed is not' ($out -match 'KEEP' -and $out -notmatch 'unknown level') $out
    $out = Decide '2026-12-01T00:00:00Z' 'level=high '
    Check 'a complete score is not' ($out -match 'KEEP' -and $out -notmatch 'unknown level') $out
} finally {
    $env:PATH = $oldPath
    Remove-Item -Recurse -Force -LiteralPath $dir, $bin
}
Complete-Tests
