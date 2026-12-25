"""Python side of the acceptance run (tests/acceptance/README.md).

The acceptance cases change the machine they run on for real. This file
runs only on a GitHub-hosted runner in a run of
.github/workflows/acceptance.yml: the guard below runs before anything else
of the file, before any other import and before anything is created, and
ends the process with exit status 1 anywhere else.
"""
import os
import sys


def acceptance_guard():
    """Return only on a GitHub-hosted runner in a run of the acceptance workflow.

    GITHUB_ACTIONS is "true" when GitHub Actions runs the workflow,
    RUNNER_ENVIRONMENT is "github-hosted" on a runner GitHub provides, and
    GITHUB_WORKFLOW_REF names the workflow file (GitHub Docs, "Variables
    reference", default environment variables). LINUX_SETUP_ACCEPTANCE is
    set by .github/workflows/acceptance.yml only. Same conditions as
    acceptance_guard in helpers.bash.
    """
    problems = []
    if os.environ.get("GITHUB_ACTIONS") != "true":
        problems.append("GITHUB_ACTIONS is not true")
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        problems.append("RUNNER_ENVIRONMENT is not github-hosted")
    if os.environ.get("LINUX_SETUP_ACCEPTANCE") != "disposable-runner":
        problems.append("LINUX_SETUP_ACCEPTANCE is not set by the acceptance workflow")
    ref = os.environ.get("GITHUB_WORKFLOW_REF", "")
    if "/.github/workflows/acceptance.yml@" not in ref:
        problems.append("GITHUB_WORKFLOW_REF does not name .github/workflows/acceptance.yml")
    if problems:
        sys.stderr.write(
            "acceptance_guard: refused. These cases change the machine for real "
            "(firewall, sshd, PAM, sysctl, packages, systemd units) and run only on a "
            "GitHub-hosted runner started by .github/workflows/acceptance.yml. Not met: "
            + "; ".join(problems)
            + ".\n"
        )
        sys.exit(1)


acceptance_guard()

import argparse  # noqa: E402
import glob  # noqa: E402
import json  # noqa: E402
import re  # noqa: E402
import time  # noqa: E402
from pathlib import Path  # noqa: E402

ACC_DIR = Path(os.environ.get("RUNNER_TEMP", "/nonexistent")) / "acceptance"
REPO_ROOT = Path(__file__).resolve().parent.parent.parent


# --- process table -----------------------------------------------------------


def _proc_entries():
    """(pid, ppid, starttime, cgroup, argv) of every process with a command line.

    cgroup is the path of the process's cgroup v2 ("0::<path>" in
    /proc/<pid>/cgroup, cgroups(7)); "?" when it cannot be read. A process
    started by a systemd timer or service runs in that unit's cgroup, one
    started from the job's shell (through sudo as well) in the job's.
    """
    for entry in os.scandir("/proc"):
        if not entry.name.isdigit():
            continue
        try:
            with open(f"/proc/{entry.name}/stat", "rb") as f:
                stat = f.read()
            with open(f"/proc/{entry.name}/cmdline", "rb") as f:
                cmdline = f.read()
        except OSError:
            continue
        if not cmdline:
            continue
        cgroup = "?"
        try:
            with open(f"/proc/{entry.name}/cgroup", "rb") as f:
                for raw in f.read().decode("utf-8", "replace").splitlines():
                    if raw.startswith("0::"):
                        cgroup = raw[3:] or "/"
        except OSError:
            pass
        # Fields after the command name in parentheses start with field 3
        # (state); ppid is field 4, starttime field 22 (proc(5)).
        rest = stat.rsplit(b")", 1)[1].split()
        ppid = rest[1].decode()
        start = rest[19].decode()
        argv = [a.decode("utf-8", "replace") for a in cmdline.rstrip(b"\0").split(b"\0")]
        yield entry.name, ppid, start, cgroup, argv


def cmd_proc_watch(args):
    """Sample the process table until the stop file exists.

    Writes one line per process and command line seen for the first time:
    wall clock, pid, ppid, cgroup, argv joined by single spaces, separated
    by tabs. A process that execs keeps its pid and start time and gets a
    line per command line.
    """
    seen = set()
    stop = Path(args.stop)
    with open(args.out, "w", encoding="utf-8") as out:
        while not stop.exists():
            for pid, ppid, start, cgroup, argv in _proc_entries():
                key = (pid, start, tuple(argv))
                if key in seen:
                    continue
                seen.add(key)
                out.write(f"{time.time():.3f}\t{pid}\t{ppid}\t{cgroup}\t{' '.join(argv)}\n")
            out.flush()
            time.sleep(args.interval)
    return 0


WRAPPERS = {"sudo", "env", "nice", "ionice", "nohup", "setsid", "stdbuf"}
INTERPRETERS = {"sh", "bash", "dash", "perl", "python", "python3"}


def invocation(argv):
    """The program a command line runs and its arguments.

    Leading wrappers (sudo, env, nice, timeout ...) with their options are
    dropped, and so is an interpreter that runs a script file: a shell,
    Perl or Python script shows in the process table as the interpreter
    with the script's path as its first argument (execve(2), "Interpreter
    scripts"). Returns the program's base name and the rest.
    """
    args = list(argv)
    while args:
        base = os.path.basename(args[0])
        if base in WRAPPERS:
            args = args[1:]
            while args and (args[0].startswith("-") or (base == "env" and "=" in args[0])):
                args = args[1:]
            continue
        if base == "timeout":
            args = args[1:]
            while args and args[0].startswith("-"):
                args = args[1:]
            args = args[1:]  # the duration
            continue
        if base in INTERPRETERS and len(args) > 1 and not args[1].startswith("-"):
            args = args[1:]
            continue
        break
    if not args:
        return "", []
    return os.path.basename(args[0]), args[1:]


def cmd_proc_find(args):
    """Print the lines of a proc-watch table whose program and arguments match.

    With --cgroup, only the lines of processes in that cgroup; with
    --not-cgroup, only those outside it.
    """
    with open(args.file, encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t", 4)
            if len(parts) != 5:
                continue
            if args.cgroup is not None and parts[3] != args.cgroup:
                continue
            if args.not_cgroup is not None and parts[3] == args.not_cgroup:
                continue
            program, rest = invocation(parts[4].split(" "))
            if program != args.program:
                continue
            if all(a in rest for a in args.arg):
                sys.stdout.write(line)
    return 0


def cmd_proc_cgroup(args):
    """Print the cgroup of the first process of the table whose command line
    contains the text; exit 1 when there is none."""
    with open(args.file, encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t", 4)
            if len(parts) == 5 and args.contains in parts[4] and parts[3] != "?":
                sys.stdout.write(parts[3] + "\n")
                return 0
    return 1


# --- units (#63) -------------------------------------------------------------

EXEC_KEYS = (
    "ExecStart", "ExecStartPre", "ExecStartPost", "ExecStop", "ExecStopPost",
    "ExecReload", "ExecCondition", "WorkingDirectory", "EnvironmentFile",
)
ABS_PATH = re.compile(r"/[A-Za-z0-9._+@-]+(?:/[A-Za-z0-9._+@-]+)*")


def _not_writable_by_others(st):
    """Owned by root, not writable by others, by its group only when that is root."""
    import stat as statmod

    if statmod.S_ISLNK(st.st_mode):
        # A link's own mode means nothing (symlink(7)); its target is
        # checked on its own.
        return None if st.st_uid == 0 else "link not owned by root"
    if st.st_uid != 0:
        return "not owned by root"
    if st.st_mode & statmod.S_IWOTH:
        return "writable by others"
    if st.st_mode & statmod.S_IWGRP and st.st_gid != 0:
        return f"writable by group {st.st_gid}"
    return None


def _check_path_chain(path, problems, checked):
    """The path and every directory above it up to /."""
    p = Path(path)
    chain = [p] + list(p.parents)
    for q in chain:
        if str(q) in checked:
            continue
        checked.add(str(q))
        try:
            st = os.lstat(q)
        except OSError as e:
            problems.append(f"{q}: cannot stat ({e.strerror})")
            continue
        why = _not_writable_by_others(st)
        if why:
            problems.append(f"{q}: {why}")


def cmd_check_units(args):
    """#63: what the product's units execute is root's alone, and not in the clone."""
    import subprocess

    repo = os.path.realpath(args.repo)
    problems, checked, executed = [], set(), []
    for unit in args.unit:
        res = subprocess.run(["systemctl", "cat", unit], capture_output=True, text=True)
        if res.returncode != 0:
            problems.append(f"{unit}: systemctl cat failed: {res.stderr.strip()}")
            continue
        for line in res.stdout.splitlines():
            if line.startswith("# /") and os.path.isfile(line[2:].strip()):
                # The unit file and its drop-ins define what runs. systemctl
                # cat heads each with "# " and its path; a comment of the
                # unit that begins with a path ("# /usr after every harden
                # ...", linux-setupd.service) names no file and is not one.
                frag = line[2:].strip()
                executed.append((unit, "unit file", frag))
                continue
            key, sep, value = line.partition("=")
            if not sep or key.strip() not in EXEC_KEYS:
                continue
            key = key.strip()
            for token in ABS_PATH.findall(value):
                # In an Exec line the files it runs; a directory there is a
                # place it writes to (a log directory), not something run.
                if (os.path.isfile(token) if key.startswith("Exec") else os.path.exists(token)):
                    executed.append((unit, key, token))
    for unit, key, path in executed:
        real = os.path.realpath(path)
        for candidate in {path, real}:
            if candidate == repo or candidate.startswith(repo + os.sep):
                problems.append(f"{unit} {key}: {candidate} is in the clone {repo}")
            _check_path_chain(candidate, problems, checked)
    # The installed tree the units run from, every file and directory.
    for root, dirs, files in os.walk(args.tree):
        for name in dirs + files:
            full = os.path.join(root, name)
            real = os.path.realpath(full)
            if real == repo or real.startswith(repo + os.sep):
                problems.append(f"{full} points into the clone ({real})")
            if real != full:
                _check_path_chain(real, problems, checked)
            try:
                why = _not_writable_by_others(os.lstat(full))
            except OSError as e:
                why = f"cannot stat ({e.strerror})"
            if why:
                problems.append(f"{full}: {why}")
    _check_path_chain(args.tree, problems, checked)
    for unit, key, path in executed:
        sys.stdout.write(f"{unit}\t{key}\t{path}\t{os.path.realpath(path)}\n")
    for p in problems:
        sys.stderr.write(f"problem: {p}\n")
    sys.stdout.write(f"{len(executed)} executed paths, {len(problems)} problems\n")
    return 1 if problems or not executed else 0


# --- AIDE --------------------------------------------------------------------


def cmd_aide_trees(args):
    """The trees an aide.conf watches, read from its selection lines.

    AIDE's configuration has three kinds of path lines (aide.conf(5)):
    a regular selection line starts with "/", a negative one with "!",
    an equals one with "=". Prints JSON with the paths of each kind and the
    directives (lines starting with "@@") this reading does not follow.
    """
    trees, excluded, equals, directives = [], [], [], []
    with open(args.conf, encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("@@"):
                directives.append(line)
            elif line.startswith("/"):
                trees.append(line.split()[0])
            elif line.startswith("!"):
                excluded.append(line[1:].split()[0])
            elif line.startswith("="):
                equals.append(line[1:].split()[0])
    json.dump(
        {"trees": trees, "excluded": excluded, "equals": equals, "directives": directives},
        sys.stdout,
    )
    sys.stdout.write("\n")
    return 0


# --- capability matrix (AC-4.9, AC-4.11, AC-4.15) ----------------------------

# The wiki marks a cell without the capability with a dash (U+2014).
DASH = "\u2014"
NONE_CELL = re.compile("^(" + DASH + r"|-|none\b)")
# In a CLI cell: a capital letter stands for a value (`--profile P`), and a
# dotted lower-case word is a setting's key (`config set profile.default P`).
PLACEHOLDER = re.compile(r"[A-Z]")
SETTING_KEY = re.compile(r"[a-z_]+(?:\.[a-z_]+)+")


def matrix_rows(page):
    """The rows of the capability matrix: (line number, capability, cli, gui, tui)."""
    rows = []
    inside = False
    with open(page, encoding="utf-8") as f:
        for number, raw in enumerate(f, 1):
            line = raw.rstrip("\n")
            if line.startswith("| Capability |"):
                inside = True
                continue
            if inside:
                if not line.startswith("|"):
                    break
                cells = [c.strip() for c in line.strip("|").split("|")]
                if len(cells) != 4 or set(cells[0]) <= {"-"}:
                    continue
                rows.append((number, *cells))
    return rows


def cmd_matrix(args):
    """Every CLI command of the matrix exists; count the cells that say none.

    A CLI cell names a subcommand in backticks (`audit [--quick]`): the
    subcommand must be in `linux-setup --help`, and each option and each
    word choice the cell names in `linux-setup <subcommand> --help`. A cell
    "via `script`" names a script, which must exist in scripts/. A cell
    that starts with a dash or with "none" says the interface does not
    offer the capability; they are counted, not judged.
    """
    import subprocess

    def helptext(*sub):
        res = subprocess.run([args.cli, *sub, "--help"], capture_output=True, text=True)
        return res.returncode, res.stdout + res.stderr

    rc, top = helptext()
    problems, none_cells, report = [], [], []
    if rc != 0:
        problems.append(f"linux-setup --help exited with {rc}")
    for number, capability, cli, gui, tui in matrix_rows(args.page):
        for column, cell in (("CLI", cli), ("GUI", gui), ("TUI", tui)):
            if NONE_CELL.match(cell):
                none_cells.append(f"line {number}, {capability}, {column}: {cell}")
        codes = re.findall(r"`([^`]+)`", cli)
        if cli.startswith("via "):
            for script in codes:
                ok = (REPO_ROOT / "scripts" / script).is_file()
                report.append(f"line {number} {capability}: script {script} {'exists' if ok else 'MISSING'}")
                if not ok:
                    problems.append(f"line {number}: scripts/{script} does not exist")
            continue
        named = []  # the subcommands this cell has named so far
        for code in codes:
            words = code.replace("/", " ").split()
            if words[0].startswith("--"):
                # An option in backticks of its own (`--profile P`) belongs
                # to the subcommands the cell names before it.
                if not named:
                    problems.append(f"line {number}: option {words[0]} with no subcommand before it")
                for sub in named:
                    if words[0] not in helptext(sub)[1]:
                        problems.append(f"line {number}: {words[0]} not in linux-setup {sub} --help")
                    report.append(f"line {number} {capability}: linux-setup {sub} {words[0]}")
                continue
            sub = words[0]
            if not re.search(rf"\b{re.escape(sub)}\b", top):
                problems.append(f"line {number}: subcommand {sub} not in linux-setup --help")
                continue
            named.append(sub)
            src, text = helptext(sub)
            if src != 0:
                problems.append(f"line {number}: linux-setup {sub} --help exited with {src}")
            for w in words[1:]:
                w = w.strip("[]<>")
                if not w or w == "id" or w == "…" or PLACEHOLDER.fullmatch(w):
                    continue
                if SETTING_KEY.fullmatch(w):
                    # A setting's key (`config set profile.default P`): the
                    # CLI knows it when `config get` answers for it.
                    got = subprocess.run([args.cli, "config", "get", w], capture_output=True, text=True)
                    if got.returncode != 0:
                        problems.append(f"line {number}: linux-setup config get {w} exited with "
                                        f"{got.returncode}: {got.stderr.strip()}")
                    continue
                if w not in text:
                    problems.append(f"line {number}: {w} not in linux-setup {sub} --help")
            report.append(f"line {number} {capability}: linux-setup {code}")
    for line in report:
        sys.stdout.write(line + "\n")
    sys.stdout.write(f"cells that say the interface offers none: {len(none_cells)}\n")
    for line in none_cells:
        sys.stdout.write(f"  {line}\n")
    for p in problems:
        sys.stderr.write(f"problem: {p}\n")
    if args.none_count_file:
        Path(args.none_count_file).write_text(f"{len(none_cells)}\n", encoding="utf-8")
    return 1 if problems else 0


def matrix_tui_entries(page):
    """The menu entries the TUI column names: the first word of a cell, or
    the word after "none;" ("none; apply installs ..." names apply)."""
    entries = []
    for _number, _cap, _cli, _gui, tui in matrix_rows(page):
        cell = tui.strip()
        if cell.startswith(DASH) or cell.startswith("-"):
            continue
        m = re.match(r"none;\s*(\w[\w-]*)", cell) or re.match(r"(\w[\w-]*)", cell)
        if m and m.group(1) != "none":
            entries.append(m.group(1))
    return entries


def matrix_gui_controls(page):
    """The controls the GUI column names: the items of a cell, without what
    is said in parentheses and without the words that say where they are."""
    controls = []
    for _number, _cap, _cli, gui, _tui in matrix_rows(page):
        # What stands in parentheses says more about an item, and may hold
        # commas of its own; what follows a colon says what the control
        # before it holds ("Settings dialog: Default profile (desktop,
        # server, minimal), used by ..."): matrix_gui_dialog_fields reads it.
        cell = re.sub(r"\([^)]*\)", "", gui).split(":", 1)[0]
        for item in cell.split(","):
            name = item.strip()
            name = re.sub(r"\s+(browser|dialog|per finding)$", "", name)
            if not name or name.startswith(DASH):
                continue
            controls.append(name)
    return controls


def matrix_gui_dialog_fields(page):
    """What the GUI column says a dialog holds: "control<TAB>field" for a
    cell "Settings dialog: Default profile (...), used by ..."."""
    fields = []
    for _number, _cap, _cli, gui, _tui in matrix_rows(page):
        cell = re.sub(r"\([^)]*\)", "", gui)
        if ":" not in cell:
            continue
        control, rest = cell.split(":", 1)
        control = re.sub(r"\s+(browser|dialog|per finding)$", "", control.strip())
        field = rest.split(",", 1)[0].strip()
        if control and field:
            fields.append(f"{control}\t{field}")
    return fields


def cmd_matrix_entries(args):
    """Print the TUI entries, the GUI controls or the fields of the GUI's
    dialogs that the matrix names, one per line."""
    items = {"tui": matrix_tui_entries, "gui": matrix_gui_controls,
             "gui-fields": matrix_gui_dialog_fields}[args.column](args.page)
    for item in items:
        sys.stdout.write(item + "\n")
    return 0 if items else 1


def cmd_quickstart_commands(args):
    """Every command of a code block of the page, in the page's order.

    With --section, only the code blocks below the "## " heading that
    contains that text (for example "Step 1" or "make targets"). A trailing
    comment (two spaces or more, then "#") is not part of the command. One
    command per line; exit 1 when there is none.
    """
    inside = False
    heading = ""
    found = 0
    with open(args.page, encoding="utf-8") as f:
        for raw in f:
            line = raw.rstrip("\n")
            if line.startswith("```"):
                inside = not inside
                continue
            if not inside:
                if line.startswith("## "):
                    heading = line
                continue
            if args.section and args.section not in heading:
                continue
            command = re.sub(r"\s{2,}#.*$", "", line).strip()
            if command and not command.startswith("#"):
                sys.stdout.write(command + "\n")
                found += 1
    return 0 if found else 1


# --- TUI (AC-4.15) -----------------------------------------------------------

# Key presses that reach every entry of the TUI's menu (18 entries on
# develop fcb2be4, 20 with #234), down and then up again; more than the
# menu has, checked against the menu read from the script.
MENU_KEYS = 40


def tui_menu_tags(script):
    """The tags of the TUI's main menu, in the script's order.

    Read from the whiptail call of the menu loop in scripts/linux-setup-ui.sh
    (the block from --menu "Select an action:" to its redirections), one tag
    per line that starts with a quoted lowercase tag and its quoted text.
    """
    text = Path(script).read_text(encoding="utf-8")
    block = re.search(r'--menu "Select an action:".*?3>&1 1>&2 2>&3', text, re.S)
    if block is None:
        return []
    return re.findall(r'^\s+"([a-z][a-z-]*)"\s+"', block.group(0), re.M)


ANSI = re.compile(r"\x1b(\[[0-9;?]*[ -/]*[@-~]|\][^\x07]*\x07|[()][0-9A-Za-z]|[=>78])")


def cmd_tui(args):
    """Drive the TUI through a pseudo terminal: read the menu, run verify, quit."""
    import fcntl
    import pty
    import select
    import struct
    import subprocess
    import termios

    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
    env = dict(os.environ, TERM="xterm", LINES="50", COLUMNS="160")
    proc = subprocess.Popen(
        ["bash", "scripts/linux-setup-ui.sh"], cwd=str(REPO_ROOT), stdin=slave, stdout=slave,
        stderr=slave, env=env, start_new_session=True,
    )
    os.close(slave)
    screen = []
    transcript = open(args.transcript, "w", encoding="utf-8")

    def read_for(seconds):
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([master], [], [], 0.2)
            if r:
                try:
                    data = os.read(master, 65536)
                except OSError:
                    return
                text = data.decode("utf-8", "replace")
                transcript.write(text)
                screen.append(ANSI.sub(" ", text))
            elif proc.poll() is not None:
                return

    def wait_for(pattern, seconds):
        end = time.time() + seconds
        while time.time() < end:
            if re.search(pattern, "".join(screen)):
                return True
            read_for(0.5)
            if proc.poll() is not None and not re.search(pattern, "".join(screen)):
                return False
        return False

    def drawn(tag, text):
        # The tag as a word of its own: summary is not found in
        # verify-summary, nor audit in audit-quick.
        return bool(re.search(rf"(?<![\w-]){re.escape(tag)}(?![\w-])", text))

    result = {"menu": False, "prompt": False, "entries": {}, "menu_tags": [], "tags_not_drawn": [],
              "verify_index": None, "verify_confirm": False, "verify_done": False, "exit": None}
    tags = tui_menu_tags(REPO_ROOT / "scripts" / "linux-setup-ui.sh")
    result["menu_tags"] = tags
    # The menu is up when its title and its first tag are drawn. Whether
    # its prompt ("Select an action:") is drawn as well is recorded on its
    # own: in run 51615111921 the box of 22 rows with a list of 15 drew no
    # row for it, while the box of 20 rows with a list of 12 of run
    # 51594919241 did.
    first = re.escape(tags[0]) if tags else "verify"
    result["menu"] = wait_for(rf"linux-setup TUI(?s:.*)(?<![\w-]){first}(?![\w-])", 30)
    read_for(1.0)
    result["prompt"] = bool(re.search(r"Select an action", "".join(screen)))
    # The menu shows as many entries as its list height and scrolls the
    # others into view: move down past the last entry, reading what is
    # drawn, then back up to the first. The keys are xterm's cursor keys in
    # application mode (terminfo kcud1 and kcuu1 of xterm). That the list
    # stops at either end instead of wrapping is assumed; the question
    # verify asks next shows whether verify was selected.
    for _ in range(MENU_KEYS):
        os.write(master, b"\x1bOB")
        read_for(0.2)
    for _ in range(MENU_KEYS):
        os.write(master, b"\x1bOA")
        read_for(0.2)
    # Read after both passes. When the list scrolls by a row, the terminal
    # library writes only the cells that differ from the entry that stood
    # there: restore came as "estore" where rollback had stood (run
    # 51751534365). On the way back up each entry of the lower part is
    # selected in its row, which writes the row anew with the whole tag.
    menu = "".join(screen)
    for entry in args.entry:
        result["entries"][entry] = drawn(entry, menu)
    result["tags_not_drawn"] = [t for t in tags if not drawn(t, menu)]
    # verify is selected by its tag: its place in the script's menu is the
    # number of Down presses from the first entry.
    if "verify" in tags and len(tags) < MENU_KEYS:
        result["verify_index"] = tags.index("verify")
        for _ in range(result["verify_index"]):
            os.write(master, b"\x1bOB")
            read_for(0.2)
    screen.clear()
    os.write(master, b"\r")
    result["verify_confirm"] = wait_for(r"Run verify-security-json\.sh now", 20)
    screen.clear()
    os.write(master, b"\r")
    # The verification ends in a message box with its output.
    result["verify_done"] = wait_for(r"<\s*Ok\s*>", 600)
    read_for(1.0)
    screen.clear()
    os.write(master, b"\r")
    wait_for(r"linux-setup TUI", 30)
    read_for(1.0)
    os.write(master, b"\x1b")
    try:
        result["exit"] = proc.wait(timeout=30)
    except subprocess.TimeoutExpired:
        proc.kill()
        result["exit"] = "killed after 30 s"
    transcript.close()
    json.dump(result, sys.stdout, indent=2)
    sys.stdout.write("\n")
    return 0


# --- GUI (AC-4.10 to AC-4.14) ------------------------------------------------

WINDOW_TITLE = "Linux Setup \u2013 Security Dashboard"


def cmd_gui(args):
    """Start the GUI as its entry point does and drive it through its own Qt objects.

    gui.app.main() runs unchanged. When it sets its asyncio event loop, a
    Qt timer is started that drives the window: it finds widgets by their
    class, title and text, clicks with QAbstractButton.click() and answers
    modal dialogs, all from Qt timer callbacks, so that a modal dialog's own
    event loop never waits for the driver. The outcome goes to --out as JSON.

    The scenarios: basic saves a value in Settings (AC-4.13), consent
    declines the consent of Apply All Safe Fixes (AC-4.12; its preview needs
    the read authorization since #213), authorized runs a quick audit
    (AC-4.14). Each reads the window on start (AC-4.10, AC-4.11).
    """
    import asyncio

    from PySide6 import QtCore, QtWidgets

    import gui.app
    import traceback

    out = {"scenario": args.scenario, "steps": [], "errors": [], "message_boxes": []}
    state = {"step": "wait_window", "since": time.time(), "window": None}
    started = time.time()

    def note(text):
        out["steps"].append(f"{time.time() - started:6.1f}s {text}")

    def later(call, what, *keep):
        # Run call from the event loop, as a click of the user arrives. What
        # it raises is recorded under its name here: an error that leaves a
        # Qt callback unhandled surfaces at some later Qt call, without a
        # word about where it came from (run 51751534365, AC-4.14: "Error
        # calling Python override of QObject::timerEvent(): Internal C++
        # object (QPushButton) already deleted").
        # keep holds the Python objects the call's own object was read from
        # (the dialog of a button) until the call has run. A box that Qt
        # creates itself (QMessageBox.question) has a Python object only
        # while the tick holds one; the assumption here, which the next run
        # shows right or wrong, is that the button read from it stops being
        # usable from Python when that object goes.
        def run():
            try:
                call()
            except Exception as e:
                out["errors"].append(f"{what}: {type(e).__name__}: {e}")
            del keep_alive[:]

        keep_alive = list(keep)
        QtCore.QTimer.singleShot(0, run)

    def window():
        for w in QtWidgets.QApplication.topLevelWidgets():
            if w.isVisible() and w.windowTitle() == WINDOW_TITLE:
                return w
        return None

    def button(parent, text):
        for b in parent.findChildren(QtWidgets.QAbstractButton):
            if b.text().replace("&", "") == text:
                return b
        return None

    def status_text(w):
        # The texts of the window's labels, the status line among them.
        return " | ".join(lb.text() for lb in w.findChildren(QtWidgets.QLabel) if lb.text())

    def finish():
        if state["window"] is not None:
            state["window"].close()
        for w in QtWidgets.QApplication.topLevelWidgets():
            w.close()
        Path(args.out).write_text(json.dumps(out, indent=2), encoding="utf-8")
        timer.stop()

    def go(step):
        state["step"] = step
        state["since"] = time.time()
        note(f"step {step}")

    def elapsed():
        return time.time() - state["since"]

    # Each scenario is a list of independent blocks, named by their first
    # step. A block that fails records its error and the next block still
    # runs, so one failure does not hide the outcome of another criterion.
    blocks = {"basic": ["settings_click"],
              "consent": ["consent_click"],
              "authorized": ["audit_click"]}[args.scenario]

    def next_block():
        if blocks:
            go(blocks.pop(0))
        else:
            finish()

    def click_when_enabled(text):
        # The window disables its run buttons while a call is pending; wait
        # for the button to be enabled before clicking it.
        b = button(state["window"], text)
        if b is None:
            out["errors"].append(f"no button {text}")
            next_block()
            return False
        if not b.isEnabled():
            if elapsed() > 60:
                out["errors"].append(f"button {text} still disabled after 60 s")
                next_block()
            return False
        later(b.click, f"click on {text}")
        return True

    def tick():
        try:
            _tick()
        except Exception as e:  # recorded, then the run ends
            out["errors"].append(f"{type(e).__name__}: {e}")
            out["traceback"] = traceback.format_exc()
            finish()

    def _tick():
        if time.time() - started > args.timeout:
            out["errors"].append(f"timeout in step {state['step']}")
            finish()
            return
        modal = QtWidgets.QApplication.activeModalWidget()
        step = state["step"]
        # A message box nobody expects: record its text, close it with OK.
        # The read-only preview is expected in its own step.
        if isinstance(modal, QtWidgets.QMessageBox) and step not in ("wait_confirm", "wait_readonly"):
            out["message_boxes"].append(f"{modal.windowTitle()}: {modal.text()}")
            ok = modal.button(QtWidgets.QMessageBox.StandardButton.Ok)
            if ok is not None:
                later(ok.click, "OK of a message box", modal)
            else:
                later(modal.reject, "reject of a dialog")
            return
        if step == "wait_window":
            w = window()
            if w is None:
                if elapsed() > 60:
                    out["errors"].append("no main window within 60 s")
                    finish()
                return
            state["window"] = w
            out["window_title"] = w.windowTitle()
            out["window_class"] = type(w).__name__
            go("settle")
        elif step == "settle":
            # load_latest runs on start; its outcome is the status line.
            if elapsed() < args.settle:
                return
            w = state["window"]
            out["status_on_start"] = status_text(w)
            out["buttons"] = sorted({b.text() for b in w.findChildren(QtWidgets.QPushButton)})
            next_block()
        elif step == "consent_click":
            if not click_when_enabled("Apply All Safe Fixes"):
                return
            go("wait_consent")
        elif step == "wait_consent":
            if isinstance(modal, QtWidgets.QDialog) and modal.windowTitle() == "Confirm system changes":
                out["consent_dialog"] = True
                out["consent_text"] = " | ".join(
                    t.toPlainText()[:300] for t in modal.findChildren(QtWidgets.QPlainTextEdit))
                cancel = None
                for box in modal.findChildren(QtWidgets.QDialogButtonBox):
                    cancel = box.button(QtWidgets.QDialogButtonBox.StandardButton.Cancel)
                if cancel is None:
                    out["errors"].append("consent dialog without Cancel")
                    next_block()
                    return
                later(cancel.click, "Cancel of the consent dialog", modal, box)
                go("wait_cancelled")
            elif elapsed() > 120:
                out["errors"].append("no consent dialog within 120 s; status: " + status_text(state["window"]))
                next_block()
        elif step == "wait_cancelled":
            text = status_text(state["window"])
            if "nothing was changed" in text:
                out["status_after_decline"] = text
                next_block()
            elif elapsed() > 30:
                out["errors"].append("no cancel status within 30 s: " + text)
                next_block()
        elif step == "settings_click":
            if not click_when_enabled("Settings"):
                return
            go("wait_settings")
        elif step == "wait_settings":
            if isinstance(modal, QtWidgets.QDialog) and type(modal).__name__ == "SettingsDialog":
                if elapsed() < 3:
                    return  # let it load the system values (or fail to)
                spins = [s for s in modal.findChildren(QtWidgets.QSpinBox)
                         if s.minimum() == 5 and s.maximum() == 3600]
                if len(spins) != 1:
                    out["errors"].append(f"{len(spins)} refresh interval fields in Settings")
                    later(modal.reject, "reject of a dialog")
                    next_block()
                    return
                # The fields the dialog names, for what the matrix says it holds.
                out["settings_labels"] = sorted(
                    {lb.text() for lb in modal.findChildren(QtWidgets.QLabel) if lb.text()})
                spins[0].setValue(args.refresh)
                out["settings_set"] = args.refresh
                save = None
                for box in modal.findChildren(QtWidgets.QDialogButtonBox):
                    save = box.button(QtWidgets.QDialogButtonBox.StandardButton.Save)
                later(save.click, "Save of the Settings dialog", modal, box)
                go("wait_settings_closed")
            elif elapsed() > 30:
                out["errors"].append("no Settings dialog within 30 s")
                next_block()
        elif step == "wait_settings_closed":
            if modal is None or type(modal).__name__ != "SettingsDialog":
                out["settings_saved"] = True
                next_block()
            elif elapsed() > 30:
                out["errors"].append("Settings dialog still open after Save")
                next_block()
        elif step == "audit_click":
            out["status_before_audit"] = status_text(state["window"])
            if not click_when_enabled("Run Quick Audit"):
                return
            go("wait_readonly")
        elif step == "wait_readonly":
            # An action that changes nothing first shows what it runs and
            # asks, while the user setting consent.preview_readonly is on,
            # its default (gui/consent_logic.py): a question box titled as
            # the button. The default is the path a user gets: answer Yes.
            if isinstance(modal, QtWidgets.QMessageBox) and modal.windowTitle() == "Run Quick Audit":
                out["readonly_preview_title"] = modal.windowTitle()
                out["readonly_preview_text"] = modal.text()
                yes = modal.button(QtWidgets.QMessageBox.StandardButton.Yes)
                if yes is None:
                    out["errors"].append("read-only preview without Yes")
                    later(modal.reject, "reject of a dialog")
                    next_block()
                    return
                later(yes.click, "Yes of the read-only preview", modal)
                go("wait_audit")
            elif isinstance(modal, QtWidgets.QMessageBox):
                # Another box: recorded and closed as the catch-all does.
                out["message_boxes"].append(f"{modal.windowTitle()}: {modal.text()}")
                later(modal.reject, "reject of a dialog")
            elif elapsed() > 30:
                out["errors"].append("no read-only preview within 30 s; status: " + status_text(state["window"]))
                go("wait_audit")
        elif step == "wait_audit":
            text = status_text(state["window"])
            # Done when no label shows the hourglass of a pending action and
            # the button is enabled again (the window disables it meanwhile).
            b = button(state["window"], "Run Quick Audit")
            idle = b is None or b.isEnabled()
            if elapsed() > 3 and "\u23f3" not in text and idle:
                out["status_after_audit"] = text
                out["buttons_after_audit"] = sorted(
                    {b.text() for b in state["window"].findChildren(QtWidgets.QPushButton)})
                next_block()
            elif elapsed() > args.timeout:
                out["errors"].append("audit did not end")
                next_block()

    timer = QtCore.QTimer()
    timer.setInterval(100)
    timer.timeout.connect(tick)
    original = asyncio.set_event_loop

    def set_event_loop(loop):
        original(loop)
        if loop is not None and not timer.isActive():
            timer.start()
            note("driver started")

    asyncio.set_event_loop = set_event_loop
    try:
        gui.app.main()
    finally:
        asyncio.set_event_loop = original
    if not Path(args.out).exists():
        out["errors"].append("the GUI ended before the driver finished")
        Path(args.out).write_text(json.dumps(out, indent=2), encoding="utf-8")
    return 0


# --- polkit (AC-4.14) --------------------------------------------------------


def cmd_polkit_rule(args):
    """A polkit rules file that lets one user use the actions of a policy file.

    The action ids are read from the installed policy file, not written
    out. The file is written where --out says (under RUNNER_TEMP); the
    case installs it.
    """
    import xml.etree.ElementTree as ET

    ids = [a.get("id") for a in ET.parse(args.policy).getroot().iter("action") if a.get("id")]
    if not ids:
        sys.stderr.write(f"no action in {args.policy}\n")
        return 1
    rule = (
        "// Written by the acceptance run (tests/acceptance/drive.py); never in the repository.\n"
        "polkit.addRule(function(action, subject) {\n"
        f"    var ids = {json.dumps(ids)};\n"
        f"    if (ids.indexOf(action.id) >= 0 && subject.user == {json.dumps(args.user)}) {{\n"
        "        return polkit.Result.YES;\n"
        "    }\n"
        "});\n"
    )
    Path(args.out).write_text(rule, encoding="utf-8")
    sys.stdout.write("\n".join(ids) + "\n")
    return 0


# --- step summary ------------------------------------------------------------

TAP_LINE = re.compile(r"^(not ok|ok) \d+ (.*?)(?: # (skip|SKIP)\b.*)?$")
CRITERION = re.compile(r"^(AC-\d+\.\d+)\b")


def cmd_summary(args):
    """Write the result table of this job: one line per criterion id."""
    results = {}
    order = []
    others = []
    for tap in sorted(glob.glob(str(ACC_DIR / "tap" / "*.tap"))):
        with open(tap, encoding="utf-8", errors="replace") as f:
            for line in f:
                m = TAP_LINE.match(line.rstrip("\n"))
                if not m:
                    continue
                passed = m.group(1) == "ok" and m.group(3) is None
                name = m.group(2)
                c = CRITERION.match(name)
                if not c:
                    others.append((name, passed))
                    continue
                cid = c.group(1)
                if cid not in results:
                    results[cid] = [0, 0]
                    order.append(cid)
                results[cid][0 if passed else 1] += 1
    lines = [f"## Acceptance: {args.job}", ""]
    lines.append(
        f"Runner image: {os.environ.get('ImageOS', '?')} {os.environ.get('ImageVersion', '?')}, "
        f"profile {os.environ.get('ACCEPTANCE_PROFILE', 'desktop')}"
    )
    lines.append("")
    lines.append("| Criterion | Result | Cases passed | Cases failed |")
    lines.append("|-----------|--------|--------------|--------------|")

    def key(cid):
        return tuple(int(x) for x in cid[3:].split("."))

    for cid in sorted(order, key=key):
        ok, bad = results[cid]
        verdict = "passed" if bad == 0 and ok > 0 else "failed"
        lines.append(f"| {cid} | {verdict} | {ok} | {bad} |")
    if others:
        lines.append("")
        lines.append("Other steps of the run (facts and preparation, no criterion):")
        lines.append("")
        for name, passed in others:
            lines.append(f"- {'passed' if passed else 'failed'}: {name}")
    notes = ACC_DIR / "notes.md"
    if notes.exists():
        lines.append("")
        lines.append("### Measurements and facts (no assertion)")
        lines.append("")
        lines.append(notes.read_text(encoding="utf-8", errors="replace"))
    text = "\n".join(lines) + "\n"
    target = os.environ.get("GITHUB_STEP_SUMMARY")
    if target:
        with open(target, "a", encoding="utf-8") as f:
            f.write(text)
    sys.stdout.write(text)
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog="drive.py")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("proc-watch")
    p.add_argument("--out", required=True)
    p.add_argument("--stop", required=True)
    p.add_argument("--interval", type=float, default=0.05)
    p.set_defaults(func=cmd_proc_watch)

    p = sub.add_parser("proc-find")
    p.add_argument("--file", required=True)
    p.add_argument("--program", required=True)
    p.add_argument("--arg", action="append", default=[])
    p.add_argument("--cgroup")
    p.add_argument("--not-cgroup")
    p.set_defaults(func=cmd_proc_find)

    p = sub.add_parser("proc-cgroup")
    p.add_argument("--file", required=True)
    p.add_argument("--contains", required=True)
    p.set_defaults(func=cmd_proc_cgroup)

    p = sub.add_parser("check-units")
    p.add_argument("--repo", required=True)
    p.add_argument("--tree", default="/usr/local/lib/linux-setup")
    p.add_argument("--unit", action="append", required=True)
    p.set_defaults(func=cmd_check_units)

    p = sub.add_parser("matrix")
    p.add_argument("--cli", required=True)
    p.add_argument("--page", default=str(REPO_ROOT / "docs" / "wiki" / "CLI-&-Script-Reference.md"))
    p.add_argument("--none-count-file")
    p.set_defaults(func=cmd_matrix)

    p = sub.add_parser("matrix-entries")
    p.add_argument("--column", choices=["tui", "gui", "gui-fields"], required=True)
    p.add_argument("--page", default=str(REPO_ROOT / "docs" / "wiki" / "CLI-&-Script-Reference.md"))
    p.set_defaults(func=cmd_matrix_entries)

    p = sub.add_parser("quickstart-commands")
    p.add_argument("--page", default=str(REPO_ROOT / "docs" / "wiki" / "Quick-Start.md"))
    p.add_argument("--section")
    p.set_defaults(func=cmd_quickstart_commands)

    p = sub.add_parser("tui")
    p.add_argument("--entry", action="append", default=[])
    p.add_argument("--transcript", required=True)
    p.set_defaults(func=cmd_tui)

    p = sub.add_parser("gui")
    p.add_argument("--scenario", choices=["basic", "consent", "authorized"], required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--timeout", type=float, default=300)
    p.add_argument("--settle", type=float, default=5)
    p.add_argument("--refresh", type=int, default=137)
    p.set_defaults(func=cmd_gui)

    p = sub.add_parser("polkit-rule")
    p.add_argument("--policy", required=True)
    p.add_argument("--user", required=True)
    p.add_argument("--out", required=True)
    p.set_defaults(func=cmd_polkit_rule)

    p = sub.add_parser("aide-trees")
    p.add_argument("--conf", default="/etc/aide/aide.conf")
    p.set_defaults(func=cmd_aide_trees)

    p = sub.add_parser("summary")
    p.add_argument("--job", required=True)
    p.set_defaults(func=cmd_summary)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
