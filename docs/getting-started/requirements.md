# Requirements

Run the installer on a Proxmox VE node as root.

Required host tools: `bash`, `curl`, `whiptail`, `pvesh`, `pct`, `vzdump`, `crontab`, `sha256sum`, `flock`, and system Perl (`JSON::PP`, and Proxmox `PVE::Notify` for notifications).

Required environment:

- LXC containers managed by community-scripts.
- For automatic enrollment, containers tagged `community-script` or `proxmox-helper-scripts`.
- Proxmox storage with backup content enabled if `BACKUP=yes`.
- Network access to `raw.githubusercontent.com` for initial upstream cache refresh, unless a valid cache already exists.

Node/npm is not a runtime requirement. It is only used by contributors building the documentation site.

## Container discovery

The worker and installer read the node's LXC inventory through `pvesh`. The include checklist shows local LXCs and retains previously saved IDs that are no longer local. Automatic enrollment checks the container's actual `tags` property. It never selects QEMU VMs or containers currently on another node. See [configuration](../guide/configuration.md).
