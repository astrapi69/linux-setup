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

  # Build a quick summary using jq (with symbols). join is jq's own: a
  # def join(xs) here called itself, and with any list that was not empty
  # jq ran out of memory and the box said "Failed to parse JSON with jq.".
  local summary
  summary="$(
    jq -r '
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

# backend_py <code> <arg>...: run python code that imports the backend of
# this tree, the modules the CLI and the GUI import: the tree root goes
# first on sys.path, and the arguments after the code are sys.argv[1:]. The
# code is a constant of this file; what a user picked or a file held
# reaches it only as an argument, never as code.
backend_py() {
  local code="$1"; shift
  python3 -I -c "import sys; sys.path.insert(0, sys.argv.pop(1)); $code" "$REPO_ROOT" "$@"
}

# file_box <title> <file>: a file in a box that scrolls.
file_box() {
  "$WHIPTAIL_BIN" --title "$1" --textbox "$2" 25 100 || true
}

# action_fix: the targeted fix of the CLI (linux-setup fix <id>) for a
# finding of the last run. The menu offers the findings of the last run,
# as the CLI's latest reports it, that have an automatic fix: their ids are
# the keys of backend/core/fixes.py, the list the GUI's Apply Fix uses. For
# the picked one a box shows what the fix changes, the consent text the CLI
# shows (format_fix_plan); after a yes the CLI applies it as root through
# sudo, with --yes since the question was asked here. The CLI runs the fix
# as on the command line (run_provision, provision-security.sh fix), so
# every check the fix makes there is made here, and it reports a fix that
# was not applied with exit code 1.
action_fix() {
  local work rc=0 ids listing id sev title choice offered=false i menu=()
  work="$(mktemp -d)"
  # As root: the JSON of a run started in a terminal (make audit, this TUI)
  # is only in /var/log/linux-setup, which harden makes readable for root
  # and the group adm only.
  sudo "${CLI[@]}" latest > "$work/latest.json" 2> "$work/error" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    file_box "Last run (FAILED, exit code $rc)" "$work/error"
    rm -rf -- "$work"
    return 0
  fi
  if ! ids="$(backend_py 'import json; from backend.core.fixes import FIXES; print(json.dumps(sorted(FIXES)))' 2> "$work/error")"; then
    file_box "Fixes (FAILED)" "$work/error"
    rm -rf -- "$work"
    return 0
  fi
  if ! listing="$(jq -r --argjson ids "$ids" '
      if (.state | type) != "object" then "no-run" else
        [.state.findings[]? | objects
          | select((.id | type) == "string" and (.id as $i | any($ids[]; . == $i)))]
        | unique_by(.id) | .[]
        | [.id,
           (.severity // "" | tostring | if . == "" then "?" else . end),
           (.title // "" | tostring)]
        | @tsv
      end' "$work/latest.json" 2> "$work/error")"; then
    file_box "Last run (not readable)" "$work/error"
    rm -rf -- "$work"
    return 0
  fi
  if [[ "$listing" == "no-run" ]]; then
    "$WHIPTAIL_BIN" --title "Targeted fix" --msgbox "No run recorded yet: run an audit first (audit or audit-quick)." 10 70 || true
    rm -rf -- "$work"
    return 0
  fi
  if [[ -z "$listing" ]]; then
    "$WHIPTAIL_BIN" --title "Targeted fix" --msgbox "The last run has no finding with an automatic fix.\n\nOnly these findings have one: $(jq -r 'join(", ")' <<< "$ids").\nRun an audit to see the current state." 12 90 || true
    rm -rf -- "$work"
    return 0
  fi
  # Each item starts with the severity in brackets, so that no title read
  # from the run can look like an option of whiptail or dialog.
  while IFS=$'\t' read -r id sev title; do
    menu+=("$id" "[$sev] $title")
  done <<< "$listing"
  choice=$("$WHIPTAIL_BIN" --title "Targeted fix" --menu "Findings of the last run that have an automatic fix:" 18 100 8 "${menu[@]}" 3>&1 1>&2 2>&3) || { rm -rf -- "$work"; return 0; }
  for ((i = 0; i < ${#menu[@]}; i += 2)); do
    if [[ "${menu[i]}" == "$choice" ]]; then offered=true; fi
  done
  if [[ "$offered" != true ]]; then
    "$WHIPTAIL_BIN" --title "Not a finding of the list" --msgbox "Not a finding of the list, nothing was run." 10 70 || true
    rm -rf -- "$work"
    return 0
  fi
  if ! backend_py 'from backend.core.texts import format_fix_plan; print(format_fix_plan(sys.argv[1]))' "$choice" > "$work/consent" 2>&1; then
    file_box "Fix $choice (FAILED)" "$work/consent"
    rm -rf -- "$work"
    return 0
  fi
  file_box "Fix $choice: what it changes" "$work/consent"
  if "$WHIPTAIL_BIN" --title "Targeted fix" --yesno "Apply the fix $choice now?\n\nThe CLI applies it as root through sudo:\n  linux-setup fix $choice --yes\n\nThe box before says what it changes." 14 90; then
    run_live "Fix $choice" sudo "${CLI[@]}" fix "$choice" --yes
  fi
  rm -rf -- "$work"
}

# AIDE_AS_ROOT: what action_aide_check runs as root (bash -c, $1 being
# check-aide.sh). Root writes the report where only root can write: into a
# directory it makes for it (mktemp, mode 0700, below /tmp, whose sticky
# bit keeps other users from renaming it), and removes it afterwards. The
# report goes on through standard output and what the script says through
# standard error, to files the user's shell opens; the exit code is the
# script's, 70 when the directory could not be made. The single quotes are
# meant: the bash that sudo starts expands it.
# shellcheck disable=SC2016
AIDE_AS_ROOT='d="$(mktemp -d /tmp/linux-setup-aide.XXXXXX)" || exit 70; rc=0; bash "$1" --json-out "$d/report.json" >&2 || rc=$?; cat -- "$d/report.json" 2>/dev/null; rm -rf -- "$d"; exit "$rc"'

# action_aide_check: check-aide.sh as the GUI's AIDE Check runs it (the
# daemon runs it as root, with --json-out), here as root through sudo after
# a yes. A box says how it ended, what the script said (that AIDE is not
# installed, for one) and the findings of its report (without a baseline
# the finding aide.check_failed holds AIDE's message).
action_aide_check() {
  "$WHIPTAIL_BIN" --title "AIDE Check" --yesno "Run the AIDE check now?\n\nIt runs as root through sudo:\n  check-aide.sh --json-out <a file in a directory of root's>\n\nIt compares the files AIDE watches with the AIDE baseline and changes nothing. It can take some minutes." 14 90 || return 0
  local work rc=0 title ended
  work="$(mktemp -d)"
  printf '\n== AIDE Check: running, this can take some minutes\n\n'
  sudo bash -c "$AIDE_AS_ROOT" _ "$SCRIPT_DIR/check-aide.sh" > "$work/report.json" 2> "$work/output" || rc=$?
  case "$rc" in
    0) title="AIDE Check: no differences"; ended="No differences to the AIDE baseline (exit code 0)." ;;
    1) title="AIDE Check: findings"; ended="AIDE found differences, or its check gave no result the script recognizes (exit code 1); the findings below say which." ;;
    3) title="AIDE Check: AIDE is not installed"; ended="AIDE is not installed (exit code 3)." ;;
    *) title="AIDE Check (FAILED, exit code $rc)"; ended="FAILED: exit code $rc." ;;
  esac
  {
    printf '%s\n' "$ended"
    if [[ -s "$work/output" ]]; then
      printf '\nWhat check-aide.sh said:\n'
      cat -- "$work/output"
    fi
    if [[ -s "$work/report.json" ]]; then
      printf '\nFindings:\n'
      jq -r '(.findings // []) as $f
        | if ($f | length) == 0 then "  none" else
            $f[] | "  [\(.severity // "?" | tostring | ascii_upcase)] \(.title // "?") (\(.id // "?"))"
              + (if .detail then "\n    \(.detail)" else "" end)
          end' "$work/report.json" 2>&1 || printf '  (the report could not be read)\n'
    fi
  } > "$work/view"
  file_box "$title" "$work/view"
  rm -rf -- "$work"
}

# action_list_backups: rollback.sh --list as root through sudo; the backup
# directory is root's alone (mode 0700, backup_config in common.sh).
action_list_backups() {
  run_box "Config Backups" sudo bash "$SCRIPT_DIR/rollback.sh" --list || true
}

# action_restore: a config backup back onto the file it was taken from,
# through rollback.sh --restore as root through sudo; rollback.sh decides
# what may be restored and refuses the rest with exit code 2 and its
# reason. A backup is named after its file (<file name>_<time>,
# backup_config in common.sh), so the menu offers each backup of the list
# whose name starts with the file name of one of the files linux-setup
# backs up (BACKED_UP_FILES in common.sh) and names that file.
action_restore() {
  local work rc=0 files=() names=() targets=() menu=() name f choice target="" i
  work="$(mktemp -d)"
  sudo bash "$SCRIPT_DIR/rollback.sh" --list > "$work/list" 2>&1 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    file_box "Config Backups (FAILED, exit code $rc)" "$work/list"
    rm -rf -- "$work"
    return 0
  fi
  mapfile -t files < <(bash -c 'source "$1" && printf "%s\n" "${BACKED_UP_FILES[@]}"' _ "$SCRIPT_DIR/common.sh")
  while IFS= read -r name; do
    for f in "${files[@]}"; do
      if [[ -n "${f##*/}" && "$name" == "${f##*/}_"* ]]; then
        names+=("$name")
        targets+=("$f")
        menu+=("$name" "back to $f")
        break
      fi
    done
  done < "$work/list"
  if ((${#names[@]} == 0)); then
    {
      printf 'No backup of the list goes back onto a file linux-setup backs up.\n\nWhat rollback.sh --list printed:\n\n'
      cat -- "$work/list"
    } > "$work/view"
    file_box "Restore a config backup" "$work/view"
    rm -rf -- "$work"
    return 0
  fi
  choice=$("$WHIPTAIL_BIN" --title "Restore a config backup" --menu "Backups in /var/backups/linux-setup and the file each goes back to:" 20 100 10 "${menu[@]}" 3>&1 1>&2 2>&3) || { rm -rf -- "$work"; return 0; }
  for i in "${!names[@]}"; do
    if [[ "${names[i]}" == "$choice" ]]; then
      target="${targets[i]}"
      break
    fi
  done
  if [[ -z "$target" ]]; then
    "$WHIPTAIL_BIN" --title "Not a backup of the list" --msgbox "Not a backup of the list, nothing was run." 10 70 || true
    rm -rf -- "$work"
    return 0
  fi
  if "$WHIPTAIL_BIN" --title "Restore a config backup" --yesno "Restore the backup\n  $choice\nonto\n  $target\n?\n\nrollback.sh --restore runs as root through sudo. It restores a backup only onto the file it was taken from and refuses anything else, and applies the restored file where the file needs it (an sshd_config is checked with sshd -t before sshd reloads)." 18 90; then
    rc=0
    sudo bash "$SCRIPT_DIR/rollback.sh" --restore "$choice" "$target" > "$work/output" 2>&1 || rc=$?
    [[ -s "$work/output" ]] || printf '(no output)\n' > "$work/output"
    case "$rc" in
      0) file_box "Restore: done" "$work/output" ;;
      2) file_box "Restore refused (exit code 2)" "$work/output" ;;
      *) file_box "Restore (FAILED, exit code $rc)" "$work/output" ;;
    esac
  fi
  rm -rf -- "$work"
}

# action_last_run: the last run as the CLI's latest reports it, in the
# words the CLI prints after a run (format_applied of backend/core/texts.py).
# As root: the JSON of a run started in a terminal (make audit, this TUI) is
# only in /var/log/linux-setup, which harden makes readable for root and
# the group adm only.
action_last_run() {
  local work rc=0
  work="$(mktemp -d)"
  sudo "${CLI[@]}" latest > "$work/latest.json" 2> "$work/error" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    file_box "Last run (FAILED, exit code $rc)" "$work/error"
    rm -rf -- "$work"
    return 0
  fi
  if ! backend_py '
import json
from backend.core.texts import format_applied
with open(sys.argv[1], encoding="utf-8") as f:
    doc = json.load(f)
state = doc.get("state") if isinstance(doc, dict) else None
if not isinstance(state, dict):
    print(doc.get("error") or doc.get("info") or "No run recorded yet.")
else:
    print("The last run, as the CLI'"'"'s latest reports it (" + str(state.get("ts", "?")) + "):")
    print()
    print(format_applied(state))
' "$work/latest.json" > "$work/view" 2>&1; then
    file_box "Last run (not readable)" "$work/view"
    rm -rf -- "$work"
    return 0
  fi
  file_box "Last run" "$work/view"
  rm -rf -- "$work"
}

# action_settings: the user settings as the CLI's config list prints them
# (key = value as JSON). A picked one gets a new value through the CLI's
# config set, which checks it against the settings schema and refuses, with
# exit code 2 and the reason, what does not fit. The key is one of the
# list; the typed value reaches the CLI as one argument. The settings are
# the user's own (~/.config/linux-setup), so nothing here runs as root.
action_settings() {
  local work rc=0 line key value keys=() values=() menu=() choice current="" i new
  work="$(mktemp -d)"
  "${CLI[@]}" config list > "$work/list" 2> "$work/error" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    file_box "Settings (FAILED, exit code $rc)" "$work/error"
    rm -rf -- "$work"
    return 0
  fi
  while IFS= read -r line; do
    [[ "$line" == *" = "* ]] || continue
    key="${line%% = *}"
    value="${line#* = }"
    keys+=("$key")
    values+=("$value")
    # The item starts with "=", so that no value can look like an option
    # of whiptail or dialog.
    menu+=("$key" "= $value")
  done < "$work/list"
  if ((${#keys[@]} == 0)); then
    file_box "Settings: none listed" "$work/list"
    rm -rf -- "$work"
    return 0
  fi
  choice=$("$WHIPTAIL_BIN" --title "Settings" --menu "Your settings (linux-setup config list). Pick one to change it:" 18 90 8 "${menu[@]}" 3>&1 1>&2 2>&3) || { rm -rf -- "$work"; return 0; }
  for i in "${!keys[@]}"; do
    if [[ "${keys[i]}" == "$choice" ]]; then
      current="${values[i]}"
      break
    fi
  done
  if [[ -z "$current" ]]; then
    "$WHIPTAIL_BIN" --title "Not a setting of the list" --msgbox "Not a setting of the list, nothing was changed." 10 70 || true
    rm -rf -- "$work"
    return 0
  fi
  new=$("$WHIPTAIL_BIN" --title "Settings" --inputbox "New value of $choice, as JSON (true, false, a number, \"a string\"; a word without quotes is a string):" 12 90 "$current" 3>&1 1>&2 2>&3) || { rm -rf -- "$work"; return 0; }
  rc=0
  # "--": a value that starts with "-" (-h, -5) is the value, not an option
  # of the CLI.
  "${CLI[@]}" config set -- "$choice" "$new" > "$work/output" 2>&1 || rc=$?
  [[ -s "$work/output" ]] || printf '(no output)\n' > "$work/output"
  case "$rc" in
    0) file_box "Setting changed" "$work/output" ;;
    2) file_box "Setting refused (exit code 2)" "$work/output" ;;
    *) file_box "Settings (FAILED, exit code $rc)" "$work/output" ;;
  esac
  rm -rf -- "$work"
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
    "summary"    "Summary of the last run (linux-setup latest, as root)" \
    "verify-summary" "Summary of the last verification JSON (pretty)" \
    "apply"      "Apply fixes (install missing packages, enable/start services)" \
    "plan"       "Preview what harden would change, for a profile (no root)" \
    "install"    "Install full security stack (harden, after its preview)" \
    "single"     "Install a single component" \
    "services"   "Service actions (status/start/stop/enable/disable)" \
    "logs"       "View security/falco/fail2ban logs" \
    "falco-val"  "Validate local Falco rules" \
    "processes"  "Check running processes for suspicious indicators" \
    "compliance" "Run CIS compliance scan (OpenSCAP, if installed)" \
    "fix"        "Apply the fix of a finding of the last run (as root)" \
    "aide"       "AIDE check as root: files against the AIDE baseline" \
    "rollback"   "List config backups (as root)" \
    "restore"    "Restore a config backup onto its file (as root)" \
    "settings"   "Your settings: list them, change one (linux-setup config)" \
    "exit"       "Quit" 3>&1 1>&2 2>&3) || exit 0

  case "$CHOICE" in
    verify)   action_verify_security ;;
    audit)    action_audit full ;;
    audit-quick) action_audit quick ;;
    summary)  action_last_run ;;
    verify-summary) action_show_summary ;;
    settings) action_settings ;;
    apply)    action_apply_install_cmd; action_enable_start_services ;;
    plan)     action_preview ;;
    install)  action_install_stack ;;
    single)   action_install_single ;;
    services) action_services_menu ;;
    logs)     action_logs_menu ;;
    falco-val)action_validate_falco_rules ;;
    processes)run_cmd "Process Check" bash "$SCRIPT_DIR/verify-processes.sh" ;;
    compliance)run_cmd "Compliance Scan" bash "$SCRIPT_DIR/compliance-scan.sh" ;;
    fix)      action_fix ;;
    aide)     action_aide_check ;;
    rollback) action_list_backups ;;
    restore)  action_restore ;;
    exit)     exit 0 ;;
  esac
done
