#Requires -RunAsAdministrator
#Requires -Version 5.1
<#
.SYNOPSIS
    Takes a checkpoint with the same name on EVERY VM of the lab (restore it with Reset-Lab.ps1 -Checkpoint <name>).
    DCs use production-only checkpoints: if the guest cannot take one (VSS), the command fails instead of taking a standard one.
.EXAMPLE
    .\Checkpoint-Lab.ps1 -Lab AD -Name before-fsmo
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
    [Parameter(Mandatory)][string]$Name
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
try { Save-LabCheckpoint -Lab $Lab -Name $Name }
catch { Write-LabFailure -ErrorRecord $_ -Next 'check the VM named above (vmconnect localhost <VM>); a production checkpoint needs VSS working in the guest'; exit 1 }
