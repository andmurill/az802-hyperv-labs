# AZ-802 Active Directory: step-by-step lab guide

> **Prefer to read or print it?** The whole guide is also one PDF with a table of contents and bookmarks: [AD-Lab-Guide.pdf](../AD-Lab-Guide.pdf).

This guide follows the AD DS parts of the AZ-802 skills outline, one chapter per objective. Every chapter has the same structure:

1. **Objective:** the exact skill from the exam outline.
2. **Concepts:** the technical background, i.e. what the feature does and why it behaves that way. This is what the exam tests.
3. **Lab setup:** which VMs are used, and a checkpoint so the whole chapter can be undone.
4. **Tasks:** each one done **in the GUI** and **in PowerShell**, with what you should see.
5. **Verify:** commands that prove the result.
6. **Troubleshoot:** how it breaks, which events and tools show it, and how to fix it.
7. **Exam notes:** the facts and traps worth remembering.
8. **Clean up:** back to the checkpoint.

Build the lab first (`.\Deploy-Lab.ps1 -Lab AD` from the repo root). All accounts use the lab password `M!crosoft`. GUI steps are done on the VM named in the task: use `vmconnect localhost <VM>`, or the RSAT tools on **ADLAB-SRV01**.

## Chapters

| # | Objective (AZ-802 skills outline) | Chapter | Status |
| --- | --- | --- | --- |
| **Deploy and manage AD DS domain controllers** | | | |
| 1.1 | Deploy and manage domain controllers locally | [01-domain-controllers.md](01-domain-controllers.md) | **ready** |
| 1.2 | Deploy Read-Only Domain Controllers (RODCs) | [02-rodc.md](02-rodc.md) | **ready** |
| 1.3 | Manage account security on an RODC | [02-rodc.md](02-rodc.md) | **ready** |
| 1.4 | Manage and troubleshoot FSMO roles | [03-fsmo-roles.md](03-fsmo-roles.md) | **ready** |
| **Multi-site, multi-domain and multi-forest** | | | |
| 2.1 | Configure domain and forest trust relationships | [04-trusts.md](04-trusts.md) | **ready** |
| 2.2 | Configure and manage AD DS sites | [05-sites.md](05-sites.md) | **ready** |
| 2.3 | Configure and manage AD DS replication | [06-replication.md](06-replication.md) | **ready** |
| **AD DS security principals** | | | |
| 3.1 | Create and manage users and groups (incl. multi-domain/forest) | [07-users-groups.md](07-users-groups.md) | **ready** |
| 3.2 | Select and manage service accounts | [08-service-accounts.md](08-service-accounts.md) | **ready** |
| **Group Policy** | | | |
| 4.1 | Implement Group Policy | [09-group-policy.md](09-group-policy.md) | **ready** |
| 4.2 | Implement Group Policy preferences | [10-gp-preferences.md](10-gp-preferences.md) | **ready** |
| **Secure Windows Server and AD DS** | | | |
| 5.1 | Credential Guard | [11-credential-guard.md](11-credential-guard.md) | **ready** |
| 5.2 | Windows LAPS | [12-laps.md](12-laps.md) | **ready** |
| 5.3 | Password policies and fine-grained password policies | [13-password-policies.md](13-password-policies.md) | **ready** |
| 5.4 | Protected Users, account options, built-in admin groups | [14-privileged-accounts.md](14-privileged-accounts.md) | **ready** |
| 5.5 | Harden and restrict access to domain controllers | [15-dc-hardening.md](15-dc-hardening.md) | **ready** |
| 5.6 | Manage AD delegation | [16-delegation.md](16-delegation.md) | **ready** |
| 5.7 | Authentication protocols and methods | [17-authentication.md](17-authentication.md) | **ready** |
| **Troubleshoot Active Directory** | | | |
| 6.1 | Restore objects from the AD Recycle Bin | [18-recycle-bin.md](18-recycle-bin.md) | **ready** |
| 6.2 | Recover the AD database by using DSRM | [19-dsrm-restore.md](19-dsrm-restore.md) | **ready** |
| 6.3 | Recover SYSVOL | [20-sysvol-recovery.md](20-sysvol-recovery.md) | **ready** |
| 6.4 | Troubleshoot AD replication and on-premises AD | [21-troubleshoot-ad.md](21-troubleshoot-ad.md) | **ready** |
| 6.5 | Troubleshoot Kerberos and authentication | [22-kerberos.md](22-kerberos.md) | **ready** |
| 6.6 | Troubleshoot secure channel and computer account trust | [23-secure-channel.md](23-secure-channel.md) | **ready** |

Not covered here (they need Azure): domain controllers in Azure, Microsoft Entra Connect / Cloud Sync, and Microsoft Entra Password Protection.

> GUI paths and cmdlets were written for Windows Server 2022 and are validated in this lab. If a label differs on your build, open an issue with a screenshot.
