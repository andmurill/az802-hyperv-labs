# Runs INSIDE a DC over PowerShell Direct (dcdiag /q with retries and repairs).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList $false, 15, (Get-Content -Raw .\Set-TimeSource.ps1), ''
# Arguments: $Root (forest root DC), $Min (timeout minutes), $TimeSource (text of Set-TimeSource.ps1), $Peers (NTP peers of a forest root)

param($Root, $Min, $TimeSource, $Peers)
$TimeSource = [scriptblock]::Create("$TimeSource")     # the text of Set-TimeSource.ps1 (script blocks travel as text)
$deadline = (Get-Date).AddMinutes($Min)
Start-Service w32time -ErrorAction SilentlyContinue
$timeFixed = $false
$started = Get-Date; $nextNote = $started.AddSeconds(90)
while ($true) {
    # no cached "does not exist" from an earlier pass (the DNS client keeps negative answers up to 15 min). The RODC's slow
    # Connectivity pass was NOT this: its own records reach its read-only DNS copy only by replication; Initialize-LabDcHealth
    # gate 6 pulls them before dcdiag runs.
    Clear-DnsClientCache
    $out = (& dcdiag /q /skip:DFSREvent /skip:SystemLog /skip:KccEvent 2>&1 | Out-String).Trim()
    if (-not $out -or (Get-Date) -gt $deadline) { return $out }
    $failedTests = @([regex]::Matches($out, 'failed test (\w+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    if ((Get-Date) -ge $nextNote) {
        $first = ($out -split "`r?`n" | Where-Object { $_ -match '\S' -and $_ -notmatch 'failed test' } | Select-Object -First 1)
        Write-Host ("  ...  dcdiag still failing after {0:N0} min: {1}{2}" -f ((Get-Date) - $started).TotalMinutes, ($failedTests -join ', '), $(if ($first) { " - $($first.Trim())" })) -ForegroundColor DarkYellow
        $nextNote = (Get-Date).AddSeconds(120)
    }
    if ($failedTests -match 'SysVolCheck|NetLogons|Advertising|FrsSysVol|Replications') {
        # SYSVOL is replicated by DFSR, which reads its configuration from AD only every hour by default: poll now
        Invoke-CimMethod -Namespace 'root\MicrosoftDfs' -ClassName DfsrConfig -MethodName PollDsNow -ErrorAction SilentlyContinue | Out-Null
    }
    if ($out -match 'Advertising|time server|LocatorCheck') {
        if (-not $timeFixed) {
            # one-time repair: re-apply the time source by role (forest root PDC: external NTP; others: domain
            # hierarchy), restarting w32time ONCE (restarting it on every pass resets the sync advertising waits for)
            & $TimeSource $Root $Peers
            $timeFixed = $true
        }
        # never /resync on every pass: it throws away the samples w32time is collecting. Once synced, re-announce.
        if ((& w32tm /query /status 2>&1 | Out-String) -notmatch 'Leap Indicator: 3') { Restart-Service Netlogon -WarningAction SilentlyContinue -ErrorAction SilentlyContinue }
    }
    & repadmin /kcc 2>&1 | Out-Null                    # rebuild the topology now that every partner exists
    & repadmin /syncall /Ade 2>&1 | Out-Null          # pull all partitions from every partner (also valid on an RODC)
    & nltest /dsregdns 2>&1 | Out-Null
    Start-Sleep -Seconds 30
}

