#!/usr/bin/env python3
import argparse, json, sys
from pathlib import Path

# gui/ lives at the repo root; make it importable when run as a script.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from linux_setup_backend import run_provision, get_latest, run_plan
from gui.consent import format_plan, format_applied
import settings


def _confirm_before_apply(profile):
    """Preview + explicit consent on interactive terminals (issue #86).

    Non-interactive runs (pipes, CI) proceed without prompting; use
    --yes to skip the prompt explicitly in automation.
    """
    if not sys.stdin.isatty():
        return True
    plan = run_plan(profile)
    print(format_plan(plan))
    print()
    answer = input("Apply these changes with root privileges? [y/N] ")
    if answer.strip().lower() not in ("y", "yes"):
        print("Cancelled — nothing was changed.")
        return False
    return True


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)

    a = sub.add_parser("audit");  a.add_argument("--profile", default="desktop"); a.add_argument("--quick", action="store_true")
    h = sub.add_parser("harden"); h.add_argument("--profile", default="desktop"); h.add_argument("--yes", action="store_true")
    f = sub.add_parser("fix");    f.add_argument("fix_id"); f.add_argument("--yes", action="store_true")
    pl = sub.add_parser("plan");  pl.add_argument("--profile", default="desktop"); pl.add_argument("--json", action="store_true")

    sub.add_parser("latest")

    c = sub.add_parser("config")
    c.add_argument("action", choices=["list", "get", "set"])
    c.add_argument("key", nargs="?")
    c.add_argument("value", nargs="?")

    args = p.parse_args()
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
        if args.json:
            print(json.dumps(plan, indent=2))
        else:
            print(format_plan(plan))
        return
    if args.cmd == "audit":
        ok, meta = run_provision("audit", profile=args.profile, quick=args.quick)
    elif args.cmd == "harden":
        if not args.yes and not _confirm_before_apply(args.profile):
            return
        ok, meta = run_provision("harden", profile=args.profile)
    elif args.cmd == "fix":
        if not args.yes and not _confirm_before_apply("desktop"):
            return
        ok, meta = run_provision("fix", profile=args.fix_id, quick=False)
    else:
        print(json.dumps(get_latest(), indent=2)); return

    print(format_applied(meta))
    print()
    print(json.dumps(meta, indent=2))
    exit(0 if meta.get("ok") else 1)

if __name__ == "__main__":
    main()
