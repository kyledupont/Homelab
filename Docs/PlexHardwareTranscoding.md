# Plex hardware transcoding (Intel Quick Sync)

## Why

On 2026-12-06 a movie stream pinned `plex01` at 99% CPU and playback kept freezing. Plex was transcoding in software on 2 vCPUs. The Proxmox host's i9-9900K has a built-in Intel UHD 630 GPU with **Quick Sync**, a dedicated video encode/decode engine. Plex can transcode on it, including 4K, while using almost no CPU. This doc passes that iGPU through to `plex01`.

**Requires Plex Pass.** Hardware transcoding is a Plex Pass feature.

## How the pieces fit

| Layer | What | Where |
|---|---|---|
| Proxmox host | IOMMU on, the iGPU bound to `vfio-pci` so the host lets go of it | Manual, steps 1-4 below |
| Proxmox | PCI resource mapping `plex-igpu` → `0000:00:02.0` | Manual, step 5 (UI) |
| plex01 VM | `hostpci0` uses the `plex-igpu` mapping | `Terraform/proxmox/plex01.tf` |
| plex01 guest | Kernel with the `i915` driver, so `/dev/dri` appears | `deploy_plex.yml` installs `linux-generic` if `i915` is missing |
| Plex container | `/dev/dri` passed in | `Docker/Media/docker-compose.igpu.yml`, which `deploy_plex.yml` adds only when `/dev/dri/renderD128` exists |

The compose override is a separate file on purpose. Docker refuses to start a container whose `devices:` entry doesn't exist, so putting `/dev/dri` in the main compose file would take Plex down on any deploy that runs before the GPU is in place.

## Steps

### 1. Confirm the iGPU is visible (Proxmox shell)

```bash
lspci -nn | grep -i -E 'vga|display'
```

Expect something like `00:02.0 VGA compatible controller [0300]: Intel Corporation CoffeeLake-S GT2 [UHD Graphics 630] [8086:3e98]`. **Write down the `[8086:xxxx]` ID**; step 3 uses it.

If there's no Intel line, the iGPU is disabled in the BIOS. This happens when a discrete GPU is installed. Enable it ("iGPU Multi-Monitor" or "Internal Graphics: Enabled") and make sure **VT-d** is enabled too.

### 2. Confirm IOMMU is on

```bash
dmesg | grep -i -e DMAR -e IOMMU | head
```

Look for `DMAR: IOMMU enabled` or `Intel-IOMMU: enabled`. Recent Proxmox kernels (6.8+) enable it on Intel by default. If it's off, add `intel_iommu=on iommu=pt` to the kernel command line:
- GRUB (most installs): edit `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`, then `update-grub`
- systemd-boot (ZFS-on-root installs): edit `/etc/kernel/cmdline`, then `proxmox-boot-tool refresh`

`cat /proc/cmdline` after the reboot in step 4 confirms it took.

### 3. Hand the iGPU to vfio-pci instead of the host's i915 driver

```bash
cat >> /etc/modules <<'EOF'
vfio
vfio_iommu_type1
vfio_pci
EOF
# Use the ID from step 1 if it isn't 8086:3e98
cat > /etc/modprobe.d/vfio-igpu.conf <<'EOF'
options vfio-pci ids=8086:3e98
softdep i915 pre: vfio-pci
EOF
update-initramfs -u -k all
```

Side effect: the Proxmox host loses its own video output on the motherboard's display ports. The web UI and SSH are unaffected.

### 4. Reboot the Proxmox host, then verify

**This restarts every VM**, including TrueNAS, automation01 and classcompass.io. Do it at a quiet time. The boot order (truenas01 → automation01 → plex01) brings things back in the right order.

```bash
lspci -nnk -s 00:02.0                # want: "Kernel driver in use: vfio-pci"
find /sys/kernel/iommu_groups/ -type l | grep 00:02.0   # note the group number
ls /sys/kernel/iommu_groups/<N>/devices                  # ideally only 0000:00:02.0
```

### 5. Create the PCI resource mapping (Proxmox UI)

Datacenter → **Resource Mappings** → PCI Devices → **Add**: name **`plex-igpu`**, pick the node, tick `0000:00:02.0`.

Then give Terraform's API token permission to use it. Datacenter → Permissions → Add → API Token Permission: path `/mapping/pci/plex-igpu`, the Terraform token, role **`PVEMappingUser`**. Without this, `terraform apply` fails with a permission error. It fails safely and nothing changes.

### 6. Merge the PR

The Ansible deploy runs on plex01. If the `i915` driver is missing, it installs `linux-generic` (that only takes effect after a reboot) and starts Plex without the GPU override, since `/dev/dri` doesn't exist yet. Plex keeps running.

### 7. `terraform plan` / `terraform apply` (wherever you normally run Terraform)

`plan` should show only an in-place `~ update` to `plex01`, adding the `hostpci` block. If PR #2 (6 cores, CPU type `host`) isn't applied yet, those changes ride along. **`apply` reboots plex01**, because `reboot_after_update = true`, so nobody should be watching. plex01 comes back on the new kernel with the GPU attached.

### 8. Attach the GPU to Plex

Re-run the deploy so the playbook sees `/dev/dri` and adds the override: GitHub → Actions → **Deploy Ansible** → Run workflow. Or from automation01: `ansible-playbook playbooks/deploy_plex.yml`.

Check on plex01: `ls -l /dev/dri` (expect `card0` and `renderD128`) and `docker exec plex ls /dev/dri`.

### 9. Turn it on in Plex

Plex Web → Settings → **Transcoder**: tick **Use hardware acceleration when available** and **Use hardware-accelerated video encoding**. Save.

Verify: play something with quality set to a lower bitrate to force a transcode. Settings → Dashboard should show the stream as **Transcode (hw)**, and plex01's CPU should stay low.

## Status (2026-12-06)

Steps 1-8 are done. The iGPU is in plex01 (`i915`, `/dev/dri/renderD128`) and passed to both the Plex and Jellyfin containers. **The Plex account has no Plex Pass**, so Plex still transcodes in software. **Jellyfin uses the iGPU:** Dashboard → Playback → Transcoding is set to Intel QuickSync (QSV). That setting lives in Jellyfin's `/config/encoding.xml` in the `jellyfin_config` volume, not in this repo.

## Rollback

- Plex only: untick the Transcoder settings. Nothing else changes.
- The VM: remove the `hostpci` block from `plex01.tf`, apply (reboots plex01). The playbook drops the compose override by itself once `/dev/dri` is gone.
- The host: delete `/etc/modprobe.d/vfio-igpu.conf`, `update-initramfs -u -k all`, reboot.
