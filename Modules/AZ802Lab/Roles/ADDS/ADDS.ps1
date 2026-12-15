# ADDS role plug-in: domain controllers (Lab.psd1 Role DC / RODC) - promotion of every DC kind, DNS/time health gates,
# directory content, DNS between domains and forests, self-tests, diagnostics. Registered at the end of this file.
#
# Lessons built in (each one cost a failed build once):
#  - Promote with -NoRebootOnCompletion, then restart the DC from the HOST (clean shutdown + start): after dcpromo the local
#    Administrator logon fails, so an in-guest restart never happens. Members restart from inside (a host reset once sent
#    one into WinRE).
#  - After a promotion PowerShell Direct may accept the domain admin in only one spelling: try NETBIOS\, UPN and bare name.
#  - Fresh DC: wait for ADWS, then for the AD-integrated zone (create it on the first DC of a domain if DNS never loads it,
#    WIN32 9609 = already exists), restart DNS at most 3 times, register records, and require this DC's SITE-specific SRV
#    record (an RODC does not register the generic _ldap._tcp.dc._msdcs record).
#  - New child domain: dcpromo puts 127.0.0.1 FIRST in the NIC DNS list (parent kept second). At first boot DNS must create
#    DomainDnsZones.<child>, which needs the domain naming master in the parent; the loopback cannot resolve the parent, the
#    answer is "name does not exist" (no failover to the 2nd server), and creation fails: DNS event 4512, error 9906, zone
#    never loads. So, before the restart: NIC DNS = parent first, loopback second, plus a conditional forwarder to the parent.
#    Recovery if it still happens: create the built-in partition (dnscmd /CreateBuiltinDirectoryPartitions /Domain) and the
#    zone with scope Domain; last resort scope Legacy (domain partition, no naming master needed).
#  - First DC of a domain/forest: 'Repl Perform Initial Synchronizations' = 0 while it has no partner, or DNS/AD wait for a
#    sync that never comes (event 4013). Removed again in the Finishing phase (Clear-LabInitialSyncOverride): Microsoft
#    does not support leaving it on, and Reset-Lab starts all DCs together so they can sync with each other.
#  - Time (Microsoft): no DC takes time from the Hyper-V host (VMICTimeProvider off in the guest; a DC on the host provider
#    can stop advertising as a time server). The forest root PDC syncs from EXTERNAL NTP (syncfromflags manual, peers from
#    Defaults.TimeServers, reliable = AnnounceFlags 5); on the domain hierarchy it has nobody above it and falls back to its
#    own clock (W32Time event 12). Every other DC: syncfromflags domhier, not reliable (AnnounceFlags 10).
#    The Time Synchronization integration service stays enabled: it corrects the clock after a checkpoint restore.
#  - Restart after promotion = clean shutdown through the Hyper-V shutdown service + start, never a hard reset: registry
#    writes made just before (initial-sync override, NIC DNS) were lost by Restart-VM -Force. They are also flushed.
#  - Readiness is checked as named gates (Invoke-LabGate): each says what it waits for and why it is not there yet.
#  - Secure channel: nltest /sc_verify (Test-ComputerSecureChannel gives false failures over PowerShell Direct).
#  - dcdiag retries clear the DNS client cache first: negative answers are cached for up to 15 minutes, and an RODC's
#    <DSA GUID>._msdcs record registered just after the first lookup kept Connectivity failing for that long.
#  - In-guest code lives in Roles\ADDS\Guest\*.ps1 (runnable by hand, see each file's header).

Register-LabRole -Name 'ADDS' -Handles 'DC', 'RODC' -Description 'domain controllers' -StartOrder 10 -CheckpointType 'ProductionOnly' `
    -Install { param($Config, $VM, $LocalCredential) Install-LabAddsRole -Config $Config -VM $VM -LocalCredential $LocalCredential } `
    -Test    { param($Config, $VM, $Credential, $DcDiagMinutes) Test-LabAddsHealth -Config $Config -VM $VM -Credential $Credential -DcDiagMinutes $DcDiagMinutes } `
    -Collect { param($Config, $VM, $Credential) Invoke-LabGuest -VMName $VM.Name -Credential $Credential -ScriptFile (Get-LabGuestScript -Role ADDS -Name Collect-DC) } `
    -Ready   { $env:ADPS_LoadDefaultDrive = 0; (Get-ADDomain -Server localhost -ErrorAction Stop).DNSRoot } `
    -Finish  {
        param($Config)
        Start-LabTimingStep -Step 'Cross-forest DNS + DC DNS order' -Phase 'Finish'
        Set-LabConditionalForwarder -Config $Config
        Set-LabDcDnsOrder -Config $Config
        Start-LabTimingStep -Step 'Initial-sync override removed' -Phase 'Finish'
        Clear-LabInitialSyncOverride -Config $Config
    } `
    -LabTest { param($Config) Test-LabAddsCrossDomain -Config $Config }
