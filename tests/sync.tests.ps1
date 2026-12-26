# sync.ps1 between throwaway repos: install, no change, edited file, removed file, self-sync.
. (Join-Path $PSScriptRoot 'lib.ps1')
$kit = New-TempDir
$proj = New-TempDir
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
    foreach ($f in 'scripts\merge-pr.ps1', 'agents\issue-worker.md', 'skills\issue\SKILL.md', 'commands\routing.md', 'project.json', 'project-rules.md') {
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

    Invoke-Git -C $kit rm -q kit/scripts/ci-digest.md | Out-Null
    Invoke-Git -C $kit commit -qm remove | Out-Null
    $r = Sync $proj
    Check 'a file the kit dropped is deleted' ($r.Code -eq 0 -and -not (Test-Path "$proj\.claude\scripts\ci-digest.md")) $r.Out
    Check 'project.json is never overwritten' ([IO.File]::ReadAllText("$proj\.claude\project.json").Contains('mine'))

    Check 'the kit refuses to sync into itself' ((Sync $kit).Code -ne 0)
    Check 'a refused self-sync writes nothing' (-not (Test-Path "$kit\.claude"))
} finally { Remove-Item -Recurse -Force -LiteralPath $kit, $proj }
Complete-Tests
