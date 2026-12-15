function Get-LabExistingVM {
    param([Parameter(Mandatory)]$Config)
    @(Get-LabVM -Config $Config -IncludeOptional | Where-Object { Get-VM -Name $_.Name -ErrorAction SilentlyContinue })
}

function Remove-LabVMInstance {
    # One VM: turn off, delete its checkpoints, the VM and its own disks (never a cached base image).
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM)
    if (-not (Get-VM -Name $VM.Name -ErrorAction SilentlyContinue)) { return }
    $cache = (Resolve-Path -LiteralPath $Config.Media.CachePath -ErrorAction SilentlyContinue).Path
    if ((Get-VM -Name $VM.Name).State -ne 'Off') { Stop-VM -Name $VM.Name -TurnOff -Force }
    Get-VMSnapshot -VMName $VM.Name -ErrorAction SilentlyContinue | Remove-VMSnapshot -IncludeAllChildSnapshots -ErrorAction SilentlyContinue
    $disks = @(Get-VMHardDiskDrive -VMName $VM.Name | ForEach-Object Path)
    Remove-VM -Name $VM.Name -Force
    foreach ($p in $disks) {
        if (-not $p -or -not (Test-Path $p)) { continue }
        if ($cache -and $p.StartsWith($cache, [StringComparison]::OrdinalIgnoreCase)) { continue }   # never a cached base image
        Remove-Item $p -Force -ErrorAction SilentlyContinue
    }
    Remove-Item (Join-Path $Config.VMPath $VM.Name) -Recurse -Force -ErrorAction SilentlyContinue
}

function Save-LabCheckpoint {
    <#
    .SYNOPSIS
        Checkpoints EVERY existing VM of the lab with the same name (replacing an older one of that name).
        Always checkpoint and restore a domain as a whole: one DC or member restored alone means USN rollback or a broken secure channel.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [Parameter(Mandatory)][string]$Name)
    $cfg = Import-LabConfig -Lab $Lab
    $vms = Get-LabExistingVM -Config $cfg
    if (-not $vms) { throw "No VMs of lab $($cfg.Name) exist." }
    Write-LabStep "Checkpoint '$Name' on $(($vms | ForEach-Object Name) -join ', ')"
    foreach ($v in $vms) {
        Get-VMSnapshot -VMName $v.Name -Name $Name -ErrorAction SilentlyContinue | Remove-VMSnapshot
        Checkpoint-VM -Name $v.Name -SnapshotName $Name
        Write-LabInfo "$($v.Name): $Name"
    }
}

function Restore-LabCheckpoint {
    <#
    .SYNOPSIS
        Restores EVERY VM of the lab to one checkpoint, starts them in build order (forest roots first, waiting for AD),
        and resyncs the clocks.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [string]$Name = 'baseline')
    $ErrorActionPreference = 'Stop'
    Assert-LabHost
    $cfg = Import-LabConfig -Lab $Lab
    $vms = Get-LabExistingVM -Config $cfg
    if (-not $vms) { throw "No VMs of lab $($cfg.Name) exist." }
    $missing = @($vms | Where-Object { -not (Get-VMSnapshot -VMName $_.Name -Name $Name -ErrorAction SilentlyContinue) })
    if ($missing) { throw "Checkpoint '$Name' is missing on $(($missing | ForEach-Object Name) -join ', '). Nothing was changed." }

    Write-LabStep "Restoring '$Name' on $(($vms | ForEach-Object Name) -join ', ')" -Step "Restore checkpoint '$Name'"
    foreach ($v in $vms) {
        if ((Get-VM -Name $v.Name).State -ne 'Off') { Stop-VM -Name $v.Name -TurnOff -Force }
        Restore-VMSnapshot -VMName $v.Name -Name $Name -Confirm:$false
    }
    # VMs start in groups by their role plug-in's StartOrder, every VM of a group TOGETHER (ADDS 10: all DCs at once, then
    # Member 90). Without the initial-sync override (removed after the build, as Microsoft requires) a DC that holds
    # operations master roles only advertises after one successful sync with a partner, so a DC started alone, while its
    # partners are still off, would not come up.
    $creds = @{}
    $groups = @($vms | Group-Object { (Get-LabRole -Role $_.Role).StartOrder } | Sort-Object { [int]$_.Name } | ForEach-Object {
        $grp = @($_.Group)
        @{ Name = ((@($grp | ForEach-Object { (Get-LabRole -Role $_.Role).Description }) | Select-Object -Unique) -join ' + '); VMs = $grp }
    })
    foreach ($g in $groups) {
        $wave = $g.VMs
        Write-LabStep "Starting $($g.Name): $(($wave | ForEach-Object Name) -join ', ')" -Step "Start $($g.Name)"
        foreach ($v in $wave) { Enable-VMIntegrationService -VMName $v.Name -Name 'Time Synchronization' -ErrorAction SilentlyContinue; Start-VM -Name $v.Name }
        foreach ($v in $wave) {
            # the role plug-in says when its service is up (ADDS: AD answers on localhost); no -Ready = up once logon works
            $condition = (Get-LabRole -Role $v.Role).Ready
            if (-not $condition) { $condition = { $true } }
            try {
                $creds[$v.Name] = Wait-LabGuest -VMName $v.Name -Credential (Get-LabVMCredentialCandidate -Config $cfg -VM $v) -Condition $condition -TimeoutMinutes 10
                Write-LabInfo "$($v.Name) up"
            }
            catch { Write-Warning "$($v.Name) is not answering yet ($($_.Exception.Message)). Check it with: vmconnect localhost $($v.Name)" }
        }
    }
    Write-LabStep 'Resyncing clocks (Kerberos allows 5 minutes of skew)' -Step 'Clock resync'
    foreach ($v in $vms) {
        if (-not $creds[$v.Name]) { continue }
        try { Invoke-LabGuest -VMName $v.Name -Credential $creds[$v.Name] -ScriptBlock { & w32tm /resync /force 2>&1 | Out-Null } } catch { }
    }
    if ($script:Timing.Auto) { Stop-LabTimingStep }
    Write-Host "`nLab $($cfg.Name) restored to '$Name'. Check it with: .\Test-Lab.ps1 -Lab $($cfg.Name)" -ForegroundColor Green
}

function Remove-LabDeployment {
    <#
    .SYNOPSIS
        Deletes every VM of the lab (with checkpoints and its own disks) and the lab's VM folder.
        Keeps the switch/NAT, the ISOs, the cached base images and every other lab.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)][string]$Lab)
    $ErrorActionPreference = 'Stop'
    Assert-LabHost
    $cfg = Import-LabConfig -Lab $Lab
    $vms = Get-LabExistingVM -Config $cfg
    $what = if ($vms) { ($vms | ForEach-Object Name) -join ', ' } else { '(no VMs)' }
    if (-not $PSCmdlet.ShouldProcess("$what and $($cfg.VMPath)", "Delete lab $($cfg.Name)")) { return }
    foreach ($v in $vms) {
        Write-LabStep "Removing $($v.Name)" -Step "Remove $($v.Name)"
        Remove-LabVMInstance -Config $cfg -VM $v
    }
    if (Test-Path $cfg.VMPath) {
        Write-LabStep "Deleting $($cfg.VMPath)" -Step 'Delete VM folder'
        Get-ChildItem $cfg.VMPath -Recurse -Filter *.vhdx -ErrorAction SilentlyContinue | ForEach-Object { Dismount-VHD -Path $_.FullName -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 3                                    # let Hyper-V release its file handles
        try { Invoke-LabRetry -Activity "deleting $($cfg.VMPath)" -TimeoutMinutes 1 -IntervalSeconds 5 -ScriptBlock { Remove-Item $cfg.VMPath -Recurse -Force -ErrorAction Stop; $true } | Out-Null }
        catch { Write-Warning "Could not delete $($cfg.VMPath) (file in use). Reboot and delete it manually." }
    }
    if ($script:Timing.Auto) { Stop-LabTimingStep }
    Write-Host "`nLab $($cfg.Name) removed." -ForegroundColor Green
}
