"""The backend's report of the last run (issues #10, #146).

provision-security.sh writes its own report for the invoking user; the
backend keeps REPORT_DIR/latest.md, the location it promises in a run's
artifacts (report_md). The GUI opens it when the user has no report of
their own (issue #130).
"""

import os

from .files import write_whole

REPORT_DIR = "/var/lib/linux-setup/reports"   # backend-owned


def ensure_dir():
    os.makedirs(REPORT_DIR, exist_ok=True)


def latest_report_path():
    return os.path.join(REPORT_DIR, "latest.md")


def write_latest_report(text):
    """Store the report of the last run whole; an error is the caller's to report."""
    write_whole(latest_report_path(), text)
