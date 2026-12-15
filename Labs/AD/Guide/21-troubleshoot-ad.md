# 6.4 Troubleshoot AD replication and on-premises AD

**Objectives (AZ-802):** Troubleshoot Active Directory > *Troubleshoot AD replication*; *Troubleshoot on-premises AD*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-SRV01  **Time:** about 60 minutes

---

## Concepts: a troubleshooting method that works

1. **Scope.**
   - One client, one DC, one site or everything?
   - Authentication, replication, DNS or Group Policy?
2. **Health snapshot:**
   - `dcdiag /e /q` (all DCs, errors only)
   - `repadmin /replsummary`
   - `nltest /dsgetdc:<domain>` from the client
3. **DNS first.** Most AD problems are DNS problems:
   - DCs and clients point at AD DNS servers only;
   - the SRV records exist (`_ldap._tcp.dc._msdcs.<domain>`);
   - the DC's **CNAME** `<DSA GUID>._msdcs.<forest root>` resolves (replication uses it).
4. **Network/RPC.** Replication uses RPC:
   - TCP 135 (endpoint mapper) plus the dynamic range 49152-65535;
   - LDAP 389/636, GC 3268/3269, Kerberos 88, SMB 445, DNS 53.
5. **Time.** More than 5 minutes of skew breaks Kerberos and therefore replication.
6. **Secure channel / account.** The DC's own computer account must be in sync.
7. **Logs:**
   - **Directory Service** (NTDS replication, KCC);
   - **DNS Server**;
   - **DFS Replication**;
   - **System** (Netlogon, W32Time);
   - `C:\Windows\debug\netlogon.log` when enabled.

### Error codes to know

| Code | Meaning | Usual cause |
| --- | --- | --- |
| **1722** | RPC server is unavailable | Firewall, network, DNS resolving to the wrong IP |
| **1753** | No more endpoints from the endpoint mapper | Dynamic RPC ports blocked |
| **8524** | DSA operation unable to proceed because of a DNS lookup failure | Missing or incorrect CNAME/A record for the partner |
| **8453** | Replication access was denied | Permissions, or an RODC asked to push |
| **5** | Access is denied | Time skew, broken secure channel, or the DC account password |
| **8606 / 1988** | Insufficient attributes / lingering object | Partner offline longer than the tombstone lifetime |
| **2042 / 8614** | Too long since last replication | Tombstone lifetime exceeded |
| **1256** | Remote system not available | Partner down |

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-troubleshoot
```

---

## Scenario 1: Inbound replication disabled

**Break:** `repadmin /options ADLAB-DC02 +DISABLE_INBOUND_REPL`

**Observe:**
```powershell
New-ADUser t1-test -Path 'OU=LabUsers,DC=adlab,DC=local' -Server ADLAB-DC01
repadmin /replsummary            # ADLAB-DC02 inbound shows a growing delta
repadmin /showrepl ADLAB-DC02       # "DSA Options: DISABLE_INBOUND_REPL"
dcdiag /s:ADLAB-DC02 /test:replications
```
**Fix:** `repadmin /options ADLAB-DC02 -DISABLE_INBOUND_REPL`, then `repadmin /syncall ADLAB-DC02 /AdeP`.

**Why it happens:** admins disable replication during maintenance and forget to re-enable it. `DISABLE_OUTBOUND_REPL` is the other direction.

---

## Scenario 2: RPC blocked (error 1722)

**Break (on ADLAB-DC02):**
```powershell
New-NetFirewallRule -DisplayName 'LAB block from DC01' -Direction Inbound -RemoteAddress 192.168.100.110 -Action Block
```
**Observe:** `repadmin /syncall ADLAB-DC02 /Ade` and `repadmin /showrepl ADLAB-DC02` show **1722** for partner ADLAB-DC01. Then from ADLAB-DC01: `Test-NetConnection ADLAB-DC02 -Port 135` fails, and `portqry` (if installed) shows the endpoint mapper filtered.

**Fix:** `Remove-NetFirewallRule -DisplayName 'LAB block from DC01'`. Then check the default AD firewall groups are enabled: *Active Directory Domain Services*, *DNS Service*, *File and Printer Sharing*.

---

## Scenario 3: DNS lookup failure (error 8524)

**Break:** in DNS Manager on ADLAB-DC01, under `_msdcs.adlab.local`, delete ADLAB-DC02's **CNAME** (`<GUID>` → `ADLAB-DC02.adlab.local`). Clear the caches: `Clear-DnsServerCache` on both DCs and `ipconfig /flushdns`.

**Observe:** `repadmin /showrepl ADLAB-DC01` shows error **8524** with ADLAB-DC02 as the source; `dcdiag /test:dns /v` (and `/test:connectivity`) on ADLAB-DC02 report the missing record.

**Fix:** on ADLAB-DC02 run `Restart-Service Netlogon` or `nltest /dsregdns`. Netlogon re-registers its records (stored in `C:\Windows\System32\config\netlogon.dns`). Find the GUID: `(Get-ADDomainController ADLAB-DC02).NTDSSettingsObjectDN` → `Get-ADObject <dn> -Properties objectGUID`.

---

## Scenario 4: Wrong DNS server on a DC

**Break:** on ADLAB-DC02, `Set-DnsClientServerAddress -InterfaceAlias Ethernet -ServerAddresses 8.8.8.8`.

**Observe:**
- `nltest /dsgetdc:adlab.local` fails on ADLAB-DC02;
- replication 8524;
- `dcdiag /test:dns` complains about the DNS client configuration;
- clients may still work through other DCs.

**Fix:** partner DC first, then loopback: `Set-DnsClientServerAddress -InterfaceAlias Ethernet -ServerAddresses 192.168.100.110, 127.0.0.1`. Public resolvers belong in the DNS server **forwarders**, never on a DC's NIC.

---

## Scenario 5: DC locator for a client
```powershell
nltest /dsgetdc:adlab.local /force           # which DC, which site, flags (GC, PDC, TIMESERV...)
nltest /dsgetsite
nltest /sc_query:adlab.local                 # secure channel DC
Resolve-DnsName _ldap._tcp.HQ._sites.dc._msdcs.adlab.local -Type SRV
```
Enable Netlogon debug logging when the result is wrong: `nltest /dbflag:0x2080ffff` writes `C:\Windows\debug\netlogon.log`; reset it with `nltest /dbflag:0x0`.

---

## Scenario 6: Lingering objects (read and understand)
A DC offline longer than the tombstone lifetime (180 days) comes back with objects others have deleted and garbage-collected. With *strict replication consistency* (the default), its partners refuse them (event **1988**, error **8606**).

The fix:
```
repadmin /removelingeringobjects <DestDC> <ReferenceDC GUID> <NC> /advisory_mode
```
(remove `/advisory_mode` to delete). Or use the **Lingering Object Liquidator** tool. The better fix is usually to demote and rebuild the stale DC. Don't simulate this in the lab; it needs clock manipulation.

---

## Tool reference

| Tool | Use |
| --- | --- |
| `dcdiag /e /q`, `/test:dns /v`, `/test:replications`, `/test:netlogons` | DC health |
| `repadmin /replsummary`, `/showrepl`, `/syncall /AdeP`, `/options`, `/queue` | Replication |
| `Get-ADReplicationFailure`, `Get-ADReplicationPartnerMetadata` | Replication in PowerShell |
| `nltest /dsgetdc`, `/dsgetsite`, `/sc_query`, `/dsregdns` | Locator and secure channel |
| `Test-NetConnection -Port`, `portqry` | Network/RPC |
| Event logs: Directory Service, DNS Server, DFS Replication, System | Root cause |
| **AD Replication Status Tool** (Microsoft download) | Forest-wide replication view |

## Exam notes
- DNS first: SRV records, DC CNAME (`<GUID>._msdcs`), DC NIC pointing at AD DNS only.
- 1722 RPC/firewall · 8524 DNS · 5 access/time · 8606/1988 lingering objects · 2042 tombstone exceeded.
- `repadmin /options <DC> -DISABLE_INBOUND_REPL`; `repadmin /syncall /AdeP`; `nltest /dsregdns`; `dcdiag /test:dns`.
- Netlogon re-registers its DNS records; `netlogon.dns` contains them.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-troubleshoot
```
