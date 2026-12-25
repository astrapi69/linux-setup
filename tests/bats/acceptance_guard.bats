#!/usr/bin/env bats
# The guard of the acceptance run (tests/acceptance/README.md). The
# acceptance cases change the machine they run on for real, so every file
# under tests/acceptance/ refuses to run unless a GitHub-hosted runner runs
# it in .github/workflows/acceptance.yml. These cases run the guard itself,
# never an acceptance case, and check that every acceptance file calls it
# before anything else and that no target of the normal suite picks the
# acceptance files up.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  ACC="$REPO_ROOT/tests/acceptance"
}

# guard_with <VAR=value>...: run acceptance_guard of helpers.bash in an
# environment that holds only PATH, HOME and the given variables.
guard_with() {
  env -i PATH="$PATH" HOME="$BATS_TEST_TMPDIR" "$@" \
    bash -c 'source "$1" && acceptance_guard' guard "$ACC/helpers.bash"
}

GOOD=(GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted LINUX_SETUP_ACCEPTANCE=disposable-runner
  GITHUB_WORKFLOW_REF=astrapi69/linux-setup/.github/workflows/acceptance.yml@refs/pull/1/merge)

@test "the guard refuses without any of its variables, and says why" {
  run guard_with
  [ "$status" -eq 1 ]
  [[ "$output" == *"acceptance_guard: refused"* ]]
  [[ "$output" == *"GITHUB_ACTIONS is not true"* ]]
  [[ "$output" == *"RUNNER_ENVIRONMENT is not github-hosted"* ]]
  [[ "$output" == *"LINUX_SETUP_ACCEPTANCE is not set by the acceptance workflow"* ]]
  [[ "$output" == *"GITHUB_WORKFLOW_REF does not name .github/workflows/acceptance.yml"* ]]
}

@test "the guard passes on a hosted runner in the acceptance workflow" {
  run guard_with "${GOOD[@]}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "the guard refuses when any one of its variables is missing or wrong" {
  local i var bad
  for i in "${!GOOD[@]}"; do
    var="${GOOD[$i]%%=*}"
    # missing
    run guard_with "${GOOD[@]:0:i}" "${GOOD[@]:i+1}"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$var"* ]]
    # wrong: a self-hosted runner, GitHub Actions off, another workflow
    case "$var" in
      GITHUB_ACTIONS) bad=GITHUB_ACTIONS=false ;;
      RUNNER_ENVIRONMENT) bad=RUNNER_ENVIRONMENT=self-hosted ;;
      LINUX_SETUP_ACCEPTANCE) bad=LINUX_SETUP_ACCEPTANCE=1 ;;
      GITHUB_WORKFLOW_REF) bad=GITHUB_WORKFLOW_REF=astrapi69/linux-setup/.github/workflows/ci.yml@refs/heads/develop ;;
    esac
    run guard_with "${GOOD[@]:0:i}" "$bad" "${GOOD[@]:i+1}"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$var"* ]]
  done
}

@test "loading helpers.bash defines functions and runs nothing" {
  local bad
  # Every line at the start of a line is a comment, a blank line, the
  # head of a function or the end of one.
  bad="$(grep -vnE '^(#.*|[[:space:]].*|[a-z_][a-z0-9_]*\(\) \{|\}|)$' "$ACC/helpers.bash" || true)"
  echo "$bad"
  [ -z "$bad" ]
  run env -i PATH="$PATH" HOME="$BATS_TEST_TMPDIR" bash -c 'cd "$1" && source "$2" && ls -A' guard "$BATS_TEST_TMPDIR" "$ACC/helpers.bash"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "every acceptance bats file runs the guard first in setup_file and in setup, and nothing at load time" {
  local f bad n=0
  for f in "$ACC"/*.bats; do
    n=$((n + 1))
    # Nothing outside a function or a case runs when bats loads the file.
    bad="$(grep -vnE '^(#.*|[[:space:]].*|[a-z_][a-z0-9_]*\(\) \{|@test ".*" \{|\}|)$' "$f" || true)"
    echo "$f: $bad"
    [ -z "$bad" ]
    # setup_file and setup: load helpers, then acceptance_guard, first.
    for fn in setup_file setup; do
      run awk -v fn="$fn" '
        $0 == fn "() {" { inside = 1; k = 0; next }
        inside && /^[[:space:]]*$/ { next }
        inside { k++; sub(/^[[:space:]]+/, ""); line[k] = $0; if (k == 2) { print line[1] "|" line[2]; exit } }
      ' "$f"
      [ "$output" = "load helpers|acceptance_guard" ]
    done
  done
  [ "$n" -gt 0 ]
}

@test "drive.py runs its guard before any other import and before it creates anything" {
  run python3 -I -c '
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
body = [n for n in tree.body if not (isinstance(n, ast.Expr) and isinstance(n.value, ast.Constant))]
kinds = []
for n in body:
    if isinstance(n, ast.Import):
        kinds.append("import " + ",".join(a.name for a in n.names))
    elif isinstance(n, ast.FunctionDef):
        kinds.append("def " + n.name)
    elif isinstance(n, ast.Expr) and isinstance(n.value, ast.Call) and getattr(n.value.func, "id", "") == "acceptance_guard":
        kinds.append("call acceptance_guard")
        break
    else:
        kinds.append("other")
print("|".join(kinds))
' "$ACC/drive.py"
  [ "$status" -eq 0 ]
  [ "$output" = "import os|import sys|def acceptance_guard|call acceptance_guard" ]
}

@test "drive.py refuses without the guard's variables, and creates nothing" {
  local home="$BATS_TEST_TMPDIR/home" temp="$BATS_TEST_TMPDIR/temp"
  mkdir -p "$home" "$temp"
  run env -i PATH="$PATH" HOME="$home" RUNNER_TEMP="$temp" GITHUB_STEP_SUMMARY="$temp/summary" \
    python3 -I "$ACC/drive.py" summary --job test
  [ "$status" -eq 1 ]
  [[ "$output" == *"acceptance_guard: refused"* ]]
  run find "$home" "$temp" -mindepth 1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "no Makefile target, make test-bats or select-bats-files.sh reaches tests/acceptance" {
  # The Makefile names no acceptance file or directory.
  run grep -n 'acceptance' "$REPO_ROOT/Makefile"
  [ "$status" -eq 1 ]
  # make test-bats runs bats on tests/bats, which is not recursive without
  # --recursive (bats(1)); make -n prints the command without running it.
  run make -n -C "$REPO_ROOT" test-bats
  [ "$status" -eq 0 ]
  [[ "$output" == *"bats "*"/tests/bats"* ]]
  [[ "$output" != *acceptance* ]]
  [[ "$output" != *--recursive* && "$output" != *" -r "* ]]
  # The CI selection of bats files: everything is tests/bats.
  run bash -c 'cd "$1" && bash tests/select-bats-files.sh 2>/dev/null' sel "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = "tests/bats" ]
}
