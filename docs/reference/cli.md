# CLI reference

```bash
/usr/local/bin/update-community-apps.sh [--dry-run] [container_ids] [backup_storage] [dry-run]
/usr/local/bin/update-community-apps.sh --status
/usr/local/bin/update-community-apps.sh --refresh-upstream-cache
```

| Option | Behavior |
| --- | --- |
| `--dry-run` | Force dry-run for this invocation. Overrides `DRY_RUN="no"`. |
| `--status` | Print installation/config/cache/last-run status. Does not run updates. |
| `--refresh-upstream-cache` | Download, validate, and atomically replace cached upstream script. Does not run updates. |
| `--help`, `-h` | Print usage. |

No option runs with `/etc/update-community-apps.conf`. Legacy positional arguments are `container_ids [backup_storage] [dry-run]`.

Positional IDs always force `include`, even if the saved mode is `exclude` or `all`. `--dry-run` can precede a list, and the positional `dry-run` suffix remains supported. `--status` and `--refresh-upstream-cache` do not query inventory.
