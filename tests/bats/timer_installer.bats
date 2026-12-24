#!/usr/bin/env bats
# install-security-timer.sh (make install-timer) installs the daily check,
# security-check.service and its timer, on its own. The unit reads
# /etc/default/linux-setup through EnvironmentFile= without "-", so a
# missing file fails the start (systemd.exec(5)), and its ExecStart appends
# to a dated log in LOG_DIR. The installer writes that file with
# write_defaults_file (common.sh), as harden does. It applies no profile
# and keeps the one a harden run recorded there; a security.env that is
# there stays as it is.
#
# Runs as root on the disposable CI runner, with systemctl replaced by a
# stand-in that logs its calls while the installer runs; skipped everywhere
# else, because the installer writes below /etc, /usr/local/lib and
# /var/log. The test that starts the unit uses the real systemctl.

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
  printf '#!/usr/bin/env bash\necho "systemctl $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/systemctl"
  chmod +x "$STUB/systemctl"

  # What the installer writes, and the report of the started unit: saved
  # here, put back in teardown.
  MANAGED=(
    "$DEFAULTS"
    "$UNIT"
    "$TIMER"
    /etc/logrotate.d/linux-setup
    /etc/linux-setup/security.env
    /usr/local/lib/linux-setup/scripts/verify-security.sh
    /usr/local/lib/linux-setup/scripts/verify-security-json.sh
    /usr/local/lib/linux-setup/scripts/common.sh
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
  # A system the daily check is installed on for the first time: no
  # environment file, no log directory and no units of the daily check,
  # which earlier test files may have left.
  sudo rm -f "$DEFAULTS" "$UNIT" "$TIMER"
  sudo systemctl reset-failed security-check.service 2>/dev/null || true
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

run_installer() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/install-security-timer.sh"
  printf '%s\n' "$output"
}

@test "the installer leaves the environment file and the log directory of the daily check" {
  run_installer
  [ "$status" -eq 0 ]
  # Written as harden writes it: root-owned, mode 0644, KEY="value" lines.
  [ -f "$DEFAULTS" ]
  [ "$(stat -c '%a %U %G' "$DEFAULTS")" = "644 root root" ]
  # LOG_DIR is what the unit's ExecStart reads, LS_REPO names the tree.
  grep -qx 'LOG_DIR="/var/log/linux-setup"' "$DEFAULTS"
  grep -qx "LS_REPO=\"$REPO_ROOT\"" "$DEFAULTS"
  # No profile: the installer applies none, and without LS_PROFILE
  # verify-security-json.sh expects the full stack.
  run grep '^LS_PROFILE=' "$DEFAULTS"
  [ "$status" -ne 0 ]
  # The log directory as harden makes it.
  [ "$(stat -c '%a %U %G' "$LOGS")" = "750 root adm" ]
  grep -qx 'systemctl enable --now security-check.timer' "$CALLS"
}

# harden --profile minimal writes LS_PROFILE="minimal", and
# verify-security-json.sh reads that key to decide whether Falco is
# expected. The installer, which applies no profile, keeps it.
@test "a profile recorded in the environment file stays in it" {
  printf 'LS_REPO="/srv/an-earlier-tree"\nLOG_DIR="/var/log/linux-setup"\nLS_PROFILE="minimal"\n' \
    | sudo tee "$DEFAULTS" > /dev/null
  run_installer
  [ "$status" -eq 0 ]
  # LS_REPO and LOG_DIR are this run's.
  grep -qx "LS_REPO=\"$REPO_ROOT\"" "$DEFAULTS"
  grep -qx 'LOG_DIR="/var/log/linux-setup"' "$DEFAULTS"
  # The profile stays, in one line.
  [ "$(grep -c '^LS_PROFILE=' "$DEFAULTS")" -eq 1 ]
  grep -qx 'LS_PROFILE="minimal"' "$DEFAULTS"
  [ "$(stat -c '%a %U %G' "$DEFAULTS")" = "644 root root" ]
}

@test "a recorded value that is not a profile name is not written again" {
  printf 'LS_REPO="/srv/an-earlier-tree"\nLOG_DIR="/var/log/linux-setup"\nLS_PROFILE="-minimal"\n' \
    | sudo tee "$DEFAULTS" > /dev/null
  run_installer
  [ "$status" -eq 0 ]
  run grep '^LS_PROFILE=' "$DEFAULTS"
  [ "$status" -ne 0 ]
}

# harden and the GUI's Mail recipient write CHKROOTKIT_MAIL_TO into
# security.env, and an administrator may have set more there. The installer
# keeps a file that is there as it is.
@test "an existing security.env stays as it is" {
  sudo install -d -m 0755 /etc/linux-setup
  printf '# set by the administrator\nCHKROOTKIT_MAIL_TO="admin@example.org"\n' \
    | sudo tee /etc/linux-setup/security.env > /dev/null
  sudo chmod 0600 /etc/linux-setup/security.env
  sudo cp -a /etc/linux-setup/security.env "$STUB/security.env.before"
  run_installer
  [ "$status" -eq 0 ]
  sudo cmp "$STUB/security.env.before" /etc/linux-setup/security.env
  [ "$(stat -c '%a %U %G' /etc/linux-setup/security.env)" = "600 root root" ]
}

@test "a missing security.env is installed from the template" {
  sudo rm -f /etc/linux-setup/security.env
  run_installer
  [ "$status" -eq 0 ]
  sudo cmp "$REPO_ROOT/security/config/security.env" /etc/linux-setup/security.env
  [ "$(stat -c '%a %U %G' /etc/linux-setup/security.env)" = "644 root root" ]
}

@test "the daily check the installer leaves can start" {
  run_installer
  [ "$status" -eq 0 ]
  sudo systemctl daemon-reload
  run sudo systemctl start security-check.service
  printf '%s\n' "$output"
  [ "$status" -eq 0 ]
  [ "$(systemctl show -p Result --value security-check.service)" = success ]
  # The check ran to its end and appended to its dated log.
  run sudo bash -c 'cat "$1"/security_check_*.log' _ "$LOGS"
  [[ "$output" == *"== linux-setup security verification =="* ]]
  [[ "$output" == *"== Findings summary =="* ]]
  # The same start without the environment file fails: the unit names it
  # without "-". There is no failed state to reset first: the start above
  # succeeded, and systemd unloads an inactive unit nothing references
  # (CollectMode=, systemd.unit(5)), so reset-failed would fail with
  # "Unit security-check.service not loaded".
  sudo rm -f "$DEFAULTS"
  run sudo systemctl start security-check.service
  [ "$status" -ne 0 ]
  [ "$(systemctl show -p Result --value security-check.service)" = resources ]
}
