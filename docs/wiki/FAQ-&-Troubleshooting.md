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
   sudo ls -lt /var/log/linux-setup/ | head
   sudo sh -c 'tail -n 50 /var/log/linux-setup/security_check_*.log'
   ```

   The directory is readable for root and the group adm only, so the
   listing and the pattern run as root.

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
It takes `$SUDO_USER` only when it names an account here other than root whose name is a plain user name (no space, `:`, `/` or `,`); otherwise the run counts as root's.

💡 If you updated from an older version, just re-run:
```bash
sudo bash scripts/provision-security.sh
xdg-open ~/linux-setup-report/latest.md
```

---

### Can harden lock me out of SSH? (`ssh.baseline_not_applied`)

**harden applies the SSH baseline only where a check on this host
confirms key login over SSH for you, but the check cannot see everything.**
The baseline switches off password login and root login over SSH. Before
it touches SSH, harden asks `scripts/check-ssh-key-login.sh` whether the
invoking user (the user behind `sudo`, or the caller of the GUI) can log in
over SSH with a key. The check says yes only in the plain case: an account
with a login shell, public key login on for it in the configuration sshd
applies, no Match block on anything but User, Group or All, and a plain
key line in a key file that sshd accepts. Whatever it does not evaluate is
"cannot tell". When the answer is no or cannot tell, this run does not
touch SSH, the rest of the run goes on, and the run reports
`ssh.baseline_not_applied` (high) with the reason and what to do. A run as
root without `sudo` checks root, which the baseline keeps out, so it always
leaves SSH as it is.

What the check does not see, so check it yourself before you rely on the
baseline:

- your client's side: that you hold the private key and your client
  offers it;
- the drop-in's own `MaxAuthTries 3` and its Ciphers, MACs and
  KexAlgorithms: a client whose agent offers several other keys first, or
  an old client that knows none of the listed algorithms, is refused once
  the baseline is in force;
- every account other than yours;
- account expiry and PAM account rules.

A drop-in that an earlier harden run installed stays in place and in
force when the check now says no or cannot tell; harden neither removes
nor rewrites it, and the finding and the preview say so. To take it out,
delete `/etc/ssh/sshd_config.d/00-linux-setup.conf` yourself and reload
sshd: a drop-in that did not exist before has no backup to restore (see
[Rollback & Recovery](Rollback-&-Recovery.md)).

The fix for `ssh.password_auth_enabled` (*Apply Fix* and *Apply All
Fixes* in the dashboard, `linux-setup fix ssh.password_auth_enabled`,
`scripts/provision-security.sh fix --fix ssh.password_auth_enabled`) asks
the same check first. Without a yes it changes nothing and its result says
"Left out", with the check's answer. Only `sudo linux-setup fix
ssh.password_auth_enabled` on a terminal can apply it all the same: it
shows that answer and that password login over SSH is then switched off
although no working key login was found, so that a machine reached only
over SSH can no longer be entered, and asks you. `--yes` and *Apply All
Fixes* never agree for you.

To have the baseline applied, make key login work for your user, check it,
and run harden again:

```bash
ssh-copy-id you@this-host                       # from the machine you log in from
sudo bash scripts/check-ssh-key-login.sh you    # on this host
sudo bash scripts/provision-security.sh harden
```

The check prints one line, for example
`no: you has no usable public key in /home/you/.ssh/authorized_keys, /home/you/.ssh/authorized_keys2`.
A key line with options that restrict the login (`command=`, `from=`,
`restrict`, ...) does not count, and neither does a certificate. Without an
SSH server the finding is informational (status ok): there is no SSH login
to change. What exactly counts is listed with the SSH baseline in the
[Hardening Guide](Hardening-Guide.md).

---

### 🚨 chkrootkit reports basename/date/dirname/echo/env as INFECTED

**Known false positive of the Rust coreutils, not an infection.**

#### Why it happens

chkrootkit runs `strings -a` on each of these binaries and greps the
output for `GENERIC_ROOTKIT_LABEL`:

```
^/bin/.*sh$|bash|elite$|vejeta|\.ark|iroffer
```

The `bash` alternative is **unanchored**: it matches anywhere in a line.
The Rust coreutils (the uutils project, Debian/Ubuntu package
`rust-coreutils`) embed calendar data that holds the Coptic month name
"**Bashans**" (`…bashans…`), which matches `bash`. chkrootkit checks
exactly five coreutils binaries against this label, so exactly these
five get flagged:

```
Checking `basename'... INFECTED
Checking `date'... INFECTED
Checking `dirname'... INFECTED
Checking `echo'... INFECTED
Checking `env'... INFECTED
```

The matched strings are calendar data, e.g.:

```
toutbabahatourkiahktoubaamshirbaramhatbaramoudabashansba
```

The GNU coreutils binaries (checked with version 9.7) contain no line
that matches the label. If `basename`, `date`, `dirname`, `echo` and
`env` come from the GNU coreutils on your system, this explanation does
not apply: investigate.

#### Find the package the binaries come from

On Ubuntu with the Rust coreutils, `/usr/bin/basename` and the others
are **symlinks** to `/usr/lib/cargo/bin/coreutils/*`, hard links of one
multi-call program. The symlinks belong to the package
`coreutils-from-uutils`, the program to `rust-coreutils`, and `coreutils`
is a meta package without these files. Verifying `coreutils` then checks
the wrong package. Find the real owner first:

```bash
readlink -f /usr/bin/date                # the file that runs
dpkg -S "$(readlink -f /usr/bin/date)"   # its package, e.g. rust-coreutils
```

Checked on Ubuntu 26.04 (rust-coreutils 0.10.0, chkrootkit 0.58b,
2026-12-23): all eight lines of the program that match the label are
Coptic calendar data; the GNU coreutils 9.7 binaries match none.

#### Verify your system

1. **Package checksums** (quick, local):

   ```bash
   dpkg -V rust-coreutils   # no output = all files match the dpkg database
   ```

   This compares the files with the checksums in the local dpkg
   database. dpkg(1) calls it "only an integrity check" and not a
   security verification: whoever could change the binaries as root
   could change that database as well.

2. **Byte comparison with the package from the archive** (independent of
   the local dpkg database, the stronger check):

   ```bash
   P=$(dpkg -S /usr/lib/cargo/bin/coreutils/date | cut -d: -f1)
   V=$(dpkg -s "$P" | grep -m1 '^Version:' | cut -d' ' -f2)
   cd "$(mktemp -d)"
   apt-get download "$P=$V"
   dpkg-deb -x "$P"_*.deb extracted
   for b in basename date dirname echo env; do
     a=$(sha256sum /usr/lib/cargo/bin/coreutils/$b | cut -d' ' -f1)
     c=$(sha256sum extracted/usr/lib/cargo/bin/coreutils/$b | cut -d' ' -f1)
     [ "$a" = "$c" ] && echo "OK $b" || echo "MISMATCH $b: investigate"
   done
   ```

   `apt-get download` fetches the package of the installed version from
   the archive, and apt checks its authenticity as for an install.

3. **Inspect what actually matched:**

   ```bash
   strings -a /usr/bin/date | grep -E '^/bin/.*sh$|bash|elite$|vejeta|\.ark|iroffer'
   # calendar data like …bashans… = this false positive
   ```

4. **Cross-check with the second scanner:**

   ```bash
   sudo rkhunter --check --sk --rwo
   ```

#### When to take it seriously

- `dpkg -V` prints a line for one of these files (a `5` in the third
  column, as in `??5??????`, means its checksum differs), or
- the byte comparison reports MISMATCH, or
- the matched strings look like code or paths, not calendar data, or
- the five binaries come from the GNU coreutils.

Then investigate immediately (isolated host, known-good media). If the
checksums match and the strings are calendar data, it is this false
positive. **Do not suppress chkrootkit output; verify instead.**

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
can take **many minutes** — that is normal. The cron script
`etc/cron.daily/chkrootkit.sh` inherits the same runtime; linux-setup does
not install it (see
[I set a mail recipient and get no mail](#i-set-a-mail-recipient-and-get-no-mail)).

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
audit, 1800 seconds in the cron script, so a blocking chkdirs can no
longer hang an audit or the cron scan. harden runs no chkrootkit since
issue #151, and a quick audit (`--quick`) leaves it out.

To run only specific checks instead of the full sweep, call chkrootkit
with the check names (see `chkrootkit -h`), or run rkhunter with
`--enable <tests> --disable <tests>`.

---

### I set a mail recipient and get no mail

Setting a mail recipient sends no mail by itself. The setting
`mail.recipient` (Settings, System tab, "Mail recipient" in the GUI) is
written as `CHKROOTKIT_MAIL_TO` into `/etc/linux-setup/security.env`, by
the GUI when you save and by `harden`. The only file that reads it is the
cron script `etc/cron.daily/chkrootkit.sh`, and linux-setup does not install
that script. Apart from that script, nothing in linux-setup sends mail: the
daily check (`security-check.timer`) sends none. `make chkrootkit` runs the
script once from the checkout.

The script runs chkrootkit for at most 1800 seconds. When
`CHKROOTKIT_MAIL_TO` is set and `/usr/bin/mail` is there, it pipes the
output to `/usr/bin/mail`; otherwise it discards the output. A `mail`
elsewhere in `PATH` is not used.

To get the chkrootkit output by mail every day, install the script by hand,
from the checkout:

```bash
sudo install -m 0755 -o root -g root etc/cron.daily/chkrootkit.sh /etc/cron.daily/linux-setup-chkrootkit
```

It needs:

- a cron daemon that runs `/etc/cron.daily` (cron or anacron);
- `mail` at `/usr/bin/mail`, and a mail transfer agent that delivers to the
  address; on Debian and Ubuntu `harden` installs `mailutils`, which
  provides `mail`, and `scripts/install-mailutils.sh` installs a `mail`
  program;
- chkrootkit at `/usr/sbin/chkrootkit` (`scripts/install-chkrootkit.sh`).

The name has no `.sh`: on Debian and Ubuntu, cron and anacron run
`/etc/cron.daily` with `run-parts`, which skips a file whose name holds a
dot (run-parts(8)), and `/etc/cron.daily/chkrootkit` may already belong to
the distribution's chkrootkit package. To stop the mail, delete
`/etc/cron.daily/linux-setup-chkrootkit`.

---

### Falco alerts in the report (`falco.alerts`)

The finding `falco.alerts` says that Falco raised alerts of priority warning
or above in the period the check looks back on; what it reads and how is in
[Audit & Reporting](Audit-&-Reporting.md#falco-alerts). Nothing fixes it
automatically.

**List the alerts** with the command in the finding's solution (GUI:
Details; JSON: `.solution`), for example:

```bash
sudo journalctl --unit=falco-modern-bpf.service --since="2026-12-23 06:50:00 UTC" --priority=warning
```

Each line names the time, the priority and what Falco saw. An alert you can
explain (your own admin work, a package update) still counts until it is
older than the period; one you cannot explain is the reason to look at the
process, its parent and the files it touched.

**The detail names no rule:** Falco writes its alerts as text by default,
and the text does not carry the rule's name. With `json_output: true` in
Falco's configuration (`/etc/falco/falco.yaml`, or a file in
`/etc/falco/config.d`, which Falco 0.45.2 reads through `config_files`) the
alerts are JSON and the finding names the three rules that fired most.
linux-setup does not change this setting; note that `json_output` also turns
Falco's rule loading and validation results into JSON.

**The title says "at least":** the check reads at most the newest 10000
journal entries of the period, and counts the alerts among them.

**No finding although Falco raised alerts:** the check reads nothing when
the profile does not expect Falco, no Falco unit runs, or the journal cannot
be read (the run prints "could not be read"). Run as another user than root,
the journal may hide Falco's messages.

---

🧭 **Navigation:** ⬅️ [Previous: Development](Development.md) · 🏠 [Home](Home.md) · ➡️ [Next: Contributing](Contributing.md)
