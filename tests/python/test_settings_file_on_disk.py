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

Fixed (PIN turned): save wrote settings.tmp and renamed it over the file
with no fsync() of either, and a save whose rename failed left
settings.tmp beside the file; write_whole synced the new file but not the
directory. save now puts its file in place through write_whole, which
syncs the directory after the rename.
"""

import errno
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


def _save_settings(tmp_path):
    path, store = _changed_store(tmp_path)
    return path, store.save


def _write_whole(tmp_path):
    path = tmp_path / "latest.json"
    path.write_text("previous", encoding="utf-8")
    return path, lambda: files.write_whole(path, "new")


# save, and write_whole for the report, the state of a run and the files a
# System setting rewrites.
WRITERS = {"settings store": _save_settings, "write_whole": _write_whole}


@pytest.mark.parametrize("writer", sorted(WRITERS))
def test_the_file_is_synced_before_the_rename_and_the_directory_after_it(tmp_path, monkeypatch, writer):
    # The new file is written whole (its size at its fsync and at the
    # rename is that of the document), synced, renamed over the previous
    # one, and then its directory is synced.
    path, write = WRITERS[writer](tmp_path)
    events = _record(monkeypatch)
    write()
    monkeypatch.undo()
    size = len(path.read_bytes())
    inode = path.stat().st_ino
    assert events == [
        ("fsync", "file", inode, size),
        ("replace", inode, size, str(path)),
        ("fsync", "dir", tmp_path.stat().st_ino, None),
    ]


def test_save_stores_the_values(tmp_path):
    path, save = _save_settings(tmp_path)
    save()
    assert settings.SettingsStore(path, settings.USER_SCHEMA).get("profile.default") == "server"
    assert os.listdir(tmp_path) == ["settings.json"]


@pytest.mark.parametrize("step", ["fsync", "replace"])
def test_a_save_that_fails_leaves_the_previous_file_and_nothing_beside_it(tmp_path, monkeypatch, step):
    # The fsync of the new file or the rename fails (here: an I/O error, a
    # full disk): the previous file is kept, and the new one is removed.
    path, store = _changed_store(tmp_path)
    previous = path.read_text(encoding="utf-8")

    def fail(*args, **kwargs):
        raise OSError(28 if step == "replace" else 5, "the step fails")

    monkeypatch.setattr(os, step, fail)
    with pytest.raises(OSError):
        store.save()
    monkeypatch.undo()
    assert path.read_text(encoding="utf-8") == previous
    assert os.listdir(tmp_path) == ["settings.json"]


def test_an_error_of_the_fsync_of_the_directory_is_raised(tmp_path, monkeypatch):
    # The new file is in place, but its name may not be on disk: the
    # caller learns of it, as of any other error of the write.
    path, store = _changed_store(tmp_path)
    real_fsync = os.fsync

    def fsync(fd):
        if stat.S_ISDIR(os.fstat(fd).st_mode):
            raise OSError(5, "Input/output error")
        return real_fsync(fd)

    monkeypatch.setattr(os, "fsync", fsync)
    with pytest.raises(OSError) as raised:
        store.save()
    monkeypatch.undo()
    assert raised.value.errno == 5
    assert settings.SettingsStore(path, settings.USER_SCHEMA).get("profile.default") == "server"
    assert os.listdir(tmp_path) == ["settings.json"]


@pytest.mark.parametrize("error", [errno.EINVAL, errno.EBADF], ids=["EINVAL", "EBADF"])
def test_a_file_system_that_cannot_sync_a_directory_is_not_an_error(tmp_path, monkeypatch, error):
    # fsync(2), EINVAL: "fd is bound to a special file ... which does not
    # support synchronization". A file system that cannot sync a directory
    # answers EINVAL or EBADF: the write did not fail, the new file is in
    # place, and save returns without an error.
    path, store = _changed_store(tmp_path)
    real_fsync = os.fsync

    def fsync(fd):
        if stat.S_ISDIR(os.fstat(fd).st_mode):
            raise OSError(error, os.strerror(error))
        return real_fsync(fd)

    monkeypatch.setattr(os, "fsync", fsync)
    events = _record(monkeypatch)
    store.save()
    monkeypatch.undo()
    size = len(path.read_bytes())
    inode = path.stat().st_ino
    assert events == [
        ("fsync", "file", inode, size),
        ("replace", inode, size, str(path)),
        ("fsync", "dir", tmp_path.stat().st_ino, None),
    ]
    assert settings.SettingsStore(path, settings.USER_SCHEMA).get("profile.default") == "server"
    assert os.listdir(tmp_path) == ["settings.json"]


def test_where_a_directory_cannot_be_opened_it_is_not_synced(tmp_path, monkeypatch):
    # A platform without os.O_DIRECTORY, such as Windows, cannot open a
    # directory to sync it; the file is still synced before the rename.
    path, store = _changed_store(tmp_path)
    monkeypatch.delattr(os, "O_DIRECTORY", raising=False)
    events = _record(monkeypatch)
    store.save()
    monkeypatch.undo()
    size = len(path.read_bytes())
    inode = path.stat().st_ino
    assert events == [
        ("fsync", "file", inode, size),
        ("replace", inode, size, str(path)),
    ]
