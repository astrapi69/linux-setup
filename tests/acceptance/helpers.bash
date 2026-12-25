# Shared functions of the acceptance cases (tests/acceptance/*.bats).
#
# The cases change the machine they run on for real: firewall, sshd, PAM,
# sysctl, packages, systemd units. They run only on a disposable
# GitHub-hosted runner, started by .github/workflows/acceptance.yml. Every
# case file loads this file and calls acceptance_guard first, in setup_file
# and again at the start of setup, so that nothing of a case runs anywhere
# else. The guard fails (it does not skip: a skip looks green).
#
# Loading this file defines functions and nothing else: no command runs at
# load time (tests/bats/acceptance_guard.bats checks it).

# acceptance_guard: return 0 only on a GitHub-hosted runner in a run of the
# acceptance workflow; otherwise print why to stderr and return 1.
#
# GITHUB_ACTIONS is "true" when GitHub Actions runs the workflow, and
# RUNNER_ENVIRONMENT is "github-hosted" on a runner GitHub provides
# ("self-hosted" on any other); GITHUB_WORKFLOW_REF is the ref path of the
# workflow file, owner/repo/.github/workflows/<file>@<ref> (GitHub Docs,
# "Variables reference", default environment variables).
# LINUX_SETUP_ACCEPTANCE is set by .github/workflows/acceptance.yml only.
acceptance_guard() {
  local problems=()
  if [[ "${GITHUB_ACTIONS:-}" != "true" ]]; then
    problems+=("GITHUB_ACTIONS is not true")
  fi
  if [[ "${RUNNER_ENVIRONMENT:-}" != "github-hosted" ]]; then
    problems+=("RUNNER_ENVIRONMENT is not github-hosted")
  fi
  if [[ "${LINUX_SETUP_ACCEPTANCE:-}" != "disposable-runner" ]]; then
    problems+=("LINUX_SETUP_ACCEPTANCE is not set by the acceptance workflow")
  fi
  if [[ "${GITHUB_WORKFLOW_REF:-}" != */.github/workflows/acceptance.yml@* ]]; then
    problems+=("GITHUB_WORKFLOW_REF does not name .github/workflows/acceptance.yml")
  fi
  if ((${#problems[@]} > 0)); then
    printf 'acceptance_guard: refused. These cases change the machine for real (firewall, sshd, PAM, sysctl, packages, systemd units) and run only on a GitHub-hosted runner started by .github/workflows/acceptance.yml. Not met: %s.\n' \
      "$(acc_join '; ' "${problems[@]}")" >&2
    return 1
  fi
  return 0
}

# acc_join <separator> <item>...: the items joined by the separator.
acc_join() {
  local sep="$1" out="" item
  shift
  for item in "$@"; do
    if [[ -n "$out" ]]; then out+="$sep"; fi
    out+="$item"
  done
  printf '%s' "$out"
}

# acc_init: the paths every case uses. Called after the guard.
#   REPO_ROOT    the checkout under test (the clone, owned by the runner user)
#   ACC_DIR      state that carries from one case file to the next
#   ACC_PROFILE  the profile of this job (ACCEPTANCE_PROFILE, default desktop)
#   ACC_LIMIT_*  the seconds a call of the product may take before timeout(1)
#                ends it (harden, audit, a short call such as plan or a
#                unit start). The case's own limit is BATS_TEST_TIMEOUT,
#                set in setup_file (bats 1.8.0 and later; Ubuntu 22.04
#                installs bats 1.2.1, which has none, so these limits are
#                the ones that hold there). Harden: about twice the slowest
#                harden of run 51589616100 (1240.2 s, desktop on 22.04).
acc_init() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  ACC_DIR="${RUNNER_TEMP:?}/acceptance"
  ACC_PROFILE="${ACCEPTANCE_PROFILE:-desktop}"
  ACC_DRIVE="$REPO_ROOT/tests/acceptance/drive.py"
  ACC_LIMIT_HARDEN=2500
  ACC_LIMIT_AUDIT=1800
  ACC_LIMIT_SHORT=300
  # The second host of AC-1.2: a network namespace on a veth link.
  ACC_NETNS=acc-other-host
  ACC_HOST_IP=10.213.0.1
  ACC_NS_IP=10.213.0.2
  ACC_LISTEN_PORT=8099
  mkdir -p "$ACC_DIR/logs" "$ACC_DIR/state" "$ACC_DIR/ssh"
  export REPO_ROOT ACC_DIR ACC_PROFILE ACC_DRIVE ACC_LIMIT_HARDEN ACC_LIMIT_AUDIT ACC_LIMIT_SHORT
  export ACC_NETNS ACC_HOST_IP ACC_NS_IP ACC_LISTEN_PORT
}

# acc_netns_up: the namespace ACC_NETNS with a veth link to this host,
# ACC_HOST_IP on the host side, ACC_NS_IP inside. A /30 of its own, no
# route changed on the host.
acc_netns_up() {
  if grep -qw -- "$ACC_NETNS" < <(sudo ip netns list); then
    return 0
  fi
  sudo ip netns add "$ACC_NETNS"
  sudo ip link add acc-host type veth peer name acc-ns
  sudo ip link set acc-ns netns "$ACC_NETNS"
  sudo ip addr add "$ACC_HOST_IP/30" dev acc-host
  sudo ip link set acc-host up
  sudo ip netns exec "$ACC_NETNS" ip addr add "$ACC_NS_IP/30" dev acc-ns
  sudo ip netns exec "$ACC_NETNS" ip link set acc-ns up
  sudo ip netns exec "$ACC_NETNS" ip link set lo up
}

# acc_listener_start: a TCP listener on ACC_HOST_IP:ACC_LISTEN_PORT (an
# HTTP server on an empty directory) that outlives the case file; its pid
# from $! in state/listener.pid.
acc_listener_start() {
  mkdir -p "$ACC_DIR/www"
  setsid python3 -I -m http.server "$ACC_LISTEN_PORT" --bind "$ACC_HOST_IP" --directory "$ACC_DIR/www" \
    > "$ACC_DIR/logs/listener.log" 2>&1 < /dev/null 3>&- &
  printf '%s\n' "$!" > "$ACC_DIR/state/listener.pid"
}

# acc_listener_alive: the listener runs and answers on the host itself.
acc_listener_alive() {
  local i
  kill -0 "$(cat "$ACC_DIR/state/listener.pid")"
  for i in $(seq 1 50); do
    if timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$ACC_HOST_IP" "$ACC_LISTEN_PORT" 2> /dev/null; then
      return 0
    fi
    sleep 0.2
  done
  return 1
}

# acc_ns_connect <port>: open a TCP connection from the namespace to
# ACC_HOST_IP:<port>, 10 seconds at most.
acc_ns_connect() {
  sudo ip netns exec "$ACC_NETNS" timeout 10 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$ACC_HOST_IP" "$1"
}

# acc_out_connect <host> <port>: open a TCP connection from this host, 15
# seconds at most.
acc_out_connect() {
  timeout 15 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2"
}

# acc_note <text>: one line for the job's step summary (measurements and
# counts, no verdicts); the workflow copies the file into the summary.
acc_note() {
  printf '%s\n' "$*" >> "$ACC_DIR/notes.md"
}

# acc_now: the wall clock in seconds with microseconds (bash's EPOCHREALTIME).
acc_now() {
  printf '%s' "$EPOCHREALTIME"
}

# acc_seconds <start> <end>: the seconds between two acc_now values, one
# decimal.
acc_seconds() {
  awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", b - a }'
}

# acc_timed <logfile> <command>...: run the command with standard output
# and standard error into <logfile>, each line prefixed with the wall clock
# at which it arrived (acc_now). Returns the command's exit status.
acc_timed() {
  local -
  set -o pipefail
  local logfile="$1" line
  shift
  "$@" 2>&1 | while IFS= read -r line || [[ -n "$line" ]]; do
    printf '%s %s\n' "$EPOCHREALTIME" "$line"
  done > "$logfile"
}

# acc_config_snapshot <file>: the sha256 of every regular file below /etc
# and of the installed tree /usr/local/lib/linux-setup (without its venv
# and byte-code caches), then the names below /var/backups/linux-setup.
# Read as root; changes nothing.
acc_config_snapshot() {
  local -
  set -o pipefail
  local out="$1" d
  {
    sudo find /etc -xdev -type f -print0 | sort -z | sudo xargs -0 -r sha256sum
    d=/usr/local/lib/linux-setup
    if sudo test -d "$d"; then
      sudo find "$d" \( -path "$d/venv" -o -name __pycache__ \) -prune -o -type f -print0 |
        sort -z | sudo xargs -0 -r sha256sum
    fi
    printf '== backups\n'
    if sudo test -d /var/backups/linux-setup; then
      sudo find /var/backups/linux-setup -mindepth 1 -printf '%P\n' | sort
    fi
  } > "$out"
}

# acc_diff <before> <after>: succeed when both files are equal, else print
# the difference and fail.
acc_diff() {
  if ! cmp -s -- "$1" "$2"; then
    diff -- "$1" "$2" | head -n 60 >&2 || true
    return 1
  fi
}

# acc_absent <fixed text> <file>: succeed when no line of the file holds
# the text, else print the lines and fail. (A negated command, "! grep",
# does not fail a bats case: bash's errexit ignores it.)
acc_absent() {
  if grep -F -- "$1" "$2" >&2; then
    printf 'found, but must be absent: %s (in %s)\n' "$1" "$2" >&2
    return 1
  fi
  return 0
}

# acc_run_names <file>: the names of the run JSON files in
# /var/log/linux-setup, one per line, sorted.
acc_run_names() {
  local -
  set -o pipefail
  if sudo test -d /var/log/linux-setup; then
    sudo find /var/log/linux-setup -maxdepth 1 -name 'provision-security_*.json' -printf '%f\n' | sort > "$1"
  else
    : > "$1"
  fi
}

# acc_new_run <before-file>: print the path of the one run JSON that is not
# in <before-file>; fail when there is none or more than one.
acc_new_run() {
  local -
  set -o pipefail
  local now new
  now="$(mktemp)"
  acc_run_names "$now"
  new="$(comm -13 -- "$1" "$now")"
  rm -f -- "$now"
  if [[ -z "$new" || "$new" == *$'\n'* ]]; then
    printf 'expected exactly one new run JSON in /var/log/linux-setup, found: %s\n' "${new:-none}" >&2
    return 1
  fi
  printf '/var/log/linux-setup/%s\n' "$new"
}

# acc_finding_ids <run-json>: the ids of the run's findings, one per line.
acc_finding_ids() {
  sudo jq -r '.findings[]?.id' "$1"
}

# acc_has_finding <run-json> <id>: succeed when the run recorded the finding.
acc_has_finding() {
  sudo jq -e --arg id "$2" '[.findings[]?.id] | index($id) != null' "$1" > /dev/null
}

# acc_ssh_key: the key pair of the run (generated under RUNNER_TEMP, never
# committed).
acc_ssh_key() {
  printf '%s' "$ACC_DIR/ssh/id_ed25519"
}

# acc_ssh <command>...: log in over SSH to this machine as the runner's
# user with the run's key, and run the command there.
acc_ssh() {
  ssh -i "$(acc_ssh_key)" -o IdentitiesOnly=yes -o BatchMode=yes \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$ACC_DIR/ssh/known_hosts" \
    -o ConnectTimeout=20 "$(id -un)@127.0.0.1" "$@"
}

# acc_ssh_offered_methods: the authentication methods the running sshd
# offers, as the ssh client reports them when it has none to try
# ("Permission denied (publickey,password)."). Measures the server that
# runs, not the configuration on disk.
acc_ssh_offered_methods() {
  local out
  out="$(ssh -o BatchMode=yes -o PubkeyAuthentication=no -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no -o GSSAPIAuthentication=no -o HostbasedAuthentication=no \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$ACC_DIR/ssh/known_hosts" \
    -o ConnectTimeout=20 "$(id -un)@127.0.0.1" true 2>&1 || true)"
  if [[ "$out" =~ Permission\ denied\ \(([^\)]*)\) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  printf 'no "Permission denied (...)" in the answer of sshd: %s\n' "$out" >&2
  return 1
}

# acc_sshd_unit: the unit that runs sshd here (ssh.service on Debian and
# Ubuntu, sshd.service elsewhere).
acc_sshd_unit() {
  local u
  for u in ssh.service sshd.service; do
    if [[ "$(systemctl show -p LoadState --value "$u" 2> /dev/null || true)" == loaded ]]; then
      systemctl show -p Id --value "$u"
      return 0
    fi
  done
  return 1
}

# acc_sshd_option <name>: the value sshd -T reports for the option (lower
# case name), as root.
acc_sshd_option() {
  local -
  set -o pipefail
  sudo sshd -T | awk -v k="$1" '$1 == k { $1 = ""; sub(/^ /, ""); print; exit }'
}

# acc_harden <logfile> [profile]: harden as the Quick Start writes it, the
# clone as working directory; output into <logfile> with the time of each
# line. timeout(1) runs as root between sudo and bash, so that at
# ACC_LIMIT_HARDEN it ends the whole run, root's children included.
# Leaves the run JSON's path in ACC_RUN_JSON and the seconds in
# ACC_SECONDS; the AIDE baseline step goes to the step summary.
acc_harden() {
  local logfile="$1" profile="${2:-$ACC_PROFILE}" before start rc=0
  before="$(mktemp)"
  acc_run_names "$before"
  start="$(acc_now)"
  (cd "$REPO_ROOT" && acc_timed "$logfile" sudo timeout --kill-after=60 "$ACC_LIMIT_HARDEN" \
    bash scripts/provision-security.sh harden --profile "$profile") || rc=$?
  ACC_SECONDS="$(acc_seconds "$start" "$(acc_now)")"
  ACC_RUN_JSON="$(acc_new_run "$before" || true)"
  rm -f -- "$before"
  if [ "$rc" -eq 124 ]; then
    acc_note "- $(basename "$logfile"): ended by the limit of $ACC_LIMIT_HARDEN s"
  fi
  acc_aide_note "$logfile"
  return "$rc"
}

# acc_aide_note <logfile>: the AIDE baseline step of a harden whose log
# acc_timed wrote, into the step summary: its seconds, from the line
# "Taking the AIDE baseline" to the line that ends it (install-aide.sh:
# "AIDE baseline initialized", "AIDE baseline renewed" or a failure), the
# "Number of entries" aide printed in that window, and the entries of the
# database (/var/lib/aide/aide.db, gzip_dbout=no in the installed
# aide.conf: one line per entry, each starting with "/"). Nothing when the
# run took no baseline.
acc_aide_note() {
  local logfile="$1" plain start end endline entries dbentries
  plain="$(mktemp)"
  sed -e 's/\x1b\[[0-9;]*m//g' "$logfile" > "$plain"
  start="$(awk '/Taking the AIDE baseline/ { print $1; exit }' "$plain")"
  if [ -z "$start" ]; then
    rm -f -- "$plain"
    return 0
  fi
  endline="$(awk -v s="$start" '$1 >= s && /AIDE baseline initialized|AIDE baseline renewed|AIDE renewal failed|AIDE initialization failed|AIDE baseline failed/ { print; exit }' "$plain")"
  end="${endline%% *}"
  entries="$(awk -v s="$start" '$1 >= s && /Number of entries:/ { print $NF; exit }' "$plain")"
  dbentries="$(sudo grep -c '^/' /var/lib/aide/aide.db 2> /dev/null || true)"
  rm -f -- "$plain"
  if [ -n "$end" ]; then
    acc_note "- AIDE baseline in $(basename "$logfile"): $(acc_seconds "$start" "$end") s, to \"${endline#* }\"; \"Number of entries\" in the log: ${entries:-not printed}; entries in /var/lib/aide/aide.db after the run: ${dbentries:-unreadable}"
  else
    acc_note "- AIDE baseline in $(basename "$logfile"): started, no line that ends it; entries in /var/lib/aide/aide.db: ${dbentries:-unreadable}"
  fi
}

# acc_audit <logfile> [--quick]: audit as the CLI reference writes it,
# sudo bash scripts/provision-security.sh audit, from the clone, ended at
# ACC_LIMIT_AUDIT seconds (timeout(1) between sudo and bash, as in
# acc_harden). Leaves the run JSON's path in ACC_RUN_JSON.
acc_audit() {
  local logfile="$1" before rc=0
  shift
  before="$(mktemp)"
  acc_run_names "$before"
  (cd "$REPO_ROOT" && acc_timed "$logfile" sudo timeout --kill-after=60 "$ACC_LIMIT_AUDIT" \
    bash scripts/provision-security.sh audit "$@") || rc=$?
  ACC_RUN_JSON="$(acc_new_run "$before" || true)"
  rm -f -- "$before"
  if [ "$rc" -eq 124 ]; then
    acc_note "- $(basename "$logfile"): ended by the limit of $ACC_LIMIT_AUDIT s"
  fi
  return "$rc"
}

# acc_unit_active <unit>: succeed when systemd reports the unit active.
acc_unit_active() {
  [[ "$(systemctl is-active "$1" 2>/dev/null || true)" == "active" ]]
}

# acc_pkg_installed <package>: succeed when dpkg reports it installed.
acc_pkg_installed() {
  [[ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)" == "installed" ]]
}

# acc_services_snapshot <file>: every active service unit with the time it
# last entered the active state (ActiveEnterTimestampMonotonic), one per
# line.
acc_services_snapshot() {
  local -
  set -o pipefail
  local u
  systemctl list-units --type=service --state=active --no-legend --plain | awk '{ print $1 }' | sort |
    while IFS= read -r u; do
      printf '%s %s\n' "$u" "$(systemctl show -p ActiveEnterTimestampMonotonic --value "$u")"
    done > "$1"
}

# acc_falco_unit: the one Falco driver unit that is active, nothing when none.
acc_falco_unit() {
  local u
  for u in falco-modern-bpf.service falco-bpf.service falco.service; do
    if acc_unit_active "$u"; then
      systemctl show -p Id --value "$u"
      return 0
    fi
  done
}

# acc_quickstart_run <section> <name>: run the commands of the code blocks
# below the Quick Start heading that contains <section>, read from the page
# at run time, in the page's order, each as written. The clone runs in a
# directory of its own and "cd linux-setup" checks that it made the
# directory; the commands after it run in the checkout under test (the
# clone of the default branch would test that branch, not this commit).
# xdg-open needs a desktop session, so the file it opens is checked
# instead. The GUI counts as working when it still runs after 15 seconds
# (DISPLAY=:99, the Xvfb of the case file). Each command's output goes to
# logs/quickstart-<name>-<n>.log; fails when a command fails. A command
# that calls sudo itself cannot be ended by timeout(1) run as the user, so
# the case's BATS_TEST_TIMEOUT is its limit.
acc_quickstart_run() {
  local section="$1" name="$2" list cmd file rc bad=0 n=0 pid
  list="$ACC_DIR/state/quickstart-$name.commands"
  python3 -I "$ACC_DRIVE" quickstart-commands --section "$section" > "$list"
  mkdir -p "$ACC_DIR/quickstart"
  while IFS= read -r cmd; do
    n=$((n + 1))
    rc=0
    case "$cmd" in
      "git clone "*)
        (cd "$ACC_DIR/quickstart" && timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash -c "$cmd") \
          > "$ACC_DIR/logs/quickstart-$name-$n.log" 2>&1 < /dev/null || rc=$?
        ;;
      "cd linux-setup")
        [ -d "$ACC_DIR/quickstart/linux-setup/.git" ] || rc=1
        ;;
      "xdg-open "*)
        file="${cmd#xdg-open }"
        file="${file/#\~/$HOME}"
        [ -s "$file" ] || rc=1
        ;;
      "poetry run linux-setup-gui")
        (cd "$REPO_ROOT" && DISPLAY=:99 exec poetry run linux-setup-gui) > "$ACC_DIR/logs/quickstart-$name-$n.log" 2>&1 < /dev/null 3>&- &
        pid=$!
        sleep 15
        kill -0 "$pid" || rc=1
        kill "$pid" 2> /dev/null || true
        wait "$pid" || true
        ;;
      *)
        # The page's reader has no CI variables. The test suite runs its
        # root tests (a stubbed harden as root, among others) only where
        # GITHUB_ACTIONS is set, on a disposable CI runner, and skips them
        # elsewhere; with it set, make test ran them against the machine
        # the Quick Start had just hardened (run 51594919241). So the
        # commands run without GITHUB_ACTIONS and CI, as on the reader's
        # machine. They run without this case's BATS_TEST_TIMEOUT too:
        # handed on, it is the limit of every case of make test as well,
        # and bats starts its countdown as a background child of the
        # test's process, so a case that calls wait without a pid waits
        # for the countdown and sits until the limit (rollback_backups.bats,
        # run 51751534365).
        (cd "$REPO_ROOT" && DISPLAY=:99 env -u GITHUB_ACTIONS -u CI -u BATS_TEST_TIMEOUT bash -c "$cmd") \
          > "$ACC_DIR/logs/quickstart-$name-$n.log" 2>&1 < /dev/null || rc=$?
        # verify-processes.sh exits 1 when it has findings ("Exit codes: 0 =
        # no findings, 1 = findings, 2 = usage/environment error", its
        # header): it worked. make reports that as "Error 1" and exits 2.
        if [ "$cmd" = "make verify-processes" ] && [ "$rc" -eq 2 ] &&
          grep -q 'verify-processes\] Error 1$' "$ACC_DIR/logs/quickstart-$name-$n.log"; then
          acc_note "- Quick Start, \`$cmd\`: the process check has findings (exit 1 of verify-processes.sh)"
          rc=0
        fi
        ;;
    esac
    acc_note "- Quick Start, $section, \`$cmd\`: exit $rc"
    printf '%s: exit %s\n' "$cmd" "$rc"
    if [ "$rc" -ne 0 ]; then
      tail -n 30 "$ACC_DIR/logs/quickstart-$name-$n.log" 2> /dev/null || true
      bad=$((bad + 1))
    fi
  done < "$list"
  [ "$n" -gt 0 ] && [ "$bad" -eq 0 ]
}

# acc_xvfb_start: an Xvfb for this run only, on display :99, its pid from
# $! in state/xvfb.pid; succeeds once its socket exists.
acc_xvfb_start() {
  local i
  Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp > "$ACC_DIR/logs/xvfb.log" 2>&1 < /dev/null 3>&- &
  printf '%s\n' "$!" > "$ACC_DIR/state/xvfb.pid"
  for i in $(seq 1 100); do
    if [ -S /tmp/.X11-unix/X99 ]; then
      return 0
    fi
    sleep 0.1
  done
  echo "Xvfb made no socket /tmp/.X11-unix/X99" >&2
  return 1
}

# acc_xvfb_stop: stop the Xvfb of acc_xvfb_start by its pid.
acc_xvfb_stop() {
  if [ -f "$ACC_DIR/state/xvfb.pid" ]; then
    kill "$(cat "$ACC_DIR/state/xvfb.pid")" 2> /dev/null || true
    rm -f -- "$ACC_DIR/state/xvfb.pid"
  fi
}

# acc_poetry_bin: the directory of the CLI's entry points that poetry
# install made (the project's virtual environment), from the clone.
acc_poetry_bin() {
  local path
  path="$(cd "$REPO_ROOT" && poetry env info --path)" || return 1
  [[ -n "$path" ]] || return 1
  printf '%s/bin\n' "$path"
}
