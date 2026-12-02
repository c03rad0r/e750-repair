# E750 upstream supervisor

Status: implemented, 2026-12-02.

The E750 has three low-effort upstreams:

1. **StarGate 2.4 GHz STA** (`wwan`) — flatrate, preferred when usable.
2. **Phone hotspot 2.4 GHz STA** (`wwan`) — metered, used when StarGate is not
   usable.
3. **4G MBIM** (`wwan1`) — metered/slow, last resort and concurrent with one
   Wi-Fi STA.

## The hard constraint

The E750 has **one 2.4 GHz radio**. StarGate and the phone hotspot are
mutually exclusive; the supervisor selects one Wi-Fi profile at a time. 4G is a
separate modem and can stay up alongside the selected Wi-Fi STA. The 5 GHz
QCA9887 is not initialized (it is the uncalibrated `skip_otp` portal radio), so
there is no second simultaneous Wi-Fi upstream.

## What the supervisor does

Every cron tick (60 s):

- Checks the current Wi-Fi STA: `ifstatus wwan`, `iw link`, and an **egress**
  probe (`ping -I phy1-sta0`), not just carrier.
- Checks 4G: `ifstatus wwan1` and `ping -I wwan0`.
- Keeps a healthy current path; it does not preempt just because another SSID
  is visible.
- After 3 consecutive failures, scans the candidate SSIDs and switches to the
  highest-priority visible candidate at or above its minimum signal. A switch
  does `uci set wireless.sta.*` + `wifi reload` and waits for association,
  DHCP, and egress.
- Enforces a 300 s switch cooldown (hysteresis) to avoid flapping and flash
  churn.
- Keeps 4G as the metric-13 fallback: the OS already prefers `wwan` (metric 9)
  while it is up and uses `wwan1` when it is not. The supervisor only tries a
  rate-limited `ifup wwan1` when the modem is not already pending; it does not
  reset the modem or SIM automatically.
- If **no** upstream is healthy for 180 s, brings `eth0` down. The MT6000
  `lan4` loses carrier, and its existing `wan-autodetect` `down_port` path
  disables `wan_auto_lan4`. When an upstream returns, `eth0` comes back up and
  the MT6000 re-adopts the path as a `backup` WAN.

## Priority

| Condition | Selected path |
|---|---|
| StarGate ≥ −70 dBm, associated, DHCP, egress OK | StarGate (flatrate); 4G backup |
| StarGate unhealthy, hotspot visible ≥ −75 dBm and egress OK | Phone hotspot (metered); 4G backup |
| No usable Wi-Fi | 4G (metered/slow) |
| Nothing | Log/alert; `eth0` gated down |

Change the priorities/thresholds in
`roles/e750_upstream/defaults/main.yml` (or via extra vars).

## Configuration

`/etc/config/e750_upstream` (mode 0600):

```text
config settings 'settings'
    option enabled '1'
    option fail_threshold '3'
    option cooldown '300'
    option lan_down_after '180'
    option probe_target '1.1.1.1'

config candidate 'stargate'
    option ssid 'StarGate'
    option psk '<secret>'
    option priority '100'
    option min_signal '-70'
    option metered '0'

config candidate 'hotspot'
    option ssid '<phone hotspot>'
    option psk '<secret>'
    option priority '50'
    option min_signal '-75'
    option metered '1'
```

The hotspot candidate is omitted when `e750_upstream_hotspot_ssid` is empty.
The supervisor runs from cron and keeps volatile state in
`/tmp/e750-upstream.state`.

## Apply

Run `playbook-e750-wan.yml` first (base STA/DHCP/AP-disable), then:

```sh
cd ~/e750-repair

cat > /tmp/e750-upstream-secrets.yml <<'EOF'
e750_stargate_psk: "<StarGate PSK>"
e750_upstream_hotspot_ssid: "<phone hotspot SSID>"
e750_upstream_hotspot_psk: "<hotspot PSK>"
EOF
chmod 600 /tmp/e750-upstream-secrets.yml

LC_ALL=C.UTF-8 ansible-playbook -i inventory/hosts.yml playbook-e750-upstream.yml \
  -e device_serial_port=/dev/ttyUSB4 \
  -e @/tmp/e750-upstream-secrets.yml

rm -f /tmp/e750-upstream-secrets.yml
```

If no hotspot is configured, omit the two hotspot lines; the supervisor still
handles StarGate + 4G.

## Verify

```sh
e750-upstream status
e750-upstream tick --dry-run
ifstatus wwan; ifstatus wwan1
iw dev phy1-sta0 link
ip -br link show eth0
cat /tmp/e750-upstream.state
```

On the MT6000:

```sh
ip -br link show lan4
ip -4 -br a show lan4
uci get openmptcprouter.wan_auto_lan4.multipath
ip mptcp endpoint show | grep 192.168.8.2
```

When no upstream is healthy, expect `eth0` down and the MT6000 `lan4`/backup
disabled. When an upstream returns, expect `eth0` up and the MT6000 path
re-adopted as `backup`.

## Security

- StarGate and hotspot PSKs live in a root-only `/etc/config/e750_upstream`
  and a mode-0600 extra-vars file; they are never committed.
- The supervisor logs SSIDs and signals only, never PSKs.
- `no_log: true` covers the Ansible tasks that render or read the secrets.

## Known limits

- 4G must be healthy; the current `NO_SUBSCRIBER`/`mbim message timeout` needs
  the read-only modem diagnostic and a SIM/modem fix. The supervisor only
  retries `ifup` at most every 300 s.
- StarGate at −76 dBm may never meet the threshold; the supervisor will skip
  it and use the hotspot/4G until the signal improves.
- Switching Wi-Fi takes ~10–20 s; 4G is the bridge during that gap.
- The phone hotspot must be 2.4 GHz/WPA2 and broadcast its SSID.
- `wifi reload` writes UCI only on a switch, and the cooldown bounds flash wear.
