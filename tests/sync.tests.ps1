# sync.ps1 between throwaway repos: install, no change, edited file, removed file, self-sync,
# and a kit checkout that is behind the lock or behind origin/main.
. (Join-Path $PSScriptRoot 'lib.ps1')
$kit = New-TempDir
$proj = New-TempDir
$up = New-TempDir
try {
    Copy-Item -Recurse -LiteralPath "$KitRoot\kit", "$KitRoot\templates", "$KitRoot\sync.ps1" -Destination $kit
    Invoke-Git -C $kit init -q | Out-Null
    Invoke-Git -C $kit add -A | Out-Null
    Invoke-Git -C $kit commit -qm kit | Out-Null
    Invoke-Git -C $proj init -q | Out-Null

    function Sync([string]$target, [string[]]$more = @()) {
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File "$kit\sync.ps1" -Target $target @more 2>&1 | Out-String) } finally { $ErrorActionPreference = $old }
        [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
    }

    Check 'check before install reports changes' ((Sync $proj '-Check').Code -eq 2)
    Check 'check changes nothing' (-not (Test-Path "$proj\.claude"))
    $r = Sync $proj
    Check 'install succeeds' ($r.Code -eq 0) $r.Out
    foreach ($f in 'scripts\merge-pr.ps1', 'agents\issue-worker.md', 'skills\issue\SKILL.md', 'commands\routing.md', 'project.json', 'project-rules.md', 'settings.json') {
        Check "install creates $f" (Test-Path "$proj\.claude\$f")
    }
    $lock = [IO.File]::ReadAllText("$proj\.claude\kit.lock") | ConvertFrom-Json
    Check 'the lock records the kit commit' ($lock.commit -eq (Invoke-Git -C $kit rev-parse HEAD))
    Check 'a second check is in sync' ((Sync $proj '-Check').Code -eq 0)

    [IO.File]::WriteAllText("$proj\.claude\project.json", '{ "id": "mine", "description": "mine" }')
    $merge = "$proj\.claude\scripts\merge-pr.ps1"
    [IO.File]::WriteAllText($merge, [IO.File]::ReadAllText($merge).Replace("`r`n", "`n").Replace("`n", "`r`n"))
    Check 'CRLF line endings are not an edit' ((Sync $proj '-Check').Code -eq 0)

    [IO.File]::AppendAllText($merge, "# edited`n")
    Check 'an edited kit file is refused' ((Sync $proj).Code -eq 1)
    Check 'a refused sync keeps the edit' ([IO.File]::ReadAllText($merge).Contains('# edited'))
    Check '-Force overwrites the edit' ((Sync $proj '-Force').Code -eq 0 -and -not [IO.File]::ReadAllText($merge).Contains('# edited'))

    # Agent tool allowlists, and a project's additions to them.
    $base = 'tools: Bash, PowerShell, Read, Edit, Write, Grep, Glob, Skill, ToolSearch, TaskStop'
    function Tools([string]$agent) {
        $t = [IO.File]::ReadAllText("$proj\.claude\agents\$agent.md")
        # the frontmatter only
        $m = [regex]::Match($t, '\A---\r?\n(?:(?!---)[^\r\n]*\r?\n)*?(tools: [^\r\n]*)')
        $m.Groups[1].Value
    }
    function Set-Config([string]$extra) { [IO.File]::WriteAllText("$proj\.claude\project.json", "{ `"id`": `"mine`", `"description`": `"mine`"$extra }") }
    # settings.json: created once, then only reported on.
    $settingsPath = "$proj\.claude\settings.json"
    $kitSettings = [IO.File]::ReadAllText($settingsPath)
    [IO.File]::WriteAllText($settingsPath, '{ "env": { "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH": "3" } }')
    $r = Sync $proj '-Check'
    Check 'check names what settings.json lacks' ($r.Code -eq 2 -and $r.Out -match 'needs env\.CLAUDE_CODE_MAX' -and $r.Out -match 'needs the PreToolUse hook') $r.Out
    $r = Sync $proj
    Check 'sync leaves an existing settings.json alone' ($r.Code -eq 0 -and $r.Out -match 'settings\.json needs' -and [IO.File]::ReadAllText($settingsPath).Contains('"3"')) $r.Out
    [IO.File]::WriteAllText($settingsPath, $kitSettings)
    Check 'the kit settings are complete' ((Sync $proj '-Check').Code -eq 0)

    Check 'the worker has an allowlist' ((Tools 'issue-worker') -ceq $base) (Tools 'issue-worker')
    Check 'the reviewer may also start subagents' ((Tools 'pr-reviewer') -ceq "$base, Agent") (Tools 'pr-reviewer')

    Set-Config ', "agents": { "extraTools": ["mcp__browser__*", "WebFetch", "Read"] }'
    Check 'check reports added tools' ((Sync $proj '-Check').Code -eq 2)
    $r = Sync $proj
    Check 'added tools sync without -Force' ($r.Code -eq 0) $r.Out
    Check 'the worker gets the project tools once' ((Tools 'issue-worker') -ceq "$base, mcp__browser__*, WebFetch") (Tools 'issue-worker')
    Check 'the dispatcher does not' ((Tools 'issue-dispatcher') -ceq 'tools: Bash, PowerShell, Read, Write, Agent') (Tools 'issue-dispatcher')
    Check 'the reviewer gets the project tools' ((Tools 'pr-reviewer') -ceq "$base, Agent, mcp__browser__*, WebFetch") (Tools 'pr-reviewer')
    Check 'added tools are in sync afterwards' ((Sync $proj '-Check').Code -eq 0)

    foreach ($bad in '"mcp__*"', '"*"', '"Bash, mcp__x"', '"x\nmodel: opus"', '""', '5') {
        Set-Config ", `"agents`": { `"extraTools`": [$bad] }"
        Check "a bad tool entry stops the sync: $bad" ((Sync $proj).Code -eq 1 -and (Tools 'issue-worker') -ceq "$base, mcp__browser__*, WebFetch")
    }

    Set-Config ''
    Check 'removed tools are taken out again' ((Sync $proj).Code -eq 0 -and (Tools 'issue-worker') -ceq $base)

    Invoke-Git -C $kit rm -q kit/scripts/ci-digest.md | Out-Null
    Invoke-Git -C $kit commit -qm remove | Out-Null
    $r = Sync $proj
    Check 'a file the kit dropped is deleted' ($r.Code -eq 0 -and -not (Test-Path "$proj\.claude\scripts\ci-digest.md")) $r.Out
    Check 'project.json is never overwritten' ([IO.File]::ReadAllText("$proj\.claude\project.json").Contains('mine'))

    Check 'the kit refuses to sync into itself' ((Sync $kit).Code -ne 0)
    Check 'a refused self-sync writes nothing' (-not (Test-Path "$kit\.claude"))

    function Read-Lock { [IO.File]::ReadAllText("$proj\.claude\kit.lock") }
    function Short([string]$sha) { $sha.Substring(0, 7) }
    Check 'a kit without origin only warns' ((Sync $proj).Out.Contains('could not fetch origin/main'))

    # $newer changes the merge gate; the kit is then checked out one commit back, as if stale.
    $older = Invoke-Git -C $kit rev-parse HEAD
    [IO.File]::AppendAllText("$kit\kit\scripts\merge-pr.ps1", "# newer`n")
    Invoke-Git -C $kit commit -qam newer | Out-Null
    $newer = Invoke-Git -C $kit rev-parse HEAD
    Invoke-Git -C $up init -q --bare | Out-Null
    Invoke-Git -C $kit remote add origin $up | Out-Null
    Invoke-Git -C $kit push -q origin HEAD:refs/heads/main | Out-Null
    $r = Sync $proj
    Check 'an upgrade succeeds without warnings' ($r.Code -eq 0 -and -not $r.Out.Contains('warning:')) $r.Out
    $before = Read-Lock
    Invoke-Git -C $kit checkout -q $older | Out-Null

    $r = Sync $proj '-Check'
    Check 'check shows both commits' ($r.Out.Contains("kit HEAD $(Short $older), kit.lock has $(Short $newer)")) $r.Out
    Check 'check warns about the downgrade' ($r.Code -eq 2 -and $r.Out.Contains('is not an ancestor')) $r.Out
    Check 'a kit behind origin/main is reported' ($r.Out.Contains('1 commit(s) behind origin/main')) $r.Out
    $r = Sync $proj
    Check 'a downgrade is refused' ($r.Code -eq 1 -and $r.Out.Contains('-AllowDowngrade') -and $r.Out.Contains('squash-merged')) $r.Out
    Check '-Force does not allow a downgrade' ((Sync $proj '-Force').Code -eq 1)
    Check 'a refused downgrade changes nothing' ((Read-Lock) -eq $before -and [IO.File]::ReadAllText($merge).Contains('# newer'))
    $r = Sync $proj '-AllowDowngrade'
    Check '-AllowDowngrade downgrades' ($r.Code -eq 0 -and -not [IO.File]::ReadAllText($merge).Contains('# newer') -and (Read-Lock).Contains($older)) $r.Out

    Invoke-Git -C $kit remote set-url origin "$up-gone" | Out-Null
    $r = Sync $proj
    Check 'offline only warns' ($r.Code -eq 0 -and $r.Out.Contains('could not fetch origin/main')) $r.Out

    # A fake ssh that records its arguments and fails.
    Invoke-Git -C $kit remote set-url origin 'ssh://example.invalid/kit' | Out-Null
    $env:GIT_SSH_COMMAND = 'f() { echo "$@" >> "' + $up.Replace('\', '/') + '/ssh.log"; return 1; }; f'
    try { $r = Sync $proj } finally { $env:GIT_SSH_COMMAND = $null }
    Check 'an ssh fetch cannot prompt' ($r.Code -eq 0 -and [IO.File]::ReadAllText("$up\ssh.log").Contains('BatchMode=yes')) $r.Out

    # The owner's own ssh program (here plink, through GIT_SSH) is still the one that runs.
    [IO.File]::WriteAllText("$up\plink", "#!/bin/sh`necho `"`$@`" >> '$($up.Replace('\', '/'))/plink.log'`nexit 1`n")
    $env:GIT_SSH = "$up\plink"
    try { $r = Sync $proj } finally { $env:GIT_SSH = $null }
    $log = if (Test-Path "$up\plink.log") { [IO.File]::ReadAllText("$up\plink.log") } else { '' }
    Check 'GIT_SSH plink is kept and cannot prompt' ($r.Code -eq 0 -and $log.Contains('-batch') -and -not $log.Contains('BatchMode')) "$log $($r.Out)"

    foreach ($bad in ('0' * 40), '--all') {
        [IO.File]::WriteAllText("$proj\.claude\kit.lock", (Read-Lock).Replace($older, $bad))
        $r = Sync $proj
        Check "an unknown locked commit is refused: $bad" ($r.Code -eq 1 -and $r.Out.Contains('fetch the kit first')) $r.Out
        [IO.File]::WriteAllText("$proj\.claude\kit.lock", (Read-Lock).Replace($bad, $older))
    }

    $lock = Read-Lock | ConvertFrom-Json
    $lock.PSObject.Properties.Remove('commit')
    [IO.File]::WriteAllText("$proj\.claude\kit.lock", ($lock | ConvertTo-Json -Depth 5))
    $r = Sync $proj
    Check 'a lock without a commit still syncs' ($r.Code -eq 0 -and (Read-Lock).Contains($older)) $r.Out
} finally { Remove-Item -Recurse -Force -LiteralPath $kit, $proj, $up }
Complete-Tests
