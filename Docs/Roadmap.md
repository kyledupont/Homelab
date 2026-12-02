# Roadmap: December 2026 build phase

Approved 2026-12-01. These are **planned** changes; nothing below is deployed yet. As each piece lands,
move its details into the topical doc (Architecture, Storage, Network, Ansible, Terraform) and check it off here.

## Findings from the 2026-12-01 audit

### RAM (allocated vs used)

| Guest | Allocated | Used (excl. cache) | Notes |
|---|---|---|---|
| automation01 | 8 GB | 2.5 GB | n8n, uptime-kuma, grafana, pi-hole, etc. No swap |
| truenas01 | 8 GB | not measured | ZFS ARC uses spare RAM by design |
| plex01 | 4 GB | 1.2 GB | Plex + Jellyfin eval |
| classcompass01 | 2 GB | 0.9 GB | `next build` needs about 1.5–2.5 GB, so builds can be OOM-killed. Fixed by building in CI; the app itself uses ~110 MB |
| **Total** | **22 GB of 32 GB** (now 28 GB with agents01 + classcompass01 at 4 GB; 26 GB once classcompass01 is back to 2 GB) | | Host after changes: 31 GB usable, 25 GB used, 6 GB available, 2.9 GB of host swap in use, i9-9900K x16 |

### Backups

Docs/Storage.md says backups are "not yet implemented", and the audit confirmed that. No VM had a backup cron
or timer. Only automation01's Postgres (`tank/postgres`) and plex01's media (`tank/media`) live on TrueNAS.
Everything in local Docker volumes was unprotected: n8n data, Portainer, Uptime Kuma, Grafana, Prometheus,
Pi-hole, Plex and Jellyfin config. The `tank` mirror guards against a dead disk, not against deletion
or corruption.

## Planned work

### 1. Backups
- [x] TrueNAS: create dataset `tank/backups`, export via NFS to the Proxmox host only (maproot root, 2026-12-01)
- [x] Proxmox: storage `truenas-backups` (NFS 192.168.1.40:/mnt/tank/backups, content: backup)
- [x] Proxmox: job `nightly-truenas`, 02:00, VMs 100,101,102,103, snapshot mode, zstd, keep 7 daily / 4 weekly. truenas01 excluded. Test backup of classcompass01 OK (6.8 GB, 2026-12-01)
- [x] TrueNAS: one daily recursive snapshot task on `tank` (00:00, keep 2 weeks), covering postgres, backups, media, Documents
- [ ] Test one restore end to end
- [ ] Later: offsite copy of Postgres and VM backups (e.g. Backblaze B2 via TrueNAS Cloud Sync)
- [x] Checked: TrueNAS had no snapshot tasks; Proxmox has no NFS backup storage (only `local`)

### 2. RAM
- [x] classcompass01: build the image in CI (GHCR) and keep 2 GB (chosen over 4 GB; see Docs/Ansible.md "Image built in CI")
- [ ] 2 GB swapfile on every Docker VM via Ansible
- [ ] Measure the Proxmox host (`free -m`, `qm list`, `dmidecode -t 16 -t 17`, ARC stats) before buying RAM.
      Planned total after changes is about 28 GB of 32. Revisit when Immich lands.

### 3. agents01: Hermes Agent + Herdr
- New VM `agents01` (2 vCPU / 4 GB / 40 GB), Terraform clone of template 9000, same pattern as classcompass01
- Kept separate from automation01 on purpose: an agent that can run shell commands must not share a host
  with the Ansible runner, the vault password, or the Docker socket (least privilege)
- **Hermes Agent** (Nous Research, MIT): installed by Ansible role as a non-sudo `hermes` user; gateway as a
  systemd service; Discord bot limited to one private channel and Kyle's Discord user ID
- **Herdr** (herdr.dev, Apache-2.0): `herdr-core` (`hc`) on agents01 keeps agent terminals alive. The desktop
  and mobile apps connect over SSH, with no Herdr account or relay. Run Hermes / Claude Code sessions under it
- Secrets in `Ansible/host_vars/agents01/vault.yml`: Discord bot token, LLM API key, allowed user IDs,
  Tailscale auth key. Set a spend cap at the LLM provider
- Control paths: Discord → Hermes gateway; desktop/phone → Herdr over Tailscale SSH

### 4. Remote access: Tailscale
Chosen over Twingate: free personal tier, headless auth keys, ACLs as code, and Herdr's mobile app
discovers Tailscale devices directly.
- [x] ACL: tag owners for `tag:homelab`, `tag:agent`
- [x] Subnet router on automation01 advertising `192.168.1.0/24`, approved in the admin console
- [x] Per-host Tailscale on agents01 as `tag:agent`, with Tailscale SSH allowed only from Kyle's user
- [x] Auth keys: tagged, single-use, 1-day expiry, used once by hand (not stored)
- [ ] Phone + desktop logged into the tailnet

## Build status (2026-12-01)

Code is written (PR `feat/dec-roadmap-build`). None of it runs automatically: the new playbooks aren't
wired into CI. Order of operations, and who does what:

| # | Step | Who |
|---|---|---|
| 1 | Pull the Proxmox numbers (`free -m; qm list; dmidecode -t 17`) | Kyle |
| 2 | TrueNAS: dataset `tank/backups`, NFS share limited to 192.168.1.10; snapshot tasks | Kyle (UI) |
| 3 | Proxmox: add NFS storage + nightly backup job, test one restore | Kyle (UI), Claude can walk through it |
| 4 | `terraform apply` → new agents01 (classcompass01 stays at 2 GB once the CI image build is merged and deployed; if it was already raised to 4 GB, this sets it back, VM restart) | Kyle runs, Claude reviews plan output |
| 5 | `ansible-playbook playbooks/configure_swap.yml` | automation01 |
| 6 | Tailscale: paste `Docs/tailscale-acl.hujson`, create two tagged single-use auth keys (`tag:agent`, `tag:homelab`) | Kyle (admin console) |
| 7 | Discord: create app + bot, enable Message Content + Server Members intents, invite with scopes `bot applications.commands`, permissions `309237763136`; note your user ID and a private channel ID | Kyle |
| 8 | LLM key with a spend cap (OpenRouter or Anthropic) | Kyle |
| 9 | Create `host_vars/agents01/vault.yml` and add `vault_tailscale_router_authkey` to automation01's vault | Kyle on automation01 |
| 10 | Run `configure_tailscale_router.yml`, approve the route; run `deploy_agents01.yml` | automation01 |
| 11 | Install Herdr on desktop + phone, add `kyle@agents01` | Kyle |

### agents01 status (2026-12-01)
- Hermes v0.23.5 is live as the `hermes-gateway` systemd service (provider `anthropic`, model `claude-sonnet-5-5`).
  Discord bot "Hermes Homelab" is limited to Kyle's user ID and one private channel, and needs an @-mention.
- Gotcha: running `hermes chat` by hand auto-starts a background gateway (`--idle-exit`). If that one is running,
  the systemd unit exits with status 75 ("host gateway already serves profile"). Fix: kill the stray process,
  then `systemctl restart hermes-gateway`.
- herdr-core `hc` 0.1.23 installed for `kyle`. Tailscale: agents01 = `tag:agent`, Tailscale SSH on.
- Claude Code 2.1.334 installed for `kyle` on agents01 (native installer, `~/.local/bin/claude`). Signed in with Kyle's
  Claude Pro account, so it runs on the subscription, not API credits. Driven from Herdr (desktop: `herdr-app` on the
  Windows workstation, SSH alias `agents01` in `~/.ssh/config`; phone: Herdr app over Tailscale).
- Gotcha: Claude Code's installer failed with "CPU is missing SSE4.2". Proxmox's default vCPU type (`qemu64`) hides
  it. Fixed by `cpu.type = "host"` in `agents01.tf` (the apply restarts the VM).
- Hermes is parked: the service runs, but replies fail until the Anthropic API account has credits (Pro limits don't
  apply to API keys).
- Homepage: Plex, Prometheus and GitHub icons broke when dashboard-icons stopped serving them; switched to `sh-` (selfh.st) icons.
- Herdr iPhone app connected to agents01 as `kyle`. Gotcha: iOS auto-capitalized the user to `Kyle`; Linux user
  names are case-sensitive, so sshd logged "Invalid user Kyle" and Tailscale SSH refused it (the policy allows `kyle`).
  The phone's `herdr-mobile` public key is also in `kyle`'s `authorized_keys`, so it can connect via `192.168.1.22`
  (regular sshd) as well as over Tailscale SSH.
- Claude Code on agents01 has the n8n-mcp and homelab-uptime-kuma MCP servers at user scope (same bearer token as the Windows workstation, `N8N_MCP_AUTH_TOKEN`), so it can read docs and manage workflows on n8n. Checked: n8n API healthy, workflows listed.
