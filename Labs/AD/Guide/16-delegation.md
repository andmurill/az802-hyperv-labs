# 5.6 Manage AD delegation

**Objective (AZ-802):** Secure AD DS > *Manage AD delegation*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 40 minutes

---

## Concepts

- **What delegation is.** Granting non-admin groups **specific permissions on specific OUs**. For example, the help desk resets passwords in `Branch` and nothing else. This is how AD follows least privilege instead of making everyone a Domain Admin.
- **Permissions are ACEs** on the OU's security descriptor:
  - set to inherit to **descendant objects of a type** (user, computer, group);
  - can be **generic** (Full Control, Create/Delete child) or **property-specific** (write `telephoneNumber`);
  - or **extended rights** (*Reset Password*, *Change Password*, *Read LAPS password*).
- **Delegation of Control Wizard** (ADUC, right-click an OU) writes these ACEs for common tasks. For custom tasks, use *Create a custom task to delegate*.
- **Best practices:**
  - delegate to **groups**, not users;
  - delegate at the **OU** level, never at the domain root;
  - document everything;
  - remember that delegated rights don't apply to protected admin accounts (AdminSDHolder overwrites their ACLs, chapter 14).
- **Removing delegation** isn't in the wizard. Edit **Security > Advanced** on the OU, or use `dsacls /R`.
- Don't confuse this with **Kerberos delegation** (a service acting on behalf of a user), which is configured on computer or service accounts. That's covered in chapter 17.

Lab state: OU `Branch` holds `branchuser1` and `branchuser2`; group `BranchAdmins` is empty.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-deleg
Add-ADGroupMember BranchAdmins -Members branchuser1
```

---

## Task 1: Delegate password reset with the wizard

### GUI
1. **ADUC > right-click Branch > Delegate Control**.
2. **Users or Groups:** add `BranchAdmins`.
3. **Tasks to Delegate:** tick *Reset user passwords and force password change at next logon*.
4. Finish.
5. Check it: **View > Advanced Features**, then **Branch > Properties > Security > Advanced**. New entries for BranchAdmins apply to *Descendant User objects*.

### Command line
```powershell
dsacls 'OU=Branch,DC=adlab,DC=local' /I:S /G 'ADLAB\BranchAdmins:CA;Reset Password;user'
dsacls 'OU=Branch,DC=adlab,DC=local' /I:S /G 'ADLAB\BranchAdmins:WP;pwdLastSet;user'
dsacls 'OU=Branch,DC=adlab,DC=local' /I:S /G 'ADLAB\BranchAdmins:WP;lockoutTime;user'   # unlock accounts
```

---

## Task 2: Test as the delegated admin
On ADLAB-SRV01 (RSAT), sign in or run as `ADLAB\branchuser1`:
```powershell
Set-ADAccountPassword branchuser2 -Reset -NewPassword (Read-Host -AsSecureString)      # works (OU Branch)
Set-ADAccountPassword tuser -Reset -NewPassword (Read-Host -AsSecureString)            # Access denied (OU LabUsers)
Set-ADUser branchuser2 -Title 'test'                                                   # Access denied (not delegated)
```

---

## Task 3: Custom task: manage computer objects in an OU
GUI wizard: **Create a custom task to delegate > Only the following objects in the folder > Computer objects**, tick *Create selected objects in this folder* and *Delete selected objects in this folder*. **Permissions:** *Full Control* (or specific ones). Target: `LabComputers` for a group `ServerJoiners`.

**Why:** joining computers into a specific OU without Domain Admin. Also look at the domain setting `ms-DS-MachineAccountQuota`, which is 10 by default and lets **any** user join 10 computers. Set it to 0 and delegate instead:
```powershell
Set-ADDomain adlab.local -Replace @{'ms-DS-MachineAccountQuota' = 0}
```

---

## Task 4: Review and remove delegations
```powershell
dsacls 'OU=Branch,DC=adlab,DC=local' | Select-String BranchAdmins
(Get-Acl 'AD:OU=Branch,DC=adlab,DC=local').Access | Where-Object IdentityReference -like '*BranchAdmins' |
    Select-Object ActiveDirectoryRights, ObjectType, InheritedObjectType, InheritanceType
dsacls 'OU=Branch,DC=adlab,DC=local' /R 'ADLAB\BranchAdmins'       # remove all ACEs of that group
```
GUI: **Security > Advanced**, select the entries and click **Remove**.

---

## Task 5: Delegate LAPS and GPO management (links to other chapters)
- LAPS read rights: `Set-LapsADReadPasswordPermission -Identity <OU> -AllowedPrincipals <group>` (chapter 12).
- GPO link rights on an OU: GPMC > OU > **Delegation** tab, *Link GPOs*. GPO edit rights: GPMC > GPO > **Delegation**.
- Create GPOs: add the group to **Group Policy Creator Owners**, or delegate on the **Group Policy Objects** container.

---

## Verify
```powershell
dsacls 'OU=Branch,DC=adlab,DC=local'
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Delegated admin can't reset one specific user | That user is a member of a protected group (AdminSDHolder) | Expected; admin accounts are managed by Tier 0 only |
| Delegation has no effect | Token not refreshed, or the ACE was applied to the wrong object type | Sign in again; check *Applies to* in the advanced security view |
| Can't find who granted what | Delegation not documented | `dsacls`, `Get-Acl AD:`; use groups named after the task (for example `ACL-Branch-PwdReset`) |

## Exam notes
- Delegation of Control Wizard on OUs; delegate to **groups**; inherited to descendant objects of a type.
- Extended rights: **Reset Password**; property writes `pwdLastSet` (force change) and `lockoutTime` (unlock).
- Remove delegations via Security > Advanced or `dsacls /R`; view them with *Advanced Features* on.
- `ms-DS-MachineAccountQuota` (default 10) lets users join computers. Set it to 0 and delegate.
- Protected accounts (adminCount = 1) ignore OU delegations.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-deleg
```
