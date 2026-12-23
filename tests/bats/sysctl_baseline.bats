#!/usr/bin/env bats
# Tests for issue #65: kernel/sysctl hardening baseline.
# Reuse: values follow dev-sec ansible-os-hardening (see #74).
# TDD: written before the implementation.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete a real file.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -f /etc/sysctl.d/99-linux-setup.conf
  fi
  rm -rf "$STUB"
}

CONF="$BATS_TEST_DIRNAME/../../security/config/sysctl-hardening.conf"

@test "sysctl baseline config exists with the core hardening keys" {
  [ -f "$CONF" ]
  for key in kernel.dmesg_restrict kernel.kptr_restrict kernel.randomize_va_space \
             kernel.yama.ptrace_scope fs.protected_hardlinks fs.protected_symlinks \
             fs.suid_dumpable net.ipv4.conf.all.rp_filter net.ipv4.conf.all.accept_redirects \
             net.ipv4.conf.all.send_redirects net.ipv4.tcp_syncookies \
             net.ipv6.conf.all.accept_redirects; do
    grep -q "^$key" "$CONF"
  done
}

@test "harden installs the sysctl baseline and applies it" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -f /etc/sysctl.d/99-linux-setup.conf ]
  grep -q "^sysctl --system" "$CALLS"
}

@test "verify-security-json emits findings for deviating sysctl values" {
  # stub sysctl -n returns 0 for every key -> deviations for keys expecting 1/2
  printf '#!/usr/bin/env bash\nif [ "$1" = "-n" ]; then echo 0; exit 0; fi\nexit 0\n' > "$STUB/sysctl"
  chmod +x "$STUB/sysctl"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" LS_SYSCTL_CONF="$CONF" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  # findings present -> exit 1 expected from the new check
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.id | startswith("sysctl."))] | length' "$OUT"
  [ "$output" -ge 1 ]
  run jq -r '.findings[] | select(.id == "sysctl.kernel.dmesg_restrict") | .severity' "$OUT"
  [ "$output" = "medium" ]
}

@test "verify-security-json emits no sysctl findings when values match" {
  # stub sysctl -n echoes the expected value from the conf
  cat > "$STUB/sysctl" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-n" ]; then
  awk -F'=' -v k="$2" '$1 ~ k {gsub(/[ \t]/,"",$2); print $2; found=1} END{if(!found) print 0}' "$LS_SYSCTL_CONF"
  exit 0
fi
exit 0
EOF
  chmod +x "$STUB/sysctl"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" LS_SYSCTL_CONF="$CONF" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.id | startswith("sysctl."))] | length' "$OUT"
  [ "$output" = "0" ]
}
