# Runs INSIDE a DC over PowerShell Direct (time source of a DC by role).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList $true, 'time.windows.com,0x8'
# Arguments: $Root = $true on a forest root PDC (external NTP from $Peers), $false on every other DC (domain hierarchy); $Peers = w32tm /manualpeerlist value

param($Root, $Peers)
# no DC uses the Hyper-V host as time source
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\TimeProviders\VMICTimeProvider' -Name Enabled -Value 0 -ErrorAction SilentlyContinue
if ($Root) { & w32tm /config "/manualpeerlist:$Peers" /syncfromflags:manual /reliable:yes /update 2>&1 | Out-Null }   # forest root PDC: external NTP
else       { & w32tm /config /syncfromflags:domhier /reliable:no /update 2>&1 | Out-Null }                         # everyone else: domain hierarchy
Restart-Service w32time -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
& w32tm /resync /rediscover /nowait 2>&1 | Out-Null

