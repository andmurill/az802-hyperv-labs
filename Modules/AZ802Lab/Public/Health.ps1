# Health checks: one VM (its role plug-in's self-test) and the whole lab.

function Test-LabVMHealth {
    <#
    .SYNOPSIS
        Role-specific health checks of one lab VM (from its role plug-in). Returns an ordered dictionary check => bool.
    #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$Credential, [int]$DcDiagMinutes = 15)
    $role = Get-LabRole -Role $VM.Role
    & $role.Test -Config $Config -VM $VM -Credential $Credential -DcDiagMinutes $DcDiagMinutes
}

function Test-LabDeployment {
    <#
    .SYNOPSIS
        Health of every existing VM of the lab (each role plug-in's self-test) plus the plug-ins' lab-level checks
        (ADDS: name resolution between forests). Prints PASS/FAIL; -Strict throws on any failure. Returns $true when everything passed.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [switch]$Strict, [int]$DcDiagMinutes = 5)
    $cfg = Import-LabConfig -Lab $Lab
    $vms = Get-LabExistingVM -Config $cfg
    if (-not $vms) { throw "No VMs of lab $($cfg.Name) exist." }
    Write-LabStep "Testing lab $($cfg.Name)"
    $all = [ordered]@{}
    foreach ($v in $vms) {
        $cred = Get-LabVMCredential -Config $cfg -VM $v -Refresh
        if (-not $cred) { $all["$($v.Name) answers PowerShell Direct"] = $false; continue }
        $r = Test-LabVMHealth -Config $cfg -VM $v -Credential $cred -DcDiagMinutes $DcDiagMinutes
        foreach ($k in $r.Keys) { $all[$k] = $r[$k] }
    }
    # lab-level checks of each role plug-in that has VMs in this lab (ADDS: name resolution between forests)
    foreach ($role in @(Get-LabRole -All | Where-Object { $_.LabTest })) {
        if (-not @($vms | Where-Object { $_.Role -in $role.Handles })) { continue }
        $lt = & $role.LabTest -Config $cfg
        foreach ($k in $lt.Keys) { $all[$k] = $lt[$k] }
    }
    $failed = @($all.Keys | Where-Object { -not $all[$_] })
    if ($Strict) { Write-LabResult -Results $all -Stage "Lab $($cfg.Name)"; return $true }
    foreach ($k in $all.Keys) {
        Write-Host ('  {0,-52} {1}' -f $k, $(if ($all[$k]) { 'PASS' } else { 'FAIL' })) -ForegroundColor $(if ($all[$k]) { 'Green' } else { 'Red' })
    }
    return (-not $failed)
}
