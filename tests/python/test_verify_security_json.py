"""Tests for verify-security-json.sh JSON output (issue #10 / D2).

Tests that verify-security-json.sh produces valid JSON with expected keys
after deduplication with verify-security.sh via common.sh.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_verify_security_json_produces_valid_json(tmp_path):
    """verify-security-json.sh writes valid JSON with expected structure."""
    out_file = tmp_path / "report.json"
    result = subprocess.run(
        ["bash", str(REPO_ROOT / "scripts" / "verify-security-json.sh"),
         "--json-out", str(out_file)],
        capture_output=True, text=True, timeout=30,
    )
    # Script may exit 1 if packages missing, but JSON should still be written
    assert out_file.exists(), f"JSON output not written. stderr: {result.stderr}"
    with open(out_file, encoding="utf-8") as f:
        doc = json.load(f)

    # Verify top-level keys exist
    assert "os" in doc
    assert "package_manager" in doc
    assert "packages" in doc
    assert "binaries" in doc
    assert "services" in doc
    assert "falco_rules_validation" in doc
    assert "commands" in doc

    # Verify nested structure
    assert "installed" in doc["packages"]
    assert "missing" in doc["packages"]
    assert "present" in doc["binaries"]
    assert "missing" in doc["binaries"]
    assert "running" in doc["services"]
    assert "stopped" in doc["services"]
    assert "not_installed" in doc["services"]
    assert "install_packages" in doc["commands"]
    assert "enable_services" in doc["commands"]
    assert "start_services" in doc["commands"]


def test_verify_security_json_list_values_are_lists(tmp_path):
    """All list-typed values in JSON are actually lists."""
    out_file = tmp_path / "report.json"
    subprocess.run(
        ["bash", str(REPO_ROOT / "scripts" / "verify-security-json.sh"),
         "--json-out", str(out_file)],
        capture_output=True, text=True, timeout=30,
    )
    with open(out_file, encoding="utf-8") as f:
        doc = json.load(f)

    assert isinstance(doc["packages"]["installed"], list)
    assert isinstance(doc["packages"]["missing"], list)
    assert isinstance(doc["binaries"]["present"], list)
    assert isinstance(doc["binaries"]["missing"], list)
    assert isinstance(doc["services"]["running"], list)
    assert isinstance(doc["services"]["stopped"], list)
    assert isinstance(doc["services"]["not_installed"], list)
    assert isinstance(doc["commands"]["enable_services"], list)
    assert isinstance(doc["commands"]["start_services"], list)
