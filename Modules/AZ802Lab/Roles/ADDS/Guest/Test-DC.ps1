# Runs INSIDE a DC over PowerShell Direct (self-test data of a DC).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList 'HQ', ''
# Arguments: $Site (expected AD site or empty), $Parent (parent domain of a child domain, or empty)

param($Site, $Parent)
# every check is isolated: one failing cmdlet must not hide the others. Only plain LDAP (ADSI), SMB and
# repadmin/nltest are used for what an RODC cannot answer through AD Web Services.
$check = { param($sb) try { & $sb } catch { $null } }
$me = & $check { Get-ADDomainController -Server localhost -Identity $env:COMPUTERNAME -ErrorAction Stop }
$failures = & $check {
    @(& repadmin /showrepl localhost /csv 2>$null | ConvertFrom-Csv | Where-Object { [int]$_.'Number of Failures' -gt 0 }).Count
}
@{
    ReadOnly  = [bool]($me -and $me.IsReadOnly)
    GC        = [bool]($me -and $me.IsGlobalCatalog)
    Site      = (-not $Site) -or ($me -and $me.Site -eq $Site)
    Shares    = [bool](Get-SmbShare -Name SYSVOL -ErrorAction SilentlyContinue) -and [bool](Get-SmbShare -Name NETLOGON -ErrorAction SilentlyContinue)
    ReplOk    = ($failures -eq 0)
    Trust     = (-not $Parent) -or [bool](& $check { Get-ADTrust -Server localhost -Filter "Target -eq '$Parent'" -ErrorAction Stop | Where-Object Direction -eq 'BiDirectional' })
    TrustChan = (-not $Parent) -or ((& nltest "/sc_verify:$Parent" 2>&1 | Out-String) -match 'NERR_Success')
    ManagedBy = [string](& $check { ([adsisearcher]"(&(objectCategory=computer)(sAMAccountName=$env:COMPUTERNAME`$))").FindOne().Properties['managedby'] | Select-Object -First 1 })
}

