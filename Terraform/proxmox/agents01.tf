# Dedicated host for AI agents: Hermes Agent (Nous Research, Discord-controlled)
# and herdr-core (herdr.dev, keeps agent terminals alive for the Herdr desktop and
# phone apps over SSH). Kept off automation01 on purpose: an agent that can run
# shell commands must not share a host with the Ansible control keys, the vault
# password file or the Docker socket (least privilege). Same clone-from-template
# pattern as classcompass01.tf. .22 confirmed unused via ping 2026-12-01.

resource "proxmox_virtual_environment_vm" "agents01" {
  name      = "agents01"
  node_name = var.proxmox_node_name
  tags      = ["terraform-managed", "agents"]

  # Boot order (2026-12-01): truenas01 (1) -> automation01 (2) -> classcompass01 (3)
  # -> plex01 (4) -> agents01 (5). Agents are lowest priority: nothing depends on them.
  on_boot = true
  startup {
    order = 5
  }

  clone {
    vm_id = var.template_vm_id
    full  = true
  }

  agent {
    enabled = false
  }

  cpu {
    cores = 2
    # "host" passes the real CPU features through (kvm64 default hides SSE4.2, which
    # Claude Code's Bun runtime requires; install fails with "missing SSE4.2").
    type  = "host"
  }

  memory {
    dedicated = 4096
  }

  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = 40
  }

  initialization {
    user_account {
      username = var.vm_user
      # Two keys: the Windows workstation's (personal SSH access, matches every
      # other VM) and automation01's dedicated Ansible key (matches
      # Docs/Ansible.md's cross-host pattern -- baked in at creation instead of
      # appended to authorized_keys after the fact like plex01 needed).
      keys = [
        trimspace(file(var.ssh_public_key_path)),
        var.ansible_public_key,
      ]
    }

    ip_config {
      ipv4 {
        address = "192.168.1.22/24"
        gateway = var.vm_gateway
      }
    }
  }
}

output "agents01_ipv4" {
  description = "Static IPv4 address assigned to agents01 via cloud-init (not agent-reported -- see agent block comment above)"
  value       = "192.168.1.22"
}
