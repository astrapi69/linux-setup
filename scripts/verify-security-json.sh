#!/usr/bin/env bash
set -euo pipefail

# verify-security-json.sh — Checks packages, services, Falco rules
# and writes a machine-readable JSON summary with ready-to-run fix commands.
#
# Usage:
#   bash scripts/verify-security-json.sh [--json-out /path/to/report.json]
#
# Works on Manjaro/Arch (pacman) and Debian/Ubuntu (apt/dpkg).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

# ---------- Args ----------
JSON_OUT="${HOME}/tmp/linux_setup_security_report.json"
if [[ "${1:-}" == "--json-out" ]] && [[ -n "${2:-}" ]]; then
  JSON_OUT="$2"
fi
JSON_DIR="$(dirname -- "$JSON_OUT")"
mkdir -p -- "$JSON_DIR"

# Need python3 to emit JSON safely
if ! command -v python3 >/dev/null 2>&1; then
  err "python3 not found; cannot write JSON. Install python3 and rerun."
  exit 3
fi

# The checks hand their results to the JSON writer at the end through files
# in this directory; the Falco alerts check puts the journal entries it read
# here.
TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT

# ---------- Profile ----------
# harden records the profile it applied as LS_PROFILE in
# /etc/default/linux-setup, and the daily unit passes that file on as its
# environment. A profile that leaves Falco out (ENABLE_FALCO=false in its
# file) must not report Falco as missing or stopped. Without a recorded
# profile, or with one that has no file here, the full set is expected.
# LS_DEFAULTS_FILE overrides the location (test seam).
EXPECT_FALCO=true
LS_DEFAULTS_FILE="${LS_DEFAULTS_FILE:-/etc/default/linux-setup}"
recorded_profile="${LS_PROFILE:-}"
if [[ -z "$recorded_profile" && -r "$LS_DEFAULTS_FILE" ]]; then
  recorded_profile="$(sed -n 's/^LS_PROFILE="\{0,1\}\([A-Za-z0-9_-]*\)"\{0,1\}$/\1/p' "$LS_DEFAULTS_FILE" | tail -n 1)"
fi
if is_profile_name "$recorded_profile"; then
  recorded_profile_file="${SCRIPT_DIR}/../security/profiles/${recorded_profile}.conf"
  if [[ -f "$recorded_profile_file" ]] && grep -q '^ENABLE_FALCO=false[[:space:]]*$' "$recorded_profile_file"; then
    EXPECT_FALCO=false
  fi
fi

# ---------- Accumulators ----------
ok_pkgs=()
missing_pkgs=()
ok_bins=()
missing_bins=()
services_running=()
services_stopped=()
services_masked=()
services_notfound=()
falco_rules_validation="skipped"

# ---------- Header ----------
echo "== linux-setup security verification =="
echo "OS: $(os_id)   PM: $(pm_detect)"
echo

# ---------- Packages ----------
echo "== Checking packages =="
if [[ "$(pm_detect)" == "unknown" ]]; then
  err "Unsupported distro (need pacman or apt)"
else
  for p in "${PKGS[@]}"; do
    if [[ "$p" == "falco" && "$EXPECT_FALCO" != "true" ]]; then
      dim "falco not expected (profile $recorded_profile)"
      continue
    fi
    if pkg_installed "$p"; then
      v="$(pkg_version "$p")"
      ok_pkgs+=("${p}${v:+@$v}")
      ok "$p installed${v:+ (version $v)}"
    else
      missing_pkgs+=("$p")
      err "$p missing"
    fi
  done
  if ((${#missing_pkgs[@]})); then
    echo
    warn "Install missing packages with:"
    echo "$(suggest_install_line "${missing_pkgs[@]}")"
  fi
fi
echo

# ---------- Binaries ----------
echo "== Checking key binaries =="
missing_bins=()
ok_bins=()
for b in "${BINARIES[@]}"; do
  [[ "$b" == "falco" && "$EXPECT_FALCO" != "true" ]] && continue
  if command -v "$b" >/dev/null 2>&1; then ok_bins+=("$b"); ok "$b found"; else missing_bins+=("$b"); warn "$b not found in PATH"; fi
done
echo

# ---------- Services ----------
echo "== Checking services =="

# unit_state <unit>: prints notfound, masked, active or inactive. A masked
# unit cannot be started on purpose (systemctl(1), is-enabled table), so it
# is neither stopped nor a candidate for "systemctl enable".
unit_state() {
  local svc="$1" enabled
  if ! systemctl list-unit-files "$svc" >/dev/null 2>&1; then
    echo notfound
    return 0
  fi
  enabled="$(systemctl is-enabled "$svc" 2>/dev/null || true)"
  case "$enabled" in
    masked | masked-runtime)
      echo masked
      return 0
      ;;
  esac
  if systemctl is-active --quiet "$svc"; then echo active; else echo inactive; fi
}

# record_unit <unit> <state>: files a unit under running, stopped, masked or
# not installed and prints its line.
record_unit() {
  local svc="$1" state="$2"
  case "$state" in
    active)
      services_running+=("$svc")
      ok "$svc is running"
      ;;
    inactive)
      services_stopped+=("$svc")
      err "$svc is not running"
      ;;
    masked)
      services_masked+=("$svc")
      warn "$svc is masked (skipped)"
      ;;
    *)
      services_notfound+=("$svc")
      warn "$svc not installed"
      ;;
  esac
}

for svc in "${SERVICES[@]}"; do
  record_unit "$svc" "$(unit_state "$svc")"
done

# Falco: the driver units are alternatives. Falco runs when any of them is
# active; it is stopped once (the unit to start: the enabled one, else the
# first installed) when none is; masked and missing drivers are no problem.
falco_running=0
falco_inactive=()
falco_active=()
falco_units=("${FALCO_SERVICES[@]}")
if [[ "$EXPECT_FALCO" != "true" ]]; then
  falco_units=()
  dim "Falco units not expected (profile $recorded_profile)"
fi
for svc in "${falco_units[@]+"${falco_units[@]}"}"; do
  state="$(unit_state "$svc")"
  if [[ "$state" == "inactive" ]]; then
    falco_inactive+=("$svc")
  else
    record_unit "$svc" "$state"
    if [[ "$state" == "active" ]]; then
      falco_running=1
      falco_active+=("$svc")
    fi
  fi
done
if ((${#falco_inactive[@]})); then
  if ((falco_running)); then
    ok "Falco is running; inactive alternative driver units ignored: ${falco_inactive[*]}"
  else
    falco_pick="${falco_inactive[0]}"
    for svc in "${falco_inactive[@]}"; do
      if [[ "$(systemctl is-enabled "$svc" 2>/dev/null || true)" == "enabled" ]]; then
        falco_pick="$svc"
        break
      fi
    done
    record_unit "$falco_pick" inactive
  fi
fi
echo

# ---------- Falco rules validation ----------
echo "== Validating Falco local rules =="
RULE="/etc/falco/falco_rules.local.yaml"
if [[ "$EXPECT_FALCO" != "true" ]]; then
  dim "Falco not expected (profile $recorded_profile); validation skipped"
elif command -v falco >/dev/null 2>&1; then
  if [[ -f "$RULE" ]]; then
    if falco --validate "$RULE" >/dev/null 2>&1; then
      falco_rules_validation="ok"
      ok "Falco local rules validate ($RULE)"
    else
      falco_rules_validation="failed"
      err "Falco rule validation failed ($RULE)"
      falco --validate "$RULE" || true
    fi
  else
    falco_rules_validation="no_rules"
    warn "No local rules at $RULE (optional)"
  fi
else
  falco_rules_validation="no_falco"
  warn "Falco binary not present; skipping validation"
fi
echo

# ---------- Falco alerts ----------
# Falco raises an alert when an event matches one of its rules. The units of
# the Falco package discard its standard output (StandardOutput=null in
# scripts/systemd/ of falcosecurity/falco 0.45.2), so an alert reaches the
# journal of the unit through Falco's syslog output (syslog_output, on in the
# falco.yaml of the package): one message per alert, the rule's priority as
# its syslog priority (outputs_syslog.cpp; Falco's priorities emergency to
# debug are 0 to 7, falco_common.h, the levels of syslog(3)). So
# journalctl --priority=warning selects the alerts of priority warning and
# above, together with Falco's own log messages of those levels, which the
# JSON writer tells apart by their form.
#
# The period: from the run before to this one, that is one day, or seven
# with the weekly schedule (timer.schedule in the system settings), plus the
# 10 minutes security-check.timer may start late (RandomizedDelaySec), so
# that two runs leave no gap. At most FALCO_ALERT_ENTRIES entries are read,
# the newest: journalctl walks back from the end of the journal (--reverse)
# through the entries of the unit and priorities asked for, and stops at
# --since or after --lines (journalctl.c, systemd 249 and 255). --all keeps
# a message of more than 4096 bytes, which --output=json prints as null
# otherwise (journalctl(1)).
#
# Falco not expected by the profile, absent or not running, or a journal
# that cannot be read: nothing is read and no finding made. A missing or
# stopped Falco is reported by the package and service checks above.
# LS_SETTINGS_FILE overrides the settings location (test seam).
echo "== Checking Falco alerts =="
FALCO_ALERT_ENTRIES=10000
FALCO_LATE_START_MINUTES=10
falco_journal_units=()
if [[ "$EXPECT_FALCO" != "true" ]]; then
  dim "Falco not expected (profile $recorded_profile); its alerts are not read"
elif ((${#falco_active[@]} == 0)); then
  dim "No Falco unit is running; its alerts are not read"
elif ! command -v journalctl >/dev/null 2>&1; then
  warn "journalctl not found; Falco alerts not read"
else
  # falco.service is an alias of the driver unit in the package; the journal
  # knows the unit by its own name, which systemctl show -p Id prints. The
  # name goes into the finding's command, so only a plain service name is
  # taken (the letters are listed: a range in a bracket expression follows
  # the locale's collating sequence, bash(1)).
  falco_unit_re='^[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789:_.@-]+\.service$'
  for svc in "${falco_active[@]}"; do
    unit="$(systemctl show --value -p Id "$svc" 2>/dev/null || true)"
    [[ "$unit" =~ $falco_unit_re ]] || unit="$svc"
    known=0
    for seen in "${falco_journal_units[@]+"${falco_journal_units[@]}"}"; do
      if [[ "$seen" == "$unit" ]]; then known=1; fi
    done
    if ((known == 0)); then falco_journal_units+=("$unit"); fi
  done
  SETTINGS_FILE="${LS_SETTINGS_FILE:-/etc/linux-setup/settings.json}"
  falco_schedule="$(python3 -I -c 'import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        value = json.load(f).get("timer.schedule")
except Exception:
    value = None
print(value if isinstance(value, str) else "")' "$SETTINGS_FILE" 2>/dev/null || true)"
  falco_period_days=1
  if [[ "$falco_schedule" == "weekly-sun-03:00" ]]; then falco_period_days=7; fi
  falco_since_epoch=$(($(date +%s) - falco_period_days * 86400 - FALCO_LATE_START_MINUTES * 60))
  falco_since="$(date -u -d "@$falco_since_epoch" '+%Y-%m-%d %H:%M:%S UTC')"
  falco_unit_args=()
  for unit in "${falco_journal_units[@]}"; do falco_unit_args+=("--unit=$unit"); done
  if journalctl --quiet --no-pager --output=json --output-fields=MESSAGE --all \
    --priority=warning --reverse --lines="$FALCO_ALERT_ENTRIES" --since="$falco_since" \
    "${falco_unit_args[@]}" >"$TMPDIR/falco_journal.json" 2>/dev/null; then
    printf '%s\n' "${falco_journal_units[@]}" >"$TMPDIR/falco_units.txt"
    printf '%s' "$falco_since" >"$TMPDIR/falco_since.txt"
    printf '%s' "$FALCO_ALERT_ENTRIES" >"$TMPDIR/falco_limit.txt"
    ok "Falco alerts read from the journal of ${falco_journal_units[*]} since $falco_since"
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
      dim "Not run as root: the journal may hide Falco's messages from this user"
    fi
  else
    rm -f -- "$TMPDIR/falco_journal.json"
    warn "The journal of ${falco_journal_units[*]} could not be read; Falco alerts not read"
  fi
fi
echo

# ---------- Sysctl baseline (issue #65) ----------
echo "== Checking sysctl baseline =="
SYSCTL_CONF="${LS_SYSCTL_CONF:-/etc/sysctl.d/99-linux-setup.conf}"
if [[ ! -f "$SYSCTL_CONF" ]]; then
  SYSCTL_CONF="${SCRIPT_DIR}/../security/config/sysctl-hardening.conf"
fi
sysctl_deviations=()
if [[ -f "$SYSCTL_CONF" ]] && command -v sysctl >/dev/null 2>&1; then
  while read -r key expected; do
    [[ -n "$key" ]] || continue
    actual="$(sysctl -n "$key" 2>/dev/null || echo missing)"
    if [[ "$actual" != "$expected" ]]; then
      sysctl_deviations+=("$(printf '%s\t%s\t%s' "$key" "$actual" "$expected")")
      err "sysctl $key=$actual (expected $expected)"
    fi
  done < <(awk -F'=' '/^[a-z]/ {gsub(/[ \t]/,"",$1); gsub(/[ \t]/,"",$2); print $1, $2}' "$SYSCTL_CONF")
  if ((${#sysctl_deviations[@]} == 0)); then
    ok "sysctl baseline matches ($SYSCTL_CONF)"
  fi
else
  warn "sysctl baseline not checkable (no config or sysctl binary)"
fi
echo

# ---------- SSH baseline (issue #66) ----------
# sshd_effective_config (common.sh) reads the effective configuration with
# sshd -T, else sshd -G. An SSH server whose configuration neither prints
# is a finding: without it the check cannot tell whether password login is
# allowed. With no SSH server there is nothing to check.
echo "== Checking SSH baseline =="
ssh_deviations=()
ssh_kbd_interactive_with_pam=0
ssh_unit=""
ssh_config_unreadable=0
ssh_config_error=""
if command -v sshd >/dev/null 2>&1; then
  if sshd_effective_config; then
    SSHD_EFFECTIVE="$SSHD_CONFIG"
    if [[ "$SSHD_CONFIG_FROM" != "sshd -T" ]]; then
      warn "sshd -T printed no configuration (${SSHD_CONFIG_ERROR:-no message}); read with $SSHD_CONFIG_FROM"
    fi
    for pair in "permitrootlogin no" "passwordauthentication no" "maxauthtries 3" "x11forwarding no"; do
      key="${pair%% *}"
      expected="${pair##* }"
      actual="$(printf '%s\n' "$SSHD_EFFECTIVE" | awk -v k="$key" '$1 == k {print $2; exit}')"
      [[ -n "$actual" ]] || actual="missing"
      if [[ "$actual" != "$expected" ]]; then
        ssh_deviations+=("$(printf '%s\t%s\t%s' "$key" "$actual" "$expected")")
        err "sshd $key=$actual (expected $expected)"
      fi
    done
    if ((${#ssh_deviations[@]} == 0)); then
      ok "SSH baseline matches ($SSHD_CONFIG_FROM)"
    fi
    # With UsePAM yes, keyboard-interactive authentication asks PAM, which
    # usually asks for the password: password login stays possible with
    # PasswordAuthentication no, and sshd_config(5) says to disable one of
    # the two. sshd -T prints usepam only when sshd was built with PAM.
    # A finding only, no fix (the maintainer's decision).
    kbd_interactive="$(printf '%s\n' "$SSHD_EFFECTIVE" | awk '$1 == "kbdinteractiveauthentication" {print $2; exit}')"
    use_pam="$(printf '%s\n' "$SSHD_EFFECTIVE" | awk '$1 == "usepam" {print $2; exit}')"
    if [[ "$kbd_interactive" == "yes" && "$use_pam" == "yes" ]]; then
      ssh_kbd_interactive_with_pam=1
      # The finding says how to reload sshd: with the SSH unit this host has
      # (ssh_unit_name, common.sh), or in words where systemd has none.
      ssh_unit="$(ssh_unit_name || true)"
      err "sshd kbdinteractiveauthentication=yes with usepam=yes: password login through PAM stays possible (set KbdInteractiveAuthentication no)"
    fi
  else
    ssh_config_unreadable=1
    ssh_config_error="$SSHD_CONFIG_ERROR"
    err "sshd printed no configuration (sshd -T, then sshd -G): ${SSHD_CONFIG_ERROR:-no message}; the SSH baseline was not checked"
  fi
else
  warn "sshd not found; skipping SSH baseline check"
fi
echo

# ---------- Automatic security updates (issue #67) ----------
echo "== Checking automatic security updates =="
updates_deviations=()
if command -v apt-config >/dev/null 2>&1; then
  for key in "APT::Periodic::Update-Package-Lists" "APT::Periodic::Unattended-Upgrade"; do
    val="$(apt-config dump "$key" 2>/dev/null | sed -n 's/.*"\(.*\)".*/\1/p')"
    [[ -n "$val" ]] || val="unset"
    if [[ "$val" != "1" ]]; then
      updates_deviations+=("$(printf '%s\t%s\t1' "$key" "$val")")
      err "$key=$val (expected 1)"
    fi
  done
  if ((${#updates_deviations[@]} == 0)); then
    ok "Automatic security updates enabled"
  fi
else
  warn "apt-config not found; skipping automatic-updates check (non-apt system)"
fi
echo

# ---------- AIDE file integrity (issue #75) ----------
echo "== Checking AIDE file integrity =="
AIDE_DB="${LS_AIDE_DB:-/var/lib/aide/aide.db}"
# Prefer an explicit report; fall back to the system-wide root-produced
# report (issue #112), then the user path.
AIDE_REPORT="${LS_AIDE_REPORT:-}"
if [[ -z "$AIDE_REPORT" || ! -f "$AIDE_REPORT" ]]; then
  SYS_AIDE_REPORT="${LS_AIDE_SYSTEM_REPORT:-/var/lib/linux-setup/reports/aide_report.json}"
  if [[ -f "$SYS_AIDE_REPORT" ]]; then
    AIDE_REPORT="$SYS_AIDE_REPORT"
  else
    AIDE_REPORT="${AIDE_REPORT:-${HOME}/tmp/linux_setup_aide_report.json}"
  fi
fi
COMPLIANCE_REPORT="${LS_COMPLIANCE_REPORT:-${HOME}/tmp/linux_setup_compliance_report.json}"
aide_missing_db=0
if command -v aide >/dev/null 2>&1; then
  if [[ -f "$AIDE_DB" ]]; then
    ok "AIDE database present ($AIDE_DB)"
  elif [[ -r "$(dirname -- "$AIDE_DB")" && -x "$(dirname -- "$AIDE_DB")" ]]; then
    aide_missing_db=1
    err "AIDE database not initialized ($AIDE_DB); run scripts/install-aide.sh"
  else
    # Ubuntu ships /var/lib/aide as 700 _aide:root — a user-side verify
    # cannot stat the DB. Do not report a false negative (#147).
    warn "AIDE database not readable (private dir); relying on the last check report"
  fi
else
  warn "aide not installed; skipping file integrity check"
fi
echo

# ---------- AppArmor (issue #72) ----------
echo "== Checking AppArmor =="
apparmor_findings=()
if command -v aa-status >/dev/null 2>&1; then
  if aa-status --enabled >/dev/null 2>&1; then
    ok "AppArmor enabled"
    # aa-status(8): --complaining prints the NUMBER of loaded non-enforcing
    # policies, not a list; counting its lines always gives 1.
    complain_count="$(aa-status --complaining 2>/dev/null || true)"
    [[ "$complain_count" =~ ^[0-9]+$ ]] || complain_count=0
    if [[ "$complain_count" -gt 0 ]]; then
      apparmor_findings+=("$(printf 'apparmor.complain_profiles\tmedium\t%s profiles in complain mode' "$complain_count")")
      err "AppArmor: $complain_count profiles in complain mode"
    fi
  else
    apparmor_findings+=("$(printf 'apparmor.disabled\thigh\tAppArmor is not enabled')")
    err "AppArmor is not enabled"
  fi
else
  warn "aa-status not found; skipping AppArmor check"
fi
echo

# ---------- USBGuard (issue #77, optional) ----------
echo "== Checking USBGuard (optional) =="
usbguard_findings=()
if command -v usbguard >/dev/null 2>&1; then
  if systemctl is-active --quiet usbguard; then
    ok "USBGuard active"
  else
    usbguard_findings+=("$(printf 'usbguard.not_running\tmedium\tUSBGuard installed but not running')")
    err "USBGuard installed but not running"
  fi
else
  ok "USBGuard not installed (optional hardening)"
fi
echo

# ---------- Firewall ----------
# The ufw package and ufw.service say nothing about the firewall: the unit
# is active (exited) whether UFW is enabled or not. `ufw status` prints
# "Status: active" or "Status: inactive" for root and an error for
# everyone else; LC_ALL=C keeps the line in English (ufw builds it through
# gettext). A missing ufw is the business of the package check.
echo "== Checking firewall =="
firewall_inactive=0
if command -v ufw >/dev/null 2>&1; then
  ufw_state="$(LC_ALL=C ufw status 2>/dev/null || true)"
  case "$ufw_state" in
    "Status: active"*)
      ok "UFW is active"
      ;;
    "Status: inactive"*)
      firewall_inactive=1
      err "UFW is not active"
      ;;
    *)
      warn "UFW state not readable (ufw status needs root); skipping firewall check"
      ;;
  esac
else
  warn "ufw not found; skipping firewall check"
fi
echo

# ---------- Summary ----------
echo "== Summary =="
((${#ok_pkgs[@]}))          && ok   "Installed packages: ${ok_pkgs[*]}"
((${#missing_pkgs[@]}))     && err  "Missing packages: ${missing_pkgs[*]}"
((${#ok_bins[@]}))          && ok   "Binaries present: ${ok_bins[*]}"
((${#missing_bins[@]}))     && warn "Missing binaries: ${missing_bins[*]}"
((${#services_running[@]})) && ok   "Running services: ${services_running[*]}"
((${#services_stopped[@]})) && err  "Stopped services: ${services_stopped[*]}"
((${#services_masked[@]}))  && warn "Masked services: ${services_masked[*]}"
((${#services_notfound[@]}))&& warn "Not installed services: ${services_notfound[*]}"

# ---------- Build fix commands ----------
install_cmd=""
enable_cmds=()
start_cmds=()
if ((${#missing_pkgs[@]})); then
  install_cmd="$(suggest_install_line "${missing_pkgs[@]}")"
fi
for s in "${services_stopped[@]}"; do
  enable_cmds+=("sudo systemctl enable $s")
  start_cmds+=("sudo systemctl start $s")
done

# ---------- Emit JSON via python (temp files, no NUL pitfalls) ----------
write_list() {
  local file="$1"
  shift || true
  : >"$file"
  for item in "$@"; do printf '%s\n' "$item" >>"$file"; done
}

printf '%s' "$(os_id)" > "$TMPDIR/distro.txt"
printf '%s' "$(pm_detect)"     > "$TMPDIR/pm.txt"

write_list "$TMPDIR/ok_pkgs.txt"          "${ok_pkgs[@]}"
write_list "$TMPDIR/missing_pkgs.txt"     "${missing_pkgs[@]}"
write_list "$TMPDIR/ok_bins.txt"          "${ok_bins[@]}"
write_list "$TMPDIR/missing_bins.txt"     "${missing_bins[@]}"
write_list "$TMPDIR/services_running.txt" "${services_running[@]}"
write_list "$TMPDIR/services_stopped.txt" "${services_stopped[@]}"
write_list "$TMPDIR/services_masked.txt"  "${services_masked[@]}"
write_list "$TMPDIR/services_none.txt"    "${services_notfound[@]}"
write_list "$TMPDIR/sysctl_deviations.txt" "${sysctl_deviations[@]}"
write_list "$TMPDIR/ssh_deviations.txt" "${ssh_deviations[@]}"
write_list "$TMPDIR/updates_deviations.txt" "${updates_deviations[@]}"
write_list "$TMPDIR/apparmor_findings.txt" "${apparmor_findings[@]}"
write_list "$TMPDIR/usbguard_findings.txt" "${usbguard_findings[@]}"

printf '%s' "$falco_rules_validation" > "$TMPDIR/falco_val.txt"
printf '%s' "$aide_missing_db" > "$TMPDIR/aide_missing_db.txt"
printf '%s' "$firewall_inactive" > "$TMPDIR/firewall_inactive.txt"
printf '%s' "$ssh_kbd_interactive_with_pam" > "$TMPDIR/ssh_kbd_interactive_with_pam.txt"
printf '%s' "$ssh_unit" > "$TMPDIR/ssh_unit.txt"
printf '%s' "$ssh_config_unreadable" > "$TMPDIR/ssh_config_unreadable.txt"
printf '%s' "$ssh_config_error" > "$TMPDIR/ssh_config_error.txt"
printf '%s' "$AIDE_REPORT" > "$TMPDIR/aide_report_path.txt"
printf '%s' "$COMPLIANCE_REPORT" > "$TMPDIR/compliance_report_path.txt"
printf '%s' "$install_cmd"            > "$TMPDIR/install_cmd.txt"
write_list "$TMPDIR/enable_cmds.txt"  "${enable_cmds[@]}"
write_list "$TMPDIR/start_cmds.txt"   "${start_cmds[@]}"

python3 - "$JSON_OUT" "$TMPDIR" <<'PY'
import json, sys, os, re

out_path = sys.argv[1]
tmpdir   = sys.argv[2]

def read_str(name):
    p = os.path.join(tmpdir, name)
    try:
        with open(p, 'r', encoding='utf-8') as f:
            return f.read().replace('\r', '').strip()
    except FileNotFoundError:
        return ""

def read_list(name):
    p = os.path.join(tmpdir, name)
    if not os.path.exists(p):
        return []
    with open(p, 'r', encoding='utf-8', errors='replace') as f:
        return [line.rstrip('\n') for line in f if line.rstrip('\n') != ""]

aide_findings = []
if read_str("aide_missing_db.txt") == "1":
    aide_findings.append({
        "id": "aide.not_initialized",
        "title": "AIDE database not initialized",
        "severity": "medium",
        "status": "unfixed",
        "source": "aide",
    })
aide_report_path = read_str("aide_report_path.txt")
if aide_report_path and os.path.exists(aide_report_path):
    try:
        with open(aide_report_path, encoding="utf-8") as af:
            aide_doc = json.load(af)
        aide_report_findings = aide_doc.get("findings", [])
        if isinstance(aide_report_findings, list):
            aide_findings.extend(aide_report_findings)
    except Exception:
        pass

compliance_findings = []
compliance_report_path = read_str("compliance_report_path.txt")
if compliance_report_path and os.path.exists(compliance_report_path):
    try:
        with open(compliance_report_path, encoding="utf-8") as cf:
            compliance_doc = json.load(cf)
        compliance_report_findings = compliance_doc.get("findings", [])
        if isinstance(compliance_report_findings, list):
            compliance_findings.extend(compliance_report_findings)
    except Exception:
        pass

# The alerts the Falco check read. falco_journal.json holds the entries
# journalctl --output=json printed, one per line; it is there only when the
# journal could be read. An alert has one of the two forms Falco 0.45.2
# writes (userspace/engine/formats.cpp): text "<time>: <Priority> <output>",
# the output JSON-escaped so that the alert stays one line, or, with
# json_output, a JSON object with "rule" and "priority". Falco's own log
# messages have neither form (logger.cpp). No text of an alert reaches the
# finding: only the count, a name of FALCO_PRIORITIES and the rule names of
# JSON alerts, cut to RULE_CHARACTERS and RULE_NAME_MAX characters.
FALCO_PRIORITIES = ("Emergency", "Alert", "Critical", "Error", "Warning",
                    "Notice", "Informational", "Debug")
FALCO_TEXT_ALERT = re.compile(r"[0-9][0-9:.TZ+-]*: (%s) " % "|".join(FALCO_PRIORITIES))
RULE_CHARACTERS = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 _-./:")
RULE_NAME_MAX = 64
RULES_LISTED = 3
UNIT_NAME = re.compile(r"[A-Za-z0-9:_.@-]+\.service")
SINCE_UTC = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} UTC")


def as_text(value):
    """A journal value as text: a string, or an array of byte values, the
    form journalctl prints a value with non-printable or non-UTF-8 bytes in
    (JOURNAL_EXPORT_FORMATS.md, systemd 255). None for anything else, such
    as the null of a value journalctl did not print."""
    if isinstance(value, str):
        return value
    if isinstance(value, list) and value and all(type(b) is int and 0 <= b <= 255 for b in value):
        return bytes(value).decode("utf-8", "replace")
    return None


def journal_message(entry):
    """The MESSAGE of an entry; of a field the entry holds more than once,
    which journalctl prints as an array of its values, the first."""
    value = entry.get("MESSAGE") if isinstance(entry, dict) else None
    text = as_text(value)
    if text is None and isinstance(value, list) and value:
        text = as_text(value[0])
    return text


def rule_name(raw):
    name = "".join(c if c in RULE_CHARACTERS else "?" for c in raw).strip()
    if len(name) > RULE_NAME_MAX:
        name = name[:RULE_NAME_MAX - 3] + "..."
    return name or "?"


def falco_alert(message):
    """(index in FALCO_PRIORITIES, rule name or None) of an alert, None for
    any other message."""
    match = FALCO_TEXT_ALERT.match(message)
    if match:
        return FALCO_PRIORITIES.index(match.group(1)), None
    if not message.startswith("{"):
        return None
    try:
        alert = json.loads(message)
    except (ValueError, RecursionError):
        return None
    if (isinstance(alert, dict) and alert.get("priority") in FALCO_PRIORITIES
            and isinstance(alert.get("rule"), str)):
        return FALCO_PRIORITIES.index(alert["priority"]), rule_name(alert["rule"])
    return None


def count_text(n, word):
    return f"{n} {word}" if n == 1 else f"{n} {word}s"


def falco_alerts_findings():
    path = os.path.join(tmpdir, "falco_journal.json")
    units = [u for u in read_list("falco_units.txt") if UNIT_NAME.fullmatch(u)]
    since = read_str("falco_since.txt")
    limit = read_str("falco_limit.txt")
    if not (os.path.exists(path) and units and SINCE_UTC.fullmatch(since)
            and re.fullmatch(r"[0-9]+", limit)):
        return []
    warning = FALCO_PRIORITIES.index("Warning")
    entries = alerts = text_alerts = 0
    highest = len(FALCO_PRIORITIES)
    rules = {}
    with open(path, "rb") as f:
        for line in f:
            entries += 1
            try:
                message = journal_message(json.loads(line))
            except (ValueError, RecursionError):
                continue
            alert = falco_alert(message) if message else None
            if alert is None or alert[0] > warning:
                continue
            priority, rule = alert
            alerts += 1
            highest = min(highest, priority)
            if rule is None:
                text_alerts += 1
            else:
                rules[rule] = rules.get(rule, 0) + 1
    if not alerts:
        return []
    count = count_text(alerts, "alert")
    if entries >= int(limit):
        count = "at least " + count
    ranked = sorted(rules.items(), key=lambda item: (-item[1], item[0]))
    if ranked:
        parts = ["Rules that fired most: " + ", ".join(
            f"{name} ({n})" for name, n in ranked[:RULES_LISTED])]
        if len(ranked) > RULES_LISTED:
            parts.append(count_text(len(ranked) - RULES_LISTED, "more rule") + " fired")
        if text_alerts:
            parts.append(("1 alert was" if text_alerts == 1 else f"{text_alerts} alerts were")
                         + " written as text, which does not name the rule")
        detail = "; ".join(parts)
    else:
        detail = "Falco wrote these alerts as text, which does not name the rule"
    severity = "high" if highest <= FALCO_PRIORITIES.index("Critical") else "medium"
    return [{
        "id": "falco.alerts",
        "title": f"Falco raised {count} since {since}, the highest of priority {FALCO_PRIORITIES[highest]}",
        "severity": severity,
        "status": "unfixed",
        "source": "falco",
        "detail": detail,
        "solution": ("Read them with: sudo journalctl " + " ".join(f"--unit={u}" for u in units)
                     + f' --since="{since}" --priority=warning'),
    }]


falco_alerts = falco_alerts_findings()

# How to reload sshd: with the SSH unit systemd has loaded on this host,
# ssh.service or sshd.service, and in words where it has neither.
ssh_unit = read_str("ssh_unit.txt")
ssh_reload = (f"sudo systemctl reload {ssh_unit}" if ssh_unit in ("ssh.service", "sshd.service")
              else "reload sshd")


def ssh_config_unreadable_findings():
    """The finding of an SSH server whose effective configuration sshd
    printed neither with -T nor with -G; none when it printed one or when
    there is no SSH server. A finding without a fix: the reason is the
    user's to read (sshd -t), and harden creates the directory that sshd
    -T most often lacks."""
    if read_str("ssh_config_unreadable.txt") != "1":
        return []
    said = read_str("ssh_config_error.txt") or "no message"
    return [{
        "id": "ssh.config_unreadable",
        "title": f"The SSH baseline was not checked: sshd printed no configuration ({said})",
        "detail": ("The check asked sshd for its effective configuration with sshd -T, then "
                   "with sshd -G, and neither printed one. sshd -T said: \"" + said + "\". "
                   "Without the configuration the check cannot tell whether password login "
                   "or root login over SSH is allowed. Run sudo sshd -t to see the reason. "
                   "On Debian and Ubuntu, sshd -t and sshd -T need the directory /run/sshd, "
                   "which the SSH service creates when it starts and harden creates too "
                   "(until the next reboot, which empties /run): after the SSH service has "
                   "started once, or after a harden run, the check can read the "
                   "configuration. sshd -G does not need that directory, but only OpenSSH "
                   "9.3 and later have it."),
        "severity": "high",
        "status": "unfixed",
        "source": "ssh",
    }]


ssh_config_unreadable = ssh_config_unreadable_findings()

doc = {
  "os":               read_str("distro.txt"),
  "package_manager":  read_str("pm.txt"),
  "packages": {
    "installed": read_list("ok_pkgs.txt"),
    "missing":   read_list("missing_pkgs.txt"),
  },
  "binaries": {
    "present": read_list("ok_bins.txt"),
    "missing": read_list("missing_bins.txt"),
  },
  "services": {
    "running":       read_list("services_running.txt"),
    "stopped":       read_list("services_stopped.txt"),
    "masked":        read_list("services_masked.txt"),
    "not_installed": read_list("services_none.txt"),
  },
  "falco_rules_validation": read_str("falco_val.txt") or "skipped",
  "findings": [
    {
      "id": f"sysctl.{parts[0]}",
      "title": f"sysctl {parts[0]}={parts[1]} (expected {parts[2]})",
      "severity": "medium",
      "status": "unfixed",
      "source": "sysctl",
    }
    for line in read_list("sysctl_deviations.txt")
    for parts in [line.split("\t")]
    if len(parts) == 3
  ] + [
    # Password login carries the id of the fix that switches it off
    # (provision-security.sh fix --fix ssh.password_auth_enabled), so the
    # GUI offers that fix for it; the other keys keep ssh.<key>.
    {
      "id": ("ssh.password_auth_enabled" if parts[0] == "passwordauthentication"
             else f"ssh.{parts[0]}"),
      "title": f"sshd {parts[0]}={parts[1]} (expected {parts[2]})",
      "severity": "high" if parts[0] in ("permitrootlogin", "passwordauthentication") else "medium",
      "status": "unfixed",
      "source": "ssh",
    }
    for line in read_list("ssh_deviations.txt")
    for parts in [line.split("\t")]
    if len(parts) == 3
  ] + ([
    # Keyboard-interactive login with PAM: a finding without a fix.
    {
      "id": "ssh.kbd_interactive_with_pam",
      "title": ("sshd allows password login through PAM: kbdinteractiveauthentication=yes "
                "with usepam=yes (expected kbdinteractiveauthentication no)"),
      "detail": ("With UsePAM yes, keyboard-interactive authentication asks PAM, and PAM "
                 "usually asks for the account's password, so a password login over SSH "
                 "stays possible even with PasswordAuthentication no (sshd_config(5)). "
                 "Set KbdInteractiveAuthentication no in the sshd configuration: sshd takes "
                 "the first value it reads, and on Debian and Ubuntu the files in "
                 "/etc/ssh/sshd_config.d/ are read before /etc/ssh/sshd_config. Then run "
                 f"sudo sshd -t, {ssh_reload} and confirm with sudo sshd -T. Ubuntu's shipped "
                 "/etc/ssh/sshd_config sets KbdInteractiveAuthentication no."),
      "severity": "medium",
      "status": "unfixed",
      "source": "ssh",
    }
  ] if read_str("ssh_kbd_interactive_with_pam.txt") == "1" else []) + ssh_config_unreadable + [
    {
      "id": f"updates.{parts[0]}",
      "title": f"{parts[0]}={parts[1]} (expected {parts[2]})",
      "severity": "medium",
      "status": "unfixed",
      "source": "updates",
    }
    for line in read_list("updates_deviations.txt")
    for parts in [line.split("\t")]
    if len(parts) == 3
  ] + aide_findings + compliance_findings + [
    {
      "id": parts[0],
      "title": parts[2],
      "severity": parts[1],
      "status": "unfixed",
      "source": "apparmor",
    }
    for line in read_list("apparmor_findings.txt")
    for parts in [line.split("\t")]
    if len(parts) == 3
  ] + [
    {
      "id": parts[0],
      "title": parts[2],
      "severity": parts[1],
      "status": "unfixed",
      "source": "usbguard",
    }
    for line in read_list("usbguard_findings.txt")
    for parts in [line.split("\t")]
    if len(parts) == 3
  ] + falco_alerts + [
    # A unit that is installed and not running; masked and missing units
    # are not in this list.
    {
      "id": f"service.not_running.{unit}",
      "title": f"{unit} is installed but not running",
      "severity": "medium" if unit.endswith(".timer") else "high",
      "status": "unfixed",
      "source": "services",
    }
    for unit in read_list("services_stopped.txt")
  ] + [
    {
      "id": f"package.missing.{pkg}",
      "title": f"{pkg} is not installed",
      "severity": "medium",
      "status": "unfixed",
      "source": "packages",
    }
    for pkg in read_list("missing_pkgs.txt")
  ] + ([
    # Same id, title, severity and source as provision-security.sh records
    # for audit and harden: it is the finding of the fix firewall.disabled.
    {
      "id": "firewall.disabled",
      "title": "UFW firewall is not active",
      "severity": "high",
      "status": "unfixed",
      "source": "ufw",
    }
  ] if read_str("firewall_inactive.txt") == "1" else []),
  "commands": {
    "install_packages": (read_str("install_cmd.txt") or None),
    "enable_services":  read_list("enable_cmds.txt"),
    "start_services":   read_list("start_cmds.txt"),
  }
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)

# The title of the Falco finding, for the script's output and exit code.
if falco_alerts:
    with open(os.path.join(tmpdir, "falco_alerts_title.txt"), "w", encoding="utf-8") as f:
        f.write(falco_alerts[0]["title"])
PY

if [[ -s "$JSON_OUT" ]]; then
  ok "JSON written to: $JSON_OUT"
else
  err "Failed to write JSON to: $JSON_OUT"
  exit 2
fi

falco_alerts=0
if [[ -s "$TMPDIR/falco_alerts_title.txt" ]]; then
  falco_alerts=1
  err "$(<"$TMPDIR/falco_alerts_title.txt")"
fi

# ---------- Exit code ----------
rc=0
if ((${#missing_pkgs[@]})) || ((${#services_stopped[@]})) || ((${#sysctl_deviations[@]})) || ((${#ssh_deviations[@]})) || ((ssh_kbd_interactive_with_pam)) || ((ssh_config_unreadable)) || ((${#updates_deviations[@]})) || ((aide_missing_db)) || ((${#apparmor_findings[@]})) || ((${#usbguard_findings[@]})) || ((firewall_inactive)) || ((falco_alerts)); then
  rc=1
fi
exit "$rc"
