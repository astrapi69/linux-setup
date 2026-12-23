"""The fixes linux-setup can apply (issues #113, #128, #146).

The one place for the fix ids, what each fix does and whether it backs up
a file first. provision-security.sh implements each fix in the case
"$TARGET" of its fix handler; tests/python/test_core_fixes.py binds this
catalog to that handler and to the wiki's list of fixable findings.
"""

FIXES = {
    "ssh.password_auth_enabled": {
        "description": (
            "Disables SSH password authentication (PasswordAuthentication no) "
            "in /etc/ssh/sshd_config. A backup is created first; the config is "
            "validated with sshd -t before reload and restored on failure."
        ),
        "backup": True,
    },
    "firewall.disabled": {
        "description": (
            "Adds a UFW rule for the port the SSH server listens on, then "
            "enables the UFW firewall (ufw --force enable). When the rule "
            "cannot be added, the firewall is not enabled. Existing UFW rules "
            "are kept. No backup is made."
        ),
        "backup": False,
    },
    "lynis.KRNL-5830": {
        "description": (
            "Notes that a reboot is required to apply kernel security patches. "
            "No configuration is changed."
        ),
        "backup": False,
    },
}

# What the consent text says for an id the handler does not know.
UNKNOWN_FIX_DESCRIPTION = (
    "No handler is known for this fix. It would be reported as not "
    "applied and changes nothing."
)
