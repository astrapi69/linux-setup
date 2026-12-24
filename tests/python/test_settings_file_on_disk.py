"""The settings file is on disk before it replaces the previous one.

SettingsStore.save keeps the values of the user's settings and of
/etc/linux-setup/settings.json; load falls back to the defaults for a file
it cannot parse. A file renamed over the previous one before its data
reached the disk can be found empty or in part after a power loss, and
every stored setting is then gone. fsync(2): fsync() "transfers
("flushes") all modified in-core data of ... the file referred to by the
file descriptor fd to the disk device", and "Calling fsync() does not
necessarily ensure that the entry in the directory containing the file has
also reached disk. For that an explicit fsync() on a file descriptor for
the directory is also needed."

The calls are recorded through monkeypatch, in the order they are made;
each still runs.
"""

import os
import stat

import pytest

from backend.storage import files, settings


def _record(monkeypatch):
    """Record each os.fsync (a file: its inode and size; a directory: its
    inode) and each os.replace (the inode and size of the file it moves,
    and where to)."""
    events = []
    real_fsync, real_replace = os.fsync, os.replace

    def fsync(fd):
        st = os.fstat(fd)
        if stat.S_ISDIR(st.st_mode):
            events.append(("fsync", "dir", st.st_ino, None))
        else:
            events.append(("fsync", "file", st.st_ino, st.st_size))
        return real_fsync(fd)

    def replace(src, dst, *args, **kwargs):
        st = os.stat(src)
        events.append(("replace", st.st_ino, st.st_size, os.fspath(dst)))
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(os, "fsync", fsync)
    monkeypatch.setattr(os, "replace", replace)
    return events


def _changed_store(tmp_path):
    path = tmp_path / "settings.json"
    store = settings.SettingsStore(path, settings.USER_SCHEMA)
    store.save()
    store.set("profile.default", "server")
    return path, store


def test_save_writes_the_file_and_replaces_the_previous_one_without_an_fsync(tmp_path, monkeypatch):
    # PIN: save writes the new file whole (its size at the rename is that
    # of the document) and renames it over the previous one, with no
    # fsync() of the file before the rename and none of the directory after.
    path, store = _changed_store(tmp_path)
    events = _record(monkeypatch)
    store.save()
    monkeypatch.undo()
    document = path.read_bytes()
    inode = path.stat().st_ino
    assert events == [("replace", inode, len(document), str(path))]
    assert settings.SettingsStore(path, settings.USER_SCHEMA).get("profile.default") == "server"


def test_write_whole_syncs_the_file_but_not_the_directory(tmp_path, monkeypatch):
    # PIN: write_whole (reports, the state of a run, the files a System
    # setting rewrites) syncs the new file before the rename, and not the
    # directory after it.
    path = tmp_path / "latest.json"
    path.write_text("previous", encoding="utf-8")
    events = _record(monkeypatch)
    files.write_whole(path, "new")
    monkeypatch.undo()
    inode = path.stat().st_ino
    assert events == [
        ("fsync", "file", inode, 3),
        ("replace", inode, 3, str(path)),
    ]


def test_a_save_whose_rename_fails_leaves_its_new_file_beside_the_target(tmp_path, monkeypatch):
    # PIN: the new file is written, the rename fails (here: a full disk);
    # the previous file is kept, and settings.tmp stays beside it.
    path, store = _changed_store(tmp_path)
    previous = path.read_text(encoding="utf-8")

    def fail(src, dst):
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(os, "replace", fail)
    with pytest.raises(OSError):
        store.save()
    monkeypatch.undo()
    assert path.read_text(encoding="utf-8") == previous
    assert sorted(os.listdir(tmp_path)) == ["settings.json", "settings.tmp"]
