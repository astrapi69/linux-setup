#!/usr/bin/env bats
# Tests for issue #66: SSH baseline drop-in following dev-sec ssh-hardening.
# TDD: written before the implementation. Harden tests run under sudo on
# the disposable CI runner with a stubbed PATH.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # sshd stub: -t succeeds, -T dumps a matching baseline
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ]; then
  printf 'permitrootlogin no\npasswordauthentication no\nmaxauthtries 3\nx11forwarding no\n'
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete a real file.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -f /etc/ssh/sshd_config.d/00-linux-setup.conf
  fi
  rm -rf "$STUB"
}

DROPIN="$BATS_TEST_DIRNAME/../../security/config/ssh/00-linux-setup.conf"

@test "SSH baseline drop-in exists with the core directives" {
  [ -f "$DROPIN" ]
  for directive in "PermitRootLogin no" "PasswordAuthentication no" "MaxAuthTries 3" \
                   "LoginGraceTime 30" "X11Forwarding no" "ClientAliveInterval 300" \
                   "Ciphers" "MACs" "KexAlgorithms"; do
    grep -qi "^$directive" "$DROPIN"
  done
}

@test "harden installs the drop-in and validates before reload" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -f /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  local t_line reload_line
  t_line="$(grep -n "^sshd -t" "$CALLS" | head -1 | cut -d: -f1)"
  reload_line="$(grep -n "^systemctl reload ssh.service$" "$CALLS" | head -1 | cut -d: -f1)"
  [ -n "$t_line" ]
  [ -n "$reload_line" ]
  [ "$t_line" -lt "$reload_line" ]
}

@test "harden removes the drop-in when sshd -t fails" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
for a in "\$@"; do [ "\$a" = "-t" ] && exit 1; done
exit 0
EOF
  chmod +x "$STUB/sshd"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ ! -f /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  ! grep -qE "^systemctl reload (ssh|sshd)(\.service)?$" "$CALLS"
}

@test "verify-security-json emits findings for deviating SSH settings" {
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-T" ]; then
  printf 'permitrootlogin yes\npasswordauthentication yes\nmaxauthtries 6\nx11forwarding yes\n'
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "ssh")] | length' "$OUT"
  [ "$output" -ge 2 ]
  run jq -r '.findings[] | select(.id == "ssh.permitrootlogin") | .severity' "$OUT"
  [ "$output" = "high" ]
}

@test "verify-security-json emits no SSH findings when settings match" {
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "ssh")] | length' "$OUT"
  [ "$output" = "0" ]
}
