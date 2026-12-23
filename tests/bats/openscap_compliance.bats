#!/usr/bin/env bats
# Tests for issue #76: optional CIS/STIG compliance scan via OpenSCAP.
# TDD: written before the implementation. Parsing tests use a fixture
# XCCDF results file; no real oscap or root needed.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  cat > "$FIXTURE/results.xml" <<'EOF'
<?xml version="1.0"?>
<Benchmark xmlns="http://checklists.nist.gov/xccdf/1.2" id="xccdf_org.ssgproject.content_benchmark_DEBIAN_12">
  <TestResult id="xccdf_org.open-scap_testresult_cis">
    <rule-result idref="xccdf_org.ssgproject.content_rule_sshd_disable_root_login" severity="high">
      <result>fail</result>
    </rule-result>
    <rule-result idref="xccdf_org.ssgproject.content_rule_package_aide_installed" severity="medium">
      <result>pass</result>
    </rule-result>
    <rule-result idref="xccdf_org.ssgproject.content_rule_sysctl_kernel_dmesg_restrict" severity="medium">
      <result>fail</result>
    </rule-result>
  </TestResult>
</Benchmark>
EOF
}

teardown() {
  rm -rf "$FIXTURE"
}

@test "compliance-scan.sh parses failed rules into findings" {
  OUT="$FIXTURE/report.json"
  run bash "$REPO_ROOT/scripts/compliance-scan.sh" --parse-only "$FIXTURE/results.xml" --json-out "$OUT"
  [ "$status" -eq 1 ]
  run jq -r '.findings | length' "$OUT"
  [ "$output" = "2" ]
  run jq -r '.findings[0].source' "$OUT"
  [ "$output" = "openscap" ]
  run jq -r '.findings[] | select(.id | contains("sshd_disable_root_login")) | .severity' "$OUT"
  [ "$output" = "high" ]
  run jq -r '.findings[0].status' "$OUT"
  [ "$output" = "unfixed" ]
}

@test "compliance-scan.sh emits no findings when all rules pass" {
  sed 's|<result>fail</result>|<result>pass</result>|g' "$FIXTURE/results.xml" > "$FIXTURE/pass.xml"
  OUT="$FIXTURE/report.json"
  run bash "$REPO_ROOT/scripts/compliance-scan.sh" --parse-only "$FIXTURE/pass.xml" --json-out "$OUT"
  [ "$status" -eq 0 ]
  run jq -r '.findings | length' "$OUT"
  [ "$output" = "0" ]
}

@test "compliance-scan.sh runs oscap eval with the chosen profile" {
  STUB="$FIXTURE/bin"
  mkdir -p "$STUB"
  CALLS="$FIXTURE/calls.log"
  cat > "$STUB/oscap" <<EOF
#!/usr/bin/env bash
# real shape of \`oscap info --profiles DS\`: "<profile id>:<title>" per line
if [ "\$1" = "info" ]; then
  echo "xccdf_org.ssgproject.content_profile_cis_level1_server:CIS Level 1 - Server"
  exit 0
fi
echo "oscap \$*" >> "$CALLS"
# emit a results file where --results points
prev=""
for a in "\$@"; do
  if [ "\$prev" = "--results" ]; then cp "$FIXTURE/results.xml" "\$a"; fi
  prev="\$a"
done
exit 2
EOF
  chmod +x "$STUB/oscap"
  OUT="$FIXTURE/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/compliance-scan.sh" \
    --datastream "$FIXTURE/ssg-ds.xml" --profile cis --json-out "$OUT"
  [ "$status" -eq 1 ]
  grep -q "oscap xccdf eval" "$CALLS"
  # the short name cis resolves to a profile id that the datastream lists
  grep -q -- "--profile xccdf_org.ssgproject.content_profile_cis_level1_server " "$CALLS"
}

@test "verify-security-json merges the last compliance report" {
  cat > "$FIXTURE/compliance.json" <<'EOF'
{"source":"openscap","findings":[{"id":"openscap.rule_x","title":"Rule X failed","severity":"high","status":"unfixed","source":"openscap"}]}
EOF
  OUT="$FIXTURE/report.json"
  run env LS_COMPLIANCE_REPORT="$FIXTURE/compliance.json" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "openscap")] | length' "$OUT"
  [ "$output" = "1" ]
}

@test "install-openscap.sh exists and is executable" {
  [ -x "$REPO_ROOT/scripts/install-openscap.sh" ]
}

@test "compliance-scan emits a JSON error document when no datastream exists" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$FIXTURE/oscap"
  chmod +x "$FIXTURE/oscap"
  OUT="$FIXTURE/report.json"
  run env PATH="$FIXTURE:$PATH" bash "$REPO_ROOT/scripts/compliance-scan.sh" --json-out "$OUT"
  [ "$status" -eq 3 ]
  jq -e '.error and (.findings | length == 0)' "$OUT"
  [[ "$(jq -r '.error' "$OUT")" == *"datastream"* ]]
}

@test "install-openscap no longer downloads a datastream release asset" {
  # the project's releases publish archives, no per-distribution ds.xml
  run grep -q "releases/latest/download" "$REPO_ROOT/scripts/install-openscap.sh"
  [ "$status" -ne 0 ]
}
