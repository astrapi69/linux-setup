"""Reading the config backups harden and the fixes take (issues #78, #128, #146).

rollback.sh lists and restores them (the services run it); the daemon
reads one for inspection here.
"""

import errno
import os
import stat

from ..validation.names import is_backup_name


def read_backup(name):
    """Read a config backup for inspection (issue #128). Root daemon only.

    Only a regular file directly in the backup directory is read, never a
    link: O_NOFOLLOW makes the open fail on a link (open(2), ELOOP), and
    O_NONBLOCK keeps a FIFO from holding the open until fstat says it is
    not a regular file (O_NONBLOCK has no effect on a regular file).
    """
    backup_dir = os.environ.get("LS_BACKUP_DIR", "/var/backups/linux-setup")
    if not is_backup_name(name):
        return {"error": "invalid backup name"}
    path = os.path.join(backup_dir, name)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as e:
        if e.errno == errno.ELOOP:
            return {"error": "the backup is a link, not a file"}
        return {"error": str(e)}
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return {"error": "the backup is not a regular file"}
        with open(fd, encoding="utf-8", errors="replace", closefd=False) as f:
            content = f.read(200000)
        return {"name": name, "path": path, "content": content}
    except OSError as e:
        return {"error": str(e)}
    finally:
        os.close(fd)
