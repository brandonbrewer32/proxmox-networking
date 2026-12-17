# Proxmox networking

A visual study guide to Proxmox VE networking. Open `index.html` in a browser; it's a single self-contained page. The four bash scripts in `scripts/` handle network changes without rebooting guests.

**Live guide:** [proxmox-networking][8]

![Proxmox host topology: guests, tap/veth ports, VLAN-aware bridge, LACP bond, switch trunk](screenshots/topology.png)

## What's inside

- **Port names:** what `tap101i0`, `veth200i0`, `fwbr`/`fwpr`, `vmbr0v20` and friends are, and where each one plugs in.
- **Traffic flows:** seven packet paths drawn step by step (VM to internet, same-VLAN, inter-VLAN hairpin, NAT lab bridge, firewall, live migration, admin GUI), each with `tcpdump` commands to watch it live.
- **Device types:** the six entries in **System › Network › Create** (Linux Bridge, Bond, VLAN; OVS Bridge, Bond, IntPort) with a diagram, config and inspect commands for each, plus a Linux vs OVS comparison.
- **Bridge configs:** five copy-ready `/etc/network/interfaces` layouts.
- **Interfaces options:** every common option in `/etc/network/interfaces`, filterable, with an example per group.
- **Linux ⇄ OVS converter:** convert either direction. Paste your config, get the other version, a change list, warnings, and a copy-paste install block that backs up first, validates each step and writes a `revert.sh`.
- **Service ports, live-or-reboot table, command builder and quick reference.**

## Screenshots

**Traffic flow** (inter-VLAN hairpin shown): the packet leaves on VLAN 20 and comes back on VLAN 30

![Inter-VLAN traffic flow diagram with numbered steps](screenshots/traffic-flow.png)

**Linux vs Open vSwitch:** each Linux device type and its OVS counterpart

![Linux and OVS device types paired by role](screenshots/linux-vs-ovs.png)

**OVS Bridge:** first packet goes to ovs-vswitchd, the rest stay in the kernel datapath

![OVS bridge diagram showing the upcall to ovs-vswitchd](screenshots/device-types.png)

**Linux ⇄ OVS converter:** pick a direction, paste on the left, converted config on the right

![Converter with Linux config input and OVS output](screenshots/converter.png)

## Scripts

Copy to each node and make them executable:

```bash
install -m 0755 scripts/pve-*.sh /usr/local/sbin/
```

| Script | What it does |
| --- | --- |
| `pve-net-map.sh` | Lists every guest NIC on the node: bridge, VLAN, MAC, host port, link state |
| `pve-guest-renet.sh` | Moves a running guest's NIC to another bridge or VLAN, keeps the MAC, can bounce the link for DHCP |
| `pve-net-apply.sh` | Applies `/etc/network/interfaces` live with `ifreload`, behind a systemd auto-rollback timer |
| `pve-live-migrate.sh` | Checks the target node has the guest's bridges, then live-migrates (or `--all` to empty a node) |

Every script supports `--dry-run` or prompts before changing anything. Test on one node before rolling out across a cluster.

## Related

- [docker-networking][9] - Docker network drivers, built in the same style
- [nginx-generator][10] - visual NGINX config generator
- [osi-network-troubleshooting-guide][11] - layer-by-layer troubleshooting

## Credits

- Engineered by: Brandon Brewer
- Coded by: Claude (Opus 5.5)

## Resources

- [Proxmox wiki: Network Configuration][1] - bridges, bonds, VLANs and the interfaces file
- [Proxmox wiki: Open vSwitch][2] - OVS install and example configs
- [Proxmox firewall docs][3] - includes the full table of ports Proxmox VE uses
- [Proxmox SDN docs][4] - zones and VNets
- [qm man page][5] - every `qm set` and `qm migrate` option
- [ifreload(8)][6] - the `--no-act` and `--syntax-check` flags the apply script uses
- [ifupdown-addons-interfaces(5)][7] - every option ifupdown2 understands

[1]: https://pve.proxmox.com/wiki/Network_Configuration
[2]: https://pve.proxmox.com/wiki/Open_vSwitch
[3]: https://pve.proxmox.com/pve-docs/chapter-pve-firewall.html
[4]: https://pve.proxmox.com/pve-docs/chapter-pvesdn.html
[5]: https://pve.proxmox.com/pve-docs/qm.1.html
[6]: https://manpages.debian.org/testing/ifupdown2/ifreload.8
[7]: https://manpages.debian.org/testing/ifupdown2/ifupdown-addons-interfaces.5.en.html
[8]: https://brandonbrewer32.github.io/proxmox-networking/
[9]: https://github.com/brandonbrewer32/docker-networking
[10]: https://github.com/brandonbrewer32/nginx-generator
[11]: https://github.com/brandonbrewer32/osi-network-troubleshooting-guide
