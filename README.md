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
| `~/ical-display` | iCal Display backend, `127.0.0.1:8789` | Docker Compose | CI on each `v*` tag of [owenmoogk/ical-display](https://github.com/owenmoogk/ical-display) |
| `~/skyblock-server` | Fabric Minecraft server | natively (`start_server.sh`) | `./deploy.sh` (pulls [owenmoogk/skyblock-server](https://github.com/owenmoogk/skyblock-server)) |

`cloudflared` (systemd service, token-based tunnel configured in the Cloudflare dashboard)
publishes `learnmcp.owenmoogk.com` → `localhost:8787`, `compiler.owenmoogk.com` → `localhost:8788`,
`ical.owenmoogk.com` → `localhost:8789`,
and the SSH hostname CI deploys through (behind a Cloudflare Access service token).

## Base setup

1. Ubuntu, user `owenmoogk` in the `sudo` and `docker` groups.
2. Docker Engine with the compose plugin.
3. `cloudflared` installed as a service with the tunnel token: `sudo cloudflared service install <token>`.
4. Router: forward UDP 51820 to this server (VPN).
5. GitHub CLI in `~/.local/bin/gh`, signed in with `gh auth login` (scopes `repo`, `workflow`,
   `read:packages`). The server pulls learn-mcp's private image with that token:
   `gh auth token | docker login ghcr.io -u owenmoogk --password-stdin`.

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

## Docker apps (learn-mcp, the-compiler, ical-display)

Both follow the same pattern; each repo's README has the details.

```
~/<app>/
  compose.yaml   installed by each deploy from the repo
  .env           TAG=vX.Y.Z, APP_UID=1001, APP_GID=1001
  deploy.sh      the deploy key's forced command (copy of the repo's deploy script)
  secrets.env    installed by each deploy from the repo's GitHub secrets (chmod 600)
  data/          the app's state, mounted into the container (and, read-only, into its backup service)
```

`yarn ver:patch` in the repo → CI builds the image, pushes it to `ghcr.io/owenmoogk/<app>:vX.Y.Z`,
then SSHes in. `~/.ssh/authorized_keys` pins each deploy key to its script:

```
restrict,command="/home/owenmoogk/learn-mcp/deploy.sh" ssh-ed25519 … learn-mcp GitHub deploy
command="/home/owenmoogk/the-compiler/deploy.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 … the-compiler-deploy
```

CI sends a bundle of the compose file and a `secrets.env` built from the repo's GitHub
secrets; the script installs both, sets `TAG`, pulls, restarts and rolls back if `/healthz` fails.
Day to day: `cd ~/<app> && docker compose ps | logs -f | restart`.

## Minecraft (`~/skyblock-server`)

Not containerised. The folder is a checkout of
[owenmoogk/skyblock-server](https://github.com/owenmoogk/skyblock-server), which holds its mods,
settings, datapacks and scripts; its README covers running, deploying and rebuilding it. Its own
`backup.sh` copies the whole folder (minus `.backupignore`) to the NAS nightly; see Backups.

The NAS share it backs up to is mounted at `/mnt/nas/minecraft` (systemd automount from
`/etc/fstab`, credentials in `/etc/nas-minecraft.cred`); the apps' backup services use it too.

## Where secrets and state live

| What | Examples | Lives in |
| --- | --- | --- |
| Fixed config set once | the-compiler's `SESSION_KEY` and GitHub App secret; learn-mcp's Waterloo login and SMTP password | GitHub secrets of each repo, written to `~/<app>/secrets.env` by each deploy. Change with `gh secret set NAME -R owenmoogk/<app>`, then release. GitHub never shows them again, so keep your own copy (password manager). |
| State the apps write | learn-mcp's LEARN cookies (`data/session.env`) and OAuth tokens (`data/oauth.json`); the-compiler's `data/` (bookmarks, sessions); ical-display's `data/` (calendars, sessions) | The server only, backed up nightly |
| VPN keys | `vpn/config/wg0.conf`, `wg0.json` (written by the web UI when adding devices), `vpn/.env` | The server only, backed up nightly |

## Backups

Each app owns its backup: what to copy, when and where is in the app's own repo, and this repo
only provides the NAS mount. The Docker apps (and the VPN, in `vpn/compose.yaml`) each run a
`backup` service next to the app, using
[offen/docker-volume-backup](https://offen.github.io/docker-volume-backup/). It has no network,
mounts the app's state read-only and writes one archive a night to the NAS, keeping 30 days:

| App | Time (UTC) | Archives | Defined in |
| --- | --- | --- | --- |
| skyblock-server | 03:00 | `skyblock-server/server_backup_*.tar.gz` | its `backup.sh`, run by the cron line below |
| the-compiler | 03:30 | `server-state/the-compiler/` | its `backend/deploy/compose.yaml` |
| learn-mcp | 03:35 | `server-state/learn-mcp/` | its `deploy/compose.yaml` |
| ical-display | 03:40 | `server-state/ical-display/` | its `backend/deploy/compose.yaml` |
| vpn | 03:45 | `server-state/vpn/` | `vpn/compose.yaml` |

```
0 3 * * * /home/owenmoogk/skyblock-server/backup.sh >> /home/owenmoogk/skyblock-server/backup.log 2>&1
```

A new app gets a backup by adding the same `backup` service to its compose file. Check one
with `cd ~/<app> && docker compose logs backup`; run one now with
`docker compose exec backup backup`.

To restore, stop the app and untar an archive into its folder with `--strip-components=1`:
the app archives hold `data/`, so `tar -xzf <archive> --strip-components=1 -C ~/<app>`.
The VPN archive holds `.env` and `config/`; put `.env` back in `~/homelab/vpn` as is and the
`config/` files back as root: `sudo cp config/wg0.* ~/homelab/vpn/config/`. Archives from before
Nov 28, 2026 (made by the old `backup-state.sh`) hold the contents of `data/` directly, so
untar those into `~/<app>/data` instead.

