# 3.2 Select and manage service accounts

**Objective (AZ-802):** *Select and manage service accounts*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 40 minutes

---

## Concepts

Services need an identity. The options, from weakest to best for domain services:

| Account | Password | Scope | Use when |
| --- | --- | --- | --- |
| **LocalSystem / LocalService / NetworkService** | None (built-in) | One machine; on the network it appears as the computer account (`DOMAIN\SERVER$`) | Windows services; simple apps on one server |
| **Virtual account** (`NT SERVICE\<ServiceName>`) | Managed by Windows | One machine | Per-service identity on one server (the default for IIS app pools and SQL on one box) |
| **Domain user account** | Set and rotated by people (often "never expires") | Anywhere | Legacy apps only. Kerberoasting target if it has an SPN |
| **Standalone MSA (sMSA)** | Automatic, 30 days | **One** computer | One service on one server |
| **Group MSA (gMSA)** | Automatic (120-character random), retrieved by allowed hosts | **Many** computers | Services on several servers: farms, clusters, scheduled tasks |
| **Delegated MSA (dMSA)** | Automatic, bound to the machine identity | Windows Server **2025** | Migrating legacy service accounts (not available in this 2022 lab) |

### How a gMSA works
- **KDS root key.** The Key Distribution Service on Server 2012+ DCs computes gMSA passwords from a KDS root key, created once per forest with `Add-KdsRootKey`.
- **Effective time.** The key becomes effective 10 hours after creation, so every DC has it. In a lab you can backdate it.
- **Who may retrieve the password.** `PrincipalsAllowedToRetrieveManagedPassword` lists the computers (or a group of computers) that can fetch the current password from a DC and run services with it. Nobody ever types it.
- **Rotation** follows `ManagedPasswordIntervalInDays` (default 30). Services pick up the new password automatically.
- **SPNs** can be set on the gMSA, so Kerberos works for the service.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-gmsa
```

---

## Task 1: KDS root key

```powershell
Get-KdsRootKey                                              # empty in a new forest
Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10))    # LAB ONLY: usable immediately
# production: Add-KdsRootKey -EffectiveImmediately  (still waits 10 h for replication)
Test-KdsRootKey -KeyId (Get-KdsRootKey).KeyId
```
**Why 10 hours:** so every DC in the forest has the key before any host asks for a password.

---

## Task 2: Create a gMSA for ADLAB-SRV01

### PowerShell (there is no GUI wizard; ADAC shows the result)
```powershell
New-ADGroup gMSA-Hosts-App -GroupScope Global -Path 'OU=LabComputers,DC=adlab,DC=local'
Add-ADGroupMember gMSA-Hosts-App -Members (Get-ADComputer ADLAB-SRV01)
New-ADServiceAccount gmsa-app -DNSHostName gmsa-app.adlab.local `
    -PrincipalsAllowedToRetrieveManagedPassword gMSA-Hosts-App `
    -ManagedPasswordIntervalInDays 30
Get-ADServiceAccount gmsa-app -Properties * | Select-Object Name, PrincipalsAllowedToRetrieveManagedPassword, ManagedPasswordIntervalInDays
```
In **ADAC** or **ADUC**, the account sits in the **Managed Service Accounts** container.

**Why a group:** add more hosts later without touching the gMSA. The host must get a new Kerberos ticket to see its new group membership: reboot it, or run `klist -li 0x3e7 purge` as SYSTEM.

---

## Task 3: Install and use it on ADLAB-SRV01

```powershell
# on ADLAB-SRV01 (RSAT AD module installed)
klist -li 0x3e7 purge                    # computer ticket refresh after joining gMSA-Hosts-App
Install-ADServiceAccount gmsa-app
Test-ADServiceAccount gmsa-app           # True = this host can retrieve the password
```
Use it with a **scheduled task** (any account type works with tasks):
```powershell
$action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-Command "whoami | Out-File C:\gmsa.txt"'
$princ   = New-ScheduledTaskPrincipal -UserId 'ADLAB\gmsa-app$' -LogonType Password
Register-ScheduledTask GmsaTest -Action $action -Principal $princ
Start-ScheduledTask GmsaTest; Start-Sleep 5; Get-Content C:\gmsa.txt      # adlab\gmsa-app$
```
**GUI:** **Services.msc > a service > Properties > Log On > This account**, enter `ADLAB\gmsa-app$` and leave the password **empty**. Windows grants *Log on as a service* automatically.

---

## Task 4: SPN and Kerberos for the service
```powershell
setspn -S HTTP/app.adlab.local ADLAB\gmsa-app$
setspn -L ADLAB\gmsa-app$
setspn -X                                # duplicate SPNs break Kerberos (KRB_AP_ERR_MODIFIED)
```

---

## Task 5: Standalone MSA (compare)
```powershell
New-ADServiceAccount smsa-web -RestrictToSingleComputer
Add-ADComputerServiceAccount -Identity ADLAB-SRV01 -ServiceAccount smsa-web
# on ADLAB-SRV01:
Install-ADServiceAccount smsa-web; Test-ADServiceAccount smsa-web
```
An sMSA can't be used on a second server. That is the main reason gMSA replaced it.

---

## Verify
```powershell
Test-ADServiceAccount gmsa-app                       # on ADLAB-SRV01
Get-ADServiceAccount gmsa-app -Properties PasswordLastSet, msDS-ManagedPasswordInterval
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| `New-ADServiceAccount`: *"Key does not exist"* | No KDS root key, or it isn't effective yet | `Get-KdsRootKey`; wait 10 h or backdate it in the lab |
| `Test-ADServiceAccount` returns False | Host isn't allowed, or its ticket doesn't show the new group | Check `PrincipalsAllowedToRetrieveManagedPassword`; purge the computer's tickets or reboot |
| Service won't start: logon failure | Missing *Log on as a service* right or the trailing `$` | Use `DOMAIN\name$`, empty password; check the GPO user rights |
| Kerberos errors for the service | Missing or duplicate SPN | `setspn -L`, `setspn -X` |

## Exam notes
- gMSA: multiple hosts, automatic password; needs a **KDS root key** (`Add-KdsRootKey`, effective after 10 h); `PrincipalsAllowedToRetrieveManagedPassword`.
- sMSA: one host (`-RestrictToSingleComputer`, `Add-ADComputerServiceAccount`).
- `Install-ADServiceAccount` / `Test-ADServiceAccount` run **on the host**.
- Account name ends with `$`; the password is left empty in the Services console.
- Virtual accounts for single-server services; dMSA is new in Server 2025.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-gmsa
```
