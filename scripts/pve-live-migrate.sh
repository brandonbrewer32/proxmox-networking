#!/usr/bin/env bash
# pve-live-migrate.sh - move guests to another cluster node without
# shutting them down. Checks the target has the same bridges first,
# since a missing bridge is the #1 reason a live migration fails at
# the very end.
#
#   Running VM      -> qm migrate --online   (no downtime, RAM copied live)
#   Stopped VM      -> qm migrate            (offline)
#   Running CT      -> pct migrate --restart (LXC can't live-migrate: short restart)
#   Stopped CT      -> pct migrate
#
# Usage: pve-live-migrate.sh <target-node> <id...|--all> [options]
#   --all                 every running guest on this node (node evacuation)
#   --with-local-disks    copy local disks too (VMs; slower)
#   --net CIDR            use this subnet for migration traffic (VMs)
#   --skip-cts            leave containers alone (no restarts at all)
#   --dry-run             print the commands only
#
# Example: pve-live-migrate.sh pve2 101 102 --net 10.10.10.0/24
set -euo pipefail

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

[[ $# -ge 2 ]] || { sed -n '2,20p' "$0"; exit 1; }
TARGET=$1; shift
ALL=0 LOCAL=0 NET="" SKIPCT=0 DRY=0 IDS=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --all) ALL=1; shift ;;
    --with-local-disks) LOCAL=1; shift ;;
    --net) NET=${2:?}; shift 2 ;;
    --skip-cts) SKIPCT=1; shift ;;
    --dry-run) DRY=1; shift ;;
    [0-9]*) IDS+=("$1"); shift ;;
    *) die "unknown option: $1" ;;
  esac
done

SELF=$(hostname)
[[ $TARGET != "$SELF" ]] || die "target is this node"
pvesh get /nodes --output-format json | grep -oE '"node":"[^"]+"' | cut -d'"' -f4 \
  | grep -qx "$TARGET" || die "$TARGET is not a cluster member"
pvesh get "/nodes/$TARGET/status" >/dev/null 2>&1 || die "$TARGET is not reachable/online"

if [[ $ALL -eq 1 ]]; then
  mapfile -t IDS < <(
    qm list 2>/dev/null | awk '$3=="running"{print $1}'
    pct list 2>/dev/null | awk '$2=="running"{print $1}'
  )
fi
[[ ${#IDS[@]} -gt 0 ]] || die "no guests selected"

# Bridges that exist on the target (plus SDN VNets, which exist cluster-wide)
TBR=$(pvesh get "/nodes/$TARGET/network" --type any_bridge --output-format json \
       | grep -oE '"iface":"[^"]+"' | cut -d'"' -f4)
VNETS=$(sed -n 's/^vnet: *//p' /etc/pve/sdn/vnets.cfg 2>/dev/null || true)

bridges_of() { sed -n '/^\[/q; s/^net[0-9]*:.*bridge=\([^,]*\).*/\1/p' "$1" | sort -u; }

run() { echo "+ $*"; [[ $DRY -eq 1 ]] || "$@"; }

FAILED=()
for ID in "${IDS[@]}"; do
  if   [[ -f /etc/pve/qemu-server/$ID.conf ]]; then KIND=vm; CONF=/etc/pve/qemu-server/$ID.conf
  elif [[ -f /etc/pve/lxc/$ID.conf ]];        then KIND=ct; CONF=/etc/pve/lxc/$ID.conf
  else echo "SKIP $ID: not on this node"; FAILED+=("$ID"); continue; fi

  missing=""
  for b in $(bridges_of "$CONF"); do
    grep -qx "$b" <<<"$TBR"$'\n'"$VNETS" || missing+=" $b"
  done
  if [[ -n $missing ]]; then
    echo "SKIP $ID: bridge(s)$missing missing on $TARGET"; FAILED+=("$ID"); continue
  fi

  if [[ $KIND == vm ]]; then
    STATE=$(qm status "$ID" | awk '{print $2}')
    args=(qm migrate "$ID" "$TARGET")
    [[ $STATE == running ]] && args+=(--online)
    [[ $LOCAL -eq 1 ]] && args+=(--with-local-disks)
    [[ -n $NET ]] && args+=(--migration_network "$NET")
    info "VM $ID ($STATE) -> $TARGET"
  else
    STATE=$(pct status "$ID" | awk '{print $2}')
    if [[ $STATE == running && $SKIPCT -eq 1 ]]; then echo "SKIP CT $ID (--skip-cts)"; continue; fi
    args=(pct migrate "$ID" "$TARGET")
    [[ $STATE == running ]] && args+=(--restart --timeout 120)
    info "CT $ID ($STATE) -> $TARGET$([[ $STATE == running ]] && echo '  [restart migration: brief downtime]')"
  fi
  run "${args[@]}" || FAILED+=("$ID")
done

echo
if [[ ${#FAILED[@]} -eq 0 ]]; then info "All done"; else info "Not migrated: ${FAILED[*]}"; exit 1; fi
