#!/usr/bin/env bats
# AC-2.3: harden as docs/wiki/Quick-Start.md writes it
# (sudo bash scripts/provision-security.sh harden --profile <profile>), from
# the clone, runs to its end with exit 0, and the report files are where
# docs/wiki/Audit-&-Reporting.md says.
#
# Before the run, a copy of every file of the table "What is backed up"
# (docs/wiki/Rollback-&-Recovery.md) that exists is kept under the run's
# state directory: the rollback cases (AC-3.1, AC-3.2) compare with it.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): a harden
  # (ACC_LIMIT_HARDEN) and the snapshots around it.
  export BATS_TEST_TIMEOUT=2800
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# The files of the table "What is backed up" in Rollback & Recovery.
documented_backup_files() {
  printf '%s\n' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/00-linux-setup.conf \
    /etc/sysctl.d/99-linux-setup.conf /etc/ufw/sysctl.conf /etc/aide/aide.conf \
    /etc/fail2ban/jail.d/linux-setup.local /etc/audit/rules.d/linux-setup.rules \
    /etc/apt/apt.conf.d/20auto-upgrades /etc/ufw/ufw.conf /etc/default/ufw \
    /etc/ufw/user.rules /etc/ufw/user6.rules /etc/falco/falco_rules.local.yaml
}

@test "AC-2.3: harden for the job's profile runs to its end with exit 0" {
  local f rc=0
  mkdir -p "$ACC_DIR/state/preharden"
  documented_backup_files > "$ACC_DIR/state/documented-backup-files"
  while IFS= read -r f; do
    if sudo test -f "$f"; then
      sudo cat -- "$f" > "$ACC_DIR/state/preharden/${f//\//_}"
    fi
  done < "$ACC_DIR/state/documented-backup-files"
  acc_config_snapshot "$ACC_DIR/state/harden-1-before.sha256"
  acc_harden "$ACC_DIR/logs/harden-1.log" || rc=$?
  printf '%s\n' "$ACC_RUN_JSON" > "$ACC_DIR/state/harden-1.json.path"
  printf '%s\n' "$ACC_SECONDS" > "$ACC_DIR/state/harden-1.seconds"
  acc_note "- first harden (profile $ACC_PROFILE): exit $rc, wall time $ACC_SECONDS s"
  [ "$rc" -eq 0 ]
  grep -q 'Done. Logs under: /var/log/linux-setup' "$ACC_DIR/logs/harden-1.log"
}

@test "AC-2.3: the report files of harden are where Audit & Reporting says" {
  local json md latest
  json="$(cat "$ACC_DIR/state/harden-1.json.path")"
  [ -n "$json" ]
  # Provision run JSON: /var/log/linux-setup/provision-security_*.json
  [[ "$json" == /var/log/linux-setup/provision-security_*.json ]]
  sudo jq -e --arg p "$ACC_PROFILE" '.mode == "harden" and .profile == $p and (.findings | type == "array")' "$json"
  # The same report, one file per run: /var/log/linux-setup/provision-security_*.md
  md="${json%.json}.md"
  sudo test -s "$md"
  # Human-readable run report: ~/linux-setup-report/latest.md, written as
  # the user who started the run through sudo.
  latest="$HOME/linux-setup-report/latest.md"
  [ -s "$latest" ]
  [ "$(stat -c %U "$latest")" = "$(id -un)" ]
  sudo cat -- "$md" | cmp -s - "$latest"
}
