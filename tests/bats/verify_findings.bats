#!/usr/bin/env bats
# What verify-security-json.sh puts into "findings": a security service
# that is installed and not running, and a package of the baseline that
# is missing, are findings like every other deviation, and a profile
# without Falco does not expect Falco.
#
# The tests run the script with stubs first in PATH and write only into
# a temp directory.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  OUT="$STUB/report.json"
  TABLE="$STUB/units.table"
  MISSING="$STUB/missing.pkgs"
  DEFAULTS="$STUB/defaults"
  : > "$TABLE"
  : > "$MISSING"
  local cmd
  for cmd in sshd sysctl apt-config; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # systemctl stub driven by a table: "unit load enabled active".
  # A unit that is not in the table is loaded, enabled and active.
  cat > "$STUB/systemctl" <<'EOF'
#!/usr/bin/env bash
sub="$1"
unit="${!#}"
line="$(grep "^$unit " "$SYSTEMCTL_TABLE" || true)"
if [ -n "$line" ]; then
  read -r _ load enabled active <<<"$line"
else
  load=loaded enabled=enabled active=active
fi
case "$sub" in
  list-unit-files) [ "$load" = loaded ] ;;
  is-enabled)
    echo "$enabled"
    case "$enabled" in enabled | static | alias | indirect) exit 0 ;; *) exit 1 ;; esac
    ;;
  is-active) [ "$active" = active ] ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$STUB/systemctl"
  # dpkg stub: "dpkg -s <package>" knows every package that is not listed
  # in $DPKG_MISSING.
  cat > "$STUB/dpkg" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-s" ]; then
  if grep -qx "$2" "$DPKG_MISSING"; then exit 1; fi
  printf 'Package: %s\nStatus: install ok installed\nVersion: 1.0\n' "$2"
fi
exit 0
EOF
  chmod +x "$STUB/dpkg"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/apt-get"
  chmod +x "$STUB/apt-get"
  export SYSTEMCTL_TABLE="$TABLE" DPKG_MISSING="$MISSING"
}

teardown() {
  rm -rf "$STUB"
}

unit() { printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "$TABLE"; }
missing() { printf '%s\n' "$1" >> "$MISSING"; }
profile() { printf 'LS_REPO="/nowhere"\nLOG_DIR="/var/log/linux-setup"\nLS_PROFILE="%s"\n' "$1" > "$DEFAULTS"; }

run_verify_json() {
  run env -u LS_PROFILE PATH="$STUB:$PATH" LS_DEFAULTS_FILE="$DEFAULTS" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
}

# The findings of this report with the id $1, as a JSON array.
finding() {
  jq -c --arg id "$1" '[.findings[] | select(.id == $id)]' "$OUT"
}

@test "a security service that is installed and not running is a high finding" {
  unit auditd.service loaded enabled inactive
  run_verify_json
  [ "$(jq -r '.services.stopped | index("auditd.service") != null' "$OUT")" = "true" ]
  local found
  found="$(finding service.not_running.auditd.service)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$found")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$found")" = "services" ]
  [ "$(jq -r '.[0].title' <<<"$found")" = "auditd.service is installed but not running" ]
}

@test "a timer that is not active is a medium finding" {
  unit security-check.timer loaded enabled inactive
  run_verify_json
  local found
  found="$(finding service.not_running.security-check.timer)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "medium" ]
}

@test "Falco without an active driver is one finding, for the unit to start" {
  unit falco.service loaded disabled inactive
  unit falco-bpf.service loaded masked inactive
  unit falco-modern-bpf.service loaded enabled inactive
  run_verify_json
  [ "$(jq '[.findings[] | select(.source == "services")] | length' "$OUT")" -eq 1 ]
  [ "$(finding service.not_running.falco-modern-bpf.service | jq 'length')" -eq 1 ]
}

@test "running, masked and not installed units are no findings" {
  unit auditd.service loaded masked inactive
  unit fail2ban.service notfound - -
  unit falco.service notfound - -
  unit falco-bpf.service loaded masked inactive
  run_verify_json
  [ "$(jq '[.findings[] | select(.source == "services")] | length' "$OUT")" -eq 0 ]
}

@test "a missing package of the baseline is a medium finding" {
  missing lynis
  run_verify_json
  [ "$(jq -r '.packages.missing | index("lynis") != null' "$OUT")" = "true" ]
  local found
  found="$(finding package.missing.lynis)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "medium" ]
  [ "$(jq -r '.[0].status' <<<"$found")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$found")" = "packages" ]
  [ "$(jq -r '.[0].title' <<<"$found")" = "lynis is not installed" ]
}

@test "installed packages are no findings" {
  run_verify_json
  [ "$(jq '.packages.missing | length' "$OUT")" -eq 0 ]
  [ "$(jq '[.findings[] | select(.source == "packages")] | length' "$OUT")" -eq 0 ]
}

@test "a profile without Falco does not expect Falco" {
  profile minimal
  missing falco
  unit falco.service notfound - -
  unit falco-bpf.service notfound - -
  unit falco-modern-bpf.service notfound - -
  run_verify_json
  [ "$(jq -r '.packages.missing | index("falco") == null' "$OUT")" = "true" ]
  [ "$(jq '[.findings[] | select(.id | test("falco"))] | length' "$OUT")" -eq 0 ]
  [ "$(jq '[.services[] | .[] | select(test("falco"))] | length' "$OUT")" -eq 0 ]
  [ "$(jq -r '.falco_rules_validation' "$OUT")" = "skipped" ]
}

@test "a profile without Falco still reports the other packages" {
  profile minimal
  missing falco
  missing fail2ban
  run_verify_json
  [ "$(jq -r '.packages.missing | join(",")' "$OUT")" = "fail2ban" ]
  [ "$(finding package.missing.fail2ban | jq 'length')" -eq 1 ]
}

@test "the profile of the environment decides before the defaults file" {
  profile desktop
  missing falco
  run env LS_PROFILE=minimal PATH="$STUB:$PATH" LS_DEFAULTS_FILE="$DEFAULTS" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  [ "$(jq -r '.packages.missing | index("falco") == null' "$OUT")" = "true" ]
}

@test "a profile with Falco reports a missing Falco" {
  profile desktop
  missing falco
  run_verify_json
  [ "$(jq -r '.packages.missing | index("falco") != null' "$OUT")" = "true" ]
  [ "$(finding package.missing.falco | jq 'length')" -eq 1 ]
}

@test "without a recorded profile, or with an unknown one, Falco is expected" {
  missing falco
  run_verify_json
  [ "$(jq -r '.packages.missing | index("falco") != null' "$OUT")" = "true" ]
  profile no-such-profile
  run_verify_json
  [ "$(jq -r '.packages.missing | index("falco") != null' "$OUT")" = "true" ]
}
