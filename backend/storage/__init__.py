"""Persistence of the backend (issue #146).

What the backend keeps and reads back between calls: the files of the runs
of provision-security.sh (runs), the state of the last run (state), the
backend's report (reports), the settings stores (settings) and the config
backups (backups). The services and the interfaces use it; it uses core and
validation only.
"""
