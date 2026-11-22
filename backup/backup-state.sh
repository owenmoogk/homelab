#!/bin/bash
# Nightly backup of state that only exists on this server, to the NAS. Run from cron
# (see the README). Each app gets its own archive and folder, so one can be restored or
# kept longer without touching the others:
#   server-state/<app>/<app>_<timestamp>.tar.gz
# Fixed config (secrets.env) is not backed up: it comes from GitHub secrets on each deploy.
set -uo pipefail

# One line per app: "<name> <source>". The source is a directory whose contents are
# archived, or the name of a stage_* function below for anything that needs more work.
APPS=(
    "the-compiler $HOME/the-compiler/data"   # bookmarks.json, login sessions
    "learn-mcp    $HOME/learn-mcp/data"      # LEARN session cookies, OAuth clients and tokens
    "vpn          stage_vpn"                 # WireGuard keys and .env
)

NAS_MOUNT="/mnt/nas/minecraft"   # CIFS mount of //nas.local/minecraft (see /etc/fstab)
NAS_DIR="${NAS_MOUNT}/server-state"
RETENTION_DAYS=30
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")

# ~/homelab/vpn/.env plus /etc/wireguard as config/, laid out like ~/homelab/vpn. The
# WireGuard files belong to root, so they are read through the container.
stage_vpn() {
    local dest="$1"
    cp -a "$HOME/homelab/vpn/.env" "$dest/.env" || return 1
    mkdir -p "$dest/config"
    docker exec wg-easy tar -C /etc/wireguard -cf - . | tar -C "$dest/config" -xf - --no-same-owner
}

if ! ls "$NAS_MOUNT" > /dev/null 2>&1 || ! mountpoint -q "$NAS_MOUNT"; then
    echo "ERROR: NAS not mounted at ${NAS_MOUNT}, skipping backup" >&2
    exit 1
fi

umask 077
WORK=$(mktemp -d /var/tmp/state-backup.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

backup_app() {
    local app="$1" source="$2"
    local stage="$WORK/$app" name="${app}_${TIMESTAMP}.tar.gz" dest="$NAS_DIR/$app"
    mkdir -p "$stage"

    if [[ "$source" == /* ]]; then
        cp -a "$source/." "$stage/" || { echo "ERROR: $app: could not copy $source" >&2; return 1; }
    else
        "$source" "$stage" || { echo "ERROR: $app: $source failed" >&2; return 1; }
    fi

    tar -C "$stage" -czf "$WORK/$name" . || { echo "ERROR: $app: tar failed" >&2; return 1; }
    mkdir -p "$dest" || { echo "ERROR: $app: could not create $dest" >&2; return 1; }
    rsync -t "$WORK/$name" "$dest/" || { echo "ERROR: $app: failed to copy backup to NAS" >&2; return 1; }

    echo "$(date -Is) copied to NAS: ${dest}/${name} ($(du -h "$WORK/$name" | cut -f1))"
    find "$dest" -maxdepth 1 -type f -name "${app}_*.tar.gz" -mtime +$RETENTION_DAYS -delete
}

failed=()
for entry in "${APPS[@]}"; do
    read -r app source <<< "$entry"
    backup_app "$app" "$source" || failed+=("$app")
done

# Combined archives from before the per-app split; this line can go once none are left.
find "$NAS_DIR" -maxdepth 1 -type f -name "state_backup_*.tar.gz" -mtime +$RETENTION_DAYS -delete

if (( ${#failed[@]} )); then
    echo "$(date -Is) ERROR: backup failed for: ${failed[*]}" >&2
    exit 1
fi
