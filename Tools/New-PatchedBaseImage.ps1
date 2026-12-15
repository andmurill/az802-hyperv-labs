#Requires -RunAsAdministrator
#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the fully updated, sysprepped base image for the lab's Server ISO ONCE (30-90 minutes, internet needed).
    Every VM built afterwards from that ISO starts patched (needed for features such as Windows LAPS on Server 2022).
.EXAMPLE
    .\Tools\New-PatchedBaseImage.ps1 -Lab AD
    .\Tools\New-PatchedBaseImage.ps1 -Lab AD -Force     # refresh with newer updates
    .\Tools\New-PatchedBaseImage.ps1 -Lab AD -Resume    # continue an interrupted run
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
    [switch]$Resume,
    [switch]$PublishTiming
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
$run = Start-LabRun -Lab $Lab -Operation 'PatchedBase' -Option @{ Force = [bool]$Force; Resume = [bool]$Resume }
$status = 'Interrupted'                 # stays so on Ctrl+C (finally runs, catch does not)
$failure = $null
try {
    New-LabPatchedBaseImage -Lab $Lab -Force:$Force -Resume:$Resume
    $status = 'Succeeded'
}
catch { $status = 'Failed'; $failure = $_ }
finally { Stop-LabRun -Run $run -Status $status -Publish:$PublishTiming }
if ($failure) { Write-LabFailure -ErrorRecord $failure -Run $run -Next ".\Tools\New-PatchedBaseImage.ps1 -Lab $Lab -Resume"; exit 1 }
