# 2.2 Configure and manage AD DS sites

**Objective (AZ-802):** *Configure and manage AD DS sites*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-RODC01, ADLAB-SRV01  **Time:** about 45 minutes

---

## Concepts

A **site** describes well-connected IP subnets (a LAN). AD uses sites for three things:

1. **DC locator.** A client finds the DCs in its own site first, through site-specific SRV records (`_ldap._tcp.<Site>._sites.dc._msdcs.<domain>`). The client's site is decided by its IP address matching a **subnet** object, and the most specific subnet wins.
2. **Replication topology.** Inside a site, replication is frequent and uncompressed (change notification about 15 s). Between sites it is compressed and follows **site links** (cost, interval, schedule).
3. **Site-aware services:** DFS namespaces, SYSVOL referrals and Group Policy processing (GPOs linked to sites).

| Object | Purpose |
| --- | --- |
| **Site** | Container for subnets and server objects. *Default-First-Site-Name* is created with the forest |
| **Subnet** | IP prefix to site mapping. A client with no matching subnet gets an arbitrary DC (event NETLOGON 5807 on DCs) |
| **Site link** | Connects 2+ sites. Has **cost** (lower = preferred), **replication interval** (minimum 15 min, default 180) and a **schedule** |
| **Site link bridge** | Makes links transitive. By default *Bridge all site links* is on, so all links are already transitive |
| **ISTG** | Inter-Site Topology Generator: one DC per site that builds the inter-site connections |
| **Bridgehead server** | DC that replicates between sites. Chosen automatically, or preferred manually |

**Automatic site coverage:** a site without a DC for a domain is served by a DC from the closest site (by link cost), which registers that site's SRV records.

Lab state:
- **HQ** = `<subnet>.0/25`, with ADLAB-DC01, ADLAB-DC02, EMEA-DC01 and ADLAB-SRV01.
- **Branch** = `<subnet>.128/26`, with ADLAB-RODC01.
- **HQ-Branch** site link: cost 100, interval 15 minutes. DEFAULTIPSITELINK is unchanged.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-sites
```

---

## Task 1: Explore sites, subnets and links

### GUI
**Active Directory Sites and Services:**
- **Sites > HQ / Branch > Servers**: the DCs per site.
- **Sites > Subnets**: the two prefixes and their sites.
- **Sites > Inter-Site Transports > IP**: `HQ-Branch` and `DEFAULTIPSITELINK`. Open **Properties** to see cost, interval and **Change Schedule**.

### PowerShell
```powershell
Get-ADReplicationSite -Filter * | Select-Object Name
Get-ADReplicationSubnet -Filter * | Select-Object Name, Site
Get-ADReplicationSiteLink -Filter * | Select-Object Name, Cost, ReplicationFrequencyInMinutes, SitesIncluded
nltest /dsgetsite                       # on any machine: its own site
nltest /dsgetdc:adlab.local             # which DC it uses and the client site
```

---

## Task 2: Create a new site with a subnet

### GUI
1. **Sites > New Site**, name `Remote2`, and pick link `HQ-Branch`.
2. **Subnets > New Subnet**, prefix `<subnet>.120/32`, site `Remote2`.

### PowerShell
```powershell
New-ADReplicationSite -Name Remote2
New-ADReplicationSubnet -Name '192.168.100.120/32' -Site Remote2
```
**Test:** on ADLAB-SRV01 run `nltest /dsgetsite`, which now shows **Remote2** because a /32 is more specific than the /25. Run `nltest /dsgetdc:adlab.local /force`: there's no DC in Remote2, so automatic site coverage hands out the closest one.

---

## Task 3: Site link cost, interval and schedule

### GUI
**Inter-Site Transports > IP > HQ-Branch > Properties**: set *Cost* 50 and *Replicate every* 60 minutes. Under **Change Schedule**, block 08:00-17:00 on weekdays.

### PowerShell
```powershell
Set-ADReplicationSiteLink HQ-Branch -Cost 50 -ReplicationFrequencyInMinutes 60
New-ADReplicationSiteLink -Name HQ-Remote2 -SitesIncluded HQ, Remote2 -Cost 200 -ReplicationFrequencyInMinutes 30
```
**Why cost matters:** with several paths, the KCC/ISTG chooses the lowest total cost. It also decides which DC covers a site that has none.

---

## Task 4: Bridgeheads, ISTG and site link bridges

```powershell
Get-ADReplicationSite Branch -Properties InterSiteTopologyGenerator | Select-Object InterSiteTopologyGenerator
repadmin /bridgeheads
```
- **Preferred bridgehead (GUI):** **Sites > HQ > Servers > ADLAB-DC02 > Properties**, then add **IP** to *Preferred bridgehead servers*. If every preferred bridgehead is down, replication between the sites stops. That is the risk of setting one.
- **Site link bridge:** **Inter-Site Transports > IP > Properties**, clear *Bridge all site links*, then **IP > New Site Link Bridge**. Only needed in networks that aren't fully routed.

---

## Task 5: Move a DC to another site
GUI: right-click the server under **HQ > Servers > Move**, then pick a site. PowerShell:
```powershell
Move-ADDirectoryServer -Identity ADLAB-DC02 -Site Branch
```
Move it back afterwards (`-Site HQ`). The subnet of its IP should match its site, or clients get confusing locator results.

---

## Verify
```powershell
nltest /dsgetsite
nltest /dsgetdc:adlab.local /force
repadmin /showrepl ADLAB-RODC01            # inbound from the HQ bridgehead
Resolve-DnsName _ldap._tcp.HQ._sites.dc._msdcs.adlab.local -Type SRV
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Branch users authenticate against HQ DCs | Missing or wrong subnet object | Add the subnet; check NETLOGON event **5807** and `C:\Windows\debug\netlogon.log` (clients without a site) |
| Changes reach the branch hours later | Site link interval or schedule | Lower the interval or open the schedule; `repadmin /syncall /Ade` for an immediate sync |
| No replication between sites after setting preferred bridgeheads | Every preferred bridgehead is down | Remove the preference or add more bridgeheads |
| DC registers records for a site it isn't in | Automatic site coverage | Expected behaviour; place a DC in that site if needed |

## Exam notes
- The client site comes from the **subnet**, and the most specific prefix wins.
- Site link: **cost** (lower preferred), **interval** (min 15, default 180 min), **schedule**. *Bridge all site links* is on by default.
- Inside a site, change notification; between sites, compressed and scheduled (change notification can be enabled on a link via its options attribute).
- ISTG per site, bridgeheads chosen automatically; preferred bridgeheads are a single point of failure.
- `nltest /dsgetsite`, `nltest /dsgetdc:<domain> /force`, `Move-ADDirectoryServer`.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-sites
```
