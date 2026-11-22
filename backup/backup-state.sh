#!/bin/bash
# Nightly backup of state that only exists on this server, to the NAS. Run from cron
# (see the README). Backs up:
#   ~/learn-mcp/data      LEARN session cookies, OAuth clients and tokens
#   ~/the-compiler/data   bookmarks.json, sync state, login sessions
#   ~/homelab/vpn/config  WireGuard server and client keys (read through the container,
#                         since the files belong to root)
#   ~/homelab/vpn/.env    VPN host and web UI password hash
# Fixed config (secrets.env) is not backed up: it comes from GitHub secrets on each deploy.
set -uo pipefail

NAS_MOUNT="/mnt/nas/minecraft"   # CIFS mount of //nas.local/minecraft (see /etc/fstab)
NAS_DIR="${NAS_MOUNT}/server-state"
RETENTION_DAYS=30
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
NAME="state_backup_${TIMESTAMP}.tar.gz"

if ! ls "$NAS_MOUNT" > /dev/null 2>&1 || ! mountpoint -q "$NAS_MOUNT"; then
    echo "ERROR: NAS not mounted at ${NAS_MOUNT}, skipping backup" >&2
    exit 1
fi
mkdir -p "$NAS_DIR"

umask 077
WORK=$(mktemp -d /var/tmp/state-backup.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/state/vpn"

cp -a "$HOME/learn-mcp/data" "$WORK/state/learn-mcp"
cp -a "$HOME/the-compiler/data" "$WORK/state/the-compiler"
cp -a "$HOME/homelab/vpn/.env" "$WORK/state/vpn/.env"
if ! docker exec wg-easy tar -C /etc/wireguard -cf - . | tar -C "$WORK/state/vpn" -xf - --no-same-owner; then
    echo "ERROR: could not read the VPN config from the wg-easy container" >&2
    exit 1
fi

tar -C "$WORK/state" -czf "$WORK/$NAME" . || { echo "ERROR: tar failed" >&2; exit 1; }

if rsync -t "$WORK/$NAME" "$NAS_DIR/"; then
    echo "$(date -Is) copied to NAS: ${NAS_DIR}/${NAME} ($(du -h "$WORK/$NAME" | cut -f1))"
    find "$NAS_DIR" -maxdepth 1 -type f -name "state_backup_*.tar.gz" -mtime +$RETENTION_DAYS -delete
else
    echo "ERROR: failed to copy backup to NAS" >&2
    exit 1
fi
