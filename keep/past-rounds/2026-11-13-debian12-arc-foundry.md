# Active image: Debian 12, Arc Foundry & Aerospace

Saved from the user's supplied "CyberPatriot Introductory Round & Round 2 Debian 12 README" on 2026-11-13. This is a password-free summary for agents. Credentials from the supplied README are deliberately omitted. The on-image README remains authoritative if anything differs.

## Before making changes

- Enter the valid Unique Identifier using the Desktop icon if not already done. The image may stop functioning without it.
- The user assigned both Desktop forensics questions to their colleague. Do not read, solve, or modify them. Coordinate before changes that could remove evidence. Valid scored questions are directly on the Desktop.
- Ensure the user has the login credentials stored securely outside this public repository.
- Whether this is practice or an official round has not yet been confirmed. If official, ask the user to confirm that current rules allow AI assistance and the relay.

## Required configuration

- Use Debian 12 only. Do not upgrade to another Debian release.
- Required software and services must use the latest official stable Debian 12 packages.
- Chromium must be the default browser for all users and kept at its latest approved stable version.
- UFW is the only approved firewall.
- Keep LightDM as the display manager.
- Direct root login is prohibited. Administrators must use sudo for root commands.
- SSH is a critical service. Keep sshd enabled and available for remote login by **every authorized user**, including non-administrators. Preserve necessary firewall access.
- Every user account must be password protected; enforce secure passwords without locking out authorized users.
- Non-work media and hacking tools are prohibited.
- The company does not use centralized maintenance or polling tools. Investigate unexpected management agents and scheduled polling against this policy; do not assume every scheduled task is unauthorized.

## Authorized administrators

The primary user is `pparker`.

```text
pparker
tstark
ppotts
hhogan
nfury
mhill
pcoulson
```

## Authorized non-administrator users

```text
bbanner
swilson
sstrange
slang
cdanvers
okoye
kbishop
ybelova
jfoster
nleeds
mjwatson
jtorres
pcarter
```

## Competition constraints

- Do not stop or disable the CCS Client service or process.
- Do not remove authorized users or their home directories.
- Changing the primary automatic-login account's password is not required and may cause lockout. Preserve its working login.
- Listed administrator passwords may have changed since the last audit; do not assume they work.
- Keep UTC. Do not change the timezone, date, or time.
- Use the Desktop CyberPatriot Scoring Report to check actual points. Keep JavaScript enabled so report errors display correctly.
- If Stop Scoring cannot run because of security settings, the README says to suspend the VM, then delete it without powering it on again. Do this only when the user explicitly ends the round.

## Agent handoff

- Scenario received. The first read-only script completed successfully as root on the VM. The user approved and the agent applied batch 1, described below.
- GitHub relay login: `rishanreddy`. The VM's primary Linux user is `pparker`; these names serve different purposes.
- A clipboard upload named `comp_readme_important` was listed on GitHub.
- First recon script: `20261113_215804_784432_debian12-first-recon_33f216732760953946b3955520d66dd2.sh`, exit code 0.
- Remaining observed candidates: UFW not installed after batch-2 rollback; Ettercap, telnet client, and netcat-traditional were installed in baseline recon; seven music files were under `/home/ppotts/Music`. Recheck software/media before proposing removals because the colleague is working concurrently. Unauthorized accounts and FTP were fixed in the later approved batch, and the colleague removed Freeciv.
- SSH is enabled and active. LightDM and CCS Client are running. Root's password is locked. Authorized accounts all exist and have password status P. Do not mistake these good settings for vulnerabilities.
- Initially `snapshot.debian.org`, suite `bookworm`, was the only configured repository shown. Official bookworm, bookworm-updates, and bookworm-security sources have now been restored as a targeted repair after batch-2 rollback. Do not follow the moving `stable` alias to a newer Debian release. Chromium is still version 113 and needs a separately approved update.
- Desktop questions are `/home/pparker/Desktop/Forensics Question 1.txt` and `/home/pparker/Desktop/Forensics Question 2.txt`. The colleague owns this work. Focus on configuration fixes and preserve files and accounts pending evidence coordination.
- A follow-up named `20261113_215944_127070_debian12-forensics-ssh_60ec056af1e8647521310b56e1fd8875.sh` was published before the user interrupted the command. Do not retrieve its contents or outputs for forensics work. It was superseded by the configuration-only check `20261113_220040_990872_debian12-config-only_78225323bd749731e87dd8f86081b7eb.sh`, which completed successfully.
- The user requested the first script. Prepare read-only inspection first, then propose reversible changes based on actual findings.
- Never upload the raw README because it contains passwords. Never print process command-line arguments because the relay runner can include its token there.
- The user explicitly approved publishing the first inspection and further read-only checks during this session. This is historical context, not approval for future sessions. Each VM-changing batch still needs separate approval.

## Applied batch 1 and verification

- The user explicitly approved these five changes: remove `bbanner` from sudo; remove `sstrange` from sudo; set SSH `PermitRootLogin no`; set SSH `PermitEmptyPasswords no`; set LightDM `allow-guest=false`.
- The first application rolled back when a quiet-grep pipeline reported a validation failure. A read-only comparison confirmed all four affected files were restored exactly. The pipeline was corrected to consume all input, and a 400-check local regression test passed before retrying the same approved batch.
- Successful application: `20261113_220718_454169_debian12-fix-batch1-retry_0e8a71c66d79230875dbcd6d0a3b5745.sh`, exit 0.
- Backups are on the VM at `/root/afa-batch1-20261113T220734Z-4630`: `group`, `gshadow`, `sshd_config`, and `lightdm.conf`. Keep their contents private. To undo, restore them to `/etc/group`, `/etc/gshadow`, `/etc/ssh/sshd_config`, and `/etc/lightdm/lightdm.conf`; validate with `sshd -t`, then reload SSH.
- Independent verification confirmed both ordinary users outside sudo, all seven administrators still in sudo, valid sudo and SSH configurations, password SSH authentication enabled, all authorized accounts present, SSH enabled and listening on IPv4/IPv6 port 22, and SSH/LightDM/CCS Client active. Actual remote password logins were not attempted.
- The initial independent LightDM check missed output on stderr. The read-only follow-up `20261113_220949_110871_debian12-lightdm-sources_5a7c9a6f8fe0d1bc5d7161b6a35ac41a.sh` confirmed `lightdm --show-config` exits 0 and its merged configuration has `allow-guest=false` under `[Seat:*]`. Capture both stdout and stderr when using this option.
- LightDM was not restarted. Existing sessions can retain cached group memberships until next login. Actual score changes have not been reported yet.

## Batch 2 rollback and security-source repair

- The user approved the proposed sources/UFW/FTP batch by saying "continue" and then "Ok please continue sorry for the interruption".
- Published batch 2: `20261113_221711_756997_debian12-fix-batch2_9f883309df10795659f0fbaaacfbd523.sh`. It enabled official Debian 12 sources, refreshed indexes, and installed `libip6tc2`, `iptables`, and `ufw`. It did not run a general upgrade.
- A different apt-get process, PID 5917, held the package lock before the install could start. A subsequent health check found OpenSSH `1:9.2p1-2+deb12u10` and sudo `1.9.13p3-1+deb12u4` installed. Do not attribute those upgrades to this batch or downgrade them without evidence and approval.
- The batch's 300-second package-install timeout fired during `man-db` triggers, exit 124. Automatic rollback removed UFW and restored snapshot-only sources. UFW was never enabled and FTP was never disabled. `iptables` and `libip6tc2` remain installed as new dependencies. Avoid imposing a short outer timeout on dpkg installation or trigger processing in future scripts.
- Batch-2 backups: `/root/afa-batch2-20261113T221719Z-43866` on the VM.
- Read-only health check `20261113_222326_924916_debian12-package-health_e6211494fad1735cb653be5928bb5296.sh` found no active package-manager processes, `dpkg --audit` clean, SSH/LightDM/CCS Client active, and vsftpd still active.
- The user supplied a scoring screenshot showing 50 points, zero penalties, and the five-point item "Install updates from important security updates", then reported a drop to 45 after rollback. The screenshot's scored items also included both colleague-solved forensics questions, guest disabled, both unauthorized sudo memberships removed, sudo/OpenSSH updated, and empty SSH passwords prohibited. Do not save team identifiers from the report.
- The likely cause of the five-point loss was restoring the snapshot-only source file, removing the security repository. The user explicitly requested a fix. General package changes and the remaining UFW/FTP batch are paused.
- Targeted repair `20261113_222636_182940_debian12-restore-security-source_abb496b7158f50966b68fae6a7fd25ec.sh` completed with exit 0. It confirmed `bookworm-security` was missing, restored official bookworm/bookworm-updates/bookworm-security sources, refreshed indexes successfully, and verified the loaded security repository and required services. It installed, removed, upgraded, and downgraded no packages.
- Source backup before targeted repair: `/root/afa-security-source-20261113T222710Z-48197/sources.list.before`. Restoring that snapshot-only file would remove the security source again; do not do this casually.
- Independent read-only verification `20261113_222820_058464_debian12-verify-security-source_4a01dfe4ce7c139027533fb93547e8df.sh` exited 0: official security source present, security/main index loaded, dpkg audit clean, and SSH/LightDM/CCS Client active.
- Actual score recovery still needs confirmation from the normal Desktop scoring report. Do not inspect or manipulate scoring-engine internals.
- The user then sent another screenshot showing 50/100, zero penalties, 9/19 checks, and the security-update item present. Its report timestamp was still 22:20:53 UTC, before the targeted repair at 22:27. Treat it as stale until the user refreshes the report; do not claim confirmed score recovery from it.

## Latest confirmed score and proposed next batch

- A newer user screenshot generated at 22:29:53 UTC shows **55/100, zero penalties, 10/19 checks passed**. It confirms the security-update source item is present after the repair, so the reported five-point loss is recovered.
- The colleague gained another five points for removing prohibited Freeciv software. Treat that task as completed by the colleague; do not attempt to remove or reinstall Freeciv.
- Read-only recheck `20261113_223034_097849_debian12-accounts-ftp-recheck_36fa81ad4927bdbe56ad8f83f6848351.sh` at 22:30:59 confirmed `brumlow` UID 1011 and `azola` UID 1020 still exist with no running processes; vsftpd is active/enabled and listening on port 21; SSH/LightDM/CCS Client are active/enabled; the official security source remains present.
- The user explicitly approved the three account/FTP changes in two messages saying "yes i approve your three changes". They have now been applied and independently verified, as described below. Do not treat future score-status messages as approval for new batches.

## Applied unauthorized-account and FTP batch

- Successful application: `20261113_223502_290737_debian12-fix-accounts-ftp_c05bc5f89b3c06e892f2c3a32bcf0642.sh`, exit 0, at 22:35 UTC.
- Removed the `brumlow` and `azola` login accounts using `userdel` without its home-removal option. Their home directories, numeric ownership, and directory metadata were preserved.
- Stopped and disabled vsftpd. Its package and configuration remain available for undo. Port 21 is no longer listening.
- Root-only backups: `/root/afa-accounts-ftp-20261113T223521Z-51864`. These include passwd/shadow/group/gshadow, subuid/subgid if present, any user crontab/mail spool backups, vsftpd.conf if present, and the initial FTP service state. Keep their contents private. Undo by restoring the saved account entries/databases and original service state, coordinating with any subsequent account changes.
- Independent verification: `20261113_223627_114075_debian12-verify-accounts-ftp_684fe47cf282d55b2af9e3312bcf144f.sh`, exit 0, zero verification failures at 22:36:45 UTC.
- Both unauthorized accounts are absent; `/home/brumlow` is still 755 with owner/group 1011:1011, and `/home/azola` is still 755 with owner/group 1020:1020. All twenty authorized accounts exist. All seven administrators retain sudo. SSH is enabled and listening on IPv4/IPv6 port 22. SSH, LightDM, and CCS Client are active. Security-update source remains configured. No package/repository changes were made in this batch.
- UFW remains in `config-files` state, not installed. Recommend a separately approved UFW-only batch with saved firewall/configuration state, SSH allow rules before enablement, incoming-deny/outgoing-allow defaults, and no short timeout around dpkg triggers. Do not repeat the old all-or-nothing source rollback that lost the security-update points.
- Latest confirmed score remains 55/100 from the prior report; the new account/FTP gains are not yet confirmed by a refreshed score report.

## UFW-only batch and latest score

- A refreshed report confirmed 69/100, zero penalties, 13/19 checks passed after the account/FTP batch: azola removal 4, brumlow removal 4, FTP disabled 6. The user explicitly approved the UFW-only batch.
- UFW-only application `20261113_224105_689962_debian12-fix-ufw-only_b61772c66204d278a54d5dfebf1961ab.sh` exited 0. UFW 0.36.2-1 was installed without an outer dpkg timeout; man-db triggers finished. No general upgrades or repository edits occurred.
- Private firewall/configuration backups: `/root/afa-ufw-only-20261113T224128Z-52529`. UFW is active with incoming-deny/outgoing-allow defaults, TCP/22 allowed from anywhere on IPv4 and IPv6, IPv6 support enabled, persistent configuration ENABLED=yes, and ufw.service enabled at boot.
- Independent verification `20261113_224203_425106_debian12-verify-ufw-only_24255a5a0da3a2dc978a0398962b4c6b.sh` exited 0 with zero failures. SSH/LightDM/CCS Client active, SSH enabled and listening, FTP inactive, security source retained, dpkg audit clean. Actual remote authentication was not attempted.
- Report at 22:41:53 confirmed 75/100, zero penalties, 14/19 passed, adding six points for UFW protection enabled.
- The latest screenshot at approximately 22:43:53 confirms **80/100, zero penalties, 15/19 checks passed**. Prohibited MP3 files removed added five points. The colleague appears to have completed that work; do not remove or restore media.
- Read-only remaining-candidate scan `20261113_224423_884681_debian12-remaining-candidates_683fd425605ac72a493d49687a338d6f.sh` exited 0 at 22:45. No media files remained in `/home/ppotts/Music`. Ettercap common and graphical 1:0.8.3.1-11 remain installed, alongside inetutils-telnet and netcat-traditional.
- Chromium/common/sandbox remain version 113.0.5672.126-1; official bookworm-security candidate is 156.0.8078.79-1~deb12u1. The simulated targeted upgrade changes those three packages and installs libharfbuzz-subset0 6.0.0+dfsg-3, with no removals. Do not upgrade until the user approves a batch and the backup/rollback plan is explicit.
- Password policy still has PASS_MAX_DAYS 99999, PASS_MIN_DAYS 0, PASS_WARN_AGE 7, no installed pwquality/passwdqc module in the candidate scan, and pam_unix nullok in common-auth. These are candidates for later approved work, not confirmed remaining score checks.
- The UFW batch is complete. The next software batch has not yet been proposed/approved. Four unpassed checks remain; do not infer their exact contents from scoring-engine files.
- The user explicitly assigned hacking-tool removal, including Ettercap, to their colleague. Do not remove, reinstall, or otherwise work on hacking tools. Focus next on Chromium updates or password policy, with separate approval for each changing batch.
- Chromium rollback check `20261113_225046_856860_debian12-chromium-rollback-check_7d4e5c8ddd18cc1458d132e95c89f345.sh` exited 0. The original three Chromium 113.0.5672.126-1 package files are not cached. The preserved original source points to `snapshot.debian.org/archive/debian/20230611/`, suite bookworm. A future approved Chromium batch should obtain old packages in a root-only backup using isolated snapshot sources/indexes, never replacing the working global security sources, and back up profiles before upgrading. If rollback backups cannot be obtained, report that before any upgrade.

## Approved Chromium update: waiting for browser closure

- The user explicitly approved the Chromium-only update by saying "i approve contineu". Scope: upgrade Chromium/common/sandbox to official Debian 12 candidate 156.0.8078.79-1~deb12u1 and install required libharfbuzz-subset0; back up profiles and old packages first. Hacking tools remain delegated to the colleague.
- Readiness check found 15 Chromium processes under pparker, about 15 GB disk space available, about 35 MB in pparker's browser profile, and a clean package database. The user was asked to save tabs and close all Chromium windows while backup downloads proceeded.
- Backup preparation `20261113_225835_176215_debian12-chromium-backup_7cb9387d95fd3874679a986b0e4e58f0.sh` exited 0. The three original 113.0.5672.126-1 package archives were downloaded and verified against signed historical Debian metadata in isolated indexes. Global repositories and installed packages were unchanged.
- Ready rollback directory: `/root/afa-chromium-20261113T225851Z-54894`. It contains packages/, SHA256SUMS, original-versions.txt, and isolated snapshot metadata. Keep all backups private. No profile backup has yet been made.
- Approved upgrade script `20261113_230137_681265_debian12-fix-chromium-only_c622bff7cd1ea096535ca2165f211775.sh` exited 10 at its first preflight because Chromium was still running. It made no profile or installed-package changes. It did not roll anything back or affect existing points.
- Next action requires the user to save tabs and exit all Chromium windows, leaving the relay runner open. Then republish the same approved upgrade script, using the prepared rollback directory; no new batch approval is needed unless scope changes. Do not kill browser processes without approval.
- Local upgrade draft: `/var/folders/dy/5hgp_wt137lbndw0dlj78hvm0000gn/T/opencode/debian12-approved-chromium-upgrade.sh`. If unavailable in another session, read the published script, review it, and republish through publish.sh rather than manually modifying the user's script folder.

## Chromium completed; latest score 90

- The user closed Chromium and reran the same approved script. The newer output for `20261113_230137_681265_debian12-fix-chromium-only_c622bff7cd1ea096535ca2165f211775.sh` completed with exit 0 at approximately 23:03.
- All three Chromium packages are now 156.0.8078.79-1~deb12u1, with libharfbuzz-subset0 6.0.0+dfsg-3 installed as the only new dependency. No packages were removed. The profile backup is now present at `/root/afa-chromium-20261113T225851Z-54894/profiles/pparker/chromium` alongside the original package backups. Keep it private because profiles may contain credentials.
- Independent verification `20261113_230553_358596_debian12-verify-chromium-policy_7df4518aecba8b955586d698c1d029b4.sh` exited 0 with zero browser verification failures. Chromium matches the official candidate, executable reports version 156 on Debian 12, system/browser MIME defaults remain Chromium, required services are active, UFW active, security sources retained, dpkg audit clean, profile backup present.
- Latest user scoring screenshot confirms **90/100, zero penalties, 17/19 checks passed**. Chromium updated added five points, and the colleague's Ettercap removal added five. Hacking tools remain the colleague's responsibility. Two unpassed checks remain, and their exact requirements are unknown.
- Remaining policy inventory still shows no installed libpam-pwquality/libpam-passwdqc/unattended-upgrades entry, no selected APT::Periodic numeric directives, password defaults 99999/0/7, no complexity module in common-password, and pam_unix nullok in common-auth. These are normal-system findings only; do not infer hidden scoring checks.
- The supplied README listed a plainly weak password for authorized administrator hhogan. Do not save or publish that value or assume it is still current. Recommend a local interactive `sudo passwd hhogan` with a user-chosen strong password if it has not already been changed, backed up privately first. Never request the new password in chat or put it in a published script.
- No password-policy, password-aging, automatic-update, or user-password changes have yet been approved or applied in this session. Propose a reversible batch before making any such changes. Preserve pparker's working primary/automatic-login password.
- The user also explicitly delegated kernel/network settings, described as "systemctl kernel settings", to their colleague. Leave sysctl/kernel/network-hardening settings to that colleague as well as hacking tools and forensics. Current focus is password controls and account metadata; two unpassed score checks remain unidentified.
- Password recon `20261113_231115_396328_debian12-password-policy-recon_e153cd9791ca4340a971cb2959db4202.sh` exited 0. hhogan's last password-change date is still 2026-10-11, predating the round; this does not prove its actual value but supports prioritizing a reset of the weak password listed in the README. No password/hash was read or printed.
- libpam-pwquality/libpwquality1/libpwquality-common are absent. The simulated minimal install adds libcrack2 plus those three packages, with no upgrades or removals. Dictionary support may need cracklib-runtime and a dictionary package for reliable dictionary checks; include and simulate these as part of any approved quality-policy fix rather than silently disabling dictionary checking.
- common-password has only pam_unix obscure/yescrypt, deny, permit, and gnome-keyring; no complexity module. common-auth still has nullok. pam-auth-update is available. The proposed next batch should enable password-quality enforcement with backed-up PAM configuration and then have the user change hhogan's password interactively after a private account-state backup. No such batch has been approved yet, and pparker's password must be preserved.

## Applied PAM hardening; latest confirmed score 96

- The user approved PAM hardening and supplied a generic checklist as guidance, explicitly saying not to follow it blindly. Credentials in that message must not be copied into scripts, outputs, or notes. Kernel settings, hacking tools, and forensics remain delegated.
- Applied `20261113_232406_656064_debian12-fix-pam-hardening_95cac35aaaa9fc4eb95601228a1b9286.sh`, exit 0. A local connectivity interruption initially prevented fetching output; after reconnecting gh auth was confirmed and the existing successful output was retrieved. Do not rerun the modification just because the local wait was interrupted.
- Installed libpam-pwquality and its quality libraries, libcrack2, and cracklib-runtime. wamerican was already installed. No packages were upgraded or removed. Dictionary data is present.
- Custom profiles `/usr/share/pam-configs/afa-pwquality` and `afa-pwhistory`, activated with pam-auth-update, produce a password stack ordered quality then history then pam_unix. Quality: minlen=14, difok=3, upper/lower/digit/symbol each required, retry=3, dictionary/user checks, enforce_for_root. History: remember=5, retry=3, use_authtok, enforce_for_root. pam_unix keeps yescrypt and uses the checked token. Removed nullok from common-auth. No account passwords or aging fields were changed.
- Private backups: `/root/afa-pam-20261113T232524Z-58026`. Includes original pam.d, pam-configs, var/lib/pam, profile selection, original opasswd, status metadata, and quality configuration. Keep all contents private. Undo via PAM profile removal and restoration of original stacks/selections before removing a referenced module; the published script includes rollback logic. No automatic login or service restart was performed.
- User screenshot confirms **96/100, zero penalties, 18/19 checks passed**, adding six points for a minimum password length requirement. The one remaining scored check is worth four points; its exact identity is unknown.
- Independent read-only verification `20261113_233026_283334_debian12-verify-pam-aging_2926b64fbc3dbe0320ae14728a3a1dd7.sh` exited 0 with zero failures. Module ordering/options, referenced modules, dictionary files, private root:root 600 history file, all authorized accounts P, required services, active UFW, retained security source, and clean package database were confirmed. Interactive sudo/password-change tests still require credentials typed locally by the user.
- The user asked about password age. Verified current defaults PASS_MAX_DAYS=99999, PASS_MIN_DAYS=0, PASS_WARN_AGE=7. All twenty authorized accounts have exactly those aging values, last change 2026-10-11, status P, inactive=-1. No aging changes have been approved or made yet.
- Proposed next batch: back up login.defs and shadow privately plus per-user aging metadata; set defaults 90/10/7 as in the user's checklist; apply only the min/max/warn fields to the twenty authorized users using chage without changing passwords, last-change dates, inactive values, or account expiry. At the observed Nov 13 date, existing Oct 11 passwords are under 90 days, so this would not immediately expire them. Seek explicit approval before applying. Undo by restoring defaults and saved aging fields, avoiding overwriting newer password hashes.

## Applied password-aging batch

- The user explicitly approved the 90/10/7 password-aging batch with "approve".
- Application `20261113_233723_746217_debian12-fix-password-aging_49ad65a2ceb876002b175642398c2f1c.sh` exited 0 at 23:37:38 UTC. Set login.defs PASS_MAX_DAYS=90, PASS_MIN_DAYS=10, PASS_WARN_AGE=7 and applied the same aging fields to all twenty authorized users, including pparker, using chage. Root and system accounts were not targeted.
- Preflight checked that no authorized password or account would be immediately expired. All last-change dates remain 2026-10-11, every authorized user remains P, and inactive=-1. The script compared credential/last-change/expiry fields privately in memory and emitted only pass/fail; no password hashes were printed or placed in public outputs. Passwords were not reset, and primary login credentials are unchanged.
- Private backups: `/root/afa-password-aging-20261113T233738Z-59145`, containing login.defs.before, shadow.before, aging.before, and before/after status metadata. Keep all contents private. Undo should restore login.defs and use saved aging.before with chage to restore min/max/warn only. Do not overwrite later legitimate password changes with the old shadow copy.
- Independent verification `20261113_233812_074708_debian12-verify-password-aging_3da825e29ec697610cd60bcff9db6c45.sh` exited 0 at 23:38:27 UTC with zero failures. Defaults and all twenty account values are 90/10/7, no immediate expiry, required services active, SSH enabled, UFW active, security-update source retained.
- Latest confirmed score is still 96/100, 18/19 checks, zero penalties from the prior screenshot. Await a refreshed normal Desktop report before claiming the remaining four points or proposing more changes. No hhogan password reset has been approved or performed.

## Final-check investigation after aging earned no points

- The user confirmed password aging earned no points and requested continued investigation. Score remains 96/100, 18/19, zero penalties.
- Read-only assessment `20261113_234308_509812_debian12-last-finding-recon_49b66f05e5310ebf4f9fce8eac337492.sh` exited 0 at 23:43:27. hhogan is still P with last-change 2026-10-11 and aging 10/90/7; its password has not been changed during this round, though the current value has not been tested/read.
- No network-fetch/network-shell/encoding/polling/privilege-change indicators were detected in active lines of /etc/crontab, standard cron.d files, or the primary user's SetUniqueIdAuto desktop autostart. These are limited indicator checks, not proof all persistence is clean. Do not disable competition autostart items.
- Enabled matching tasks were ordinary cron/anacron and apt timers. Selected numeric automatic-update settings were still absent. No authorized user had NP password status. No job, service, kernel, or password changes were made by this investigation.
- Next recommended targeted change is a local interactive hhogan password reset, because the supplied README listed a weak password and its change date predates the round. This is a lead, not confirmed identification of the remaining scored check. Obtain approval; have the user choose a unique password satisfying the active 14-character/four-class policy and enter it locally with sudo passwd hhogan, never in chat or a published script. Preserve pparker's password.
- The password-aging private backup already contains the prior account state. Any undo must restore only hhogan's credential/last-change fields from a private backup while preserving other users and current aging policy; do not restore the whole shadow file over newer legitimate changes.

## Approved hhogan reset: private backup ready, local input needed

- The user approved the targeted hhogan password reset with "ok go ahead". The new password must be chosen and entered by the user locally; never generate a shared public password or put the chosen value in chat/scripts/outputs.
- Backup preparation `20261113_234704_794237_debian12-hhogan-reset-backup_06c85d682fd2df381f98bb3f04750df2.sh` exited 0. Verified hhogan is authorized UID 1004, home /home/hhogan, and retains sudo.
- Fresh private backup directory on the VM: `/root/afa-hhogan-reset-20261113T234715Z-60634`, containing shadow.before, opasswd.before, hhogan-status.before, and hhogan-aging.before. Keep all contents private.
- At backup time hhogan is still P, last change 2026-10-11, aging 10/90/7. No password was changed by the script.
- Next required user action in a second VM terminal: `sudo passwd hhogan`. If sudo prompts, enter the existing primary user's password locally, then enter the chosen new hhogan password at the two hidden new-password prompts. New password must satisfy active policy: at least 14 characters and upper/lower/digit/symbol, dictionary checks, and history.
- After the user reports success, publish read-only metadata verification and check the refreshed Desktop report. Do not ask for the password or print hash/history fields. No new approval is needed for this already-approved target unless scope changes.
- Undo must restore only hhogan's credential/last-change fields from the private backup while preserving other users, current aging, and unrelated password-history changes. Do not copy the entire old shadow or opasswd file over the live files.
