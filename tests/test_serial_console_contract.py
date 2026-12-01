#!/usr/bin/env python3
"""Contract checks for the serial console connection plugin."""
from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def test_checksum_path_stops_on_the_completion_marker() -> None:
    text = (ROOT / "connection_plugins/serial_console.py").read_text()
    assert "def _drain_until" in text
    assert "__DONE_{nonce}__" in text
    # The silence-based drain must not be used for the checksum command: the
    # E750 MCU status JSON keeps the line busy.
    assert 'self._drain_until(window, [done])' in text
    assert 'done = f"__DONE_{nonce}__"' in text
    assert "_probe_checksum" in text
    assert "__CKSUM_OK_" in text
    # The probe must not fall back to the silence-based legacy drain.
    assert "_exec_legacy(\n                \"command -v base64" not in text


def test_checksum_wrapper_is_chunked_for_the_console_line_limit() -> None:
    text = (ROOT / "connection_plugins/serial_console.py").read_text()
    assert "chunks = [b64[i:i + 200]" in text
    assert ">> /tmp/.ansible-cmd.b64" in text
    assert "sha256sum" in text
    assert "base64.b64decode" not in text  # device-side decode only
