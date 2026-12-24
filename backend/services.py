#!/usr/bin/env python3
"""What the interfaces ask the backend to do (issue #146).

The functions run a script of the tree (provision-security.sh, a check,
rollback.sh) and return what it reports; run_provision and get_latest
keep and read the outcome through backend/storage. apply_system_setting
applies a system setting to the live system. The daemon and the CLI call
these functions; the scripts do the work.
"""

import datetime, json, os, pathlib, pwd, subprocess, tempfile

from .core.texts import format_run_report
from .storage import reports, runs, state
from .validation.names import backup_targets, check_profile_name, is_backup_name
from .validation.settings import MAIL_ADDRESS_ERROR, is_mail_address

FIX_NOT_REPORTED = "the script did not report the fix as applied"


def _ts():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()

def _ensure_dirs():
    runs.ensure_dir()
    reports.ensure_dir()
    state.ensure_dir()

def _report_path():
    """Mirror the report path provision-security.sh computes for $USER_HOME."""
    sudo_user = os.environ.get("SUDO_USER")
    if sudo_user and os.path.expanduser("~") == "/root":
        try:
            user_home = pwd.getpwnam(sudo_user).pw_dir
        except KeyError:
            user_home = "/root"
    else:
        user_home = os.path.expanduser("~")
    return os.path.join(user_home, "linux-setup-report", "latest.md")


def run_plan(profile: str = "desktop"):
    """Read-only preview of what harden would do (issue #86).

    Runs provision-security.sh plan (no root needed) and returns the
    parsed action plan. A profile that is not a profile name raises
    ValueError before anything runs (check_profile_name); otherwise this
    never raises, errors come back as {"error": ...}.
    """
    check_profile_name(profile)
    script = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "provision-security.sh"
    if not script.exists():
        return {"error": "provision-security.sh not found", "actions": []}
    fd, plan_path = tempfile.mkstemp(suffix=".json", prefix="linux-setup-plan-")
    os.close(fd)
    env = os.environ.copy()
    env["LS_PLAN_OUT"] = plan_path
    try:
        proc = subprocess.run(
            ["bash", str(script), "plan", "--profile", profile],
            env=env, capture_output=True, text=True, timeout=120,
        )
        if proc.returncode != 0:
            return {
                "error": f"plan failed (rc={proc.returncode})",
                "stderr": (proc.stderr or "")[-500:],
                "actions": [],
            }
        with open(plan_path, encoding="utf-8") as f:
            return json.load(f)
    except Exception as e:
        return {"error": str(e), "actions": []}
    finally:
        try:
            os.unlink(plan_path)
        except OSError:
            pass


def run_process_check():
    """Read-only process snapshot check (issues #58, #78).

    Runs verify-processes.sh and returns the parsed findings report.
    Never raises; errors come back as {"error": ...}.
    """
    repo = pathlib.Path(__file__).resolve().parents[1]
    script = repo / "scripts" / "verify-processes.sh"
    if not script.exists():
        return {"error": "verify-processes.sh not found", "findings": []}
    fd, report_path = tempfile.mkstemp(suffix=".json", prefix="linux-setup-proc-")
    os.close(fd)
    cmd = ["bash", str(script), "--json-out", report_path]
    allowlist = repo / "security" / "config" / "process-allowlist"
    if allowlist.exists():
        cmd += ["--allowlist", str(allowlist)]
    proc = None
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        with open(report_path, encoding="utf-8") as f:
            doc = json.load(f)
        doc["output"] = (proc.stdout or "")[-20000:]
        return doc
    except Exception as e:
        # Prefer the script's own stderr message over a JSON parse error
        # when the script failed without producing a report (issue #128).
        msg = str(e)
        if proc is not None and proc.returncode != 0 and (proc.stderr or "").strip():
            msg = proc.stderr.strip().splitlines()[-1]
        error = {"error": msg, "findings": []}
        if proc is not None:
            error["returncode"] = proc.returncode
            error["stderr"] = (proc.stderr or "")[-500:]
            error["output"] = (proc.stdout or "")[-20000:]
        return error
    finally:
        try:
            os.unlink(report_path)
        except OSError:
            pass


def _run_report_script(script_name, extra_args=()):
    """Run a read-only check script that writes a JSON report; return it."""
    repo = pathlib.Path(__file__).resolve().parents[1]
    script = repo / "scripts" / script_name
    if not script.exists():
        return {"error": f"{script_name} not found", "findings": []}
    fd, report_path = tempfile.mkstemp(suffix=".json", prefix="linux-setup-report-")
    os.close(fd)
    cmd = ["bash", str(script), "--json-out", report_path, *extra_args]
    proc = None
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
        with open(report_path, encoding="utf-8") as f:
            doc = json.load(f)
        doc["output"] = (proc.stdout or "")[-20000:]
        return doc
    except Exception as e:
        # Prefer the script's own stderr message over a JSON parse error
        # when the script failed without producing a report (issue #128).
        msg = str(e)
        if proc is not None and proc.returncode != 0 and (proc.stderr or "").strip():
            msg = proc.stderr.strip().splitlines()[-1]
        error = {"error": msg, "findings": []}
        if proc is not None:
            error["returncode"] = proc.returncode
            error["stderr"] = (proc.stderr or "")[-500:]
            error["output"] = (proc.stdout or "")[-20000:]
        return error
    finally:
        try:
            os.unlink(report_path)
        except OSError:
            pass


def run_aide_check():
    """Read-only AIDE integrity check (issues #75, #78)."""
    return _run_report_script("check-aide.sh")


def run_compliance_scan(profile="cis"):
    """Read-only OpenSCAP compliance scan (issues #76, #78)."""
    return _run_report_script("compliance-scan.sh", ["--profile", profile])


def _backed_up_files():
    """BACKED_UP_FILES of scripts/common.sh: the files rollback.sh
    restores, read from the script, the one place that lists them."""
    common = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "common.sh"
    proc = subprocess.run(
        ["bash", "-c", 'source "$1" && printf "%s\\n" "${BACKED_UP_FILES[@]}"', "_", str(common)],
        capture_output=True, text=True, timeout=60, check=True,
    )
    return [line for line in proc.stdout.splitlines() if line]


def list_backups():
    """List config backups (issue #78, decision E5).

    "backups": the names rollback.sh --list prints; a line that is no
    backup name, such as the script's message when there is no backup
    directory yet, is left out. "targets": for each backup of a file that
    rollback.sh restores, that file (backup_targets over BACKED_UP_FILES);
    a backup of no listed file has no entry. The GUI restores a backup onto
    its target and holds no list of its own.
    """
    repo = pathlib.Path(__file__).resolve().parents[1]
    script = repo / "scripts" / "rollback.sh"
    try:
        files = _backed_up_files()
        proc = subprocess.run(
            ["bash", str(script), "--list"], capture_output=True, text=True, timeout=60
        )
        names = [l for l in proc.stdout.splitlines() if l.strip() and is_backup_name(l)]
        return {"backups": names, "ok": proc.returncode == 0,
                "targets": backup_targets(names, files)}
    except Exception as e:
        return {"error": str(e), "backups": []}


def restore_backup(backup, target):
    """Restore a config backup (issue #78). Root-level: daemon guards it.

    rollback.sh decides what may be restored (a backup only onto the file
    it was taken from) and refuses the rest with exit code 2 and one line
    of reason; the result passes its exit code and output on.
    """
    repo = pathlib.Path(__file__).resolve().parents[1]
    script = repo / "scripts" / "rollback.sh"
    try:
        proc = subprocess.run(
            ["bash", str(script), "--restore", backup, target],
            capture_output=True, text=True, timeout=120,
        )
        return {
            "ok": proc.returncode == 0,
            "returncode": proc.returncode,
            "output": (proc.stdout or "") + (proc.stderr or ""),
        }
    except Exception as e:
        return {"ok": False, "error": str(e)}


def apply_system_setting(key, value):
    """Apply a system-level setting to the live system (issue #109).

    Path seams (env): LS_APT_PERIODIC_FILE, LS_SECURITY_ENV,
    LS_TIMER_OVERRIDE_DIR. process.allowlist / listeners.expected are
    consumed directly by verify-processes.sh from the settings store.
    """
    if key == "updates.auto":
        path = os.environ.get("LS_APT_PERIODIC_FILE", "/etc/apt/apt.conf.d/20auto-upgrades")
        v = "1" if value else "0"
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(f'APT::Periodic::Update-Package-Lists "{v}";\n')
            f.write(f'APT::Periodic::Unattended-Upgrade "{v}";\n')
    elif key == "mail.recipient":
        # security.env is sourced by root shells (etc/cron.daily/chkrootkit.sh):
        # only an empty value or one address is written, so the line is plain
        # data for the shell. The same line as set_mail_recipient in
        # scripts/common.sh writes.
        if value != "" and not is_mail_address(value):
            raise ValueError(f"mail.recipient {MAIL_ADDRESS_ERROR}")
        path = os.environ.get("LS_SECURITY_ENV", "/etc/linux-setup/security.env")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        lines = []
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                lines = f.read().splitlines()
        out, found = [], False
        for line in lines:
            if line.startswith("CHKROOTKIT_MAIL_TO="):
                out.append(f'CHKROOTKIT_MAIL_TO="{value}"')
                found = True
            else:
                out.append(line)
        if not found:
            out.append(f'CHKROOTKIT_MAIL_TO="{value}"')
        with open(path, "w", encoding="utf-8") as f:
            f.write("\n".join(out) + "\n")
    elif key == "timer.schedule":
        d = os.environ.get("LS_TIMER_OVERRIDE_DIR", "/etc/systemd/system/security-check.timer.d")
        override = os.path.join(d, "override.conf")
        if value == "weekly-sun-03:00":
            os.makedirs(d, exist_ok=True)
            with open(override, "w", encoding="utf-8") as f:
                f.write("[Timer]\nOnCalendar=\nOnCalendar=Sun *-*-* 03:00:00\n")
        else:
            try:
                os.unlink(override)
            except OSError:
                pass
        try:
            subprocess.run(["systemctl", "daemon-reload"], timeout=30, capture_output=True)
            subprocess.run(["systemctl", "try-restart", "security-check.timer"], timeout=30, capture_output=True)
        except Exception:
            pass
    # process.allowlist / listeners.expected: read live by verify-processes.sh


def run_provision(mode: str, profile: str = "", quick: bool=False, extra_env=None):
    """
    Calls scripts/provision-security.sh with proper flags.
    Returns (ok, meta_dict)

    In fix mode `profile` is the fix id. In every other mode it is a
    profile name, or "" for the script's default; anything else raises
    ValueError before anything runs (check_profile_name).
    """
    if mode != "fix" and profile:
        check_profile_name(profile)
    _ensure_dirs()

    script =pathlib.Path(__file__).resolve().parents[1] / "scripts" / "provision-security.sh"
    if not script.exists():
        return False, {"error": "provision-security.sh not found", "script": str(script)}

    # Build command
    cmd = [ "bash", str(script), mode ]
    if mode == "fix":
        # In fix mode `profile` holds the fix id. It goes to the script as
        # --fix only: passed as --profile as well, the script stops at its
        # profile check before it reaches the fix handler.
        if profile:
            cmd += ["--fix", profile]
    elif profile:
        cmd += ["--profile", profile]
    if quick and mode == "audit":
        cmd += ["--quick"]
    # Let the script know where to write JSON/report (optional, if you add flags)
    # cmd += ["--json", json_file, "--report", report_md]

    env = os.environ.copy()
    # Ensure locale & non-interactive
    env["LC_ALL"] = "C.UTF-8"
    env["DEBIAN_FRONTEND"] = "noninteractive"
    if extra_env:
        env.update(extra_env)

    # The script names the run's log and JSON after the stamp it is handed
    # here, so the JSON read below is that of this run and of no other. Set
    # after extra_env: no caller chooses it.
    stamp, lf, json_file = runs.reserve_run()
    log_file = lf.name
    env["LS_RUN_STAMP"] = stamp
    with lf:
        proc = subprocess.run(cmd, stdout=lf, stderr=subprocess.STDOUT, env=env,
                              timeout=int(os.environ.get("LS_PROVISION_TIMEOUT", "1800")))

    meta = {
        "mode": mode,
        "profile": profile or "default",
        "quick": quick,
        "ts": _ts(),
        "artifacts": {"log": log_file, "json": None, "report_md": None}
    }

    # A run that left no JSON has no findings and reports no fix as applied;
    # another run's JSON never stands in for it.
    if os.path.exists(json_file):
        meta["artifacts"]["json"] = json_file

    # Surface the run's findings so the GUI dashboard can show them.
    run_json, meta["findings"] = runs.read_run_json(meta["artifacts"]["json"])

    # Surface the run's shell output for the GUI log view (issue #128).
    meta["output"] = runs.read_log_tail(log_file)

    # Summarize success/failure
    meta["returncode"] = proc.returncode
    meta["ok"] = (proc.returncode == 0)

    # A fix counts as done only when the script says so. It exits 0 also
    # when the fix failed or the id is unknown, and records the outcome in
    # its run JSON (fix_applied, fix_note, fix_error).
    if mode == "fix":
        meta["fix_id"] = profile
        if proc.returncode != 0:
            applied = False
            problem = f"provision-security.sh failed (rc={proc.returncode})"
        else:
            applied = str(run_json.get("fix_applied", "")).lower() == "true"
            problem = None if applied else (
                run_json.get("fix_error") or FIX_NOT_REPORTED)
            if run_json.get("fix_note"):
                meta["fix_note"] = run_json["fix_note"]
        meta["fix_applied"] = applied
        meta["ok"] = applied
        if problem:
            meta["fix_error"] = problem
            meta["error"] = problem

    # Persist a lightweight state snapshot
    try:
        state.save_latest(meta)
    except Exception as e:
        meta["state_write_error"] = str(e)

    # Write the promised report_md so the GUI/dashboard can serve it.
    # provision-security.sh writes its own report under $USER_HOME, but the
    # canonical location promised by the backend is REPORT_DIR/latest.md.
    _ensure_dirs()
    report_md_path = reports.latest_report_path()
    try:
        reports.write_latest_report(format_run_report(meta, report_md_path))
        meta["artifacts"]["report_md"] = report_md_path
    except Exception as e:
        meta["report_md_write_error"] = str(e)

    return meta["ok"], meta


def get_latest():
    _ensure_dirs()
    result = {"ts": _ts(), "state": None}
    stored, error = state.read_latest()
    if error is not None:
        result["error"] = f"Failed to read state: {error}"
    elif stored is not None:
        result["state"] = stored

    # A run started outside the backend leaves only its run JSON. It wins
    # when it finished after the stored run (run_provision stores `ts` after
    # its script ended, in UTC with an offset like the script's `finished`).
    derived = runs.newest_finished_run()
    if derived is not None:
        finished = derived.pop("_finished")
        stored_ts = runs.parse_aware(stored.get("ts")) if isinstance(stored, dict) else None
        if stored is None or (stored_ts is not None and finished > stored_ts):
            result["state"] = derived
            result.pop("error", None)
            result.pop("info", None)
            return result

    if stored is None and "error" not in result:
        result["info"] = "No runs yet."
    return result
