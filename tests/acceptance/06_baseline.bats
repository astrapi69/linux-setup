#!/usr/bin/env bats
# AC-2.4 to AC-2.13: after harden, every item of the baseline
# docs/wiki/Hardening-Guide.md lists holds, each measured with its own tool,
# not with the product's verification. Profile-dependent items follow the
# table of docs/wiki/Configuration-&-Profiles.md: desktop and server have
# Falco and AIDE, minimal has neither; server denies outgoing connections,
# desktop and minimal allow them.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): the daily
  # check started by hand.
  export BATS_TEST_TIMEOUT=2100
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# profile_has <falco|aide>: the profile has the component (Configuration
# & Profiles).
profile_has() {
  case "$ACC_PROFILE" in
    desktop | server) return 0 ;;
    *) return 1 ;;
  esac
}

@test "AC-2.4: UFW is active, denies incoming, allows SSH, outgoing as the profile says" {
  local status_out
  status_out="$(sudo ufw status verbose)"
  echo "$status_out"
  grep -qx 'Status: active' <<< "$status_out"
  if [ "$ACC_PROFILE" = server ]; then
    grep -q '^Default: deny (incoming), deny (outgoing)' <<< "$status_out"
  else
    grep -q '^Default: deny (incoming), allow (outgoing)' <<< "$status_out"
  fi
  # ufw status verbose names an application rule by its port and the
  # profile in parentheses: "22/tcp (OpenSSH)   ALLOW IN   Anywhere", the
  # last column padded with blanks (run 51589616100: the line as the log
  # shows it did not match without them). The rule lines, every byte
  # shown, for the log:
  grep 'ALLOW' <<< "$status_out" | cat -A
  grep -Eq '^(22/tcp( \(OpenSSH\))?|OpenSSH) +ALLOW IN +Anywhere[[:blank:]]*$' <<< "$status_out"
  [ "$(systemctl is-enabled ufw.service)" = enabled ]
}

@test "AC-2.5: Fail2ban is active with the sshd jail loaded as the Hardening Guide says" {
  acc_unit_active fail2ban.service
  run sudo fail2ban-client status
  echo "$output"
  [ "$status" -eq 0 ]
  grep -Eq 'Jail list:.*\bsshd\b' <<< "$output"
  # sshd jail: bantime 24h, maxretry 3 (Hardening Guide, Fail2ban).
  [ "$(sudo fail2ban-client get sshd bantime)" = 86400 ]
  [ "$(sudo fail2ban-client get sshd maxretry)" = 3 ]
  sudo cmp -- "$REPO_ROOT/security/config/fail2ban/jail.local" /etc/fail2ban/jail.d/linux-setup.local
}

@test "AC-2.6: every key of the installed sysctl baseline has its value in the running kernel" {
  local key value actual bad=0 n=0
  sudo cmp -- "$REPO_ROOT/security/config/sysctl-hardening.conf" /etc/sysctl.d/99-linux-setup.conf
  while IFS='=' read -r key value || [[ -n "$key" ]]; do
    key="${key//[[:space:]]/}"
    value="${value//[[:space:]]/}"
    [[ "$key" =~ ^[a-z] ]] || continue
    n=$((n + 1))
    actual="$(sudo sysctl -n "$key" 2>&1 || true)"
    if [ "$actual" != "$value" ]; then
      echo "sysctl $key: running $actual, baseline $value" >&2
      bad=$((bad + 1))
    fi
  done < <(sudo cat /etc/sysctl.d/99-linux-setup.conf)
  echo "$n keys checked, $bad differ"
  [ "$n" -gt 0 ]
  [ "$bad" -eq 0 ]
}

@test "AC-2.7: the SSH baseline is in effect (sshd -T), sshd -t passes, sshd is active" {
  local key value want got bad=0 n=0
  sudo cmp -- "$REPO_ROOT/security/config/ssh/00-linux-setup.conf" /etc/ssh/sshd_config.d/00-linux-setup.conf
  sudo sshd -t
  acc_unit_active "$(acc_sshd_unit)"
  while read -r key value; do
    [[ -n "$key" && "$key" != \#* ]] || continue
    n=$((n + 1))
    want="$value"
    got="$(acc_sshd_option "${key,,}")"
    if [ "$got" != "$want" ]; then
      echo "sshd -T ${key,,}: $got, drop-in $want" >&2
      bad=$((bad + 1))
    fi
  done < <(sudo cat /etc/ssh/sshd_config.d/00-linux-setup.conf)
  echo "$n options checked, $bad differ"
  [ "$n" -gt 0 ]
  [ "$bad" -eq 0 ]
}

@test "AC-2.8: unattended-upgrades is installed and enabled (apt-config dump)" {
  acc_pkg_installed unattended-upgrades
  acc_pkg_installed apt-listchanges
  grep -qx 'APT::Periodic::Update-Package-Lists "1";' < <(apt-config dump APT::Periodic::Update-Package-Lists)
  grep -qx 'APT::Periodic::Unattended-Upgrade "1";' < <(apt-config dump APT::Periodic::Unattended-Upgrade)
}

@test "AC-2.9: AppArmor is enabled, its service enabled, profiles in enforce mode (aa-status)" {
  acc_pkg_installed apparmor
  acc_pkg_installed apparmor-utils
  sudo aa-status --enabled
  [ "$(systemctl is-enabled apparmor.service)" = enabled ]
  run sudo aa-status
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ([0-9]+)\ profiles\ are\ in\ enforce\ mode ]]
  [ "${BASH_REMATCH[1]}" -gt 0 ]
}

@test "AC-2.10: Falco as the profile says: installed, one driver unit active, the local rules in place" {
  local unit
  unit="$(acc_falco_unit)"
  if profile_has falco; then
    acc_pkg_installed falco
    echo "active Falco unit: ${unit:-none}"
    [ -n "$unit" ]
    sudo cmp -- "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
  else
    if acc_pkg_installed falco; then false; fi
    [ -z "$unit" ]
  fi
}

@test "AC-2.11: AIDE as the profile says: the tuned config, the database, the weekly timer" {
  if profile_has aide; then
    acc_pkg_installed aide
    sudo cmp -- "$REPO_ROOT/security/config/aide.conf" /etc/aide/aide.conf
    sudo test -s /var/lib/aide/aide.db
    [ "$(systemctl is-enabled aide-check.timer)" = enabled ]
    acc_unit_active aide-check.timer
  else
    if acc_pkg_installed aide; then false; fi
    if sudo test -e /var/lib/aide/aide.db; then false; fi
  fi
}

@test "AC-2.12: auditd is active and every rule key of the installed rules is loaded (auditctl -l)" {
  local key loaded bad=0 n=0
  acc_unit_active auditd.service
  sudo cmp -- "$REPO_ROOT/security/config/audit.rules" /etc/audit/rules.d/linux-setup.rules
  loaded="$(sudo auditctl -l)"
  echo "$loaded"
  while read -r key; do
    n=$((n + 1))
    if ! grep -Eq -- "(-k |key=)$key( |$)" <<< "$loaded"; then
      echo "audit rule key $key is not loaded" >&2
      bad=$((bad + 1))
    fi
  done < <(sudo grep -oE -- '-k [A-Za-z0-9_]+' /etc/audit/rules.d/linux-setup.rules | awk '{ print $2 }' | sort -u)
  [ "$n" -gt 0 ]
  [ "$bad" -eq 0 ]
}

@test "AC-2.13: exactly one timer runs the daily check, and its service runs from the root-owned tree" {
  local timer service count=0 found=()
  while read -r timer; do
    # A template (name@.timer) is no unit of its own.
    [[ "$timer" != *@.timer ]] || continue
    service="$(systemctl show -p Unit --value "$timer")" || continue
    [ -n "$service" ] || continue
    if grep -q 'verify-security' < <(systemctl cat "$service" 2> /dev/null); then
      count=$((count + 1))
      found+=("$timer -> $service")
    fi
  done < <(systemctl list-unit-files --type=timer --no-legend --plain | awk '{ print $1 }')
  printf 'timer running the daily check: %s\n' "${found[@]}"
  [ "$count" -eq 1 ]
  [ "${found[0]}" = "security-check.timer -> security-check.service" ]
  [ "$(systemctl is-enabled security-check.timer)" = enabled ]
  acc_unit_active security-check.timer
  grep -q '/usr/local/lib/linux-setup/scripts/verify-security.sh' < <(systemctl cat security-check.service)
  # No cron job beside the timer (one canonical design, issue #69).
  if sudo grep -rl 'linux-setup\|verify-security' /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.weekly /var/spool/cron 2> /dev/null; then
    false
  fi
  # Started by hand as Scheduling & Automation shows, the service runs to
  # its end with success (it exits 0 even with findings), within the
  # case's limit (systemctl waits for a oneshot service to end).
  sudo timeout "$ACC_LIMIT_AUDIT" systemctl start security-check.service
  [ "$(systemctl show -p Result --value security-check.service)" = success ]
}
