# 5.3 Configure password policies (and fine-grained password policies)

**Objective (AZ-802):** Secure AD DS > *Configure password policies*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 35 minutes

---

## Concepts

- **Domain password policy:** password history, maximum and minimum age, minimum length, complexity, reversible encryption, plus **account lockout** (threshold, duration, reset counter after) and **Kerberos policy**.
  - **There is one per domain.** It comes from the GPO linked at the **domain** root with the highest precedence, normally the *Default Domain Policy*.
  - Password policy in GPOs linked to **OUs** does **not** affect domain accounts. It only changes the **local** SAM accounts of the computers in that OU.
- **Fine-grained password policies (FGPP)** let different users have different rules (for example 15+ characters for admins). They're stored as **Password Settings Objects (PSO)** in `CN=Password Settings Container,CN=System,<domain>`.
  - Applied to **users** or **global security groups**. **Not OUs**: use a shadow group that mirrors the OU.
  - **Precedence:** lower number wins. A PSO linked **directly to the user** beats any PSO linked through a group.
  - Users with no PSO get the domain policy.
  - Needs domain functional level 2008 or later. Managed in **ADAC** (Password Settings Container) or PowerShell.
- **Complexity** means 3 of the 4 character categories, and not containing the user's account name or full name.
- **Lockout trade-off:** a low threshold helps against online guessing but lets attackers lock users out (denial of service). Modern guidance is a threshold around 10, combined with long passwords or passphrases and banned-password lists (Entra Password Protection).

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-pwd
```

---

## Task 1: Look at the domain policy

### GUI
**GPMC > Default Domain Policy > Edit > Computer Configuration > Policies > Windows Settings > Security Settings > Account Policies** (Password Policy, Account Lockout Policy, Kerberos Policy).

### PowerShell
```powershell
Get-ADDefaultDomainPasswordPolicy
net accounts /domain
```

---

## Task 2: Change the domain policy
```powershell
Set-ADDefaultDomainPasswordPolicy -Identity adlab.local -MinPasswordLength 12 -LockoutThreshold 10 `
    -LockoutDuration 00:15:00 -LockoutObservationWindow 00:15:00 -PasswordHistoryCount 24
Get-ADDefaultDomainPasswordPolicy
```
**Why this works:** `Set-ADDefaultDomainPasswordPolicy` writes the same domain attributes that the Default Domain Policy sets, so check that the GPO and the attributes agree. The DCs read the policy from the domain-linked GPO at refresh (every 5 minutes on DCs).

**OU trap:** link a GPO with *Minimum password length = 20* to `LabUsers`. `Get-ADUserResultantPasswordPolicy tuser` is unchanged: OU-linked password policies don't apply to domain accounts.

---

## Task 3: Create fine-grained password policies

### GUI (ADAC)
1. **Active Directory Administrative Center > adlab (local) > System > Password Settings Container > New > Password Settings**.
2. Name `PSO-Admins`, **Precedence 10**, minimum length 15, complexity on, lockout threshold 3, maximum age 30 days.
3. **Directly Applies To > Add** `LabAdmins`.
4. Create `PSO-ServiceAccounts`: precedence 20, minimum length 25, untick *Enforce maximum password age*, and apply it to a test user (for example `tuser2`).

### PowerShell
```powershell
New-ADFineGrainedPasswordPolicy PSO-Admins -Precedence 10 -MinPasswordLength 15 -ComplexityEnabled $true `
    -LockoutThreshold 3 -LockoutDuration 00:30:00 -LockoutObservationWindow 00:30:00 `
    -MaxPasswordAge 30.00:00:00 -MinPasswordAge 1.00:00:00 -PasswordHistoryCount 24 -ReversibleEncryptionEnabled $false
Add-ADFineGrainedPasswordPolicySubject PSO-Admins -Subjects LabAdmins
New-ADFineGrainedPasswordPolicy PSO-Strict -Precedence 5 -MinPasswordLength 20 -ComplexityEnabled $true -MaxPasswordAge 60.00:00:00
```

---

## Task 4: Resultant policy and precedence
```powershell
Get-ADUserResultantPasswordPolicy tadmin        # PSO-Admins (via LabAdmins)
Get-ADUserResultantPasswordPolicy tuser         # empty = domain policy
Add-ADFineGrainedPasswordPolicySubject PSO-Strict -Subjects tadmin
Get-ADUserResultantPasswordPolicy tadmin        # PSO-Strict (precedence 5 < 10)
Get-ADUser tadmin -Properties msDS-ResultantPSO | Select-Object msDS-ResultantPSO
```
GUI: **ADAC > tadmin > Password Settings**, or **View resultant password settings** in the task pane.

**Test:** `Set-ADAccountPassword tadmin -Reset -NewPassword (ConvertTo-SecureString 'Short1!pass' -AsPlainText -Force)` fails: *"does not meet the length, complexity, or history requirement"*.

---

## Task 5: Lockout and unlock
1. Sign in to ADLAB-SRV01 as `ADLAB\tadmin` with a wrong password 3 times.
2. `Search-ADAccount -LockedOut` lists tadmin, and `Get-ADUser tadmin -Properties LockedOut,BadLogonCount,LastBadPasswordAttempt` shows the details.
3. Find **where** the lockout happened: event **4740** on the **PDC emulator** (*A user account was locked out*, with the caller computer name).
4. `Unlock-ADAccount tadmin`.

```powershell
Get-WinEvent -ComputerName ADLAB-DC01 -FilterHashtable @{ LogName = 'Security'; Id = 4740 } -MaxEvents 5 | Format-List TimeCreated, Message
```

---

## Verify
```powershell
Get-ADFineGrainedPasswordPolicy -Filter * | Select-Object Name, Precedence, MinPasswordLength, AppliesTo
Get-ADUserResultantPasswordPolicy tadmin
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| OU GPO password settings ignored | Domain accounts take policy only from the domain level | Use an FGPP for that group |
| PSO not applied | Linked to an OU or a universal/domain local group | Link to users or **global** security groups |
| Wrong PSO wins | Precedence or a direct link | Lowest precedence wins; a direct user link beats a group |
| Lockouts keep coming back | A device or service with an old password | Event 4740 on the PDC (caller computer); check mapped drives, services, phones |

## Exam notes
- One domain password policy (domain-linked GPO). OU-linked password policies affect local accounts only.
- FGPP / PSO: users and **global** groups, **lowest precedence wins**, direct link beats group, created in ADAC or `New-ADFineGrainedPasswordPolicy`.
- `Get-ADUserResultantPasswordPolicy`, `msDS-ResultantPSO`.
- Lockout events: **4740** on the **PDC emulator**; 4625 failed logon on the DC or member.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-pwd
```
