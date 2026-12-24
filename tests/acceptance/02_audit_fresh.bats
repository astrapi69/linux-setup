#!/usr/bin/env bats
# AC-2.2: audit on the fresh machine. The command as the CLI reference
# writes it (sudo bash scripts/provision-security.sh audit), from the clone.
# What the fresh image lacks is measured with the system's own tools
# (ufw, sysctl, sshd -T, dpkg-query) and must come back as findings.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): an audit.
  export BATS_TEST_TIMEOUT=2100
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-2.2: audit on the fresh machine exits 0, changes no configuration and writes its JSON where the wiki says" {
  local before="$ACC_DIR/state/audit-fresh-before.sha256" after="$ACC_DIR/state/audit-fresh-after.sha256" rc=0
  acc_config_snapshot "$before"
  acc_audit "$ACC_DIR/logs/audit-fresh.log" || rc=$?
  printf '%s\n' "$ACC_RUN_JSON" > "$ACC_DIR/state/audit-fresh.json.path"
  acc_note "- audit on the fresh machine: exit $rc, run JSON ${ACC_RUN_JSON:-none}"
  [ "$rc" -eq 0 ]
  [ -n "$ACC_RUN_JSON" ]
  acc_config_snapshot "$after"
  acc_diff "$before" "$after"
  sudo jq -e '.mode == "audit" and (.findings | type == "array")' "$ACC_RUN_JSON"
  # The shared schema of every finding (Audit & Reporting, JSON Data).
  sudo jq -e '.findings | all(
    (.id | type == "string") and (.title | type == "string") and (.severity | type == "string")
    and (.status | type == "string") and (.source | type == "string"))' "$ACC_RUN_JSON"
}

@test "AC-2.2: the fresh audit names what the fresh image lacks, measured with the system's own tools" {
  local json expected=() key value actual p pair want got
  json="$(cat "$ACC_DIR/state/audit-fresh.json.path")"
  [ -n "$json" ]
  acc_finding_ids "$json" | sort -u > "$ACC_DIR/state/audit-fresh.ids"
  # Firewall: ufw status (ufw is part of the image or not).
  if ! command -v ufw > /dev/null || ! grep -q '^Status: active' < <(sudo ufw status); then
    expected+=(firewall.disabled)
  fi
  # sysctl baseline: every key of the repository's baseline file whose
  # running value differs (the installed copy does not exist yet).
  while IFS='=' read -r key value || [[ -n "$key" ]]; do
    key="${key//[[:space:]]/}"
    value="${value//[[:space:]]/}"
    [[ "$key" =~ ^[a-z] ]] || continue
    actual="$(sudo sysctl -n "$key" 2> /dev/null || printf 'missing')"
    if [[ "$actual" != "$value" ]]; then
      expected+=("sysctl.$key")
    fi
  done < "$REPO_ROOT/security/config/sysctl-hardening.conf"
  # SSH baseline: the effective sshd configuration (sshd -T).
  if command -v sshd > /dev/null; then
    for pair in "permitrootlogin no" "passwordauthentication no" "maxauthtries 3" "x11forwarding no"; do
      want="${pair#* }"
      got="$(acc_sshd_option "${pair%% *}")"
      if [[ "$got" != "$want" ]]; then
        if [[ "${pair%% *}" == passwordauthentication ]]; then
          expected+=(ssh.password_auth_enabled)
        else
          expected+=("ssh.${pair%% *}")
        fi
      fi
    done
  fi
  # Packages harden installs and the image does not have.
  for p in lynis rkhunter chkrootkit fail2ban auditd; do
    if ! acc_pkg_installed "$p"; then
      expected+=("package.missing.$p")
    fi
  done
  acc_note "- fresh audit: ${#expected[@]} findings expected from the system's own tools, $(wc -l < "$ACC_DIR/state/audit-fresh.ids") distinct ids recorded"
  printf '%s\n' "${expected[@]}" > "$ACC_DIR/state/audit-fresh.expected"
  [ "${#expected[@]}" -gt 0 ]
  local missing=0
  for p in "${expected[@]}"; do
    if ! grep -qxF -- "$p" "$ACC_DIR/state/audit-fresh.ids"; then
      echo "the fresh audit does not name $p" >&2
      missing=$((missing + 1))
    fi
  done
  [ "$missing" -eq 0 ]
}
