# E750 as the fleet's backup WAN

Status: live on the bench unit, 2026-12-01.

The GL-E750 is a small OpenWrt gateway. In this fleet it is the **backup WAN**
for the MT6000: its `eth0` LAN (`br-private`, `192.168.8.1/24`, DHCP pool
100–249) is plugged into the MT6000 **`lan4`**, and its uplink is either the
2.4 GHz **StarGate** STA (`wwan`, metric 9) or the 4G MBIM (`wwan1`, metric 13).
The MT6000 auto-detect role adopts `lan4` as `wan_auto_lan4` and the WAN cost
policy keeps it `backup`.

```text
E750 eth0 192.168.8.1/24  ──►  MT6000 lan4 192.168.8.2 (wan_auto_lan4, backup)
  │
  ├── phy1-sta0  StarGate 2.4 GHz  (wwan, metric 9)
  └── wwan0      4G MBIM           (wwan1, metric 13; NO_SUBSCRIBER on 2026-12-01)
```

## Live state (2026-12-01)

- Serial console: `/dev/ttyUSB4` on x280, `root@e750-lab`, OpenWrt 25.12.5.
- `lan4` was administratively down. Enabling it produced a 100 Mbps/full link
  and the E750 DHCPed **192.168.8.2** to the MT6000.
- The E750's `wireless.sta.key` did **not** match the MT6000's StarGate
  `sta24` key, so the 2.4 GHz STA could not associate.
- The 4G modem is present (`EM060K-GL`, APN `internet.eplus.de`) but
  `wwan1` is down with **`NO_SUBSCRIBER`** — a SIM/service issue outside IaC.
- The E750 AP (`TollGate-E750`) stays disabled: the single 2.4 GHz radio is
  STA-only, and mac80211 cannot run a useful AP on the same radio as the STA.
  The live UCI had `default_radio0.disabled='0'` on channel 1 while the STA
  needed StarGate's channel 11; that channel conflict produced association
  followed by a 4-way-handshake timeout. The role now disables the AP.

## What the role does

`roles/e750_wan`:

- reads the existing `wireless.sta.key`; if `e750_stargate_psk` (or
  `vault_e750_stargate_psk`) is supplied it replaces the key, otherwise it
  preserves the device key;
- sets the STA to the StarGate SSID, `psk2`, `network=wwan`, enabled;
- sets `network.wwan` to DHCP with `metric=9`;
- ensures the `private` DHCP pool exists and restarts dnsmasq;
- reloads Wi-Fi, waits for the association and DHCP lease, and fails unless
  the E750 can ping `1.1.1.1` (when `e750_require_uplink=true`);
- never changes `wwan1` (4G) or any BSBF/tproxy state.

The playbook also runs `roles/e750_network` first, so the firewall `wan` zone
contains exactly `wwan wwan1` and NAT/forwarding is reloaded.

## Apply

From x280 (the host with the E750 UART):

```sh
cd ~/e750-repair

# mode 0600, removed after the run
cat > /tmp/e750-stargate.psk.yml <<'EOF'
e750_stargate_psk: "<StarGate PSK>"
EOF
chmod 600 /tmp/e750-stargate.psk.yml

LC_ALL=C.UTF-8 ansible-playbook -i inventory/hosts.yml playbook-e750-wan.yml \
  -e device_serial_port=/dev/ttyUSB4 \
  -e @/tmp/e750-stargate.psk.yml

rm -f /tmp/e750-stargate.psk.yml
```

A later converge can omit the extra vars file; the role preserves the key that
is already on the device.

## Verify

From the E750 serial console:

```sh
iw dev phy1-sta0 link | grep -E 'SSID|freq|signal'
ip -4 -br a
ping -c2 -W2 1.1.1.1
ifstatus wwan | grep -E '"up"|"address"'
```

From the MT6000:

```sh
ip -4 -br a show lan4                 # expect 192.168.8.2
uci get openmptcprouter.wan_auto_lan4.multipath   # expect backup
ip mptcp endpoint show | grep 192.168.8.2         # backup subflow
ping -I lan4 -c2 1.1.1.1              # only after the E750 has an uplink
```

## Rollback

On the E750, disable the STA WAN and reload Wi-Fi:

```sh
uci set wireless.sta.disabled='1'
uci commit wireless
wifi reload
```

The MT6000 side is independent: disable/down `wan_auto_lan4` or remove the
cable. The MT6000 auto-detect watchdog will set the interface `disabled=1` on
carrier loss and the WAN cost policy keeps it backup.

## Security

The StarGate PSK, the 4G SIM credentials, and the BSBF UUID are secrets. They
are passed via a mode-0600 extra-vars file and are never committed. The role
uses `no_log: true` for every task that handles the key.

## Remaining blockers

- 4G is `NO_SUBSCRIBER`; a working SIM/data plan is required for a true
  independent backup. Until then the E750 backup path depends on StarGate.
- The E750's 5 GHz radio is the known uncalibrated `skip_otp` portal radio and
  is not used here.
- The E750 path is nested/redundant when both it and the MT6000 use StarGate;
  it stays `backup`, not primary.
