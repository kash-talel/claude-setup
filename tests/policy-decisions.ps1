param([string]$PolicyPath, [string]$IssuesJson, [string]$PathsFile, [string]$Out)
$ErrorActionPreference = 'Stop'
. $PolicyPath
$issues = [IO.File]::ReadAllText($IssuesJson) | ConvertFrom-Json
$paths = [IO.File]::ReadAllLines($PathsFile)
$rows = New-Object System.Collections.Generic.List[string]
foreach ($i in $issues) {
    $r = Get-Route $i; $m = Get-MergePolicy $i; $h = Get-HighRiskReason @($i) @()
    $rows.Add("issue $($i.number) | $($r.model) $($r.runner) $($r.target) $($r.reason) | $($m.merge) $($m.why) | risk=$h")
}
foreach ($p in $paths) {
    $rows.Add("path $p | sensitive=$(Test-SensitivePath $p) | risk=$(Get-HighRiskReason @() @($p))")
}
foreach ($risk in '', 'x') { foreach ($fp in $true, $false) { foreach ($sc in 'DROP', 'KEEP', '') { foreach ($roll in 0, 1) {
    $rows.Add("level $risk/$fp/$sc/$roll | $(Get-ReviewLevel $risk $fp $sc $roll)") } } } }
[IO.File]::WriteAllLines($Out, $rows)
