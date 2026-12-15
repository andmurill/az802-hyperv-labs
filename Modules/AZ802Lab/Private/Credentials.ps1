# Credentials PowerShell Direct accepts for a lab VM (domain admin in its spellings, local admin), cached per VM.

function Get-LabVMCredentialCandidate {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM)
    $pw = $Config.Password
    $d = $VM.Domain
    $list = @()
    if ($d) { $list += New-LabCredential "$($d.NetBios)\Administrator" $pw }
    if ($VM.Kind -in 'ForestRoot', 'ChildRoot', 'Replica', 'Rodc') { $list += New-LabCredential "Administrator@$($d.Name)" $pw }
    if ($VM.LocalAdmin) { $list += New-LabCredential $VM.LocalAdmin $pw } else { $list += New-LabCredential 'Administrator' $pw }
    $list
}

function Get-LabVMCredential {
    # Working credential for a lab VM (cached per VM for the session), or $null.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [switch]$Refresh)
    if (-not $Refresh -and $script:CredentialCache.ContainsKey($VM.Name)) { return $script:CredentialCache[$VM.Name] }
    $cred = Find-LabGuestCredential -VMName $VM.Name -Candidate (Get-LabVMCredentialCandidate -Config $Config -VM $VM)
    if ($cred) { $script:CredentialCache[$VM.Name] = $cred }
    $cred
}
