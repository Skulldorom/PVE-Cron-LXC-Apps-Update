# CLI reference

```bash
/usr/local/bin/update-community-apps.sh [--dry-run] [container_ids] [backup_storage] [dry-run]
/usr/local/bin/update-community-apps.sh --preview [container_ids]
/usr/local/bin/update-community-apps.sh --status
/usr/local/bin/update-community-apps.sh --refresh-upstream-cache
```

| Option | Behavior |
| --- | --- |
| `--preview` | Read local inventory and selection only. Does not download or run upstream, touch LXCs, or write worker state. An optional list forces `include`. Exits `1` for failed inventory or incomplete eligibility, `2` for invalid selection, or `0` for a complete preview, even if empty. |
| `--dry-run` | Force upstream dry-run, overriding `DRY_RUN="no"`. Skips app updates and backups but can start LXCs or repair updater URLs. |
| `--status` | Print installation/config/cache/last-run status. Does not run updates. |
| `--refresh-upstream-cache` | Download, validate, and atomically replace cached upstream script. Does not run updates. |
| `--help`, `-h` | Print usage. |

No option runs with `/etc/update-community-apps.conf`. Legacy positional arguments are `container_ids [backup_storage] [dry-run]`.

Positional IDs always force `include`, even if the saved mode is `exclude` or `all`. `--dry-run` can precede a list, and the positional `dry-run` suffix remains supported. `--status` and `--refresh-upstream-cache` do not query inventory.
