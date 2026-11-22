# homelab

How the home server (`minecraft-server`, Ubuntu) is set up, so it can be rebuilt.
Secrets and state are not in this repo (see `.gitignore`); back them up separately.

## What runs where

Each app has its own folder in the home directory:

| Folder | What | How it runs | Deployed by |
| --- | --- | --- | --- |
| `~/homelab/vpn` | WireGuard VPN + web UI (wg-easy) | Docker Compose (`vpn/compose.yaml`) | by hand |
| `~/learn-mcp` | Waterloo LEARN MCP server, `127.0.0.1:8787` | Docker Compose | CI on each `v*` tag of [owenmoogk/learn-mcp](https://github.com/owenmoogk/learn-mcp) |
| `~/the-compiler` | The Compiler backend, `127.0.0.1:8788` | Docker Compose | CI on each `v*` tag of [owenmoogk/the-compiler](https://github.com/owenmoogk/the-compiler) |
| `~/skyblock-server` | Fabric Minecraft server | natively (`start_server.sh`) | by hand |

`cloudflared` (systemd service, token-based tunnel configured in the Cloudflare dashboard)
publishes `learnmcp.owenmoogk.com` → `localhost:8787`, `compiler.owenmoogk.com` → `localhost:8788`,
and the SSH hostname CI deploys through (behind a Cloudflare Access service token).

## Base setup

1. Ubuntu, user `owenmoogk` in the `sudo` and `docker` groups.
2. Docker Engine with the compose plugin.
3. `cloudflared` installed as a service with the tunnel token: `sudo cloudflared service install <token>`.
4. Router: forward UDP 51820 to this server (VPN).
5. `docker login ghcr.io -u owenmoogk` with a classic token that has only `read:packages`
   (learn-mcp's image is private).

## VPN (`vpn/`)

```sh
cd ~/homelab/vpn
cp .env.example .env && chmod 600 .env   # fill in WG_HOST, WAN_IF, PASSWORD_HASH
echo 'net.ipv4.ip_forward=1' | sudo tee /etc/sysctl.d/99-wg-easy.conf && sudo sysctl --system
docker compose up -d
```

`config/` holds `wg0.conf` and `wg0.json` (server and client keys, owned by root). Restoring
a backup of it keeps existing client profiles working; starting without one creates a new VPN.
Web UI: `http://<server>:51821`. Upgrade: change the image tag, then `docker compose pull && docker compose up -d`.

## Docker apps (learn-mcp, the-compiler)

Both follow the same pattern; each repo's README has the details.

```
~/<app>/
  compose.yaml   installed by each deploy from the repo
  .env           TAG=vX.Y.Z, APP_UID=1001, APP_GID=1001
  deploy.sh      the deploy key's forced command (copy of the repo's deploy script)
  data/          the app's state, mounted into the container
  secrets.env    the-compiler only (chmod 600)
```

`yarn ver:patch` in the repo → CI builds the image, pushes it to `ghcr.io/owenmoogk/<app>:vX.Y.Z`,
then SSHes in. `~/.ssh/authorized_keys` pins each deploy key to its script:

```
restrict,command="/home/owenmoogk/learn-mcp/deploy.sh" ssh-ed25519 … learn-mcp GitHub deploy
command="/home/owenmoogk/the-compiler/deploy.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 … the-compiler-deploy
```

The script installs the compose file, sets `TAG`, pulls, restarts and rolls back if `/healthz` fails.
Day to day: `cd ~/<app> && docker compose ps | logs -f | restart`.

## Minecraft (`~/skyblock-server`)

Not containerised. The NAS share is mounted at `/mnt/nas/minecraft` (systemd automount,
credentials in `/etc/nas-minecraft.cred`). Cron (`crontab -e`):

```
0 3 * * * /home/owenmoogk/skyblock-server/backup.sh >> /home/owenmoogk/skyblock-server/backup.log 2>&1
```

`backup.sh` copies the whole folder (minus `.backupignore`) to `nas.local:minecraft/skyblock-server`.

## Backups to keep off the server

- `~/homelab/vpn/config/` and `~/homelab/vpn/.env`
- `~/learn-mcp/data/`, `~/the-compiler/data/`, `~/the-compiler/secrets.env`
- `~/skyblock-server` (already backed up to the NAS nightly)
