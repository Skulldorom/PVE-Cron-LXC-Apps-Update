# Updating

## Updating applications inside LXCs

Scheduled runs and manual worker runs update applications inside selected containers:

```bash
/usr/local/bin/update-community-apps.sh
```

## Updating PVE-Cron-LXC-Apps-Update itself

Scheduled application updates do not silently self-update the local worker. The supported way to check for and apply an updater update is to launch the installer and choose the **Update** menu:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Skulldorom/PVE-Cron-LXC-Apps-Update/main/install.sh)"
```

The **Update** flow downloads the candidate worker from GitHub, compares it with the installed worker, shows the relevant SHA256 values, shows a diff when available, and asks for confirmation before replacement. It also checks the logrotate config and preserves supported logrotate retention settings.

Preserved during worker updates:

- `/etc/update-community-apps.conf`
- selection mode, include IDs and exclusions
- schedule
- dry-run setting
- backup setting and storage
- notification setting, reboot policy, cache policy and Healthchecks URL
- supported logrotate retention settings

These commands identify the installed local worker:

```bash
/usr/local/bin/update-community-apps.sh --status
sha256sum /usr/local/bin/update-community-apps.sh
```

They are useful for support and comparison, but by themselves they do not prove the worker matches the current GitHub `main`. Use the installer **Update** menu when you need to know whether a newer updater is available.

## Rollback

Save `/etc/update-community-apps.conf` and the worker before replacing either. Existing include configurations need no mode change or reinstall. An older worker does not understand dynamic modes: pause scheduled runs, restore the matching previous worker/config pair or switch to `include` with explicit IDs before using it, verify legacy positional cron arguments, then resume the schedule. Do not translate `all` or `exclude` to an empty include list. The wrapper and worker paths are unchanged; there is no new installed helper to remove.
