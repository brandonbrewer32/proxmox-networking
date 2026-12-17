#!/usr/bin/env bash
# pve-net-apply.sh - apply /etc/network/interfaces changes live (no reboot)
# with a dead-man's-switch rollback, like Cisco's "reload in 5".
#
#   1. backs up the current config
#   2. syntax-checks and dry-runs the new one
#   3. arms a systemd timer that restores the backup
#   4. applies with ifreload -a
#   5. you confirm you still have access, or it rolls back by itself
#
# Usage: pve-net-apply.sh [-t SECONDS] [--use-pending] [-y]
#   -t SECONDS      rollback window (default 120)
#   --use-pending   promote the GUI's interfaces.new before applying
#   -y              skip the "apply?" prompt (you still must confirm after)
#
# Run it inside tmux or screen. If your SSH session drops, the timer
# still fires and restores the old config.
set -euo pipefail

CFG=/etc/network/interfaces
NEW=/etc/network/interfaces.new
BKDIR=/root/net-backups
UNIT=pve-net-rollback
TIMEOUT=120
USE_PENDING=0
ASSUME_YES=0

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

while [[ $# -gt 0 ]]; do
  case $1 in
    -t) TIMEOUT=${2:?}; shift 2 ;;
    --use-pending) USE_PENDING=1; shift ;;
    -y) ASSUME_YES=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "run as root"
command -v ifreload >/dev/null || die "ifreload not found (needs ifupdown2, the PVE 7+ default)"
[[ $TIMEOUT =~ ^[0-9]+$ ]] || die "-t needs a number of seconds"

if [[ -z ${TMUX:-}${STY:-} ]]; then
  echo "WARNING: not inside tmux/screen. The rollback still works if SSH drops,"
  echo "         but you'll lose this prompt."
fi

# 1. Back up
mkdir -p "$BKDIR"
BK="$BKDIR/interfaces.$(date +%F_%H%M%S)"
cp -a "$CFG" "$BK"
info "Backup saved: $BK"

# GUI edits land in interfaces.new until you press Apply Configuration
if [[ -f $NEW ]]; then
  if [[ $USE_PENDING -eq 1 ]]; then
    info "Promoting GUI pending changes (interfaces.new)"
    cp -a "$NEW" "$CFG"
  else
    echo "NOTE: $NEW exists (unapplied GUI changes). Rerun with --use-pending to"
    echo "      apply those, or delete it. Continuing with $CFG as-is."
  fi
fi

# 2. Check
info "Diff (backup -> new):"
diff -u "$BK" "$CFG" || true
info "Syntax check"
if ! ifreload -a -s; then
  cp -a "$BK" "$CFG"
  die "syntax check failed; original config restored"
fi
info "Dry run (what ifreload would change)"
ifreload -a -n -v 2>&1 | tail -n 40 || echo "(dry run errored; some ifupdown2 builds have a --no-act bug, continuing)"

if [[ $ASSUME_YES -ne 1 ]]; then
  read -rp "Apply now? [y/N] " a
  [[ $a == [yY] ]] || { cp -a "$BK" "$CFG"; info "Aborted, original restored"; exit 0; }
fi

# 3. Arm the rollback timer (independent of this shell)
systemctl stop "$UNIT.timer" 2>/dev/null || true
systemctl reset-failed "$UNIT.service" "$UNIT.timer" 2>/dev/null || true
systemd-run --quiet --unit="$UNIT" --on-active="${TIMEOUT}s" \
  /bin/sh -c "cp -a '$BK' '$CFG' && ifreload -a && logger -t $UNIT 'network config rolled back to $BK'"
info "Rollback armed: fires in ${TIMEOUT}s unless you confirm"

rollback_now() {
  systemctl stop "$UNIT.timer" 2>/dev/null || true
  cp -a "$BK" "$CFG"
  ifreload -a
  info "Rolled back to $BK"
}

# 4. Apply
if ! ifreload -a; then
  echo "ifreload reported errors; rolling back now"
  rollback_now
  exit 1
fi
[[ -f $NEW && $USE_PENDING -eq 1 ]] && rm -f "$NEW"
info "Applied. Check from a SECOND session: ping the gateway, open https://<host>:8006"

# 5. Confirm
ans=""
read -t "$TIMEOUT" -rp "Type 'keep' within ${TIMEOUT}s to keep the change: " ans || true
echo
if [[ $ans == keep ]]; then
  systemctl stop "$UNIT.timer"
  info "Kept. Rollback disarmed. Backup stays at $BK"
else
  rollback_now
fi
