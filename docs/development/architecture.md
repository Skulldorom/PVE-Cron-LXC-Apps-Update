# Architecture

```text
cron or operator
  ↓
update-community-apps.sh
  ↓
configuration
  ↓
lock
  ↓
local inventory and selection
  ↓
upstream refresh/cache selection + locality and dynamic tag recheck
  ↓
community-scripts update-apps.sh (backup, update, restore, reboot)
  ↓
logging/status
  ↓
notifications/healthcheck
```

Reliability choices actually present: constrained config parsing instead of `source`, an explicit nonempty local LXC list sent to upstream, last-known-good cache, validation before cache replacement, atomic replacement, bounded network operations, `flock`, status persistence, and secret-safe Healthchecks logging.

The wrapper owns scheduling/config/cache/status/logging/notifications. Application update behavior inside containers comes from upstream `update-apps.sh`.

The installer and worker remain standalone. Their shared config and selection section must be identical; CI compares it byte-for-byte.
