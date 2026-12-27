# Every .ps1 file parses under Windows PowerShell 5.1.
. (Join-Path $PSScriptRoot 'lib.ps1')
Check 'runs under PowerShell 5.1' ($PSVersionTable.PSVersion.Major -eq 5) "got $($PSVersionTable.PSVersion)"
# Tracked and new files, so the installed copy under .claude/ counts and agent worktrees do not.
# A deletion that is not staged yet is still listed: skip it.
$files = @(Invoke-Git -C $KitRoot ls-files --cached --others --exclude-standard '*.ps1' | ForEach-Object { Join-Path $KitRoot $_ } |
    Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-Item -LiteralPath $_ })
foreach ($must in 'sync.ps1', 'merge-pr.ps1', 'run.ps1') { Check "found $must" (@($files | Where-Object { $_.Name -eq $must }).Count -gt 0) }
foreach ($f in $files) {
    $errors = $null; $tokens = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    Check "parse $($f.FullName)" ($errors.Count -eq 0) ($errors -join '; ')
}
Complete-Tests
