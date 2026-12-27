# Installs or updates the kit in a project.
#
# Usage:  powershell -NoProfile -File sync.ps1 -Target <project checkout> [-Check] [-Force]
#         -Check  report what would change, change nothing (exit 0 in sync, 2 changes pending)
#         -Force  overwrite kit files that were edited inside the project since the last sync
#
# Copies kit/scripts, kit/agents, kit/skills/issue and kit/commands into <Target>/.claude/ and
# writes <Target>/.claude/kit.lock: the kit commit plus a SHA-256 per file. The lock lets sync
#   - refuse to overwrite a kit file that was edited in the project (fix it in the kit instead,
#     or pass -Force), and
#   - delete a file the kit no longer ships, but only if the project did not edit it.
# The agent files list the only tools the agents get. A project adds its own (e.g. an MCP server)
# with "agents": { "extraTools": ["mcp__name__*"] } in its .claude/project.json: sync appends them
# to each agent's tools line, and kit.lock records the hash of that result. Run sync after a change.
# Project files are never touched: .claude/project.json and .claude/project-rules.md are only
# created from templates/ when missing. Nothing is committed; review the diff in the project.

param(
    [Parameter(Mandatory = $true)][string]$Target,
    [switch]$Check,
    [switch]$Force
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

$lockPath = Join-Path $Target '.claude\kit.lock'
$old = @{}
if (Test-Path -LiteralPath $lockPath) {
    $lock = [IO.File]::ReadAllText($lockPath) | ConvertFrom-Json
    foreach ($f in @($lock.files)) { $old[[string]$f.path] = [string]$f.sha256 }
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
        if ($srcRel -eq 'kit\agents' -and $extraTools.Count) { $bytes = Add-Tools $f.FullName }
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
foreach ($t in @(@{ Path = '.claude/project.json'; Src = 'templates\project.json' }, @{ Path = '.claude/project-rules.md'; Src = 'templates\project-rules.md' })) {
    if (-not (Test-Path -LiteralPath (Join-Path $Target $t.Path))) {
        $plan.Add([pscustomobject]@{ Op = 'template'; Path = $t.Path; Src = (Join-Path $kitRoot $t.Src); Conflict = $false })
    }
}

$conflicts = @($plan | Where-Object Conflict)
foreach ($p in $plan) { Write-Output ("{0,-8} {1}{2}" -f $p.Op, $p.Path, $(if ($p.Conflict) { '   (edited in the project)' } else { '' })) }
if ($kitDirty) { Write-Output 'note: the kit has uncommitted changes; kit.lock will record the commit, not them' }
if ($Check) { if ($plan.Count) { exit 2 } else { Write-Output 'in sync'; exit 0 } }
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
