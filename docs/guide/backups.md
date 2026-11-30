# Backups

When `BACKUP="yes"`, the worker passes `var_backup=yes` and `var_backup_storage=<BACKUP_STORAGE>` to upstream `update-apps.sh`. Upstream performs `vzdump` backups before application updates.

The installer lists backup-capable storages from `/etc/pve/storage.cfg` and honors node restrictions.

`BACKUP="yes"` requires valid `BACKUP_STORAGE`; otherwise validation fails before upstream updates. Disable backups with:

```text
BACKUP="no"
BACKUP_STORAGE=""
```

The worker requests `var_continue_on_error=yes`, but upstream can still stop on a backup or restore failure. It preserves nonzero upstream exits. A reported `ERROR`, `FAILED`, or `RESTORED` row in the audited upstream summary also causes a failure when upstream exits zero. See the [upstream contract](../development/upstream-contract.md) for detail. Updating the local worker is separate from application updates.
