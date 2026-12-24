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
    if [[ "$state" == "active" ]]; then falco_running=1; fi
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
echo "== Checking SSH baseline =="
ssh_deviations=()
ssh_kbd_interactive_with_pam=0
if command -v sshd >/dev/null 2>&1; then
  SSHD_EFFECTIVE="$(sshd -T 2>/dev/null || true)"
  if [[ -n "$SSHD_EFFECTIVE" ]]; then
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
      ok "SSH baseline matches (sshd -T)"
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
      err "sshd kbdinteractiveauthentication=yes with usepam=yes: password login through PAM stays possible (set KbdInteractiveAuthentication no)"
    fi
  else
    warn "sshd -T produced no output; skipping SSH baseline check"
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
TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT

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
printf '%s' "$AIDE_REPORT" > "$TMPDIR/aide_report_path.txt"
printf '%s' "$COMPLIANCE_REPORT" > "$TMPDIR/compliance_report_path.txt"
printf '%s' "$install_cmd"            > "$TMPDIR/install_cmd.txt"
write_list "$TMPDIR/enable_cmds.txt"  "${enable_cmds[@]}"
write_list "$TMPDIR/start_cmds.txt"   "${start_cmds[@]}"

python3 - "$JSON_OUT" "$TMPDIR" <<'PY'
import json, sys, os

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
                 "sudo sshd -t, reload sshd and confirm with sudo sshd -T. Ubuntu's shipped "
                 "/etc/ssh/sshd_config sets KbdInteractiveAuthentication no."),
      "severity": "medium",
      "status": "unfixed",
      "source": "ssh",
    }
  ] if read_str("ssh_kbd_interactive_with_pam.txt") == "1" else []) + [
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
  ] + [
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
PY

if [[ -s "$JSON_OUT" ]]; then
  ok "JSON written to: $JSON_OUT"
else
  err "Failed to write JSON to: $JSON_OUT"
  exit 2
fi

# ---------- Exit code ----------
rc=0
if ((${#missing_pkgs[@]})) || ((${#services_stopped[@]})) || ((${#sysctl_deviations[@]})) || ((${#ssh_deviations[@]})) || ((ssh_kbd_interactive_with_pam)) || ((${#updates_deviations[@]})) || ((aide_missing_db)) || ((${#apparmor_findings[@]})) || ((${#usbguard_findings[@]})) || ((firewall_inactive)); then
  rc=1
fi
exit "$rc"
