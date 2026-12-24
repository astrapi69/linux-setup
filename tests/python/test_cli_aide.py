"""linux-setup aide: the AIDE check from the CLI (roadmap #79, issue #78).

Pins of today's behaviour, before the CLI has the subcommand: argparse
refuses aide as a subcommand it does not know, and the AIDE report the
services return for the GUI's AIDE Check carries no exit code of the
script. The cases run the real check-aide.sh with a stand-in for aide
(AIDE_BIN, the script's test seam).
"""

import sys

from backend import linux_setup_cli as cli
from backend import services

DIFFERENCES = ("AIDE found differences between database and filesystem!!\n"
               "Added entries: 2\nRemoved entries: 0\nChanged entries: 1\n")


def _run(monkeypatch, argv):
    monkeypatch.setattr(sys, "argv", ["linux-setup"] + argv)
    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code


def _aide_says(monkeypatch, tmp_path, text):
    """A stand-in for aide that prints text and exits 1, as aide does after a check."""
    stand_in = tmp_path / "aide-stand-in"
    (tmp_path / "aide.out").write_text(text, encoding="utf-8")
    stand_in.write_text(f"#!/usr/bin/env bash\ncat -- '{tmp_path / 'aide.out'}'\nexit 1\n", encoding="utf-8")
    stand_in.chmod(0o755)
    monkeypatch.setenv("AIDE_BIN", str(stand_in))


def test_today_aide_is_not_a_subcommand_of_the_cli(monkeypatch, capsys):
    assert _run(monkeypatch, ["aide"]) == 2
    assert "invalid choice: 'aide'" in capsys.readouterr().err


def test_today_the_aide_report_of_the_services_carries_no_exit_code(monkeypatch, tmp_path):
    _aide_says(monkeypatch, tmp_path, DIFFERENCES)
    doc = services.run_aide_check()
    assert [f["id"] for f in doc["findings"]] == ["aide.changes_detected"]
    assert "returncode" not in doc
