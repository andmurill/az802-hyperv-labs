#Requires -RunAsAdministrator
#Requires -Version 5.1
<#
.SYNOPSIS
    Builds a lab from Labs\<Lab>\Lab.psd1. An existing deployment of the SAME lab is removed first (asks first; other labs are
    never touched), or kept with -Resume. Ends with a full lab test and one 'baseline' checkpoint on every VM.
    Every phase, VM and step is timed: Logs\<Lab>\<date>-deploy\ holds the transcript, timing.csv, timing.md and, after a
    failure, diag\<VM>.txt with everything needed to find the cause. -PublishTiming also copies the report to
    Labs\<Lab>\Timings\ (tracked in git) and adds it to that folder's index.
.EXAMPLE
    .\Deploy-Lab.ps1 -Lab AD
    .\Deploy-Lab.ps1 -Lab AD -Resume                   # keep the VMs that pass their self-test, build the rest
    .\Deploy-Lab.ps1 -Lab AD -Force                    # no confirmation before an existing deployment is deleted
    .\Deploy-Lab.ps1 -Lab AD -IncludeOptional          # also the optional VMs (for example a Windows 11 client)
    .\Deploy-Lab.ps1 -Lab AD -MaxParallel 2            # fewer VMs at the same time (less RAM/disk pressure)
    .\Deploy-Lab.ps1 -Lab AD -PublishTiming            # keep the timing report in Labs\AD\Timings for GitHub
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
    [switch]$Resume,
    [switch]$Force,
    [switch]$IncludeOptional,
    [int]$MaxParallel = 0,
    [switch]$NoCheckpoint,
    [switch]$PublishTiming
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
if (-not $Resume -and -not $Force) {
    $cfg = Import-LabConfig -Lab $Lab
    $existing = @(Get-LabVM -Config $cfg -IncludeOptional | Where-Object { Get-VM -Name $_.Name -ErrorAction SilentlyContinue } | ForEach-Object Name)
    if ($existing) {
        Write-Host "`nLab $($cfg.Name) already has VMs: $($existing -join ', ')." -ForegroundColor Yellow
        Write-Host 'A deploy deletes them (with their checkpoints and any exercise work) and builds everything again.' -ForegroundColor Yellow
        Write-Host 'To keep the healthy ones and build only what is missing, use -Resume instead.' -ForegroundColor Yellow
        $answer = Read-Host 'Type DELETE to continue'
        if ($answer -cne 'DELETE') { Write-Host 'Cancelled. Nothing changed.'; return }
    }
}
$run = Start-LabRun -Lab $Lab -Operation 'Deploy' -Option @{ Resume = [bool]$Resume; IncludeOptional = [bool]$IncludeOptional; MaxParallel = $MaxParallel; NoCheckpoint = [bool]$NoCheckpoint }
$status = 'Interrupted'                 # stays so on Ctrl+C (finally runs, catch does not)
$failure = $null
try {
    Start-LabDeployment -Lab $Lab -Rebuild:(-not $Resume) -Resume:$Resume -IncludeOptional:$IncludeOptional -MaxParallel $MaxParallel -NoCheckpoint:$NoCheckpoint
    $status = 'Succeeded'
}
catch { $status = 'Failed'; $failure = $_ }
finally { Stop-LabRun -Run $run -Status $status -Publish:$PublishTiming }
if ($failure) {
    Write-LabFailure -ErrorRecord $failure -Run $run -Next "fix the cause, then .\Deploy-Lab.ps1 -Lab $Lab -Resume  (or without -Resume for a clean rebuild)"
    exit 1
}
