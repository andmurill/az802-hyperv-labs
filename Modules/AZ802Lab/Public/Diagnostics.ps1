function Save-LabDiagnostic {
    <#
    .SYNOPSIS
        Collects diagnostics of lab VMs (all existing ones, or -Name) into a folder (default: Logs\<Lab>\<date>-diag\diag).
        Builds call this automatically on failure; run it by hand whenever something looks wrong.
    .EXAMPLE
        Save-LabDiagnostic -Lab AD -Name EMEA-DC01
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [string[]]$Name, [string]$Directory)
    $cfg = Import-LabConfig -Lab $Lab
    if (-not $Directory) { $Directory = Join-Path $script:RepoRoot ('Logs\{0}\{1:yyyyMMdd-HHmmss}-diag' -f $cfg.Name, (Get-Date)) }
    $vms = @(Get-LabVM -Config $cfg -IncludeOptional | Where-Object { (-not $Name -or $_.Name -in $Name) -and (Get-VM -Name $_.Name -ErrorAction SilentlyContinue) })
    foreach ($v in $vms) {
        Write-LabInfo "collecting diagnostics of $($v.Name)"
        $p = Save-LabVMDiagnostic -Config $cfg -VM $v -Directory $Directory
        Write-LabValue $v.Name $p -Color $script:LabTheme.Address
    }
}
