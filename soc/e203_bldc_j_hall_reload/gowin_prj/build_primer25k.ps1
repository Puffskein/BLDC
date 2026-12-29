param(
    [Parameter(Mandatory=$true)][string]$GowinShell
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $GowinShell -PathType Leaf)) {
    throw "gw_sh.exe not found: $GowinShell"
}
$compiler = (Resolve-Path -LiteralPath $GowinShell).Path
Push-Location $PSScriptRoot
try {
    & python ../tools/prepare_primer25k.py --check
    if ($LASTEXITCODE -ne 0) { throw 'Firmware preflight failed.' }
    & $compiler build_primer25k.tcl
    if ($LASTEXITCODE -ne 0) { throw 'Gowin build failed. Inspect the synthesis/PnR report.' }
    Write-Host 'Gowin finished. Review timing and pin reports before programming.'
} finally {
    Pop-Location
}
