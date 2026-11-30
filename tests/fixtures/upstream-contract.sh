#!/usr/bin/env bash
# Focused offline model of community-scripts/ProxmoxVE update-apps.sh at
# ba269dde2c66deb904becd9efbb114aeb4310e65 (MIT, community-scripts ORG).
# Exercises the upstream ordering and fatal backup branch without running the
# real updater. See docs/development/upstream-contract.md for source links.
set -uo pipefail
: "${CONTRACT_EVENTS:?}" "${var_backup:?}" "${var_dry_run:?}" "${var_container:?}"

BACKUP_CHOICE=$var_backup
[[ "$var_dry_run" != yes ]] || BACKUP_CHOICE=no
CHOICE=${var_container//,/ }
if [[ -z "$CHOICE" || ! "$var_container" =~ ^[0-9]+(,[0-9]+)*$ ]]; then
  exit 234
fi

for container in $CHOICE; do
  if [ "$BACKUP_CHOICE" = yes ]; then
    # Like the audited backup_container branch, abort before app work on
    # any backup failure, even with var_continue_on_error=yes.
    if ! vzdump "$container" --compress zstd --storage "${var_backup_storage:?}"; then
      echo "Backup failed for container $container"
      exit 235
    fi
  fi
  if ! pct config "$container" >/dev/null; then
    echo "Service detection failed for $container; continuing"
    continue
  fi
  if [ "$var_dry_run" = yes ]; then
    echo "check:$container" >>"$CONTRACT_EVENTS"
    continue
  fi
  pct exec "$container" -- update
done
