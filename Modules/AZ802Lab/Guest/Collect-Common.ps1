# Runs INSIDE any lab VM over PowerShell Direct (diagnostics every lab VM shares; role plug-ins add their own).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList 'adlab.local', ''
# Arguments: $Domain (DNS name or empty), $Parent (parent domain or empty)

param($Domain, $Parent)
$out = New-Object System.Collections.Generic.List[string]
$section = {
    param($title, $sb)
    $out.Add(''); $out.Add("===== $title")
    try { $out.Add(((& $sb) | Out-String -Width 250).TrimEnd()) } catch { $out.Add("(error: $($_.Exception.Message))") }
}
$os = Get-CimInstance Win32_OperatingSystem
$out.Add("Computer: $env:COMPUTERNAME   Collected: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')   OS build: $($os.BuildNumber)   Up since: $($os.LastBootUpTime)")
& $section 'ipconfig /all' { ipconfig /all }
& $section 'DNS client servers' { Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object ServerAddresses | Format-Table InterfaceAlias, ServerAddresses -AutoSize }
if ($Domain) { & $section "nltest /dsgetdc:$Domain /force" { nltest "/dsgetdc:$Domain" /force 2>&1 } }
if ($Parent) { & $section "nltest /dsgetdc:$Parent /force" { nltest "/dsgetdc:$Parent" /force 2>&1 } }
& $section 'w32tm /query /source' { w32tm /query /source 2>&1 }
& $section 'w32tm /query /status' { w32tm /query /status 2>&1 }
& $section 'w32tm /query /configuration' { w32tm /query /configuration 2>&1 }
$since = (Get-Date).AddHours(-3)
foreach ($log in 'DNS Server', 'Directory Service', 'DFS Replication', 'System') {
    & $section "Event log '$log' (warnings and errors, last 3 h, newest first)" {
        Get-WinEvent -FilterHashtable @{ LogName = $log; Level = 1, 2, 3; StartTime = $since } -MaxEvents 40 -ErrorAction SilentlyContinue |
            Format-Table TimeCreated, Id, ProviderName, @{ n = 'Message'; e = { ($_.Message -replace '\s+', ' ').Substring(0, [math]::Min(300, ($_.Message -replace '\s+', ' ').Length)) } } -Wrap
    }
}
& $section 'Windows Time events (last 3 h)' {
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Time-Service'; StartTime = $since } -MaxEvents 20 -ErrorAction SilentlyContinue |
        Format-Table TimeCreated, Id, @{ n = 'Message'; e = { ($_.Message -replace '\s+', ' ') } } -Wrap
}
$out -join "`r`n"

