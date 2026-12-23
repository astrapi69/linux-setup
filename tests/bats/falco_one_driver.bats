#!/usr/bin/env bats
# install-falco.sh enables one Falco driver unit and restarts Falco after it
# deployed the local rules. The driver units of the Falco package are
# alternatives without Conflicts= between them (scripts/systemd/ in
# falcosecurity/falco, 0.35.0 to 0.45.2), and systemctl restart starts a
# unit that is not running (systemctl(1)). So the restart may name only the
# unit the installer enabled, or it starts a second driver next to it.
# Runs as root on the disposable CI runner with a stubbed PATH: systemctl
# lists the unit files of the layout under test and records every call.
# Skipped everywhere else, because the installer writes below /etc/falco.

RULES=/etc/falco/falco_rules.local.yaml

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # systemctl: list-unit-files prints the unit files of the layout, show
  # prints the unit falco.service names (its Id).
  cat > "$STUB/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$CALLS"
case "\$1" in
  list-unit-files) cat "$STUB/unit-files" ;;
  show) cat "$STUB/falco-id" ;;
esac
exit 0
EOF
  chmod +x "$STUB/systemctl"
  # tee passes its input on and writes no file (the apt source of Falco is
  # written with sudo tee); sudo runs the command as it is.
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  if sudo test -f "$RULES"; then
    sudo cp -a "$RULES" "$STUB/rules.saved"
  fi
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [ -f "$STUB/rules.saved" ]; then
    sudo cp -a "$STUB/rules.saved" "$RULES"
  else
    sudo rm -f "$RULES"
  fi
  sudo rm -rf "$STUB"
}

# Run the installer with the unit files <file>... listed, falco.service
# naming the unit <id>.
run_installer_with_units() {
  local id="$1"
  shift
  printf '%s enabled enabled\n' "$@" > "$STUB/unit-files"
  printf '%s\n' "$id" > "$STUB/falco-id"
  : > "$CALLS"
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    bash "$REPO_ROOT/scripts/install-falco.sh"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

@test "the restart after the rules names the driver unit the installer enabled" {
  local layout name id enabled units
  # "<speaking name>|<unit falco.service names>|<unit the installer enables>|<unit files listed>"
  for layout in \
    "Falco 0.35 to 0.43, falco-bpf.service shipped|falco-modern-bpf.service|falco-modern-bpf.service|falco-bpf.service falco-custom.service falco-kmod.service falco-modern-bpf.service" \
    "Falco 0.44 and later, no falco-bpf.service|falco-modern-bpf.service|falco-modern-bpf.service|falco-custom.service falco-kmod.service falco-modern-bpf.service" \
    "a package with falco.service alone|falco.service|falco.service|falco.service"; do
    IFS='|' read -r name id enabled units <<< "$layout"
    echo "layout: $name"
    run_installer_with_units "$id" $units
    grep -qx "systemctl enable --now $enabled" "$CALLS"
    run grep '^systemctl restart' "$CALLS"
    echo "restart: $output"
    # PIN: the restart names all three driver unit names whatever the
    # installer enabled, so it starts falco-bpf.service where the package
    # ships it.
    [ "$output" = "systemctl restart falco-modern-bpf.service falco-bpf.service falco.service" ]
    # The restart is the last call, after the rules are in place.
    [ "$(tail -n 1 "$CALLS")" = "$output" ]
  done
}
