#Requires -RunAsAdministrator
#Requires -Version 5.1
<#
.SYNOPSIS
    Health check of a deployed lab: dcdiag on every DC, replication, roles, secure channels, cross-forest DNS.
    -Diagnose also collects diagnostics of every VM when something fails (Logs\<Lab>\<date>-diag\diag).
.EXAMPLE
    .\Test-Lab.ps1 -Lab AD
    .\Test-Lab.ps1 -Lab AD -Diagnose
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ArgumentCompleter({
        param($Command, $Parameter, $Word)
        $d = Split-Path -Parent (Get-Command $Command -ErrorAction SilentlyContinue).Source
        while ($d -and -not (Test-Path (Join-Path $d 'Labs'))) { $d = Split-Path -Parent $d }
        if ($d) { Get-ChildItem (Join-Path $d 'Labs') -Directory | Where-Object Name -like "$Word*" | ForEach-Object Name }
    })]
    [string]$Lab,
    [switch]$Diagnose
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
try { $ok = Test-LabDeployment -Lab $Lab }
catch { Write-LabFailure -ErrorRecord $_; exit 1 }
if (-not $ok) {
    Write-Host "`nSome checks failed." -ForegroundColor Red
    if ($Diagnose) { Save-LabDiagnostic -Lab $Lab } else { Write-Host "Collect diagnostics with: .\Test-Lab.ps1 -Lab $Lab -Diagnose" -ForegroundColor Yellow }
    exit 1
}
Write-Host "`nAll checks passed." -ForegroundColor Green
