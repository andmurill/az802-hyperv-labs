# Member role plug-in: domain members, servers and clients (Lab.psd1 Role Member). Registered at the end of this file.
# In-guest code lives in Roles\Member\Guest\*.ps1 (runnable by hand, see each file's header).

function Install-LabMemberRole {
    # Member role plug-in, install step (Lab.psd1 Role Member, server or client): domain join + restart, Windows features.
    # Returns the domain credential PowerShell Direct accepts.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$LocalCredential)
    $cfg = $Config; $vm = $VM; $Name = $VM.Name; $d = $VM.Domain; $local = $LocalCredential
    $cred = Join-LabDomain -Config $cfg -VM $vm -LocalCredential $local
    if ($vm.Features.Count -and $vm.Os -eq 'Server') {
        Write-LabStep "Installing $($vm.Features -join ', ') on $Name" -Step 'Windows features'
        Invoke-LabGuest -VMName $Name -Credential $cred -ArgumentList (, $vm.Features) -ScriptBlock {
            param($F) Install-WindowsFeature -Name $F -IncludeManagementTools -ErrorAction Stop | Out-Null
        }
    }
    $cred
}

function Join-LabDomain {
    # Network (DNS = the domain's writable DCs), wait for the DC, join (configured OU, else default container), restart
    # from inside, return the credential that works after the restart.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$LocalCredential)
    $d = $VM.Domain
    Write-LabStep "Joining $($VM.Name) ($($VM.Ip)) to $($d.Name)" -Step 'Domain join + restart'
    Set-LabGuestNetwork -VMName $VM.Name -Credential $LocalCredential -IPAddress $VM.Ip -Gateway $Config.Network.Gateway -DnsServer $d.WritableDcIps
    Wait-LabDomainReachable -VMName $VM.Name -Credential $LocalCredential -DomainName $d.Name -DcIp $d.CreatorIp
    $ou = if ($d.ComputerOU) { "OU=$($d.ComputerOU),$(ConvertTo-LabDistinguishedName $d.Name)" } else { '' }
    Invoke-LabGuest -VMName $VM.Name -Credential $LocalCredential -ArgumentList $d.Name, $d.NetBios, $Config.Password, $ou -ScriptFile (Get-LabGuestScript -Role Member -Name Join-Domain)
    $cred = Restart-LabGuest -VMName $VM.Name -Credential $LocalCredential -WaitCredential (Get-LabVMCredentialCandidate -Config $Config -VM $VM)
    $script:CredentialCache[$VM.Name] = $cred
    Write-LabInfo "$($VM.Name) joined $($d.Name)"
    $cred
}

function Test-LabMemberHealth {
    # Self-test of a domain member (server or client): joined, secure channel, finds a DC, features, vTPM.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$Credential, [int]$DcDiagMinutes = 15)
    $r = [ordered]@{}
    $n = $VM.Name; $d = $VM.Domain
    $c = Invoke-LabGuest -VMName $n -Credential $Credential -Retry 3 -ArgumentList $d.Name, $VM.Features -ScriptFile (Get-LabGuestScript -Role Member -Name Test-Member)
    $r["$n joined to $($d.Name)"]  = [bool]$c.Joined
    $r["$n secure channel"]        = [bool]$c.Channel
    $r["$n finds a DC"]            = [bool]$c.DcFound
    if ($VM.Features.Count) { $r["$n features installed"] = [bool]$c.Features }
    if ($VM.Tpm) { $r["$n virtual TPM present"] = [bool]$c.Tpm }

    $r
}

Register-LabRole -Name 'Member' -Handles 'Member' -Description 'members' -StartOrder 90 -CheckpointType 'Production' -RebuildInPlace `
    -Install { param($Config, $VM, $LocalCredential) Install-LabMemberRole -Config $Config -VM $VM -LocalCredential $LocalCredential } `
    -Test    { param($Config, $VM, $Credential, $DcDiagMinutes) Test-LabMemberHealth -Config $Config -VM $VM -Credential $Credential } `
    -Collect { param($Config, $VM, $Credential) Invoke-LabGuest -VMName $VM.Name -Credential $Credential -ArgumentList $VM.Domain.Name -ScriptFile (Get-LabGuestScript -Role Member -Name Collect-Member) }
