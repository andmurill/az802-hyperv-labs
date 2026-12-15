# Diagnostics: when a build or the lab test fails, collect what is needed to find the cause (no manual digging in the VM).
# One text file per VM in <run folder>\diag\<VM>.txt: host-side VM state, then Guest\Collect-Common.ps1 (network, DNS client,
# DC locator, time, recent warnings/errors of the relevant event logs), then the role plug-in's own sections (-Collect;
# ADDS: services, NTDS parameters, DNS zones/partitions, replication, dcdiag).

function Save-LabVMDiagnostic {
    # Collects the diagnostics of one VM into <Directory>\diag\<VM>.txt and returns the path (never throws).
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][string]$Directory)
    $diagDir = Join-Path $Directory 'diag'
    New-Item -ItemType Directory -Force -Path $diagDir | Out-Null
    $path = Join-Path $diagDir "$($VM.Name).txt"
    $text = New-Object System.Collections.Generic.List[string]
    $text.Add("Lab $($Config.Name) - diagnostics of $($VM.Name) ($($VM.Kind), $($VM.Domain.Name), $($VM.Ip))")
    try {
        $hv = Get-VM -Name $VM.Name -ErrorAction Stop
        $text.Add("Hyper-V: state $($hv.State), uptime $($hv.Uptime), memory $([math]::Round($hv.MemoryAssigned / 1GB, 1)) GB, checkpoint type $($hv.CheckpointType)")
        $text.Add('Integration services: ' + ((Get-VMIntegrationService -VMName $VM.Name | ForEach-Object { "$($_.Name)=$(if ($_.Enabled) { 'on' } else { 'off' })" }) -join ', '))
        $text.Add('Network adapters: ' + ((Get-VMNetworkAdapter -VMName $VM.Name | ForEach-Object { "$($_.SwitchName) $($_.IPAddresses -join ' ')" }) -join '; '))
    }
    catch { $text.Add("Hyper-V: $($_.Exception.Message)") }
    try {
        $cred = Find-LabGuestCredential -VMName $VM.Name -Candidate (Get-LabVMCredentialCandidate -Config $Config -VM $VM)
        if (-not $cred) { $text.Add('Guest: no PowerShell Direct logon was accepted (VM off, still booting, or credentials changed).') }
        else {
            $text.Add((Invoke-LabGuest -VMName $VM.Name -Credential $cred -ArgumentList $VM.Domain.Name, $VM.Domain.Parent -ScriptFile (Get-LabGuestScript -Name Collect-Common)))
            $role = Get-LabRole -Role $VM.Role
            if ($role.Collect) {
                try { $text.Add([string](& $role.Collect -Config $Config -VM $VM -Credential $cred)) }
                catch { $text.Add("Role $($role.Name) diagnostics failed: $($_.Exception.Message)") }
            }
        }
    }
    catch { $text.Add("Guest: collection failed: $($_.Exception.Message)") }
    try { Set-Content -Path $path -Value $text -Encoding UTF8 } catch { }
    $path
}
