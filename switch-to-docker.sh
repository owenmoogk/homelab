#!/usr/bin/env bash
# One-time switch from systemd services to Docker Compose (Nov 2026). Safe to delete afterwards.
# Stops learnmcp/compiler, moves their data into ~/<app>/data, starts the containers and,
# if both answer /healthz, removes the old units and sudoers rules. If either fails, it puts
# the data back and restarts the systemd services. Then it moves the VPN to ~/homelab/vpn.
set -euo pipefail
cd "$HOME"

healthy() { for _ in $(seq 1 20); do sleep 2; curl -fsS "http://127.0.0.1:$1/healthz" >/dev/null 2>&1 && return 0; done; return 1; }

sudo -v

echo "== Stopping the systemd services"
sudo systemctl disable --now learnmcp compiler

echo "== Moving data"
mv ~/.learn_cookies.env ~/learn-mcp/data/learn_cookies.env
mv ~/.local/share/d2l-mcp/oauth.json ~/learn-mcp/data/oauth.json
mv ~/.local/share/the-compiler/* ~/the-compiler/data/

echo "== Starting containers"
(cd ~/learn-mcp && docker compose up -d)
(cd ~/the-compiler && docker compose up -d)

if healthy 8787 && healthy 8788; then
  echo "== Both containers are healthy; removing the old services"
  sudo rm -f /etc/systemd/system/learnmcp.service /etc/systemd/system/compiler.service \
    /etc/sudoers.d/learnmcp /etc/sudoers.d/compiler
  sudo systemctl daemon-reload
  rmdir ~/.local/share/d2l-mcp ~/.local/share/the-compiler 2>/dev/null || true
  rm -rf ~/.config/the-compiler   # now ~/the-compiler/secrets.env
else
  echo "!! A container did not pass its health check; going back to systemd" >&2
  (cd ~/learn-mcp && docker compose logs --tail 30; docker compose down) || true
  (cd ~/the-compiler && docker compose logs --tail 30; docker compose down) || true
  mv ~/learn-mcp/data/learn_cookies.env ~/.learn_cookies.env
  mv ~/learn-mcp/data/oauth.json ~/.local/share/d2l-mcp/oauth.json
  mv ~/the-compiler/data/* ~/.local/share/the-compiler/
  sudo systemctl enable --now learnmcp compiler
  exit 1
fi

echo "== Moving the VPN to ~/homelab/vpn (a few seconds of VPN downtime)"
docker stop wg-easy >/dev/null && docker rm wg-easy >/dev/null
sudo mv ~/.wg-easy ~/homelab/vpn/config
(cd ~/homelab/vpn && docker compose up -d)
sleep 8
docker ps --filter name=^/wg-easy$ --format '{{.Names}}: {{.Status}}'
mv ~/vpn/backups ~/homelab/vpn/backups && rm ~/vpn/vpn_up.sh && rmdir ~/vpn

echo
echo "Done. Docker now runs:"
docker ps --format '  {{.Names}}  {{.Status}}'
