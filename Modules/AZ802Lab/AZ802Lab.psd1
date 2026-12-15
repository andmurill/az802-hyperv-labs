@{
    RootModule        = 'AZ802Lab.psm1'
    ModuleVersion     = '1.2.0'
    GUID              = '5d3f7a2e-8c41-4b6e-9f0a-2a7c6e1b9d43'
    Author            = 'Andres Murillo Castro'
    Description       = 'Builds, tests, resets and removes Hyper-V practice labs for the AZ-802 (Administering Windows Server) exam from a declarative Lab.psd1.'
    PowerShellVersion = '5.1'
    CompatiblePSEditions = @('Desktop')
    FunctionsToExport = @(
        'Import-LabConfig', 'Get-LabVM'
        'Start-LabDeployment', 'Invoke-LabVMBuild', 'Test-LabVMHealth'
        'Save-LabCheckpoint', 'Restore-LabCheckpoint', 'Remove-LabDeployment', 'Test-LabDeployment'
        'Update-LabGuest', 'New-LabPatchedBaseImage'
        'Start-LabRun', 'Stop-LabRun', 'Get-LabTimingReport', 'Save-LabDiagnostic', 'Write-LabFailure'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{ PSData = @{ Tags = @('Hyper-V', 'Lab', 'ActiveDirectory', 'AZ-802', 'WindowsServer') } }
}
