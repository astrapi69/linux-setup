#!/usr/bin/env bash
set -euo pipefail

# linux-setup-ui.sh — TUI for linux-setup: verify, install, and manage security stack
# Requires: whiptail (or dialog), jq
# Uses your repo scripts: init_scripts.sh, verify-security-json.sh,
# provision-security.sh, install-*.sh

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$SCRIPT_DIR"

# Source init (logging + $OS)
if [[ -f "./init_scripts.sh" ]]; then
  # shellcheck disable=SC1091
  source "./init_scripts.sh"
else
  echo "[ERROR] init_scripts.sh not found next to this script." >&2
  exit 1
fi

# Ensure deps
need_cmd() { command -v "$1" >/dev/null 2>&1 || return 1; }
die() { echo "[ERROR] $*" >&2; exit 1; }

WHIPTAIL_BIN=""
if need_cmd whiptail; then WHIPTAIL_BIN="whiptail"
elif need_cmd dialog; then WHIPTAIL_BIN="dialog"
else
  die "whiptail or dialog is required. Install 'whiptail' (newt) or 'dialog'."
fi

# jq is used to read JSON report; offer to install
if ! need_cmd jq; then
  if "$WHIPTAIL_BIN" --yesno "jq is required to parse JSON reports. Install jq now?" 10 60; then
    # bash reads the installer: it needs to be there, not executable.
    if [[ -f "./install-jq.sh" ]]; then
      bash ./install-jq.sh || die "jq installation failed"
    else
      die "install-jq.sh not found. Please run your package manager to install jq."
    fi
  else
    :
  fi
fi

JSON_DEFAULT="${HOME}/tmp/linux_setup_security_report.json"

# The unified CLI of this tree, started as the file
# backend/linux_setup_cli.py. That works in a checkout and in the installed
# tree below /usr/local/lib/linux-setup, where harden puts backend/ beside
# scripts/, and needs no poetry environment. -I keeps PYTHONPATH, the user's
# site directory and the current directory out of its imports; the file
# puts its own tree root on sys.path.
CLI=(python3 -I "$REPO_ROOT/backend/linux_setup_cli.py")

# The profile of the preview, of harden and of the audits: the one picked
# under plan, harden's default until then.
TUI_PROFILE="desktop"

# What the question before harden says about SSH, in this one place.
HARDEN_SSH_NOTE="The SSH baseline switches off password login and root login over SSH. harden applies it only where scripts/check-ssh-key-login.sh confirms key login over SSH for you (the user behind sudo); otherwise it leaves SSH as it is and reports why. The check cannot see your client: on a machine you reach over SSH, make sure your key login works first."

# Helpers
run_cmd() {
  local title="$1"; shift
  local cmd=("$@")
  local output
  if output="$("${cmd[@]}" 2>&1)"; then
    "$WHIPTAIL_BIN" --title "$title" --msgbox "$output" 20 100
  else
    "$WHIPTAIL_BIN" --title "$title (FAILED)" --msgbox "$output" 20 100
  fi
}

# run_live <title> <command...>: for a command that runs for minutes. run_cmd
# shows the output only after the end, in a box that does not scroll; here
# the output goes to the terminal while the command runs, so the run shows
# what it does, and is kept in a file. After the end a box that scrolls
# shows a first line that says how the run ended, then the output without
# its colour codes. When RUN_LIVE_SAVE names a file, that output (without
# the first line) is copied there as well.
run_live() {
  local title="$1"; shift
  local out view ended rc=0
  out="$(mktemp)"
  view="$(mktemp)"
  printf '\n== %s: %s\n\n' "$title" "$*"
  "$@" 2>&1 | tee -- "$out" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    ended="Finished: exit code 0."
    title="$title: finished"
  else
    ended="FAILED: exit code $rc. The output below shows where the run stopped."
    title="$title (FAILED, exit code $rc)"
  fi
  {
    printf '%s\n\n' "$ended"
    sed 's/\x1b\[[0-9;]*m//g' -- "$out"
  } > "$view"
  if [[ -n "${RUN_LIVE_SAVE:-}" ]]; then
    sed 's/\x1b\[[0-9;]*m//g' -- "$out" > "$RUN_LIVE_SAVE"
  fi
  "$WHIPTAIL_BIN" --title "$title" --textbox "$view" 25 100 || true
  rm -f -- "$out" "$view"
}

# run_box <title> <command...>: for a command that answers in seconds. Its
# output (standard output and error) is shown in a box that scrolls; the
# title says when it failed, with its exit code. Returns that exit code.
run_box() {
  local title="$1"; shift
  local out rc=0
  out="$(mktemp)"
  "$@" > "$out" 2>&1 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    title="$title (FAILED, exit code $rc)"
  fi
  [[ -s "$out" ]] || printf '(no output)\n' > "$out"
  "$WHIPTAIL_BIN" --title "$title" --textbox "$out" 25 100 || true
  rm -f -- "$out"
  return "$rc"
}

# Validate that a string contains only safe characters (no shell metacharacters).
safe_string() {
  local s="$1"
  local pattern='^[a-zA-Z0-9/ .,_-]+$'
  [[ "$s" =~ $pattern ]]
}

# Validate a systemd unit name. systemd.unit(5) allows ASCII letters, digits,
# ":", "-", "_", "." and "\" in a unit name, "@" before the instance name of a
# template, and a type suffix such as .service; without a suffix systemctl(1)
# appends .service. On top of that the name must start with a letter or digit,
# so that systemctl never reads it as an option, and it is at most 255
# characters long. Glob characters are refused: start and stop would expand
# them to every matching unit.
safe_unit() {
  local u="$1"
  local pattern='^[A-Za-z0-9][-A-Za-z0-9:_.@\]*$'
  ((${#u} <= 255)) && [[ "$u" =~ $pattern ]]
}

tail_file_box() {
  local title="$1" file="$2"
  if [[ -s "$file" ]]; then
    "$WHIPTAIL_BIN" --title "$title" --textbox "$file" 25 100
  else
    "$WHIPTAIL_BIN" --title "$title" --msgbox "File not found or empty:\n$file" 12 80
  fi
}

# Actions
action_verify_security() {
  local json_out="$JSON_DEFAULT"
  if "$WHIPTAIL_BIN" --yesno "Run verify-security-json.sh now?\n\nJSON will be written to:\n${json_out}\n\nProceed?" 15 70; then
    run_cmd "Verify Security" bash ./verify-security-json.sh --json-out "$json_out"
  fi
}

action_show_summary() {
  local json="${JSON_DEFAULT}"
  if [[ ! -s "$json" ]]; then
    "$WHIPTAIL_BIN" --msgbox "No JSON found at:\n${json}\n\nRun 'Verify Security' first." 12 70
    return
  fi

  # Build a quick summary using jq (with symbols)
  local summary
  summary="$(
    jq -r '
      def join(xs): (xs | join(" "));
      "OS: \(.os)  |  PM: \(.package_manager)",
      "",
      (if (.packages.missing|length)>0 then "❌ Missing packages: " + ((.packages.missing) | join(" ")) else "✅ Packages OK" end),
      (if (.binaries.missing|length)>0 then "⚠ Missing binaries: " + ((.binaries.missing) | join(" ")) else "✅ Binaries OK" end),
      (if (.services.running|length)>0 then "✅ Running services: " + ((.services.running) | join(" ")) else "⚠ Running services: none" end),
      (if (.services.stopped|length)>0 then "❌ Stopped services: " + ((.services.stopped) | join(" ")) else "✅ No stopped services" end),
      (if (.services.not_installed|length)>0 then "⚠ Not installed services: " + ((.services.not_installed) | join(" ")) else "✅ All services present" end),
      "",
      "Falco rules validation: \(.falco_rules_validation)",
      "",
      "Install command:",
      (.commands.install_packages // "—")
    ' "$json"
  )" || summary="Failed to parse JSON with jq."

  "$WHIPTAIL_BIN" --title "Security Summary" --msgbox "$summary" 25 100
}

action_apply_install_cmd() {
  local json="${JSON_DEFAULT}"
  if [[ ! -s "$json" ]]; then
    "$WHIPTAIL_BIN" --msgbox "No JSON found at:\n${json}\n\nRun 'Verify Security' first." 12 70
    return
  fi
  local cmd
  cmd="$(jq -r '.commands.install_packages // empty' "$json")" || cmd=""
  if [[ -z "$cmd" ]]; then
    "$WHIPTAIL_BIN" --msgbox "No install_packages command in JSON.\nEverything may already be installed." 12 70
    return
  fi
  if "$WHIPTAIL_BIN" --yesno "Run package install?\n\n${cmd}" 15 90; then
    run_cmd "Install Missing Packages" bash -lc "$cmd"
  fi
}

action_enable_start_services() {
  local json="${JSON_DEFAULT}"
  if [[ ! -s "$json" ]]; then
    "$WHIPTAIL_BIN" --msgbox "No JSON found at:\n${json}\n\nRun 'Verify Security' first." 12 70
    return
  fi

  local enables starts
  enables="$(jq -r '.commands.enable_services[]? ' "$json" 2>/dev/null || true)"
  starts="$(jq -r '.commands.start_services[]? ' "$json" 2>/dev/null || true)"

  if [[ -z "$enables$starts" ]]; then
    "$WHIPTAIL_BIN" --msgbox "No service actions needed." 10 60
    return
  fi

  if [[ -n "$enables" ]]; then
    if "$WHIPTAIL_BIN" --yesno "Enable services now?\n\n$(echo "$enables" | sed 's/^/ - /')" 20 90; then
      while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        run_cmd "Enable Service" bash -lc "$line"
      done <<< "$enables"
    fi
  fi

  if [[ -n "$starts" ]]; then
    if "$WHIPTAIL_BIN" --yesno "Start services now?\n\n$(echo "$starts" | sed 's/^/ - /')" 20 90; then
      while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        run_cmd "Start Service" bash -lc "$line"
      done <<< "$starts"
    fi
  fi
}

# choose_profile: the user picks the profile of the preview, of harden and
# of the audits from the three profiles of security/profiles; the current
# one is preselected. Only those three names are taken: anything else the
# menu returns is refused and nothing runs. Returns 1 when nothing was
# picked.
choose_profile() {
  local choice
  choice=$("$WHIPTAIL_BIN" --title "Profile" --default-item "$TUI_PROFILE" --menu "Profile for the preview, harden and the audits:" 14 78 3 \
    "desktop" "Falco and AIDE, outgoing traffic allowed (harden's default)" \
    "server"  "Falco and AIDE, outgoing traffic denied but DNS, HTTP(S), NTP" \
    "minimal" "No Falco and no AIDE, outgoing traffic allowed" 3>&1 1>&2 2>&3) || return 1
  case "$choice" in
    desktop|server|minimal)
      TUI_PROFILE="$choice"
      ;;
    *)
      "$WHIPTAIL_BIN" --title "Not a profile" --msgbox "Not a profile, nothing was run. The profiles are desktop, server and minimal." 10 70 || true
      return 1
      ;;
  esac
}

# show_plan: the CLI's plan for the current profile, as the CLI prints it
# and the GUI shows it before its consent, in a box that scrolls. It runs
# provision-security.sh plan, which needs no root. Returns the CLI's exit
# code: 1 when the preview failed.
show_plan() {
  run_box "Preview of harden, profile $TUI_PROFILE" "${CLI[@]}" plan --profile "$TUI_PROFILE"
}

action_preview() {
  choose_profile || return 0
  show_plan || true
}

# The install entry runs harden, the one way linux-setup installs its
# security stack (make harden and make install-stack run it too): first the
# preview of the current profile, then the question, then harden as root
# through sudo with that profile. A preview that failed asks nothing and
# runs nothing, as the CLI's harden does. harden asks nothing on the
# terminal; it installs its packages with DEBIAN_FRONTEND=noninteractive.
action_install_stack() {
  if ! show_plan; then
    "$WHIPTAIL_BIN" --title "Install Security Stack" --msgbox "Nothing was installed: harden runs only after a preview that worked." 10 70 || true
    return 0
  fi
  if "$WHIPTAIL_BIN" --title "Install Security Stack" --yesno "Apply the plan of the preview now?\n\nThis runs harden as root through sudo, with the profile $TUI_PROFILE (plan picks another one):\n  provision-security.sh harden --profile $TUI_PROFILE\n\nIt installs and configures UFW, Fail2ban, auditd, AppArmor, automatic security updates, the sysctl and SSH baselines, Falco and AIDE (not in the profile minimal), the linux-setup daemon and the daily security check. It backs up the configuration files it changes (see Rollback & Recovery in the wiki).\n\n$HARDEN_SSH_NOTE" 24 90; then
    run_live "Install Security Stack" sudo bash "$SCRIPT_DIR/provision-security.sh" harden --profile "$TUI_PROFILE"
  fi
}

# action_audit <full|quick>: the audit as the CLI's audit and audit --quick
# run it, provision-security.sh audit as root through sudo with the current
# profile, after a yes. It runs for minutes: the output goes to the
# terminal while it runs, then a box says how it ended, then a box gives
# the lines of the output that name the run's report and JSON.
action_audit() {
  local title what saved where args=(audit --profile "$TUI_PROFILE")
  if [[ "$1" == quick ]]; then
    args+=(--quick)
    title="Quick Audit"
    what="the quick audit (checks, Lynis and the process check; no chkrootkit)"
  else
    title="Full Audit"
    what="the full audit (checks, Lynis, chkrootkit and the process check)"
  fi
  "$WHIPTAIL_BIN" --title "$title" --yesno "Run $what now?\n\nIt runs as root through sudo, with the profile $TUI_PROFILE (plan picks another one):\n  provision-security.sh ${args[*]}\n\nIt changes no configuration; it writes its log, JSON and report, and takes some minutes." 16 90 || return 0
  saved="$(mktemp)"
  RUN_LIVE_SAVE="$saved" run_live "$title" sudo bash "$SCRIPT_DIR/provision-security.sh" "${args[@]}"
  where="$(grep -E '^== (Report|JSON): ' -- "$saved" || true)"
  rm -f -- "$saved"
  if [[ -n "$where" ]]; then
    # One line per path; whiptail reads the two characters \n as a new line.
    where="${where//== /}"
    "$WHIPTAIL_BIN" --title "$title: the report" --msgbox "${where//$'\n'/\\n}" 12 100 || true
  else
    "$WHIPTAIL_BIN" --title "$title: the report" --msgbox "The run named no report: it stopped before its end, see the box before." 10 80 || true
  fi
}

# run_installer <component> <script>: run a component installer of this
# directory through bash. bash reads the file, so it needs to be there, not
# executable: git keeps most installers as mode 100644, and a copy keeps
# the mode it was given. A missing installer ends the TUI.
run_installer() {
  if [[ -f "./$2" ]]; then
    run_cmd "Install $1" bash "./$2"
  else
    die "$2 missing"
  fi
}

action_install_single() {
  local choice
  choice=$("$WHIPTAIL_BIN" --title "Install Single Component" --menu "Select component to install:" 20 70 10 \
    "jq"           "JSON processor (helper)" \
    "ufw"          "Firewall (Uncomplicated Firewall)" \
    "fail2ban"     "Intrusion prevention (fail2ban-client)" \
    "chkrootkit"   "Rootkit scanner (AUR on Arch)" \
    "rkhunter"     "Rootkit Hunter" \
    "lynis"        "Security audit tool" \
    "falco"        "Runtime threat detection" \
    "auditd"       "Linux audit daemon" \
    "mailutils"    "The mail command (Debian/Ubuntu)" \
    "back"         "Back to main menu" 3>&1 1>&2 2>&3) || return 0

  case "$choice" in
    jq)         run_installer jq         install-jq.sh ;;
    ufw)        run_installer ufw        install-ufw.sh ;;
    fail2ban)   run_installer fail2ban   install-fail2ban.sh ;;
    chkrootkit) run_installer chkrootkit install-chkrootkit.sh ;;
    rkhunter)   run_installer rkhunter   install-rootkit-rkhunter.sh ;;
    lynis)      run_installer lynis      install-lynis.sh ;;
    falco)      run_installer falco      install-falco.sh ;;
    auditd)     run_installer auditd     install-auditd.sh ;;
    mailutils)
      if [[ -f ./install-mailutils.sh ]]; then
        run_installer mailutils install-mailutils.sh
      else
        run_cmd "Install mailutils" bash -lc 'echo "No helper script. Using package manager..."; if command -v apt-get>/dev/null; then sudo apt-get update && sudo apt-get install -y mailutils; elif command -v pacman>/dev/null; then echo "mailutils not available on Arch; skipping"; else echo "Unsupported OS"; fi'
      fi
      ;;
    back) : ;;
  esac
}

action_services_menu() {
  local choice
  choice=$("$WHIPTAIL_BIN" --title "Services" --menu "Service actions" 18 70 10 \
    "status"  "Show status of key services" \
    "start"   "Start a service" \
    "stop"    "Stop a service" \
    "enable"  "Enable a service at boot" \
    "disable" "Disable a service at boot" \
    "back"    "Back to main menu" 3>&1 1>&2 2>&3) || return 0

  local svc
  case "$choice" in
    status)
      run_cmd "Services Status" bash -lc 'systemctl --no-pager --plain status falco.service falco-bpf.service falco-modern-bpf.service auditd.service fail2ban.service 2>&1'
      ;;
    start|stop|enable|disable)
      svc=$("$WHIPTAIL_BIN" --inputbox "Enter systemd unit (e.g., fail2ban.service):" 10 70 "" 3>&1 1>&2 2>&3) || return 0
      [[ -z "$svc" ]] && return
      if ! safe_unit "$svc"; then
        "$WHIPTAIL_BIN" --title "Invalid unit name" --msgbox "Not a unit name, nothing was run:\n${svc}\n\nA unit name starts with a letter or digit and contains only ASCII letters, digits, the characters : - _ . @ and the backslash, at most 255 characters, with or without a type suffix such as .service or .timer." 14 80
        return
      fi
      # Passed as arguments, not through a second shell: the name reaches
      # systemctl exactly as typed.
      run_cmd "systemctl $choice $svc" sudo systemctl "$choice" "$svc"
      ;;
    back) : ;;
  esac
}

action_logs_menu() {
  local choice
  choice=$("$WHIPTAIL_BIN" --title "Logs & Reports" --menu "View logs" 18 70 10 \
    "security_report" "Show the last daily security report (if there is one)" \
    "falco"           "journalctl -u falco*" \
    "fail2ban"        "journalctl -u fail2ban" \
    "auditd"          "journalctl -u auditd" \
    "back"            "Back to main menu" 3>&1 1>&2 2>&3) || return 0

  case "$choice" in
    security_report)
      # The daily security check (security-check.service, started by its
      # timer at 07:00) appends to $LOG_DIR/security_check_<date>.log, LOG_DIR
      # being /var/log/linux-setup; the newest name is the newest report.
      # harden makes that directory readable for root and the group adm
      # only. LS_LOG_DIR stands in for it (test seam).
      local dir="${LS_LOG_DIR:-/var/log/linux-setup}" last
      if [[ -d "$dir" ]] && ! [[ -r "$dir" && -x "$dir" ]]; then
        "$WHIPTAIL_BIN" --title "Daily security report" --msgbox "This user cannot read ${dir}: harden makes it readable for root and the group adm only.\nList the daily reports with:\n  sudo ls -1 ${dir}" 12 90 || true
      else
        last="$(ls -1 "$dir"/security_check_*.log 2>/dev/null | tail -n1 || true)"
        if [[ -n "$last" ]]; then
          tail_file_box "Security Report: $(basename "$last")" "$last"
        else
          "$WHIPTAIL_BIN" --title "Daily security report" --msgbox "No daily security report in ${dir} yet.\nThe daily security check writes one every day at 07:00. To run it now:\n  sudo systemctl start security-check.service" 12 90 || true
        fi
      fi
      ;;
    falco)    run_cmd "Falco logs"    bash -lc 'journalctl -u "falco*" --no-pager -n 300' ;;
    fail2ban) run_cmd "Fail2ban logs" bash -lc 'journalctl -u fail2ban --no-pager -n 300' ;;
    auditd)   run_cmd "auditd logs"   bash -lc 'journalctl -u auditd --no-pager -n 300' ;;
    back) : ;;
  esac
}

action_validate_falco_rules() {
  local rule="/etc/falco/falco_rules.local.yaml"
  if [[ ! -f "$rule" ]]; then
    "$WHIPTAIL_BIN" --msgbox "Local Falco rules not found:\n$rule" 10 70
    return
  fi
  run_cmd "Falco Rules Validation" bash -lc "falco --validate \"$rule\""
}

# Sourcing this file (tests/bats/tui_unit_name.bats does) defines the
# functions above without starting the menu loop.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

# Main loop
while true; do
  CHOICE=$("$WHIPTAIL_BIN" --title "linux-setup TUI" --menu "Select an action:" 22 80 15 \
    "verify"     "Run pre-install security verification (JSON)" \
    "audit"      "Full audit as root (checks, Lynis, chkrootkit, processes)" \
    "audit-quick" "Quick audit as root (the full audit without chkrootkit)" \
    "summary"    "Show last JSON summary (pretty)" \
    "apply"      "Apply fixes (install missing packages, enable/start services)" \
    "plan"       "Preview what harden would change, for a profile (no root)" \
    "install"    "Install full security stack (harden, after its preview)" \
    "single"     "Install a single component" \
    "services"   "Service actions (status/start/stop/enable/disable)" \
    "logs"       "View security/falco/fail2ban logs" \
    "falco-val"  "Validate local Falco rules" \
    "processes"  "Check running processes for suspicious indicators" \
    "compliance" "Run CIS compliance scan (OpenSCAP, if installed)" \
    "rollback"   "List config backups (restore via CLI)" \
    "exit"       "Quit" 3>&1 1>&2 2>&3) || exit 0

  case "$CHOICE" in
    verify)   action_verify_security ;;
    audit)    action_audit full ;;
    audit-quick) action_audit quick ;;
    summary)  action_show_summary ;;
    apply)    action_apply_install_cmd; action_enable_start_services ;;
    plan)     action_preview ;;
    install)  action_install_stack ;;
    single)   action_install_single ;;
    services) action_services_menu ;;
    logs)     action_logs_menu ;;
    falco-val)action_validate_falco_rules ;;
    processes)run_cmd "Process Check" bash "$SCRIPT_DIR/verify-processes.sh" ;;
    compliance)run_cmd "Compliance Scan" bash "$SCRIPT_DIR/compliance-scan.sh" ;;
    rollback) run_cmd "Config Backups" bash "$SCRIPT_DIR/rollback.sh" --list ;;
    exit)     exit 0 ;;
  esac
done
