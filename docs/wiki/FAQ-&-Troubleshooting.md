# ❓ FAQ & Troubleshooting

You can extend this section with advanced debugging commands and common issues.

---

### 🧩 Systemd Debugging

Check logs for the daily security job:

```bash
sudo journalctl -u security-check.service -b
```

---

### 🧠 D-Bus Introspection

Inspect the D-Bus interface used by the GUI and backend:

```bash
busctl tree org.astrapi.LinuxSetup1
busctl introspect org.astrapi.LinuxSetup1 /org/astrapi/LinuxSetup1
```

---

### ❌ “latest.md not found” when opening the report

When running:

```bash
xdg-open ~/linux-setup-report/latest.md
```

you may see:

```
gio: file:///home/<user>/linux-setup-report/latest.md:
Fehler beim Holen der Informationen für Datei ...
Datei oder Verzeichnis nicht gefunden
```

(German locale output; in English: "Error getting information for file …:
No such file or directory".)

This simply means the **first report has not been generated yet**.

#### ✅ Fix

1. **Run the initial provisioning or audit**

   ```bash
   cd ~/linux-setup
   sudo bash scripts/provision-security.sh
   ```

   This installs all required tools, runs the first checks (the baseline
   and process checks; Lynis and chkrootkit run in `audit`),
   and generates `~/linux-setup-report/latest.md`.

2. **Verify the file now exists**

   ```bash
   ls -l ~/linux-setup-report/
   ```

   You should see something like:

   ```
   latest.md
   ```

3. **If the directory is missing**, create it manually:

   ```bash
   mkdir -p ~/linux-setup-report
   ```

4. **Still empty?**
   Check the logs directly:

   ```bash
   ls -lt /var/log/linux-setup/ | head
   sudo tail -n 50 /var/log/linux-setup/security_check_*.log
   ```

#### 💡 Tip

To generate a report without re-running the full setup, run a quick audit,
which writes the report as well:

```bash
sudo bash scripts/provision-security.sh audit --quick
```

---

### 🗂️ Report saved under /root instead of ~/linux-setup-report

**Old behavior:**  
When running `provision-security.sh` via `sudo`, the report was written to `/root/linux-setup-report/latest.md`.

**Now:**  
The script detects the invoking user (`$SUDO_USER`) and automatically saves  
the report under `~/linux-setup-report/latest.md`, ensuring the normal user can open it directly.

💡 If you updated from an older version, just re-run:
```bash
sudo bash scripts/provision-security.sh
xdg-open ~/linux-setup-report/latest.md
```

---

### 🚨 chkrootkit reports basename/date/dirname/echo/env as INFECTED

**Known false positive on modern coreutils — not an infection.**

chkrootkit greps the binaries' strings for the unanchored pattern
`bash` (part of `GENERIC_ROOTKIT_LABEL`). Modern coreutils embed
calendar/locale data containing the Ethiopic month name "**Bashans**"
(`…bashans…`), which matches `bash`. That is why exactly these coreutils
binaries get flagged.

Verify your system is clean (authoritative package checksums):

```bash
dpkg -V coreutils        # no output = all files match the package
# inspect what actually matched:
strings -a /usr/bin/basename | grep -E 'bash|elite$|vejeta|\.ark|iroffer'
# cross-check with the second scanner:
sudo rkhunter --check --sk --rwo
```

If `dpkg -V` reports differences (`??5??????` lines), treat it seriously
and investigate. If it is silent and the matched strings are calendar
data, it is this false positive. Do not suppress chkrootkit output —
verify instead.

---

### 📡 rkhunter --update shows "Update failed" for all data files

**Expected on Debian/Ubuntu — not a network or installation problem.**

The distro ships `/etc/rkhunter.conf` with `WEB_CMD=/bin/false`, which
disables rkhunter's self-update by policy. The data files
(`programs_bad.dat`, `backdoorports.dat`, `suspscan.dat`, i18n) are
updated through **apt package updates** instead. `harden` detects this
and logs an info line rather than running a doomed update (issue #143).

To enable self-updates deliberately (your choice, against distro
policy): set `WEB_CMD=/usr/bin/wget` (or curl) and `UPDATE_MIRRORS=1` in
`/etc/rkhunter.conf`, then `sudo rkhunter --update`. Keep in mind the
upstream mirrors can be slow or unreachable.

---

### 🙈 rkhunter warns about "suspicious files and directories" (dotfiles)

**Usually false positives — check the package attribution.**

rkhunter's hidden-file heuristic flags dotfiles like `.document`,
`.build-id`, `.npmrc`, `.jinfo`, `.htpasswd`, `.htaccess`. On a normal
system these are legitimate package contents: rubygems vendor docs,
debug-symbol build IDs, npm config, JVM info files, fail2ban **test
fixtures**, firmware notices.

rkhunter annotates each hit it could attribute:

```
/usr/lib/node_modules/npm/.npmrc   [From Debian package: nodejs]
```

**`[From Debian package: …]` means rkhunter verified the file belongs
to an installed package** — that is the exonerating evidence. Verify
yourself:

```bash
dpkg -S /usr/lib/node_modules/npm/.npmrc   # shows the owning package
dpkg -V nodejs ruby-rubygems fail2ban      # silent = checksums match
```

Take it seriously only when a flagged file has **no** package
attribution, `dpkg -V` reports differences, or the path is outside
package locations (e.g. `/tmp`, `/dev/shm`, a user home). To reduce
noise for known-good paths, add `ALLOWHIDDENFILE` / `ALLOWHIDDENDIR`
entries to `/etc/rkhunter.conf` (local admin decision).

---

### 🚨 rkhunter warns "Possible Linux.Xor.DDoS installed" for files in /tmp

**The heuristic flags executables in `/tmp` — a common malware location.
Development and test artifacts trigger it constantly.**

Typical false-positive sources on a dev machine:

- pytest temp dirs (`/tmp/pytest-of-<user>/…`) with copied test scripts
- extracted packages used for integrity verification
- cloned test tooling (bats, venvs) left in `/tmp`
- your own scratch scripts

`[Not from a Debian package]` only means "not owned by any package" —
for `/tmp` that is normal and NOT evidence of malware. Verify provenance
instead:

```bash
ls -la /tmp/<file>          # owner, size, mtime — does it match your work?
cat /tmp/<file>             # inspect the content (a bare shebang is harmless)
```

Reduce the noise:

- Keep persistent dev tooling **outside `/tmp`** (e.g.
  `~/.local/share/<project>-dev-tools/`) — `/tmp` is also wiped on reboot.
- Clean scratch/verification artifacts when done.
- Run pytest with `--basetemp ~/.cache/pytest-tmp` to keep fixtures out
  of `/tmp`.

Take it seriously when an executable in `/tmp` (or `/dev/shm`, `/var/tmp`)
has **no known provenance**, unexpected owner/permissions, or suspicious
content — then isolate and investigate. Our own process check
(`verify-processes.sh`) flags executables *running* from such dirs,
which is the stronger signal.

---

### ⏳ chkrootkit/rkhunter scans take very long or seem stuck

The hidden-directories check (`chkdirs`) and the filesystem sweeps walk
large trees (`/usr/share`, `/usr/lib`, snaps, caches). On big disks this
can take **many minutes** — that is normal. The daily cron job
(`etc/cron.daily/chkrootkit.sh`) inherits the same runtime.

**Slow vs. stuck:** a working scan consumes CPU; a blocked one does not.

```bash
ps -eo pid,etime,pcpu,cmd | grep -E "chkrootkit|chkdirs|rkhunter" | grep -v grep
```

- `pcpu` > 0 and climbing elapsed time → still working, let it finish.
- `pcpu` 0.0 for a long time → likely blocked (FUSE/network mount,
  enormous directory). Inspect as root:

  ```bash
  sudo cat /proc/<pid>/stack      # where it blocks
  sudo ls -l /proc/<pid>/fd       # which file/mount it holds
  sudo strace -p <pid>            # the blocking syscall
  ```

**Aborting is safe** — the scanners are read-only:

```bash
sudo kill <pid>                 # e.g. the chkdirs child; parent finishes
```

Since issue #147, chkrootkit runs under `timeout`: 120 seconds in an
audit, 1800 seconds in the daily cron job, so a blocking chkdirs can no
longer hang an audit or the cron scan. harden runs no chkrootkit since
issue #151, and a quick audit (`--quick`) leaves it out.

To run only specific checks instead of the full sweep, call chkrootkit
with the check names (see `chkrootkit -h`), or run rkhunter with
`--enable <tests> --disable <tests>`.

---

🧭 **Navigation:** ⬅️ [Previous: Development](Development.md) · 🏠 [Home](Home.md) · ➡️ [Next: Contributing](Contributing.md)
