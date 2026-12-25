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
            "in /etc/ssh/sshd_config. First it asks scripts/check-ssh-key-login.sh "
            "whether you can log in over SSH with a key. Without a yes it changes "
            "nothing and is reported as not applied, with the check's answer: "
            "password login off would end SSH access for whoever has no working "
            "key login. Applied on its own on a terminal (sudo linux-setup fix "
            "ssh.password_auth_enabled), it then shows that answer and is applied "
            "only when you agree to it; Apply All Fixes and --yes never agree for "
            "you. With a yes, a backup is created first; the config is "
            "validated with sshd -t and restored on failure. sshd -t needs the "
            "directory /run/sshd, which the SSH service creates when it starts: "
            "when it is missing, the fix creates it first (owner root, mode "
            "0755) and never removes it. sshd is reloaded "
            "and the fix reported as applied only when the effective "
            "configuration (sshd -T) then has password authentication off. "
            "When another file of the sshd configuration, such as a drop-in in "
            "/etc/ssh/sshd_config.d, keeps it on, sshd_config is restored, sshd "
            "is not reloaded and the fix is reported as not applied, naming "
            "that drop-in. sshd is reloaded through the SSH unit the host "
            "has, ssh.service or sshd.service, where it runs; a reload that "
            "fails restores sshd_config and reports the fix as not applied."
        ),
        "backup": True,
    },
    "firewall.disabled": {
        "description": (
            "Adds a UFW rule for the port the SSH server listens on, then "
            "enables the UFW firewall (ufw --force enable). The port comes "
            "from the SSH server's effective configuration; /run/sshd, which "
            "sshd -T needs to print it, is created first when it is missing "
            "(owner root, mode 0755). When the rule cannot be added, or the "
            "configuration cannot be read and the port is unknown, the "
            "firewall is not enabled. Existing UFW rules "
            "are kept. A backup of each UFW file that the fix changes is "
            "kept in /var/backups/linux-setup."
        ),
        "backup": True,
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
