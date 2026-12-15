# Lab AD: Active Directory Domain Services (AZ-802)

This lab covers everything in the AZ-802 AD DS objectives that can run on one Hyper-V host: two forests, a child domain, two sites, an RODC and a member server. Everything is declared in [`Lab.psd1`](Lab.psd1).

**Study it step by step:** the [lab guide](Guide/README.md) has one chapter per AZ-802 AD objective. Each chapter covers the concepts and technical background, the tasks in the GUI and in PowerShell, verification, troubleshooting and exam notes. The exercise list further down is the short version.

## Quick start (from the repo root, elevated PowerShell)

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
Get-ChildItem -Recurse -Include *.ps1, *.psm1, *.psd1 | Unblock-File

.\Deploy-Lab.ps1 -Lab AD                       # removes an existing AD deployment, builds everything, tests it, checkpoints 'baseline'
.\Test-Lab.ps1 -Lab AD                         # health check at any time
.\Checkpoint-Lab.ps1 -Lab AD -Name before-fsmo
.\Reset-Lab.ps1 -Lab AD                        # or -Checkpoint before-fsmo
.\Remove-Lab.ps1 -Lab AD
```

Add `-IncludeOptional` to also build the Windows 11 client (needs a `*WIN*11*.iso`), or `-MaxParallel 2` to build fewer VMs at a time.

Every run is timed per phase, VM and step (`Logs\AD\<run>\timing.md`). Add `-PublishTiming` to keep the report in [`Timings`](Timings/) for GitHub.

## What gets built

| VM | IP | Role | Domain / site | Wave |
| --- | --- | --- | --- | --- |
| ADLAB-DC01 | `<subnet>.110` | Forest root DC, DNS, GC, all FSMO roles | `adlab.local` (ADLAB), HQ | 1 |
| PARTNER-DC01 | `<subnet>.115` | Root DC of a second forest, DNS (no trust yet) | `adpartner.local` (ADPARTNER) | 1 |
| ADLAB-DC02 | `<subnet>.111` | Second writable DC, DNS, GC | `adlab.local`, HQ | 2 |
| EMEA-DC01 | `<subnet>.112` | First DC of the child domain, DNS | `emea.adlab.local` (EMEA), HQ | 2 |
| ADLAB-SRV01 | `<subnet>.120` | Member server: RSAT, vTPM, nested virtualization (for VBS) | `adlab.local`, OU LabComputers | 2 |
| ADLAB-RODC01 | `<subnet>.130` | Read-only DC, DNS, delegated admin `ADLAB\BranchAdmins` | `adlab.local`, Branch || 3 |
| ADLAB-CL01 | `<subnet>.121` | Windows 11 client (optional) | `adlab.local` | 2 |

Each wave builds in parallel. Wave 2 starts once the forest roots have passed their self-tests.

- **Sites:** `HQ` = `<subnet>.0/25` (renamed from Default-First-Site-Name), `Branch` = `<subnet>.128/26`, site link `HQ-Branch` (cost 100, every 15 minutes).
- **DNS:** each forest has a forest-wide conditional forwarder to the other, `emea` is delegated from `adlab.local`, and the two writable DCs of `adlab.local` use each other as their first DNS server.
- **Objects:**
  - `adlab.local`: OUs `LabUsers`, `LabComputers`, `Branch`; users `tuser`, `tuser2`, `tadmin`, `branchuser1`, `branchuser2`; groups `LabAdmins`, `BranchUsers`, `BranchAdmins`.
  - `emea.adlab.local`: users `emeauser1/2`, group `EMEA-Sales`.
  - `adpartner.local`: users `puser1/2`, group `Partner-Consultants`.
- **Credentials (lab only):** `M!crosoft` for `ADLAB\Administrator`, `EMEA\Administrator`, `ADPARTNER\Administrator`, DSRM and every test user.
- **IP block:** `.110`-`.139`. **VM names:** `<domain>-<role><nn>`, so the name tells you the domain (ADLAB, EMEA, PARTNER) and the role (DC, RODC, SRV, CL).
- **RAM:** 4+3+3+3+4+3 = 20 GB (24 GB with the client).

## Checkpoint discipline (5 DCs)

- Always checkpoint and restore **all** lab VMs together with `Checkpoint-Lab.ps1` and `Reset-Lab.ps1`. Restoring one DC alone gives USN rollback or lingering objects. Restoring one member alone breaks its secure channel.
- Some exercises can't be undone (Recycle Bin, the LAPS schema update, an FSMO seizure). Take a checkpoint first, or use `Reset-Lab.ps1` afterwards.

---

# Exercises mapped to the AZ-802 skills measured

The skill names come from Microsoft's AZ-802 study guide. The commands are from memory of Server 2022, so check the parameters with `Get-Help <cmdlet> -Examples` if one fails. Topics marked *(not in this lab)* need Azure and belong in a separate lab of this repo.

## 1. Deploy and manage AD DS domain controllers

**Deploy and manage domain controllers locally**
- [ ] Look at the lab: `Get-ADDomainController -Filter * -Server ADLAB-DC01 | ft Name,Site,IsReadOnly,IsGlobalCatalog,OperatingSystem` and `nltest /dclist:adlab.local`.
- [ ] Demote ADLAB-DC02 (`Uninstall-ADDSDomainController -LocalAdministratorPassword (Read-Host -AsSecureString)`), then promote it again from **Install From Media**. On ADLAB-DC01 run `ntdsutil "activate instance ntds" ifm "create sysvol full C:\IFM" q q`, copy the folder to ADLAB-DC02, then `Install-ADDSDomainController -DomainName adlab.local -InstallationMediaPath C:\IFM -InstallDns -SiteName HQ -Credential (Get-Credential ADLAB\Administrator)`.
- [ ] Turn a GC on and off: `Set-ADObject (Get-ADDomainController ADLAB-DC02).NTDSSettingsObjectDN -Replace @{options=0}` (1 = GC), or use AD Sites and Services.

*Deploy and manage domain controllers in Azure (not in this lab).*

**Deploy RODCs / manage account security on an RODC**
- [ ] Password Replication Policy: `Get-ADDomainControllerPasswordReplicationPolicy -Identity ADLAB-RODC01 -Allowed` / `-Denied`. Allow the branch users with `Add-ADDomainControllerPasswordReplicationPolicy -Identity ADLAB-RODC01 -AllowedList BranchUsers`.
- [ ] Pre-populate a password: `repadmin /rodcpwdrepl ADLAB-RODC01 ADLAB-DC01 branchuser1`, then check `Get-ADDomainControllerPasswordReplicationPolicyUsage -Identity ADLAB-RODC01 -RevealedAccounts`.
- [ ] Show that Domain Admins never cache, because of the **Denied RODC Password Replication Group**.
- [ ] Delegated admin: sign in to ADLAB-RODC01 as a member of `BranchAdmins` (add `branchuser1`). It is a local admin on the RODC and has no rights in the domain.
- [ ] Staged RODC: demote ADLAB-RODC01, pre-create the account with `Add-ADDSReadOnlyDomainControllerAccount -DomainControllerAccountName ADLAB-RODC01 -DomainName adlab.local -SiteName Branch -DelegatedAdministratorAccountName ADLAB\BranchAdmins`, then attach the server with `Install-ADDSDomainController -ReadOnlyReplica -UseExistingAccount ...`.
- [ ] "Stolen RODC": delete the RODC computer account in ADUC and choose the reset-passwords option, then read what it does to the cached accounts.

**Manage and troubleshoot FSMO roles**
- [ ] `netdom query fsmo` in the root and in EMEA. The child domain has its own PDC, RID and Infrastructure masters, while Schema and Domain Naming are forest-wide.
- [ ] Transfer: `Move-ADDirectoryServerOperationMasterRole -Identity ADLAB-DC02 -OperationMasterRole PDCEmulator,RIDMaster,InfrastructureMaster`.
- [ ] Seize (checkpoint first): turn ADLAB-DC01 off and run the same command with `-Force` and all 5 roles. Then do metadata cleanup for ADLAB-DC01 (`ntdsutil` metadata cleanup, or delete the DC object in AD Sites and Services). A seized-from DC must never come back online, so reset the lab afterwards.
- [ ] Find the PDC emulator time hierarchy: `w32tm /query /source` on every DC, and `w32tm /monitor`.

## 2. Multi-site, multi-domain and multi-forest

**Configure domain and forest trust relationships**
- [ ] Parent-child trust (already there): `Get-ADTrust -Filter *` on ADLAB-DC01 and EMEA-DC01, and `nltest /domain_trusts /all_trusts`.
- [ ] Forest trust adlab.local and adpartner.local (DNS is ready). Use the GUI (Active Directory Domains and Trusts > adlab.local > Trusts > New Trust), or run this on ADLAB-DC01:
  ```powershell
  $ctx = New-Object System.DirectoryServices.ActiveDirectory.DirectoryContext('Forest','adpartner.local','ADPARTNER\Administrator','M!crosoft')
  $remote = [System.DirectoryServices.ActiveDirectory.Forest]::GetForest($ctx)
  [System.DirectoryServices.ActiveDirectory.Forest]::GetCurrentForest().CreateTrustRelationship($remote,'Bidirectional')
  netdom trust adlab.local /domain:adpartner.local /verify
  ```
- [ ] Selective authentication: `netdom trust adlab.local /domain:adpartner.local /SelectiveAUTH:yes`. Give `ADPARTNER\puser1` the "Allowed to authenticate" right on ADLAB-SRV01 and test access with and without it.
- [ ] Compare forest, external, shortcut and realm trusts, and SID filtering (`netdom trust ... /quarantine`). Build an **external** trust instead of the forest trust and look at the differences (NTLM only, no UPN suffix routing).
- [ ] UPN suffixes and name suffix routing: `Get-ADForest | Set-ADForest -UPNSuffixes @{Add='contoso.test'}`, then look at the trust's Name Suffix Routing tab.

**Configure and manage AD DS sites**
- [ ] `nltest /dsgetsite` on ADLAB-RODC01 and ADLAB-SRV01. Move ADLAB-SRV01's subnet to Branch (`New-ADReplicationSubnet <subnet>.120/32 -Site Branch`), then run `nltest /dsgetdc:adlab.local /force` to see the DC locator follow it.
- [ ] Site link cost, schedule and interval: `Set-ADReplicationSiteLink HQ-Branch -Cost 50 -ReplicationFrequencyInMinutes 60`. Also try site link bridges and "Bridge all site links".
- [ ] Bridgeheads and ISTG: `Get-ADReplicationSite Branch -Properties InterSiteTopologyGenerator`, and set a preferred bridgehead in AD Sites and Services.

**Configure and manage AD DS replication**
- [ ] `repadmin /replsummary`, `repadmin /showrepl *`, `Get-ADReplicationPartnerMetadata -Target ADLAB-DC02`, `Get-ADReplicationUpToDatenessVectorTable ADLAB-DC02`.
- [ ] Intra-site vs inter-site: create a user on ADLAB-DC01 and time when it appears on ADLAB-DC02 (seconds) and on ADLAB-RODC01 (site link interval). Force it with `repadmin /syncall ADLAB-RODC01 /Ade`.
- [ ] Object metadata: `repadmin /showobjmeta ADLAB-DC02 "CN=tuser,OU=LabUsers,DC=adlab,DC=local"`.
- [ ] Application partitions: `Get-ADObject -SearchBase "CN=Partitions,CN=Configuration,DC=adlab,DC=local" -Filter * -Properties nCName` (DomainDnsZones / ForestDnsZones).

## 3. AD DS security principals

**Users and groups / multi-domain and multi-forest**
- [ ] AGDLP across domains: put `EMEA\EMEA-Sales` (global) into a domain local group in adlab.local, nest that in a universal group, and grant a share on ADLAB-SRV01. After the forest trust, add `ADPARTNER\Partner-Consultants` too.
- [ ] Group scope changes (global to universal to domain local) and their limits. Run `Get-ADGroupMember -Recursive` and a GC search: `Get-ADUser -Filter * -Server ADLAB-DC01:3268`.
- [ ] Bulk create users from a CSV with `Import-Csv | New-ADUser`. Practice `Search-ADAccount -AccountInactive`, `-LockedOut` and `Unlock-ADAccount`.

**Select and manage service accounts**
- [ ] gMSA: `Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10))` (lab shortcut), then `New-ADServiceAccount gmsa-app -DNSHostName gmsa-app.adlab.local -PrincipalsAllowedToRetrieveManagedPassword 'ADLAB-SRV01$'`. On ADLAB-SRV01 run `Install-ADServiceAccount gmsa-app` and `Test-ADServiceAccount gmsa-app`, then run a scheduled task or service as `ADLAB\gmsa-app$`.
- [ ] Compare standalone MSA, gMSA, virtual accounts and normal user service accounts with SPNs (`setspn -S HTTP/app.adlab.local ADLAB\tuser2`). Delegated MSA (dMSA) needs Server 2025 DCs, so it is not in this 2022 lab.

## 4. Group Policy

**Implement Group Policy**
- [ ] Central store: copy `C:\Windows\PolicyDefinitions` to `\\adlab.local\SYSVOL\adlab.local\Policies\PolicyDefinitions`.
- [ ] Link order, Enforced, Block Inheritance, security filtering (keep Authenticated Users read), WMI filters, loopback (merge/replace), and `gpresult /h C:\gp.html`. Use ADLAB-SRV01 or the client to test.
- [ ] `Backup-GPO -All -Path C:\GPOBackup`, `Restore-GPO`, `Import-GPO` (copy a GPO into adpartner.local after the trust), and `Get-GPOReport -All -ReportType Html`.

**Implement Group Policy preferences**
- [ ] Use a drive map, a local group member (add `LabAdmins` to local Administrators on LabComputers) and a registry item with item-level targeting by OU or security group. Scripted registry preference: `Set-GPPrefRegistryValue -Name Lab-Prefs -Context Computer -Action Update -Key 'HKLM\Software\Lab' -ValueName Pref -Type String -Value 1`.
- [ ] Compare preferences (tattoo the registry, can be changed by the user) with policies (removed when out of scope).

## 5. Secure Windows Server and AD DS

**Configure and manage Credential Guard** (ADLAB-SRV01 has a vTPM and nested virtualization; whether VBS runs depends on your CPU and host, so check it)
- [ ] GPO: Computer Configuration > Administrative Templates > System > Device Guard > Turn On Virtualization Based Security, with Credential Guard set to *Enabled without lock*. Then reboot.
- [ ] Verify: `(Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard).SecurityServicesRunning` contains `1`, or use msinfo32.

**OS security with Group Policy**
- [ ] Use audit policy (advanced), user rights assignment, SMB signing, "Network security: LAN Manager authentication level", Restricted Groups vs GPP local groups, and Microsoft security baselines (Security Compliance Toolkit, `LGPO.exe`, and `Import-GPO` of baseline backups).

**Implement Windows LAPS**
- [ ] `Update-LapsADSchema`, then `Set-LapsADComputerSelfPermission -Identity LabComputers`.
- [ ] GPO on LabComputers: Administrative Templates > System > LAPS > *Configure password backup directory = Active Directory* (plus password settings). On ADLAB-SRV01: `gpupdate /force; Invoke-LapsPolicyProcessing`.
- [ ] `Get-LapsADPassword ADLAB-SRV01 -AsPlainText`, `Reset-LapsPassword` (on SRV01), and `Set-LapsADReadPasswordPermission -Identity LabComputers -AllowedPrincipals ADLAB\LabAdmins`. Also back up the DSRM password with Windows LAPS on the DCs.

**Configure password policies**
- [ ] Default domain policy: `Get-ADDefaultDomainPasswordPolicy` and `Set-ADDefaultDomainPasswordPolicy -MinPasswordLength 12 -LockoutThreshold 5`.
- [ ] Fine-grained: `New-ADFineGrainedPasswordPolicy PSO-Admins -Precedence 10 -MinPasswordLength 15 -ComplexityEnabled $true -LockoutThreshold 3 -MaxPasswordAge 30.00:00:00`, then `Add-ADFineGrainedPasswordPolicySubject PSO-Admins -Subjects LabAdmins` and `Get-ADUserResultantPasswordPolicy tadmin`. Remember that a PSO applies to users and global groups, not OUs.

*Implement Microsoft Entra Password Protection for AD DS (not in this lab: needs an Entra ID tenant, the proxy service and the DC agent).*

**Manage Protected Users**
- [ ] `Add-ADGroupMember 'Protected Users' tadmin`. Then from ADLAB-SRV01, `net use \\<ADLAB-DC01 IP>\c$ /user:ADLAB\tadmin` (NTLM by IP) fails while `\\ADLAB-DC01\c$` (Kerberos) works. Also check `klist` (AES, 4-hour TGT) and that delegation is blocked.

**Harden domain controllers / restrict access to DCs**
- [ ] A GPO on the Domain Controllers OU: disable the Print Spooler, LDAP server signing *Require signing*, LDAP channel binding, and restrict "Allow log on locally / through RDS".
- [ ] Tiering ideas: authentication policies and silos (`New-ADAuthenticationPolicy`, `New-ADAuthenticationPolicySilo`, `Grant-ADAuthenticationPolicySiloAccess`) so `tadmin` can only sign in to DCs. Also Deny log on GPOs for Domain Admins on member servers.

**Security options for user accounts / built-in admin groups**
- [ ] `Set-ADAccountControl tadmin -AccountNotDelegated $true`, smart card required, logon hours, account expiry, and Kerberos AES only (`Set-ADUser tadmin -KerberosEncryptionType AES128,AES256`).
- [ ] AdminSDHolder and `adminCount=1`: add `tuser` to Account Operators, see the ACL reset (SDProp, 60 min), remove the user, and note that `adminCount` stays.
- [ ] Keep Enterprise Admins and Schema Admins empty except for temporary use, and keep Account Operators, Server Operators, Print Operators and Backup Operators empty.

**Manage AD delegation**
- [ ] Use the Delegate Control wizard on OU `Branch` so `BranchAdmins` can reset passwords and unlock accounts. Check it with `dsacls "OU=Branch,DC=adlab,DC=local"`, then test as `branchuser1` from ADLAB-SRV01 (RSAT).

**Authentication protocols and methods**
- [ ] NTLM audit then restrict: "Network security: Restrict NTLM: Audit ..." (events in Microsoft-Windows-NTLM/Operational), then Deny.
- [ ] Kerberos armoring (FAST): enable the KDC and client policies, and look at `klist`.
- [ ] RC4 off: `msDS-SupportedEncryptionTypes`, and events 4768/4769 (ticket encryption type).

## 6. Troubleshoot Active Directory

**Restore objects from the AD Recycle Bin** (take a checkpoint first; you can't turn the Recycle Bin off again)
- [ ] `Enable-ADOptionalFeature 'Recycle Bin Feature' -Scope ForestOrConfigurationSet -Target adlab.local`
- [ ] Delete and restore a user:
  ```powershell
  Remove-ADUser tuser2 -Confirm:$false
  Get-ADObject -Filter 'isDeleted -eq $true -and Name -like "tuser2*"' -IncludeDeletedObjects | Restore-ADObject
  ```
- [ ] Delete a whole OU (clear "protect from accidental deletion" first) and restore it parent-first. Then look at the Recycle Bin in ADAC.

**Recover the AD database by using DSRM**
- [ ] On the host, give ADLAB-DC02 a backup disk, then initialize it inside the VM as `B:`:
  ```powershell
  $bkp = 'C:\LAB\AZ802\VMs\AD\Virtual Hard Disks\ADLAB-DC02-bkp.vhdx'
  New-VHD -Path $bkp -SizeBytes 40GB -Dynamic
  Add-VMHardDiskDrive -VMName ADLAB-DC02 -Path $bkp
  ```
- [ ] `Install-WindowsFeature Windows-Server-Backup`, then `wbadmin start systemstatebackup -backupTarget:B: -quiet`.
- [ ] Delete OU `Branch`, wait for replication, then boot ADLAB-DC02 into DSRM: `bcdedit /set safeboot dsrepair`, restart, and sign in as `.\Administrator` / `M!crosoft`.
- [ ] Non-authoritative restore: `wbadmin get versions`, then `wbadmin start systemstaterecovery -version:<ver> -quiet`.
- [ ] Authoritative restore of the OU before rebooting: `ntdsutil "activate instance ntds" "authoritative restore" "restore subtree OU=Branch,DC=adlab,DC=local" q q`. Then `bcdedit /deletevalue safeboot`, restart, and watch the OU come back on ADLAB-DC01 (also the `.ldf` file for back-links).
- [ ] Reset the DSRM password: `ntdsutil "set dsrm password" "reset password on server null" q q`. Read about the `DsrmAdminLogonBehavior` registry value.

**Recover SYSVOL** (DFSR)
- [ ] Non-authoritative (D2) on ADLAB-DC02: set `msDFSR-Enabled=FALSE` on `CN=SYSVOL Subscription,CN=Domain System Volume,CN=DFSR-LocalSettings,CN=ADLAB-DC02,OU=Domain Controllers,DC=adlab,DC=local`, replicate, run `dfsrdiag pollad` (install `RSAT-DFS-Mgmt-Con`) and wait for event 4114. Then set it back to TRUE and wait for event 4614/4604.
- [ ] Authoritative (D4) from ADLAB-DC01: on ADLAB-DC01 set `msDFSR-Enabled=FALSE` and `msDFSR-options=1`, and set `msDFSR-Enabled=FALSE` on every other DC. Replicate, then enable ADLAB-DC01 first (event 4602), then the others. Break it first, for example by deleting a GPO's folder in SYSVOL on ADLAB-DC02.

**Troubleshoot AD replication**
- [ ] Break it: `repadmin /options ADLAB-DC02 +DISABLE_INBOUND_REPL`, make changes on ADLAB-DC01, and read `repadmin /showrepl` and `/replsummary`. Fix it with `-DISABLE_INBOUND_REPL`.
- [ ] Block RPC/LDAP between DC01 and DC02 with Windows Firewall rules. Read the errors (1722 RPC unavailable, 8524 DNS lookup failure) and fix them.
- [ ] Read about USN rollback and lingering objects (`repadmin /removelingeringobjects`). Use only the lab reset for the real thing.

**Troubleshoot on-premises AD**
- [ ] DC locator: `nltest /dsgetdc:adlab.local /force /kdc`. Delete ADLAB-DC02's SRV records in DNS, then repair them with `nltest /dsregdns` or by restarting Netlogon. Use `dcdiag /test:dns /v`.
- [ ] Directory Service, DFS Replication and DNS Server event logs; `dcdiag /v /c` on every DC.

**Troubleshoot Kerberos and authentication**
- [ ] Time skew: on the host, `Disable-VMIntegrationService -VMName ADLAB-SRV01 -Name 'Time Synchronization'`. In ADLAB-SRV01, move the clock 10 minutes. Try access and read the events (KRB_AP_ERR_SKEW, 4771). Fix with `w32tm /resync`.
- [ ] Duplicate SPN: `setspn -S HTTP/web.adlab.local ADLAB\tuser`, then `setspn -A` the same SPN on `tuser2` and use `setspn -X`.
- [ ] `klist`, `klist purge`, `klist get krbtgt`. Turn on Kerberos logging with `HKLM\SYSTEM\CurrentControlSet\Control\Lsa\Kerberos\Parameters\LogLevel = 1`.

**Troubleshoot secure channel and computer account trust**
- [ ] Break it: on ADLAB-DC01 run `Get-ADComputer ADLAB-SRV01 | Set-ADAccountPassword -Reset -NewPassword (ConvertTo-SecureString 'X!y12345678' -AsPlainText -Force)`, or restore only ADLAB-SRV01 to an older checkpoint after `Reset-ComputerMachinePassword`.
- [ ] Detect it with `nltest /sc_verify:adlab.local` and domain logon errors. Repair it with `Test-ComputerSecureChannel -Repair -Credential ADLAB\Administrator`, `Reset-ComputerMachinePassword -Credential ...` or `netdom resetpwd /s:ADLAB-DC01 /ud:ADLAB\Administrator /pd:*`.
- [ ] Trust secure channel between domains: `nltest /sc_verify:adlab.local` on EMEA-DC01, and `nltest /sc_reset:adlab.local`.

## Not covered here (separate labs in this repo)

Domain controllers in Azure, Microsoft Entra Connect / Cloud Sync and Entra Password Protection need an Azure tenant. Hyper-V, storage, clustering, networking and Azure Arc are other parts of the exam and belong in their own `Labs\<Name>` labs.
