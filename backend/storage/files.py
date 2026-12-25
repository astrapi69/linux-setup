"""Putting a stored document in place whole (issue #146).

A document is written to a new file in its own directory and renamed over
the document. rename(2) replaces it atomically: a reader finds the
previous document or the new one, never a part of one, and a process that
has the previous one open keeps reading it. A write that fails leaves the
previous document as it was and no new file behind.

The new file is flushed and synced (os.fsync) before the rename, and the
directory is synced after it: fsync(2) says that an fsync() of a file
"does not necessarily ensure that the entry in the directory containing
the file has also reached disk. For that an explicit fsync() on a file
descriptor for the directory is also needed." So when write_whole returns,
the data of the new document have been synced to the disk, and so has its
name in the directory wherever the directory can be synced; until then a
crash can leave the previous document in place.

The directory is not synced, and no error is raised, where it cannot be:
on a platform that cannot open a directory (no os.O_DIRECTORY, as on
Windows), and on a file system whose fsync of a directory fails with
EINVAL or EBADF, which fsync(2) gives for a descriptor that "does not
support synchronization" (PostgreSQL's fsync_fname_ext in
src/backend/storage/file/fd.c passes over the same two errors: "Some OSes
don't allow us to fsync directories at all"). There the data of the new
document are synced, its name in the directory only when the file system
writes it. Any other error of the directory's fsync (EIO, ENOSPC and the
like) is raised although the new document is already in place: a reader
finds it, but it may not survive a crash, and the caller reports it as any
other error.

The new file is created as open() created the document before (mode "x":
O_CREAT and O_EXCL, 0666 less the umask): the GUI reads
REPORT_DIR/latest.md as the user (issue #130). A system file that a
setting rewrites (keep_owner_and_mode) keeps the owner, group and mode the
file at path has, as open(path, "w") kept them; without a file there, it
is created as above.
"""

import errno
import os
import secrets
import stat

# What an fsync of a directory answers on a file system that cannot sync
# one (fsync(2), EINVAL; PostgreSQL's fsync_fname_ext passes over both).
CANNOT_SYNC_DIRECTORY = (errno.EINVAL, errno.EBADF)


def write_whole(path, text, keep_owner_and_mode=False):
    """Put text at path whole (UTF-8), the new file synced before the
    rename and the directory after it where it can be (module docstring);
    an error is the caller's to report."""
    directory, name = os.path.split(os.fspath(path))
    while True:
        # A hidden name of its own: two writers never share a new file.
        new = os.path.join(directory, f".{name}.{secrets.token_hex(8)}")
        try:
            f = open(new, "x", encoding="utf-8")
        except FileExistsError:
            continue
        break
    try:
        with f:
            if keep_owner_and_mode:
                _take_owner_and_mode(f.fileno(), path)
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.replace(new, path)
    except BaseException:
        try:
            os.unlink(new)
        except OSError:
            pass
        raise
    _sync_directory(directory)


def _sync_directory(directory):
    """fsync the directory, so that the name a rename gave a file in it is
    on disk. Skipped where a directory cannot be opened (no os.O_DIRECTORY),
    and passed over where its fsync fails with EINVAL or EBADF, the answer
    of a file system that cannot sync a directory; any other error of the
    open or of the fsync is raised."""
    flag = getattr(os, "O_DIRECTORY", None)
    if flag is None:
        return
    fd = os.open(directory or os.curdir, os.O_RDONLY | flag)
    try:
        os.fsync(fd)
    except OSError as e:
        if e.errno not in CANNOT_SYNC_DIRECTORY:
            raise
    finally:
        os.close(fd)


def _take_owner_and_mode(fd, path):
    """Give the open new file the owner, group and mode of the file at path,
    when there is one. The owner first: chown(2) may clear the set-user-ID
    and set-group-ID bits, which the mode then sets again."""
    try:
        old = os.stat(path)
    except FileNotFoundError:
        return
    new = os.fstat(fd)
    if (old.st_uid, old.st_gid) != (new.st_uid, new.st_gid):
        os.fchown(fd, old.st_uid, old.st_gid)
    os.fchmod(fd, stat.S_IMODE(old.st_mode))
