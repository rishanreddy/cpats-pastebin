# Persistent files: kept across competition resets

`reset_competition.sh` never deletes anything in this folder. Put scripts, notes, and tools here that you want to reuse.

| Path | What it is |
| --- | --- |
| `recon.sh` | Read-only baseline scan. Publish it first on every new image. |
| `lessons-learned.md` | What scored, mistakes to avoid, and patterns that worked. **Read before a new round.** |
| `templates/debian/` | Tested Debian 12 fix + verify scripts from the Nov 2026 round (author: rishanreddy) |
| `templates/teammate-sid1332/` | Audit and fix scripts from the same round (author: sid1332) |
| `past-rounds/` | Full notes from earlier images. History only, not instructions for a new image. |

## `recon.sh`

A read-only baseline scan for a Linux practice image (Mint, Ubuntu, Debian). It prints the scenario README and forensics files, users, sudo rules, password policy, SSH settings, firewall, listening ports, services, packages that deserve a look, pending updates, scheduled tasks, audio and video files, setuid files, and key permissions.

It changes nothing, writes no files, and never prints password hashes, keys, or process command lines (the runner's arguments contain its token). For complete results, start the runner on the VM with `sudo`.

```bash
bash publish.sh --user NAME --source keep/recon.sh --name recon
bash results.sh --user NAME --script FILE.sh --wait 180     # use the file name publish.sh printed
```

The output goes to `outputs/NAME/` and is public, like everything in this repo.

## Using the templates

They are **templates, not ready-to-run scripts**. Each one hard-codes last round's scenario. Before publishing, copy it to a scratch folder and edit:

- the authorized user lists (`authorized=...` or `for user in ...`)
- required services in preflight/verify (`ssh lightdm ccsclient`; on Mint the display manager is usually also `lightdm`, and the scoring client name may differ)
- OS/version checks (`ID=debian`, `VERSION_ID=12`, the `bookworm` codename). Mint/Ubuntu use `ID=linuxmint`/`ubuntu`, different codenames, and `ubuntu.sources`/`.list.d` files
- package names and versions (Chromium vs Firefox, etc.)
- backup dir prefix (`/root/afa-...`)

Then `bash -n` it and publish through `publish.sh`. Every fix still needs approval per AGENTS.md.

| Template | Does |
| --- | --- |
| `debian/debian12-fix-batch1-retry.sh` + `verify-batch1` | Remove users from sudo, SSH `PermitRootLogin no` / `PermitEmptyPasswords no`, LightDM `allow-guest=false` |
| `debian/debian12-restore-security-source.sh` + verify | Restore official Debian sources incl. security, refresh indexes, no upgrades |
| `debian/debian12-fix-accounts-ftp.sh` + verify | `userdel` unauthorized accounts (home kept), disable vsftpd |
| `debian/debian12-fix-ufw-only.sh` + verify | Install/enable UFW with SSH allowed first |
| `debian/debian12-chromium-backup.sh`, `fix-chromium-only`, `verify-chromium-policy` | Back up old .debs via isolated snapshot indexes, back up profiles, targeted Chromium upgrade |
| `debian/debian12-fix-pam-hardening.sh` + `verify-pam-aging` | pwquality + pwhistory via pam-auth-update, remove nullok |
| `debian/debian12-fix-password-aging.sh` + verify | login.defs 90/10/7 and `chage` for authorized users |
| `debian/debian12-remaining-candidates.sh`, `password-policy-recon`, `last-finding-recon`, `package-health` | Read-only follow-up audits |
| `teammate-sid1332/audit-sysctl.sh`, `harden-sysctl.sh` | Kernel/network sysctl audit and managed-block hardening |
| `teammate-sid1332/audit-scheduled-jobs-sudoers.sh`, `review-sudo-grants-private.sh`, `audit-account-files.sh` | Cron/timer/sudoers review (private report on VM) |
| `teammate-sid1332/find-prohibited-mp3.sh`, `remove-prohibited-mp3s.sh` | Media hunt and removal |
| `teammate-sid1332/remove-ettercap.sh`, `upgrade-debian-kernel.sh`, `audit-browser-defaults.sh` | Hacking-tool removal, kernel upgrade, default-browser check |
