# Runs INSIDE a workgroup server or client over PowerShell Direct (domain join with retries (no restart)).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList 'adlab.local', 'ADLAB', 'M!crosoft', ''
# Arguments: $Domain, $NetBios, $Pw (domain admin password), $Ou (DN of the computer OU, or empty)

param($Domain, $NetBios, $Pw, $Ou)
$cred = New-Object pscredential("$NetBios\Administrator", (ConvertTo-SecureString $Pw -AsPlainText -Force))
$deadline = (Get-Date).AddMinutes(5); $last = ''
while ($true) {
    if ($Ou) { try { Add-Computer -DomainName $Domain -Credential $cred -OUPath $Ou -Force -ErrorAction Stop; return } catch { $last = $_.Exception.Message } }
    try { Add-Computer -DomainName $Domain -Credential $cred -Force -ErrorAction Stop; return } catch { $last = $_.Exception.Message }
    if ((Get-Date) -gt $deadline) { throw "Domain join failed: $last" }
    Start-Sleep -Seconds 20
}

