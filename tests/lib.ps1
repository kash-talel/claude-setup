# Shared helpers. Dot-source it, call Check for each assertion, end the file with Complete-Tests.
$ErrorActionPreference = 'Stop'
$KitRoot = Split-Path $PSScriptRoot -Parent
# issue-next.ps1 stops below this (a project sets it in .claude/settings.json).
$env:CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH = '4'
$script:passed = 0
$script:failures = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { $script:passed++; return }
    $script:failures++
    Write-Host "FAIL $name $detail"
}

function Complete-Tests {
    Write-Host "$($script:passed) passed, $($script:failures) failed"
    if ($script:failures -or -not $script:passed) { exit 1 }
    exit 0
}

# git writes notices to stderr, which 5.1 turns into a terminating error under 'Stop'.
function Invoke-Git {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $o = & git -c user.name=test -c user.email=test@example.invalid -c core.autocrlf=false @args 2>$null } finally { $ErrorActionPreference = $old }
    if ($LASTEXITCODE -ne 0) { throw "git $args failed" }
    return $o
}

function New-TempDir {
    $d = Join-Path ([IO.Path]::GetTempPath()) "kit-test-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $d | Out-Null
    return (Get-Item -LiteralPath $d).FullName
}

# A git repo with the kit scripts and the template project.json, as a project would have them.
function New-KitProject {
    $d = New-TempDir
    Invoke-Git -C $d init -q | Out-Null
    New-Item -ItemType Directory -Path "$d\.claude" | Out-Null
    Copy-Item -Recurse -LiteralPath "$KitRoot\kit\scripts" -Destination "$d\.claude\scripts"
    Copy-Item -LiteralPath "$KitRoot\templates\project.json" -Destination "$d\.claude\project.json"
    return $d
}

# Commits the project as it is now and makes that commit origin/main.
function Set-OriginMain([string]$d) {
    Invoke-Git -C $d add -A | Out-Null
    Invoke-Git -C $d commit -qm main | Out-Null
    Invoke-Git -C $d update-ref refs/remotes/origin/main HEAD | Out-Null
}
