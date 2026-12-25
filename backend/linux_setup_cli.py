#!/usr/bin/env python3
"""The unified CLI (issue #110).

Runs as the entry point linux-setup, as the module backend.linux_setup_cli
and as the file backend/linux_setup_cli.py of a checkout or the installed
tree.
"""

if __name__ == "__main__" and not __package__:
    # Started as a file: python put backend/ first on sys.path, not the tree
    # root, and the relative imports below need the package. Run the
    # package's module with the tree root on the path instead (PEP 366).
    import runpy
    import sys
    from pathlib import Path

    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    runpy.run_module("backend.linux_setup_cli", run_name="__main__", alter_sys=True)
    sys.exit()

import argparse, json, os, subprocess, sys
from pathlib import Path

from .storage import settings
from .core.texts import format_plan, format_applied, format_fix_plan
from .services import run_provision, get_latest, run_plan, run_aide_check
from .validation.names import check_profile_name

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "scripts"
PROCESSES_REPORT = os.path.expanduser("~/tmp/linux_setup_processes_report.json")
COMPLIANCE_REPORT = os.path.expanduser("~/tmp/linux_setup_compliance_report.json")

# What linux-setup aide says without root, and its JSON document holds.
AIDE_NEEDS_ROOT = ("aide needs root: AIDE reads its database and the files it checks "
                   "with the rights of the user who runs it; run it as root, with sudo. "
                   "Nothing was checked.")


def _print_report(path):
    """Print the report at path for --json: one JSON document on stdout."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError:
        print(json.dumps({"findings": [], "info": "no report yet"}))
        return
    try:
        json.loads(text)
    except json.JSONDecodeError:
        print(json.dumps({"findings": [], "error": f"the report {path} is not JSON"}))
        return
    print(text)


def _run_script(cmd, as_json):
    """Run a check script; with --json its lines for a person go to stderr.

    With --json, standard output holds the one JSON document the CLI prints
    after the script, so the script's own standard output goes to standard
    error. Without --json it goes to standard output, as before.
    """
    if as_json:
        return subprocess.run(cmd, stdout=sys.stderr)
    return subprocess.run(cmd)


def _summarize(doc):
    """The summary of a report: how many findings, then up to 20 of them
    with their severity and title."""
    findings = doc.get("findings", [])
    print(f"Findings: {len(findings)}")
    for f_ in findings[:20]:
        print(f"  [{f_.get('severity', '?').upper()}] {f_.get('title', '?')}")


def _summarize_report(path):
    try:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, json.JSONDecodeError):
        print("No report available yet.")
        return
    _summarize(doc)


def _aide(as_json):
    """The AIDE check (issue #78); returns the exit code.

    check-aide.sh runs as the daemon runs it for the GUI's AIDE Check:
    services.run_aide_check has it write its report to a file of its own
    (--json-out) and removes that file after reading it. The result is
    printed as processes prints its report: with --json the script's own
    output goes to standard error and standard output holds one JSON
    document, the report with the script's exit code (returncode);
    without --json the script's output and a summary go to standard
    output, and a run that left no report says why on standard error.

    It needs root, as audit and fix do: without root nothing runs and the
    exit code is 2, which check-aide.sh never gives. Otherwise the exit
    code is the script's: 0 no differences, 1 differences or a check that
    gave no result the script recognizes, 3 AIDE is not installed; 1 when
    the run gave none (the script is missing, or it ran out of time).
    """
    if os.geteuid() != 0:
        print(f"linux-setup {AIDE_NEEDS_ROOT}", file=sys.stderr)
        if as_json:
            print(json.dumps({"findings": [], "error": AIDE_NEEDS_ROOT}))
        return 2
    report = run_aide_check()
    output = report.pop("output", "")
    if output:
        print(output, end="" if output.endswith("\n") else "\n",
              file=sys.stderr if as_json else sys.stdout)
    if as_json:
        print(json.dumps(report, indent=2))
    elif report.get("error"):
        print(f"AIDE check: {report['error']}", file=sys.stderr)
    else:
        _summarize(report)
    return report.get("returncode", 1)


def _profile_name(value):
    """argparse type of --profile: a profile name (check_profile_name)."""
    try:
        return check_profile_name(value)
    except ValueError as e:
        raise argparse.ArgumentTypeError(str(e)) from None


def _confirm_before_apply(profile):
    """Preview + explicit consent on interactive terminals (issue #86).

    Consent needs a terminal on standard input: without one the run ends
    with exit code 2 before a plan is computed (_require_terminal); --yes
    skips the prompt in automation. A preview that failed goes to stderr
    and ends the run with exit code 1: nothing is asked about a plan that
    could not be shown, nothing is applied.
    """
    _require_terminal("harden")
    plan = run_plan(profile)
    if plan.get("error"):
        print(format_plan(plan), file=sys.stderr)
        sys.exit(1)
    print(format_plan(plan))
    print()
    answer = input("Apply these changes with root privileges? [y/N] ")
    if answer.strip().lower() not in ("y", "yes"):
        print("Cancelled — nothing was changed.")
        return False
    return True


def _confirm_fix(fix_id):
    """Fix-specific consent (issue #113): show what the fix does.

    Like harden, it needs a terminal on standard input or --yes.
    """
    _require_terminal("fix")
    print(format_fix_plan(fix_id))
    print()
    answer = input("Apply this fix with root privileges? [y/N] ")
    if answer.strip().lower() not in ("y", "yes"):
        print("Cancelled — nothing was changed.")
        return False
    return True


# The variable that hands the fix handler of provision-security.sh the
# consent text a person agreed to (fix_consent of the run that left the fix
# out). The handler applies the fix only when it is the text of its own
# answer of now.
FIX_CONSENT_ENV = "LS_SSH_FIX_CONSENT"


def _fix_with_consent(fix_id, meta):
    """A fix the handler left out for want of consent (fix_consent): ask on
    the terminal whether to apply it all the same, and run it once more with
    the text that was agreed to. Without a terminal nobody can agree, and
    --yes does not stand for this consent: the result stays as it is, its
    error says how to apply the fix deliberately. Returns the result to
    report."""
    text = meta.get("fix_consent")
    if not text or not sys.stdin.isatty():
        return meta
    print(f"Fix: {fix_id}\n\n{text}\n")
    answer = input("Apply this fix all the same? [y/N] ")
    if answer.strip().lower() not in ("y", "yes"):
        print("Cancelled: the fix stays left out, nothing was changed.")
        return meta
    _, meta = run_provision("fix", profile=fix_id, quick=False, extra_env={FIX_CONSENT_ENV: text})
    return meta


def _require_terminal(cmd):
    """End the run with exit code 2 when nobody can be asked.

    The consent prompt reads its answer from standard input. A pipe, cron
    or a systemd unit gives no terminal there, so nobody sees the preview
    and nobody agrees: such a run applies nothing unless --yes says so.
    """
    if not sys.stdin.isatty():
        print(f"linux-setup {cmd}: consent needs a terminal on standard input, or --yes; nothing was changed.",
              file=sys.stderr)
        sys.exit(2)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)

    a = sub.add_parser("audit");  a.add_argument("--profile", default="desktop", type=_profile_name); a.add_argument("--quick", action="store_true")
    h = sub.add_parser("harden"); h.add_argument("--profile", default="desktop", type=_profile_name); h.add_argument("--yes", action="store_true")
    f = sub.add_parser("fix");    f.add_argument("fix_id"); f.add_argument("--yes", action="store_true")
    pl = sub.add_parser("plan");  pl.add_argument("--profile", default="desktop", type=_profile_name); pl.add_argument("--json", action="store_true")

    sub.add_parser("latest")

    pr = sub.add_parser("processes"); pr.add_argument("--json", action="store_true")
    ai = sub.add_parser("aide"); ai.add_argument("--json", action="store_true")
    rb = sub.add_parser("rollback")
    rb.add_argument("action", choices=["list", "restore"])
    rb.add_argument("backup", nargs="?")
    rb.add_argument("target", nargs="?")
    co = sub.add_parser("compliance")
    co.add_argument("--profile", default="cis"); co.add_argument("--json", action="store_true")

    c = sub.add_parser("config")
    c.add_argument("action", choices=["list", "get", "set"])
    c.add_argument("key", nargs="?")
    c.add_argument("value", nargs="?")

    args = p.parse_args()
    if args.cmd == "processes":
        cmd = ["bash", str(SCRIPTS_DIR / "verify-processes.sh")]
        allowlist = REPO_ROOT / "security" / "config" / "process-allowlist"
        if allowlist.exists():
            cmd += ["--allowlist", str(allowlist)]
        proc = _run_script(cmd, args.json)
        if args.json:
            _print_report(PROCESSES_REPORT)
        else:
            _summarize_report(PROCESSES_REPORT)
        exit(proc.returncode)
    if args.cmd == "aide":
        sys.exit(_aide(args.json))
    if args.cmd == "rollback":
        cmd = ["bash", str(SCRIPTS_DIR / "rollback.sh")]
        if args.action == "list":
            cmd += ["--list"]
        else:
            if not args.backup or not args.target:
                print("rollback restore needs BACKUP and TARGET", file=sys.stderr)
                exit(2)
            cmd += ["--restore", args.backup, args.target]
        proc = subprocess.run(cmd)
        exit(proc.returncode)
    if args.cmd == "compliance":
        cmd = ["bash", str(SCRIPTS_DIR / "compliance-scan.sh"), "--profile", args.profile]
        proc = _run_script(cmd, args.json)
        if args.json:
            _print_report(COMPLIANCE_REPORT)
        else:
            _summarize_report(COMPLIANCE_REPORT)
        exit(proc.returncode)
    if args.cmd == "config":
        store = settings.user_store()
        if args.action == "list":
            for k, v in sorted(store.as_dict().items()):
                print(f"{k} = {json.dumps(v)}")
            return
        if not args.key:
            print("config get/set needs a key", file=sys.stderr)
            exit(2)
        if args.action == "get":
            try:
                print(json.dumps(store.get(args.key)))
            except KeyError as e:
                print(str(e), file=sys.stderr)
                exit(2)
            return
        # set: parse the value as JSON, fall back to a plain string
        if args.value is None:
            print("config set needs a value", file=sys.stderr)
            exit(2)
        try:
            value = json.loads(args.value)
        except json.JSONDecodeError:
            value = args.value
        try:
            store.set(args.key, value)
        except (KeyError, ValueError) as e:
            print(str(e), file=sys.stderr)
            exit(2)
        store.save()
        print(f"{args.key} = {json.dumps(store.get(args.key))}")
        return
    if args.cmd == "plan":
        plan = run_plan(args.profile)
        failed = bool(plan.get("error"))
        if args.json:
            print(json.dumps(plan, indent=2))
        else:
            print(format_plan(plan), file=sys.stderr if failed else sys.stdout)
        if failed:
            sys.exit(1)
        return
    if args.cmd == "audit":
        ok, meta = run_provision("audit", profile=args.profile, quick=args.quick)
    elif args.cmd == "harden":
        if not args.yes and not _confirm_before_apply(args.profile):
            return
        ok, meta = run_provision("harden", profile=args.profile)
    elif args.cmd == "fix":
        if not args.yes and not _confirm_fix(args.fix_id):
            return
        ok, meta = run_provision("fix", profile=args.fix_id, quick=False)
        meta = _fix_with_consent(args.fix_id, meta)
    else:
        print(json.dumps(get_latest(), indent=2)); return

    print(format_applied(meta))
    print()
    print(json.dumps(meta, indent=2))
    exit(0 if meta.get("ok") else 1)

if __name__ == "__main__":
    main()
