# Invoke-Script: a later run (in this process) must look like the first one (a real process).
. (Join-Path $PSScriptRoot 'lib.ps1')
$dir = New-TempDir
$f = "$dir\it's.ps1"
[IO.File]::WriteAllText($f, @'
param([int]$N = 0, [string]$Text = '', [switch]$Throw)
Write-Output "N=$N Text=$Text seen=$global:seen env=$env:KIT_TEST_LEAK in=$((Get-Location).ProviderPath)"
Write-Host 'from the host'
Write-Error 'a soft error'
$global:seen = 'yes'; $env:KIT_TEST_LEAK = 'yes'; $env:KIT_TEST_KEPT = 'changed'
[Console]::OutputEncoding = [Text.Encoding]::GetEncoding(850)
Set-Location $env:SystemRoot
if ($Throw) { throw 'a hard error' }
exit $N
'@)
$env:KIT_TEST_LEAK = $null; $env:KIT_TEST_KEPT = 'kept'
$encoding = [Console]::OutputEncoding.CodePage
Push-Location $dir
try {
    foreach ($how in 'process', 'runspace', 'runspace again') {
        $out = Invoke-Script $f '-N', '7', '-Text', "a 'b' `$c"
        Check "${how}: exit code" ($LASTEXITCODE -eq 7) "$LASTEXITCODE"
        Check "${how}: arguments, clean state and location" ($out.Contains("N=7 Text=a 'b' `$c seen= env= in=$dir")) $out
        Check "${how}: host and error output" ($out -match 'from the host' -and $out -match 'a soft error') $out
        Check "${how}: environment, encoding and location are restored" (-not $env:KIT_TEST_LEAK -and $env:KIT_TEST_KEPT -eq 'kept' -and [Console]::OutputEncoding.CodePage -eq $encoding -and (Get-Location).ProviderPath -eq $dir)
    }
    foreach ($fresh in $true, $false) {
        $out = Invoke-Script $f '-Throw' -Fresh:$fresh
        Check "fresh=${fresh}: an uncaught error is exit 1" ($LASTEXITCODE -eq 1 -and $out -match 'a hard error') "$LASTEXITCODE $out"
        [void](Invoke-Script $f -Fresh:$fresh)
        Check "fresh=${fresh}: exit 0" ($LASTEXITCODE -eq 0) "$LASTEXITCODE"
    }
} finally { Pop-Location; Remove-Item -Recurse -Force -LiteralPath $dir }
Complete-Tests
