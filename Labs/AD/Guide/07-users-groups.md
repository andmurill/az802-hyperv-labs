# 3.1 Create and manage AD DS users and groups (single, multi-domain and multi-forest)

**Objectives (AZ-802):** *Create and manage AD DS users and groups*; *Manage users and groups in multi-domain or multi-forest environments*

**VMs:** ADLAB-DC01, EMEA-DC01, PARTNER-DC01, ADLAB-SRV01  **Time:** about 60 minutes

---

## Concepts

### Group scope (who can be a member, and where the group can be used)

| Scope | Can contain | Can be used (granted rights) in | Replicated to GC |
| --- | --- | --- | --- |
| **Domain local** | Users, computers, global and universal groups **from any trusted domain or forest**, other domain local groups from its own domain | **Its own domain only** | Name only |
| **Global** | Users, computers and global groups **from its own domain** | Any domain in the forest and trusting forests | Name only |
| **Universal** | Users, computers, global and universal groups **from any domain in the forest** | Any domain in the forest | **With membership** |

**Group type:** *Security* (can be granted permissions, appears in the access token) vs *Distribution* (email only).

### AGDLP / AGUDLP
**A**ccounts go into **G**lobal groups (by role), global groups go into **D**omain **L**ocal groups (by resource), and **P**ermissions go to the domain local group. Across domains of one forest, a **U**niversal group can sit in between (AGUDLP).

- **Why:** the domain local group stays next to the resource, and role membership is managed once.
- **Why universal is used sparingly:** every membership change replicates forest-wide through the GCs.

### Scope conversion rules
- Global → universal: only if the group isn't a member of another global group.
- Domain local → universal: only if it contains no other domain local groups.
- Universal → global or domain local: only if the membership allows the target scope.

### Other user and group facts
- **UPN** (`user@adlab.local`) vs **sAMAccountName** (`ADLAB\user`). UPN suffixes are added at the forest level.
- **Primary group:** *Domain Users*. It doesn't appear in the user's memberOf attribute.
- **Foreign security principals:** members from another forest appear in `CN=ForeignSecurityPrincipals`.
- **Token size:** many group memberships, including nested ones, can exceed the Kerberos token size (`MaxTokenSize`), and authentication then fails.
- **AD Administrative Center (ADAC)** shows the PowerShell it runs in the **PowerShell History** pane at the bottom: a good way to learn the cmdlets.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-users
```

---

## Task 1: Create users

### GUI
- **ADUC > LabUsers > New > User**: name `jdoe`, UPN `jdoe@adlab.local`, password, untick *User must change password*. Then **Properties**: Account options, logon hours, *Log On To*.
- **ADAC > adlab.local > LabUsers > New > User**: the same, plus a **Protect from accidental deletion** check box. Open **PowerShell History** to see the command it ran.
- **Templates:** create `_template-sales` (disabled), then right-click **Copy** to create new users with the same groups and settings.

### PowerShell
```powershell
$pw = Read-Host -AsSecureString 'Password'
New-ADUser -Name jdoe -GivenName John -Surname Doe -SamAccountName jdoe -UserPrincipalName jdoe@adlab.local `
    -Path 'OU=LabUsers,DC=adlab,DC=local' -AccountPassword $pw -Enabled $true -Department Sales

# bulk from CSV (Name,Department)
@'
Name,Department
anna,Sales
ben,Sales
carla,IT
'@ | ConvertFrom-Csv | ForEach-Object {
    New-ADUser -Name $_.Name -SamAccountName $_.Name -UserPrincipalName "$($_.Name)@adlab.local" -Department $_.Department `
        -Path 'OU=LabUsers,DC=adlab,DC=local' -AccountPassword $pw -Enabled $true
}
Get-ADUser -Filter 'Department -eq "Sales"' -Properties Department | Select-Object Name, Department
```

---

## Task 2: Day-to-day user management
```powershell
Set-ADUser jdoe -Title 'Sales Lead' -Office HQ
Set-ADAccountPassword jdoe -Reset -NewPassword $pw; Set-ADUser jdoe -ChangePasswordAtLogon $true
Disable-ADAccount jdoe; Enable-ADAccount jdoe
Unlock-ADAccount jdoe
Search-ADAccount -LockedOut; Search-ADAccount -AccountDisabled; Search-ADAccount -AccountInactive -TimeSpan 90.00:00:00
Search-ADAccount -PasswordNeverExpires | Select-Object Name
Move-ADObject (Get-ADUser jdoe).DistinguishedName -TargetPath 'OU=Branch,DC=adlab,DC=local'
```
GUI: **ADUC > right-click user > Reset Password / Disable Account / Move**. **ADAC > Global Search** finds objects across the domain.

---

## Task 3: Groups and AGDLP inside one domain

```powershell
New-ADGroup G-Sales -GroupScope Global -GroupCategory Security -Path 'OU=LabUsers,DC=adlab,DC=local'
New-ADGroup DL-SalesShare-Modify -GroupScope DomainLocal -Path 'OU=LabUsers,DC=adlab,DC=local'
Add-ADGroupMember G-Sales -Members anna, ben
Add-ADGroupMember DL-SalesShare-Modify -Members G-Sales
Get-ADGroupMember DL-SalesShare-Modify -Recursive | Select-Object Name
Get-ADPrincipalGroupMembership anna | Select-Object Name
```
Grant `DL-SalesShare-Modify` **Modify** on a folder share on ADLAB-SRV01 and test as `anna`. Remember that a user must sign in again (or run `klist purge`) to get a new token after a group change.

---

## Task 4: Multi-domain (AGUDLP across emea.adlab.local)

1. `EMEA\EMEA-Sales` (global, child domain) is the role group.
2. In adlab.local, create a **universal** group `U-AllSales` and add `EMEA\EMEA-Sales` and `ADLAB\G-Sales`.
3. Add `U-AllSales` to `DL-SalesShare-Modify`.

```powershell
New-ADGroup U-AllSales -GroupScope Universal -Path 'OU=LabUsers,DC=adlab,DC=local'
Add-ADGroupMember U-AllSales -Members G-Sales, (Get-ADGroup EMEA-Sales -Server emea.adlab.local)
Add-ADGroupMember DL-SalesShare-Modify -Members U-AllSales
Get-ADGroup U-AllSales -Server ADLAB-DC01:3268 -Properties member     # GC holds universal membership
```
**Try the wrong way:** add `EMEA\emeauser1` directly to the *global* group `G-Sales`. It fails, because global groups only accept members of their own domain.

---

## Task 5: Multi-forest
After the forest trust (chapter 04), only **domain local** groups can hold `ADPARTNER` principals:
```powershell
Add-ADGroupMember DL-SalesShare-Modify -Members (Get-ADGroup Partner-Consultants -Server adpartner.local)
Get-ADObject -SearchBase 'CN=ForeignSecurityPrincipals,DC=adlab,DC=local' -Filter * -Properties msDS-PrincipalName | Select-Object msDS-PrincipalName
```

---

## Task 6: Scope conversion and group nesting limits
```powershell
Set-ADGroup G-Sales -GroupScope Universal        # works: G-Sales is not a member of another global group
Set-ADGroup G-Sales -GroupScope Global           # works: it only contains users of its own domain
New-ADGroup DL-Inner -GroupScope DomainLocal -Path 'OU=LabUsers,DC=adlab,DC=local'
Add-ADGroupMember DL-SalesShare-Modify -Members DL-Inner
Set-ADGroup DL-SalesShare-Modify -GroupScope Universal   # FAILS: a universal group can't contain a domain local group
Remove-ADGroupMember DL-SalesShare-Modify -Members DL-Inner -Confirm:$false
Set-ADGroup DL-SalesShare-Modify -GroupScope Universal   # now works
```
GUI: **Group > Properties > General > Group scope**. Options that aren't allowed are greyed out.

---

## Verify
```powershell
Get-ADGroupMember DL-SalesShare-Modify -Recursive | Select-Object Name, distinguishedName
whoami /groups          # signed in as anna: the token
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Group membership change has no effect | Token built at logon | Sign out and in again (`klist purge` for Kerberos tickets) |
| Can't add a member from another domain | Wrong group scope | Global groups only accept own-domain members; use universal or domain local |
| Logon fails for users in hundreds of groups | Kerberos token too large | Reduce nesting; check KDC event 31 |
| Cross-forest member shows as a SID only | FSP can't be resolved (trust or DNS problem) | Check the trust (chapter 04) |

## Exam notes
- Domain local = permissions; global = people by role; universal = cross-domain collections (membership is in the GC).
- AGDLP / AGUDLP. Cross-forest members only in domain local groups, as foreign security principals.
- Scope conversion rules (global ↔ universal ↔ domain local).
- ADAC **PowerShell History**, Global Search, and *Protect from accidental deletion*.
- `New/Set/Get-ADUser`, `Search-ADAccount`, `Add-ADGroupMember`, `Get-ADPrincipalGroupMembership`.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-users
```
