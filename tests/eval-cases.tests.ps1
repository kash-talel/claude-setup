# Every planted bug in evals/reviewer/cases is caught by its hidden check, and the clean PRs pass. No model calls. Needs python and cargo.
. (Join-Path $PSScriptRoot 'lib.ps1')
$out = @(& python "$KitRoot\evals\reviewer\run.py" --selftest)
Check 'all cases are valid' ($LASTEXITCODE -eq 0) ($out -join "`n")
Check 'all ten cases ran' (@($out | Where-Object { $_ -match '^ok ' }).Count -ge 10) ($out -join "`n")
Complete-Tests
