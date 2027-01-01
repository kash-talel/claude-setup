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

# Runs a script the way `powershell -File <script> <args>` does and returns its output as text; its exit
# code is in $LASTEXITCODE. Starting PowerShell costs far more than most cases, so only the first run of
# a script in a test file (and every -Fresh one) is a real process. Later runs get a new runspace in this
# process: own variables, functions and location, and nothing they set outlives them.
# Differences: a script that ends without `exit` leaves the code of its last native command, and
# [Console] output and stdin are not connected. Use -Fresh where a case depends on those.
$script:launched = @{}
function Invoke-Script([string]$File, [string[]]$More = @(), [switch]$Fresh) {
    if ($Fresh -or -not $script:launched[$File]) {
        $script:launched[$File] = $true
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { return (& powershell -NoProfile -ExecutionPolicy Bypass -File $File @More 2>&1 | Out-String -Width 4096) } finally { $ErrorActionPreference = $old }
    }
    # As with -File: -Name is a parameter, everything else is a plain string.
    $line = @($More | ForEach-Object { if ($_ -match '^-[A-Za-z]\w*$') { $_ } else { "'" + $_.Replace("'", "''") + "'" } }) -join ' '
    $envBefore = [Environment]::GetEnvironmentVariables(); $encoding = [Console]::OutputEncoding
    $ps = [powershell]::Create()
    try {
        $ps.Runspace = [runspacefactory]::CreateRunspace([initialsessionstate]::CreateDefault()); $ps.Runspace.Open()
        $ps.Runspace.SessionStateProxy.Path.SetLocation((Get-Location).ProviderPath) | Out-Null
        [void]$ps.AddScript("`$global:LASTEXITCODE = 0
            try { & '$($File.Replace("'", "''"))' $line *>&1 | Out-String -Width 4096 } catch { `$_ | Out-String -Width 4096; `$global:LASTEXITCODE = 1 }
            [int]`$global:LASTEXITCODE")
        $result = @($ps.Invoke())
        if ($result.Count -lt 1 -or $result[-1] -isnot [int]) { throw "Invoke-Script: no exit code from $File" }
        $global:LASTEXITCODE = $result[-1]
        return (@($result | Select-Object -SkipLast 1) -join '')
    } finally {
        if ($ps.Runspace) { $ps.Runspace.Dispose() }
        $ps.Dispose()
        [Console]::OutputEncoding = $encoding
        $envAfter = [Environment]::GetEnvironmentVariables()
        foreach ($n in @($envAfter.Keys)) { if (-not $envBefore.ContainsKey($n)) { [Environment]::SetEnvironmentVariable($n, $null) } }
        foreach ($n in @($envBefore.Keys)) { if ($envBefore[$n] -cne $envAfter[$n]) { [Environment]::SetEnvironmentVariable($n, $envBefore[$n]) } }
    }
}
