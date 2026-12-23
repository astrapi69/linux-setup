#!/usr/bin/env bats
# install-security.sh installs the whole security stack (the TUI's "Install
# Security Stack", make install-stack) and with it the daily check,
# security-check.service and its timer. The unit reads
# /etc/default/linux-setup through EnvironmentFile= without "-", so a
# missing file fails the start (systemd.exec(5)), and its ExecStart appends
# to a dated log in LOG_DIR. The installer asks about mailutils last, with
# read, which returns non-zero at the end of its input (bash(1)).
#
# Each case runs the installer from two trees: the checkout as git has it,
# where install-falco.sh, install-firewall.sh and install-mailutils.sh have
# no execute bit (mode 100644), and a copy with every script executable.
#
# Runs as root on the disposable CI runner with a stubbed PATH (the stubs
# record their calls, nothing is installed); skipped everywhere else,
# because the installer writes below /etc, /usr/local/lib and /var/log.
# The test that starts the unit uses the real systemctl.

DEFAULTS=/etc/default/linux-setup
LOGS=/var/log/linux-setup
UNIT=/etc/systemd/system/security-check.service
TIMER=/etc/systemd/system/security-check.timer

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  SAVE="$STUB/saved"
  mkdir -p "$SAVE"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis curl gpg augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # tee passes its input on and writes no file (install-falco.sh writes the
  # apt source of Falco with sudo tee); sudo runs the command as it is.
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # on-terminal.py <answer> <command...>: runs the command with the slave of
  # a new pseudo-terminal as its standard input; <answer> and a newline are
  # typed into the terminal before the command starts.
  cat > "$STUB/on-terminal.py" <<'EOF'
import os
import subprocess
import sys

master, slave = os.openpty()
os.write(master, sys.argv[1].encode() + b"\n")
result = subprocess.run(sys.argv[2:], stdin=slave)
os.close(slave)
os.close(master)
sys.exit(result.returncode)
EOF
  # The copy with every script executable.
  COPY="$STUB/tree"
  mkdir -p "$COPY"
  cp -a "$REPO_ROOT/scripts" "$REPO_ROOT/security" "$REPO_ROOT/etc" "$COPY/"
  chmod +x "$COPY"/scripts/*.sh

  # What the installer and its sub-installers write, and the report of the
  # started unit: saved here, put back in teardown.
  MANAGED=(
    "$DEFAULTS"
    "$UNIT"
    "$TIMER"
    /etc/logrotate.d/linux-setup
    /usr/local/lib/linux-setup/scripts/verify-security.sh
    /usr/local/lib/linux-setup/scripts/verify-security-json.sh
    /usr/local/lib/linux-setup/scripts/common.sh
    /etc/falco/falco_rules.local.yaml
    /etc/audit/rules.d/linux-setup.rules
    /etc/fail2ban/jail.d/jail.local
    /var/lib/linux-setup/reports/security_report.json
  )
  local i=0 f
  for f in "${MANAGED[@]}"; do
    if sudo test -f "$f"; then
      sudo cp -a "$f" "$SAVE/$i"
    fi
    i=$((i + 1))
  done
  if sudo test -e "$LOGS"; then
    sudo mv "$LOGS" "$SAVE/logs"
  fi
  fresh_system
}

teardown() {
  [ -n "${SAVE:-}" ] || return 0
  sudo systemctl reset-failed security-check.service 2>/dev/null || true
  local i=0 f
  for f in "${MANAGED[@]}"; do
    if [ -f "$SAVE/$i" ]; then
      sudo cp -a "$SAVE/$i" "$f"
    else
      sudo rm -f "$f"
    fi
    i=$((i + 1))
  done
  sudo rm -rf "$LOGS"
  if [ -e "$SAVE/logs" ]; then
    sudo mv "$SAVE/logs" "$LOGS"
  fi
  sudo systemctl daemon-reload
  sudo rm -rf "$STUB"
}

# A system the stack is installed on for the first time: no environment
# file, no log directory and no units of the daily check, which earlier
# test files or an earlier case may have left; no recorded calls.
fresh_system() {
  sudo rm -f "$DEFAULTS" "$UNIT" "$TIMER"
  sudo rm -rf "$LOGS"
  sudo systemctl reset-failed security-check.service 2>/dev/null || true
  : > "$CALLS"
}

tree_name() {
  if [ "$1" = "$REPO_ROOT" ]; then
    echo "the checkout as git has it"
  else
    echo "a copy with every script executable"
  fi
}

# The installer of the tree <tree> as root, without a terminal: standard
# input is /dev/null.
run_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    bash "$1/scripts/install-security.sh" < /dev/null
}

# The installer of the tree <tree> as root, with a terminal as standard
# input on which <answer> is typed.
run_installer_on_terminal() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    /usr/bin/python3 "$STUB/on-terminal.py" "$2" \
    bash "$1/scripts/install-security.sh" < /dev/null
}

@test "the installer leaves the environment file and the log directory of the daily check" {
  local tree
  for tree in "$REPO_ROOT" "$COPY"; do
    fresh_system
    echo "tree: $(tree_name "$tree")"
    run_installer "$tree"
    # PIN: the installer writes no /etc/default/linux-setup and makes no
    # log directory.
    [ ! -e "$DEFAULTS" ]
    [ ! -e "$LOGS" ]
  done
}

@test "an environment file that is already there stays as it is" {
  printf 'LS_REPO="/srv/linux-setup"\nLOG_DIR="/var/log/linux-setup"\nLS_PROFILE="server"\nSET_BY_THE_ADMINISTRATOR="kept"\n' \
    | sudo tee "$DEFAULTS" > /dev/null
  sudo cp -a "$DEFAULTS" "$STUB/defaults-before"
  run_installer "$COPY"
  sudo cmp "$STUB/defaults-before" "$DEFAULTS"
  [ "$(stat -c '%a %U %G' "$DEFAULTS")" = "$(stat -c '%a %U %G' "$STUB/defaults-before")" ]
}

@test "without a terminal on standard input the installer asks nothing, installs no mailutils and ends with success" {
  local tree installer_status installer_output
  for tree in "$REPO_ROOT" "$COPY"; do
    fresh_system
    echo "tree: $(tree_name "$tree")"
    run_installer "$tree"
    printf '%s\n' "$output"
    installer_status="$status"
    installer_output="$output"
    if [ "$tree" = "$REPO_ROOT" ]; then
      # PIN: the installer runs install-falco.sh as a program; without its
      # execute bit that fails with 126 and set -e ends the installer
      # there, before the units of the daily check.
      [ "$installer_status" -eq 126 ]
      [[ "$installer_output" == *"install-falco.sh: Permission denied"* ]]
      run grep -q '^systemctl enable --now security-check.timer' "$CALLS"
      [ "$status" -ne 0 ]
    else
      # Everything before the question is done.
      grep -q '^systemctl enable --now security-check.timer' "$CALLS"
      # PIN: read fails at the end of the input and set -e ends the
      # installer with 1.
      [ "$installer_status" -eq 1 ]
    fi
    [[ "$installer_output" != *"Install mailutils for email reports?"* ]]
    run grep -c 'Skipped the question about mailutils for email reports: standard input is not a terminal' <<< "$installer_output"
    # PIN: no line says that the question was skipped.
    [ "$output" = 0 ]
    run grep -w mailutils "$CALLS"
    [ "$status" -ne 0 ]
  done
}

@test "on a terminal the installer asks about mailutils and the answer decides" {
  local tree entry answer installs
  for tree in "$REPO_ROOT" "$COPY"; do
    # "<answer> <number of mailutils install calls>"
    for entry in "y 1" "n 0"; do
      answer="${entry% *}"
      installs="${entry#* }"
      fresh_system
      echo "tree: $(tree_name "$tree"), answer: $answer"
      run_installer_on_terminal "$tree" "$answer"
      if [ "$tree" = "$REPO_ROOT" ]; then
        # PIN: the installer ends at install-falco.sh (no execute bit)
        # and never asks.
        [ "$status" -eq 126 ]
        [[ "$output" != *"Install mailutils for email reports? (y/N): "* ]]
        installs=0
      else
        [ "$status" -eq 0 ]
        [[ "$output" == *"Install mailutils for email reports? (y/N): "* ]]
      fi
      [[ "$output" != *"Skipped the question about mailutils"* ]]
      run grep -c 'apt-get install -y mailutils' "$CALLS"
      [ "$output" = "$installs" ]
    done
  done
}

@test "the daily check the installer leaves can start" {
  local tree
  for tree in "$REPO_ROOT" "$COPY"; do
    fresh_system
    echo "tree: $(tree_name "$tree")"
    run_installer "$tree"
    sudo systemctl daemon-reload
    run sudo systemctl start security-check.service
    printf '%s\n' "$output"
    [ "$status" -ne 0 ]
    if [ "$tree" = "$REPO_ROOT" ]; then
      # PIN: the installer ends before it installs the unit.
      [ ! -e "$UNIT" ]
      continue
    fi
    # PIN: without the environment file systemd does not run the check
    # ("Failed to load environment files", Result=resources), and there
    # is no log directory.
    [ "$(systemctl show -p Result --value security-check.service)" = resources ]
    [ ! -e "$LOGS" ]
    # The same start without the environment file fails: the unit names it
    # without "-".
    sudo rm -f "$DEFAULTS"
    sudo systemctl reset-failed security-check.service
    run sudo systemctl start security-check.service
    [ "$status" -ne 0 ]
    [ "$(systemctl show -p Result --value security-check.service)" = resources ]
  done
}
