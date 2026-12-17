#!/usr/bin/env bash
# pve-net-map.sh - show where every guest NIC on this node is plugged in.
# The Proxmox version of "docker network inspect": one line per NIC with
# its bridge, VLAN, MAC, host-side port and link state.
#
# Usage: pve-net-map.sh [bridge]   (optional filter, e.g. vmbr0)
set -euo pipefail
FILTER=${1:-}

printf '%-6s %-3s %-18s %-5s %-8s %-6s %-17s %-14s %s\n' \
  ID TYP NAME NIC BRIDGE VLAN MAC HOST-PORT LINK

row() { # kind id conf
  local kind=$1 id=$2 conf=$3 name prefix
  if [[ $kind == vm ]]; then
    name=$(sed -n '/^\[/q; s/^name: //p' "$conf"); prefix=tap
  else
    name=$(sed -n '/^\[/q; s/^hostname: //p' "$conf"); prefix=veth
  fi
  # only the live config: stop at the first [snapshot] section
  sed -n '/^\[/q; /^net[0-9]*:/p' "$conf" | while IFS= read -r line; do
    local nic=${line%%:*} v=${line#*: } br tag mac port link
    br=$(grep -oE 'bridge=[^,]+' <<<"$v" | cut -d= -f2)
    tag=$(grep -oE '(^|,)tag=[^,]+' <<<"$v" | cut -d= -f2); tag=${tag:--}
    mac=$(grep -oE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' <<<"$v" | head -1)
    [[ -n $FILTER && $br != "$FILTER" ]] && continue
    port="${prefix}${id}i${nic#net}"
    if [[ -e /sys/class/net/$port ]]; then
      link=$(cat "/sys/class/net/$port/operstate")
      # firewall on? then the bridge port is fwprXpN, not the tap/veth
      [[ -e /sys/class/net/fwpr${id}p${nic#net} ]] && port="fwpr${id}p${nic#net}"
    else
      link=stopped
    fi
    [[ $v == *link_down=1* ]] && link="$link/admin-down"
    printf '%-6s %-3s %-18.18s %-5s %-8s %-6s %-17s %-14s %s\n' \
      "$id" "$kind" "$name" "$nic" "$br" "$tag" "$mac" "$port" "$link"
  done
}

shopt -s nullglob
for f in /etc/pve/qemu-server/*.conf; do id=${f##*/}; row vm "${id%.conf}" "$f"; done
for f in /etc/pve/lxc/*.conf;        do id=${f##*/}; row ct "${id%.conf}" "$f"; done
