# Storage

## Physical disks

| Disk | Size | Model | Host role |
|---|---|---|---|
| Boot SSD | 512GB | SanDisk SD7SN6S512G | Proxmox OS, local-lvm (VM disks) |
| Second SSD | 512GB | SanDisk SD7SN6S512G (M.2 SATA, same model as boot) | `ssd2-thin` LVM-Thin pool — extra VM disk storage |
| Data HDD 1 | 4TB | WD Red WD40EFRX (CMR, NAS-rated) | `tank` mirror member, passed through to `truenas01` |
| Data HDD 2 | 4TB | HGST Ultrastar HUS726040ALE610 (enterprise-class, CMR) | `tank` mirror member, passed through to `truenas01` |

Both 4TB drives are passed through to the `truenas01` VM as individual disks (`/dev/disk/by-id/...`), not a whole controller — the boot SSD shares the same SATA controller, so full controller passthrough wasn't an option on this hardware. The two drives are different models/brands (WD Red + HGST Ultrastar) — ZFS mirrors don't require matching drives, only adequate capacity, so this is a fine pairing.

## TrueNAS (truenas01)

| Property | Value |
|---|---|
| Pool | `tank` |
| Layout | **Mirror (2-wide)** — WD Red 4TB + HGST Ultrastar 4TB, extended from the original single-disk stripe on 2026-07-15, resilvered cleanly with 0 errors |
| Datasets | `tank/media` (record size `1M`, tuned for large sequential media files), `tank/postgres` (Postgres data dir for automation01), `tank/backups` (VM backup target, 2026-12-01) |
| NFS share | `/mnt/tank/media`, currently allowed from `192.168.1.0/24` (should be narrowed to `192.168.1.50` now that `plex01` has a fixed IP) |
| SMB share | `/mnt/tank/media`, named `media` — used for bulk file copies from Windows (separate Samba password required per user) |
| NFS share (backups) | `/mnt/tank/backups`, allowed from the Proxmox host (`192.168.1.10`) only, maproot root (Proxmox writes backups as root) |
| Snapshots | One daily recursive snapshot task on `tank` (00:00, keep 2 weeks) — covers `postgres`, `backups`, `media`, `Documents` |

## VM disk layout

| VM | Boot disk | Data disk |
|---|---|---|
| automation01 | 80GB (local-lvm, SSD) | — |
| truenas01 | 32GB (local-lvm, SSD) — TrueNAS OS only | 2x 4TB passthrough, mirrored (`tank` pool) |
| plex01 | 40GB (local-lvm, SSD) | NFS mount from `truenas01:/mnt/tank/media` at `/mnt/media` |
| classcompass01 | 20GB | — |
| agents01 | 40GB | — |

<!-- TODO(Kyle): confirm which storage pool (local-lvm vs ssd2-thin) classcompass01 and agents01 disks live on -->

Every Linux VM also has a **2GB swapfile** (`Ansible/playbooks/configure_swap.yml`, 2026-12-01). Swap is disk space the kernel can page memory out to when RAM runs short — slower than RAM, but it turns an out-of-memory kill into a slowdown. The 2026-12-01 audit found no VM had any.

## Backups

**Implemented 2026-12-01** (before that, nothing outside `tank` was protected — see the audit in [Roadmap.md](Roadmap.md)). Two layers, because they protect against different things:

| Layer | What | Protects against |
|---|---|---|
| VM backups | Proxmox storage `truenas-backups` (NFS `192.168.1.40:/mnt/tank/backups`, content: backup). Job `nightly-truenas`: 02:00, VMs 100–103 (agents01, automation01, plex01, classcompass01), snapshot mode, zstd, keep 7 daily / 4 weekly | A broken or deleted VM — including all the local Docker volumes (n8n, Portainer, Uptime Kuma, Grafana, Prometheus, Pi-hole, Plex/Jellyfin config) |
| ZFS snapshots | Daily recursive snapshot of `tank`, 2-week retention | Deleted or corrupted files on TrueNAS (the mirror alone only protects against a dead disk) |

- **Snapshot mode** means the VM keeps running while it's backed up (QEMU freezes a consistent point in time); **zstd** is the compression.
- **`truenas01` is excluded** from the VM job: its data is what's being backed up to, and its own config is small.
- First test backup (classcompass01) succeeded: 6.8 GB, 2026-12-01.
- Proxmox Backup Server is still deferred until the lab is large enough to benefit from deduplication (10+ VMs).

**Not done yet:** a full restore test, and an offsite copy (e.g. Backblaze B2 via TrueNAS Cloud Sync) — both copies currently live on the same physical box.

## Open items

- Lock down the NFS export to `plex01`'s IP specifically (still allowing the whole `/24` today).

## Decisions

### 2TB backup drive — dropped (2026-07-21)

No longer part of the plan — it was never successfully reconnected/detected (see Lessons Learned, first flagged 2026-07-14), and it's no longer needed. Backups went to TrueNAS instead (2026-12-01, see "Backups" above).

### NVMe / cache device — evaluated, declined (2026-07-17)

After the 2.5GbE switch install (see [Network.md](Network.md)), Windows-to-`tank` copy speed leveled off around ~150MB/s — the network was no longer the bottleneck, the HDD mirror's sequential write speed was. Considered adding NVMe storage or a ZFS cache/log device (L2ARC/SLOG) to push past this, and decided against it:

- **NVMe is expensive relative to the actual benefit here.** True 1GB/s+ throughput needs NVMe-class storage or many HDDs striped in parallel — either a real cost or a real restructuring of the pool, not a small change.
- **L2ARC/SLOG wouldn't actually fix this specific bottleneck anyway.** L2ARC accelerates random *reads*; SLOG only accelerates *synchronous* writes. A bulk file copy is neither — it's a large async sequential write, which is bounded by the mirror's raw disk speed regardless of any cache device added.
- **The actual workload (Plex streaming) doesn't need it.** Even 4K HDR streaming needs a small fraction of the throughput a spinning-disk mirror already provides. The only place higher throughput would matter is one-time bulk migrations, which don't justify a standing hardware investment.

Revisit only if a concrete need appears (e.g. restructuring `tank` with more drives for parallelism, or a workload that's actually read-heavy/random-access enough for L2ARC to help).
