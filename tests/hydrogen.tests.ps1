# What is left when Gemini is unavailable (#10): the fixed -Prefetch reason codes of the pre-brief
# and the quota line in the /issue banner. Fake gh and agy, no network.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
# Stand-ins for the parts that need the network or agy.
[IO.File]::WriteAllText("$dir\.claude\scripts\issue-brief.ps1", 'param([int]$Number) Write-Output "the issue"')
[IO.File]::AppendAllText("$dir\.claude\scripts\Hydrogen.ps1", @'

function New-HydrogenSnapshot([string]$Tag, [string]$Oid) {
    $w = Join-Path ([IO.Path]::GetTempPath()) "kit-test-snap-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path "$w\repo" | Out-Null
    return $w
}
function Invoke-HydrogenAgent([string]$Work, [string]$Prompt, [string]$Model, [int]$TimeoutMinutes) {
    return @{ Response = $env:KIT_TEST_ANSWER; Error = $env:KIT_TEST_ERROR }
}
'@)
Set-OriginMain $dir

$harness = @'
function global:gh {
    $a = $args -join ' '
    $global:LASTEXITCODE = 0
    if ($a -like 'api repos*') { return '{"number":5,"updated_at":"2026-01-01T00:00:00Z"}' }
    if ($a -like 'issue view*') { return '{"number":5,"title":"t","state":"CLOSED","closedByPullRequestsReferences":[{"number":6}]}' }
    if ($a -like 'pr list*') { return '[]' }
    if ($a -like 'pr view 6*') { return '{"state":"MERGED"}' }
    throw "fake gh: unexpected call: $a"
}
function global:agy { }
if ($env:KIT_TEST_FINISH) { & "$PSScriptRoot\.claude\scripts\issue-finish.ps1" -Number 5 }
else { & "$PSScriptRoot\.claude\scripts\hydrogen-brief.ps1" -Number 5 -Prefetch -Refresh }
exit $LASTEXITCODE
'@
[IO.File]::WriteAllText("$dir\harness.ps1", $harness)

function Invoke-Harness([string]$AgentError = '', [string]$Answer = '', [switch]$Finish) {
    $env:KIT_TEST_ERROR = $AgentError; $env:KIT_TEST_ANSWER = $Answer; $env:KIT_TEST_FINISH = if ($Finish) { '1' } else { '' }
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\harness.ps1" 2>&1 | Out-String).Trim() } finally { $ErrorActionPreference = $old }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}
function Expect-Code([string]$code, $r) {
    Check "prefetch: $code" ($r.Code -eq 7 -and $r.Out -ceq "HYDROGEN BRIEF #5: unavailable ($code)") "exit $($r.Code): $($r.Out)"
}

try {
    Expect-Code 'timeout' (Invoke-Harness -AgentError 'no answer within 6 minutes')
    Expect-Code 'limit' (Invoke-Harness -AgentError 'agy limit reached (retry after 10:00)')
    Expect-Code 'error' (Invoke-Harness -AgentError 'agy exit 1, no response. agy limit reached, no answer within, answer held back')
    Expect-Code 'withheld' (Invoke-Harness -Answer ('WHERE: ghp_' + ('a' * 30)))
    Expect-Code 'error' (Invoke-Harness -Answer 'model text without the expected line')

    $r = Invoke-Harness -Finish
    Check 'no quota line without a limit' ($r.Code -eq 0 -and $r.Out -match 'for the next one' -and $r.Out -notmatch 'agy limit') "exit $($r.Code): $($r.Out)"
    $marker = "$dir\.git\myproject-hydrogen\agy-limit.txt"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $marker) | Out-Null
    $until = (Get-Date).AddHours(2)
    [IO.File]::WriteAllText($marker, $until.ToUniversalTime().ToString('o'))
    $r = Invoke-Harness -Finish
    Check 'the banner says until when agy is out' ($r.Code -eq 0 -and $r.Out -match "agy limit reached \(retry after $($until.ToString('HH:mm'))\)") "exit $($r.Code): $($r.Out)"
    Expect-Code 'limit' (Invoke-Harness)
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
