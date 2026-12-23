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

# --- scan: result handling -------------------------------------------------

@test "scan: a run where no rule applies is an error, not compliance" {
  run bash "$REPO_ROOT/scripts/compliance-scan.sh" \
    --parse-only "$FIXDIR/results-notapplicable.xml" --json-out "$OUT"
  [ "$status" -eq 3 ]
  jq -e '(.findings | length == 0) and (.error | test("no rule"; "i"))' "$OUT"
}

@test "scan: pass plus notapplicable results is compliant (exit 0, no error key)" {
  run bash "$REPO_ROOT/scripts/compliance-scan.sh" \
    --parse-only "$FIXDIR/results-pass.xml" --json-out "$OUT"
  [ "$status" -eq 0 ]
  jq -e '(.findings | length == 0) and (has("error") | not)' "$OUT"
}

@test "scan: error results are findings, keys and shapes stay" {
  run bash "$REPO_ROOT/scripts/compliance-scan.sh" \
    --parse-only "$FIXDIR/results-mixed.xml" --json-out "$OUT"
  [ "$status" -eq 1 ]
  jq -e '.source == "openscap" and (.findings | length == 2)' "$OUT"
  jq -e '.findings | all(has("id") and has("title") and has("severity") and has("status") and has("source") and has("detail"))' "$OUT"
  jq -e '[.findings[].id] | contains(["openscap.sshd_disable_root_login", "openscap.audit_rules_example"])' "$OUT"
}

# --- scan: datastream and profile -----------------------------------------

@test "scan: runs the datastream of the running release, not the first file" {
  local rel
  for rel in "ubuntu 22.04 ssg-ubuntu2204-ds.xml" "ubuntu 24.04 ssg-ubuntu2404-ds.xml" "debian 12 ssg-debian12-ds.xml"; do
    set -- $rel
    : > "$CALLS"
    rm -f "$CONTENT"/*
    : > "$CONTENT/ssg-debian11-ds.xml"
    : > "$CONTENT/ssg-debian12-ds.xml"
    : > "$CONTENT/ssg-ubuntu2204-ds.xml"
    : > "$CONTENT/ssg-ubuntu2404-ds.xml"
    write_os_release "$1" "$2"
    # debian has no CIS profile: pick one that exists there
    if [ "$1" = "debian" ]; then scan --profile standard; else scan; fi
    [ "$status" -eq 1 ] || { echo "case $rel: status $status: $output"; return 1; }
    grep -q -- "/$3\$" "$CALLS" || { echo "case $rel: wrong datastream"; cat "$CALLS"; return 1; }
  done
}

@test "scan: a release without content fails plainly and runs no scan" {
  write_os_release ubuntu 26.04
  : > "$CONTENT/ssg-ubuntu2204-ds.xml"
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  scan
  [ "$status" -eq 3 ]
  jq -e '(.findings | length == 0) and (.error | test("datastream")) and (.error | test("26.04"))' "$OUT"
  [ ! -s "$CALLS" ]
}

@test "scan: the default profile cis resolves to an existing CIS profile id" {
  write_os_release ubuntu 24.04
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  scan
  [ "$status" -eq 1 ]
  grep -q -- "--profile xccdf_org.ssgproject.content_profile_cis_level1_server " "$CALLS"
}

@test "scan: a short profile name and a full profile id are both accepted" {
  write_os_release ubuntu 24.04
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  scan --profile cis_level2_server
  [ "$status" -eq 1 ]
  grep -q -- "--profile xccdf_org.ssgproject.content_profile_cis_level2_server " "$CALLS"
  : > "$CALLS"
  scan --profile xccdf_org.ssgproject.content_profile_stig
  [ "$status" -eq 1 ]
  grep -q -- "--profile xccdf_org.ssgproject.content_profile_stig " "$CALLS"
}

@test "scan: an unknown profile fails with the available ones and runs no scan" {
  write_os_release ubuntu 24.04
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  scan --profile nosuch
  [ "$status" -eq 3 ]
  jq -e '(.findings | length == 0) and (.error | test("nosuch")) and (.error | test("cis_level1_server"))' "$OUT"
  [ ! -s "$CALLS" ]
}

@test "scan: cis on a release whose content has no CIS profile fails plainly" {
  write_os_release debian 12
  : > "$CONTENT/ssg-debian12-ds.xml"
  scan
  [ "$status" -eq 3 ]
  jq -e '(.error | test("cis")) and (.error | test("standard"))' "$OUT"
  [ ! -s "$CALLS" ]
}

@test "scan: an error message with quotes still yields valid JSON" {
  write_os_release ubuntu 24.04
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  scan --profile 'a"b\c'
  [ "$status" -eq 3 ]
  jq -e '.error | test("a")' "$OUT"
}

@test "scan: an explicit datastream and profile are used as given" {
  RESULTS_FIXTURE=results-pass.xml
  scan --datastream "$CONTENT/ssg-ubuntu2404-ds.xml" --profile cis_level1_server
  [ "$status" -eq 0 ]
  grep -q -- "--profile xccdf_org.ssgproject.content_profile_cis_level1_server " "$CALLS"
  grep -q -- "$CONTENT/ssg-ubuntu2404-ds.xml" "$CALLS"
}

# --- installer ---------------------------------------------------------------

@test "install: Ubuntu 24.04 installs scanner and ssg-debderived, downloads nothing" {
  write_os_release ubuntu 24.04
  : > "$CONTENT/ssg-ubuntu2404-ds.xml"
  DEB_LISTING="$FIXDIR/deb-list-ubuntu.txt"
  run_install
  [ "$status" -eq 0 ]
  grep -q "apt-get install -y openscap-scanner ssg-debderived" "$CALLS"
  run grep -q libopenscap8 "$CALLS"
  [ "$status" -ne 0 ]
  run grep -q "^curl" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "install: Debian 12 takes ssg-debian" {
  write_os_release debian 12
  : > "$CONTENT/ssg-debian12-ds.xml"
  DEB_LISTING="$FIXDIR/deb-list-debian.txt"
  run_install
  [ "$status" -eq 0 ]
  grep -q "apt-get install -y openscap-scanner ssg-debian" "$CALLS"
}

@test "install: a release without content in the package exits 1 and installs nothing" {
  local rel
  for rel in "ubuntu 26.04 deb-list-ubuntu.txt" "debian 13 deb-list-debian.txt"; do
    set -- $rel
    : > "$CALLS"
    write_os_release "$1" "$2"
    DEB_LISTING="$FIXDIR/$3"
    run_install
    [ "$status" -eq 1 ] || { echo "case $rel: status $status"; return 1; }
    [[ "$output" == *"$2"* ]] || { echo "case $rel: release not named: $output"; return 1; }
    run grep -q "apt-get install" "$CALLS"
    [ "$status" -ne 0 ] || { echo "case $rel: installed something"; return 1; }
    run grep -q "^curl" "$CALLS"
    [ "$status" -ne 0 ] || { echo "case $rel: downloaded something"; return 1; }
  done
}

@test "install: no scanner package for the release exits 1 and installs nothing" {
  write_os_release ubuntu 24.04
  DEB_LISTING="$FIXDIR/deb-list-ubuntu.txt"
  NO_CANDIDATE="openscap-scanner openscap-utils libopenscap8"
  run_install
  [ "$status" -eq 1 ]
  run grep -q "apt-get install" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "install: a distribution without packaged content exits 1 and installs nothing" {
  write_os_release linuxmint 22
  DEB_LISTING="$FIXDIR/deb-list-ubuntu.txt"
  run_install
  [ "$status" -eq 1 ]
  run grep -q "apt-get install" "$CALLS"
  [ "$status" -ne 0 ]
}
