"""The state of the last run through the backend (issue #146).

run_provision stores the outcome of each run in STATE_DIR/latest.json;
GetLatest reads it back.
"""

import json
import os

from .files import write_whole

STATE_DIR = "/var/lib/linux-setup/state"   # backend-owned


def ensure_dir():
    os.makedirs(STATE_DIR, exist_ok=True)


def latest_path():
    return os.path.join(STATE_DIR, "latest.json")


def save_latest(meta):
    """Store the outcome of a run whole; an error is the caller's to report."""
    write_whole(latest_path(), json.dumps(meta, indent=2))


def read_latest():
    """(stored state, None), (None, the error) or (None, None) without one."""
    path = latest_path()
    if not os.path.exists(path):
        return None, None
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f), None
    except Exception as e:
        return None, str(e)
