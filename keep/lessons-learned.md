# Lessons learned from past rounds

Distilled from the Nov 13 2026 Debian 12 practice round (finished at 96/100, 18/19 checks, zero penalties). Full round notes: `past-rounds/2026-11-13-debian12-arc-foundry.md`.

## What scored (Debian 12 image)

| Points | Finding | Fix used |
| --- | --- | --- |
| 5 | Install updates from important security updates | Restore official `bookworm`, `bookworm-updates`, `bookworm-security` sources (image shipped with only a `snapshot.debian.org` source) |
| 4 each | Unauthorized users removed | `userdel` **without** `-r`; keep the home directory |
| 6 | FTP service disabled | `systemctl disable --now vsftpd`; package kept for undo |
| 6 | UFW protection enabled | Install `ufw`, allow 22/tcp **before** `ufw --force enable`, deny in / allow out |
| 5 | Chromium updated | Targeted `--only-upgrade` of chromium, chromium-common, chromium-sandbox from bookworm-security |
| 6 | Minimum password length | `libpam-pwquality` with minlen=14 plus classes; pwhistory remember=5; removed `nullok` |
| varies | Guest disabled, unauthorized sudo removed, root SSH login off, empty SSH passwords off, sudo/OpenSSH updated, prohibited MP3s, Freeciv, Ettercap, forensics | See templates |
| 0 | Password aging 90/10/7 | Did not score on that image, but it's harmless and usually expected |

The last 4-point check was never found. The best lead was an admin whose README-listed password was weak (reset with `sudo passwd USER`, typed on the VM).

## Mistakes to avoid

1. **Never print process command lines** (`ps ... args`, `/proc/*/cmdline`). The runner is started with `--token`, so its arguments contain the GitHub token, and outputs are public.
2. **Never put a short `timeout` around apt/dpkg.** The 300 s timeout fired during `man-db` triggers. Auto-rollback then removed UFW **and** restored the snapshot-only sources, which lost the security-update points (-5). Only bound lock and network waits (`-o DPkg::Lock::Timeout=120`, `Acquire::*::Timeout`).
3. **One concern per batch.** The all-or-nothing sources+UFW+FTP batch rolled back things that were already good. Separate batches roll back safely.
4. **`grep -q` in a pipeline under `set -o pipefail`** can cause SIGPIPE on the writer, which becomes a false failure. Use `grep ... >/dev/null` so it reads all input.
5. **`lightdm --show-config` writes to stderr.** Capture `2>&1`.
6. **Chromium must be closed before upgrading.** Preflight should exit cleanly (exit 10) if it is running. Never kill the user's browser without asking.
7. **Another apt process may hold the lock** (the image's own updater). Check `ps -eo comm` (no args) and `dpkg --audit` before package work.
8. **Do not follow the `stable` alias.** Pin sources to the image's codename (e.g. `bookworm`) so you never jump releases.
9. Getting old packages for rollback: download them into a root-only dir using **isolated** snapshot indexes (`-o Dir::Etc::sourcelist=...`). Never swap the global sources.
10. If the local wait times out, **don't rerun a fix script**. Fetch the existing output first.

## Patterns that worked

- Every fix script: `set -Eeuo pipefail`, preflight (root, OS/version, required services active, `sshd -t`, `dpkg --audit` clean), private backups in `/root/<tag>-<UTC>-$$` with `umask 077`, `trap rollback ERR INT TERM`, then a separate read-only verify script.
- Simulate first: `apt-get -s ... install X` and refuse if the plan has `Remv` or unexpected `Inst` upgrades.
- PAM through `pam-auth-update` profiles in `/usr/share/pam-configs/`, not hand-edited `common-password`. Validate module order (quality, then history, then unix) and that every referenced `.so` exists.
- Account aging: change only min/max/warn with `chage`, and preflight that no authorized user gets expired immediately.
- Never restore a whole `/etc/shadow` or `opasswd` over newer legitimate changes. Restore only specific fields.
- Teammate's `harden-sysctl.sh`: a managed BEGIN/END block in `/etc/sysctl.conf`, live values saved for rollback, and it refuses to run if IP forwarding is on.
- Private reports: when output may be sensitive, write to a root-only file on the VM and publish only "read it with `sudo cat`".
- Ask the user for Desktop scoring report screenshots after each batch. That's the only reliable score signal. Don't poke at scoring-engine internals.
