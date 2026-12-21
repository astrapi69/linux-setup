from __future__ import annotations

import getpass
import os
import subprocess


def load_shell_env() -> dict[str, str]:
    cmd = (
        "set -a; "
        "[ -f ~/.profile ] && . ~/.profile; "
        "[ -f ~/.bashrc ] && . ~/.bashrc; "
        "set +a; "
        "env -0"
    )
    out = subprocess.check_output(["bash", "-c", cmd])
    env: dict[str, str] = {}
    for entry in out.split(b"\x00"):
        if not entry or b"=" not in entry:
            continue
        k, v = entry.split(b"=", 1)
        env[k.decode("utf-8", errors="surrogateescape")] = v.decode(
            "utf-8", errors="surrogateescape"
        )
    return env


def run_bash(command: str, env: dict[str, str], sudo_password: str | None = None) -> None:
    if sudo_password is not None:
        subprocess.run(
            ["sudo", "-S", "-v"],
            input=f"{sudo_password}\n",
            text=True,
            capture_output=True,
            check=True,
        )
    full_command = (
        "set -euo pipefail; "
        "[ -f ~/.profile ] && . ~/.profile; "
        "[ -f ~/.bashrc ] && . ~/.bashrc; "
        f"{command}"
    )
    subprocess.run(["bash", "-c", full_command], env=env, check=True)


def main() -> None:
    password = getpass.getpass("Sudo-Passwort eingeben: ")
    env = load_shell_env()

    run_bash(
        "DEBIAN_FRONTEND=noninteractive sudo -n apt-get update && "
        "DEBIAN_FRONTEND=noninteractive sudo -n apt-get upgrade -y",
        env=env,
        sudo_password=password,
    )
    run_bash("sudo -n snap refresh", env=env, sudo_password=password)
    run_bash("cleanup", env=env)


if __name__ == "__main__":
    main()
