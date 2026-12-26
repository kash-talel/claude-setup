# Routing, merge policy, and the floor that a project cannot remove.
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-KitProject
try {
    # A project that tries to switch every review rule off.
    $cfg = '{ "id": "t", "description": "t", "review": { "labels": [], "titleWords": ["Security"], "sensitivePrefixes": [],
        "highRiskLabels": [], "highRiskTitleWords": [], "highRiskPrefixes": [], "opusLabels": ["crypto"], "spotCheckOneIn": 4 } }'
    [IO.File]::WriteAllText("$dir\.claude\project.json", $cfg)
    . "$dir\.claude\scripts\Policy.ps1"

    function Issue([string]$title, [string[]]$labels) {
        [pscustomobject]@{ title = $title; labels = @($labels | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ name = $_ } }) }
    }

    foreach ($p in '.github/workflows/ci.yml', '.claude/scripts/merge-pr.ps1', '.claude\project.json', '.CLAUDE/kit.lock', '.agents/x.md', 'CLAUDE.md', 'AGENTS.md', 'GEMINI.md') {
        Check "floor: $p is sensitive" (Test-SensitivePath $p)
    }
    foreach ($p in '.github/workflows/ci.yml', '.claude/scripts/merge-pr.ps1', '.claude/agents/pr-reviewer.md', '.claude/project.json', '.claude/kit.lock') {
        Check "floor: $p is high-risk" ((Get-HighRiskReason @() @($p)) -ne '')
    }
    Check 'README.md is routine' (-not (Test-SensitivePath 'README.md'))

    foreach ($l in 'severity:critical', 'severity:high', 'review-required') {
        Check "floor: label $l forces review" ((Get-MergePolicy (Issue 'x' @($l))).merge -eq 'review')
    }
    Check 'any part of the title tag forces review' ((Get-MergePolicy (Issue '[Tokens/Security] x' @())).merge -eq 'review')
    Check 'a routine issue merges automatically' ((Get-MergePolicy (Issue '[UI] x' @('bug'))).merge -eq 'auto')

    Check 'critical goes to opus' ((Get-Route (Issue 'x' @('severity:critical'))).target -eq 'opus')
    Check 'high plus a domain label goes to opus' ((Get-Route (Issue 'x' @('severity:high', 'crypto'))).target -eq 'opus')
    Check 'route:opus pins opus' ((Get-Route (Issue 'x' @('route:opus'))).target -eq 'opus')
    Check 'code goes to sonnet' ((Get-Route (Issue 'x' @('bug'))).target -eq 'sonnet')
    Check 'docs go to agy' ((Get-Route (Issue '[Docs] x' @())).runner -eq 'agy')
    Check 'route:claude keeps docs off agy' ((Get-Route (Issue '[Docs] x' @('route:claude'))).runner -eq 'claude')

    Check 'review level: high-risk is never lowered' ((Get-ReviewLevel 'x' $true 'DROP' 1) -like 'high*')
    Check 'review level: no first pass is high' ((Get-ReviewLevel '' $false 'DROP' 1) -like 'high*')
    Check 'review level: unknown scorecard is high' ((Get-ReviewLevel '' $true '' 1) -like 'high*')
    Check 'review level: DROP is medium' ((Get-ReviewLevel '' $true 'DROP' 1) -like 'medium*')

    Check 'gh JSON: an empty list has no items' (@('[]' | ConvertFrom-GhJson).Count -eq 0)
    Check 'gh JSON: two items stay two items' (@('[{"a":1},{"a":2}]' | ConvertFrom-GhJson).Count -eq 2)
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
