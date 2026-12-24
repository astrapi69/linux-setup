#!/usr/bin/env bash
set -euo pipefail

# install-jq.sh — Install jq (lightweight JSON processor)
# Uses init_scripts.sh for OS detection and logging.

# Source init (defines $OS, info/warning/error, etc.). init_scripts.sh and
# the scripts it runs are found in the working directory, so the script works
# from its own directory, as the TUI does: started from elsewhere, for
# example as bash scripts/install-jq.sh from the checkout's root, it found
# nothing.
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
if [[ -f "./init_scripts.sh" ]]; then
  # shellcheck disable=SC1091
  source ./init_scripts.sh
else
  echo "[ERROR] init_scripts.sh not found next to this script." >&2
  exit 1
fi

# Components to install
TO_INSTALL=()

# Descriptions (default = Debian/Ubuntu package names)
declare -A descriptions=(
  ["jq"]="jq (lightweight JSON processor)."
)

# Adjust per-OS (package name is 'jq' almost everywhere)
case "$OS" in
  manjaro|arch)
    descriptions=( ["jq"]="jq (lightweight JSON processor)." )
    ;;
  fedora|centos|redhat|opensuse|alpine)
    descriptions=( ["jq"]="jq (lightweight JSON processor)." )
    ;;
  macos)
    descriptions=( ["jq"]="jq (Homebrew)." )
    ;;
  *)
    : # keep default
    ;;
esac

# Check if installed
check_installed() {
  local pkg="$1"
  case "$OS" in
    manjaro|arch)
      if command -v pacman >/dev/null 2>&1; then pacman -Qi "$pkg" &>/dev/null; else pamac info "$pkg" &>/dev/null; fi
      ;;
    ubuntu|debian|raspbian|wsl)
      dpkg -s "$pkg" &>/dev/null
      ;;
    fedora|centos|redhat|opensuse)
      rpm -q "$pkg" &>/dev/null
      ;;
    alpine)
      apk info -e "$pkg" &>/dev/null
      ;;
    macos)
      command -v jq >/dev/null 2>&1
      ;;
    *)
      false
      ;;
  esac
}

# Build install list
for package in "${!descriptions[@]}"; do
  if check_installed "$package"; then
    info "$package is already installed. Skipping."
  else
    info "Preparing to install ${descriptions[$package]}"
    TO_INSTALL+=("$package")
  fi
done

# Nothing to do?
if [[ ${#TO_INSTALL[@]} -eq 0 ]]; then
  info "jq already installed. Exiting."
  exit 0
fi

info "Components to install: ${TO_INSTALL[*]}"

# Install per OS
case "$OS" in
  ubuntu|debian|raspbian|wsl)
    sudo apt-get update -y
    for component in "${TO_INSTALL[@]}"; do
      info "Installing $component on $OS..."
      sudo apt-get install -y "$component"
    done
    ;;

  manjaro|arch)
    if command -v pamac >/dev/null 2>&1; then
      info "Arch-based system (pamac). Refreshing database..."
      pamac update --force-refresh || true
      for component in "${TO_INSTALL[@]}"; do
        info "Installing $component (${descriptions[$component]})..."
        pamac install --no-confirm "$component"
      done
    else
      info "Arch-based system (pacman). Syncing..."
      sudo pacman -Sy --noconfirm
      for component in "${TO_INSTALL[@]}"; do
        info "Installing $component (${descriptions[$component]})..."
        sudo pacman -S --needed --noconfirm "$component"
      done
    fi
    ;;

  fedora|centos|redhat)
    info "RPM-based system detected. Updating package database..."
    sudo dnf -y makecache || sudo yum -y makecache || true
    for component in "${TO_INSTALL[@]}"; do
      info "Installing $component (${descriptions[$component]})..."
      sudo dnf install -y "$component" || sudo yum install -y "$component"
    done
    ;;

  opensuse)
    info "openSUSE detected. Refreshing..."
    sudo zypper refresh
    for component in "${TO_INSTALL[@]}"; do
      info "Installing $component (${descriptions[$component]})..."
      sudo zypper install -y "$component"
    done
    ;;

  alpine)
    info "Alpine Linux detected. Updating..."
    sudo apk update
    for component in "${TO_INSTALL[@]}"; do
      info "Installing $component (${descriptions[$component]})..."
      sudo apk add "$component"
    done
    ;;

  macos)
    if command -v brew >/dev/null 2>&1; then
      for component in "${TO_INSTALL[@]}"; do
        info "Installing $component via Homebrew..."
        brew install "$component"
      done
    else
      error "Homebrew is required on macOS. Install it from https://brew.sh first."
      exit 1
    fi
    ;;

  *)
    error "Unsupported OS: $OS"
    exit 1
    ;;
esac

# Verify installation
if ! check_installed "jq"; then
  error "jq installation failed or package not found after install."
  exit 1
fi
info "jq package is installed."

info "jq installation script completed on $OS."
