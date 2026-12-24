#!/usr/bin/env python3
"""What the interfaces ask the backend to do (issue #146).

The functions run a script of the tree (provision-security.sh, a check,
rollback.sh) and return what it reports; run_provision and get_latest
keep and read the outcome through backend/storage. apply_system_setting
applies a system setting to the live system. The daemon and the CLI call
these functions; the scripts do the work.
"""

import contextvars, datetime, json, os, pathlib, pwd, selectors, subprocess, tempfile, time

from .core.texts import format_run_report
from .storage import files, reports, runs, state
from .validation.names import backup_targets, check_profile_name, is_backup_name
from .validation.settings import MAIL_ADDRESS_ERROR, is_mail_address

FIX_NOT_REPORTED = "the script did not report the fix as applied"

# Where the output of a script that a function below captures goes while the
# script runs (issue #221): the daemon sets it through feeding, to the write
# of the record its method RunOutput reads. Unset (the CLI and every other
# caller) the output is only captured, with subprocess.run, as before.
_output_sink = contextvars.ContextVar("output_sink", default=None)


def feeding(sink, fn, *args, **kwargs):
    """Call fn(*args, **kwargs) and hand the output of the scripts it runs to
    sink, a piece of bytes at a time as it arrives (issue #221).

    For the functions that capture a script's output: run_plan,
    run_process_check, run_aide_check, run_compliance_scan and
    restore_backup. What they return, and their timeouts, stay the same as
    without it.
    """
    token = _output_sink.set(sink)
    try:
        return fn(*args, **kwargs)
    finally:
        _output_sink.reset(token)


def _capture(cmd, timeout, **kwargs):
    """subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
    **kwargs); with a sink set by feeding, the output also goes to the sink
    while the script runs."""
    sink = _output_sink.get()
    if sink is None:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, **kwargs)
    return _run_feeding(cmd, timeout, sink, **kwargs)


def _run_feeding(cmd, timeout, sink, **kwargs):
    """What subprocess.run(cmd, capture_output=True, text=True,
    timeout=timeout, **kwargs) returns and raises, with each piece of stdout
    and stderr also handed to sink as it arrives (issue #221).

    The loop is the one subprocess.run runs on POSIX (Popen._communicate,
    Python 3.12): both pipes are read through a selector, at most 32 KiB at
    a time, until both are closed, then the script's end is waited for, all
    within the timeout. The bytes are decoded with the encoding and the
    errors of Popen's text mode, and their newlines translated, as
    communicate does. When the time is up, the script is killed and waited
    for, and TimeoutExpired raised, as subprocess.run does.
    """
    endtime = time.monotonic() + timeout
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, **kwargs) as proc:
        try:
            out, err = _pump(proc, endtime, timeout, sink)
            proc.wait(timeout=max(0.0, endtime - time.monotonic()))
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise
        except BaseException:
            proc.kill()
            raise
        stdout = _translated(out, proc.stdout)
        stderr = _translated(err, proc.stderr)
    return subprocess.CompletedProcess(proc.args, proc.returncode, stdout, stderr)


def _pump(proc, endtime, timeout, sink):
    """Read both pipes of proc until they are closed; return (stdout, stderr) as bytes."""
    pieces = {proc.stdout: [], proc.stderr: []}
    with selectors.DefaultSelector() as selector:
        for stream in pieces:
            selector.register(stream, selectors.EVENT_READ)
        while selector.get_map():
            left = endtime - time.monotonic()
            if left <= 0:
                raise subprocess.TimeoutExpired(proc.args, timeout)
            for key, _ in selector.select(left):
                data = os.read(key.fd, 32768)
                if not data:
                    selector.unregister(key.fileobj)
                    continue
                pieces[key.fileobj].append(data)
                sink(data)
    return b"".join(pieces[proc.stdout]), b"".join(pieces[proc.stderr])


def _translated(data, stream):
    """data as text, as Popen.communicate gives it for the text-mode stream."""
    return data.decode(stream.encoding, stream.errors).replace("\r\n", "\n").replace("\r", "\n")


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
        proc = _capture(["bash", str(script), "plan", "--profile", profile], 120, env=env)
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
        proc = _capture(cmd, 120)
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
    """Run a read-only check script that writes a JSON report; return it,
    with the script's output (output) and exit code (returncode) added."""
    repo = pathlib.Path(__file__).resolve().parents[1]
    script = repo / "scripts" / script_name
    if not script.exists():
        return {"error": f"{script_name} not found", "findings": []}
    fd, report_path = tempfile.mkstemp(suffix=".json", prefix="linux-setup-report-")
    os.close(fd)
    cmd = ["bash", str(script), "--json-out", report_path, *extra_args]
    proc = None
    try:
        proc = _capture(cmd, 600)
        with open(report_path, encoding="utf-8") as f:
            doc = json.load(f)
        doc["output"] = (proc.stdout or "")[-20000:]
        # The CLI's aide ends with it (check-aide.sh: 1 = differences).
        doc["returncode"] = proc.returncode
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
    """List config backups (issue #78).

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
        restorable = _backed_up_files()
        proc = subprocess.run(
            ["bash", str(script), "--list"], capture_output=True, text=True, timeout=60
        )
        names = [l for l in proc.stdout.splitlines() if l.strip() and is_backup_name(l)]
        return {"backups": names, "ok": proc.returncode == 0,
                "targets": backup_targets(names, restorable)}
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
        proc = _capture(["bash", str(script), "--restore", backup, target], 120)
        return {
            "ok": proc.returncode == 0,
            "returncode": proc.returncode,
            "output": (proc.stdout or "") + (proc.stderr or ""),
        }
    except Exception as e:
        return {"ok": False, "error": str(e)}


def setting_file(key):
    """The file apply_system_setting rewrites for the setting key, or None.

    Each one is in BACKED_UP_FILES (scripts/common.sh), so that rollback.sh
    restores the backup a change takes. Path seams (env):
    LS_APT_PERIODIC_FILE, LS_SECURITY_ENV, LS_TIMER_OVERRIDE_DIR.
    """
    if key == "updates.auto":
        return os.environ.get("LS_APT_PERIODIC_FILE", "/etc/apt/apt.conf.d/20auto-upgrades")
    if key == "mail.recipient":
        return os.environ.get("LS_SECURITY_ENV", "/etc/linux-setup/security.env")
    if key == "timer.schedule":
        directory = os.environ.get("LS_TIMER_OVERRIDE_DIR", "/etc/systemd/system/security-check.timer.d")
        return os.path.join(directory, "override.conf")
    return None


def _back_up(path, new_text):
    """Back up the file at path before a setting replaces it with new_text,
    or removes it (new_text None), by the scripts' own rule.

    The shell functions of scripts/common.sh run, so a backup gets the name,
    place and mode of one the scripts take, and the rule is stated once:
    backup_config_if_changed (a backup when the file exists and new_text
    differs from it; its step without the hand-over to sudo, since this
    process writes the file itself) and, before a removal, backup_config.
    A backup that fails raises OSError, and the caller writes nothing.
    """
    if not os.path.isfile(path):
        return
    if new_text is None:
        command = 'source "$1" && backup_config "$2" >/dev/null'
        stdin = None
    else:
        command = 'source "$1" && backup_config_if_changed_as_root "$2" /dev/stdin'
        stdin = new_text.encode("utf-8")
    common = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "common.sh"
    proc = subprocess.run(["bash", "-c", command, "_", str(common), path],
                          input=stdin, capture_output=True, timeout=60)
    if proc.returncode != 0:
        reason = proc.stderr.decode("utf-8", errors="replace").strip()[-300:]
        raise OSError(f"no backup of {path} could be taken, so it is left as it was: {reason}")


def _replace(path, text):
    """Put text at path after a backup of the file there (_back_up): whole
    (write_whole), with the owner and mode the file had; a new file gets
    them as open() gave them before."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    _back_up(path, text)
    files.write_whole(path, text, keep_owner_and_mode=True)


def apply_system_setting(key, value):
    """Apply a system-level setting to the live system (issue #109).

    The file a setting rewrites (setting_file) is backed up first when it
    exists and its content changes, as the scripts back up a file, and is
    then replaced whole. process.allowlist /
    listeners.expected are consumed directly by verify-processes.sh from
    the settings store.
    """
    path = setting_file(key)
    if key == "updates.auto":
        v = "1" if value else "0"
        _replace(path, f'APT::Periodic::Update-Package-Lists "{v}";\n'
                       f'APT::Periodic::Unattended-Upgrade "{v}";\n')
    elif key == "mail.recipient":
        # security.env is sourced by root shells (etc/cron.daily/chkrootkit.sh):
        # only an empty value or one address is written, so the line is plain
        # data for the shell. The same line as set_mail_recipient in
        # scripts/common.sh writes.
        if value != "" and not is_mail_address(value):
            raise ValueError(f"mail.recipient {MAIL_ADDRESS_ERROR}")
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
        _replace(path, "\n".join(out) + "\n")
    elif key == "timer.schedule":
        if value == "weekly-sun-03:00":
            _replace(path, "[Timer]\nOnCalendar=\nOnCalendar=Sun *-*-* 03:00:00\n")
        else:
            _back_up(path, None)
            try:
                os.unlink(path)
            except OSError:
                pass
        try:
            subprocess.run(["systemctl", "daemon-reload"], timeout=30, capture_output=True)
            subprocess.run(["systemctl", "try-restart", "security-check.timer"], timeout=30, capture_output=True)
        except Exception:
            pass
    # process.allowlist / listeners.expected: read live by verify-processes.sh


def run_provision(mode: str, profile: str = "", quick: bool=False, extra_env=None,
                  on_log=None):
    """
    Calls scripts/provision-security.sh with proper flags.
    Returns (ok, meta_dict)

    In fix mode `profile` is the fix id. In every other mode it is a
    profile name, or "" for the script's default; anything else raises
    ValueError before anything runs (check_profile_name).

    on_log, when given, is called with the path of the run's log once the
    log exists and before the script starts, so that the caller can read
    the output while the script writes it (the daemon's RunOutput, issue
    #221). It is called in the thread run_provision runs in.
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
        if on_log is not None:
            on_log(log_file)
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
            # A fix left out for want of consent (the SSH password fix when
            # key login over SSH is not confirmed) names the text a person
            # agrees to before it is applied all the same.
            consent_text = run_json.get("fix_consent")
            if not applied and isinstance(consent_text, str) and consent_text:
                meta["fix_consent"] = consent_text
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
