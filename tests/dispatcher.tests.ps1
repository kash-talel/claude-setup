# What lets /issue run in the background (#4, #16): claims, the nesting-depth check, and the hook
# that keeps connectors out of subagents. Real scripts, fake gh.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
$cfgPath = "$dir\.claude\project.json"
[IO.File]::WriteAllText("$dir\harness.ps1", @'
param([int]$Number = 0, [switch]$Force)
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($a -like 'repo view*') { return 'owner' }
    if ($a -like 'pr list*') { return '[]' }
    if ($a -like 'issue list*') { return '[{"number":3,"title":"[UI] t","labels":[]},{"number":5,"title":"[UI] t","labels":[]}]' }
    if ($a -like 'issue view*') { return '{"number":' + $args[2] + ',"title":"[UI] t","labels":[],"state":"OPEN"}' }
    throw "fake gh: unexpected call: $a"
}
& "$PSScriptRoot\.claude\scripts\issue-next.ps1" -Number $Number -Force:$Force
'@)
function Next([string[]]$more = @()) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" @more 2>&1 | Out-String) } finally { $ErrorActionPreference = $old }
    try { return $out | ConvertFrom-Json } catch { return [pscustomobject]@{ action = "broken: $out"; number = 0; note = '' } }
}
function Hook([string]$json) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $json | & powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\.claude\scripts\block-connectors.ps1" 2>$null | Out-Null } finally { $ErrorActionPreference = $old }
    return $LASTEXITCODE
}

try {
    # --- a second run does not take the same issue ---
    $r = Next
    Check 'the first run takes the first issue' ($r.action -eq 'dispatch' -and $r.number -eq 3) "$r"
    Check 'a run gets the command for its reports' ($r.report_command -match '^powershell -NoProfile -File "([A-Z]:/[^"]+/issue-report\.ps1)" -Number 3 -Claim [0-9a-f]{8}$' -and (Test-Path -LiteralPath $Matches[1])) "$r"
    $first = $r.report_command
    $r = Next
    Check 'a second run takes the next one' ($r.action -eq 'dispatch' -and $r.number -eq 5) "$r"
    $r = Next
    Check 'a third has nothing to do' ($r.action -eq 'none') "$r"
    $r = Next '-Number', '3'
    Check 'naming a taken issue is refused, with the way out' ($r.action -eq 'none' -and $r.note -match 'another /issue run' -and $r.note -match '/issue 3 force') "$r"
    $r = Next '-Number', '3', '-Force'
    Check 'force starts a run of its own' ($r.report_command -and $r.report_command -ne $first) "$r"
    Check 'force takes it over' ($r.action -eq 'dispatch' -and $r.number -eq 3) "$r"

    . "$dir\.claude\scripts\Claim.ps1"
    Remove-Claim 3
    $r = Next
    Check 'a finished run frees its issue' ($r.number -eq 3) "$r"
    $claim = Get-ClaimFile 3
    function Write-Claim($at, $id, $started) { [IO.File]::WriteAllText($claim, (@{ at = $at.ToString('o'); pid = $id; started = $started } | ConvertTo-Json)) }
    $now = [datetimeoffset]::Now
    $me = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    Write-Claim $now $PID $me
    Check 'a claim holds while its process lives' ([bool](Get-Claim 3))
    Write-Claim $now $PID '2020-01-01T00:00:00.0000000Z'
    Check 'a reused process id does not hold it' (-not (Get-Claim 3))
    Write-Claim $now 999999 $me
    Check 'a dead process does not hold it' (-not (Get-Claim 3))
    Write-Claim $now.AddHours(-9) $PID $me
    Check 'an old claim ends' (-not (Get-Claim 3))
    [IO.File]::WriteAllText($claim, '{oops')
    Check 'a broken claim does not block the issue' (-not (Get-Claim 3))

    # --- enough nesting for the reviewers ---
    Remove-Claim 3
    foreach ($depth in '', '3', 'x') {
        $env:CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH = $depth
        $r = Next
        Check "depth '$depth' stops before an issue is taken" ($r.action -eq 'setup' -and $r.note -match 'settings\.json' -and -not (Test-Path $claim)) "$r"
    }
    $env:CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH = '5'
    Check 'a higher depth is fine' ((Next).action -eq 'dispatch')

    # --- connectors ---
    $mail = '"tool_name":"mcp__mail__send"'
    $sub = '"agent_id":"a1","agent_type":"general-purpose"'
    Check 'the owner''s conversation keeps connectors' ((Hook "{$mail}") -eq 0)
    Check 'a subagent gets none' ((Hook "{$mail,$sub}") -eq 2)
    Check 'other tools are not affected' ((Hook "{`"tool_name`":`"Bash`",$sub}") -eq 0)
    Check 'unreadable input is refused' ((Hook '{oops') -eq 2)
    Check 'empty input is refused' ((Hook '') -eq 2)
    $template = [IO.File]::ReadAllText($cfgPath)
    foreach ($entry in 'mcp__mail__*', 'mcp__mail', 'mcp__mail__send') {
        [IO.File]::WriteAllText($cfgPath, $template.Replace('"extraTools": []', "`"extraTools`": [`"$entry`"]"))
        Check "extraTools $entry allows it" ((Hook "{$mail,$sub}") -eq 0)
        Check "extraTools $entry allows no other server" ((Hook "{`"tool_name`":`"mcp__mailbox__send`",$sub}") -eq 2)
    }
    Remove-Item -LiteralPath $cfgPath
    Check 'a missing project.json refuses' ((Hook "{$mail,$sub}") -eq 2)
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
