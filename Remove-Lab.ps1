#Requires -RunAsAdministrator
#Requires -Version 5.1
<#
.SYNOPSIS
    Deletes every VM of the lab (checkpoints and disks included) and its VM folder. Keeps the switch, ISOs, base images and other labs.
.EXAMPLE
    .\Remove-Lab.ps1 -Lab AD
    .\Remove-Lab.ps1 -Lab AD -Force     # no confirmation prompt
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
    [switch]$Force,
    [switch]$PublishTiming
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
if (-not $Force) {
    $answer = Read-Host "Delete every VM of lab $Lab and its VM folder? Type DELETE to continue"
    if ($answer -cne 'DELETE') { Write-Host 'Cancelled. Nothing changed.'; return }
}
$run = Start-LabRun -Lab $Lab -Operation 'Remove' -Option @{}
$status = 'Interrupted'                 # stays so on Ctrl+C (finally runs, catch does not)
$failure = $null
try {
    Remove-LabDeployment -Lab $Lab -Confirm:$false
    $status = 'Succeeded'
}
catch { $status = 'Failed'; $failure = $_ }
finally { Stop-LabRun -Run $run -Status $status -Publish:$PublishTiming }
if ($failure) { Write-LabFailure -ErrorRecord $failure -Run $run -Next 'close Hyper-V Manager / VM consoles that hold the files, then run it again'; exit 1 }
