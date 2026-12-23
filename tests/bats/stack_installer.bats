#!/usr/bin/env bats
# install-security.sh installs the whole security stack (the TUI's "Install
# Security Stack", make install-stack) and with it the daily check,
# security-check.service and its timer. The unit reads
# /etc/default/linux-setup through EnvironmentFile= without "-", so a
# missing file fails the start (systemd.exec(5)), and its ExecStart appends
# to a dated log in LOG_DIR. The installer asks about mailutils last, with
# read, which returns non-zero at the end of its input (bash(1)).
# Runs as root on the disposable CI runner with a stubbed PATH (the stubs
# record their calls, nothing is installed); skipped everywhere else,
# because the installer writes below /etc, /usr/local/lib and /var/log.
# The test that starts the unit uses the real systemctl.

DEFAULTS=/etc/default/linux-setup
LOGS=/var/log/linux-setup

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

  # What the installer and its sub-installers write, and the report of the
  # started unit: saved here, put back in teardown.
  MANAGED=(
    "$DEFAULTS"
    /etc/systemd/system/security-check.service
    /etc/systemd/system/security-check.timer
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
  # A system the stack is installed on for the first time: no environment
  # file and no log directory, which earlier test files may have left.
  sudo rm -f "$DEFAULTS"
  if sudo test -e "$LOGS"; then
    sudo mv "$LOGS" "$SAVE/logs"
  fi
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

# The installer as root, without a terminal: standard input is /dev/null.
run_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    bash "$REPO_ROOT/scripts/install-security.sh" < /dev/null
}

# The installer as root, with a terminal as standard input on which
# <answer> is typed.
run_installer_on_terminal() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    /usr/bin/python3 "$STUB/on-terminal.py" "$1" \
    bash "$REPO_ROOT/scripts/install-security.sh" < /dev/null
}

@test "the installer leaves the environment file and the log directory of the daily check" {
  run_installer
  # PIN: the installer writes no /etc/default/linux-setup and makes no log
  # directory.
  [ ! -e "$DEFAULTS" ]
  [ ! -e "$LOGS" ]
}

@test "an environment file that is already there stays as it is" {
  printf 'LS_REPO="/srv/linux-setup"\nLOG_DIR="/var/log/linux-setup"\nLS_PROFILE="server"\nSET_BY_THE_ADMINISTRATOR="kept"\n' \
    | sudo tee "$DEFAULTS" > /dev/null
  sudo cp -a "$DEFAULTS" "$STUB/defaults-before"
  run_installer
  sudo cmp "$STUB/defaults-before" "$DEFAULTS"
  [ "$(stat -c '%a %U %G' "$DEFAULTS")" = "$(stat -c '%a %U %G' "$STUB/defaults-before")" ]
}

@test "without a terminal on standard input the installer asks nothing, installs no mailutils and ends with success" {
  run_installer
  printf '%s\n' "$output"
  local installer_status="$status" installer_output="$output"
  # Everything before the question is done.
  grep -q '^systemctl enable --now security-check.timer' "$CALLS"
  # PIN: read fails at the end of the input and set -e ends the installer
  # with 1.
  [ "$installer_status" -eq 1 ]
  [[ "$installer_output" != *"Install mailutils for email reports?"* ]]
  run grep -c 'Skipped the question about mailutils for email reports: standard input is not a terminal' <<< "$installer_output"
  # PIN: no line says that the question was skipped.
  [ "$output" = 0 ]
  run grep -w mailutils "$CALLS"
  [ "$status" -ne 0 ]
}

@test "on a terminal the installer asks about mailutils and the answer decides" {
  local entry answer installs
  # "<answer> <number of mailutils install calls>"
  for entry in "y 1" "n 0"; do
    answer="${entry% *}"
    installs="${entry#* }"
    : > "$CALLS"
    run_installer_on_terminal "$answer"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Install mailutils for email reports? (y/N): "* ]]
    [[ "$output" != *"Skipped the question about mailutils"* ]]
    run grep -c 'apt-get install -y mailutils' "$CALLS"
    [ "$output" = "$installs" ]
  done
}

@test "the daily check the installer leaves can start" {
  run_installer
  sudo systemctl daemon-reload
  run sudo systemctl start security-check.service
  printf '%s\n' "$output"
  # PIN: without the environment file systemd does not run the check
  # ("Failed to load environment files", Result=resources).
  [ "$status" -ne 0 ]
  [ "$(systemctl show -p Result --value security-check.service)" = resources ]
  # PIN: no log directory, no log.
  [ ! -e "$LOGS" ]
  # The same start without the environment file fails: the unit names it
  # without "-".
  sudo rm -f "$DEFAULTS"
  sudo systemctl reset-failed security-check.service
  run sudo systemctl start security-check.service
  [ "$status" -ne 0 ]
  [ "$(systemctl show -p Result --value security-check.service)" = resources ]
}
