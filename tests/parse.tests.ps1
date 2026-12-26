# Every .ps1 file parses under Windows PowerShell 5.1.
. (Join-Path $PSScriptRoot 'lib.ps1')
Check 'runs under PowerShell 5.1' ($PSVersionTable.PSVersion.Major -eq 5) "got $($PSVersionTable.PSVersion)"
$files = @(Get-ChildItem "$KitRoot\kit", "$KitRoot\tests" -Recurse -Filter *.ps1) + @(Get-Item "$KitRoot\sync.ps1")
foreach ($f in $files) {
    $errors = $null; $tokens = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    Check "parse $($f.Name)" ($errors.Count -eq 0) ($errors -join '; ')
}
Complete-Tests
