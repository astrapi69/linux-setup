"""Putting a stored document in place whole (issue #146).

A document is written to a new file in its own directory and renamed over
the document. rename(2) replaces it atomically: a reader finds the
previous document or the new one, never a part of one, and a process that
has the previous one open keeps reading it. A write that fails leaves the
previous document as it was and no new file behind.

The new file is created as open() created the document before (mode "x":
O_CREAT and O_EXCL, 0666 less the umask): the GUI reads
REPORT_DIR/latest.md as the user (issue #130).
"""

import os
import secrets


def write_whole(path, text):
    """Put text at path whole (UTF-8); an error is the caller's to report."""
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
