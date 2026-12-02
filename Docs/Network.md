# Network

## Home network

| Property | Value |
|---|---|
| Gateway | `192.168.1.254` |
| Subnet | `255.255.255.0` (/24) |
| Router DHCP range | `192.168.1.64` - `192.168.1.253` |
| Static IP range in use | `192.168.1.2` - `.63` (outside the DHCP pool) |

Static IPs should also get a DHCP reservation/exclusion set on the router to prevent future collisions.

## Static IP assignments

| Host | IP | Role |
|---|---|---|
| Proxmox | `192.168.1.10` | Hypervisor host |
| automation01 | `192.168.1.20` | Docker host — n8n, Postgres, Portainer, Uptime Kuma, Homepage, Pi-hole, Grafana, Prometheus, Node Exporter, mcp-uptime-kuma, mcp-n8n — see README.md "Docker Services" for the current, authoritative list |
| truenas01 | `192.168.1.40` | TrueNAS SCALE (Community Edition) — ZFS storage. Deliberately not Prometheus-scraped (see "Monitoring scope" below). |
| plex01 | `192.168.1.50` | Docker host — Plex, Portainer Agent, Node Exporter |
| ~~k3s-master01~~ | `192.168.1.60` | Decommissioned 2026-11-18 — freed for RAM headroom, see [Kubernetes.md](Kubernetes.md) |
| classcompass01 | `192.168.1.21` | Docker host — class-compass (own repo), Cloudflare Tunnel, Portainer Agent. Split off onto its own VM rather than automation01 specifically to serve classcompass.io publicly (Cloudflare Tunnel, outbound-only) without widening automation01's attack surface — same reasoning as plex01. |
| agents01 | `192.168.1.22` | AI agents host — Claude Code, herdr-core, Hermes Agent. No Docker. On Tailscale as `tag:agent`. |
| dc01 | Not yet built | Reserved: `192.168.1.30` (Windows Server / AD, per original plan) |

## Remote access

**Tailscale, set up 2026-12-01.** Tailscale is a WireGuard-based mesh VPN: each device gets a stable `100.x` address on a private "tailnet", and an admin-console policy decides who can reach what. Nothing is port-forwarded on the router. Chosen over Twingate: free personal tier, headless auth keys, ACLs as code, and Herdr's mobile app discovers Tailscale devices directly.

- **Subnet router on `automation01`** (`tag:homelab`) — advertises `192.168.1.0/24`, so a tailnet device can reach every LAN IP without each VM running Tailscale itself. The route is auto-approved for `tag:homelab` in the policy. Set up by `Ansible/playbooks/configure_tailscale_router.yml`.
- **`agents01` joins directly** as `tag:agent` with **Tailscale SSH** on: Tailscale handles SSH auth with tailnet identity instead of keys, and the policy only accepts the `kyle` user. Set up by `Ansible/playbooks/deploy_agents01.yml`.
- **Policy as code** — [tailscale-acl.hujson](tailscale-acl.hujson) is the source of truth, pasted into the admin console (not applied automatically).
- **Auth keys** — tagged, single-use, 1-day expiry, used once by hand and not stored.
- Gotcha: Linux user names are case-sensitive. The Herdr iPhone app auto-capitalized `kyle` to `Kyle`, and Tailscale SSH refused it.
- Still to do: log the phone + desktop into the tailnet as regular clients (see [Roadmap.md](Roadmap.md)).

**`plex01` is the deliberate exception.** It's kept on its own VM specifically so it can eventually be exposed to the internet — sharing with people outside the household — without widening `automation01`'s attack surface, since `automation01` holds the Ansible SSH keys, the GitHub Actions runner, and the rest of the control-plane tooling. Not yet exposed; when it happens, options under consideration are Plex's own built-in Remote Access, Tailscale Funnel, or a reverse proxy + own domain (the last one is more work but better practice for the Reverse Proxy/SSL goals elsewhere in this repo).

**`classcompass01` is a second, already-implemented exception** (2026-08-03) — same reasoning as `plex01` (its own VM, `automation01` stays untouched), but a different exposure mechanism: **Cloudflare Tunnel** rather than a self-hosted reverse proxy + router port-forward. `cloudflared` (part of `class-compass`'s own `docker-compose.yml`, that repo is intentionally separate from this one) makes an outbound-only connection to Cloudflare, which handles public DNS and TLS termination for `classcompass.io` from its own dashboard — zero inbound ports opened anywhere, not on the router, not on `classcompass01`, not on `automation01`. Chosen over Caddy/DDNS/port-forwarding specifically because this project isn't one of this repo's own documented goals, so it defers to Cloudflare for what it already does well rather than forcing in more self-hosted infrastructure. See `class-compass`'s own `Docs/Deployment.md` for the app-side details.

## Monitoring scope (2026-08-25)

Prometheus scrapes Node Exporter on `automation01` and `plex01` — every host that's either a general-purpose Docker host or an Ansible-managed VM. **`truenas01` is deliberately excluded**, consistent with the existing decision (see [Ansible.md](Ansible.md) "Open questions") to keep it driven entirely through its own UI/API rather than treated like a general-purpose host: it's a storage appliance, not a Docker/Ansible target, and TrueNAS SCALE already ships its own built-in Reporting graphs (CPU/memory/disk/network/ZFS) for that exact purpose. (It briefly also scraped `k3s-master01` — decommissioned 2026-11-18, see [Kubernetes.md](Kubernetes.md).) <!-- TODO(Kyle): classcompass01 and agents01 aren't scraped yet; decide whether they should be --> If unified Prometheus/Grafana visibility into `truenas01` is ever wanted, the right path is deploying `node_exporter` as a TrueNAS **App** through its own web UI (not via SSH/Ansible from `automation01`), then adding it as one more static target in `Docker/Monitoring/prometheus.yml` — a manual, one-time step consistent with how everything else about that host is managed.

## Pi-hole (internal DNS + ad blocking)

Deployed to `automation01` 2026-07-28 (`Docker/Pihole/docker-compose.yml`). Confirmed resolving DNS correctly from another LAN device (`192.168.1.89`) via both the admin UI (`:8081/admin`) and real `nslookup`/`dig` queries — **and confirmed actually blocking ads**, not just resolving: manually pointed that PC's IPv4 DNS at `192.168.1.20`, verified via the Query Log (ad-network domains showing as blocked in real time while browsing) and a direct `nslookup` of a known ad domain resolving to `0.0.0.0` instead of a real IP.

**Not yet network-wide** — only that one PC is manually configured to use Pi-hole. The router's DHCP DNS setting still hasn't been pointed at it, so every other device on the network is still using whatever DNS it got by default.

- **Port 53 conflict never actually materialized** — `systemd-resolved` and Docker's `docker-proxy` coexisted fine on `automation01` without the anticipated fix being needed.
- **The admin-password env var (`FTLCONF_webserver_api_password`) was correct as documented** — no v6 drift issue there.
- **Real gotcha hit: Pi-hole only answered loopback queries, not LAN queries, until `FTLCONF_dns_listeningMode=ALL` was set.** Full diagnostic trail and why in [LessonsLearned.md](LessonsLearned.md) 2026-07-28 — worth reading before touching this again, since the symptom (TCP handshake succeeds, but no actual DNS response, only from non-loopback sources) doesn't look like a listening-mode problem at first glance.
- **Still not done**: pointing the router's DHCP/DNS settings at Pi-hole — deliberate separate step, whole-household impact, not yet taken.

## Notes

- All current VMs use static IPs assigned via Proxmox cloud-init (`ipconfig0`), not DHCP reservations on the router.
- SSH access to Linux VMs uses key-based auth only (ed25519 keypair generated on the Windows workstation); cloud-init images don't set a password, so password SSH login isn't available as a fallback.

## Open items

- **Resolved 2026-07-28: Proxmox re-IP'd from `.209` (inside the router's DHCP range) to `192.168.1.10` (the safe `.2`-`.63` static range), matching every other host in the lab.** Changed via the Proxmox web UI's Network config (`vmbr0`), applied directly rather than taking the DHCP-reservation shortcut — blast radius turned out to be contained to Proxmox's own management IP; every VM kept its own independent static IP on the same bridge and needed no changes. Everything referencing the old IP (Terraform's `proxmox_endpoint`, the homepage dashboard link, docs) was updated in the same pass.
- **Resolved 2026-07-17: switch installed, Proxmox upgraded past 1GbE.** Proxmox's onboard NICs (`nic0`/`nic2`) turned out to only support up to `1000baseT` — no 2.5G mode at all. The other onboard NIC pair (`nic3`/`nic4`, Intel `ixgbe`) supports `1000baseT`/`10000baseT` with nothing in between either, so rather than buying a dedicated 2.5G card, `nic3` was moved to the switch's 10G port instead — confirmed via `ethtool nic3` negotiating a full `10000Mb/s`. The Windows workstation is on one of the switch's 2.5G ports. End-to-end throughput between them is capped by the slower side (2.5G, ~280MB/s realistic ceiling) rather than Proxmox's own 10G link, but that's still roughly 2.5x the old 1GbE ceiling of ~113MB/s.
- **Resolved 2026-07-21: Proxmox internet speed test looked slow, wasn't.** An initial `speedtest-cli` run from Proxmox over SSH returned only 850/274 Mbit/s, versus 2357/2337 Mbps from a PC on the LAN's 2.5G switch port — looked like a real problem. Root cause was entirely tooling, not network: (1) `speedtest-cli` (Python) uses a single TCP stream, which is bandwidth-delay-product limited — it had also picked a distant test server (Springfield, MO, ~81ms RTT), compounding the effect; (2) the Ookla apt-repo installer script failed silently (404 — its OS detection doesn't yet recognize Proxmox/Debian 13 "trixie"), so `speedtest` was quietly still running the old Python tool rather than erroring out. Installing the official Ookla CLI directly from `install.speedtest.net` (bypassing the broken repo script) and re-running against a nearby Orlando server gave **4974 Mbps down / 5058 Mbps up, 0% packet loss** — Proxmox's 10G link has plenty of headroom, and this number is close enough to a round 5000/5000 to suggest the actual ISP plan (AT&T Internet) is a ~5-Gig fiber tier. Lesson: **for multi-gigabit links, always use the official multi-connection Ookla CLI, not the single-threaded Python `speedtest-cli`** — the latter will report numbers far below the real link capacity once you're past roughly 1 Gbps.
