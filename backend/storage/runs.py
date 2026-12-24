"""The files of the runs of provision-security.sh in LOG_BASE (issue #146).

Each run has a log and a JSON named after its stamp:
provision-security_<stamp>.log and .json. The services reserve the stamp
of a run they start; a run started in a terminal names its files after
its own clock.
"""

import datetime
import json
import os
import re

LOG_BASE = "/var/log/linux-setup"

# The stamp in the names of a run's log and JSON, as provision-security.sh
# takes it from its clock (date +%F_%H%M%S) and from LS_RUN_STAMP.
RUN_STAMP_FORMAT = "%Y-%m-%d_%H%M%S"

RUN_JSON_RE = re.compile(r"^provision-security_(\d{4}-\d{2}-\d{2}_\d{6})\.json$")
RUN_JSON_LOOKBACK = 20   # newest run JSON files looked at, at most

# The most bytes of a run's log read_log_from returns at once (issue #221).
# It bounds one reply of the daemon's RunOutput: as JSON a byte that is no
# UTF-8 becomes "\ufffd", six characters, so a reply stays below 400 KiB.
# A caller that gets a full piece asks again at once, so the bound limits
# the size of a reply, not how fast the text reaches the caller.
LOG_PIECE_BYTES = 64 * 1024


def ensure_dir():
    os.makedirs(LOG_BASE, exist_ok=True)


def reserve_run():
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


def read_run_json(json_path):
    """(the run's JSON object, its findings) of a run that wrote json_path.

    ({}, []) when there is none or it cannot be read; the findings are []
    when the JSON has none or they are not a list.
    """
    findings: list = []
    run_json: dict = {}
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
    return run_json, findings


def read_log_tail(log_file):
    """The last 200 lines of a run's log, "" when it cannot be read."""
    try:
        with open(log_file, encoding="utf-8", errors="replace") as lf:
            return "".join(lf.readlines()[-200:])
    except OSError:
        return ""


def _character_end(data):
    """The length of the longest start of data that does not end inside a
    UTF-8 character; all of data when no character is cut (issue #221)."""
    end = len(data)
    for back in range(1, min(4, end) + 1):
        byte = data[end - back]
        if byte & 0xC0 == 0x80:
            continue  # a continuation byte: its character began further back
        if 0xC0 <= byte < 0xE0:
            size = 2
        elif 0xE0 <= byte < 0xF0:
            size = 3
        elif 0xF0 <= byte < 0xF8:
            size = 4
        else:
            size = 1
        return end if back >= size else (end - back) or end
    return end


def read_log_from(log_file, offset, ended=False, limit=LOG_PIECE_BYTES):
    """(text, next offset): a run's log from the byte offset on (issue #221).

    At most `limit` bytes are read. The text ends at the end of a line, so
    no character is cut: a log the script still writes may end in a line
    without its newline yet, which waits for the next call. A single line
    longer than the limit is cut at the limit, between two characters.
    Once the run has ended (ended=True) the log is complete and its last
    line comes also without a newline. Bytes that are no UTF-8 are
    replaced, as in read_log_tail.

    The next offset is the offset after the bytes the text was decoded
    from. An offset at or beyond the end, and a log that cannot be read,
    give ("", offset) and no error.
    """
    try:
        with open(log_file, "rb") as lf:
            lf.seek(offset)
            data = lf.read(limit)
    except (OSError, ValueError, OverflowError):
        return "", offset
    if not data:
        return "", offset
    if len(data) < limit and ended:
        taken = len(data)
    else:
        taken = data.rfind(b"\n") + 1
        if taken == 0:
            if len(data) < limit:
                return "", offset
            taken = _character_end(data)
    return data[:taken].decode("utf-8", errors="replace"), offset + taken


def parse_aware(value):
    """A timezone-aware datetime from an ISO string, None when it is not one."""
    try:
        parsed = datetime.datetime.fromisoformat(str(value))
    except (TypeError, ValueError):
        return None
    return parsed if parsed.tzinfo is not None else None


def newest_finished_run():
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
        finished = parse_aware(doc.get("finished"))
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
