#!/usr/bin/env python3
"""Contract checks for the E750 upstream supervisor."""
from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(path: str) -> str:
    return (ROOT / path).read_text()


def test_files_exist() -> None:
    for path in (
        "connection_plugins/serial_console.py",
        "roles/e750_upstream/defaults/main.yml",
        "roles/e750_upstream/tasks/main.yml",
        "roles/e750_upstream/files/e750-upstream.sh",
        "roles/e750_upstream/templates/e750_upstream.conf.j2",
        "playbook-e750-upstream.yml",
        "docs/E750-UPSTREAM.md",
    ):
        assert (ROOT / path).is_file(), path


def test_supervisor_covers_selection_fallback_and_gate() -> None:
    script = read("roles/e750_upstream/files/e750-upstream.sh")
    for needle in (
        "candidate_names",
        "scan_signal",
        "wifi_ok",
        "mobile_ok",
        "switch_to",
        "fail_threshold",
        "cooldown",
        "lan_down_after",
        "lan_gated",
        "ifup wwan1",
        "ip link set eth0 down",
        "ip link set eth0 up",
        "--dry-run",
        "one 2.4 GHz radio",
    ):
        assert needle.lower() in script.lower(), needle


def test_role_keeps_secrets_out_of_the_repo_and_logs() -> None:
    defaults = read("roles/e750_upstream/defaults/main.yml")
    tasks = read("roles/e750_upstream/tasks/main.yml")
    template = read("roles/e750_upstream/templates/e750_upstream.conf.j2")
    assert "vault_e750_stargate_psk" in defaults
    assert "vault_e750_hotspot_psk" in defaults
    assert "no_log: true" in tasks
    assert "mode: '0600'" in tasks
    assert "e750_upstream_stargate_psk" in template
    assert "CHANGEME" not in defaults


def test_playbook_uses_the_serial_group() -> None:
    playbook = read("playbook-e750-upstream.yml")
    assert "hosts: e750" in playbook
    assert "gather_facts: false" in playbook
    assert "e750_upstream" in playbook
    assert "device_serial_port" in playbook


def test_docs_cover_single_radio_priority_and_gate() -> None:
    doc = read("docs/E750-UPSTREAM.md")
    for needle in (
        "one 2.4 GHz radio",
        "StarGate",
        "hotspot",
        "4G",
        "priority",
        "hysteresis",
        "eth0",
        "MT6000",
        "secrets",
    ):
        assert needle.lower() in doc.lower(), needle
