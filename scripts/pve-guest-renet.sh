#!/usr/bin/env bash
# pve-guest-renet.sh - move a running VM or container NIC to another
# bridge and/or VLAN without rebooting it. The Proxmox version of
# "docker network disconnect + connect".
#
# Keeps the MAC address and every other NIC option (model, firewall,
# rate, queues, mtu), so the guest OS sees the same NIC.
#
# Usage: pve-guest-renet.sh <id> <netN> <bridge> [vlan|none] [options]
#   --bounce        drop the link for 3s after the move so the guest's
#                   DHCP client asks for a new lease (VMs only)
#   --ip CIDR|dhcp  new IP for a container NIC (e.g. 10.0.30.5/24)
#   --gw IP         new gateway for a container NIC
#   --dry-run       print the command, change nothing
#
# Examples:
#   pve-guest-renet.sh 101 net0 vmbr0 30 --bounce
#   pve-guest-renet.sh 200 net0 vmbr1 none --ip dhcp
set -euo pipefail

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[[ $# -ge 3 ]] || { sed -n '2,19p' "$0"; exit 1; }
ID=$1 NIC=$2 BR=$3; shift 3
TAG=""
if [[ $# -gt 0 && $1 != --* ]]; then TAG=$1; shift; fi
BOUNCE=0 DRY=0 IP="" GW=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --bounce) BOUNCE=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --ip) IP=${2:?}; shift 2 ;;
    --gw) GW=${2:?}; shift 2 ;;
    *) die "unknown option: $1" ;;
  esac
done

[[ $ID =~ ^[0-9]+$ ]] || die "id must be numeric"
[[ $NIC =~ ^net[0-9]+$ ]] || die "nic must look like net0"
[[ -z $TAG || $TAG == none || ( $TAG =~ ^[0-9]+$ && $TAG -ge 1 && $TAG -le 4094 ) ]] \
  || die "vlan must be 1-4094 or 'none'"

# Which kind of guest, on this node?
if [[ -f /etc/pve/qemu-server/$ID.conf ]]; then
  KIND=vm; CLI=qm; HOSTIF_PREFIX=tap
elif [[ -f /etc/pve/lxc/$ID.conf ]]; then
  KIND=ct; CLI=pct; HOSTIF_PREFIX=veth
else
  die "guest $ID not found on this node (run this on the node that hosts it)"
fi
[[ ($KIND == vm) || $BOUNCE -eq 0 ]] || die "--bounce is for VMs; containers get IPs via --ip"
[[ ($KIND == ct) || ( -z $IP && -z $GW ) ]] || die "--ip/--gw are container options; for a VM change the IP inside the guest"

CUR=$($CLI config "$ID" --current | sed -n "s/^${NIC}: //p")
[[ -n $CUR ]] || die "$ID has no $NIC"

# Target bridge checks
ip link show "$BR" type bridge >/dev/null 2>&1 || die "bridge $BR does not exist on this node"
IS_VNET=0
grep -qE "^vnet: *${BR}\$" /etc/pve/sdn/vnets.cfg 2>/dev/null && IS_VNET=1
if [[ -n $TAG && $TAG != none ]]; then
  [[ $IS_VNET -eq 0 ]] || die "$BR is an SDN VNet; the VLAN comes from the VNet, so pass 'none'"
  if [[ $(cat "/sys/class/net/$BR/bridge/vlan_filtering" 2>/dev/null) != 1 ]]; then
    echo "WARNING: $BR is not VLAN-aware. Proxmox will build a ${BR}v${TAG} helper bridge."
    echo "         Works, but VLAN-aware bridges are cleaner (bridge-vlan-aware yes)."
  fi
fi

# Rebuild the NIC string: keep everything except the keys we're changing
IFS=',' read -ra parts <<<"$CUR"
out=()
for p in "${parts[@]}"; do
  case $p in
    bridge=*|tag=*) ;;
    ip=*) [[ -n $IP ]] || out+=("$p") ;;
    gw=*) [[ -n $GW ]] || out+=("$p") ;;
    *) out+=("$p") ;;
  esac
done
out+=("bridge=$BR")
[[ -n $TAG && $TAG != none ]] && out+=("tag=$TAG")
[[ -n $IP ]] && out+=("ip=$IP")
[[ -n $GW ]] && out+=("gw=$GW")
NEWNIC=$(IFS=','; echo "${out[*]}")

info "Guest:  $KIND $ID ($($CLI status "$ID"))"
info "Before: $NIC: $CUR"
info "After:  $NIC: $NEWNIC"
if [[ $DRY -eq 1 ]]; then
  echo "$CLI set $ID --$NIC '$NEWNIC'"
  exit 0
fi

$CLI set "$ID" --"$NIC" "$NEWNIC"

# Did it hot-apply, or is it parked as a pending change?
if $CLI pending "$ID" 2>/dev/null | grep -qE "^new +${NIC}:"; then
  echo "WARNING: change is PENDING, not live. Hotplug for network is probably off"
  echo "         (VM: Options > Hotplug > Network). It applies at next full stop/start."
  exit 2
fi

if [[ $BOUNCE -eq 1 ]]; then
  info "Bouncing link so the guest re-requests DHCP"
  $CLI set "$ID" --"$NIC" "${NEWNIC},link_down=1"
  sleep 3
  $CLI set "$ID" --"$NIC" "$NEWNIC"
fi

# Known quirk: a tag change can bring up a NIC that had link_down=1
if [[ $NEWNIC == *link_down=1* ]]; then
  echo "NOTE: $NIC has link_down=1. A VLAN change can re-enable the link on some"
  echo "      versions; check with: ip link show ${HOSTIF_PREFIX}${ID}i${NIC#net}"
fi

N=${NIC#net}
info "Host side now:"
bridge link show | grep -E "(${HOSTIF_PREFIX}${ID}i${N}|fwpr${ID}p${N})[@: ]" || true
bridge vlan show 2>/dev/null | grep -A2 -E "(${HOSTIF_PREFIX}${ID}i${N}|fwpr${ID}p${N})( |$)" || true
info "Done. If the VLAN changed subnets, the guest needs an IP in the new one."
