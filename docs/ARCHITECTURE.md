# Architecture

This page is for working on the engine: how a deploy runs, where code lives, how to add a role for a new lab, and why some things are done the way they are. To use the labs, see the [README](../README.md).

## Principles

- **A lab is data.** `Labs\<Name>\Lab.psd1` says what to build. The module decides how. A new lab should need no new engine code unless it needs a new kind of server.
- **The core does not know what a role does.** VM life cycle, waves, jobs, timing, checkpoints and diagnostics are generic. Everything about AD DS (or any future role) lives in a role plug-in under `Modules\AZ802Lab\Roles\`.
- **Code that runs inside a VM is a file.** Every in-guest step is a `.ps1` under a `Guest\` folder. You can read it, lint it and run it by hand against a VM; it is not a script block buried in host code.
- **Fail loudly, with the reason.** Every wait is a named gate with a timeout and a reason on failure. A failed VM gets a diagnostics file. Nothing is checkpointed after a failed check.

## Repository layout

```
Deploy-Lab.ps1, Test-Lab.ps1, Checkpoint-Lab.ps1,
Reset-Lab.ps1, Remove-Lab.ps1         entry points: parameters, confirmation, clean failure output
Labs\<Name>\Lab.psd1                  lab definition (data only)
Tools\New-PatchedBaseImage.ps1        one-time patched base VHDX
Tests\*.Tests.ps1                     Pester 5 tests (no VMs needed)
docs\ARCHITECTURE.md                  this page

Modules\AZ802Lab\
  AZ802Lab.psd1 / AZ802Lab.psm1       manifest; loader (Private, then Roles, then Public)
  Public\                             exported functions
    Config.ps1                        Import-LabConfig, Get-LabVM: validate the lab, resolve IPs, kinds, waves
    Build.ps1                         Start-LabDeployment (orchestrator), Invoke-LabVMBuild (one VM, runs in a job)
    Health.ps1                        Test-LabVMHealth (one VM), Test-LabDeployment (whole lab)
    Lifecycle.ps1                     checkpoints, reset, remove
    Update.ps1                        Windows Update in guests, patched base image
    Timing.ps1                        run folders, timing records and reports, notifications
    Diagnostics.ps1                   Save-LabDiagnostic
  Private\                            core helpers, role-agnostic
    Roles.ps1                         the plug-in registry: Register-LabRole, Get-LabRole
    VM.ps1                            create a VM, data disks, Invoke-LabVMBuildCore (the generic VM life cycle)
    Jobs.ps1                          background job queue for parallel builds
    Guest.ps1                         PowerShell Direct: Invoke-LabGuest, Invoke-LabGate, Get-LabGuestScript
    Credentials.ps1                   which credential a VM accepts at each stage
    Image.ps1, Network.ps1            base VHDX + unattend.xml; internal switch + NAT
    Common.ps1                        console output, failure summary, capacity check, notifications
    Diagnostics.ps1                   host-side part of diag\<VM>.txt
  Guest\                              core in-guest scripts (Collect-Common, Initialize-DataDisk)
  Roles\<Role>\
    <Role>.ps1                        Register-LabRole call (+ small functions)
    *.ps1                             the role's host-side functions
    Guest\*.ps1                       the role's in-guest scripts
```

`Private\ActiveDirectory.ps1` no longer exists: its content moved to `Roles\ADDS\`.

## How a deploy runs

```mermaid
flowchart TD
    A[Deploy-Lab.ps1] --> B[Start-LabDeployment]
    B --> C[Import-LabConfig<br/>validate, resolve kinds and waves]
    C --> D[Preflight<br/>switch + NAT, base image, RAM and disk check]
    D --> E{for each wave}
    E --> F[Invoke-LabJobQueue<br/>up to MaxParallel jobs]
    F --> G[Invoke-LabVMBuild in a job<br/>re-imports the module]
    G --> H[Invoke-LabVMBuildCore<br/>VM + differencing disk, first boot]
    H --> I[role Install<br/>network, promotion or join, content]
    I --> J[data disks]
    J --> K[role Test = VM self-test]
    K --> E
    E -->|all waves done| L[Finishing<br/>each role's Finish]
    L --> M[Test-LabDeployment<br/>each VM's role Test + each role's LabTest]
    M --> N[baseline checkpoint on all VMs]
```

1. **Config.** `Import-LabConfig` validates `Lab.psd1` and returns one object with every VM resolved: IP, `Kind`, `Domain` object, `DependsOn`, `Wave`. For AD, the kind comes from the order of the VM list. The first `DC` of a domain is `ForestRoot` or `ChildRoot` and later ones are `Replica`. An `RODC` is `Rodc`. Any other role's kind is the role name.
2. **Waves.** A VM depends on the first DC of its domain (a child root depends on its parent's first DC), plus any explicit `DependsOn`. A VM goes into the first wave after all its dependencies. A cycle is a config error.
3. **Jobs.** Each VM in a wave builds in its own background job (`Start-Job`). **The job imports the module from disk when it starts**, so editing module files during a deploy changes later waves. Don't edit the repo while a deploy runs.
4. **VM core.** `Invoke-LabVMBuildCore` creates the VM (Gen 2, differencing disk on the cached base, unattend), waits for first boot, then hands over to the role plug-in's `Install`. The plug-in returns the credential that works from then on. Then the core adds data disks and runs the plug-in's `Test`. A failing check fails the VM.
5. **Finishing.** After the last wave each plug-in's `Finish` runs once, if the lab has VMs of that role. For ADDS that is cross-forest DNS, the DC DNS order, and removing the initial-sync override.
6. **Lab test + checkpoint.** `Test-LabDeployment` runs every VM's self-test again plus each plug-in's `LabTest` (ADDS: names resolve across forests). The `baseline` checkpoint is only taken when everything passed.

`-Resume` keeps every existing VM that passes its self-test and builds the rest. A failing VM is rebuilt in place only if its plug-in says so (`-RebuildInPlace`, Member). A broken DC means rebuilding the lab, because a DC's metadata is in other DCs too.

## Role plug-ins

A plug-in is a folder under `Roles\` that calls `Register-LabRole` when the module loads. The loader dot-sources the top-level `Roles\<dir>\*.ps1` files in name order. `Guest\` subfolders are not loaded: they run inside VMs.

| Parameter | Required | Called as | Purpose |
| --- | --- | --- | --- |
| `-Name` | yes | | Plug-in name, used in messages |
| `-Handles` | yes | | `Lab.psd1` `Role` values it builds. A value can belong to one plug-in only |
| `-Install` | yes | `param($Config, $VM, $LocalCredential)` | Everything after first boot. Returns the `[pscredential]` that works afterwards (for example the domain admin after promotion) |
| `-Test` | yes | `param($Config, $VM, $Credential, $DcDiagMinutes)` | Self-test. Returns an ordered dictionary `check name => $true/$false` |
| `-Collect` | | `param($Config, $VM, $Credential)` | Extra text for `diag\<VM>.txt` |
| `-Ready` | | runs in the guest | After a start (Reset-Lab): truthy when the role is up |
| `-Finish` | | `param($Config)` | Lab-level steps after all waves |
| `-LabTest` | | `param($Config)` | Lab-level checks, same format as `-Test` |
| `-Description` | | | Plural label for messages ("domain controllers") |
| `-StartOrder` | | | Reset-Lab starts lower numbers first, all VMs with one number together (ADDS 10, Member 90, default 50) |
| `-CheckpointType` | | | `Production`, `ProductionOnly` or `Standard` (ADDS: `ProductionOnly`) |
| `-RebuildInPlace` | | | `-Resume` may delete and rebuild a VM of this role that fails its self-test |

Script blocks are defined in the module, so they can call any private function (`Invoke-LabGuest`, `Invoke-LabGate`, `Write-LabStep`, timing steps and so on).

### Adding a role

Example: a file server for a future storage lab.

1. Create `Roles\FileServer\FileServer.ps1`:

   ```powershell
   function Install-LabFileServerRole {
       param($Config, $VM, $LocalCredential)
       $cred = Install-LabMemberRole -Config $Config -VM $VM -LocalCredential $LocalCredential   # join the domain first
       Invoke-LabGuest -VMName $VM.Name -Credential $cred -ArgumentList $VM.Name `
           -ScriptFile (Get-LabGuestScript -Role FileServer -Name New-Shares)
       $cred
   }

   Register-LabRole -Name 'FileServer' -Handles 'FileServer' -Description 'file servers' -StartOrder 80 `
       -Install { param($Config, $VM, $LocalCredential) Install-LabFileServerRole @PSBoundParameters } `
       -Test    { param($Config, $VM, $Credential, $DcDiagMinutes)
                  $r = Test-LabMemberHealth -Config $Config -VM $VM -Credential $Credential
                  $r["$($VM.Name) shares exist"] = [bool](Invoke-LabGuest -VMName $VM.Name -Credential $Credential `
                      -ScriptBlock { @(Get-SmbShare -Special $false).Count -gt 0 })
                  $r }
   ```

2. Put in-guest code in `Roles\FileServer\Guest\New-Shares.ps1`, with a `param()` block and the usual header.
3. In `Lab.psd1`, use `Role = 'FileServer'` on a VM. Config validation accepts any role a plug-in handles. An unknown role lists the known ones.
4. Run `Invoke-Pester .\Tests`. The plug-in tests check that every plug-in has `Install`/`Test`, that no role is claimed twice, and that every referenced guest script exists and parses.

Reusing another plug-in's functions, as above, is fine. Keep the dependency one way: a plug-in may call ADDS or Member functions, but those should never know about it.

## Guest scripts

In-guest code runs through PowerShell Direct (`Invoke-Command -VMName`), which needs no network, WinRM or firewall rules. Rules:

- One script per task, with a `param()` block. Module functions don't exist in the guest, so pass everything in as arguments.
- `Invoke-LabGuest -ScriptFile (Get-LabGuestScript -Role <Role> -Name <Name>)` finds the file (core scripts: no `-Role`) and runs it. A missing file is an error at call time, and the tests catch it before that.
- Return objects or plain strings. Throw on a real failure; the host shows the message.
- Script blocks passed *as arguments* arrive in the guest as strings. Rebuild them with `[scriptblock]::Create($text)`; `Invoke-DcDiag.ps1` does this with the time-source script.
- Every script's header shows how to run it by hand: `Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <file> -ArgumentList ...`.

## Readiness gates

`Invoke-LabGate` is the only way the engine waits for something inside a VM. A gate has a name, a test that returns `Ok` plus a `Note`, a timeout and an interval. It prints the time it took. On timeout it throws `<VM>: gate '<name>' not reached after <n> min: <last note>`, and the failure summary and diagnostics pick that up. A new DC goes through its gates in this order: parent domain found, DNS zone loaded, time synchronized, site SRV records registered. An RODC has one more: its own records in its read-only DNS copy. An RODC can't write DNS. A writable DC registers its records, and they reach the RODC only by replication, which across sites waits for the site link schedule (15.6 min measured). The gate copies that one DNS record from a writable DC with `repadmin /replsingleobj` (the replicate-single-object mechanism RODCs use for DNS updates), then reloads the zone. `repadmin /syncall` did not pull anything in this situation.

A gate only watches. If the test also forces the thing it is waiting for (for example `w32tm /resync` every pass), it can stop that thing from ever happening. One nudge late in the wait is fine.

## Credentials

`Get-LabVMCredential` tries the credentials a VM may accept at some stage of its build: the domain's `<NETBIOS>\Administrator`, then `Administrator@<domain>` for DCs, then the local administrator (`labadmin` on a client). It remembers the one that worked, per VM. A plug-in's `Install` returns the credential to use afterwards, and the core caches it.

## Timing and diagnostics

- `Start-LabRun` creates `Logs\<Lab>\<run>\` and starts the transcript. Each timing scope (the lab, each VM) writes its own `.jsonl` file, so parallel jobs never write to the same file. `Stop-LabRun` builds `timing.csv` and `timing.md`.
- The wave summary shows an ETA based on the last successful run of the same lab. It is hidden when less than 30 s are left.
- On any failure, `Save-LabVMDiagnostic` writes `diag\<VM>.txt`: host-side VM state, `Guest\Collect-Common.ps1`, then the plug-in's `Collect`.

## Design decisions

| Decision | Why | Trade-off |
| --- | --- | --- |
| Differencing disks on one cached base VHDX per ISO | A VM costs a few GB and boots in minutes. A patched base means no per-VM Windows Update | The base must never change while VMs use it. Rebuilding the base means redeploying |
| PowerShell Direct for all configuration | No guest network, WinRM or firewall setup. Works before the network is configured | Hyper-V host only, and the VM must run the same host. Script block arguments arrive as text |
| Background jobs per VM, in waves | Parallel builds with a simple dependency model | Each job loads the module from disk when it starts (don't edit during a deploy). Job output is relayed, not live |
| Checkpoints are the reset button | `Reset-Lab` gets back to `baseline` in minutes | DCs use `ProductionOnly` checkpoints, which is application-consistent and supported by VM-GenerationID safeguards. All DCs are restored and started together, so their replication state is consistent |
| Forest root PDC uses external NTP; VMICTimeProvider is disabled on every DC | Microsoft's guidance for virtualized DCs: the forest root PDC is the authoritative time source; every other DC follows the domain hierarchy, never the host clock | Needs UDP 123 out through NAT. Without it the forest root falls back to its own clock, and the build warns |
| DNS order on a new DC: another DC first, loopback later | dcpromo puts 127.0.0.1 first. A new child DC then can't find its parent until its own zone loads | Set before the post-promotion restart. Finishing sets the final order and conditional forwarders |
| Clean shutdown after promotion (`Stop-VM`, then `Start-VM`) | A hard reset can lose registry writes that weren't flushed, such as the initial-sync override | Slower than a reset by a few seconds |
| Initial-sync override while a DC is alone, removed in Finishing | A lone DC otherwise waits for a replication partner before it advertises | Must be removed, or a DC could advertise before replicating in a later restore |
| `Clear-DnsClientCache` before each dcdiag pass | Negative DNS answers stay cached for up to 15 min, so a fixed record still fails | None worth noting |
| An RODC copies its own DNS record from a writable DC right after promotion (`repadmin /replsingleobj`) | Its own `<DSA GUID>._msdcs` record otherwise arrives with the next scheduled replication across sites, and dcdiag fails Connectivity until then (the RODC took 20 min instead of about 6) | One extra replication the schedule would have done anyway |
| Windows PowerShell 5.1 | It ships with every Hyper-V host and has the Hyper-V and AD modules | No PowerShell 7 syntax in module or guest code |

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.0 -Force -SkipPublisherCheck   # once: Windows ships Pester 3.4
Invoke-Pester .\Tests -Output Detailed
```

- `Config.Tests.ps1` covers `Import-LabConfig` on the AD lab (kinds, waves, dependencies, DC order, optional VMs) and on small generated labs (every validation error).
- `Roles.Tests.ps1` covers the plug-in registry and contract, and checks that every guest script exists and parses.

The tests create no VMs and run in seconds. Run them after every engine change, before a deploy. A deploy is the integration test.
