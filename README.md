# PVE-Cron-LXC-Apps-Update

> **Disclaimer:** This project is NOT affiliated with, endorsed by, or connected to [community-scripts](https://community-scripts.org) / Proxmox VE Helper Scripts. It is an independent wrapper around their `update-apps.sh` tool.

PVE-Cron-LXC-Apps-Update automates scheduled **application-level** updates for supported community-scripts-managed LXC containers on Proxmox VE.

## Features

- Explicit LXC include list by default; opt-in dynamic exclusion or automatic enrollment
- Optional `vzdump` backup before application updates
- Daily, weekly, or monthly cron scheduling
- Manual run, read-only selection preview, and upstream dry-run modes
- Proxmox notification summaries
- Optional Healthchecks.io-compatible monitoring
- Last-known-good upstream `update-apps.sh` cache for transient GitHub/raw CDN failures
- Status file and timestamped logs
- Migration from the legacy wrapper/config layout

## Requirements

- Proxmox VE node with `pvesh`, `pct` and `vzdump`
- `curl` and `whiptail`
- community-scripts-managed LXC containers; dynamic modes require the `community-script` or `proxmox-helper-scripts` tag
- backup-capable Proxmox storage if backups are enabled

Node/npm is not required on Proxmox hosts. It is only used to build the documentation site.

## Quick install

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Skulldorom/PVE-Cron-LXC-Apps-Update/main/install.sh)"
```

The installer previews the selected local containers, writes `/etc/update-community-apps.conf`, installs `/usr/local/bin/update-community-apps.sh`, and configures root cron.

## Basic usage

```bash
/usr/local/bin/update-community-apps.sh --status
/usr/local/bin/update-community-apps.sh --preview
/usr/local/bin/update-community-apps.sh --dry-run
/usr/local/bin/update-community-apps.sh
/usr/local/bin/update-community-apps.sh --refresh-upstream-cache
```

Authoritative config: `/etc/update-community-apps.conf`. Cron log: `/var/log/update-community-apps-cron.log`.

## Container selection

Use **Edit → Containers** in the installer to change the selection. Existing installations stay in `include` mode unless you opt in to a dynamic mode.

| Mode | Example | Behavior |
| --- | --- | --- |
| `include` (default) | `CONTAINER_MODE=include` and `CONTAINERS="101,102"` | Only the listed local LXCs, in configured order. The `CONTAINER_IDS` alias still works. |
| `exclude` | `CONTAINER_MODE=exclude` and `EXCLUDE_CONTAINERS="105,110"` | All eligible local LXCs except the listed IDs. An empty exclusion list excludes none. |
| `all` | `CONTAINER_MODE=all` | All eligible local LXCs, including future eligible containers. Leave both lists empty. |

Dynamic modes match the exact tags `community-script` and `proxmox-helper-scripts`. Newly created or migrated-in tagged LXCs can be updated automatically. Missing IDs are not removed from settings; Proxmox can reuse an ID for a different LXC. Stopped local LXCs remain selectable. Positional IDs always override the saved mode with an explicit include list.

An empty effective selection is a successful no-op; failure to read or parse inventory stops the run. Upstream dry-run does not run backups or app updates but can start stopped LXCs and repair their updater entrypoint. Use installer **Preview** or `--preview` to inspect selection without downloading or running upstream. See the [configuration guide](docs/guide/configuration.md) for details.

## Documentation

Full operator documentation is available in [`docs/`](docs/) and published at [skulldorom.github.io/PVE-Cron-LXC-Apps-Update](https://skulldorom.github.io/PVE-Cron-LXC-Apps-Update/).

One-time Pages setup after merge: in repository settings, set **Pages → Build and deployment → Source** to **GitHub Actions**.

## Development

```bash
bash tests/validate.sh
npm ci
npm run docs:build
```

`script-validation` runs syntax checks, ShellCheck and the offline tests on every PR to `main`, including docs-only PRs. See [testing](docs/development/testing.md) for the required-check setup and [upstream audit](docs/development/upstream-contract.md) for verified behavior and race limits.

## License

MIT. See [LICENSE](LICENSE).
