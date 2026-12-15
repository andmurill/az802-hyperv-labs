# One lab VM's life cycle in the core: OS disk, Hyper-V VM, first boot, role plug-in, data disks, self-test.

function New-LabVMInstance {
    # Hyper-V VM for a lab VM spec on an existing OS disk (Gen 2, static memory, no automatic checkpoints). The checkpoint type
    # comes from the role plug-in (ADDS: ProductionOnly - Microsoft supports only production checkpoints on AD DS).
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][string]$OsDisk)
    $diskDir = Split-Path $OsDisk -Parent
    New-VM -Name $VM.Name -Generation 2 -MemoryStartupBytes ([int64]$VM.MemoryGB * 1GB) -VHDPath $OsDisk -SwitchName $Config.Network.SwitchName -Path $Config.VMPath | Out-Null
    $checkpointType = (Get-LabRole -Role $VM.Role).CheckpointType
    Set-VM -Name $VM.Name -ProcessorCount $VM.ProcessorCount -StaticMemory -AutomaticCheckpointsEnabled $false -AutomaticStopAction ShutDown -CheckpointType $checkpointType
    Set-VM -Name $VM.Name -Notes "Lab $($Config.Name): $($VM.Kind) $($VM.Domain.Name) $($VM.Ip)"
    Enable-VMIntegrationService -VMName $VM.Name -Name 'Guest Service Interface'
    Enable-VMIntegrationService -VMName $VM.Name -Name 'Time Synchronization'
    if ($VM.Tpm) {
        Set-VMKeyProtector -VMName $VM.Name -NewLocalKeyProtector
        Enable-VMTPM -VMName $VM.Name
    }
    if ($VM.NestedVirtualization) {
        Set-VMProcessor -VMName $VM.Name -ExposeVirtualizationExtensions $true
        Set-VMNetworkAdapter -VMName $VM.Name -MacAddressSpoofing On          # nested guests need it to reach the network
    }
    $i = 0
    foreach ($dd in $VM.DataDisks) {
        $i++
        $path = Join-Path $diskDir ('{0}-data{1}.vhdx' -f $VM.Name, $i)
        if (Test-Path $path) { Remove-Item $path -Force }
        New-VHD -Path $path -SizeBytes ([int64]$dd.SizeGB * 1GB) -Dynamic | Out-Null
        Add-VMHardDiskDrive -VMName $VM.Name -Path $path
    }
    Start-VM -Name $VM.Name
}

function Initialize-LabDataDisk {
    # RAW data disks inside the guest, in the order of the spec: GPT, one partition, letter/file system/label from the spec.
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential, [Parameter(Mandatory)][object[]]$DataDisks)
    Invoke-LabGuest -VMName $VMName -Credential $Credential -ArgumentList (, $DataDisks) -ScriptFile (Get-LabGuestScript -Name Initialize-DataDisk)
}

function Invoke-LabVMBuildCore {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM)
    $cfg = $Config; $vm = $VM; $Name = $VM.Name; $d = $VM.Domain
    if (Get-VM -Name $Name -ErrorAction SilentlyContinue) { throw "VM $Name already exists. Remove the lab first." }
    $iso = if ($vm.Os -eq 'Client') { $cfg.Media.ClientIso } else { $cfg.Media.ServerIso }
    $image = if ($vm.Os -eq 'Client') { $cfg.Media.ClientImage } else { $cfg.Media.ServerImage }
    if (-not $iso) { throw "No $($vm.Os) ISO found in $($cfg.Media.SearchPaths -join ', ')." }

    Write-LabStep "Building $Name ($($vm.Kind), $($vm.Ip))" -Step 'OS disk + VM'
    $osDisk = Join-Path $cfg.VMPath "Virtual Hard Disks\$Name.vhdx"
    New-LabOsDisk -Iso $iso -ImagePattern $image -SizeGB $vm.OsDiskGB -CachePath $cfg.Media.CachePath -Path $osDisk `
        -UnattendXml (New-LabUnattendXml -ComputerName $Name -Password $cfg.Password -LocalAdmin $vm.LocalAdmin -TimeZone $cfg.TimeZone)
    New-LabVMInstance -Config $cfg -VM $vm -OsDisk $osDisk
    $local = New-LabCredential $(if ($vm.LocalAdmin) { $vm.LocalAdmin } else { 'Administrator' }) $cfg.Password
    Write-LabStep "Waiting for $Name to finish first boot (Windows setup complete and stable)" -Step 'First boot'
    $local = Wait-LabGuestReady -VMName $Name -Credential $local
    # setup is complete: the answer file holds the lab password in plain text, it is not needed any more
    Invoke-LabGuest -VMName $Name -Credential $local -Retry 2 -ScriptBlock {
        Remove-Item 'C:\Windows\Panther\unattend.xml', 'C:\Windows\Panther\Unattend\unattend.xml' -Force -ErrorAction SilentlyContinue
    } | Out-Null

    # the role plug-in for Lab.psd1 'Role' does the rest of the install (Roles\<plug-in>\), and returns the credential
    $role = Get-LabRole -Role $vm.Role
    # take the credential from the plug-in's output (its steps may also write other objects to the pipeline)
    $cred = @(& $role.Install -Config $cfg -VM $vm -LocalCredential $local) | Where-Object { $_ -is [pscredential] } | Select-Object -Last 1
    if (-not $cred) { throw "Role plug-in $($role.Name) returned no credential for $Name." }
    $script:CredentialCache[$Name] = $cred
    if ($vm.DataDisks.Count) { Write-LabStep "Data disks on $Name" -Step 'Data disks'; Initialize-LabDataDisk -VMName $Name -Credential $cred -DataDisks $vm.DataDisks }

    Write-LabStep "Self-test $Name" -Step 'Self-test'
    Write-LabResult -Results (Test-LabVMHealth -Config $cfg -VM $vm -Credential $cred) -Stage $Name
    Write-Host "`n$Name ready ($($vm.Kind), $($d.Name), $($vm.Ip))." -ForegroundColor Green
}

function Write-LabVMTable {
    # Existing VMs of the lab as a colored table: name, IP, kind, domain, site, wave.
    param([Parameter(Mandatory)]$Config)
    $T = $script:LabTheme
    $rows = @(Get-LabVM -Config $Config -IncludeOptional | Where-Object { Get-VM -Name $_.Name -ErrorAction SilentlyContinue })
    if (-not $rows) { return }
    Write-Host ''
    Write-Host ('  {0,-14}{1,-17}{2,-12}{3,-20}{4,-9}{5}' -f 'VM', 'IP', 'Kind', 'Domain', 'Site', 'Wave') -ForegroundColor $T.Dim
    foreach ($v in $rows) {
        Write-Host ('  {0,-14}' -f $v.Name) -NoNewline -ForegroundColor $T.Name
        Write-Host ('{0,-17}' -f $v.Ip) -NoNewline -ForegroundColor $T.Address
        Write-Host ('{0,-12}' -f $v.Kind) -NoNewline -ForegroundColor $T.Value
        Write-Host ('{0,-20}' -f $v.Domain.Name) -NoNewline -ForegroundColor $T.Domain
        Write-Host ('{0,-9}' -f $(if ($v.Site) { $v.Site } else { '-' })) -NoNewline -ForegroundColor $T.Time
        Write-Host $v.Wave -ForegroundColor $T.Label
    }
    Write-Host ''
}
