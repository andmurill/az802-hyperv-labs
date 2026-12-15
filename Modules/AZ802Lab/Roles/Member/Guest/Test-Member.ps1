# Runs INSIDE a member server or client over PowerShell Direct (self-test data of a domain member).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList 'adlab.local', @('RSAT-AD-Tools')
# Arguments: $Domain (DNS name), $Features (Windows features that must be installed)

param($Domain, $Features)
$feat = $true
if (@($Features).Count -and (Get-Command Get-WindowsFeature -ErrorAction SilentlyContinue)) {
    $feat = -not (@(Get-WindowsFeature -Name $Features) | Where-Object { -not $_.Installed })
}
$tpm = $false; try { $tpm = [bool](Get-Tpm).TpmPresent } catch { }
@{
    Joined   = [bool](Get-CimInstance Win32_ComputerSystem).PartOfDomain
    Channel  = (& nltest "/sc_verify:$Domain" 2>&1 | Out-String) -match 'NERR_Success'
    DcFound  = (& nltest "/dsgetdc:$Domain" 2>&1 | Out-String) -match 'DC:'
    Features = $feat
    Tpm      = $tpm
}

