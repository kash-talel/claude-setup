# Installs or updates the kit in a project.
#
# Usage:  powershell -NoProfile -File sync.ps1 -Target <project checkout> [-Check] [-Force] [-AllowDowngrade]
#         -Check           report what would change, leave the project alone (exit 0 in sync, 2 changes pending)
#         -Force           overwrite kit files that were edited inside the project since the last sync
#         -AllowDowngrade  sync although the kit's HEAD does not contain the commit in kit.lock
#
# A stale kit checkout would roll the project back, the merge gate included. So sync stops unless
# the commit in kit.lock is an ancestor of the kit's HEAD (or HEAD itself). It also fetches
# origin/main in the kit checkout and warns, without stopping, when HEAD is behind it or the
# fetch fails (offline).
#
# Copies kit/scripts, kit/agents, kit/skills/issue and kit/commands into <Target>/.claude/ and
# writes <Target>/.claude/kit.lock: the kit commit plus a SHA-256 per file. The lock lets sync
#   - refuse to overwrite a kit file that was edited in the project (fix it in the kit instead,
#     or pass -Force), and
#   - delete a file the kit no longer ships, but only if the project did not edit it.
# The agent files list the only tools the agents get. A project adds its own (e.g. an MCP server)
# with "agents": { "extraTools": ["mcp__name__*"] } in its .claude/project.json: sync appends them
# to the worker's and reviewer's tools line, and kit.lock records the hash of that result. Run sync after a change.
# Project files are never touched: .claude/project.json, .claude/project-rules.md and
# .claude/settings.json are only created from templates/ when missing. An existing settings.json
# without the kit's two entries (nesting depth, connector hook) is reported on every run. Nothing is committed; review the diff in the project.

param(
    [Parameter(Mandatory = $true)][string]$Target,
    [switch]$Check,
    [switch]$Force,
    [switch]$AllowDowngrade
)

$ErrorActionPreference = 'Stop'
$kitRoot = $PSScriptRoot
$Target = [IO.Path]::GetFullPath($Target).TrimEnd('\')
if (-not (Test-Path -LiteralPath (Join-Path $Target '.git'))) { throw "$Target is not a git checkout" }
if ($Target -ieq ([IO.Path]::GetFullPath($kitRoot).TrimEnd('\'))) { throw 'refusing to sync the kit into itself' }

$kitSha = (& git -C $kitRoot rev-parse HEAD).Trim()
$kitDirty = @(& git -C $kitRoot status --porcelain -- kit templates).Count -gt 0

# kit-relative source dir -> project-relative destination dir
$map = [ordered]@{ 'kit\scripts' = '.claude\scripts'; 'kit\agents' = '.claude\agents'
    'kit\skills\issue' = '.claude\skills\issue'; 'kit\commands' = '.claude\commands' }

# SHA-256 of the file with CRLF turned into LF, so git's autocrlf checkout of a kit file does not
# count as an edit in the project.
function Get-Sha([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return Get-BytesSha ([IO.File]::ReadAllBytes($p))
}
function Get-BytesSha([byte[]]$bytes) {
    $norm = New-Object System.Collections.Generic.List[byte] ($bytes.Length)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 13 -and $i + 1 -lt $bytes.Length -and $bytes[$i + 1] -eq 10) { continue }
        $norm.Add($bytes[$i])
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($norm.ToArray()))).Replace('-', '') } finally { $sha.Dispose() }
}

# git in the kit checkout; the caller reads $LASTEXITCODE. 'Continue', because under 'Stop'
# PowerShell 5.1 turns anything git writes to stderr into a terminating error.
function Invoke-KitGit {
    $ErrorActionPreference = 'Continue'
    & git -C $kitRoot @args 2>$null
}

$lockPath = Join-Path $Target '.claude\kit.lock'
$old = @{}
$locked = ''
if (Test-Path -LiteralPath $lockPath) {
    $lock = [IO.File]::ReadAllText($lockPath) | ConvertFrom-Json
    foreach ($f in @($lock.files)) { $old[[string]$f.path] = [string]$f.sha256 }
    $locked = [string]$lock.commit
}

# Never wait for input: a fetch that needs a password, a passphrase or a host key confirmation
# counts as offline, and so does a connection that stalls.
$sshCmd = if ($env:GIT_SSH_COMMAND) { $env:GIT_SSH_COMMAND } else { [string](Invoke-KitGit config --get core.sshCommand) }
if (-not $sshCmd) { $sshCmd = if ($env:GIT_SSH) { '"' + $env:GIT_SSH.Replace('\', '/') + '"' } else { 'ssh' } }
$sshOpts = if ($sshCmd -match 'plink') { '-batch' } else { '-oBatchMode=yes -oConnectTimeout=15' }   # plink has no -o
$fetchEnv = @{ GIT_TERMINAL_PROMPT = '0'; GCM_INTERACTIVE = 'never'; GIT_ASKPASS = $null
    GIT_SSH_COMMAND = "$sshCmd $sshOpts" }
$savedEnv = @{}
foreach ($n in $fetchEnv.Keys) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
try {
    foreach ($n in $fetchEnv.Keys) { [Environment]::SetEnvironmentVariable($n, $fetchEnv[$n]) }
    Invoke-KitGit -c core.askPass= -c http.lowSpeedLimit=1 -c http.lowSpeedTime=15 fetch --quiet origin '+refs/heads/main:refs/remotes/origin/main' | Out-Null
    $fetched = $LASTEXITCODE -eq 0
} finally { foreach ($n in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) } }
if (-not $fetched) { Write-Output 'warning: could not fetch origin/main in the kit (offline?); this kit checkout may be stale' }
$behind = [string](Invoke-KitGit rev-list --count 'HEAD..refs/remotes/origin/main')
if ($LASTEXITCODE -eq 0 -and [int]$behind -gt 0) {
    Write-Output "warning: the kit's HEAD is $behind commit(s) behind origin/main; update the kit checkout"
}

# Why this sync would be a downgrade, or $null. Anything git cannot confirm counts as one. A lock
# without a commit has nothing to compare.
$downgrade = $null
if ($locked) {
    $known = $locked -match '^[0-9a-f]{40}$'
    if ($known) { Invoke-KitGit cat-file -e "$locked^{commit}" | Out-Null; $known = $LASTEXITCODE -eq 0 }
    if (-not $known) {
        $downgrade = "the kit does not know the commit in kit.lock ($locked): fetch the kit first"
    } else {
        Invoke-KitGit merge-base --is-ancestor $locked $kitSha | Out-Null
        if ($LASTEXITCODE -ne 0) {
            $downgrade = "the commit in kit.lock ($($locked.Substring(0,7))) is not an ancestor of the kit's HEAD ($($kitSha.Substring(0,7))): update the kit checkout"
        }
    }
}

# Extra agent tools from the project. A bad entry stops the run: it goes into the agents' frontmatter.
$extraTools = @()
$configPath = Join-Path $Target '.claude\project.json'
if (Test-Path -LiteralPath $configPath) {
    $config = [IO.File]::ReadAllText($configPath) | ConvertFrom-Json
    $extraTools = @($config.agents.extraTools | Where-Object { $null -ne $_ })
    foreach ($t in $extraTools) {
        # A tool name, or mcp__<server>[__<tool> or __*]. Never every server (mcp__*).
        if ($t -isnot [string] -or $t -cnotmatch '\A(mcp__[A-Za-z0-9_-]+(__\*)?|[A-Za-z]+)\z') {
            throw "project.json agents.extraTools: '$t' is not a tool name"
        }
    }
}

# The agent file with the extra tools appended to its tools line.
function Add-Tools([string]$p) {
    $text = [IO.File]::ReadAllText($p)
    $line = [regex]::Match($text, '(?m)^tools: [^\r\n]*')
    if (-not $line.Success) { throw "$p has no tools line to add agents.extraTools to" }
    $tools = @($line.Value.Substring(7).Split(',') | ForEach-Object { $_.Trim() })
    $tools = @($tools + $extraTools | Select-Object -Unique)
    $text = $text.Substring(0, $line.Index) + 'tools: ' + ($tools -join ', ') + $text.Substring($line.Index + $line.Length)
    return , (New-Object Text.UTF8Encoding($false)).GetBytes($text)
}

$plan = New-Object System.Collections.Generic.List[object]
$new = [ordered]@{}
foreach ($srcRel in $map.Keys) {
    $src = Join-Path $kitRoot $srcRel
    foreach ($f in @(Get-ChildItem -LiteralPath $src -Recurse -File)) {
        $rel = ($map[$srcRel] + $f.FullName.Substring($src.Length)).Replace('\', '/')
        $dst = Join-Path $Target $rel
        $bytes = $null   # set when the installed file differs from the kit's
        if ($srcRel -eq 'kit\agents' -and $extraTools.Count -and $f.Name -ne 'issue-dispatcher.md') { $bytes = Add-Tools $f.FullName }
        $kitHash = if ($bytes) { Get-BytesSha $bytes } else { Get-Sha $f.FullName }
        $new[$rel] = $kitHash
        $cur = Get-Sha $dst
        if ($cur -eq $kitHash) { continue }
        $edited = $cur -and $old.ContainsKey($rel) -and ($cur -ne $old[$rel])
        $unknown = $cur -and -not $old.ContainsKey($rel)   # exists in the project but was never synced
        $plan.Add([pscustomobject]@{ Op = $(if (-not $cur) { 'add' } else { 'update' }); Path = $rel; Src = $f.FullName; Bytes = $bytes
                Conflict = ($edited -or $unknown) })
    }
}
foreach ($rel in $old.Keys) {
    if ($new.Contains($rel)) { continue }
    $dst = Join-Path $Target $rel
    $cur = Get-Sha $dst
    if (-not $cur) { continue }
    $plan.Add([pscustomobject]@{ Op = 'delete'; Path = $rel; Src = $null; Conflict = ($cur -ne $old[$rel]) })
}
foreach ($t in @(@{ Path = '.claude/project.json'; Src = 'templates\project.json' }, @{ Path = '.claude/project-rules.md'; Src = 'templates\project-rules.md' },
        @{ Path = '.claude/settings.json'; Src = 'templates\settings.json' })) {
    if (-not (Test-Path -LiteralPath (Join-Path $Target $t.Path))) {
        $plan.Add([pscustomobject]@{ Op = 'template'; Path = $t.Path; Src = (Join-Path $kitRoot $t.Src); Conflict = $false })
    }
}

# What an existing settings.json still needs for /issue (the kit does not edit it).
$settingsPath = Join-Path $Target '.claude\settings.json'
$needs = @()
if (Test-Path -LiteralPath $settingsPath) {
    $settings = [IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json
    $depth = 0
    if (-not [int]::TryParse([string]$settings.env.CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH, [ref]$depth) -or $depth -lt 4) { $needs += 'env.CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH "4" (without it /issue stops)' }
    $hooks = @($settings.hooks.PreToolUse | ForEach-Object { $_.hooks } | ForEach-Object { [string]$_.command })
    if (-not ($hooks -match 'block-connectors\.ps1')) { $needs += 'the PreToolUse hook block-connectors.ps1 (without it helper agents can use your connectors)' }
}

$conflicts = @($plan | Where-Object Conflict)
$lockedShort = if (-not $locked) { 'no commit' } elseif ($locked.Length -gt 7) { $locked.Substring(0, 7) } else { $locked }
Write-Output "kit HEAD $($kitSha.Substring(0,7)), kit.lock has $lockedShort"
foreach ($p in $plan) { Write-Output ("{0,-8} {1}{2}" -f $p.Op, $p.Path, $(if ($p.Conflict) { '   (edited in the project)' } else { '' })) }
if ($kitDirty) { Write-Output 'note: the kit has uncommitted changes; kit.lock will record the commit, not them' }
foreach ($n in $needs) { Write-Output "warning: .claude/settings.json needs $n; copy it from the kit's templates/settings.json" }
if ($downgrade) { Write-Output "warning: $downgrade" }
if ($Check) { if ($plan.Count -or $needs.Count) { exit 2 } else { Write-Output 'in sync'; exit 0 } }
if ($downgrade -and -not $AllowDowngrade) {
    Write-Output 'If the project was synced from a branch that was squash-merged since, that commit never reaches main: with an up-to-date kit, -AllowDowngrade is right.'
    Write-Output 'sync: stopped. This could roll the project back. Rerun with -AllowDowngrade if that is what you want.'
    exit 1
}
if ($conflicts.Count -and -not $Force) {
    Write-Output "sync: stopped. $($conflicts.Count) kit file(s) were edited in the project. Move the change into the kit, or rerun with -Force to overwrite."
    exit 1
}

foreach ($p in $plan) {
    $dst = Join-Path $Target $p.Path
    if ($p.Op -eq 'delete') { Remove-Item -LiteralPath $dst -Force; continue }
    $dir = Split-Path $dst -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if ($p.Bytes) { [IO.File]::WriteAllBytes($dst, $p.Bytes) } else { Copy-Item -LiteralPath $p.Src -Destination $dst -Force }
}

$lockObj = [ordered]@{ kit = 'claude-setup'; commit = $kitSha; dirty = $kitDirty; synced = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    files = @($new.Keys | ForEach-Object { [ordered]@{ path = $_; sha256 = $new[$_] } }) }
[IO.File]::WriteAllText($lockPath, ($lockObj | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
Write-Output "sync: done ($($plan.Count) change(s)), kit $($kitSha.Substring(0,7))$(if ($kitDirty) { '+dirty' })"
exit 0
