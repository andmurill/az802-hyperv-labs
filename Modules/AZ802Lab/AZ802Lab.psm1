# AZ802Lab - builds, tests, resets and removes Hyper-V labs described by Labs\<Name>\Lab.psd1.

$script:ModuleRoot      = $PSScriptRoot
$script:RepoRoot        = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$script:CredentialCache = @{}

# Private (helpers, role registry) -> Roles\<plug-in>\*.ps1 (each registers itself; its Guest\ scripts run INSIDE VMs and are
# never loaded here) -> Public (exported functions). Guest\ at the module root holds the core's in-guest scripts.
foreach ($folder in 'Private', 'Public') {
    if ($folder -eq 'Public') {
        foreach ($roleDir in Get-ChildItem -Path (Join-Path $PSScriptRoot 'Roles') -Directory -ErrorAction SilentlyContinue | Sort-Object Name) {
            foreach ($file in Get-ChildItem -Path $roleDir.FullName -Filter *.ps1 -File | Sort-Object Name) { . $file.FullName }
        }
    }
    foreach ($file in Get-ChildItem -Path (Join-Path $PSScriptRoot $folder) -Filter *.ps1 -ErrorAction SilentlyContinue) { . $file.FullName }
}

# Keep the host awake while the module is loaded: sleep pauses every VM and long waits time out.
# ES_CONTINUOUS | ES_SYSTEM_REQUIRED; released automatically when the PowerShell process ends.
if (-not ('LabPower.Native' -as [type])) {
    Add-Type -Namespace LabPower -Name Native -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);' -ErrorAction SilentlyContinue
}
try { [void][LabPower.Native]::SetThreadExecutionState([uint32]'0x80000001') } catch { }

Export-ModuleMember -Function @(
    'Import-LabConfig', 'Get-LabVM'
    'Start-LabDeployment', 'Invoke-LabVMBuild', 'Test-LabVMHealth'
    'Save-LabCheckpoint', 'Restore-LabCheckpoint', 'Remove-LabDeployment', 'Test-LabDeployment'
    'Update-LabGuest', 'New-LabPatchedBaseImage'
    'Start-LabRun', 'Stop-LabRun', 'Get-LabTimingReport', 'Save-LabDiagnostic', 'Write-LabFailure'
)
