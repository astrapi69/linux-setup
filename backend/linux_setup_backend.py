#!/usr/bin/env python3
import json, os, glob, re, subprocess, datetime, pathlib, pwd, tempfile, errno, stat

from . import settings

LOG_BASE   = "/var/log/linux-setup"
REPORT_DIR = "/var/lib/linux-setup/reports"   # backend-owned
STATE_DIR  = "/var/lib/linux-setup/state"     # backend-owned
FIX_NOT_REPORTED = "the script did not report the fix as applied"
# Optional: per-user copies can be added later

# A profile is a name, never a path: 1 to 64 ASCII letters, digits, "_" and
# "-", the first a letter or digit. provision-security.sh reads
# security/profiles/<name>.conf of its own tree and refuses a name without
# that file. The same rule for the scripts: is_profile_name in
# scripts/common.sh.
PROFILE_NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}")
PROFILE_NAME_ERROR = "not a profile name; a profile is the name of a file in security/profiles"


def check_profile_name(profile):
    """Return profile when it is a profile name; raise ValueError otherwise.

    The message does not repeat the value.
    """
    if not isinstance(profile, str) or PROFILE_NAME_RE.fullmatch(profile) is None:
        raise ValueError(PROFILE_NAME_ERROR)
    return profile


def _ts():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()

def _ensure_dirs():
    for d in (LOG_BASE, REPORT_DIR, STATE_DIR):
        os.makedirs(d, exist_ok=True)

# The stamp in the names of a run's log and JSON, as provision-security.sh
# takes it from its clock (date +%F_%H%M%S) and from LS_RUN_STAMP.
RUN_STAMP_FORMAT = "%Y-%m-%d_%H%M%S"


def _reserve_run():
    """Choose the stamp of a new run; return it, its log open, and its JSON path.

    The stamp is the first second from now on for which neither
    provision-security_<stamp>.log nor .json exists in LOG_BASE, so a run
    never shares its files with another run, also when both start in the
    same second. The log is created with O_EXCL (open mode "x"): of two runs
    that choose at the same time only one gets a stamp, the other goes on
    to the next second.
    """
    second = datetime.datetime.now()
    while True:
        stamp = second.strftime(RUN_STAMP_FORMAT)
        json_file = os.path.join(LOG_BASE, f"provision-security_{stamp}.json")
        if not os.path.exists(json_file):
            try:
                log = open(os.path.join(LOG_BASE, f"provision-security_{stamp}.log"), "xb")
            except FileExistsError:
                pass
            else:
                return stamp, log, json_file
        second += datetime.timedelta(seconds=1)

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


def run_plan(profile: str = "desktop", extra_env=None):
    """Read-only preview of what harden would do (issue #86).

    Runs provision-security.sh plan (no root needed) and returns the
    parsed action plan. A profile that is not a profile name raises
    ValueError before anything runs (check_profile_name); otherwise this
    never raises, errors come back as {"error": ...}.

    extra_env is added to the plan's environment, as run_provision adds it
    to the run's: the daemon passes its caller as SUDO_USER, so that the
    plan asks whether that user can log in over SSH with a key, as the
    harden run it previews does.
    """
    check_profile_name(profile)
    script = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "provision-security.sh"
    if not script.exists():
        return {"error": "provision-security.sh not found", "actions": []}
    fd, plan_path = tempfile.mkstemp(suffix=".json", prefix="linux-setup-plan-")
    os.close(fd)
    env = os.environ.copy()
    if extra_env:
        env.update(extra_env)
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


def list_backups():
    """List config backups (issue #78)."""
    repo = pathlib.Path(__file__).resolve().parents[1]
    script = repo / "scripts" / "rollback.sh"
    try:
        proc = subprocess.run(
            ["bash", str(script), "--list"], capture_output=True, text=True, timeout=60
        )
        lines = [l for l in proc.stdout.splitlines() if l.strip()]
        return {"backups": lines, "ok": proc.returncode == 0}
    except Exception as e:
        return {"error": str(e), "backups": []}


def is_backup_name(name):
    """A backup is named as rollback.sh --list prints it.

    The name of a file directly in the backup directory: not empty, no "/",
    not "." or "..", not starting with "-". rollback.sh --restore takes the
    same names.
    """
    return (isinstance(name, str) and name not in ("", ".", "..")
            and "/" not in name and "\0" not in name and not name.startswith("-"))


def read_backup(name):
    """Read a config backup for inspection (issue #128). Root daemon only.

    Only a regular file directly in the backup directory is read, never a
    link: O_NOFOLLOW makes the open fail on a link (open(2), ELOOP), and
    O_NONBLOCK keeps a FIFO from holding the open until fstat says it is
    not a regular file (O_NONBLOCK has no effect on a regular file).
    """
    backup_dir = os.environ.get("LS_BACKUP_DIR", "/var/backups/linux-setup")
    if not is_backup_name(name):
        return {"error": "invalid backup name"}
    path = os.path.join(backup_dir, name)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as e:
        if e.errno == errno.ELOOP:
            return {"error": "the backup is a link, not a file"}
        return {"error": str(e)}
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return {"error": "the backup is not a regular file"}
        with open(fd, encoding="utf-8", errors="replace", closefd=False) as f:
            content = f.read(200000)
        return {"name": name, "path": path, "content": content}
    except OSError as e:
        return {"error": str(e)}
    finally:
        os.close(fd)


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
        if value != "" and not settings.is_mail_address(value):
            raise ValueError(f"mail.recipient {settings.MAIL_ADDRESS_ERROR}")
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
    report_md = _report_path()

    script = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "provision-security.sh"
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
    stamp, lf, json_file = _reserve_run()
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
    findings: list = []
    run_json: dict = {}
    json_path = meta["artifacts"]["json"]
    if json_path and os.path.exists(json_path):
        try:
            with open(json_path, encoding="utf-8") as jf:
                loaded = json.load(jf)
            if isinstance(loaded, dict):
                run_json = loaded
            findings = run_json.get("findings", [])
            if not isinstance(findings, list):
                findings = []
        except Exception:
            findings = []
    meta["findings"] = findings

    # Surface the run's shell output for the GUI log view (issue #128).
    try:
        with open(log_file, encoding="utf-8", errors="replace") as lf2:
            meta["output"] = "".join(lf2.readlines()[-200:])
    except OSError:
        meta["output"] = ""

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
    state_file = os.path.join(STATE_DIR, "latest.json")
    try:
        with open(state_file, "w", encoding="utf-8") as f:
            json.dump(meta, f, indent=2)
    except Exception as e:
        meta["state_write_error"] = str(e)

    # Write the promised report_md so the GUI/dashboard can serve it.
    # REPORT_DIR is defined at module level but was never used; provision-
    # security.sh writes its own report under $USER_HOME, but the canonical
    # location promised by the backend is REPORT_DIR/latest.md.
    _ensure_dirs()
    report_md_path = os.path.join(REPORT_DIR, "latest.md")
    try:
        ok_str = "ok" if meta["ok"] else f"failed (rc={meta['returncode']})"
        lines = [
            "# Linux-Setup Security Report",
            "",
            f"**Generated:** {meta['ts']}",
            f"**Mode:** {meta['mode']}",
            f"**Profile:** {meta['profile']}",
            f"**Quick:** {meta['quick']}",
            f"**Status:** {ok_str}",
            "",
            "## Artifacts",
            "",
            f"- Log: {meta['artifacts']['log']}",
            f"- JSON: {meta['artifacts']['json'] or 'n/a'}",
            f"- Report (this file): {report_md_path}",
            "",
            "## Findings",
            "",
        ]
        if meta["findings"]:
            for finding in meta["findings"]:
                lines.append(
                    f"- **[{finding.get('severity','?').upper()}]** "
                    f"{finding.get('title','?')} (`{finding.get('id','?')}`)"
                )
        else:
            lines.append("- No findings recorded.")
        lines.append("")
        with open(report_md_path, "w", encoding="utf-8") as rf:
            rf.write("\n".join(lines))
        meta["artifacts"]["report_md"] = report_md_path
    except Exception as e:
        meta["report_md_write_error"] = str(e)

    return meta["ok"], meta

RUN_JSON_RE = re.compile(r"^provision-security_(\d{4}-\d{2}-\d{2}_\d{6})\.json$")
RUN_JSON_LOOKBACK = 20   # newest run JSON files looked at, at most


def _parse_aware(value):
    """A timezone-aware datetime from an ISO string, None when it is not one."""
    try:
        parsed = datetime.datetime.fromisoformat(str(value))
    except (TypeError, ValueError):
        return None
    return parsed if parsed.tzinfo is not None else None


def _newest_finished_run():
    """State derived from the newest finished audit or harden run JSON.

    provision-security.sh writes `finished` as the last JSON write of a run,
    so a run started in a terminal (make audit, make harden, the TUI) is
    found here although it never went through run_provision. Files are
    ordered by the timestamp in their name, which the script writes, not by
    mtime. Fix runs and runs without `finished` are skipped, as is any file
    that cannot be read. Reading only; None when there is no such run.
    """
    try:
        names = [n for n in os.listdir(LOG_BASE) if RUN_JSON_RE.match(n)]
    except OSError:
        return None
    names.sort(key=lambda n: RUN_JSON_RE.match(n).group(1), reverse=True)
    for name in names[:RUN_JSON_LOOKBACK]:
        path = os.path.join(LOG_BASE, name)
        try:
            with open(path, encoding="utf-8") as f:
                doc = json.load(f)
        except (OSError, ValueError):
            continue
        if not isinstance(doc, dict) or doc.get("mode") not in ("audit", "harden"):
            continue
        finished = _parse_aware(doc.get("finished"))
        if finished is None:
            continue
        findings = doc.get("findings", [])
        if not isinstance(findings, list):
            continue
        # The script writes `finished` only after every earlier step
        # succeeded (set -e), so a run that has it ended with return code 0.
        # The key is absent from a finding-free run: none were appended.
        return {
            "mode": doc["mode"],
            "profile": doc.get("profile") or "default",
            "ts": doc["finished"],
            "findings": findings,
            "ok": True,
            "returncode": 0,
            "artifacts": {"json": path},
            "origin": "run-json",
            "_finished": finished,
        }
    return None


def get_latest():
    _ensure_dirs()
    latest_state = os.path.join(STATE_DIR, "latest.json")
    result = {"ts": _ts(), "state": None}
    stored = None
    if os.path.exists(latest_state):
        try:
            with open(latest_state, "r", encoding="utf-8") as f:
                stored = json.load(f)
            result["state"] = stored
        except Exception as e:
            result["error"] = f"Failed to read state: {e}"

    # A run started outside the backend leaves only its run JSON. It wins
    # when it finished after the stored run (run_provision stores `ts` after
    # its script ended, in UTC with an offset like the script's `finished`).
    derived = _newest_finished_run()
    if derived is not None:
        finished = derived.pop("_finished")
        stored_ts = _parse_aware(stored.get("ts")) if isinstance(stored, dict) else None
        if stored is None or (stored_ts is not None and finished > stored_ts):
            result["state"] = derived
            result.pop("error", None)
            result.pop("info", None)
            return result

    if stored is None and "error" not in result:
        result["info"] = "No runs yet."
    return result
