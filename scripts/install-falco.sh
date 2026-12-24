#!/usr/bin/env bash
# scripts/install-falco.sh
# Installs Falco for real-time threat detection.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/common.sh"

log "Installing Falco..."

# Whether this run installed the package: then the selected unit is
# restarted below, as after a change of the local rules.
FALCO_INSTALLED_NOW=false

case "$(os_id)" in
    arch|manjaro)
        # Install via AUR
        if ! command -v yay >/dev/null; then
            "$DIR/ensure_yay.sh"
        fi
        yay -S --noconfirm falco
        FALCO_INSTALLED_NOW=true
        ;;

    ubuntu|debian)
        # Install via official Falco repository. Its apt-get update stays:
        # it runs only when the package is not installed, right after the
        # Falco repository was added, whose list apt does not have yet.
        if ! dpkg -s falco >/dev/null 2>&1; then
            FALCO_INSTALLED_NOW=true
            log "Adding Falco official repository..."
            sudo install -d /usr/share/keyrings
            curl -fsSL https://falco.org/repo/falcosecurity-packages.asc \
                | sudo gpg --dearmor -o /usr/share/keyrings/falco-archive-keyring.gpg
            echo "deb [signed-by=/usr/share/keyrings/falco-archive-keyring.gpg] https://download.falco.org/packages/deb stable main" \
                | sudo tee /etc/apt/sources.list.d/falcosecurity.list >/dev/null
            sudo apt-get update
            # /etc/falco/falco_rules.local.yaml is a conffile of the package
            # (dpkg-query -W -f='${Conffiles}' falco). --force-confold keeps a
            # modified one without a prompt (dpkg(1)); our rules are deployed
            # below, after the package, in any case.
            sudo apt-get install -y -o Dpkg::Options::=--force-confold falco
        fi
        ;;

    *)
        log "Unsupported distro: $(os_id)"
        exit 1
        ;;
esac

log "Enabling Falco service..."
sudo systemctl daemon-reload

# The preferred unit. FALCO_UNIT is the one unit that runs Falco.
if grep -q '^falco-modern-bpf\.service' < <(systemctl list-unit-files --type=service); then
    FALCO_UNIT=falco-modern-bpf.service
elif grep -q '^falco-bpf\.service' < <(systemctl list-unit-files --type=service); then
    FALCO_UNIT=falco-bpf.service
else
    # Fallback to legacy unit. falco.service may be an ALIAS symlink;
    # systemd refuses to enable linked units, so resolve the target (#141).
    RESOLVED="$(systemctl show --value -p Id falco.service 2>/dev/null || echo falco.service)"
    [[ -n "$RESOLVED" ]] || RESOLVED="falco.service"
    FALCO_UNIT="$RESOLVED"
fi

# Stop a driver unit other than FALCO_UNIT that runs: the driver units of
# the package are alternatives without Conflicts= between them. A name that
# is an alias of FALCO_UNIT (falco.service, #141) is that unit and stays.
for unit in "${FALCO_SERVICES[@]}"; do
    [[ "$unit" != "$FALCO_UNIT" ]] || continue
    [[ "$(systemctl show --value -p Id "$unit" 2>/dev/null || true)" != "$FALCO_UNIT" ]] || continue
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
        sudo systemctl stop "$unit" 2>/dev/null || true
        log "Stopped $unit: $FALCO_UNIT runs Falco."
    fi
done

# The local rules, written only when they differ (install_root_file).
RULES_CHANGED=false
if [ -f "$DIR/../security/config/falco_rules_local.yaml" ]; then
    # falco.yaml reads /etc/falco/falco_rules.local.yaml (key rules_files),
    # not falco_rules_local.yaml, which an older version of this script wrote.
    # The package's own file or one the user edited is kept as a backup
    # first; the same content needs none (issue #70).
    if root_file_differs 0644 "$DIR/../security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml; then
        RULES_CHANGED=true
        backup_config_if_changed /etc/falco/falco_rules.local.yaml "$DIR/../security/config/falco_rules_local.yaml"
        install_root_file 0644 "$DIR/../security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
        log "✅ Custom Falco rules deployed."
    fi
    if [ -f /etc/falco/falco_rules_local.yaml ]; then
        RULES_CHANGED=true
        sudo rm -f /etc/falco/falco_rules_local.yaml
        log "Removed /etc/falco/falco_rules_local.yaml, an older version of this script wrote it and Falco never read it."
    fi
fi

# A running Falco keeps the rules it read at its start. So it is restarted
# when this run installed the package or changed the rules, and left alone
# otherwise: a repeated harden leaves the running Falco units alone when
# nothing changed. A unit that is not active is started by enable --now,
# with the rules above. Only FALCO_UNIT: restart starts a unit that is not
# running (systemctl(1)), and naming another would start a second driver.
FALCO_WAS_ACTIVE=false
if systemctl is-active --quiet "$FALCO_UNIT" 2>/dev/null; then
    FALCO_WAS_ACTIVE=true
fi
if ! sudo systemctl enable --now "$FALCO_UNIT"; then
    log "⚠️  Falco installation successful, but no service unit could be activated."
    exit 1
fi
if [[ "$FALCO_WAS_ACTIVE" == "true" ]] && [[ "$FALCO_INSTALLED_NOW" == "true" || "$RULES_CHANGED" == "true" ]]; then
    sudo systemctl restart "$FALCO_UNIT" 2>/dev/null || true
    log "Falco ($FALCO_UNIT) enabled and restarted: this run installed the package or changed the rules."
elif [[ "$FALCO_WAS_ACTIVE" == "true" ]]; then
    log "Falco ($FALCO_UNIT) runs with the installed package and rules: left alone."
else
    log "Falco ($FALCO_UNIT) enabled and started."
fi