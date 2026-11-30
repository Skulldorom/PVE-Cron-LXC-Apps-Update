# Healthchecks

Healthchecks support is optional and complements Proxmox notifications.

Edit config:

```bash
nano /etc/update-community-apps.conf
```

Set a compatible ping URL. This example is not a real token:

```text
HEALTHCHECK_URL="https://hc-ping.example.invalid/your-check-id"
```

Leaving `HEALTHCHECK_URL=""` disables it. Treat the URL as secret.

## Lifecycle

After the worker acquires its execution lock, it sends `/start`. The final ping carries the current invocation's log:

| Outcome | Final ping |
| --- | --- |
| Successful update or no updates available | Base ping URL |
| Valid selection resolves to no local eligible LXCs | Base ping URL, with an explicit no-op explanation |
| Inventory read or parse failure, or incomplete eligibility lookup | `/fail` |
| Upstream failure, including a recognized partial failure reported with exit zero | `/fail` |
| Another invocation holds the lock | No `/start` or final ping (unchanged) |

Status and cache refresh send no pings. Config validation errors exit before the healthcheck lifecycle.

The final success ping is the configured base URL, not `/success`. Healthchecks request failures never change updater result. Curl uses 5 second connect timeout, 15 second max time, and one retry. The worker does not echo the URL into logs.

## Practical setup

1. Create a check in Healthchecks.io or a compatible service.
2. Copy its ping URL.
3. Edit `/etc/update-community-apps.conf`.
4. Set `HEALTHCHECK_URL`.
5. Save.
6. Send a test ping through an upstream dry-run: `/usr/local/bin/update-community-apps.sh --dry-run`. This can start LXCs or repair updater URLs. Read-only `--preview` does not send pings.
7. Confirm `/start` and final success ping were received.
