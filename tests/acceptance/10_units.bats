#!/usr/bin/env bats
# #63, AC-1.6: every unit the product installs executes only files owned by
# root that no other user can write, in directories of which the same holds
# up to /, and none of them is in the clone. The units are those of the
# repository's security/systemd/ as harden and install-aide.sh install
# them; what each executes is read from systemctl cat (the unit file, its
# drop-ins, every Exec line, WorkingDirectory, EnvironmentFile), and the
# installed tree they run from is checked file by file (drive.py
# check-units, run as root so that it can stat every file).

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later).
  export BATS_TEST_TIMEOUT=300
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-1.6: the product's units execute only root's files, none in the clone" {
  local unit units=()
  for unit in "$REPO_ROOT"/security/systemd/*.service "$REPO_ROOT"/security/systemd/*.timer; do
    units+=(--unit "$(basename "$unit")")
  done
  [ "${#units[@]}" -gt 0 ]
  run sudo --preserve-env=GITHUB_ACTIONS,RUNNER_ENVIRONMENT,GITHUB_WORKFLOW_REF,LINUX_SETUP_ACCEPTANCE,RUNNER_TEMP \
    python3 -I "$ACC_DRIVE" check-units --repo "$REPO_ROOT" "${units[@]}"
  echo "$output"
  acc_note "- units (#63): ${lines[${#lines[@]} - 1]}"
  [ "$status" -eq 0 ]
}
