# 4.2 Implement Group Policy preferences

**Objective (AZ-802):** *Implement Group Policy preferences*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 40 minutes

---

## Concepts

**Group Policy Preferences (GPP)** live under **Computer/User Configuration > Preferences** in the GPO editor. They configure things policies can't: drive maps, files, folders, registry values anywhere, local users and groups, shortcuts, printers, scheduled tasks, services, power options and environment variables.

| | Policies | Preferences |
| --- | --- | --- |
| Where they write | Policy registry keys (`...\Policies\...`) | Normal locations, the same as a user's own setting |
| When the GPO no longer applies | Setting is removed (no tattooing) | Setting **stays** (tattooed), unless *Remove this item when it is no longer applied* is ticked |
| Can the user change it | No (greyed out) | Yes, until the next refresh re-applies it (unless *Apply once*) |
| Targeting | Security/WMI filter for the whole GPO | **Item-level targeting** per item (group, OU, IP range, OS, registry, WMI and more) |

**Actions** per item:
- **Create:** only if it doesn't exist.
- **Replace:** delete and re-create every time.
- **Update** (default for most items): create if missing, otherwise change only the configured fields.
- **Delete:** remove the item.

**Security note:** never store passwords in preferences. The old *cpassword* field was encrypted with a publicly known key (MS14-025), and the password fields have been disabled since then. For local admin passwords use Windows LAPS (chapter 12).

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-gpp
New-GPO U-Lab-Prefs | New-GPLink -Target 'OU=LabUsers,DC=adlab,DC=local'
New-GPO C-Lab-Prefs | New-GPLink -Target 'OU=LabComputers,DC=adlab,DC=local'
Invoke-Command -ComputerName ADLAB-SRV01 { New-Item C:\Public -ItemType Directory -Force | Out-Null; New-SmbShare -Name Public -Path C:\Public -FullAccess 'ADLAB\Domain Users' }
```

---

## Task 1: Drive map with item-level targeting (user)

### GUI
1. Edit **U-Lab-Prefs > User Configuration > Preferences > Windows Settings > Drive Maps > New > Mapped Drive**.
2. Action **Update**, Location `\\ADLAB-SRV01\Public`, Drive letter **P:**, Label `Public`.
3. **Common** tab: tick *Run in logged-on user's security context* and **Item-level targeting > Targeting**, then **New Item > Security Group** = `ADLAB\LabAdmins`.
4. Sign in to ADLAB-SRV01 as `tadmin` (member of LabAdmins): **P:** is mapped. As `tuser` it isn't.

There's no native cmdlet for drive maps; they're stored in `Drives.xml` in the GPO's SYSVOL folder (`...\{GUID}\User\Preferences\Drives\Drives.xml`). Look at it to understand the format.

---

## Task 2: Local group membership (computer)

The modern replacement for *Restricted Groups*. It adds or removes members without wiping the group.

1. Edit **C-Lab-Prefs > Computer Configuration > Preferences > Control Panel Settings > Local Users and Groups > New > Local Group**.
2. Action **Update**, Group name **Administrators (built-in)**, **Add** `ADLAB\LabAdmins`. Optionally tick *Delete all member users/groups* (careful: that does wipe the group).
3. `gpupdate /force` on ADLAB-SRV01, then `net localgroup administrators` lists `ADLAB\LabAdmins`.

**Why prefer this over Restricted Groups:** Restricted Groups *replaces* the membership on every refresh. The GPP *Update* action only adds.

---

## Task 3: Registry item (scriptable)
```powershell
Set-GPPrefRegistryValue -Name C-Lab-Prefs -Context Computer -Action Update `
    -Key 'HKLM\Software\Lab' -ValueName Owner -Type String -Value 'AZ802'
Get-GPPrefRegistryValue -Name C-Lab-Prefs -Context Computer -Key 'HKLM\Software\Lab'
```
On ADLAB-SRV01 after `gpupdate /force`: `Get-ItemProperty HKLM:\Software\Lab`.

**Tattoo test:** unlink `C-Lab-Prefs` and run `gpupdate /force`. The value **stays**. Re-link it, tick *Remove this item when it is no longer applied* on the item's **Common** tab (this forces the action to *Replace*), unlink again, and the value is removed.

---

## Task 4: Other common items (try at least two)
- **Files:** copy `\\ADLAB-SRV01\Public\readme.txt` to `C:\Lab\readme.txt`.
- **Folders:** create `C:\Lab\Logs`.
- **Services:** set *Print Spooler* to Disabled on member servers.
- **Shortcuts:** a desktop shortcut to `\\ADLAB-SRV01\Public`.
- **Scheduled Tasks (At least Windows 7):** a task running as `NT AUTHORITY\System`.
- **Environment:** a variable `LABNAME=AZ802`.

---

## Verify
```powershell
gpresult /r /scope user          # applied GPOs for the user
gpresult /h C:\gpp.html /f       # Preferences appear under "Group Policy Preferences" with each item's result
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Drive map missing | Targeting doesn't match, or the item uses the wrong context | Check item-level targeting; *Run in logged-on user's security context* for drive maps |
| Setting keeps coming back after the user changes it | Action *Update/Replace* re-applies on every refresh | Use *Apply once and do not reapply* if that's intended |
| Setting stays after removing the GPO | Preferences tattoo | Tick *Remove this item when it is no longer applied* before removing the GPO |
| Item errors | Client-side extension issue | Event log **Application**, source *Group Policy <item type>*; GPP tracing via the GPO setting *Logging and tracing* |

## Exam notes
- Preferences tattoo; policies don't. Users can change preference values unless they're re-applied.
- Actions: **Create, Replace, Update, Delete**. *Remove when no longer applied* = Replace + cleanup.
- **Item-level targeting** gives per-item filters, finer than security or WMI filtering of a whole GPO.
- Local Users and Groups preference vs Restricted Groups (add vs replace membership).
- Never store passwords in GPP (MS14-025); use Windows LAPS.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-gpp
```
