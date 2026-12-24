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
    """(pid, ppid, starttime, argv) of every process with a command line."""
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
        # Fields after the command name in parentheses start with field 3
        # (state); ppid is field 4, starttime field 22 (proc(5)).
        rest = stat.rsplit(b")", 1)[1].split()
        ppid = rest[1].decode()
        start = rest[19].decode()
        argv = [a.decode("utf-8", "replace") for a in cmdline.rstrip(b"\0").split(b"\0")]
        yield entry.name, ppid, start, argv


def cmd_proc_watch(args):
    """Sample the process table until the stop file exists.

    Writes one line per process and command line seen for the first time:
    wall clock, pid, ppid, argv joined by single spaces. A process that
    execs keeps its pid and start time and gets a line per command line.
    """
    seen = set()
    stop = Path(args.stop)
    with open(args.out, "w", encoding="utf-8") as out:
        while not stop.exists():
            for pid, ppid, start, argv in _proc_entries():
                key = (pid, start, tuple(argv))
                if key in seen:
                    continue
                seen.add(key)
                out.write(f"{time.time():.3f}\t{pid}\t{ppid}\t{' '.join(argv)}\n")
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
    """Print the lines of a proc-watch table whose program and arguments match."""
    with open(args.file, encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t", 3)
            if len(parts) != 4:
                continue
            program, rest = invocation(parts[3].split(" "))
            if program != args.program:
                continue
            if all(a in rest for a in args.arg):
                sys.stdout.write(line)
    return 0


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
    p.set_defaults(func=cmd_proc_find)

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
