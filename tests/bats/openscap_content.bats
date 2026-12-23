#!/usr/bin/env bats
# OpenSCAP content path: the installer takes the SCAP content from the
# distribution's packages (Ubuntu: ssg-debderived, Debian: ssg-debian), the
# scan runs the datastream of the running release with a profile that exists
# in it, and "no rule evaluated" is never reported as compliant.
#
# Everything runs against stubs and fixtures in a temp directory (no root, no
# real oscap). Fixtures follow the real shapes: `oscap info --profiles` prints
# "<profile id>:<title>" per line (man oscap, INFO OPERATIONS), `oscap xccdf
# eval` exits 0/1/2 (man oscap, EVAL), `dpkg-deb -c` prints tar-style listings.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXDIR="$BATS_TEST_DIRNAME/fixtures/openscap"
  WORK="$(mktemp -d)"
  STUB="$WORK/bin"
  CONTENT="$WORK/content"
  CALLS="$WORK/calls.log"
  OUT="$WORK/report.json"
  mkdir -p "$STUB" "$CONTENT"
  : > "$CALLS"

  # oscap stub with the real command shapes; it rejects a profile that the
  # datastream does not list, like the real tool (exit 1).
  cat > "$STUB/oscap" <<'EOF'
#!/usr/bin/env bash
case "$(basename -- "${!#}")" in
  ssg-debian*) PROFILES="$FIXDIR/profiles-debian12.txt" ;;
  *)           PROFILES="$FIXDIR/profiles-ubuntu2404.txt" ;;
esac
if [ "$1" = "info" ] && [ "$2" = "--profiles" ]; then
  cat "$PROFILES"
  exit 0
fi
if [ "$1" = "xccdf" ] && [ "$2" = "eval" ]; then
  echo "oscap $*" >> "$CALLS"
  profile=""; results=""; prev=""
  for a in "$@"; do
    [ "$prev" = "--profile" ] && profile="$a"
    [ "$prev" = "--results" ] && results="$a"
    prev="$a"
  done
  if ! cut -d: -f1 "$PROFILES" | grep -qx -- "$profile"; then
    echo "OpenSCAP Error: Failed to locate a profile with ID '$profile'." >&2
    exit 1
  fi
  cp "$FIXDIR/${RESULTS_FIXTURE:-results-mixed.xml}" "$results"
  exit 2
fi
exit 1
EOF
  chmod +x "$STUB/oscap"

  # installer stubs
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  cat > "$STUB/apt-get" <<'EOF'
#!/usr/bin/env bash
echo "apt-get $*" >> "$CALLS"
if [ "$1" = "download" ]; then
  : > "$2_0.1.79-1_all.deb"
fi
exit 0
EOF
  cat > "$STUB/apt-cache" <<'EOF'
#!/usr/bin/env bash
# real shape of `apt-cache policy <pkg>`; packages in NO_CANDIDATE have none
pkg="${!#}"
echo "$pkg:"
case " $NO_CANDIDATE " in
  *" $pkg "*) echo "  Installed: (none)"; echo "  Candidate: (none)"; echo "  Version table:" ;;
  *)          echo "  Installed: (none)"; echo "  Candidate: 0.1.79-1"; echo "  Version table:" ;;
esac
EOF
  cat > "$STUB/dpkg-deb" <<'EOF'
#!/usr/bin/env bash
cat "$DEB_LISTING"
EOF
  cat > "$STUB/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$CALLS"
exit 0
EOF
  chmod +x "$STUB"/*
}

teardown() {
  rm -rf "$WORK"
}

write_os_release() { # id version_id
  printf 'ID=%s\nVERSION_ID="%s"\n' "$1" "$2" > "$WORK/os-release"
}

scan() {
  run env PATH="$STUB:$PATH" FIXDIR="$FIXDIR" CALLS="$CALLS" \
    LS_OS_RELEASE="$WORK/os-release" LS_SSG_CONTENT_DIR="$CONTENT" \
    RESULTS_FIXTURE="${RESULTS_FIXTURE:-results-mixed.xml}" \
    bash "$REPO_ROOT/scripts/compliance-scan.sh" --json-out "$OUT" "$@"
}

run_install() {
  run env PATH="$STUB:$PATH" FIXDIR="$FIXDIR" CALLS="$CALLS" \
    LS_OS_RELEASE="$WORK/os-release" LS_SSG_CONTENT_DIR="$CONTENT" \
    NO_CANDIDATE="${NO_CANDIDATE:-}" DEB_LISTING="$DEB_LISTING" \
    bash "$REPO_ROOT/scripts/install-openscap.sh"
}

# --- pins of today's behaviour (each PIN assertion is turned by the fix) ---

@test "pin: a run where no rule applies is reported as compliant" {
  run bash "$REPO_ROOT/scripts/compliance-scan.sh" \
    --parse-only "$FIXDIR/results-notapplicable.xml" --json-out "$OUT"
  # PIN: exit 0 and an empty findings list for a scan that evaluated nothing
  [ "$status" -eq 0 ]
  jq -e '.findings | length == 0' "$OUT"
}

@test "pin: the default profile cis is passed to oscap, which rejects it" {
  # explicit datastream so that only the profile is under test
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  run env PATH="$STUB:$PATH" FIXDIR="$FIXDIR" CALLS="$CALLS" \
    bash "$REPO_ROOT/scripts/compliance-scan.sh" \
    --datastream "$CONTENT/ssg-ubuntu2404-ds.xml" --json-out "$OUT"
  # PIN: no results file, error exit; the real content has no profile "cis"
  [ "$status" -eq 3 ]
  jq -e '.error | test("No results file")' "$OUT"
}

@test "pin: the installer asks for libopenscap8 and downloads a release asset" {
  # the CI runner is Ubuntu; the installer reads the real /etc/os-release today
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/install"
  chmod +x "$STUB/install"
  run env PATH="$STUB:$PATH" CALLS="$CALLS" bash "$REPO_ROOT/scripts/install-openscap.sh"
  # PIN: libopenscap8 has no candidate on Ubuntu 26.04
  grep -q "apt-get install -y libopenscap8" "$CALLS"
  # PIN: the release has no single ds.xml asset, so this URL cannot work
  grep -q "^curl .*ComplianceAsCode/content/releases/latest/download/ssg-ubuntu" "$CALLS"
}
