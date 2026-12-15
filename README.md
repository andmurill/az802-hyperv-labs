# AZ-802 Active Directory Lab: Two Forests in 23 Minutes

![License: MIT](https://img.shields.io/badge/license-MIT-blue)
![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-2b5797)
![Windows Server 2022](https://img.shields.io/badge/Windows%20Server-2022-0a6ebd)
![Hyper-V](https://img.shields.io/badge/platform-Hyper--V-555)
![Pester: 32 tests](https://img.shields.io/badge/Pester-32%20tests%20passing-2ea44f)
![Deploy: 23 min](https://img.shields.io/badge/full%20deploy-23%20min-orange)
![Reset: 3 min](https://img.shields.io/badge/reset-3%20min-orange)

Hands-on labs for **AZ-802: Administering Windows Server**. Each lab is a small data file (`Labs\<Name>\Lab.psd1`), and one PowerShell module builds it fully unattended on a single Hyper-V host. There are no manual OS installs, no clicking through wizards and no WinRM setup.

| Lab | What it covers | VMs |
| --- | --- | --- |
| [AD](Labs/AD/README.md) | AD DS: DCs, RODC, FSMO, child domain, second forest, sites and replication, GPO, LAPS, Credential Guard, recovery | 6 (+1 optional) |

## The AD lab at a glance

```mermaid
flowchart TB
    subgraph F2["Forest: adpartner.local"]
        PDC["PARTNER-DC01<br/>root DC of a second forest<br/>.115 · wave 1"]
    end
    subgraph F1["Forest: adlab.local"]
        subgraph HQ["Site HQ"]
            DC01["ADLAB-DC01<br/>forest root, all FSMO roles, GC<br/>.110 · wave 1"]
            DC02["ADLAB-DC02<br/>second writable DC, GC<br/>.111 · wave 2"]
            EMEA["EMEA-DC01<br/>child domain emea.adlab.local<br/>.112 · wave 2"]
            SRV["ADLAB-SRV01<br/>member server, RSAT, vTPM<br/>.120 · wave 2"]
        end
        subgraph BR["Site Branch"]
            RODC["ADLAB-RODC01<br/>read-only DC, delegated admin<br/>.130 · wave 3"]
        end
    end
    PDC <-.->|DNS conditional forwarders, no trust yet| DC01
    DC01 <-->|replication| DC02
    DC01 <-->|parent-child trust| EMEA
    DC01 -.-|domain member| SRV
    DC01 -->|site link, every 15 min| RODC
```

All VMs sit on one internal Hyper-V switch with NAT (`192.168.100.0/24`). Waves build in parallel: forest roots first, then everything that depends on them. Building the trust between the two forests is one of the exercises.

## Results

Measured on one laptop (Intel i7-13700HX, 24 logical processors, 64 GB RAM, NVMe SSD), Windows Server 2022 evaluation, patched base image:

| Operation | Time | Notes |
| --- | --- | --- |
| Full deploy of the AD lab | **23 min** | 6 VMs, two forests, a child domain, an RODC in a branch site, a member server. Built in 3 waves, self-tested, then checkpointed |
| Reset to the `baseline` checkpoint | **3 min** | All DCs restored and started together, then members |
| Health checks | **34 / 34 pass** | dcdiag, replication, SYSVOL, sites, global catalog, trust, secure channel, cross-forest DNS |

The full report (every phase, VM and step) is in [Labs/AD/Timings](Labs/AD/Timings/README.md).

## How it works

- **Declarative labs.** `Lab.psd1` lists the network, ISO patterns, domains (sites, OUs, users, groups, forwarders) and VMs with a role: `DC`, `RODC` or `Member`. The first DC of a domain creates it, as a new forest or as a child of its `Parent`. The build order is worked out from that.
- **Waves in parallel.** VMs build in waves: forest roots first, then everything that depends on them, several at a time (`MaxParallel`).
- **Fast disks.** Windows is applied once per ISO into a cached base VHDX (DISM, no ADK). Every VM gets a differencing disk with its own `unattend.xml`, so a new VM uses a few GB and boots in minutes. An optional **patched** base image (`Tools\New-PatchedBaseImage.ps1`) means every VM starts fully updated.
- **No guest networking needed for control.** All configuration runs over PowerShell Direct.
- **Self-tested.** Every VM ends with role-specific checks: dcdiag, SRV records, replication, SYSVOL, trust and secure channel. The lab ends with a full test and one `baseline` checkpoint on **all** VMs together. Nothing is checkpointed after a failed check.
- **Named readiness gates.** A new DC goes through gates in a fixed order (parent domain found, DNS zone loaded, time synchronized, site SRV record registered). Each gate prints how long it took, and a failure says which gate and why (for example the last DNS Server event), instead of a generic timeout.
- **Diagnostics on failure.** When a VM or the lab test fails, the run folder gets `diag\<VM>.txt`: VM state, DNS client, DC locator, time source, dcdiag, repadmin, DNS zones and partitions, NTDS parameters and recent event-log warnings/errors. Collect them at any time with `Save-LabDiagnostic` or `Test-Lab.ps1 -Diagnose`.
- **Resume.** `Deploy-Lab.ps1 -Resume` keeps the VMs that pass their self-test and builds only what is missing; a deploy without it asks before deleting an existing deployment.
- **Microsoft defaults for DCs.** No DC takes its time from the Hyper-V host: each forest root PDC syncs from external NTP (`Defaults.TimeServers`, default `time.windows.com`) and every other DC follows the domain hierarchy. After promotion a DC is restarted with a clean shutdown, never a hard reset. DCs use production-only checkpoints. The initial-sync override needed while a DC is alone is removed once the lab is built, and `Reset-Lab.ps1` starts all DCs together.
- **Measured.** Every Deploy, Reset, Remove and patched-base run is timed per phase, per VM and per step. Each run gets its own folder with the transcript, `timing.csv` and a Markdown `timing.md` you can drop into GitHub (see [Build timing](#build-timing)).

## Requirements

- Windows 10/11 Pro/Enterprise or Windows Server with Hyper-V, and an elevated Windows PowerShell 5.1.
- About 20-25 GB of free RAM for the AD lab and 40 GB of free disk on the drive that holds `VMs\` and the image cache. Use an internal SSD; VMs on USB disks are sluggish.
- Evaluation ISOs from the Microsoft Evaluation Center. The AD lab uses Windows Server 2022 (`*20348*SERVER*.iso`), and Windows 11 Enterprise for the optional client. Put them in one of the lab's `Media.IsoPaths`.
- An internal switch with NAT (default `vSwitch-NAT`, host `192.168.100.1/24`). It is created automatically if it does not exist.

## Quick start

```powershell
# elevated PowerShell, in the repo folder
Set-ExecutionPolicy -Scope Process Bypass -Force
Get-ChildItem -Recurse -Include *.ps1, *.psm1, *.psd1 | Unblock-File

.\Tools\New-PatchedBaseImage.ps1 -Lab AD   # optional, once: fully updated base image (30-90 min, needs internet)
.\Deploy-Lab.ps1 -Lab AD                   # build (asks before an existing deployment of this lab is removed)
.\Deploy-Lab.ps1 -Lab AD -Resume           # after a failure: keep the healthy VMs, build the rest
.\Test-Lab.ps1 -Lab AD                     # health check (-Diagnose: collect diagnostics if something fails)
.\Checkpoint-Lab.ps1 -Lab AD -Name before-x
.\Reset-Lab.ps1 -Lab AD                    # back to 'baseline' (or -Checkpoint before-x)
.\Remove-Lab.ps1 -Lab AD                   # delete this lab's VMs and files
```

## Build timing

Each run writes `Logs\<Lab>\<yyyyMMdd-HHmmss>-<operation>\`:

| File | Content |
| --- | --- |
| `transcript.log` | Full console output |
| `*.jsonl` | Raw timing records, one file per scope (`Lab` and one per VM, so parallel builds never share a file) |
| `timing.csv` | One row per step: scope, phase, step, status, ISO 8601 start/end, seconds |
| `timing.md` | Report: result, total, host CPU/RAM/OS/disk, base image, parallelism, a phase table, a VM table (wave, kind, start, end, duration) and every step per VM with its share of the VM's time |

- **Phases** (scope `Lab`): remove previous deployment, preflight, each wave, cross-forest DNS, lab test, checkpoint.
- **VM steps:** OS disk + VM, first boot, network, promotion + restart, AD Web Services, DNS/time/SRV, directory content, DNS delegation, domain join, Windows features, data disks, self-test.
- **Timer:** a `Stopwatch` measures every step (exact to 0.1 s), and wall-clock start and end times are recorded with it. A failed step is recorded as `Failed`, so the report still shows where the time went.

To publish a run with the repo, add `-PublishTiming`:

```powershell
.\Deploy-Lab.ps1 -Lab AD -PublishTiming
```

This copies `timing.md` to `Labs\<Lab>\Timings\<run>.md` (tracked in git) and adds a row to `Labs\<Lab>\Timings\README.md`, which lists date, operation, result, total, host, base image and a link. Rebuild a report from the raw records at any time with `Get-LabTimingReport -Path <run folder>`.

## Repository layout

```
Deploy-Lab.ps1 / Test-Lab.ps1 / Checkpoint-Lab.ps1 / Reset-Lab.ps1 / Remove-Lab.ps1    entry points (-Lab <Name>)
Labs\<Name>\Lab.psd1            the lab definition
Labs\<Name>\README.md           what gets built + exercises
Labs\<Name>\Timings\            published timing reports (-PublishTiming)
Modules\AZ802Lab\               the engine (Public\ = exported functions, Private\ = helpers)
Tools\New-PatchedBaseImage.ps1  one-time patched base image
VMs\<Name>\                     VM configuration and disks (created at build time, git-ignored)
Logs\<Name>\<run>\               transcript + timing records/report per run (git-ignored)
```

## Conventions for new labs

1. Copy `Labs\AD` to `Labs\<Name>` and edit `Lab.psd1`.
2. Give every lab its **own IP block and its own domain names** on the shared switch, so labs can run side by side. VM names follow `<domain>-<role><nn>` (for example `ADLAB-DC01`, `EMEA-DC01`), so they are unique per lab and say what each VM is:

   | Lab | Domains (VM name prefixes) | IP block |
   | --- | --- | --- |
   | AD | `ADLAB`, `EMEA`, `PARTNER` | `.110`-`.139` |
   | (next) | e.g. `STLAB` | `.140`-`.169` |

   Avoid addresses other things on the switch already use.
3. Use a domain name that's unique per lab (for example `adlab.local`, `stlab.local`), so two running labs never share a DNS namespace.
4. Keep `OsDiskGB`, the ISO and the image pattern identical across labs, so they all share one cached or patched base image.
5. Lab-only credentials live in `Lab.psd1` (`Defaults.Password`). Never reuse a real password there.

### Lab.psd1 reference

| Key | Meaning |
| --- | --- |
| `Name`, `Description` | Lab name (= folder name) and one-line description |
| `Network` | `SwitchName`, `HostIp`, `PrefixLength` (24) |
| `Media` | `IsoPaths` (searched in order), `CachePath`, `Server` / `Client` = `@{ IsoPattern; Image }` |
| `Defaults` | `Password`, `TimeZone`, `OsDiskGB`, `MemoryGB`, `ProcessorCount`, `MaxParallel`, `ClientLocalAdmin`, `TimeServers` (NTP peers of each forest root PDC, `w32tm /manualpeerlist` syntax) |
| `Domains[]` | `Name`, `NetBios`, `Parent` (child domain), `ForestMode`/`DomainMode`, `Forwarders`, `ConditionalForwarders` (other lab domains), `Sites` (`Name`, `Subnets` as `'0/25'` relative to the lab subnet, `ReplaceDefault`), `SiteLinks` (`Name`, `Sites`, `Cost`, `IntervalMinutes`), `OUs`, `ComputerOU`, `Users` (`Name`, `OU`), `Groups` (`Name`, `OU`, `Scope`, `Members`) |
| `VMs[]` | `Name` (≤ 15 chars), `Role` (`DC`/`RODC`/`Member`), `Domain`, `Ip` (last octet), `Site`, `MemoryGB`, `ProcessorCount`, `Os` (`Server`/`Client`), `Tpm`, `NestedVirtualization`, `Features` (Windows features), `DataDisks` (`SizeGB`, `Letter`, `FileSystem`, `Label`, `AllocationUnitSize`), `DelegatedAdmin` (RODC), `DependsOn`, `Optional` |

## Module functions

`Import-LabConfig`, `Get-LabVM`, `Start-LabDeployment`, `Invoke-LabVMBuild`, `Test-LabDeployment`, `Test-LabVMHealth`, `Save-LabCheckpoint`, `Restore-LabCheckpoint`, `Remove-LabDeployment`, `Update-LabGuest`, `New-LabPatchedBaseImage`, `Start-LabRun`, `Stop-LabRun`, `Get-LabTimingReport`, `Save-LabDiagnostic`, `Write-LabFailure`. Use `Get-Help <function> -Full` for details.

## Troubleshooting

- **A build stops.** The summary at the end names the VM, the step or gate and the reason, and points to `diag\<VM>.txt` in the run folder (`Logs\<Lab>\<run>\`), which also holds the transcript and the timing report. Open the console with `vmconnect localhost <VM>` if needed. Fix the cause, then run `Deploy-Lab.ps1 -Resume` (keeps healthy VMs) or `Deploy-Lab.ps1` (clean rebuild). A DC that fails its self-test is not rebuilt by `-Resume`: fix it or rebuild the lab.
- **A DC is not advertising as a time server.** The forest root PDC should show an NTP peer (for example `time.windows.com`) in `w32tm /query /source`, every other DC a DC of the domain hierarchy. If the forest root shows `Local CMOS Clock`, external NTP (UDP 123) is not reachable: the build warns and the forest uses that DC's own clock.
- **Too much load.** Run `Deploy-Lab.ps1 -Lab <Name> -MaxParallel 2`.
- **Windows LAPS or another newer feature is missing on Server 2022.** Build the patched base image (`Tools\New-PatchedBaseImage.ps1`), then redeploy.
- **Evaluation expiry.** Server evaluations run about 180 days. Redeploy instead of rearming.

## How this was built

The PowerShell code was written with AI assistance (Claude). I set the goals, design rules and conventions, tested every change on real Hyper-V hardware and checked the fixes against Microsoft documentation. Many of the decisions recorded in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) came from failures found that way, such as DNS order on a new child domain DC, the time source of a virtualized forest root and DNS records on an RODC.

## License

[MIT](LICENSE).

## Disclaimer

For lab and study use only. The labs use well-known passwords and disable automatic updates in the patched base image. Never connect them to a production network. This is a personal project, not affiliated with or endorsed by Microsoft. Windows Server evaluation media comes from the Microsoft Evaluation Center under its own license terms.
