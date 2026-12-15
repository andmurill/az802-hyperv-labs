function Update-LabGuest {
    <#
    .SYNOPSIS
        Installs all Windows updates in a running guest, restarting as often as needed, until a search finds nothing.
    .DESCRIPTION
        The Windows Update API cannot install from a remote session, so each pass runs as a SYSTEM scheduled task inside the
        guest and writes a JSON result. A guest that does not come back within 12 minutes of a restart (an update hanging the
        shutdown) is power-cycled from the host. -DisableAutomaticUpdates sets the NoAutoUpdate policy at the end.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential,
        [int]$MaxPasses = 8, [int]$PassTimeoutMinutes = 60, [switch]$DisableAutomaticUpdates, [switch]$Strict
    )
    $guestScript = @'
$out = 'C:\Windows\Temp\wu-result.json'
$res = [ordered]@{ Found = 0; Installed = 0; Failed = 0; Reboot = $false; Titles = @(); Error = '' }
try {
    $session = New-Object -ComObject Microsoft.Update.Session
    $found = $session.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
    $col = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $found.Updates) {
        if ($u.InstallationBehavior.CanRequestUserInput) { continue }
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        [void]$col.Add($u); $res.Titles += $u.Title
    }
    $res.Found = $col.Count
    if ($col.Count -gt 0) {
        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $col; [void]$dl.Download()
        $inst = $session.CreateUpdateInstaller(); $inst.Updates = $col
        $ir = $inst.Install()
        for ($i = 0; $i -lt $col.Count; $i++) { if ($ir.GetUpdateResult($i).ResultCode -in 2, 3) { $res.Installed++ } else { $res.Failed++ } }
        $res.Reboot = [bool]$ir.RebootRequired
    }
} catch { $res.Error = $_.Exception.Message }
($res | ConvertTo-Json -Compress) | Set-Content -Path $out -Encoding ASCII
'@
    $restart = {
        $min = Get-Date
        try { $min = (Get-LabGuestBootTime -VMName $VMName -Credential $Credential).AddSeconds(20) } catch { }
        $cond = { param($m) (Get-CimInstance Win32_OperatingSystem).LastBootUpTime -gt $m }
        try { Invoke-LabGuest -VMName $VMName -Credential $Credential -ScriptBlock { shutdown.exe /r /f /t 0 | Out-Null } } catch { }
        try { Wait-LabGuest -VMName $VMName -Credential $Credential -TimeoutMinutes 12 -ArgumentList @($min) -Condition $cond | Out-Null; return }
        catch { Write-Warning "$VMName did not restart within 12 minutes (hung shutdown). Power-cycling it from the host." }
        Stop-VM -Name $VMName -TurnOff -Force; Start-Sleep -Seconds 5; Start-VM -Name $VMName
        Wait-LabGuest -VMName $VMName -Credential $Credential -TimeoutMinutes 40 -ArgumentList @($min) -Condition $cond | Out-Null
    }
    $build = { $k = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; "$($k.CurrentBuildNumber).$($k.UBR)" }
    Wait-LabGuest -VMName $VMName -Credential $Credential -TimeoutMinutes 15 | Out-Null
    Write-LabInfo "$VMName start: build $(Invoke-LabGuest -VMName $VMName -Credential $Credential -ScriptBlock $build)"
    $clean = $false; $stuck = 0; $t = Get-Date
    for ($pass = 1; $pass -le $MaxPasses; $pass++) {
        Invoke-LabGuest -VMName $VMName -Credential $Credential -ArgumentList $guestScript -ScriptBlock {
            param($s)
            Set-Service wuauserv -StartupType Manual -ErrorAction SilentlyContinue
            Start-Service wuauserv -ErrorAction SilentlyContinue
            Remove-Item 'C:\Windows\Temp\wu-result.json' -Force -ErrorAction SilentlyContinue
            Set-Content -Path 'C:\Windows\Temp\wu-run.ps1' -Value $s -Encoding ASCII
            $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\Windows\Temp\wu-run.ps1'
            $p = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            Register-ScheduledTask -TaskName 'LabWU' -Action $a -Principal $p -Force | Out-Null
            Start-ScheduledTask -TaskName 'LabWU'
        }
        Write-LabInfo "pass ${pass}: searching and installing (10-40 minutes)"
        $t0 = Get-Date; $res = $null; $note = Get-Date
        while (((Get-Date) - $t0).TotalMinutes -lt $PassTimeoutMinutes) {
            Start-Sleep -Seconds 20
            try {
                $r = Invoke-LabGuest -VMName $VMName -Credential $Credential -ScriptBlock {
                    if (Test-Path 'C:\Windows\Temp\wu-result.json') { Get-Content 'C:\Windows\Temp\wu-result.json' -Raw }
                    elseif ((Get-ScheduledTask -TaskName 'LabWU' -ErrorAction SilentlyContinue).State -in 'Running', 'Queued') { '' }
                    else { 'DEAD' }
                }
            }
            catch { continue }
            if ($r -eq 'DEAD') { break }
            if ($r) { $res = $r | ConvertFrom-Json; break }
            if (((Get-Date) - $note).TotalMinutes -ge 5) { Write-LabInfo ('still installing ({0} min)' -f [int]((Get-Date) - $t0).TotalMinutes); $note = Get-Date }
        }
        if (-not $res) { Write-Warning "pass ${pass}: no result (the guest restarted or the task died); restarting and trying again."; & $restart; continue }
        Write-LabInfo ("pass ${pass}: found {0}, installed {1}, failed {2}, reboot {3}{4}" -f $res.Found, $res.Installed, $res.Failed, $res.Reboot, $(if ($res.Error) { ", error: $($res.Error)" }))
        foreach ($title in @($res.Titles)) { Write-LabInfo "  $title" }
        if ($res.Found -eq 0 -and -not $res.Error) { $clean = $true; break }
        if ($res.Installed -eq 0) { $stuck++; if ($stuck -ge 2) { Write-Warning 'Nothing could be installed two passes in a row; stopping.'; break } } else { $stuck = 0 }
        & $restart
    }
    Invoke-LabGuest -VMName $VMName -Credential $Credential -ArgumentList ([bool]$DisableAutomaticUpdates) -ScriptBlock {
        param($disable)
        Unregister-ScheduledTask -TaskName 'LabWU' -Confirm:$false -ErrorAction SilentlyContinue
        Remove-Item 'C:\Windows\Temp\wu-run.ps1', 'C:\Windows\Temp\wu-result.json' -Force -ErrorAction SilentlyContinue
        if ($disable) {
            $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
            New-Item -Path $k -Force | Out-Null
            Set-ItemProperty -Path $k -Name NoAutoUpdate -Value 1 -Type DWord
        }
    }
    Write-LabInfo ("$VMName done: build {0}, {1}, {2:N0} min" -f (Invoke-LabGuest -VMName $VMName -Credential $Credential -ScriptBlock $build), $(if ($clean) { 'fully up to date' } else { 'NOT fully up to date' }), ((Get-Date) - $t).TotalMinutes)
    if ($Strict -and -not $clean) { throw "$VMName is not fully up to date." }
}

function New-LabPatchedBaseImage {
    <#
    .SYNOPSIS
        Builds the fully updated, sysprepped base image for a lab's Server ISO once (30-90 minutes). Every later VM built
        from that ISO starts patched. Use -Force to refresh it, -Resume to continue an interrupted run.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [int]$HostOctet = 99, [switch]$Force, [switch]$Resume)
    $ErrorActionPreference = 'Stop'
    Assert-LabHost
    $cfg = Import-LabConfig -Lab $Lab -CreateNetwork
    $iso = $cfg.Media.ServerIso; $image = $cfg.Media.ServerImage
    if (-not $iso) { throw "No Server ISO found in $($cfg.Media.SearchPaths -join ', ')." }
    $size = (Get-LabVM -Config $cfg | Select-Object -First 1).OsDiskGB
    $cache = $cfg.Media.CachePath
    $key = Get-LabImageKey -Iso $iso -ImagePattern $image -SizeGB $size
    $patched = Join-Path $cache "patched-$key.vhdx"
    $vmName = 'LAB-PATCHBASE'; $work = Join-Path $cache 'work'; $vhdx = Join-Path $work "$vmName.vhdx"
    $local = New-LabCredential 'Administrator' $cfg.Password
    Write-LabStep "Patched base for $(Split-Path $iso -Leaf) ($image, $size GB)" -Step 'Preflight'
    if ((Test-Path $patched) -and -not $Force) { Write-Host "Already there: $patched (use -Force to rebuild)." -ForegroundColor Green; return }
    $resuming = $Resume -and [bool](Get-VM -Name $vmName -ErrorAction SilentlyContinue)

    if (-not $resuming) {
        $ip = "$($cfg.Network.Subnet).$HostOctet"
        if (Test-Connection -ComputerName $ip -Count 1 -Quiet -ErrorAction SilentlyContinue) { throw "$ip is in use; pass another -HostOctet." }
        $free = [math]::Round((Get-PSDrive ($cache.Substring(0, 1))).Free / 1GB)
        if ($free -lt 40) { throw "Only $free GB free on $($cache.Substring(0, 2)); the build needs about 40 GB." }
        if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) { Stop-VM -Name $vmName -TurnOff -Force -ErrorAction SilentlyContinue; Remove-VM -Name $vmName -Force }
        if (Test-Path $work) { Remove-Item $work -Recurse -Force }
        Write-LabStep 'Temporary VM from the plain base image' -Step 'Temporary VM + network'
        New-LabOsDisk -Iso $iso -ImagePattern $image -SizeGB $size -CachePath $cache -Path $vhdx -IgnorePatched `
            -UnattendXml (New-LabUnattendXml -ComputerName 'PATCHBASE' -Password $cfg.Password -TimeZone $cfg.TimeZone)
        New-VM -Name $vmName -Generation 2 -MemoryStartupBytes 4GB -VHDPath $vhdx -SwitchName $cfg.Network.SwitchName -Path $work | Out-Null
        Set-VM -Name $vmName -ProcessorCount 4 -StaticMemory -AutomaticCheckpointsEnabled $false -AutomaticStopAction ShutDown
        Enable-VMIntegrationService -VMName $vmName -Name 'Guest Service Interface'
        Start-VM -Name $vmName
        $local = Wait-LabGuestReady -VMName $vmName -Credential $local
        Set-LabGuestNetwork -VMName $vmName -Credential $local -IPAddress $ip -Gateway $cfg.Network.Gateway -DnsServer '1.1.1.1', '8.8.8.8'
        Invoke-LabGuest -VMName $vmName -Credential $local -ScriptBlock {
            foreach ($i in 1..12) { if ((Test-NetConnection 'windowsupdate.microsoft.com' -Port 443 -WarningAction SilentlyContinue).TcpTestSucceeded) { return } ; Start-Sleep -Seconds 5 }
            throw 'The VM cannot reach windowsupdate.microsoft.com:443. Check the NAT and the internet connection of the host.'
        }
    }
    else {
        if ((Get-VM -Name $vmName).State -ne 'Running') { Start-VM -Name $vmName }
        Wait-LabGuest -VMName $vmName -Credential $local -TimeoutMinutes 40 | Out-Null
    }

    Write-LabStep 'Installing all Windows updates (the long part; the VM restarts several times)' -Step 'Windows Update'
    Update-LabGuest -VMName $vmName -Credential $local -Strict -DisableAutomaticUpdates

    Write-LabStep 'Cleanup and sysprep /generalize' -Step 'Cleanup + sysprep'
    Invoke-LabGuest -VMName $vmName -Credential $local -ScriptBlock {
        Remove-Item 'C:\Windows\Panther\unattend.xml', 'C:\Windows\Panther\Unattend', 'C:\Windows\System32\Sysprep\Panther\*' -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item 'C:\Windows\SoftwareDistribution\Download\*' -Recurse -Force -ErrorAction SilentlyContinue
        & Dism.exe /Online /Cleanup-Image /StartComponentCleanup | Out-Null
        # sysprep fails with 0x3fa from a PowerShell Direct session: run it as a SYSTEM task
        $a = New-ScheduledTaskAction -Execute 'C:\Windows\System32\Sysprep\sysprep.exe' -Argument '/generalize /oobe /shutdown /quiet'
        $p = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName 'LabSysprep' -Action $a -Principal $p -Force | Out-Null
        Start-ScheduledTask -TaskName 'LabSysprep'
    }
    $t0 = Get-Date
    while ((Get-VM -Name $vmName).State -ne 'Off') {
        if (((Get-Date) - $t0).TotalMinutes -gt 25) { throw "Sysprep did not shut $vmName down in 25 minutes. See C:\Windows\System32\Sysprep\Panther\setuperr.log in the VM, then run again with -Resume." }
        Start-Sleep -Seconds 10
        if (((Get-Date) - $t0).TotalSeconds -gt 90) {
            $state = $null
            try {
                $state = Invoke-LabGuest -VMName $vmName -Credential $local -ScriptBlock {
                    if (Get-Process sysprep -ErrorAction SilentlyContinue) { 'RUNNING' }
                    else { "FAILED`n" + ((Get-Content 'C:\Windows\System32\Sysprep\Panther\setuperr.log' -Tail 15 -ErrorAction SilentlyContinue) -join "`n") }
                }
            }
            catch { }
            if ("$state" -like 'FAILED*') { throw "Sysprep failed in $vmName (the VM is kept; fix the cause and run again with -Resume). setuperr.log:`n$state" }
        }
    }

    Write-LabStep 'Flattening the disk into the patched base image' -Step 'Flatten into patched base'
    Remove-VM -Name $vmName -Force
    $tmp = Join-Path $cache "patched-$key.building.vhdx"
    if (Test-Path $tmp) { Remove-Item $tmp -Force }
    Convert-VHD -Path $vhdx -DestinationPath $tmp -VHDType Dynamic
    if (Test-Path $patched) { Set-ItemProperty $patched -Name IsReadOnly -Value $false; Remove-Item $patched -Force }
    Move-Item $tmp $patched
    Set-ItemProperty $patched -Name IsReadOnly -Value $true
    "ISO: $(Split-Path $iso -Leaf)`r`nImage: $image`r`nSize: $size GB`r`nPatched and sysprepped: $(Get-Date)" | Set-Content (Join-Path $cache "patched-$key.txt")
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    # the plain base is only kept while some VM disk still uses it as its parent
    $plain = Join-Path $cache "base-$key.vhdx"
    $parents = @(foreach ($disk in @(Get-VM | Get-VMHardDiskDrive)) {
        $p = $disk.Path
        while ($p) { try { $p = (Get-VHD -Path $p).ParentPath; if ($p) { $p } } catch { $p = $null } }   # whole chain (checkpoints included)
    })
    if ((Test-Path $plain) -and ($parents -notcontains $plain)) {
        Get-ChildItem $cache -Filter "base-$key.*" | ForEach-Object { Set-ItemProperty $_.FullName -Name IsReadOnly -Value $false; Remove-Item $_.FullName -Force }
    }
    if ($script:Timing.Auto) { Stop-LabTimingStep }
    Write-Host "`nPatched base ready: $patched ($([math]::Round((Get-Item $patched).Length / 1GB, 1)) GB)" -ForegroundColor Green
}
