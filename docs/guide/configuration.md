# Configuration

The authoritative configuration file for current installations is:

```text
/etc/update-community-apps.conf
```

View it:

```bash
cat /etc/update-community-apps.conf
less -N /etc/update-community-apps.conf
```

Edit it:

```bash
nano /etc/update-community-apps.conf
```

You can also use the installer **Edit** menu for common settings.

## Complete example

```ini
CONTAINER_MODE=include
CONTAINERS="101,102,105"
EXCLUDE_CONTAINERS=""
BACKUP_STORAGE="local"
BACKUP="yes"
NOTIFY="yes"
AUTO_REBOOT="yes"
UPSTREAM_REFRESH="yes"
ALLOW_CACHED_UPSTREAM="yes"
DRY_RUN="no"
HEALTHCHECK_URL=""
```

The worker parses simple key/value lines with a constrained parser. It does not `source` this file.

## Precedence

```text
built-in defaults < environment/default variables < config < explicit CLI arguments
```

An explicit CLI `--dry-run` always remains a dry run even when config contains `DRY_RUN="no"`.

Positional IDs always force `include` for that invocation, without modifying the saved mode or applying saved exclusions to the explicit list. This also works with `--dry-run 101,102` and the legacy `101,102 local dry-run` form. Invalid or conflicting selection settings fail before discovery; an override cannot turn invalid input into automatic enrollment.

## Container selection

Specify one mode; omitted `CONTAINER_MODE` means `include`:

```ini
# Include only these IDs, regardless of tags (upstream still detects the app).
CONTAINER_MODE=include
CONTAINERS="101,102,103"
```

```ini
# Enroll tagged local LXCs except these IDs.
CONTAINER_MODE=exclude
EXCLUDE_CONTAINERS="105,110"
```

```ini
# Enroll every tagged local LXC, including future eligible LXCs.
CONTAINER_MODE=all
```

- `CONTAINERS` (or `CONTAINER_IDS`) must be nonempty in include mode for a normal run without positional IDs. Comma and whitespace separators are accepted. If both aliases appear, their normalized lists must agree. Include mode preserves list order and removes duplicate IDs.
- `EXCLUDE_CONTAINERS=""` is valid in exclude mode. Use numeric IDs separated by commas or whitespace. Comma-only lists and malformed entries are errors, not empty exclusions. Dynamic modes accept no nonempty `CONTAINERS`. Only exclude mode accepts nonempty `EXCLUDE_CONTAINERS`.
- Dynamic modes match either exact, case-sensitive tag from the LXC's `tags` property: `community-script` or `proxmox-helper-scripts`. A tag such as `community-script-dev`, a matching description, or an untagged LXC does not qualify. Candidates with failed configuration lookups are reported and not selected; known eligible LXCs can still run, but the invocation reports failure rather than claiming complete coverage.
- Only local LXCs are considered. A deleted or migrated-away ID is skipped, not removed from settings. If an eligible LXC migrates onto the node or is added, dynamic modes can pick it up on the next invocation. Saved IDs and exclusions are numeric, not immutable identities: a new LXC reusing an ID inherits its include/exclude treatment.
- Stopped local LXCs remain selectable. Upstream can start them, even in dry-run. See [running](running.md) for the dry-run limits.

In **Edit → Containers**, pick **Include**, **Exclude**, or **All**. Check IDs to update in Include or IDs to omit in Exclude. Existing unavailable IDs remain checked until deliberately removed. Review the effective selection before saving. Changing modes clears inactive lists; All explicitly asks for confirmation of future enrollment. Editing other settings preserves selection and existing cron arguments. Saving a selection change replaces legacy positional cron arguments with a config-driven entry at the same schedule unless you also change the schedule. The preview reflects the config, not positional overrides in any unchanged cron entry.

A valid selection resolving to zero LXCs is a successful no-op with an explanation. An inventory command error or malformed response fails closed; neither case runs upstream. After upstream cache selection, the worker rechecks locality and, in `exclude` and `all`, exact tags for the originally selected IDs. Removed tags and failed lookups are reported and those IDs are dropped. Newly tagged or newly local IDs wait until the next run. A failed lookup makes the run fail even if other eligible LXCs can be processed. Proxmox resources can change again after the recheck. See the [upstream contract audit](../development/upstream-contract.md).

The installer treats only the explicit “no crontab for root” response as an absent schedule. Other read failures block cron changes. If staging or publishing the worker, wrapper, config, or cron replacement fails, the installer reports the error and rolls back files already published where possible. If a cron write fails, inspect `crontab -l -u root` before retrying; the installer does not blindly restore a cron snapshot over potentially concurrent changes.

## Other options

### `BACKUP_STORAGE`
Purpose: Proxmox storage ID used for `vzdump` backups. Valid values: letters, numbers, `_`, `.`, `:`, `-`. Default: empty. Required when `BACKUP="yes"`. Example: `BACKUP_STORAGE="pbs-backup"`.

### `BACKUP`
Purpose: enable pre-update backups. Valid values: `yes`, `no`, `true`, `false`, `1`, `0`, `on`, `off` in supported case variants. Default: `yes`. If `yes` without valid storage, validation fails before updates run.

### `NOTIFY`
Purpose: enable Proxmox notification delivery. Valid values: boolean forms. Default: `yes`.

### `AUTO_REBOOT`
Purpose: passes `var_auto_reboot` to upstream `update-apps.sh`. Valid values: boolean forms. Default: `yes`.

### `UPSTREAM_REFRESH`
Purpose: attempt to download and validate fresh upstream `update-apps.sh` at run start. Valid values: boolean forms. Default: `yes`.

### `ALLOW_CACHED_UPSTREAM`
Purpose: allow fallback to last-known-good cached upstream script. Valid values: boolean forms. Default: `yes`. If `no`, failed refresh causes safe failure instead of cache fallback.

### `DRY_RUN`
Purpose: skip application updates and backups in normal and scheduled runs. Upstream can still start LXCs and repair an old update URL. Valid values: boolean forms. Default: `no`. CLI `--dry-run` overrides to `yes` for that invocation.

### `HEALTHCHECK_URL`
Purpose: optional Healthchecks.io-compatible ping URL. Valid values: empty or `http://` / `https://` URL without spaces. Default: empty. Example: `HEALTHCHECK_URL="https://hc-ping.example.invalid/uuid"`. Treat the URL as secret.
