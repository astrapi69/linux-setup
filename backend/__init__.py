"""linux-setup backend package (issues #110, #146).

The modules import each other relative to this package. The daemon runs
as the module backend.linux_setupd (security/systemd/linux-setupd.service),
the CLI as the entry point linux-setup, as the module
backend.linux_setup_cli or as the file backend/linux_setup_cli.py.
"""
