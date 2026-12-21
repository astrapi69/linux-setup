#!/usr/bin/env bash
# scripts/update-ubuntu.sh
# Updates ubuntu system
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "$DIR/update_ubuntu.py"
