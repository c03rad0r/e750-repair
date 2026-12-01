#!/usr/bin/env python3
"""Contract checks for the E750 StarGate WAN role."""
from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(path: str) -> str:
    return (ROOT / path).read_text()


def test_files_exist() -> None:
    for path in (
        "roles/e750_wan/defaults/main.yml",
        "roles/e750_wan/tasks/main.yml",
        "playbook-e750-wan.yml",
        "docs/E750-WAN.md",
    ):
        assert (ROOT / path).is_file(), path


def test_secret_comes_only_from_vars_or_the_device() -> None:
    defaults = read("roles/e750_wan/defaults/main.yml")
    tasks = read("roles/e750_wan/tasks/main.yml")
    assert "e750_stargate_psk" in defaults
    assert "vault_e750_stargate_psk" in defaults
    assert "e750_effective_psk" in tasks
    assert "no_log: true" in tasks
    assert "CHANGEME" not in defaults
    # No literal PSK assignment in the role.
    assert 'key="' not in tasks


def test_role_configures_stargate_wan_and_dhcp() -> None:
    tasks = read("roles/e750_wan/tasks/main.yml")
    for needle in (
        "wireless.{{ e750_stargate_iface }}.ssid",
        "wireless.{{ e750_stargate_iface }}.key",
        "network.wwan.proto='dhcp'",
        "network.wwan.metric",
        "e750_ap_iface",
        "disabled='1'",
        "uci commit wireless",
        "wifi reload",
        "dhcp.{{ e750_private_network }}",
        "/etc/init.d/dnsmasq restart",
        "ifup wwan",
        "1.1.1.1",
        "EGRESS_OK",
        "e750_sta_dev",
    ):
        assert needle in tasks, needle


def test_playbook_uses_the_serial_group_and_both_roles() -> None:
    playbook = read("playbook-e750-wan.yml")
    assert "hosts: e750" in playbook
    assert "e750_network" in playbook
    assert "e750_wan" in playbook
    assert "device_serial_port" in playbook
    assert "gather_facts: false" in playbook


def test_docs_cover_topology_secret_and_blockers() -> None:
    doc = read("docs/E750-WAN.md")
    for needle in (
        "lan4",
        "192.168.8.1",
        "wan_auto_lan4",
        "backup",
        "NO_SUBSCRIBER",
        "mode 0600",
        "StarGate",
        "Rollback",
    ):
        assert needle in doc, needle
