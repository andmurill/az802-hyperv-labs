# Guest access over PowerShell Direct (Hyper-V bus: no guest networking or WinRM needed).

function Get-LabGuestScript {
    # Path of a script that runs INSIDE a VM: Guest\<Name>.ps1 (core) or Roles\<Role>\Guest\<Name>.ps1 (role plug-in).
    param([Parameter(Mandatory)][string]$Name, [string]$Role)
    $p = if ($Role) { Join-Path $script:ModuleRoot "Roles\$Role\Guest\$Name.ps1" } else { Join-Path $script:ModuleRoot "Guest\$Name.ps1" }
    if (-not (Test-Path -LiteralPath $p)) { throw "Guest script not found: $p" }
    $p
}

function Invoke-LabGuest {
    # Runs -ScriptBlock, or the guest script -ScriptFile (Get-LabGuestScript), inside the VM over PowerShell Direct.
    # -Retry n: for code that is safe to run again, retry up to n times when the PowerShell Direct session drops
    # (guest still finishing setup, restarting, or busy) instead of failing the whole build.
    param(
        [Parameter(Mandatory)][string]$VMName,
        [Parameter(Mandatory)][pscredential]$Credential,
        [scriptblock]$ScriptBlock,
        [string]$ScriptFile,
        [object[]]$ArgumentList = @(),
        [int]$Retry = 0
    )
    if ($ScriptFile) { $ScriptBlock = [scriptblock]::Create((Get-Content -LiteralPath $ScriptFile -Raw)) }
    if (-not $ScriptBlock) { throw 'Invoke-LabGuest needs -ScriptBlock or -ScriptFile.' }
    for ($attempt = 0; ; $attempt++) {
        try { return Invoke-Command -VMName $VMName -Credential $Credential -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList -ErrorAction Stop }
        catch {
            $msg = $_.Exception.Message
            # 'credential is invalid' is transient on a DC while Netlogon/AD restart (the same logon worked seconds before)
            $transient = $msg -match 'remote session might have ended|cannot handle|PowerShell Direct|not running|pipeline has been stopped|The virtual machine|socket|timed out|credential is invalid|logon failure'
            if ($attempt -ge $Retry -or -not $transient) { throw }
            Write-LabInfo "$VMName session dropped ($msg); retrying in 20 s ($($attempt + 1)/$Retry)" -Color DarkYellow
            Start-Sleep -Seconds 20
            Wait-LabGuest -VMName $VMName -Credential $Credential -TimeoutMinutes 15 | Out-Null
        }
    }
}

function Wait-LabGuestReady {
    <#
    First boot of a new VM: PowerShell Direct can accept a logon while Windows setup (specialize/OOBE of a sysprepped
    image) is still running, and setup may then restart the guest or reset the session. Wait until setup reports
    IMAGE_STATE_COMPLETE, nothing setup-related is in progress, the guest has been up for a minute, and its boot time
    stays the same over a further 30 s. Returns the working credential.
    #>
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential[]]$Credential, [int]$TimeoutMinutes = 30)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ($true) {
        $left = [math]::Max(1, [int]($deadline - (Get-Date)).TotalMinutes)
        $cred = Wait-LabGuest -VMName $VMName -Credential $Credential -TimeoutMinutes $left -Condition {
            $state = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State' -ErrorAction SilentlyContinue).ImageState
            $setup = Get-ItemProperty 'HKLM:\SYSTEM\Setup' -ErrorAction SilentlyContinue
            $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
            if ($state -eq 'IMAGE_STATE_COMPLETE' -and -not $setup.SystemSetupInProgress -and -not $setup.OOBEInProgress -and ((Get-Date) - $boot).TotalSeconds -gt 60) { $boot }
        }
        $boot1 = Get-LabGuestBootTime -VMName $VMName -Credential $cred
        Start-Sleep -Seconds 30
        try { if ((Get-LabGuestBootTime -VMName $VMName -Credential $cred) -eq $boot1) { return $cred } } catch { }
        if ((Get-Date) -gt $deadline) { throw "$VMName did not settle after first boot within $TimeoutMinutes minutes (vmconnect localhost $VMName)." }
        Write-LabInfo "$VMName restarted during setup; waiting again" -Color DarkYellow
    }
}

function Find-LabGuestCredential {
    # First credential PowerShell Direct accepts, or $null. A DC may accept the domain admin only in one spelling.
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential[]]$Candidate)
    foreach ($c in $Candidate) {
        try { if (Invoke-Command -VMName $VMName -Credential $c -ScriptBlock { $true } -ErrorAction Stop) { return $c } } catch { }
    }
    return $null
}

function Wait-LabGuest {
    # Waits until one of the credentials works and the optional -Condition (runs in the guest) returns something truthy.
    # Returns the credential that worked.
    param(
        [Parameter(Mandatory)][string]$VMName,
        [Parameter(Mandatory)][pscredential[]]$Credential,
        [scriptblock]$Condition = { $true },
        [object[]]$ArgumentList = @(),
        [int]$TimeoutMinutes = 25
    )
    Invoke-LabRetry -Activity $VMName -TimeoutMinutes $TimeoutMinutes -IntervalSeconds 5 -ScriptBlock {
        $err = $null
        foreach ($c in $Credential) {
            try {
                if (Invoke-Command -VMName $VMName -Credential $c -ScriptBlock $Condition -ArgumentList $ArgumentList -ErrorAction Stop) { return $c }
                $err = "signed in as $($c.UserName), condition not met yet"
            }
            catch { if (-not $err) { $err = $_.Exception.Message } }
        }
        throw $err
    }
}

function Invoke-LabGate {
    <#
    One named readiness gate. -Test runs in the guest until it returns $true; any other return value (a short reason) or an
    exception is "not ready yet, because ...". Prints the gate, how long it took, and the latest reason every ~90 s.
    Throws after -TimeoutMinutes: "<VM>: gate '<Name>' not reached after N min: <last reason>".
    #>
    param(
        [Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential,
        [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Test,
        [object[]]$ArgumentList = @(), [int]$TimeoutMinutes = 5, [int]$IntervalSeconds = 10
    )
    $watch = [Diagnostics.Stopwatch]::StartNew(); $last = 'not checked yet'; $note = 0
    while ($true) {
        try {
            $r = @(Invoke-Command -VMName $VMName -Credential $Credential -ScriptBlock $Test -ArgumentList $ArgumentList -ErrorAction Stop)
            $v = if ($r.Count) { $r[-1] } else { $null }
            # passed: $true, or an object with Ok = $true and a Note (shown; a note starting with WARNING in yellow)
            $passed = ($v -is [bool] -and $v) -or ($null -ne $v -and $v.PSObject.Properties['Ok'] -and $v.Ok -eq $true)
            if ($passed) {
                $note = if ($null -ne $v -and $v.PSObject.Properties['Note']) { [string]$v.Note } else { '' }
                Write-LabInfo ("ok   {0} ({1:N0} s){2}" -f $Name, $watch.Elapsed.TotalSeconds, $(if ($note -and $note -notmatch '^WARNING') { " - $note" })) -Color Green
                if ($note -match '^WARNING') { Write-LabInfo "     $note" -Color Yellow }
                return
            }
            $last = if ($null -ne $v -and "$v") { "$v" } else { 'condition not met' }
        }
        catch { $last = $_.Exception.Message }
        if ($watch.Elapsed.TotalMinutes -ge $TimeoutMinutes) {
            Write-LabInfo "FAIL $Name" -Color Red
            throw "${VMName}: gate '$Name' not reached after $TimeoutMinutes min: $last"
        }
        if ($watch.Elapsed.TotalSeconds -ge $note + 90) { $note = [int]$watch.Elapsed.TotalSeconds; Write-LabInfo "...  $Name - $last" -Color DarkYellow }
        Start-Sleep -Seconds $IntervalSeconds
    }
}

function Get-LabGuestBootTime {
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential)
    Invoke-LabGuest -VMName $VMName -Credential $Credential -ScriptBlock { (Get-CimInstance Win32_OperatingSystem).LastBootUpTime }
}

function Restart-LabGuest {
    <#
    Restarts from INSIDE the guest (a forced reset from the host can drop a freshly changed Windows into WinRE).
    If the guest has not started restarting after 3 minutes, falls back to Restart-VM from the host.
    Then waits until one of -WaitCredential signs in AND the boot time is newer than before; returns that credential.
    #>
    param(
        [Parameter(Mandatory)][string]$VMName,
        [Parameter(Mandatory)][pscredential]$Credential,
        [pscredential[]]$WaitCredential,
        [int]$TimeoutMinutes = 25
    )
    if (-not $WaitCredential) { $WaitCredential = @($Credential) }
    $before = $null
    try { $before = Get-LabGuestBootTime -VMName $VMName -Credential $Credential } catch { }
    try { Invoke-Command -VMName $VMName -Credential $Credential -ScriptBlock { Restart-Computer -Force } -ErrorAction SilentlyContinue } catch { }
    if (-not $before) {
        Start-Sleep -Seconds 60
        return (Wait-LabGuest -VMName $VMName -Credential $WaitCredential -TimeoutMinutes $TimeoutMinutes)
    }
    $minBoot = $before.AddSeconds(20)
    $deadline = (Get-Date).AddMinutes(3); $started = $false
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 10
        try { if ((Get-LabGuestBootTime -VMName $VMName -Credential $Credential) -gt $minBoot) { $started = $true; break } }
        catch {                                              # not answering = shutting down or booting ...
            if ($_.Exception.Message -notmatch 'credential') { $started = $true; break }
        }                                                    # ... but a rejected logon proves nothing: keep checking
    }
    if (-not $started) {
        Write-LabInfo "$VMName did not restart from inside; restarting it from the host" -Color DarkYellow
        Restart-VM -Name $VMName -Force
    }
    Wait-LabGuest -VMName $VMName -Credential $WaitCredential -TimeoutMinutes $TimeoutMinutes -ArgumentList @($minBoot) -Condition {
        param($m) (Get-CimInstance Win32_OperatingSystem).LastBootUpTime -gt $m
    }
}

function Set-LabGuestNetwork {
    # Static IPv4 on the first connected NIC.
    param(
        [Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential,
        [Parameter(Mandatory)][string]$IPAddress, [int]$PrefixLength = 24, [Parameter(Mandatory)][string]$Gateway,
        [Parameter(Mandatory)][string[]]$DnsServer
    )
    Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList $IPAddress, $PrefixLength, $Gateway, $DnsServer -ScriptBlock {
        param($Ip, $Prefix, $Gw, $Dns)
        $ErrorActionPreference = 'Stop'
        $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
        if (-not $nic) { throw 'No connected network adapter in the guest.' }
        Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
        Remove-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix '0.0.0.0/0' -Confirm:$false -ErrorAction SilentlyContinue
        New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $Ip -PrefixLength $Prefix -DefaultGateway $Gw | Out-Null
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $Dns
    }
}

function Set-LabGuestDnsClient {
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential, [Parameter(Mandatory)][string[]]$DnsServer)
    Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList (, $DnsServer) -ScriptBlock {
        param($Dns)
        $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $Dns
        & ipconfig /registerdns | Out-Null
    }
}

function Wait-LabDomainReachable {
    # Inside the guest: the domain's DC SRV record resolves and LDAP (389) on the DNS server answers.
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential,
          [Parameter(Mandatory)][string]$DomainName, [Parameter(Mandatory)][string]$DcIp, [int]$TimeoutMinutes = 10)
    Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList $DomainName, $DcIp, $TimeoutMinutes -ScriptBlock {
        param($Domain, $Dc, $Min)
        $deadline = (Get-Date).AddMinutes($Min)
        while ($true) {
            Clear-DnsClientCache
            $srv  = Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domain" -Type SRV -ErrorAction SilentlyContinue
            # plain TCP connect with a 2 s limit (Test-NetConnection also pings and resolves, and takes several seconds)
            $tcp = New-Object System.Net.Sockets.TcpClient
            try { $ldap = $tcp.ConnectAsync($Dc, 389).Wait(2000) -and $tcp.Connected } catch { $ldap = $false } finally { $tcp.Dispose() }
            if ($srv -and $ldap) { return }
            if ((Get-Date) -gt $deadline) {
                $why = @(); if (-not $srv) { $why += "_ldap._tcp.dc._msdcs.$Domain does not resolve" }; if (-not $ldap) { $why += "LDAP port 389 on $Dc does not answer" }
                throw "Domain $Domain not reachable after $Min min: $($why -join '; ')."
            }
            Start-Sleep -Seconds 10
        }
    }
}
