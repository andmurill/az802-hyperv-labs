#Requires -RunAsAdministrator
#Requires -Version 5.1
<#
.SYNOPSIS
    Restores EVERY VM of the lab to one checkpoint (default 'baseline'), starts all DCs together, then the members.
.EXAMPLE
    .\Reset-Lab.ps1 -Lab AD
    .\Reset-Lab.ps1 -Lab AD -Checkpoint before-fsmo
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
    [string]$Checkpoint = 'baseline',
    [switch]$PublishTiming
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
$run = Start-LabRun -Lab $Lab -Operation 'Reset' -Option @{ Checkpoint = $Checkpoint }
$status = 'Interrupted'                 # stays so on Ctrl+C (finally runs, catch does not)
$failure = $null
try {
    Restore-LabCheckpoint -Lab $Lab -Name $Checkpoint
    $status = 'Succeeded'
}
catch { $status = 'Failed'; $failure = $_ }
finally { Stop-LabRun -Run $run -Status $status -Publish:$PublishTiming }
if ($failure) { Write-LabFailure -ErrorRecord $failure -Run $run -Next "Save-LabDiagnostic -Lab $Lab  (after Import-Module .\Modules\AZ802Lab\AZ802Lab.psd1)"; exit 1 }
