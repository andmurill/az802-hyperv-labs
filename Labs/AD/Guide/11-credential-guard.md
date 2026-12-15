# 5.1 Configure and manage Credential Guard

**Objective (AZ-802):** Secure Windows Server operating system > *Configure and manage Credential Guard*

**VMs:** ADLAB-DC01 (GPO), ADLAB-SRV01 (target: vTPM + nested virtualization enabled by the lab)  **Time:** about 40 minutes

---

## Concepts

- **The problem.** Normally the LSA process (`lsass.exe`) keeps NTLM hashes and Kerberos TGTs in memory. An attacker with admin rights can dump them (Mimikatz) and use pass-the-hash or pass-the-ticket.
- **What Credential Guard does.** It uses **Virtualization-Based Security (VBS)**: the hypervisor creates an isolated environment (Virtual Secure Mode). There, **LSAIso** (`LsaIso.exe`) keeps the secrets. `lsass.exe` only talks to it through RPC and never sees the secrets, so even SYSTEM in the normal OS can't read them.
- **Requirements:**
  - 64-bit CPU with virtualization extensions (VT-x/AMD-V), SLAT, UEFI, **Secure Boot**. A TPM is recommended (it protects the VBS keys).
  - Server 2016 or later. A Hyper-V VM needs to be Gen 2 with Secure Boot, and nested virtualization exposed for VBS.
- **Enabled by default** on qualifying Windows 11 22H2+ and Windows Server 2025 domain-joined machines. On **Server 2022 you turn it on**.
- **UEFI lock:** stores the setting in UEFI variables so malware can't simply turn it off. Disabling it then needs a special procedure. **Without lock** is easier to undo, so it's the right choice for a lab.
- **What it breaks or doesn't protect:**
  - It blocks: NTLMv1, MS-CHAPv2 and Digest with stored credentials, Kerberos unconstrained delegation and DES.
  - It doesn't protect: local accounts in SAM, credentials typed into apps, or keyloggers.
- **Not on DCs.** Credential Guard isn't supported or useful on domain controllers: the NTDS database still holds every hash. Protect DCs with hardening and tiering instead (chapter 15).

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-cg
Get-VMSecurity ADLAB-SRV01                 # TpmEnabled True
Get-VMProcessor ADLAB-SRV01 | Select-Object ExposeVirtualizationExtensions   # True
```
If your host CPU doesn't support nested virtualization, VBS can't start in the VM. Then do the configuration tasks and read the verification output.

---

## Task 1: Check readiness on ADLAB-SRV01
```powershell
Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard |
    Select-Object VirtualizationBasedSecurityStatus, AvailableSecurityProperties, SecurityServicesConfigured, SecurityServicesRunning
Confirm-SecureBootUEFI
Get-Tpm | Select-Object TpmPresent, TpmReady
```
- **VirtualizationBasedSecurityStatus:** 0 = off, 1 = configured but not running, 2 = running.
- **SecurityServicesRunning:** `1` = Credential Guard, `2` = HVCI (memory integrity).

GUI: run **msinfo32** and look at *Virtualization-based security* lines at the bottom of System Summary.

---

## Task 2: Enable with Group Policy (domain-wide, recommended)

### GUI
1. GPMC: create `C-CredentialGuard` linked to **LabComputers**.
2. **Computer Configuration > Policies > Administrative Templates > System > Device Guard > Turn On Virtualization Based Security** = **Enabled**:
   - *Select Platform Security Level*: **Secure Boot** (or Secure Boot and DMA Protection on real hardware).
   - *Credential Guard Configuration*: **Enabled without lock** (lab).
   - *Virtualization Based Protection of Code Integrity*: Not configured, or Enabled without lock.
3. On ADLAB-SRV01 run `gpupdate /force`, then **restart**. VBS starts at boot.

### PowerShell (the GPO writes these values; useful to see what the policy does)
```powershell
$dg = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceGuard'
# on ADLAB-SRV01 directly (local alternative to the GPO):
New-Item $dg -Force | Out-Null
Set-ItemProperty $dg EnableVirtualizationBasedSecurity 1
Set-ItemProperty $dg RequirePlatformSecurityFeatures 1          # 1 = Secure Boot, 3 = + DMA
Set-ItemProperty $dg LsaCfgFlags 2                              # 1 = with UEFI lock, 2 = without lock
Restart-Computer
```

---

## Task 3: Verify it runs
```powershell
(Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard).SecurityServicesRunning   # contains 1
Get-Process LsaIso -ErrorAction SilentlyContinue                                                                         # present
```
Event log **System**, source *Wininit*, event **13** (Credential Guard started) and 14 (configuration).

---

## Task 4: See what it blocks (optional)
- Configure a test service that uses NTLMv1 or unconstrained delegation and watch it fail. In practice, check the app list before rollout.
- The **Microsoft Device Guard and Credential Guard hardware readiness tool** (`DG_Readiness_Tool.ps1`, download from Microsoft) gives a full report and can enable or disable on a single machine.

---

## Task 5: Disable it (without lock)
Set the GPO to *Disabled* (or `LsaCfgFlags` = 0 and `EnableVirtualizationBasedSecurity` = 0), run `gpupdate /force`, and restart. With **UEFI lock** you must also delete the UEFI variables with `bcdedit` and `SecConfig.efi` and confirm at boot. That's why lock is used only in production.

---

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| `VirtualizationBasedSecurityStatus` = 1, `SecurityServicesRunning` empty | Hypervisor not available in the VM | Expose virtualization extensions (VM off), Gen 2, Secure Boot on |
| Apps that need NTLMv1, CredSSP saved creds or unconstrained delegation break | Credential Guard blocks them by design | Move those apps to Kerberos with constrained delegation; exempt the servers |
| Can't turn it off | Enabled **with UEFI lock** | Remove the policy, then use the documented `SecConfig.efi` procedure |

## Exam notes
- Credential Guard = VBS + **LSAIso**; protects NTLM hashes and Kerberos TGTs/secrets of **domain** accounts in memory.
- Requirements: UEFI, Secure Boot, virtualization extensions + SLAT; TPM recommended.
- GPO: **System > Device Guard > Turn On Virtualization Based Security**; *with* vs *without UEFI lock*.
- Registry: `LsaCfgFlags` (1 lock, 2 no lock); `EnableVirtualizationBasedSecurity`.
- Verify: `Win32_DeviceGuard.SecurityServicesRunning` contains 1; `LsaIso.exe` running; msinfo32.
- Not for DCs. Doesn't protect local SAM accounts.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-cg
```
