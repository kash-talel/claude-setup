# Kit prompts and scripts must stay generic: spec locations come from project.json specPaths (#7).
. (Join-Path $PSScriptRoot 'lib.ps1')

# No kit file names one project's paths. templates/ holds examples to edit, so it is not checked.
$projectPath = '(?<![\w.-])(docs|src|src-tauri|crates)/[\w*<-]|FORMAT\.md'
$hits = @(Get-ChildItem -LiteralPath "$KitRoot\kit" -Recurse -File | Select-String -Pattern $projectPath |
    ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
Check 'no kit file names a project-specific path' (-not $hits.Count) ($hits -join ', ')

$dir = New-KitProject
$utf8 = New-Object Text.UTF8Encoding($false)
$prompts = 'hydrogen-brief.md', 'hydrogen-review.md'
$default = 'the specs named in .claude/project-rules.md (Specs) or CLAUDE.md, if any'

# Renders a prompt for a project.json with the given specPaths (-omit: no such key at all).
function Get-Rendered([string]$name, $specPaths, [switch]$omit) {
    $cfg = @{ id = 'demo'; description = 'demo, an app where security matters' }
    if (-not $omit) { $cfg.specPaths = $specPaths }
    [IO.File]::WriteAllText("$dir\.claude\project.json", ($cfg | ConvertTo-Json), $utf8)
    . "$dir\.claude\scripts\Project.ps1"
    return Read-ProjectTemplate $name
}

foreach ($p in $prompts) {
    $t = Get-Rendered $p 'spec/wire.md'
    Check "$p names the project's specs" ($t.Contains('spec/wire.md'))
    Check "$p leaves no placeholder" (-not $t.Contains('{{'))
    Check "$p without specPaths uses the default" ((Get-Rendered $p -omit).Contains($default))
    Check "$p with blank specPaths uses the default" ((Get-Rendered $p ' ').Contains($default))
    Check "$p with null specPaths uses the default" ((Get-Rendered $p $null).Contains($default))
}

$template = [IO.File]::ReadAllText("$KitRoot\templates\project.json") | ConvertFrom-Json
Check 'the template project.json has specPaths' ([bool]$template.specPaths)

Remove-Item -Recurse -Force -LiteralPath $dir
Complete-Tests
