"""Each document the backend stores is put in place whole (issue #146).

run_provision stores the state of the last run (STATE_DIR/latest.json,
which GetLatest reads) and the backend's report (REPORT_DIR/latest.md);
the settings store saves its values to its settings.json. A reader that
comes while a document is written, such as GetLatest while a run ends,
must find the previous document or the new one, never a truncated or
half-written file. Written to a temporary file in the same directory and
renamed over the document, the replacement is atomic: there is no point at
which the document is missing, and a process that has the old file open
keeps reading the old file (rename(2)).

PIN: run_provision truncates latest.json and latest.md and writes them in
place. The file keeps its inode, and a reader that opened it before the
run reads the new content: a reader during the write reads a part of it.
"""

import os

import pytest

from backend import services as backend
from backend.storage import reports as report_store, runs as run_files, settings
from backend.storage import state as state_store

STAND_IN = "#!/usr/bin/env bash\nexit 0\n"

# The documents a run stores, relative to the run's tmp_path.
RUN_DOCUMENTS = {
    "state": os.path.join("state", "latest.json"),
    "report": os.path.join("reports", "latest.md"),
}


@pytest.fixture
def run_tree(tmp_path, monkeypatch):
    """The backend's directories and a provision-security.sh that does nothing."""
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    fake_module = tmp_path / "backend" / "services.py"
    fake_module.parent.mkdir(parents=True)
    fake_module.write_text("", encoding="utf-8")
    script = tmp_path / "scripts" / "provision-security.sh"
    script.parent.mkdir(parents=True)
    script.write_text(STAND_IN, encoding="utf-8")
    monkeypatch.setattr(backend, "__file__", str(fake_module))
    monkeypatch.delenv("LS_RUN_STAMP", raising=False)
    return tmp_path


@pytest.mark.parametrize("document", sorted(RUN_DOCUMENTS))
def test_a_run_puts_its_stored_document_in_place_whole(run_tree, document):
    path = run_tree / RUN_DOCUMENTS[document]
    backend.run_provision("audit")
    previous = path.read_text(encoding="utf-8")
    inode = path.stat().st_ino
    with open(path, encoding="utf-8") as reader:
        backend.run_provision("audit")
        replaced = path.stat().st_ino != inode
        seen_by_reader = reader.read()
    stored = path.read_text(encoding="utf-8")
    # The second run stores another document (its own time and log).
    assert stored != previous
    # PIN: written in place, so the reader that opened the previous
    # document reads the new one.
    assert replaced is False  # PIN
    assert seen_by_reader == stored  # PIN
    # Nothing but the document is left in its directory.
    assert os.listdir(path.parent) == [path.name]


def test_the_settings_store_puts_its_file_in_place_whole(tmp_path):
    path = tmp_path / "settings.json"
    store = settings.SettingsStore(path, settings.USER_SCHEMA)
    store.save()
    previous = path.read_text(encoding="utf-8")
    inode = path.stat().st_ino
    store.set("profile.default", "server")
    with open(path, encoding="utf-8") as reader:
        store.save()
        replaced = path.stat().st_ino != inode
        seen_by_reader = reader.read()
    assert replaced is True
    assert seen_by_reader == previous
    assert settings.SettingsStore(path, settings.USER_SCHEMA).get("profile.default") == "server"
    assert os.listdir(tmp_path) == ["settings.json"]
