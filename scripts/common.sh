#!/usr/bin/env bash
# scripts/common.sh
# Shared functions for distro detection, logging, and package management.
# Sourced by verify-security.sh and verify-security-json.sh.
# NOTE: Does NOT set -euo pipefail on purpose: it's a library, not a
# standalone script. Callers set their own shell options.

# Logging / output helpers
COLOR_OK="\033[32m"; COLOR_WARN="\033[33m"; COLOR_ERR="\033[31m"; COLOR_DIM="\033[90m"; COLOR_OFF="\033[0m"
ok()   { printf "${COLOR_OK}✔${COLOR_OFF} %s\n" "$*"; }
warn() { printf "⚠ ${COLOR_WARN}%s${COLOR_OFF}\n" "$*"; }
err()  { printf "✘ ${COLOR_ERR}%s${COLOR_OFF}\n" "$*"; }
dim()  { printf "${COLOR_DIM}%s${COLOR_OFF}\n" "$*"; }
log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }

# Detect OS ID (e.g., ubuntu, debian, arch, manjaro)
os_id() {
    . /etc/os-release 2>/dev/null || true
    echo "${ID:-unknown}"
}

# Detect package manager
pm_detect() {
    if command -v pacman >/dev/null 2>&1; then echo pacman; return; fi
    if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then echo apt; return; fi
    echo unknown
}

# Backward-compatible alias for existing callers
pm() {
    pm_detect
}

# Install packages based on detected package manager
pm_install() {
    case "$(pm_detect)" in
        pacman)
            sudo pacman -Syu --needed --noconfirm "$@"
            ;;
        apt)
            sudo apt-get update && sudo apt-get install -y "$@"
            ;;
        *)
            log "Unsupported distro: $(os_id)"
            exit 1
            ;;
    esac
}

# Package helpers
pkg_installed() {
    case "$(pm_detect)" in
        pacman) pacman -Qi "$1" >/dev/null 2>&1 ;;
        apt)    dpkg -s "$1" >/dev/null 2>&1 ;;
        *)      return 1 ;;
    esac
}

pkg_version() {
    case "$(pm_detect)" in
        pacman) pacman -Qi "$1" 2>/dev/null | awk -F': *' '/^Version/{print $2; exit}' ;;
        apt)    dpkg -s "$1" 2>/dev/null | awk -F': *' '/^Version/{print $2; exit}' ;;
        *)      echo "" ;;
    esac
}

suggest_install_line() {
    case "$(pm_detect)" in
        pacman) echo "sudo pacman -S --needed ${*}" ;;
        apt)    echo "sudo apt-get update && sudo apt-get install -y ${*}" ;;
        *)      echo "# Unsupported package manager" ;;
    esac
}

# --- apt update only when the package lists are not fresh (issue #151).
# harden and install-aide.sh follow this one rule. The paths and the limit
# are seams for tests.
#
# apt touches update-success-stamp after every successful update, through
# APT::Update::Post-Invoke-Success in /etc/apt/apt.conf.d/15update-stamp
# (package update-notifier-common). Without that file the newest list in
# the lists directory gives the age; apt dates a downloaded list with the
# server's time, so that age errs towards one update too many. No lists at
# all are not fresh.
APT_UPDATE_STAMP="${LS_APT_UPDATE_STAMP:-/var/lib/apt/periodic/update-success-stamp}"
APT_LISTS_DIR="${LS_APT_LISTS_DIR:-/var/lib/apt/lists}"
APT_LISTS_MAX_AGE="${LS_APT_LISTS_MAX_AGE:-21600}"

# "<n> <unit>" or "<n> <unit>s".
count_text() {
  if [[ "$1" == "1" ]]; then printf '1 %s\n' "$2"; else printf '%s %ss\n' "$1" "$2"; fi
}

# A limit in seconds as words, in whole hours or minutes where it has them.
limit_text() {
  local s="$1"
  if (( s > 0 && s % 3600 == 0 )); then
    count_text $((s / 3600)) hour
  elif (( s > 0 && s % 60 == 0 )); then
    count_text $((s / 60)) minute
  else
    count_text "$s" second
  fi
}

# An age in seconds as words, in minutes from one minute on.
age_text() {
  if (( $1 >= 60 )); then count_text $(($1 / 60)) minute; else count_text "$1" second; fi
}

# Set APT_LISTS_AGE to the age of the package lists in seconds and
# APT_LISTS_AGE_FROM to the file it was read from; both stay empty when
# there are no lists.
apt_lists_age() {
  APT_LISTS_AGE=""
  APT_LISTS_AGE_FROM=""
  local mtime="" from="" newest=""
  if [[ -f "$APT_UPDATE_STAMP" ]]; then
    mtime="$(stat -c %Y -- "$APT_UPDATE_STAMP" 2>/dev/null || true)"
    from="$APT_UPDATE_STAMP"
  elif [[ -d "$APT_LISTS_DIR" ]]; then
    # The lists themselves: apt's lock file and the partial directory are
    # none. %T@ is the modification time in seconds with a fractional part
    # (find(1)).
    newest="$(find "$APT_LISTS_DIR" -maxdepth 1 -type f ! -name lock -printf '%T@ %p\n' 2>/dev/null \
      | sort -n | tail -n 1 || true)"
    mtime="${newest%%.*}"
    from="${newest#* }"
  fi
  [[ "$mtime" =~ ^[0-9]+$ ]] || return 0
  APT_LISTS_AGE=$(( $(date +%s) - mtime ))
  APT_LISTS_AGE_FROM="$from"
}

# True when the package lists are younger than the limit. Says whether apt
# update runs or is skipped, and why. A limit that is not a number of
# seconds is no limit to keep: apt update runs.
apt_lists_fresh() {
  if [[ ! "$APT_LISTS_MAX_AGE" =~ ^(0|[1-9][0-9]*)$ ]]; then
    log "apt update runs: LS_APT_LISTS_MAX_AGE must be a number of seconds, not: $APT_LISTS_MAX_AGE"
    return 1
  fi
  apt_lists_age
  local limit
  limit="$(limit_text "$APT_LISTS_MAX_AGE")"
  if [[ -z "$APT_LISTS_AGE" ]]; then
    log "apt update runs: no package lists found (neither $APT_UPDATE_STAMP nor a list in $APT_LISTS_DIR)"
    return 1
  fi
  if (( APT_LISTS_AGE < 0 )); then
    log "apt update runs: the package lists are dated in the future ($APT_LISTS_AGE_FROM), which does not count as fresh"
    return 1
  fi
  if (( APT_LISTS_AGE >= APT_LISTS_MAX_AGE )); then
    log "apt update runs: the package lists are $(age_text "$APT_LISTS_AGE") old, the limit is $limit (age of $APT_LISTS_AGE_FROM)"
    return 1
  fi
  log "apt update skipped: the package lists are $(age_text "$APT_LISTS_AGE") old, the limit is $limit (age of $APT_LISTS_AGE_FROM)"
}

# Shared target lists
declare -a PKGS_BASE=(lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils falco)
case "$(pm_detect)" in
  pacman) PKG_AUDIT=(audit) ;;
  apt)    PKG_AUDIT=(auditd audispd-plugins) ;;
  *)      PKG_AUDIT=() ;;
esac
PKGS=("${PKGS_BASE[@]}" "${PKG_AUDIT[@]+"${PKG_AUDIT[@]}"}")

# The Falco driver units are alternatives: one of them runs Falco, the
# others stay masked or disabled. Verification treats the group as one service.
FALCO_SERVICES=(
  falco.service
  falco-bpf.service
  falco-modern-bpf.service
)

SERVICES=(
  auditd.service
  fail2ban.service
  security-check.timer
)

BINARIES=(falco lynis rkhunter chkrootkit ufw fail2ban-client auditctl ss lsof mail)

# What an earlier layout of this project put on a system outside its code
# tree: a weekly audit timer and its service, and the two launchers in
# /usr/bin that its units started (issue #69 removed the design from the
# repository). harden stops and disables the units, then backs up and
# removes exactly these files; audit and plan name them. The tree itself
# (EARLIER_LAYOUT_TREE) is reported only: the user removes it.
EARLIER_LAYOUT_UNITS=(linux-setup-audit.timer linux-setup-audit.service)
EARLIER_LAYOUT_FILES=(
  /etc/systemd/system/linux-setup-audit.timer
  /etc/systemd/system/linux-setup-audit.service
  /usr/bin/linux-setup-backend
  /usr/bin/linux-setupd
)
EARLIER_LAYOUT_TREE=/opt/linux-setup

# The files linux-setup backs up before it changes or removes them (issue
# #70): every path the scripts pass to backup_config or
# backup_config_if_changed, the default where a script takes the path from
# a variable, and the files of an earlier layout that harden removes. A
# restore (rollback.sh) copies a backup back onto one of these only, and
# only a backup of that file. backup_config names a backup by the file's
# name and the time, so no two of these may share a file name. A test
# compares this list with the scripts. A change of a system setting
# (apply_system_setting in backend/services.py) rewrites 20auto-upgrades,
# security.env and the timer override, which harden writes as well, and
# backs each up with these functions first. override.conf is a name any
# unit's drop-in may have: it is the only entry of that name, and the test
# keeps it so.
BACKED_UP_FILES=(
  /etc/ssh/sshd_config
  /etc/ssh/sshd_config.d/00-linux-setup.conf
  /etc/sysctl.d/99-linux-setup.conf
  /etc/fail2ban/jail.d/linux-setup.local
  /etc/audit/rules.d/linux-setup.rules
  /etc/apt/apt.conf.d/20auto-upgrades
  /etc/linux-setup/security.env
  /etc/systemd/system/security-check.timer.d/override.conf
  /etc/ufw/sysctl.conf
  /etc/ufw/ufw.conf
  /etc/default/ufw
  /etc/ufw/user.rules
  /etc/ufw/user6.rules
  /etc/falco/falco_rules.local.yaml
  /etc/aide/aide.conf
  "${EARLIER_LAYOUT_FILES[@]}"
)

# is_profile_name <value>: true when the value is a profile name. A profile
# is a name, never a path: 1 to 64 ASCII letters, digits, "_" and "-", the
# first a letter or digit. Whether security/profiles/<name>.conf exists is
# the caller's check. The characters are listed, not given as ranges: a
# range in a bracket expression follows the locale's collating sequence
# (bash(1), Pattern Matching). The same rule for Python:
# check_profile_name in backend/validation/names.py.
is_profile_name() {
  local name="${1-}"
  case "$name" in
    "" | [!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]*) return 1 ;;
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*) return 1 ;;
  esac
  [[ ${#name} -le 64 ]]
}

# is_user_name <value>: true when the value is a user name as passwd holds
# it: no whitespace, ":", "/" or ",", which would break the passwd entry,
# the line of a plan or a command printed for the admin. The same test as
# is_user_name in check-ssh-key-login.sh, which runs on its own and keeps
# its copy (tests/python/test_check_ssh_key_login.py binds the two); the
# ranges are read in the C locale, as the check reads them.
is_user_name() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9._][A-Za-z0-9._@-]*[$]?$ ]]
}

# is_mail_address <value>: true when the value is one e-mail address in the
# form mail.recipient takes: ASCII letters, digits, ".", "_", "+" and "-"
# before exactly one "@", the first a letter or digit and no empty part
# between dots; then labels of ASCII letters, digits and "-" (not first or
# last) joined by single dots; at most 64 characters before the "@" and 254
# in all (RFC 5321 section 4.5.3.1). Empty is not an address. The letters
# are listed, not given as ranges, which follow the locale's collating
# sequence (bash(1), Pattern Matching). The same rule for Python:
# is_mail_address in backend/validation/settings.py.
is_mail_address() {
  local value="${1-}"
  local an='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
  local label="[$an]([$an-]*[$an])?"
  local re="^[$an][${an}_+-]*(\\.[${an}_+-]+)*@${label}(\\.${label})*\$"
  [[ ${#value} -le 254 ]] || return 1
  [[ $value =~ $re ]] || return 1
  local local_part="${value%@*}"
  [[ ${#local_part} -le 64 ]]
}

# set_mail_recipient <file> <address>: set CHKROOTKIT_MAIL_TO in <file>, a
# file that root shells source (etc/cron.daily/chkrootkit.sh). Every line
# that sets it is replaced, or one is appended; every other line stays.
# <address> is empty (no mail) or passes is_mail_address, so the line is
# plain data for the shell; any other value is refused (return 1) before
# the file is touched. The file is rewritten in place with cat, so its owner
# and mode stay. apply_system_setting in backend/services.py
# writes the same line.
set_mail_recipient() {
  local file="$1" address="$2" line found=false tmp
  if [[ -n "$address" ]] && ! is_mail_address "$address"; then
    return 1
  fi
  tmp="$(mktemp)"
  if [[ -f "$file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == CHKROOTKIT_MAIL_TO=* ]]; then
        printf 'CHKROOTKIT_MAIL_TO="%s"\n' "$address"
        found=true
      else
        printf '%s\n' "$line"
      fi
    done < "$file" > "$tmp"
  fi
  if [[ "$found" != true ]]; then
    printf 'CHKROOTKIT_MAIL_TO="%s"\n' "$address" >> "$tmp"
  fi
  cat -- "$tmp" > "$file"
  rm -f -- "$tmp"
}

# backup_config <path>: copy a config file to the backup dir before it is
# changed (issue #70). Prints the created backup path; missing files are
# skipped silently. LS_BACKUP_DIR overrides the location (test seam). The
# backup is named <file name>_<YYYY-MM-DD>_<HHMMSS>, and a second or later
# backup of the same file name in the same second gets ".1", ".2" and so on
# after the stamp (is_backup_of). A file passed here belongs in
# BACKED_UP_FILES, or rollback.sh will not restore its backups.
# A backup is never overwritten: the copy is made under a hidden name of its
# own (mktemp) in the backup directory, then given its name with ln, which
# fails when the name exists (link(2): "If newpath exists, it will not be
# overwritten"; -T keeps ln from linking into a directory of that name).
# So two runs in the same second keep a backup each, and a backup's name
# never stands for a part of a copy. A copy that fails leaves nothing and
# returns 1.
backup_config() {
  local src="$1"
  [[ -f "$src" ]] || return 0
  local dir="${LS_BACKUP_DIR:-/var/backups/linux-setup}"
  install -d -m 0700 "$dir"
  local name stamp tmp dst n=0
  name="$(basename -- "$src")"
  stamp="$(date +%F_%H%M%S)"
  tmp="$(mktemp -- "$dir/.$name.XXXXXX")" || return 1
  if ! cp -a -- "$src" "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  dst="$dir/${name}_$stamp"
  until ln -T -- "$tmp" "$dst" 2>/dev/null; do
    # A taken name moves on to the next number; any other failure ends here.
    if [[ ! -e "$dst" && ! -L "$dst" ]]; then
      printf 'backup_config: cannot create the backup %s of %s\n' "$dst" "$src" >&2
      rm -f -- "$tmp"
      return 1
    fi
    n=$((n + 1))
    dst="$dir/${name}_$stamp.$n"
  done
  rm -f -- "$tmp"
  printf '%s\n' "$dst"
}

# is_backup_of <backup name> <file>: true when <backup name> is a name
# backup_config gives a backup of <file>: the file's name, "_", the stamp
# YYYY-MM-DD_HHMMSS and, for the second and later backup of one second, "."
# and a number from 1 without a leading zero. rollback.sh restores a backup
# only onto the file this binds it to. [[:digit:]] is 0 to 9 in every
# locale, unlike a range, and the digits 1 to 9 are listed for the same
# reason. The same rule for Python: is_backup_of in
# backend/validation/names.py.
is_backup_of() {
  local backup="${1-}" file="${2-}"
  local file_name="${file##*/}"
  local stamp="${backup#"${file_name}_"}"
  local re='^[[:digit:]]{4}-[[:digit:]]{2}-[[:digit:]]{2}_[[:digit:]]{6}(\.[123456789][[:digit:]]*)?$'
  [[ -n "$file_name" && "$stamp" != "$backup" && $stamp =~ $re ]]
}

# backup_config_if_changed <path> <new-content-file>: backup_config only
# when the file differs from what is about to replace it, so a repeated run
# does not add one more copy of the same content. A missing file has no
# backup either. Works as root and, through sudo, as a normal user (the
# installers call sudo themselves). A normal user hands the whole step to a
# root shell that sources this file again: the file may lie in a directory
# only root may enter (/etc/audit, mode 0750 where auditd is installed),
# where the user would take it for missing.
backup_config_if_changed() {
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    backup_config_if_changed_as_root "$1" "$2"
  else
    local envarg=()
    [[ -z "${LS_BACKUP_DIR:-}" ]] || envarg=(LS_BACKUP_DIR="$LS_BACKUP_DIR")
    sudo env "${envarg[@]+"${envarg[@]}"}" \
      bash -c 'source "$1" && backup_config_if_changed_as_root "$2" "$3"' _ "${BASH_SOURCE[0]}" "$1" "$2"
  fi
}

# The step of backup_config_if_changed, in the shell that may read the file.
backup_config_if_changed_as_root() {
  local src="$1" new="$2"
  [[ -f "$src" ]] || return 0
  ! cmp -s -- "$src" "$new" || return 0
  backup_config "$src" >/dev/null
}

# backup_drop_unchanged <backup> <path>: remove a backup made before a step
# when the step left <path> as it was. For steps whose result cannot be
# compared beforehand (ufw writes its own files). An empty <backup> (the file
# did not exist) is nothing to do.
backup_drop_unchanged() {
  local backup="$1" src="$2"
  [[ -n "$backup" && -f "$backup" ]] || return 0
  if cmp -s -- "$src" "$backup"; then
    rm -f -- "$backup"
  fi
}

# The systemd unit that runs sshd has one of two names: ssh.service on
# Debian and Ubuntu, sshd.service on Fedora, Arch and others. Debian's
# ssh.service names sshd.service as an alias in its [Install] section, but
# systemd creates an alias link only when the unit is enabled
# (systemd.unit(5), Alias=), and Ubuntu starts sshd through ssh.socket by
# default since 22.10, with ssh.service not enabled. The package itself
# links sshd.service to ssh.service only from openssh 1:9.9p1-3ubuntu1
# (its changelog). So the callers below ask for both names.

# ssh_unit_name: print the SSH unit systemd has loaded on this host,
# ssh.service or sshd.service, and fail when it has loaded neither
# (systemctl show prints LoadState=not-found for a unit without a unit file).
ssh_unit_name() {
  local unit state
  for unit in ssh.service sshd.service; do
    state="$(systemctl show -p LoadState --value "$unit" 2>/dev/null)" || continue
    if [[ "$state" == loaded ]]; then
      printf '%s\n' "$unit"
      return 0
    fi
  done
  return 1
}

# reload_ssh_unit: make a running sshd read its configuration again, through
# the SSH unit that runs it here, ssh.service or sshd.service, whichever is
# active (systemctl is-active is true only for a unit that runs,
# systemctl(1)); where sshd.service is an alias of ssh.service, the one
# unit is reloaded once. The unit's reload sends sshd SIGHUP
# (ExecReload= of ssh.service), on which sshd rereads its configuration
# (sshd(8)); open sessions keep running.
# Where neither unit runs, there is no sshd to tell and nothing is
# reloaded: sshd reads its configuration when it starts (sshd(8)), and
# with socket activation ssh.socket starts ssh.service at the next
# connection, so that start reads the changed files.
# It never starts, stops or restarts sshd. It fails with one line on stderr
# when the reload of a running unit fails, and when systemctl is missing,
# since then it cannot tell whether a reload was needed.
reload_ssh_unit() {
  local unit
  if ! command -v systemctl >/dev/null 2>&1; then
    printf 'systemctl not found: sshd was not reloaded; reload it by hand so that it reads the changed configuration\n' >&2
    return 1
  fi
  for unit in ssh.service sshd.service; do
    if systemctl is-active --quiet "$unit"; then
      if systemctl reload "$unit"; then
        return 0
      fi
      printf 'systemctl reload %s failed; reload it with sudo systemctl reload %s once the cause is fixed\n' "$unit" "$unit" >&2
      return 1
    fi
  done
  return 0
}

# --- Files and directories that root owns: written only when they differ
# (issue #151). A step that has nothing to change writes nothing, so a
# repeated harden leaves the status change time of what it installs as it
# was, and the AIDE baseline has nothing of harden's own to take in.
# install -C is not enough for that: it leaves the content alone, but sets
# owner and mode again, and chown and chmod mark the status change time for
# update even when nothing changes (GNU coreutils 9.4, src/install.c:
# install_file_in_file calls change_attributes after a copy it skipped;
# POSIX.1-2017, chown() and chmod()).

# root_file_differs <mode> <source> <destination>: true unless <destination>
# is a regular file, not a link, owned by root:root with the octal <mode>
# and the content of <source>. A destination that cannot be read counts as
# different, so that the caller installs it.
root_file_differs() {
  local mode="$1" src="$2" dst="$3" st
  [[ -f "$dst" && ! -L "$dst" ]] || return 0
  st="$(stat -c '%u %g %a' -- "$dst" 2>/dev/null)" || return 0
  [[ "$st" == "0 0 $(printf '%o' "$((8#$mode))")" ]] || return 0
  ! cmp -s -- "$src" "$dst"
}

# install_root_file <mode> <source> <destination>: install <source> at
# <destination>, root:root with <mode>, with the directories above it, when
# root_file_differs says that it differs; otherwise leave it untouched. As
# root, and through sudo as a normal user (the installers call sudo
# themselves).
install_root_file() {
  root_file_differs "$1" "$2" "$3" || return 0
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    install -D -m "$1" -o root -g root "$2" "$3"
  else
    sudo install -D -m "$1" -o root -g root "$2" "$3"
  fi
}

# install_root_dir <mode> <directory>: create <directory>, root:root with
# <mode>, or set them, unless it is a directory, not a link, that has them.
install_root_dir() {
  local st
  if [[ -d "$2" && ! -L "$2" ]] && st="$(stat -c '%u %g %a' -- "$2" 2>/dev/null)" \
    && [[ "$st" == "0 0 $(printf '%o' "$((8#$1))")" ]]; then
    return 0
  fi
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    install -d -m "$1" -o root -g root "$2"
  else
    sudo install -d -m "$1" -o root -g root "$2"
  fi
}

# --- What AIDE watches, and the lock of its baseline (issue #151).

# aide_watched_trees <aide.conf>: the trees the configuration adds to the
# database, one per line, each once: the path of every regular rule ("/"
# then the path, then the attributes) and every equals rule ("=/..."). A
# rule's path is a regular expression matched from the start of a path
# (aide.conf(5) of AIDE 0.19.2, RULES); one that holds a character with a
# meaning in a regular expression other than "." stands for the directory
# before that character. Only trees that exist are printed. Negative rules
# ("!", "-") are left out: a tree that holds one is searched whole.
aide_watched_trees() {
  local conf="$1" path special='[][\^$*+?(){}|]'
  awk '/^=?\// { p = $1; sub(/^=/, "", p); print p }' "$conf" 2>/dev/null |
    while IFS= read -r path; do
      if [[ "$path" =~ $special ]]; then
        path="${path%%"${BASH_REMATCH[0]}"*}"
        path="${path%/*}"
      fi
      path="${path%/}"
      [[ -n "$path" ]] || path=/
      if [[ -e "$path" || -L "$path" ]]; then
        printf '%s\n' "$path"
      fi
    done | awk '!seen[$0]++'
}

# The lock that keeps a renewal of the AIDE baseline (install-aide.sh) and
# an AIDE check (check-aide.sh) apart, below /run, which aide.conf excludes.
# AIDE 0.19.2 locks only the files it writes (src/be.c, be_init: fcntl
# F_SETLK on a database or report opened for writing), and a check writes
# neither, so a check could otherwise run while a renewal replaces the
# baseline and clears the last report. flock(1) is part of util-linux.
# LS_AIDE_LOCK is the seam of the path.
AIDE_LOCK="${LS_AIDE_LOCK:-/run/linux-setup-aide.lock}"

# write_defaults_file <repo> <log_dir> [<profile>]: write
# /etc/default/linux-setup, the EnvironmentFile= of security-check.service,
# root-owned with mode 0644, one KEY="value" line per key. The unit's
# ExecStart reads LOG_DIR, verify-security-json.sh reads LS_PROFILE; LS_REPO
# names the tree the file was written from. harden passes the profile it
# applies; install-security-timer.sh applies none and passes the one harden
# recorded, if any. Its callers, harden and
# install-security-timer.sh, run as root; a normal user's call writes
# through sudo. A file that already holds these lines is left untouched
# (install_root_file).
write_defaults_file() {
  local tmp rc=0
  tmp="$(mktemp)" || return 1
  {
    printf 'LS_REPO="%s"\n' "$1"
    printf 'LOG_DIR="%s"\n' "$2"
    if [[ -n "${3:-}" ]]; then
      printf 'LS_PROFILE="%s"\n' "$3"
    fi
  } > "$tmp" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    install_root_file 0644 "$tmp" /etc/default/linux-setup || rc=$?
  fi
  rm -f -- "$tmp"
  return "$rc"
}

# ufw writes these itself (ufw/backend.py, backend_iptables.py), so what a
# step that runs ufw changes in them cannot be compared beforehand. Before
# the step, backup_config_ufw_files backs up each of them that is there and
# keeps the backups' paths in UFW_BACKUPS (empty for a missing file); after
# it, backup_drop_unchanged_ufw_files removes the backups of the files the
# step left as they were. harden's firewall step, the fix firewall.disabled,
# install-ufw.sh and install-firewall.sh run ufw between the two. Both work
# as root and, through sudo, as a normal user (the installers call sudo
# themselves): a normal user hands the step to a root shell that sources
# this file again, as backup_config_if_changed does, since ufw keeps its
# rules files readable by root only.
UFW_FILES=(/etc/ufw/ufw.conf /etc/default/ufw /etc/ufw/user.rules /etc/ufw/user6.rules)
UFW_BACKUPS=()
backup_config_ufw_files() {
  local f
  UFW_BACKUPS=()
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    local envarg=() out
    [[ -z "${LS_BACKUP_DIR:-}" ]] || envarg=(LS_BACKUP_DIR="$LS_BACKUP_DIR")
    # One line per file, each after a "+", so that the empty path of a
    # missing file is a line too.
    out="$(sudo env "${envarg[@]+"${envarg[@]}"}" \
      bash -c 'source "$1" && backup_config_ufw_files && printf "+%s\n" "${UFW_BACKUPS[@]}"' _ "${BASH_SOURCE[0]}")" || return 1
    while IFS= read -r f; do
      UFW_BACKUPS+=("${f#+}")
    done <<< "$out"
    return 0
  fi
  for f in "${UFW_FILES[@]}"; do
    UFW_BACKUPS+=("$(backup_config "$f")") || return 1
  done
}

backup_drop_unchanged_ufw_files() {
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    sudo bash -c 'source "$1" && shift && UFW_BACKUPS=("$@") && backup_drop_unchanged_ufw_files' \
      _ "${BASH_SOURCE[0]}" "${UFW_BACKUPS[@]+"${UFW_BACKUPS[@]}"}"
    return
  fi
  local i
  for i in "${!UFW_FILES[@]}"; do
    backup_drop_unchanged "${UFW_BACKUPS[$i]:-}" "${UFW_FILES[$i]}"
  done
}

# sshd_effective_config: read the SSH server's effective configuration into
# SSHD_CONFIG, one lowercase keyword and its value per line (sshd(8)), and
# succeed only when sshd printed one. Every caller reads it here.
#
# sshd -T first. It prints the configuration only after the checks sshd
# runs before it starts, among them that the privilege separation directory
# exists (sshd.c, OpenSSH 9.6p1, lines 1981-2001); the SSH service creates
# that directory when it starts, so where the service has not run yet,
# sshd -T prints nothing. Then sshd -G: it prints the same configuration
# through the same function before those checks and before it loads the
# host keys (lines 1815-1816 and 1522-1535), and it needs no root. -G came
# with OpenSSH 9.3 (release notes of 9.3); an older sshd, such as 8.9 of
# Ubuntu 22.04, rejects it and prints nothing on standard output.
#
# SSHD_CONFIG_FROM names the command that printed the configuration.
# SSHD_CONFIG_ERROR holds the first line sshd -T wrote to standard error
# when it printed nothing, from a second run of it that keeps only that
# stream, so that nothing is written to a file. The function changes
# nothing on the system: the audit and plan stay read-only.
SSHD_CONFIG=""
SSHD_CONFIG_FROM=""
SSHD_CONFIG_ERROR=""
sshd_effective_config() {
  SSHD_CONFIG=""
  SSHD_CONFIG_FROM=""
  SSHD_CONFIG_ERROR=""
  SSHD_CONFIG="$(sshd -T 2>/dev/null)" || SSHD_CONFIG=""
  if [[ -n "$SSHD_CONFIG" ]]; then
    SSHD_CONFIG_FROM="sshd -T"
    return 0
  fi
  SSHD_CONFIG_ERROR="$(sshd -T 2>&1 >/dev/null)" || true
  SSHD_CONFIG_ERROR="${SSHD_CONFIG_ERROR%%$'\n'*}"
  SSHD_CONFIG="$(sshd -G 2>/dev/null)" || SSHD_CONFIG=""
  if [[ -n "$SSHD_CONFIG" ]]; then
    SSHD_CONFIG_FROM="sshd -G"
    return 0
  fi
  return 1
}

# ensure_sshd_runtime_dir: create the privilege separation directory that
# sshd -t and sshd -T need before they accept the configuration, as the
# distribution does when the SSH service starts: owner root, mode 0755
# (RuntimeDirectory=sshd and RuntimeDirectoryMode=0755 in ssh.service, and
# check_privsep_dir in /etc/init.d/ssh, of openssh-server). So a validation
# judges the configuration, not whether the service runs. For the modes
# that change the system (harden and the fixes) and the restore of an SSH
# file (rollback.sh), as root. Whatever is at
# the path already stays as it is, and the directory is never removed: a
# running sshd needs it for every new connection. Nothing to do without an
# SSH server. LS_SSHD_RUNTIME_DIR is the test seam for the path; sshd itself
# always checks /run/sshd.
ensure_sshd_runtime_dir() {
  local dir="${LS_SSHD_RUNTIME_DIR:-/run/sshd}"
  command -v sshd >/dev/null 2>&1 || return 0
  [[ ! -e "$dir" && ! -L "$dir" ]] || return 0
  if install -d -m 0755 -o root -g root "$dir"; then
    log "Created $dir (owner root, mode 0755), which sshd needs to check its configuration; the SSH service creates it when it starts"
  else
    warn "Could not create $dir; sshd cannot check its configuration without it"
  fi
  return 0
}
