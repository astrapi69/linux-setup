#!/usr/bin/env bash
# Provision full security stack from this repo (Ubuntu/Debian focused).
# Idempotent: safe to re-run. Requires root.
# Modes: audit (read-only checks + report), harden (provision once), fix
# (targeted fix only). See issue #5 for the mode semantics contract.

# Parse args
MODE="harden"
PROFILE="desktop"
QUICK=false
TARGET=""

while [[ $# -gt 0 ]]; do
  case $1 in
    audit|harden|fix|plan) MODE="$1" ;;
    --profile) PROFILE="$2"; shift ;;
    --quick) QUICK=true ;;
    --fix) TARGET="$2"; shift ;;  # for "fix --fix id"
  esac
  shift
done

set -euo pipefail

# Shared helpers (backup_config etc., issue #70). Sourced before the
# script's own log/warn/die definitions below so those take precedence.
# shellcheck source=./common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# Logging helpers (defined early so the root check can use die).
log()  { printf '\033[1;34m== %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

# --- root check FIRST, before any side effects (issue #149).
# plan mode is read-only and needs no root.
if [[ "$MODE" != "plan" ]]; then
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run as root: sudo bash $0"
fi

# A profile is a name, never a path (is_profile_name in common.sh), checked
# before the run writes anything. Whether security/profiles has its file is
# checked where the profile is read (Unknown profile).
if ! is_profile_name "$PROFILE"; then
  die "Not a profile name (available: desktop, server, minimal)"
fi

LOG_DIR="/var/log/linux-setup"
# The stamp in the names of this run's log and JSON. The backend
# (run_provision) chooses one that no other run has used and hands it over
# in LS_RUN_STAMP, so that it reads the JSON of this run and of no other.
# Only a value of exactly that form counts, the digits listed one by one;
# any other value is ignored and the clock gives the stamp, as for a run
# started without the backend.
if [[ "${LS_RUN_STAMP:-}" =~ ^[0123456789]{4}-[0123456789]{2}-[0123456789]{2}_[0123456789]{6}$ ]]; then
  TS="$LS_RUN_STAMP"
else
  TS="$(date +%F_%H%M%S)"
fi
LOG_FILE="$LOG_DIR/provision-security_${TS}.log"
JSON_FILE="$LOG_DIR/provision-security_${TS}.json"

# The human-readable report goes to the home of the invoking user. Through
# sudo, HOME is /root and SUDO_USER names that user; the daemon sets both
# the same way for its caller. SUDO_USER counts only when it names an
# account here other than root: REPORT_UID and REPORT_GID then hold that
# account's ids, and a process with them writes the report (see
# write_report_copy). Without such a user they stay empty and the report
# goes to $HOME, written by root, and only when that home is root's alone
# (see root_only_dir).
USER_HOME="$HOME"
REPORT_USER=""
REPORT_UID=""
REPORT_GID=""
if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]] \
  && report_pw="$(getent passwd -- "$SUDO_USER")"; then
  IFS=: read -r pw_name _ pw_uid pw_gid _ pw_home _ <<< "$report_pw"
  # getent also answers a number with the account of that uid; only the
  # entry of exactly this name with a home of its own counts, and only a
  # plain user name (is_user_name): the name goes into the plan's lines, the
  # SSH findings and a command printed for the admin.
  if [[ "$pw_name" == "$SUDO_USER" && "$pw_uid" =~ ^[0-9]+$ && "$pw_uid" != 0 \
    && "$pw_gid" =~ ^[0-9]+$ && "$pw_home" == /* ]] && is_user_name "$pw_name"; then
    REPORT_USER="$pw_name"
    REPORT_UID="$pw_uid"
    REPORT_GID="$pw_gid"
    if [[ "$HOME" == "/root" ]]; then
      USER_HOME="$pw_home"
    fi
  fi
fi

SUMMARY_MD="$USER_HOME/linux-setup-report/latest.md"

# plan mode is read-only and runs without root: no log dirs, no report
# writes, no output tee (issue #86).
if [[ "$MODE" != "plan" ]]; then
  mkdir -p "$LOG_DIR"

  # Record all output (stdout + stderr) to both console and log file
  if [[ /dev/stdout -ef "$LOG_FILE" ]]; then
    # Standard output already is this log (a run through the backend,
    # run_provision): a tee onto the same file would write the end of the
    # output into it a second time.
    exec 2>&1
  else
    exec > >(tee -a "$LOG_FILE") 2>&1
  fi

  # Initialize JSON
  echo '{}' > "$JSON_FILE"
fi

# The start of a harden run, before its first change: the end of the run
# renews the AIDE baseline only when something AIDE watches changed after
# it (aide_renewal_reason). A file in the temporary directory, which
# aide.conf excludes.
HARDEN_START_MARK=""
if [[ "$MODE" == "harden" ]]; then
  HARDEN_START_MARK="$(mktemp)"
fi

# Helper: set one top-level key of the run JSON to a string value. The key
# must be a plain identifier (a letter or "_", then letters, digits or "_");
# there is no dotted path. Any other key is refused with an error on stderr
# and status 1, and the JSON stays as it was.
json_set() {
  local key="$1" value="$2"
  if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    printf 'json_set: the key must be a plain identifier (a letter or _, then letters, digits or _), not "%s"\n' "$key" >&2
    return 1
  fi
  jq --arg k "$key" --arg v "$value" '.[$k] = $v' \
    "$JSON_FILE" > "${JSON_FILE}.tmp" && mv "${JSON_FILE}.tmp" "$JSON_FILE"
}

# Helper: append to JSON array
json_append() {
  local key="$1" value="$2"
  jq --arg k "$key" --argjson v "$value" '
    (.[$k] // []) as $arr | .[$k] = ($arr + [$v])
  ' "$JSON_FILE" > "${JSON_FILE}.tmp" && mv "${JSON_FILE}.tmp" "$JSON_FILE"
}

# Helper: simple top-level JSON key (backward compat)
json_add() {
  local key="$1" value="$2"
  jq --arg k "$key" --arg v "$value" '.[$k] = $v' "$JSON_FILE" > "${JSON_FILE}.tmp" && mv "${JSON_FILE}.tmp" "$JSON_FILE"
}

# --- preflight: hard dependencies (issue #124). jq is needed from the
# first JSON write; python3 for reports/plan. Fail fast before any change.
command -v python3 >/dev/null 2>&1 || die "python3 is required but not installed. Install it first (e.g. sudo apt-get install -y python3)"
if [[ "$MODE" != "plan" ]] && ! command -v jq >/dev/null 2>&1; then
  if [[ ${EUID:-$(id -u)} -eq 0 ]] && command -v apt-get >/dev/null 2>&1; then
    log "Installing missing dependency: jq"
    apt-get update -y && apt-get install -y jq || true
  fi
  command -v jq >/dev/null 2>&1 || die "jq is required but not installed. Install it first (e.g. sudo apt-get install -y jq)"
fi

# --- repo paths
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SEC_DIR="${REPO_ROOT}/security"
CFG_DIR="${SEC_DIR}/config"
SYS_DIR="${SEC_DIR}/systemd"

# --- profile (issues #71, #73): defaults, then the profile file overrides
ENABLE_FALCO=true
ENABLE_AIDE=true
UFW_DEFAULT_OUTGOING=allow
PROFILE_FILE="${SEC_DIR}/profiles/${PROFILE}.conf"
if [[ ! -f "$PROFILE_FILE" ]]; then
  die "Unknown profile: $PROFILE (available: desktop, server, minimal)"
fi
# shellcheck source=/dev/null
source "$PROFILE_FILE"
log "Profile: $PROFILE (falco=$ENABLE_FALCO aide=$ENABLE_AIDE outgoing=$UFW_DEFAULT_OUTGOING)"

# --- setup steps that harden skips when their effect is there (issue #151).
# A security check always runs fresh; a setup step may be skipped when its
# effect is already present. The paths and the limit are seams for tests.
#
# apt update: the package lists and their age limit are read as common.sh
# says (apt_lists_fresh); a limit that is not a number ends the run here,
# before it changes anything.
[[ "$APT_LISTS_MAX_AGE" =~ ^(0|[1-9][0-9]*)$ ]] \
  || die "LS_APT_LISTS_MAX_AGE must be a number of seconds, not: $APT_LISTS_MAX_AGE"
# rkhunter --propupd: rkhunter keeps the file properties it compares in
# rkhunter.dat below its DBDIR (/etc/rkhunter.conf: DBDIR=/var/lib/rkhunter/db);
# dpkg rewrites its status file whenever a package changes.
RKHUNTER_DAT="${LS_RKHUNTER_DAT:-/var/lib/rkhunter/db/rkhunter.dat}"
DPKG_STATUS="${LS_DPKG_STATUS:-/var/lib/dpkg/status}"

# UFW reads its own sysctl file (IPT_SYSCTL in /etc/default/ufw, by default
# /etc/ufw/sysctl.conf) when it starts the firewall, and that file overrides
# /etc/sysctl.d (ufw-framework(8), KERNEL PARAMETERS). It ships
# log_martians=0 where the baseline wants 1. LS_UFW_SYSCTL_CONF is the test
# seam for the path.
UFW_SYSCTL_CONF="${LS_UFW_SYSCTL_CONF:-/etc/ufw/sysctl.conf}"
SYSCTL_BASELINE="${CFG_DIR}/sysctl-hardening.conf"
# UFW's own configuration, whose ENABLED says whether UFW starts at boot
# (ufw.conf(5)). LS_UFW_CONF is the test seam for the path.
UFW_CONF="${LS_UFW_CONF:-/etc/ufw/ufw.conf}"

# Read the baseline and UFW's file (keys with slashes there, with dots and
# spaces around "=" in the baseline; compared normalized). mode "list" prints
# the dotted name of each key that an active line of UFW's file sets to a
# value other than the baseline's; mode "rewrite" prints UFW's file with the
# value of exactly those lines replaced, every other line as it is.
ufw_sysctl_filter() {
  awk -v mode="$1" '
    function trim(s) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", s); return s }
    NR == FNR {
      if ($0 ~ /^[ \t]*[#;]/ || index($0, "=") == 0) next
      k = trim(substr($0, 1, index($0, "=") - 1))
      base[k] = trim(substr($0, index($0, "=") + 1))
      next
    }
    {
      if ($0 !~ /^[ \t]*[#;]/ && index($0, "=") > 0) {
        k = trim(substr($0, 1, index($0, "=") - 1))
        gsub("/", ".", k)
        v = trim(substr($0, index($0, "=") + 1))
        if ((k in base) && base[k] != v) {
          if (mode == "list") { print k; next }
          match($0, /=[ \t]*/)
          print substr($0, 1, RSTART + RLENGTH - 1) base[k]
          next
        }
      }
      if (mode == "rewrite") print
    }' "$SYSCTL_BASELINE" "$UFW_SYSCTL_CONF"
}

# The dotted names of the keys UFW's file would override, nothing when the
# file or the baseline is missing or they agree.
ufw_sysctl_overrides() {
  [[ -f "$SYSCTL_BASELINE" && -f "$UFW_SYSCTL_CONF" ]] || return 0
  ufw_sysctl_filter list
}

# The files of an earlier layout (EARLIER_LAYOUT_FILES, common.sh) that are
# still there, one per line: a regular file or a link at one of those fixed
# paths, nothing else.
earlier_layout_present() {
  local f
  for f in "${EARLIER_LAYOUT_FILES[@]}"; do
    if [[ -L "$f" || -f "$f" ]]; then
      printf '%s\n' "$f"
    fi
  done
}

# remove_earlier_layout - stop and disable the units of an earlier layout,
# back up and remove each of its files that is there, and reload systemd
# once when a unit file went. Does nothing and says nothing when none is
# there. A file it could not remove stays; record_earlier_layout reports it.
remove_earlier_layout() {
  local present f u removed_unit=false
  present="$(earlier_layout_present)"
  [[ -n "$present" ]] || return 0
  log "Removing the units and launchers of an earlier layout"
  for u in "${EARLIER_LAYOUT_UNITS[@]}"; do
    if [[ -L "/etc/systemd/system/$u" || -f "/etc/systemd/system/$u" ]]; then
      systemctl disable --now "$u" || warn "Could not stop and disable $u"
    fi
  done
  while IFS= read -r f; do
    if backup_config "$f" >/dev/null && rm -f -- "$f"; then
      log "Removed $f (backed up)"
      case "$f" in /etc/systemd/system/*) removed_unit=true ;; esac
    else
      warn "Could not back up and remove $f"
    fi
  done <<< "$present"
  if [[ "$removed_unit" == "true" ]]; then
    systemctl daemon-reload
  fi
}

# record_earlier_layout - the findings about an earlier layout: its files
# that are still there (an audit changes nothing; after harden, what it
# could not remove) and its code tree, which only the user removes.
record_earlier_layout() {
  local present
  present="$(earlier_layout_present | paste -sd' ' -)"
  if [[ -n "$present" ]]; then
    json_append "findings" "$(jq -n -c --arg files "$present" --arg backups "${LS_BACKUP_DIR:-/var/backups/linux-setup}" \
      '{id: "setup.earlier_units_present",
        title: ("Units and launchers of an earlier linux-setup layout are installed: " + $files),
        severity: "high", status: "unfixed", source: "setup",
        solution: ("Run harden: it stops and disables the earlier units, backs up each of these files to " + $backups + " and removes it.")}')"
  fi
  if [[ -e "$EARLIER_LAYOUT_TREE" || -L "$EARLIER_LAYOUT_TREE" ]]; then
    json_append "findings" "$(jq -n -c --arg tree "$EARLIER_LAYOUT_TREE" \
      '{id: "setup.earlier_tree_present",
        title: ("The code of an earlier linux-setup layout is still in " + $tree),
        severity: "medium", status: "unfixed", source: "setup",
        solution: ("Nothing of linux-setup starts from " + $tree + " once harden has removed the units and launchers of the earlier layout. Review the directory and remove it yourself when nothing in it is needed any more.")}')"
  fi
}

# --- the SSH baseline and key login
#
# The SSH baseline sets PasswordAuthentication no and PermitRootLogin no;
# with no, root cannot log in over SSH at all, with a key neither
# (sshd_config(5)). On a machine reached over SSH only with a password or
# only as root that ends the access. So harden applies it only when
# check-ssh-key-login.sh says that the invoking user (REPORT_USER, else
# root) can log in over SSH with a key, and otherwise leaves SSH exactly as
# it is: no drop-in written or removed, no reload. A drop-in of an earlier
# run stays in place and in force then, and the plan and the finding say so.
SSH_DROPIN_SRC="${CFG_DIR}/ssh/00-linux-setup.conf"
SSH_DROPIN_DST=/etc/ssh/sshd_config.d/00-linux-setup.conf
# What the check cannot see of the drop-in itself, and what to do about it:
# one sentence for the plan note, the log of harden and the Hardening Guide
# (tests/python/test_plan_ssh_note.py binds the guide to it). The values
# are those of security/config/ssh/00-linux-setup.conf and of the [sshd]
# jail in security/config/fail2ban/jail.local (findtime from its DEFAULT).
SSH_SECOND_SESSION_NOTE="The drop-in also allows 3 authentication attempts per connection (MaxAuthTries 3), and the Fail2ban jail of linux-setup bans an address for 24 hours after 3 failed logins within 10 minutes: a client that offers several other keys first can be cut off and banned. Before you close the session you work in, log in again with your key in a second session; reloading sshd leaves open sessions running."
SSH_BASELINE_NOTE="Switches off password login and root login over SSH (PasswordAuthentication no, PermitRootLogin no). Key login as a user other than root must work before applying: on a machine reached over SSH only with a password or only as root, applying ends that access. ${SSH_SECOND_SESSION_NOTE}"
SSH_DROPIN_KEPT_NOTE="The drop-in ${SSH_DROPIN_DST} of an earlier run stays in place and in force; harden does not remove it."
SSH_KEY_LOGIN_LINE=""
# Seconds the check may take, each time it is asked (LS_SSH_KEY_LOGIN_TIME_LIMIT,
# 1 to 9999, default 60).
SSH_KEY_LOGIN_TIME_LIMIT="${LS_SSH_KEY_LOGIN_TIME_LIMIT:-60}"
if [[ ! "$SSH_KEY_LOGIN_TIME_LIMIT" =~ ^[1-9][0-9]{0,3}$ ]]; then
  SSH_KEY_LOGIN_TIME_LIMIT=60
fi

# kill_session <sid>: ends every process of session <sid> with SIGKILL.
# The check runs in a session of its own; a process group is not enough,
# because the check's own timeout puts the reading of the key files in a
# process group of its own (timeout(1) without --foreground). Repeats until
# a pass finds no process, at most ten times, a tenth of a second apart. A
# zombie (state Z) has ended already and only waits for its parent: it does
# not count.
kill_session() {
  local sid="$1" stat pid content rest found pass
  local -a fields
  for pass in 1 2 3 4 5 6 7 8 9 10; do
    found=0
    for stat in /proc/[0-9]*/stat; do
      pid="${stat#/proc/}"
      pid="${pid%/stat}"
      content=""
      { content="$(<"$stat")"; } 2>/dev/null || true
      # The command name stands in parentheses and may hold any character,
      # ") " and newlines included; the fields after it follow the last
      # ") ": state, ppid, pgrp, session (proc(5)). The whole file is read,
      # not only its first line.
      [[ "$content" == *") "* ]] || continue
      rest="${content##*) }"
      read -ra fields <<<"$rest"
      if [[ "${fields[3]:-}" == "$sid" && "${fields[0]:-}" != "Z" ]]; then
        kill -KILL "$pid" 2>/dev/null || true
        found=1
      fi
    done
    if ((found == 0)); then
      return 0
    fi
    sleep 0.1
  done
  warn "processes of the key login check (session $sid) were still there after ${pass} passes"
}

# Ask check-ssh-key-login.sh whether the invoking user can log in over SSH
# with a key, within SSH_KEY_LOGIN_TIME_LIMIT seconds. Leaves its line (yes,
# no or cannot tell, and why) in SSH_KEY_LOGIN_LINE and succeeds only on
# yes. The check runs in a session of its own (setsid), which prints its
# session id first; when the time limit strikes, the answer is "cannot
# tell" and no process of that session is left.
ssh_key_login_check() {
  local rc=0 out sid
  out="$(setsid -w bash -c 'printf "%s\n" "$$" && exec timeout -k 5 "$@"' check-ssh-key-login \
    "$SSH_KEY_LOGIN_TIME_LIMIT" bash "${SCRIPT_DIR}/check-ssh-key-login.sh" \
    ${REPORT_USER:+"$REPORT_USER"} </dev/null)" || rc=$?
  sid="${out%%$'\n'*}"
  if [[ "$out" == *$'\n'* ]]; then
    out="${out#*$'\n'}"
  else
    out=""
  fi
  if [[ "$rc" -eq 124 || "$rc" -eq 137 ]]; then
    if [[ "$sid" =~ ^[1-9][0-9]*$ ]]; then
      kill_session "$sid"
    fi
    SSH_KEY_LOGIN_LINE="cannot tell: check-ssh-key-login.sh did not answer within ${SSH_KEY_LOGIN_TIME_LIMIT} s"
    return 1
  fi
  SSH_KEY_LOGIN_LINE="${out%%$'\n'*}"
  SSH_KEY_LOGIN_LINE="${SSH_KEY_LOGIN_LINE//$'\t'/ }"
  SSH_KEY_LOGIN_LINE="${SSH_KEY_LOGIN_LINE//[[:cntrl:]]/?}"
  if [[ -z "$SSH_KEY_LOGIN_LINE" ]]; then
    SSH_KEY_LOGIN_LINE="cannot tell: check-ssh-key-login.sh answered nothing (exit $rc)"
  fi
  [[ "$rc" -eq 0 && "$SSH_KEY_LOGIN_LINE" == "yes: "* ]]
}

# Why the baseline is not applied, from SSH_KEY_LOGIN_LINE.
ssh_key_login_reason() {
  printf 'key login over SSH as %s is not confirmed (%s)' "${REPORT_USER:-root}" "$SSH_KEY_LOGIN_LINE"
}

# The fix for ssh.password_auth_enabled, when the check does not say yes:
# the text a person agrees to before it is applied all the same, with the
# check's answer of now, from SSH_KEY_LOGIN_LINE. It is the one consent text
# of that fix: the run JSON carries it as fix_consent, the CLI shows it and
# hands it back in LS_SSH_FIX_CONSENT, and the GUI shows it in the result.
ssh_fix_consent_text() {
  printf 'Key login over SSH as %s is not confirmed (%s). This fix switches password login over SSH off although no working key login was found: a machine reached only over SSH can then no longer be entered.' \
    "${REPORT_USER:-root}" "$SSH_KEY_LOGIN_LINE"
}
SSH_FIX_DELIBERATELY="To apply it all the same, run sudo linux-setup fix ssh.password_auth_enabled on a terminal and agree to this text there."

# What makes a later harden apply the baseline.
ssh_key_login_advice() {
  if [[ -n "$REPORT_USER" ]]; then
    printf 'To apply it, make key login over SSH as %s work (for example with a public key in ~%s/.ssh/authorized_keys), check it with sudo bash scripts/check-ssh-key-login.sh %s and run harden again.' \
      "$REPORT_USER" "$REPORT_USER" "$REPORT_USER"
  else
    printf 'To apply it, run harden through sudo as the user who logs in over SSH with a key, not as root (the baseline switches root login off), after checking that login with sudo bash scripts/check-ssh-key-login.sh USER.'
  fi
}

# The detail of ssh.baseline_not_applied when key login was confirmed but
# sshd -t refused the configuration, before or with the drop-in.
SSH_BASELINE_REFUSED_DETAIL="The SSH baseline switches off password login and root login over SSH (PasswordAuthentication no, PermitRootLogin no). harden installs it only when sshd -t accepts the SSH configuration before the drop-in and with it, and reloads sshd only then. This run did not get both, so harden did not reload sshd and left the drop-in as it was before the run; the title says which of the two sshd -t refused, and sudo sshd -t shows why."
# The finding of a harden run that left SSH as it was: ssh.baseline_not_applied
# with the title $1 and, when given, the detail $2 (otherwise the detail for
# a key login over SSH that was not confirmed).
ssh_baseline_not_applied_finding() {
  local detail="${2:-The SSH baseline switches off password login and root login over SSH (PasswordAuthentication no, PermitRootLogin no). harden applies it only when scripts/check-ssh-key-login.sh confirms that the invoking user can log in over SSH with a key. This run did not confirm it, so harden did not apply the baseline: it wrote no drop-in, removed none and did not reload sshd. The separate fix for ssh.password_auth_enabled asks the same check and, without a yes, switches password login off only when it is applied on its own on a terminal and its consent text is agreed to.}"
  jq -n -c --arg title "$1" --arg detail "$detail" '{id: "ssh.baseline_not_applied", title: $title, severity: "high", status: "unfixed", source: "ssh", detail: $detail}'
}

# --- plan mode (issue #86): read-only preview of what harden would do.
# Emits a JSON action plan for the GUI/CLI consent flow; changes nothing.
if [[ "$MODE" == "plan" ]]; then
  PLAN_OUT="${LS_PLAN_OUT:-${HOME}/tmp/linux_setup_plan.json}"
  mkdir -p -- "$(dirname -- "$PLAN_OUT")"
  PLAN_TMP="$(mktemp -d)"
  plan_cleanup() { rm -rf -- "$PLAN_TMP"; }
  trap plan_cleanup EXIT
  ACTIONS="$PLAN_TMP/actions.tsv"
  : > "$ACTIONS"
  # One action of the plan: type, target, action, detail and, optionally, a
  # note that says in words what the action means for the user; it becomes
  # the key "note" of the action.
  plan_add() {
    if [[ -n "${5:-}" ]]; then
      printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >> "$ACTIONS"
    else
      printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$ACTIONS"
    fi
  }

  PLAN_PKGS=(lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils auditd audispd-plugins unattended-upgrades apt-listchanges apparmor apparmor-utils)
  if [[ "$ENABLE_FALCO" == "true" ]]; then PLAN_PKGS+=(falco); fi
  if [[ "$ENABLE_AIDE" == "true" ]]; then PLAN_PKGS+=(aide); fi
  for p in "${PLAN_PKGS[@]}"; do
    if ! pkg_installed "$p"; then plan_add package "$p" install ""; fi
  done
  # The steps harden runs only when their effect is not there, and the
  # scans it leaves to audit (issue #151). Fixed texts: the daemon binds
  # the consent to this plan, which must not change with the clock.
  plan_add package-lists "apt update" conditional "only when the package lists are older than $(limit_text "$APT_LISTS_MAX_AGE"); when the install fails with lists that were not updated, apt update runs and the install is tried again"
  plan_add database rkhunter-properties conditional "rkhunter --propupd, only when packages changed since the last one or there is no property database yet"
  plan_add scan lynis not-run "harden does not scan; audit runs Lynis"
  plan_add scan chkrootkit not-run "harden does not scan; audit runs chkrootkit, a quick audit leaves it out"

  # The config action for a destination file (create, unchanged or update)
  # from its source, with a note when one is given as the third argument.
  plan_config() {
    local src="$1" dst="$2" note="${3:-}"
    [[ -f "$src" ]] || return 0
    if [[ ! -f "$dst" ]]; then
      plan_add config "$dst" create "$src" "$note"
    elif cmp -s "$src" "$dst"; then
      plan_add config "$dst" unchanged "$src" "$note"
    else
      plan_add config "$dst" update "$src" "$note"
    fi
  }
  plan_config "${CFG_DIR}/fail2ban/jail.local" /etc/fail2ban/jail.d/linux-setup.local
  plan_config "${CFG_DIR}/audit.rules" /etc/audit/rules.d/linux-setup.rules
  plan_config "${CFG_DIR}/sysctl-hardening.conf" /etc/sysctl.d/99-linux-setup.conf
  # The SSH baseline (see ssh_key_login_check): the preview says in words
  # what it switches off and whether harden applies it. Without root it
  # cannot ask (sshd -T needs root) and says that harden decides; where
  # harden will leave SSH as it is, the entry is unchanged and its note says
  # why. The texts change only with the machine: the daemon binds the
  # consent to this plan, so a changed answer ends in a new preview.
  if [[ -f "$SSH_DROPIN_SRC" ]]; then
    if ! command -v sshd >/dev/null 2>&1; then
      plan_add config "$SSH_DROPIN_DST" unchanged "$SSH_DROPIN_SRC" \
        "Not applied: no SSH server is installed here (sshd not found), so harden leaves SSH as it is and there is no SSH login to change. Run harden again after installing openssh-server to apply the SSH baseline."
    elif [[ ${EUID:-$(id -u)} -ne 0 ]]; then
      plan_config "$SSH_DROPIN_SRC" "$SSH_DROPIN_DST" \
        "${SSH_BASELINE_NOTE} harden applies it only when the invoking user can log in over SSH with a key (scripts/check-ssh-key-login.sh) and leaves SSH as it is otherwise; this preview ran without root and could not check that."
    elif ssh_key_login_check; then
      plan_config "$SSH_DROPIN_SRC" "$SSH_DROPIN_DST" \
        "${SSH_BASELINE_NOTE} Checked for this preview: ${SSH_KEY_LOGIN_LINE#yes: }."
    else
      ssh_kept_note=""
      if [[ -e "$SSH_DROPIN_DST" ]]; then
        ssh_kept_note=" ${SSH_DROPIN_KEPT_NOTE}"
      fi
      plan_add config "$SSH_DROPIN_DST" unchanged "$SSH_DROPIN_SRC" \
        "Not applied: harden leaves SSH as it is, because $(ssh_key_login_reason). The SSH baseline switches off password login and root login over SSH, so applying it could end SSH access. $(ssh_key_login_advice)${ssh_kept_note}"
    fi
  fi
  if [[ "$ENABLE_FALCO" == "true" ]]; then
    plan_config "${CFG_DIR}/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
    plan_add service falco enable "install-falco.sh selects the unit"
  fi
  if [[ "$ENABLE_AIDE" == "true" ]]; then
    plan_config "${CFG_DIR}/aide.conf" /etc/aide/aide.conf
    plan_add database aide-baseline initialize "baseline database, taken at the end, renewed on later runs"
  fi

  for s in auditd fail2ban apparmor; do
    if systemctl is-active --quiet "$s" 2>/dev/null; then
      plan_add service "$s" already-active ""
    else
      plan_add service "$s" enable ""
    fi
  done
  plan_add timer security-check.timer install-enable "daily 07:00, root-owned scripts"
  while IFS= read -r f; do
    case "$f" in
      /etc/systemd/system/*) plan_add file "$f" remove "unit of an earlier layout: stopped, disabled, backed up, removed" ;;
      *) plan_add file "$f" remove "launcher of an earlier layout: backed up, removed" ;;
    esac
  done < <(earlier_layout_present)

  # Read without root: a file this user cannot read plans as no change
  # instead of ending the plan (set -e), harden reads it as root.
  ufw_overrides="$(ufw_sysctl_overrides 2>/dev/null | paste -sd, -)" || ufw_overrides=""
  if [[ -n "$ufw_overrides" ]]; then
    plan_add config "$UFW_SYSCTL_CONF" update "set the values of the sysctl baseline that UFW's file overrides (before enabling): ${ufw_overrides//,/, }"
  fi
  plan_add firewall ufw apply "allow the SSH server's ports (before enabling)"
  plan_add firewall ufw apply "enable"
  plan_add firewall ufw apply "default deny incoming"
  if [[ "$UFW_DEFAULT_OUTGOING" == "deny" ]]; then
    plan_add firewall ufw apply "default deny outgoing"
    plan_add firewall ufw apply "allow out 53"
    plan_add firewall ufw apply "allow out 80/tcp"
    plan_add firewall ufw apply "allow out 443/tcp"
    plan_add firewall ufw apply "allow out 123/udp"
  else
    plan_add firewall ufw apply "default allow outgoing"
  fi

  python3 - "$PLAN_OUT" "$ACTIONS" "$PROFILE" <<'PY'
import json, sys

out_path, actions_path, profile = sys.argv[1], sys.argv[2], sys.argv[3]
actions = []
with open(actions_path, encoding="utf-8") as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if len(parts) not in (4, 5):
            continue
        t, target, action, detail = parts[:4]
        entry = {"type": t, "target": target, "action": action}
        if detail:
            entry["detail"] = detail
        if len(parts) == 5 and parts[4]:
            entry["note"] = parts[4]
        actions.append(entry)
doc = {"mode": "plan", "profile": profile, "actions": actions}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY
  log "Plan written to $PLAN_OUT ($(wc -l < "$ACTIONS") actions)"
  exit 0
fi

# --- OS detection
PM=""
if command -v apt >/dev/null 2>&1; then PM="apt"; fi
[[ -n "$PM" ]] || die "Unsupported distro. Need apt."

log "Repo: $REPO_ROOT"
log "Log dir: $LOG_DIR"
log "Package manager: $PM"

# Record metadata
json_set "run_id" "$(date -Iseconds)"
json_set "distro" "$(source /etc/os-release; echo "$NAME $VERSION_ID")"
json_set "profile" "$PROFILE"
json_set "mode" "$MODE"

# --- packages
# Every package harden installs, in one call.
apt_install_packages() {
  apt install -y lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils auditd audispd-plugins unattended-upgrades apt-listchanges apparmor apparmor-utils jq python3-venv curl gnupg
}

# apt update runs only when the package lists are not fresh (issue #151,
# apt_lists_fresh in common.sh).
# When the install fails after a skipped update, for a package the older
# lists do not know, apt update runs once and the install is tried again; a
# failure then ends the run, as a failed install always did.
install_apt() {
  export DEBIAN_FRONTEND=noninteractive
  if apt_lists_fresh; then
    apt_install_packages && return 0
    warn "apt install failed with package lists that were not updated; running apt update and installing again"
  fi
  apt update -y
  apt_install_packages
}

# --- firewall and remote access
#
# Print the TCP ports the SSH server listens on, one per line; nothing
# when no SSH server is installed. The effective configuration
# (sshd_effective_config, common.sh) holds a "listenaddress ADDR:PORT" line
# per address sshd binds and a "port N" line per Port option (sshd(8),
# sshd_config(5)). A ListenAddress with a port of its own is not covered by
# Port, so the listen addresses decide where the configuration names them.
# When a configuration that was read names no port, 22 is assumed, the
# default of sshd_config(5). When sshd printed no configuration, the ports
# are unknown: the function says so and fails, and no port is guessed.
ssh_server_ports() {
  command -v sshd >/dev/null 2>&1 || return 0
  if ! sshd_effective_config; then
    # To standard error: the callers read the ports from standard output.
    warn "The ports of the SSH server are unknown: sshd printed no configuration (${SSHD_CONFIG_ERROR:-no message}); no port is assumed" >&2
    return 1
  fi
  local ports
  ports="$(awk '
    tolower($1) == "listenaddress" {
      n = split($2, part, ":")
      if (part[n] ~ /^[0-9]+$/) { listen[part[n]] = 1; listening = 1 }
      next
    }
    tolower($1) == "port" && $2 ~ /^[0-9]+$/ { port[$2] = 1 }
    END {
      if (listening) { for (p in listen) print p } else { for (p in port) print p }
    }' <<< "$SSHD_CONFIG" | sort -un)" || true
  printf '%s\n' "${ports:-22}"
}

# Add the UFW rule for every port the SSH server listens on and leave
# their number in UFW_SSH_RULES. Fails when the ports are unknown or a rule
# could not be added; succeeds without a rule when there is no SSH server.
UFW_SSH_RULES=0
ufw_allow_ssh() {
  local port ports
  UFW_SSH_RULES=0
  ports="$(ssh_server_ports)" || return 1
  while IFS= read -r port; do
    [[ -n "$port" ]] || continue
    if [[ "$port" == "22" ]]; then
      # The OpenSSH application profile comes with openssh-server; the
      # plain port is the fallback where the profile is missing.
      ufw allow OpenSSH || ufw allow 22/tcp || return 1
    else
      ufw allow "${port}/tcp" || return 1
    fi
    UFW_SSH_RULES=$((UFW_SSH_RULES + 1))
  done <<< "$ports"
  return 0
}

# True when UFW is active. ufw status prints "Status: active" then;
# LC_ALL=C keeps the line in English whatever the locale.
ufw_is_active() {
  command -v ufw >/dev/null 2>&1 || return 1
  local state
  state="$(LC_ALL=C ufw status 2>/dev/null)" || return 1
  [[ "$state" == "Status: active"* ]]
}

# True when UFW starts at boot: ENABLED is yes in its configuration, read as
# ufw reads it (ufw 0.36.2, backend.py: the key without case, the value
# without case and quotes, the last line wins).
ufw_enabled_at_boot() {
  awk -F= '
    /^[A-Za-z0-9_]+=/ && tolower($1) == "enabled" { v = tolower($2); gsub(/["\047 \t\r]/, "", v) }
    END { exit !(v == "yes") }' "$UFW_CONF" 2>/dev/null
}

# ufw_default <policy> <direction>: set UFW's default policy for
# <direction>, unless UFW is active and ufw status verbose reports that
# policy already. ufw default rewrites /etc/default/ufw, after.rules and
# after6.rules and stops and starts an enabled firewall whatever the policy
# was (ufw 0.36.2, frontend.py and backend_iptables.py: set_default_policy),
# so a repeated harden calls it only for a policy that differs. ufw
# reports the policies only while it is active; then it always runs.
ufw_default() {
  local state
  state="$(LC_ALL=C ufw status verbose 2>/dev/null)" || state=""
  if [[ "$state" == "Status: active"* ]] \
    && grep -q -E "^Default: (.*, )?$1 \\($2\\)" <<< "$state"; then
    log "ufw default $1 $2 skipped: ufw status verbose reports $1 ($2)"
    return 0
  fi
  ufw default "$1" "$2"
}

# Record what UFW says about itself, never what a run hoped for. The id
# firewall.disabled is the one the fix of that name belongs to.
record_ufw_state() {
  if ufw_is_active; then
    json_append "findings" '{"id":"ufw.enabled","title":"UFW firewall enabled","severity":"info","status":"ok","source":"ufw"}'
  else
    json_append "findings" '{"id":"firewall.disabled","title":"UFW firewall is not active","severity":"high","status":"unfixed","source":"ufw"}'
  fi
}

# Set the values of the sysctl baseline in UFW's own sysctl file, so that
# starting UFW does not turn them back (see ufw_sysctl_filter). The file is
# backed up first, and only when a key differs; a file that is missing or
# already agrees is left alone. Leaves UFW_SYSCTL_ALIGNED=true when it wrote
# the file, and records a finding when it could not.
UFW_SYSCTL_ALIGNED=false
align_ufw_sysctl() {
  local keys tmp
  keys="$(ufw_sysctl_overrides | paste -sd, -)" || keys=""
  [[ -n "$keys" ]] || return 0
  tmp="$(mktemp)"
  # The file is replaced in place with cat, so its owner and mode stay.
  if backup_config "$UFW_SYSCTL_CONF" >/dev/null \
    && ufw_sysctl_filter rewrite > "$tmp" \
    && cat -- "$tmp" > "$UFW_SYSCTL_CONF"; then
    UFW_SYSCTL_ALIGNED=true
    log "Aligned $UFW_SYSCTL_CONF with the sysctl baseline: ${keys//,/, }"
  else
    warn "Could not align $UFW_SYSCTL_CONF with the sysctl baseline; UFW may override it"
    json_append "findings" '{"id":"firewall.ufw_sysctl_not_aligned","title":"UFW sysctl file overrides the sysctl baseline and could not be aligned","severity":"medium","status":"unfixed","source":"ufw"}'
  fi
  rm -f -- "$tmp"
}

# Load the sysctl files (sysctl --system). sysctl ends with 1 when it
# cannot write a value it read, an unknown key aside (procps-ng,
# src/sysctl.c: --system sets IgnoreError, which passes over ENOENT only),
# for example on a read-only /proc/sys. Then the kernel does not run with
# the baseline: a warning and the finding sysctl.baseline_not_applied, once
# per run, and the run goes on, as after a failed reload of Fail2ban.
SYSCTL_NOT_APPLIED=false
load_sysctl_files() {
  if sysctl --system; then
    return 0
  fi
  warn "sysctl --system failed; values of the sysctl baseline may not be in effect"
  if [[ "$SYSCTL_NOT_APPLIED" != "true" ]]; then
    SYSCTL_NOT_APPLIED=true
    json_append "findings" '{"id":"sysctl.baseline_not_applied","title":"The sysctl baseline is installed, but sysctl --system failed: values of it may not be in effect","severity":"medium","status":"unfixed","source":"sysctl"}'
  fi
}

# record_aide_renewal <mark> - say in the run's findings what a renewal of
# the AIDE baseline accepted. install-aide.sh --renew writes what the check
# found against the old baseline to its pre-renewal report; a report older
# than <mark> (a file made just before the renewal) is that of an earlier
# run, for example when this run took the first baseline. No finding when
# the check found nothing. LS_AIDE_PRE_RENEW_REPORT is the seam of
# install-aide.sh.
record_aide_renewal() {
  local mark="$1"
  local report="${LS_AIDE_PRE_RENEW_REPORT:-/var/lib/linux-setup/reports/aide_pre_renew_report.json}"
  [[ -f "$report" && ! "$mark" -nt "$report" ]] || return 0
  local finding
  finding="$(jq -c --arg report "$report" '
    [.findings // [] | .[] | select(type == "object")] | .[0] // empty
    | {id: "aide.baseline_renewed",
       title: "AIDE baseline renewed: it now holds what the check found against the old baseline",
       severity: "info", status: "ok", source: "aide",
       detail: (((if .id == "aide.changes_detected" then .detail else .title end) // "no detail")
                + "; recorded in " + $report)}
  ' "$report" 2>/dev/null || true)"
  if [[ -n "$finding" ]]; then
    json_append "findings" "$finding"
  fi
}

# aide_renewal_reason <mark>: print why the end of this harden renews the
# AIDE baseline, or fail when nothing AIDE watches changed after <mark>,
# the start of the run. A renewal accepts every change since the last
# baseline, so a run that changed nothing leaves the baseline as it is, and
# a change made outside harden stays for the next check to report. Reasons:
# there is no baseline yet; dpkg's status file, which dpkg rewrites when a
# package changes, is newer than <mark>; a file or directory below the trees
# the installed aide.conf watches (aide_watched_trees, common.sh) had its
# status changed after <mark> (find -cnewer, which also sees a change of
# owner or mode); or that search failed, which counts as a change.
# LS_AIDE_WATCHED_TREES (paths separated by spaces) replaces the trees of
# aide.conf, LS_AIDE_DB and LS_AIDE_CONF are the seams of install-aide.sh.
aide_renewal_reason() {
  local mark="$1" db="${LS_AIDE_DB:-/var/lib/aide/aide.db}" conf="${LS_AIDE_CONF:-/etc/aide/aide.conf}"
  local trees=() hit="" rc=0
  if [[ ! -f "$db" ]]; then
    printf 'there is no baseline yet (%s)\n' "$db"
    return 0
  fi
  if [[ -n "$mark" && "$DPKG_STATUS" -nt "$mark" ]]; then
    printf 'a package changed in this run (%s)\n' "$DPKG_STATUS"
    return 0
  fi
  if [[ -n "${LS_AIDE_WATCHED_TREES:-}" ]]; then
    read -r -a trees <<< "$LS_AIDE_WATCHED_TREES"
  else
    mapfile -t trees < <(aide_watched_trees "$conf")
  fi
  if [[ -z "$mark" || ! -e "$mark" || ${#trees[@]} -eq 0 ]]; then
    printf 'what this run changed cannot be told (no start mark, or no watched tree in %s)\n' "$conf"
    return 0
  fi
  hit="$(find "${trees[@]}" -cnewer "$mark" -print -quit 2>/dev/null)" || rc=$?
  if [[ -n "$hit" ]]; then
    printf '%s changed in this run\n' "$hit"
    return 0
  fi
  if [[ "$rc" -ne 0 ]]; then
    printf 'the search for changes below %s failed (find exit %s), which counts as a change\n' "${trees[*]}" "$rc"
    return 0
  fi
  return 1
}

# code_tree_file <relative path> [<name pattern>...]: whether a file of a
# code tree is installed: its name matches one of the patterns, or no
# pattern is given.
code_tree_file() {
  local name="${1##*/}" pattern
  shift
  (($# > 0)) || return 0
  for pattern in "$@"; do
    case "$name" in
      $pattern) return 0 ;;
    esac
  done
  return 1
}

# code_tree_keeps <source> <destination> <relative path> [<name pattern>...]:
# whether an entry of the installed tree <destination> stays: a directory
# <source> has, or a regular file <source> has and installs. Nothing below
# a byte-code cache and no link stays.
code_tree_keeps() {
  local src="$1" dst="$2" rel="$3"
  shift 3
  case "/$rel/" in
    */__pycache__/*) return 1 ;;
  esac
  if [[ -d "$dst/$rel" && ! -L "$dst/$rel" ]]; then
    [[ -d "$src/$rel" && ! -L "$src/$rel" ]]
  else
    [[ -f "$dst/$rel" && ! -L "$dst/$rel" && -f "$src/$rel" && ! -L "$src/$rel" ]] &&
      code_tree_file "$rel" "$@"
  fi
}

# code_tree_mode <relative path> [<name pattern> <mode>]...: the mode a file
# of a code tree is installed with: that of the first pattern its name
# matches, 0644 when it matches none.
code_tree_mode() {
  local name="${1##*/}"
  shift
  while (($# >= 2)); do
    case "$name" in
      $1) printf '%s\n' "$2"; return 0 ;;
    esac
    shift 2
  done
  printf '0644\n'
}

# install_code_tree [--mode <name pattern> <mode>]... <source> <destination>
# [<name pattern>...]: install the tree <source> at <destination> as the
# checkout has it (issues #146, #151): every directory and every file whose
# name matches a pattern (every file when none is given), root-owned,
# directories 0755 and files with the mode of the first --mode pattern
# their name matches, 0644 when none does, without the byte-code caches a
# python run leaves. What <destination> holds beyond that is removed first:
# a file the checkout renamed or no longer has, a byte-code cache, a link.
# So an installation that is updated does not keep a module or a script of
# an earlier layout beside the current one. A directory or file that is
# already as it would be installed is not written again, nor are its owner
# and mode set again (install_root_dir and install_root_file, common.sh).
install_code_tree() {
  local modes=() src dst rel
  while [[ "${1:-}" == "--mode" ]]; do
    modes+=("$2" "$3")
    shift 3
  done
  src="$1" dst="$2"
  shift 2
  # Without its source the installed tree stays as it is.
  [[ -d "$src" ]] || die "No code tree at $src to install at $dst"
  install_root_dir 0755 "$dst"
  (cd "$dst" && find . -mindepth 1 -depth -print0) |
    while IFS= read -r -d '' rel; do
      rel="${rel#./}"
      code_tree_keeps "$src" "$dst" "$rel" "$@" || rm -rf -- "${dst:?}/$rel"
    done
  (cd "$src" && find . -mindepth 1 -name __pycache__ -prune -o -type d -print0) |
    while IFS= read -r -d '' rel; do
      install_root_dir 0755 "$dst/${rel#./}"
    done
  (cd "$src" && find . -name __pycache__ -prune -o -type f -print0) |
    while IFS= read -r -d '' rel; do
      rel="${rel#./}"
      code_tree_file "$rel" "$@" || continue
      install_root_file "$(code_tree_mode "$rel" "${modes[@]+"${modes[@]}"}")" "$src/$rel" "$dst/$rel"
    done
}

# --- provisioning: only harden changes the system; audit is read-only
if [[ "$MODE" == "harden" ]]; then
  # Whether the SSH baseline is applied (see ssh_key_login_check) is asked
  # here, before this run changes anything, as the preview asked it, and
  # again just before the drop-in would be written. It is applied only when
  # both answers are yes, so a run never applies it after a preview that
  # said it would not.
  SSH_BASELINE_START=""
  if [[ -f "$SSH_DROPIN_SRC" ]]; then
    if ! command -v sshd >/dev/null 2>&1; then
      SSH_BASELINE_START=no-server
    elif ssh_key_login_check; then
      SSH_BASELINE_START=apply
    else
      SSH_BASELINE_START=keep
    fi
    log "SSH key login: ${SSH_KEY_LOGIN_LINE:-no SSH server}"
  fi
  SSH_KEY_LOGIN_START="$SSH_KEY_LOGIN_LINE"

  log "Installing packages…"
  install_apt

  # Automatic security updates (issue #67): enable what dpkg-reconfigure
  # would set, idempotently.
  log "Enabling automatic security updates (unattended-upgrades)"
  # The setting updates.auto decides the content, and the file is written
  # once, after one backup of what was there before this run (issue #70).
  SETTINGS_FILE="${LS_SETTINGS_FILE:-/etc/linux-setup/settings.json}"
  AUTO_UPGRADES_VALUE=1
  if [[ -f "$SETTINGS_FILE" ]] && command -v jq >/dev/null 2>&1 \
    && [[ "$(jq -r 'if has("updates.auto") then .["updates.auto"] else true end' "$SETTINGS_FILE")" == "false" ]]; then
    log "System settings: disabling automatic updates"
    AUTO_UPGRADES_VALUE=0
  fi
  install_root_dir 0755 /etc/apt/apt.conf.d
  AUTO_UPGRADES_NEW="$(mktemp)"
  printf 'APT::Periodic::Update-Package-Lists "%s";\nAPT::Periodic::Unattended-Upgrade "%s";\n' \
    "$AUTO_UPGRADES_VALUE" "$AUTO_UPGRADES_VALUE" >"$AUTO_UPGRADES_NEW"
  backup_config_if_changed /etc/apt/apt.conf.d/20auto-upgrades "$AUTO_UPGRADES_NEW"
  install_root_file 0644 "$AUTO_UPGRADES_NEW" /etc/apt/apt.conf.d/20auto-upgrades
  rm -f -- "$AUTO_UPGRADES_NEW"

  # Apply system settings (issue #109): updates.auto (above), timer.schedule,
  # mail.recipient from /etc/linux-setup/settings.json (LS_SETTINGS_FILE seam).
  # The timer is restarted after the units are installed below when this
  # writes, changes or removes the override, as a change of the setting
  # restarts it.
  TIMER_RESTART=0
  if [[ -f "$SETTINGS_FILE" ]] && command -v jq >/dev/null 2>&1; then
    # What the weekly schedule writes into the override. The override's path
    # is written out in each backup call, where the tests read it.
    TIMER_OVERRIDE_WEEKLY="$(mktemp)"
    cat >"$TIMER_OVERRIDE_WEEKLY" <<'EOF'
[Timer]
OnCalendar=
OnCalendar=Sun *-*-* 03:00:00
EOF
    if [[ "$(jq -r '.["timer.schedule"] // "daily-07:00"' "$SETTINGS_FILE")" == "weekly-sun-03:00" ]]; then
      log "System settings: weekly timer schedule (Sun 03:00)"
      install_root_dir 0755 /etc/systemd/system/security-check.timer.d
      # An override that holds the weekly schedule already is left as it is
      # (issue #151). Any other is backed up first when it holds something
      # (issue #70), then rewritten in place, so its owner and mode stay.
      if [[ ! -f /etc/systemd/system/security-check.timer.d/override.conf ]] \
        || ! cmp -s -- /etc/systemd/system/security-check.timer.d/override.conf "$TIMER_OVERRIDE_WEEKLY"; then
        TIMER_RESTART=1
        backup_config_if_changed /etc/systemd/system/security-check.timer.d/override.conf "$TIMER_OVERRIDE_WEEKLY"
        cat -- "$TIMER_OVERRIDE_WEEKLY" >/etc/systemd/system/security-check.timer.d/override.conf
      fi
    elif [[ -f /etc/systemd/system/security-check.timer.d/override.conf ]] \
      && cmp -s -- /etc/systemd/system/security-check.timer.d/override.conf "$TIMER_OVERRIDE_WEEKLY"; then
      # The daily schedule is the timer's own: the override the weekly
      # schedule wrote goes, after a backup, as a change of the setting to
      # daily removes it. An override with other content, or none, is not
      # this setting's and stays as it is.
      log "System settings: daily timer schedule, removing the weekly override"
      backup_config /etc/systemd/system/security-check.timer.d/override.conf >/dev/null
      rm -f -- /etc/systemd/system/security-check.timer.d/override.conf
      TIMER_RESTART=1
    fi
    rm -f -- "$TIMER_OVERRIDE_WEEKLY"
    # mail.recipient goes into security.env, which root shells source, only
    # as one e-mail address (is_mail_address, common.sh). jq prints the
    # stored value as JSON text: a string in quotes, with any character
    # outside the address alphabet escaped by a backslash, so the value
    # passes only when the stored string is exactly an address. Another
    # value (stored by an earlier version, or edited by hand) is not written:
    # CHKROOTKIT_MAIL_TO is emptied, which also replaces a line written from
    # it before, so no mail goes out until the setting is set again, and
    # the run reports the finding.
    MAIL_RCPT_JSON="$(jq -c '.["mail.recipient"] // ""' "$SETTINGS_FILE")"
    if [[ "$MAIL_RCPT_JSON" != '""' ]]; then
      SEC_ENV="${LS_SECURITY_ENV:-/etc/linux-setup/security.env}"
      # The directory gets mode 0755 only when it is missing or has another
      # mode; its owner stays as it is.
      SEC_ENV_DIR="$(dirname -- "$SEC_ENV")"
      if [[ ! -d "$SEC_ENV_DIR" || "$(stat -c '%a' -- "$SEC_ENV_DIR")" != "755" ]]; then
        install -d -m 0755 "$SEC_ENV_DIR"
      fi
      MAIL_RCPT="${MAIL_RCPT_JSON#\"}"
      MAIL_RCPT="${MAIL_RCPT%\"}"
      if [[ "$MAIL_RCPT_JSON" == "\"$MAIL_RCPT\"" ]] && is_mail_address "$MAIL_RCPT"; then
        log "System settings: mail recipient"
      else
        warn "System settings: mail.recipient is not an e-mail address; it is not written, and chkrootkit mails nothing until it is set again"
        MAIL_RCPT=""
        json_append "findings" '{"id":"settings.mail_recipient_invalid","title":"The stored mail recipient is not an e-mail address; chkrootkit mails nothing until it is set again","severity":"medium","status":"unfixed","source":"settings"}'
      fi
      # The line is set in a copy first, so that security.env is backed up
      # only when the line changes it (issue #70); the copy is
      # then written into the file in place, so its owner and mode stay. A
      # file that holds the line already is left as it is (issue #151).
      SEC_ENV_NEW="$(mktemp)"
      if [[ -f "$SEC_ENV" ]]; then
        cat -- "$SEC_ENV" >"$SEC_ENV_NEW"
      fi
      set_mail_recipient "$SEC_ENV_NEW" "$MAIL_RCPT"
      if [[ ! -f "$SEC_ENV" ]] || ! cmp -s -- "$SEC_ENV" "$SEC_ENV_NEW"; then
        backup_config_if_changed "$SEC_ENV" "$SEC_ENV_NEW"
        cat -- "$SEC_ENV_NEW" >"$SEC_ENV"
      fi
      rm -f -- "$SEC_ENV_NEW"
    fi
  fi

  # --- baseline config
  log "Preparing log directory"
  install -d -m 0750 -o root -g adm "$LOG_DIR"

  log "Writing /etc/default/linux-setup"
  write_defaults_file "$REPO_ROOT" "$LOG_DIR" "$PROFILE"

  # Fail2ban
  if [[ -f "${CFG_DIR}/fail2ban/jail.local" ]]; then
    log "Installing Fail2ban jail.local"
    # This drop-in and the three below are backed up as the other files
    # harden backs up: only when the content changes (issue #70), so a
    # repeated harden adds no copy. install_root_file leaves a file whose
    # content, mode and owner are already right untouched (common.sh).
    JAIL_CHANGED=false
    cmp -s -- "${CFG_DIR}/fail2ban/jail.local" /etc/fail2ban/jail.d/linux-setup.local || JAIL_CHANGED=true
    backup_config_if_changed /etc/fail2ban/jail.d/linux-setup.local "${CFG_DIR}/fail2ban/jail.local"
    install_root_file 0644 "${CFG_DIR}/fail2ban/jail.local" /etc/fail2ban/jail.d/linux-setup.local
    # A running Fail2ban keeps the jails it read at its start, and enable
    # --now below only starts one that is not running. So a running one
    # reloads its configuration when this run changed the jail: the unit's
    # ExecReload= is fail2ban-client reload, which reloads it without
    # restarting the server (fail2ban.service and fail2ban-client(1),
    # fail2ban 1.1.0). A failed reload is a finding, not the end of the run.
    if [[ "$JAIL_CHANGED" == "true" ]] && systemctl is-active --quiet fail2ban; then
      if ! systemctl reload fail2ban; then
        warn "Fail2ban could not reload its configuration; the changed jail takes effect when Fail2ban restarts"
        json_append "findings" '{"id":"fail2ban.jail_not_reloaded","title":"The Fail2ban jail was changed, but Fail2ban could not reload it (systemctl reload fail2ban failed)","severity":"medium","status":"unfixed","source":"fail2ban"}'
      fi
    fi
  fi

  # auditd
  if [[ -f "${CFG_DIR}/audit.rules" ]]; then
    log "Installing audit rules"
    backup_config_if_changed /etc/audit/rules.d/linux-setup.rules "${CFG_DIR}/audit.rules"
    install_root_file 0640 "${CFG_DIR}/audit.rules" /etc/audit/rules.d/linux-setup.rules
    # An older install-auditd.sh wrote the same rules under this name; both
    # files would be merged by augenrules (augenrules(8)).
    rm -f /etc/audit/rules.d/99-linux-setup.rules
  fi

  # sysctl baseline (issue #65; values follow dev-sec os-hardening, see #74)
  if [[ -f "${CFG_DIR}/sysctl-hardening.conf" ]]; then
    log "Installing sysctl hardening baseline"
    backup_config_if_changed /etc/sysctl.d/99-linux-setup.conf "${CFG_DIR}/sysctl-hardening.conf"
    install_root_file 0644 "${CFG_DIR}/sysctl-hardening.conf" /etc/sysctl.d/99-linux-setup.conf
    load_sysctl_files
  fi

  # SSH baseline drop-in (issue #66; follows dev-sec ssh-hardening, see #74),
  # only where the invoking user can log in over SSH with a key: asked at
  # the start of this run (SSH_BASELINE_START) and again now. Otherwise SSH
  # stays exactly as it is, and a finding says why and what to do.
  # sshd -T of the check below and sshd -t need the privilege separation
  # directory, which the SSH service creates when it starts
  # (ensure_sshd_runtime_dir, common.sh): created here wherever sshd is
  # installed, whatever the answers. Not before the first answer: that one
  # is asked before this run changes anything, as the preview asked it.
  if [[ -f "$SSH_DROPIN_SRC" ]]; then
    ensure_sshd_runtime_dir
  fi
  case "$SSH_BASELINE_START" in
    no-server)
      log "No SSH server was installed when this run started: the SSH baseline is not applied"
      json_append "findings" '{"id":"ssh.baseline_not_applied","title":"SSH baseline not applied: no SSH server was installed when harden started (sshd not found), so there was no SSH login to change; run harden again after installing openssh-server","severity":"info","status":"ok","source":"ssh"}'
      ;;
    apply | keep)
      if [[ "$SSH_BASELINE_START" == "apply" ]] && ssh_key_login_check; then
        # sshd -t before the drop-in: a configuration it refuses already is
        # not one the drop-in can be judged against, so SSH stays as it is.
        # After the drop-in, a refusal puts back the drop-in that was there
        # (a copy taken now with cp -a, outside sshd_config.d, so a link
        # comes back as the link) or removes the new one, and sshd is not
        # reloaded; either way a finding says so.
        if ! sshd -t; then
          warn "sshd -t refuses the SSH configuration as it is: the SSH baseline is not applied"
          json_append "findings" "$(ssh_baseline_not_applied_finding \
            "SSH baseline not applied, SSH left as it was: sshd -t refuses the SSH configuration as it is, before the drop-in. Find what sshd refuses with sudo sshd -t, correct it and run harden again." \
            "$SSH_BASELINE_REFUSED_DETAIL")"
        else
          log "Installing SSH baseline drop-in (${SSH_KEY_LOGIN_LINE})"
          ssh_dropin_keep="$(mktemp -d)"
          ssh_dropin_before=""
          if [[ -e "$SSH_DROPIN_DST" || -L "$SSH_DROPIN_DST" ]]; then
            ssh_dropin_before="${ssh_dropin_keep}/before"
            cp -a -- "$SSH_DROPIN_DST" "$ssh_dropin_before"
          fi
          # The path as a literal: tests/python/test_restore_target.py reads
          # the paths the scripts back up from their calls.
          backup_config_if_changed /etc/ssh/sshd_config.d/00-linux-setup.conf "${CFG_DIR}/ssh/00-linux-setup.conf"
          install -C -D -m 0644 -o root -g root "${CFG_DIR}/ssh/00-linux-setup.conf" "$SSH_DROPIN_DST"
          if sshd -t; then
            # The SSH unit the host has (reload_ssh_unit, common.sh). A failed
            # reload is a finding, not the end of the run, as for the jail above.
            if reload_ssh_unit; then
              log "$SSH_SECOND_SESSION_NOTE"
            else
              warn "The SSH unit could not be reloaded: the SSH baseline drop-in is installed but takes effect only when sshd is reloaded or restarted"
              json_append "findings" '{"id":"ssh.baseline_not_reloaded","title":"The SSH baseline drop-in was installed, but the SSH unit could not be reloaded (systemctl reload failed)","severity":"high","status":"unfixed","source":"ssh"}'
            fi
          elif [[ -n "$ssh_dropin_before" ]]; then
            warn "sshd -t refuses the SSH baseline drop-in; putting back the drop-in that was there"
            cp -a --remove-destination -- "$ssh_dropin_before" "$SSH_DROPIN_DST"
            json_append "findings" "$(ssh_baseline_not_applied_finding \
              "SSH baseline not applied, SSH left as it was: sshd -t refuses the configuration with the drop-in, so harden put back the drop-in $SSH_DROPIN_DST that was there before and did not reload sshd. Find what sshd refuses with sudo sshd -t and run harden again." \
              "$SSH_BASELINE_REFUSED_DETAIL")"
          else
            warn "sshd -t refuses the SSH baseline drop-in; removing it again"
            rm -f -- "$SSH_DROPIN_DST"
            json_append "findings" "$(ssh_baseline_not_applied_finding \
              "SSH baseline not applied, SSH left as it was: sshd -t refuses the configuration with the drop-in, so harden removed the drop-in again and did not reload sshd. Find what sshd refuses with sudo sshd -t and run harden again." \
              "$SSH_BASELINE_REFUSED_DETAIL")"
          fi
          rm -rf -- "$ssh_dropin_keep"
        fi
      else
        if [[ "$SSH_BASELINE_START" == "keep" ]]; then
          SSH_KEY_LOGIN_LINE="$SSH_KEY_LOGIN_START"
        fi
        ssh_kept_note=""
        if [[ -e "$SSH_DROPIN_DST" ]]; then
          ssh_kept_note=" ${SSH_DROPIN_KEPT_NOTE}"
        fi
        warn "SSH baseline not applied, SSH left as it was: $(ssh_key_login_reason)"
        json_append "findings" "$(ssh_baseline_not_applied_finding \
          "SSH baseline not applied, SSH left as it was: $(ssh_key_login_reason). $(ssh_key_login_advice)${ssh_kept_note}")"
      fi
      ;;
  esac

  # Falco runtime detection (issue #68): install-falco.sh installs the
  # package, then deploys the local rules and restarts a running Falco when
  # it installed the package or changed the rules (issue #151). The rules file
  # is a conffile of the package, so it must not exist before the install.
  # Without this, harden left runtime behavioral detection absent. Skipped in
  # minimal profile.
  if [[ "$ENABLE_FALCO" == "true" ]]; then
    log "Installing and enabling Falco"
    if ! bash "${SCRIPT_DIR}/install-falco.sh"; then
      warn "Falco installation failed; runtime detection may be absent"
    fi
  fi

  # AIDE file integrity monitoring (issue #75). Skipped in minimal profile.
  if [[ "$ENABLE_AIDE" == "true" ]]; then
    # The baseline is taken at the end of harden, after the last write below
    # the watched trees (/etc, /usr); here only the package, config and timer.
    log "Installing AIDE file integrity monitoring"
    if ! bash "${SCRIPT_DIR}/install-aide.sh" --no-baseline; then
      warn "AIDE installation failed; file integrity monitoring may be absent"
    fi
  fi

  # --- UFW
  log "Configuring UFW"
  # The files ufw writes: backed up first, and the backups of the files it
  # left alone dropped after the step.
  backup_config_ufw_files
  # The rule for SSH comes before everything else: enabling the firewall
  # or denying incoming connections without it locks a remote host out
  # (issue #9). When the rule cannot be added, UFW stays as it is.
  #
  # UFW status goes into the findings array of the shared schema.
  # (Previously findings.ufw.* made .findings an object, which broke
  # json_append and the backend's list contract, issue #58.)
  #
  # UFW's own sysctl file overrides the baseline when UFW starts, so it is
  # aligned first (even when UFW is left as it is below: a later reload
  # reads it).
  align_ufw_sysctl
  # sshd -T, which names the ports for the rule, needs its privilege
  # separation directory (ensure_sshd_runtime_dir, common.sh). Created here
  # as well, not only in the SSH block above, which does not always run.
  ensure_sshd_runtime_dir
  if ufw_allow_ssh; then
    # ufw --force enable starts the firewall even when it runs, and that
    # writes user.rules and user6.rules again (ufw 0.36.2: set_enabled,
    # start_firewall, update_logging). An active UFW that starts at boot is
    # left as it is. A rule that is there already is not written again by
    # ufw allow ("Skipping adding existing rule").
    if ufw_is_active && ufw_enabled_at_boot; then
      log "ufw --force enable skipped: UFW is active (ufw status) and starts at boot (ENABLED=yes in $UFW_CONF)"
    else
      ufw --force enable || true
    fi
    ufw_default deny incoming
    if [[ "$UFW_DEFAULT_OUTGOING" == "deny" ]]; then
      # Egress filtering (issue #73): allow DNS, HTTP/HTTPS, NTP only.
      ufw_default deny outgoing
      ufw allow out 53
      ufw allow out 80/tcp
      ufw allow out 443/tcp
      ufw allow out 123/udp
    else
      ufw_default allow outgoing
    fi
    if ((UFW_SSH_RULES > 0)); then
      json_append "findings" '{"id":"ufw.openssh_allowed","title":"OpenSSH allowed before enabling UFW","severity":"info","status":"ok","source":"ufw"}'
    fi
  else
    warn "The UFW rule for SSH could not be added; leaving the firewall as it is"
    json_append "findings" '{"id":"firewall.ssh_rule_missing","title":"UFW was left unchanged: the rule for SSH could not be added","severity":"high","status":"unfixed","source":"ufw"}'
  fi
  backup_drop_unchanged_ufw_files
  # ufw --force enable runs "ufw-init start", which returns at once with
  # "Firewall already started" when UFW was active before this run
  # (ufw-init-functions, ufw_start), so it does not read the aligned file
  # then. Apply the baseline again so the live values are the baseline's.
  if [[ "$UFW_SYSCTL_ALIGNED" == "true" ]]; then
    load_sysctl_files
  fi
  record_ufw_state

  # --- D-Bus daemon deployment (issue #108): without polkit policy, bus
  # conf and a running daemon the GUI security model is non-functional.
  log "Deploying linux-setup D-Bus daemon"
  LS_BASE="/usr/local/lib/linux-setup"
  # The polkit policy before the daemon's code: it declares every action the
  # running daemon and the new code ask for, so a run that stops half way
  # leaves no daemon asking polkit for an action it does not know.
  install_root_file 0644 "${REPO_ROOT}/packaging/polkit/org.astrapi.linux-setup.policy" \
    /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  if [[ "$REPO_ROOT" -ef "$LS_BASE" ]]; then
    # Started from the installed tree: the daemon and the installed CLI run
    # this copy of the script, so the repository root is the tree itself.
    # There is nothing to copy, and install and cp refuse a source that is
    # its own destination. The tree is updated by a harden started in the
    # checkout.
    log "Running from the installed tree $LS_BASE: its files stay as installed"
  else
    # The backend is a package tree (issue #146): every directory, python
    # file and interface XML below backend/, as the checkout has them.
    install_code_tree "${REPO_ROOT}/backend" "$LS_BASE/backend" '*.py' '*.xml'
    # Full scripts + security trees: the installed backend resolves them
    # relative to its own location (issue #120). Every script is executable
    # (the TUI, the daemon and the timers run them), but common.sh, which
    # the scripts source and the timer scripts below install 0644.
    install_code_tree --mode common.sh 0644 --mode '*.sh' 0755 "${REPO_ROOT}/scripts" "$LS_BASE/scripts"
    install_code_tree "${REPO_ROOT}/security" "$LS_BASE/security"
    # gui/ completes the self-contained tree (issue #125), every file as the
    # checkout has it. The CLI no longer imports it: its texts are
    # backend/core's (issue #146).
    install_code_tree "${REPO_ROOT}/gui" "$LS_BASE/gui"
    # What this script installs from below its repository root besides
    # those trees: the polkit policy and the bus configuration (packaging/)
    # and the logrotate entry. A harden started from the installed tree
    # reads them there.
    install_code_tree "${REPO_ROOT}/packaging" "$LS_BASE/packaging"
    install_root_dir 0755 "$LS_BASE/etc"
    install_root_dir 0755 "$LS_BASE/etc/logrotate.d"
    install_root_file 0644 "${REPO_ROOT}/etc/logrotate.d/linux-setup" "$LS_BASE/etc/logrotate.d/linux-setup"
  fi
  if [[ ! -x "$LS_BASE/venv/bin/python" ]]; then
    python3 -m venv "$LS_BASE/venv" || warn "daemon venv creation failed"
  fi
  if [[ -x "$LS_BASE/venv/bin/pip" ]]; then
    # dbus-next in the one version packaging/daemon-requirements.txt names,
    # checked by pip against the hashes there (--require-hashes). No network
    # install when the venv already holds that version and it imports, which
    # keeps repeated harden runs (and CI) fast.
    DAEMON_REQS="$LS_BASE/packaging/daemon-requirements.txt"
    DBUS_NEXT_PIN="$(grep -m1 -oE '^dbus-next==[^[:space:]\\]+' "$DAEMON_REQS" 2>/dev/null || true)"
    DBUS_NEXT_PIN="${DBUS_NEXT_PIN#dbus-next==}"
    if [[ -z "$DBUS_NEXT_PIN" ]] || ! "$LS_BASE/venv/bin/python" -c \
      'import sys, importlib.metadata as m; import dbus_next; sys.exit(m.version("dbus-next") != sys.argv[1])' \
      "$DBUS_NEXT_PIN" 2>/dev/null; then
      "$LS_BASE/venv/bin/pip" install --quiet --require-hashes --no-deps -r "$DAEMON_REQS" \
        || warn "dbus-next install failed"
    fi
  fi
  install_root_file 0644 "${REPO_ROOT}/packaging/dbus/org.astrapi.LinuxSetup1.conf" \
    /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  install_root_file 0644 "${SYS_DIR}/linux-setupd.service" /etc/systemd/system/linux-setupd.service
  systemctl daemon-reload
  systemctl enable --now linux-setupd.service
  # Restart so a previously running (stale) daemon picks up new methods
  # and code (issue #120). Not when the daemon itself started this run:
  # the script is then a process of the daemon's service, and stopping the
  # service ends every process of its control group (systemd.kill(5),
  # KillMode=control-group), this script included, before the timers, the
  # services, the audit and the report. The daemon restarts itself after
  # it has answered its caller (linux_setupd.py sets LS_DAEMON_RUN).
  if [[ "${LS_DAEMON_RUN:-}" == "1" ]] || grep -qs '/linux-setupd\.service' /proc/self/cgroup; then
    log "Started by the daemon: it restarts itself after this run"
  else
    systemctl restart linux-setupd.service
  fi
  systemctl reload dbus 2>/dev/null || true

  # --- systemd units
  # Install the timer-executed scripts to a root-owned location (issue #63):
  # the daily root timer must not run scripts from a user-writable checkout.
  LS_LIB="/usr/local/lib/linux-setup/scripts"
  if [[ "$SCRIPT_DIR" -ef "$LS_LIB" ]]; then
    # Started from the installed tree: these are the scripts of this run.
    log "Timer scripts are in place in $LS_LIB (root-owned)"
  else
    log "Installing timer scripts to $LS_LIB (root-owned)"
    install_root_dir 0755 "$LS_LIB"
    install_root_file 0755 "${SCRIPT_DIR}/verify-security.sh" "$LS_LIB/verify-security.sh"
    install_root_file 0755 "${SCRIPT_DIR}/verify-security-json.sh" "$LS_LIB/verify-security-json.sh"
    install_root_file 0644 "${SCRIPT_DIR}/common.sh" "$LS_LIB/common.sh"
  fi

  SERVICE_DST="/etc/systemd/system/security-check.service"
  TIMER_DST="/etc/systemd/system/security-check.timer"

  # Single source of truth: security/systemd/ (issue #69). The same units
  # are installed by install-security-timer.sh.
  log "Installing systemd units"
  install_root_file 0644 "${SYS_DIR}/security-check.service" "${SERVICE_DST}"
  install_root_file 0644 "${SYS_DIR}/security-check.timer" "${TIMER_DST}"
  # Rotate the daily check log and prune the per-run files in LOG_DIR.
  install_root_file 0644 "${REPO_ROOT}/etc/logrotate.d/linux-setup" /etc/logrotate.d/linux-setup

  systemctl daemon-reload
  systemctl enable --now security-check.timer
  if [[ "${TIMER_RESTART:-0}" == 1 ]]; then
    systemctl try-restart security-check.timer
  fi

  # The units and launchers of an earlier layout (common.sh) go; the
  # baseline below is taken after this.
  remove_earlier_layout

  # --- services
  log "Enabling services"
  systemctl enable --now auditd fail2ban apparmor

  # Load the audit rules installed above: enabling a running auditd does not
  # read /etc/audit/rules.d; augenrules --load merges the files into
  # /etc/audit/audit.rules and loads them into the kernel (augenrules(8)).
  if [[ -f /etc/audit/rules.d/linux-setup.rules ]]; then
    if ! augenrules --load; then
      warn "augenrules --load failed; audit rules may not be active"
      json_append "findings" '{"id":"auditd.rules_not_loaded","title":"Audit rules were installed but could not be loaded (augenrules --load failed)","severity":"medium","status":"unfixed","source":"auditd"}'
    fi
  fi

  # --- baselines
  # Debian/Ubuntu disable rkhunter self-updates by policy
  # (WEB_CMD=/bin/false); data files update via apt there (issue #143).
  RK_WEB_CMD="$(grep -m1 '^WEB_CMD=' /etc/rkhunter.conf 2>/dev/null | cut -d= -f2 | tr -d '"' || true)"
  if [[ -z "$RK_WEB_CMD" || "$RK_WEB_CMD" == "/bin/false" ]]; then
    log "rkhunter self-update disabled by distro policy (WEB_CMD=$RK_WEB_CMD); data files update via apt"
  else
    log "Updating rkhunter signatures"
    rkhunter --update || true
  fi
  # rkhunter compares files with the properties --propupd stored, and
  # --propupd takes every file as it is now as genuine (rkhunter(8)). So it
  # runs only when packages changed since the last one, that is when dpkg's
  # status file is newer than the property database, or when there is none
  # (issue #151).
  if [[ ! -s "$RKHUNTER_DAT" ]]; then
    log "rkhunter --propupd runs: no property database yet ($RKHUNTER_DAT)"
    rkhunter --propupd || true
  elif [[ "$DPKG_STATUS" -nt "$RKHUNTER_DAT" ]]; then
    log "rkhunter --propupd runs: packages changed since the last one ($DPKG_STATUS is newer than $RKHUNTER_DAT)"
    rkhunter --propupd || true
  else
    log "rkhunter --propupd skipped: no package changed since the last one ($DPKG_STATUS is not newer than $RKHUNTER_DAT)"
  fi

  # AIDE baseline, last: every step above that writes below /etc and /usr is
  # done. It records what the check says against the old baseline, then
  # renews it. The baseline check below only reads (its report goes to a
  # temporary file), and it must come after this step: it reads the AIDE
  # report that the renewal clears. The Lynis audit and the process check
  # write only below /var/log and the report directory, which aide.conf
  # excludes or does not watch.
  # A run that changed nothing AIDE watches keeps the baseline (issue #151,
  # aide_renewal_reason).
  if [[ "$ENABLE_AIDE" == "true" ]]; then
    if AIDE_RENEW_REASON="$(aide_renewal_reason "$HARDEN_START_MARK")"; then
      log "Taking the AIDE baseline: $AIDE_RENEW_REASON"
      AIDE_RENEW_MARK="$(mktemp)"
      if bash "${SCRIPT_DIR}/install-aide.sh" --renew; then
        record_aide_renewal "$AIDE_RENEW_MARK"
      else
        warn "AIDE baseline failed; the integrity check may report this run's own changes"
      fi
      rm -f "$AIDE_RENEW_MARK"
    else
      log "AIDE baseline renewal skipped: this run changed nothing below the trees AIDE watches and no package; the baseline stays as it was"
      json_append "findings" '{"id":"aide.baseline_kept","title":"AIDE baseline kept: this run changed nothing below the trees AIDE watches and no package","severity":"info","status":"ok","source":"aide"}'
    fi
  fi
fi
[[ -z "$HARDEN_START_MARK" ]] || rm -f -- "$HARDEN_START_MARK"

# --- Firewall state (read-only): an audit records it as harden does.
if [[ "$MODE" == "audit" ]]; then
  record_ufw_state
fi

# --- Earlier layout: what an audit finds, and what harden left of it.
if [[ "$MODE" == "audit" || "$MODE" == "harden" ]]; then
  record_earlier_layout
fi

# --- Baseline check (read-only; audit and harden modes only)
# The checks of the daily verification (packages, services, sysctl, SSH,
# automatic updates, AIDE, AppArmor) run here too, so that an audit shows
# the state of the hardening and not only Lynis and the process snapshot,
# and a harden run ends with a look at what it achieved. The findings
# merge into the same JSON; one whose id this run already recorded is not
# added a second time. LS_VERIFY_BASELINE overrides the script path (test
# seam).
if [[ "$MODE" == "audit" || "$MODE" == "harden" ]]; then
  VERIFY_BASELINE="${LS_VERIFY_BASELINE:-${SCRIPT_DIR}/verify-security-json.sh}"
  if [[ -f "$VERIFY_BASELINE" ]]; then
    log "Running baseline check"
    BASE_JSON="$(mktemp)"
    base_rc=0
    if [[ "$MODE" == "harden" ]]; then
      # The profile this run just applied; an audit leaves it to the check
      # to read the one the last harden recorded.
      LS_PROFILE="$PROFILE" bash "$VERIFY_BASELINE" --json-out "$BASE_JSON" || base_rc=$?
    else
      bash "$VERIFY_BASELINE" --json-out "$BASE_JSON" || base_rc=$?
    fi
    # Exit 1 means findings. Anything above, or no report, means the check
    # did not finish: that must not look like a clean baseline.
    if [[ "$base_rc" -le 1 ]] && jq -e '.findings | type == "array"' "$BASE_JSON" >/dev/null 2>&1; then
      jq --slurpfile base "$BASE_JSON" '
        [.findings // [] | .[] | .id] as $known
        | .findings = ((.findings // [])
            + [$base[0].findings[] | select(.id as $id | $known | index($id) | not)])
      ' "$JSON_FILE" > "${JSON_FILE}.tmp" && mv "${JSON_FILE}.tmp" "$JSON_FILE"
    else
      warn "Baseline check did not finish (rc=$base_rc); its findings are missing"
      json_append "findings" '{"id":"baseline.check_failed","title":"The baseline check did not finish, its findings are missing","severity":"medium","status":"unfixed","source":"baseline"}'
    fi
    rm -f "$BASE_JSON"
  else
    warn "verify-security-json.sh not found; skipping baseline check"
  fi
fi

# --- The scanners, Lynis and chkrootkit, run in audit mode only (issue
# #151). harden is provisioning plus the fast look at its own result (the
# firewall state, the baseline check, the process check); a scan there
# takes minutes, and a time limit on it would show old findings or none.
# Before, the findings of a harden run held Lynis' warnings: the run says
# where they went, so a shorter list is not taken for an improvement.
if [[ "$MODE" == "harden" ]]; then
  log "Lynis and chkrootkit do not run in harden: run audit for their findings (provision-security.sh audit)"
  json_append "findings" '{"id":"scan.not_run_in_harden","title":"Lynis and chkrootkit did not run: harden does not scan, run audit for their findings","severity":"info","status":"ok","source":"scan"}'
fi

# --- Lynis audit (read-only; audit mode only)
#
# Lynis writes its results to a report file, one line per item:
#   warning[]=<test id>|<message>|<details>|<solution>|
#   suggestion[]=<test id>|<message>|<details>|<solution>|
# (include/functions: ReportWarning, ReportSuggestion; every run creates
# the file anew). Its log holds the same items as prose and its console
# output is not kept, so the report file is the one source to read.
LYNIS_REPORT="/var/log/lynis-report.dat"
LYNIS_SUGGESTIONS_LISTED=10

# Print one JSON finding per warning and suggestion of the report file $1.
# jq builds them, so quotes and backslashes in Lynis' text stay data.
lynis_findings() {
  jq -R -c '
    (if startswith("warning[]=") then {prefix: "warning[]=", severity: "high"}
     elif startswith("suggestion[]=") then {prefix: "suggestion[]=", severity: "medium"}
     else empty end) as $kind
    | (ltrimstr($kind.prefix) | split("|")) as $field
    | {id: ("lynis." + ($field[0] // "UNKNOWN")),
       title: ($field[1] // ""),
       severity: $kind.severity,
       status: "unfixed",
       source: "lynis"}
      + (($field[2] // "") | if . == "" or . == "-" then {} else {detail: .} end)
      + (($field[3] // "") | if . == "" or . == "-" then {} else {solution: .} end)
  ' "$1"
}

if [[ "$MODE" == "audit" ]]; then
  log "Running Lynis audit"
  LYNIS_MARK="$(mktemp)"
  lynis audit system --quick || true

  # Only a report of this run counts: one that is older than the marker is
  # an earlier run's, and Lynis failed before it could write a new one.
  if [[ -f "$LYNIS_REPORT" && ! "$LYNIS_MARK" -nt "$LYNIS_REPORT" ]]; then
    lynis_listed=0
    lynis_not_listed=0
    while IFS= read -r finding; do
      if [[ "$finding" == *'"severity":"medium"'* ]]; then
        if (( lynis_listed >= LYNIS_SUGGESTIONS_LISTED )); then
          lynis_not_listed=$((lynis_not_listed + 1))
          continue
        fi
        lynis_listed=$((lynis_listed + 1))
      fi
      json_append "findings" "$finding"
    done < <(lynis_findings "$LYNIS_REPORT")
    if (( lynis_not_listed > 0 )); then
      json_append "findings" "$(jq -n -c --arg count "$lynis_not_listed" --arg report "$LYNIS_REPORT" \
        '{id: "lynis.suggestions_not_listed",
          title: ($count + " more Lynis suggestions are not listed here, see " + $report),
          severity: "low", status: "unfixed", source: "lynis"}')"
    fi
  else
    warn "Lynis left no report in this run; its findings are missing"
    json_append "findings" '{"id":"lynis.no_report","title":"Lynis left no report in this run, its findings are missing","severity":"medium","status":"unfixed","source":"lynis"}'
  fi
  rm -f "$LYNIS_MARK"
fi

# --- chkrootkit (read-only; audit mode only). Its output goes to the run's
# log. Bounded, because its chkdirs check can block (issue #147). A quick
# audit (--quick) leaves it out.
if [[ "$MODE" == "audit" ]]; then
  if [[ "$QUICK" == "true" ]]; then
    log "Quick audit: chkrootkit left out (an audit without --quick runs it)"
  else
    log "Running chkrootkit (non-fatal, bounded to 120 seconds: chkdirs can block, issue #147)"
    timeout 120 chkrootkit || true
  fi
fi

# --- Process snapshot check (read-only; audit and harden modes only) — issue #58
# Findings merge into the same JSON, so latest.md, the D-Bus backend and the
# GUI dashboard pick them up without further changes.
# LS_VERIFY_PROCESSES overrides the script path (test seam).
if [[ "$MODE" == "audit" || "$MODE" == "harden" ]]; then
  VERIFY_PROCESSES="${LS_VERIFY_PROCESSES:-${SCRIPT_DIR}/verify-processes.sh}"
  if [[ -f "$VERIFY_PROCESSES" ]]; then
    log "Running process snapshot check"
    PROC_JSON="$(mktemp)"
    proc_args=(--json-out "$PROC_JSON")
    if [[ -f "${CFG_DIR}/process-allowlist" ]]; then
      proc_args+=(--allowlist "${CFG_DIR}/process-allowlist")
    fi
    # Exit 1 means findings present; never abort provisioning on this check.
    bash "$VERIFY_PROCESSES" "${proc_args[@]}" || true
    if [[ -s "$PROC_JSON" ]] && jq -e '.findings | type == "array"' "$PROC_JSON" >/dev/null 2>&1; then
      while IFS= read -r finding; do
        json_append "findings" "$finding"
      done < <(jq -c '.findings[]' "$PROC_JSON")
    else
      warn "Process check produced no valid JSON; skipping its findings"
    fi
    rm -f "$PROC_JSON"
  else
    warn "verify-processes.sh not found; skipping process check"
  fi
fi

# --- SSH password fix: the effective configuration ----------------------------
# sshd takes the first value it obtains for a keyword, and Debian and Ubuntu
# include /etc/ssh/sshd_config.d/*.conf at the start of sshd_config, so a
# drop-in there overrides sshd_config (sshd_config(5)). sshd -T prints the
# effective configuration, one lowercase keyword and its value per line
# (sshd(8)). LS_SSHD_CONFIG_D is the test seam for the drop-in directory.
SSHD_CONFIG_D="${LS_SSHD_CONFIG_D:-/etc/ssh/sshd_config.d}"

# The value of passwordauthentication in the effective configuration
# (sshd_effective_config, common.sh), nothing when sshd printed none or
# the configuration names none.
sshd_effective_password_auth() {
  sshd_effective_config || return 0
  awk '$1 == "passwordauthentication" { print $2; exit }' <<< "$SSHD_CONFIG"
}

# The drop-ins that set PasswordAuthentication to anything but no, one per
# line, in the order of the glob. Keywords are case-insensitive
# (sshd_config(5)); a line may be indented, as in a Match block.
sshd_password_auth_dropins() {
  local f
  for f in "$SSHD_CONFIG_D"/*.conf; do
    [[ -f "$f" ]] || continue
    if awk '
      { sub(/^[ \t]+/, ""); n = split($0, w, /[ \t=]+/); v = w[2]; gsub(/"/, "", v) }
      n >= 2 && tolower(w[1]) == "passwordauthentication" && v != "no" { found = 1 }
      END { exit !found }' "$f"; then
      printf '%s\n' "$f"
    fi
  done
}

# The fix_error of an SSH password fix that sshd -T does not confirm: what
# sshd -T reports ($1) and the drop-ins that keep password login on.
sshd_password_auth_error() {
  local effective="$1" files
  if [[ -z "$effective" ]]; then
    printf 'sshd -T did not report passwordauthentication after the change\n'
    return 0
  fi
  files="$(sshd_password_auth_dropins | paste -sd, -)"
  if [[ -n "$files" ]]; then
    printf 'sshd -T reports passwordauthentication %s after the change: another file of the sshd configuration still sets it: %s\n' \
      "$effective" "${files//,/, }"
  else
    printf 'sshd -T reports passwordauthentication %s after the change: no file in %s sets it, so another file of the sshd configuration or the default (yes) does\n' \
      "$effective" "$SSHD_CONFIG_D"
  fi
}

# Put /etc/ssh/sshd_config back from the backup the SSH fix took ($1).
restore_sshd_config() {
  if [[ -f "$1" ]]; then
    cp -a "$1" /etc/ssh/sshd_config
  else
    warn "Backup $1 missing; cannot restore previous sshd_config"
  fi
}

# --- Fix handler (targeted; no provisioning in fix mode) ----------------------
if [[ "$MODE" == "fix" && -n "$TARGET" ]]; then
  case "$TARGET" in
    lynis.KRNL-5830)
      log "Fix: Reboot required for kernel update"
      warn "System must reboot to apply kernel security patches."
      json_add "fix_applied" "true"
      json_add "fix_note" "Reboot required"
      ;;
    ssh.password_auth_enabled)
      log "Fix: Disabling SSH password authentication"
      # sshd -T of the key login check and sshd -t need the privilege
      # separation directory, which the SSH service creates when it starts
      # (ensure_sshd_runtime_dir, common.sh): created first, whatever the
      # answer, so that the consent text of a first run and of the run that
      # carries the consent come from the same state.
      ensure_sshd_runtime_dir
      # Password login off ends SSH access for whoever has no working key
      # login, so the fix asks check-ssh-key-login.sh first, as harden does
      # for the baseline. On yes it goes on. Otherwise it changes nothing
      # unless LS_SSH_FIX_CONSENT holds exactly the consent text for the
      # answer of now (ssh_fix_consent_text): a person agreed to that very
      # answer, through the CLI on a terminal. An answer that changed since
      # then gives another text and leaves the fix out again.
      SSH_FIX_GO=true
      if ! ssh_key_login_check; then
        SSH_FIX_CONSENT="$(ssh_fix_consent_text)"
        if [[ "${LS_SSH_FIX_CONSENT:-}" == "$SSH_FIX_CONSENT" ]]; then
          log "Key login over SSH is not confirmed; applying the fix with the consent given to: ${SSH_FIX_CONSENT}"
        else
          SSH_FIX_GO=false
          warn "SSH password fix left out: $(ssh_key_login_reason)"
          json_add "fix_applied" "false"
          json_add "fix_error" "Left out: ${SSH_FIX_CONSENT} ${SSH_FIX_DELIBERATELY}"
          json_add "fix_consent" "$SSH_FIX_CONSENT"
        fi
      fi
      if [[ "$SSH_FIX_GO" == "true" ]]; then
        # The script runs as root here: its root check at the top ends every
        # mode but plan for any other user. So nothing goes through sudo.
        SSHD_BAK="$(backup_config /etc/ssh/sshd_config)"
        sed -i 's/#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
        if ! sshd -t; then
          warn "sshd -t validation failed, keeping previous config"
          restore_sshd_config "$SSHD_BAK"
          json_add "fix_applied" "false"
          json_add "fix_error" "sshd validation failed"
        else
          # Applied only when the effective configuration has password login
          # off: a drop-in can keep it on whatever sshd_config says. sshd is
          # reloaded only then, through the SSH unit the host has
          # (reload_ssh_unit, common.sh); a reload that fails puts
          # sshd_config back, as the other failures of the fix do.
          SSHD_PW_AUTH="$(sshd_effective_password_auth)"
          if [[ "$SSHD_PW_AUTH" == "no" ]]; then
            if reload_ssh_unit; then
              json_add "fix_applied" "true"
              json_add "fix_note" "SSH password auth disabled"
            else
              warn "The SSH unit could not be reloaded; keeping previous config"
              restore_sshd_config "$SSHD_BAK"
              json_add "fix_applied" "false"
              json_add "fix_error" "The SSH unit could not be reloaded (systemctl reload failed); sshd_config was put back"
            fi
          else
            SSHD_PW_ERROR="$(sshd_password_auth_error "$SSHD_PW_AUTH")"
            warn "$SSHD_PW_ERROR; keeping previous config"
            restore_sshd_config "$SSHD_BAK"
            json_add "fix_applied" "false"
            json_add "fix_error" "$SSHD_PW_ERROR"
          fi
        fi
      fi
      ;;
    firewall.disabled)
      log "Fix: Enabling UFW"
      # Same order as harden: the rule for SSH first, the firewall only
      # when the rule is there, and applied only when UFW says it is active.
      # The files ufw writes are backed up first, and the backups of those
      # it left alone are dropped at the end, as in harden. sshd -T, which
      # names the ports, needs its privilege separation directory
      # (ensure_sshd_runtime_dir, common.sh).
      ensure_sshd_runtime_dir
      backup_config_ufw_files
      if ! command -v ufw >/dev/null 2>&1; then
        json_add "fix_applied" "false"
        json_add "fix_error" "ufw is not installed"
      elif ! ufw_allow_ssh; then
        warn "The UFW rule for SSH could not be added; not enabling the firewall"
        json_add "fix_applied" "false"
        json_add "fix_error" "The UFW rule for SSH could not be added, the firewall was not enabled"
      else
        ufw --force enable || true
        if ufw_is_active; then
          json_add "fix_applied" "true"
          json_add "fix_note" "UFW enabled"
        else
          json_add "fix_applied" "false"
          json_add "fix_error" "UFW is not active after ufw --force enable"
        fi
      fi
      backup_drop_unchanged_ufw_files
      ;;
    *)
      warn "Unknown fix target: $TARGET"
      json_add "fix_error" "unknown target"
      ;;
  esac
fi

# --- Generate user-friendly Markdown report
# Root writes it beside the run's log and JSON; write_report_copy puts the
# copy at $SUMMARY_MD.
REPORT_MD="$LOG_DIR/provision-security_${TS}.md"
cat > "$REPORT_MD" <<EOF
# Linux-Setup Security Report
**Generated:** $(date)
**Distro:** $(source /etc/os-release; echo "$NAME $VERSION_ID")
**Log:** $LOG_FILE
**JSON:** $JSON_FILE

## 🔍 Key Findings

$(jq -r '.findings[] | "- **[\(.severity | ascii_upcase)]** \(.title) (\(.id))"' "$JSON_FILE" 2>/dev/null || echo "- No findings recorded.")

## 🛠️ Next Steps (Recommended)

- [ ] Review firewall rules: \`sudo ufw status verbose\`
- [ ] Monitor Fail2ban: \`sudo fail2ban-client status\`
- [ ] Review process findings: \`make verify-processes\`
- [ ] Check config backups: \`make rollback-list\`
- [ ] Automatic security updates and the weekly AIDE check are already scheduled

> 💡 Open this report anytime with: \`xdg-open "$SUMMARY_MD"\`
EOF

# root_only_dir <path> - true when <path> and every directory above it up to
# / is a directory, not a link, owned by uid 0 and writable by neither its
# group nor others, so that no other account can put a link there or swap a
# directory on the way down. An absolute path without "." or ".." parts is
# required. bash's -L tests a link itself and -d its target (help test);
# stat without -L reports on a link itself (GNU coreutils, "stat
# invocation"), and is reached only for a path that is no link.
root_only_dir() {
  local p="$1" st re='^0 ([0-7]+)$' two='//' one='/'
  [[ "$p" == /* ]] || return 1
  while [[ "$p" == *//* ]]; do p="${p//"$two"/"$one"}"; done
  while [[ "$p" == */ && "$p" != / ]]; do p="${p%/}"; done
  [[ "$p/" != */../* && "$p/" != */./* ]] || return 1
  while :; do
    [[ ! -L "$p" && -d "$p" ]] || return 1
    st="$(stat -c '%u %a' -- "$p")" || return 1
    [[ "$st" =~ $re ]] || return 1
    (( (8#${BASH_REMATCH[1]} & 8#022) == 0 )) || return 1
    [[ "$p" != / ]] || return 0
    p="$(dirname -- "$p")"
  done
}

# write_report_copy - put the copy of $REPORT_MD at $SUMMARY_MD.
# With an invoking user the copy is that user's own file (editors open it
# read-write, issue #130), and root does nothing below that user's home: a
# process with the user's uid, gid and groups, no capabilities and an
# environment of PATH alone creates the directory and writes the file,
# reading the report from its standard input. setpriv(1) changes the ids without
# a PAM session, which runuser(1) recommends when none is needed. The
# file is written under a temporary name and renamed onto latest.md, so
# whatever stood at that name is replaced, not written through. timeout
# bounds a home that does not answer. Without an invoking user root writes
# the copy itself, the same way, and only below a home that is root's
# alone ($HOME is the caller's to set): the home and, when it is there, the
# report directory must pass root_only_dir, else no copy is written. What
# failed goes to stderr, in one line.
write_report_copy() {
  local dir tmp
  dir="$(dirname -- "$SUMMARY_MD")"
  if [[ -z "$REPORT_UID" ]]; then
    if ! root_only_dir "$USER_HOME"; then
      echo "the home $USER_HOME is not a directory that only root may change" >&2
      return 1
    fi
    if [[ -e "$dir" || -L "$dir" ]] && ! root_only_dir "$dir"; then
      echo "$dir is not a directory that only root may change" >&2
      return 1
    fi
    tmp="$dir/.latest.md.new"
    mkdir -p -- "$dir" && rm -f -- "$tmp" && cat -- "$REPORT_MD" > "$tmp" \
      && mv -f -T -- "$tmp" "$SUMMARY_MD" && return 0
    rm -f -- "$tmp"
    return 1
  fi
  timeout 60 setpriv --reuid="$REPORT_UID" --regid="$REPORT_GID" --init-groups --inh-caps=-all \
    -- /usr/bin/env -i PATH=/usr/bin:/bin /bin/sh -c '
      cd / && mkdir -p -- "$1" || exit 1
      tmp="$1/.latest.md.new"
      rm -f -- "$tmp" && cat > "$tmp" && mv -f -T -- "$tmp" "$2" && exit 0
      rm -f -- "$tmp"
      exit 1' sh "$dir" "$SUMMARY_MD" < "$REPORT_MD"
}

log "Report: $SUMMARY_MD"
# A copy that could not be written is a finding, not the end of the run:
# the report stays in the log directory.
if ! copy_error="$(write_report_copy 2>&1 >/dev/null)"; then
  warn "The report could not be written to $SUMMARY_MD${REPORT_USER:+ as $REPORT_USER}; it is in $REPORT_MD${copy_error:+ ($copy_error)}"
  json_append "findings" "$(jq -n -c --arg path "$SUMMARY_MD" --arg kept "$REPORT_MD" \
    '{id: "report.copy_failed",
      title: ("The report could not be written to " + $path + ", it is in " + $kept),
      severity: "low", status: "unfixed", source: "report"}')"
fi
# Last JSON write: a run JSON without `finished` is a run still going or one
# that died. The backend's GetLatest shows only finished runs.
json_set "finished" "$(date -Iseconds)"
log "JSON:   $JSON_FILE"
log "Done. Logs under: ${LOG_DIR}"