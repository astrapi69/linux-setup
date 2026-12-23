#!/usr/bin/env bash
# scripts/install-falco.sh
# Installs Falco for real-time threat detection.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/common.sh"

log "Installing Falco..."

case "$(os_id)" in
    arch|manjaro)
        # Install via AUR
        if ! command -v yay >/dev/null; then
            "$DIR/ensure_yay.sh"
        fi
        yay -S --noconfirm falco
        ;;

    ubuntu|debian)
        # Install via official Falco repository
        if ! dpkg -s falco >/dev/null 2>&1; then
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

# Reload systemd and enable the correct Falco service unit
log "Enabling Falco service..."
sudo systemctl daemon-reload

# Stop any potentially conflicting services
sudo systemctl stop falco.service falco-bpf.service falco-modern-bpf.service 2>/dev/null || true

# Enable the preferred unit. FALCO_UNIT is the one unit restarted below.
if grep -q '^falco-modern-bpf\.service' < <(systemctl list-unit-files --type=service); then
    FALCO_UNIT=falco-modern-bpf.service
    sudo systemctl enable --now falco-modern-bpf.service
    log "✅ Falco (modern-bpf) enabled and started."
elif grep -q '^falco-bpf\.service' < <(systemctl list-unit-files --type=service); then
    FALCO_UNIT=falco-bpf.service
    sudo systemctl enable --now falco-bpf.service
    log "✅ Falco (bpf) enabled and started."
else
    # Fallback to legacy unit. falco.service may be an ALIAS symlink;
    # systemd refuses to enable linked units, so resolve the target (#141).
    RESOLVED="$(systemctl show --value -p Id falco.service 2>/dev/null || echo falco.service)"
    [[ -n "$RESOLVED" ]] || RESOLVED="falco.service"
    FALCO_UNIT="$RESOLVED"
    if sudo systemctl enable --now "$RESOLVED"; then
        log "✅ Falco ($RESOLVED) enabled and started."
    else
        log "⚠️  Falco installation successful, but no service unit could be activated."
        exit 1
    fi
fi

# Copy custom rules if they exist
if [ -f "$DIR/../security/config/falco_rules_local.yaml" ]; then
    # falco.yaml reads /etc/falco/falco_rules.local.yaml (key rules_files),
    # not falco_rules_local.yaml, which an older version of this script wrote.
    # The package's own file or one the user edited is kept as a backup
    # first; the same content needs none (issue #70).
    backup_config_if_changed /etc/falco/falco_rules.local.yaml "$DIR/../security/config/falco_rules_local.yaml"
    sudo install -D -m 0644 "$DIR/../security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
    if [ -f /etc/falco/falco_rules_local.yaml ]; then
        sudo rm -f /etc/falco/falco_rules_local.yaml
        log "Removed /etc/falco/falco_rules_local.yaml, an older version of this script wrote it and Falco never read it."
    fi
    # Only the unit enabled above: restart starts a unit that is not
    # running (systemctl(1)), and the driver units of the package carry no
    # Conflicts=, so naming the others would start a second driver.
    sudo systemctl restart "$FALCO_UNIT" 2>/dev/null || true
    log "✅ Custom Falco rules deployed."
fi