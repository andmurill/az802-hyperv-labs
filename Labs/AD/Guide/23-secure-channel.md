# 6.6 Troubleshoot secure channel and computer account trust issues

**Objective (AZ-802):** Troubleshoot Active Directory > *Troubleshoot secure channel and computer account trust issues*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 40 minutes

---

## Concepts

- **What the secure channel is.** Every domain member has a **computer account** (`ADLAB-SRV01$`) with a password known to both the computer (in the LSA secret `$MACHINE.ACC`) and AD. **Netlogon** uses it to build an authenticated, encrypted channel with a DC. Through it the member validates logons (NTLM pass-through) and authenticates itself (its Kerberos TGT is based on the same password).
- **Password rotation.** The **member** changes its machine password every **30 days** by default (`MaximumPasswordAge` under the Netlogon parameters). AD keeps the current and the previous one.
- **How it breaks:**
  - **restoring a VM or checkpoint** older than two password changes (the classic lab and VDI problem);
  - **resetting the computer account** in AD;
  - two machines cloned with the same name;
  - deleting and re-creating the account;
  - long offline periods with policy changes.
- **Symptom:** *"The trust relationship between this workstation and the primary domain failed"* at logon. Event **NETLOGON 3210** (*failed to authenticate with the DC*) or **5722** on the DC.
- **Fix without rejoining:** if a local or cached admin can sign in, reset the password on both sides:
  - `Test-ComputerSecureChannel -Repair -Credential <domain admin>`
  - `Reset-ComputerMachinePassword -Server <DC> -Credential <domain admin>`
  - `netdom resetpwd /s:<DC> /ud:<user> /pd:*`
  - `nltest /sc_reset:<domain>` (re-binds to a DC; doesn't change the password)

  Rejoining (unjoin + join) also works, but needs restarts. If the computer object is deleted and re-created, it also loses its group memberships, delegations and LAPS history, so the in-place reset is preferred.
- **Trust secure channels** between domains work the same way, with trust passwords (chapter 04): `nltest /sc_verify:<other domain>` on a DC, `netdom trust /reset`.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-sc
```

---

## Task 1: Check a healthy secure channel
On ADLAB-SRV01:
```powershell
nltest /sc_verify:adlab.local          # "Trusted DC Connection Status ... NERR_Success"
nltest /sc_query:adlab.local           # which DC holds the channel
Test-ComputerSecureChannel -Verbose    # True (run in a normal session on the machine)
Get-ADComputer ADLAB-SRV01 -Properties PasswordLastSet | Select-Object PasswordLastSet
```

---

## Task 2: Break it by resetting the computer account (AD side)

### GUI
**ADUC > LabComputers > right-click ADLAB-SRV01 > Reset Account**.

### PowerShell
```powershell
Get-ADComputer ADLAB-SRV01 | Set-ADAccountPassword -Reset -NewPassword (ConvertTo-SecureString 'Br0ken-Channel!2026' -AsPlainText -Force)
```

**Observe on ADLAB-SRV01:**
- `nltest /sc_verify:adlab.local` fails (*ERROR_ACCESS_DENIED* or *ERROR_NO_LOGON_SERVERS*);
- domain logons fail with the trust relationship error;
- System log NETLOGON **3210**.

---

## Task 3: Repair without rejoining
Sign in to ADLAB-SRV01 with a local admin account or cached domain credentials (or use PowerShell Direct from the host with `.\Administrator` and the LAPS or local password):
```powershell
Test-ComputerSecureChannel -Repair -Credential (Get-Credential ADLAB\Administrator)
# alternatives
Reset-ComputerMachinePassword -Server ADLAB-DC01 -Credential (Get-Credential ADLAB\Administrator)
netdom resetpwd /s:ADLAB-DC01 /ud:ADLAB\Administrator /pd:*
```
Then `nltest /sc_verify:adlab.local` returns NERR_Success, and domain logon works again **without** a restart.

---

## Task 4: Break it the "old checkpoint" way
1. On the host, checkpoint **only** ADLAB-SRV01: `Checkpoint-VM ADLAB-SRV01 -SnapshotName sc-old`.
2. On ADLAB-SRV01, force two machine password changes: run `Reset-ComputerMachinePassword -Server ADLAB-DC01` twice, a minute apart.
3. Restore just ADLAB-SRV01: `Restore-VMSnapshot -VMName ADLAB-SRV01 -Name sc-old -Confirm:$false; Start-VM ADLAB-SRV01`.
4. The restored VM has a password AD no longer accepts (neither current nor previous), so the secure channel is broken.
5. Repair it as in task 3.

**Why the lab tools always restore every VM together:** `Reset-Lab.ps1` restores the DCs and members to the same point, so the passwords match.

---

## Task 5: Prevention and related settings
- **Don't disable** machine password changes (`DisablePasswordChange`) except for special cases (some VDI or non-persistent images use it with care).
- For golden images: **sysprep** before cloning, and never clone a joined machine.
- `Domain member: Maximum machine account password age` (GPO Security Options) defaults to 30 days.
- Stale computer accounts: `Search-ADAccount -ComputersOnly -AccountInactive -TimeSpan 90.00:00:00`.

---

## Verify
```powershell
nltest /sc_verify:adlab.local
Test-ComputerSecureChannel
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| *"The trust relationship between this workstation and the primary domain failed"* | Machine password out of sync | `Test-ComputerSecureChannel -Repair` / `Reset-ComputerMachinePassword` |
| `sc_verify` fails only towards one DC | Replication delay of the new password | Wait or force replication; `nltest /sc_reset:adlab.local\ADLAB-DC01` |
| `Test-ComputerSecureChannel` says False remotely but logons work | Run over PowerShell Direct/remote session | Use `nltest /sc_verify` |
| Two machines keep breaking each other | Same computer name (cloned) | Sysprep, rename one, rejoin |

## Exam notes
- Machine password: changed by the **member** every 30 days; AD keeps current + previous.
- Break: computer account reset, VM/checkpoint restore older than 2 changes, cloning.
- Repair without rejoining: `Test-ComputerSecureChannel -Repair`, `Reset-ComputerMachinePassword`, `netdom resetpwd`.
- Check: `nltest /sc_verify`, `/sc_query`, `/sc_reset`; event **NETLOGON 3210/5722**.
- ADUC **Reset Account** breaks the channel on purpose.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-sc
```
