# Configuration reference

Current authoritative config: `/etc/update-community-apps.conf`.

| Key | Default | Valid values |
| --- | --- | --- |
| `CONTAINER_MODE` | `include` | `include`, `exclude`, `all`; dynamic modes require opt-in |
| `CONTAINERS` | empty | numeric IDs separated by comma/space; active in include mode |
| `CONTAINER_IDS` | alias | legacy alias; must agree with `CONTAINERS` when both are set |
| `EXCLUDE_CONTAINERS` | empty | numeric IDs separated by comma/space; active in exclude mode |
| `BACKUP_STORAGE` | empty | `[A-Za-z0-9_.:-]+` |
| `BACKUP` | `yes` | yes/no/true/false/1/0/on/off variants |
| `NOTIFY` | `yes` | boolean variants |
| `AUTO_REBOOT` | `yes` | boolean variants |
| `UPSTREAM_REFRESH` | `yes` | boolean variants |
| `ALLOW_CACHED_UPSTREAM` | `yes` | boolean variants |
| `DRY_RUN` | `no` | boolean variants |
| `HEALTHCHECK_URL` | empty | empty or `http(s)://` URL without spaces |

Unknown keys are ignored. Malformed non-empty lines cause load failure for normal runs. `--status` reports warnings instead of aborting.

```text
built-in defaults < environment/default variables < config < explicit CLI arguments
```

Leave inactive lists empty. A positional container list forces an explicit include selection, but does not change saved configuration. See [configuration](../guide/configuration.md) for examples.
