#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT
export TMPDIR
mkdir -p "$TMPDIR/bin" "$TMPDIR/cache" "$TMPDIR/upstream-logs"
install -m 0755 "$ROOT/tests/fixtures/pvesh" "$TMPDIR/bin/pvesh"
cp "$ROOT/tests/fixtures/upstream-contract.sh" "$TMPDIR/cache/update-apps.sh"
export PATH="$TMPDIR/bin:$PATH"
export UPDATE_COMMUNITY_APPS_CACHE_DIR="$TMPDIR/cache"
export UPDATE_COMMUNITY_APPS_LOG_DIR="$TMPDIR/logs"
export UPDATE_COMMUNITY_APPS_STATUS_FILE="$TMPDIR/status"
export UPDATE_COMMUNITY_APPS_CONFIG_FILE="$TMPDIR/config"
export UPDATE_COMMUNITY_APPS_UPSTREAM_LOG_DIR="$TMPDIR/upstream-logs"
export UPDATE_COMMUNITY_APPS_LOCK_FILE="$TMPDIR/lock"
export PVE_INVENTORY_FILE="$TMPDIR/inventory" CONTRACT_EVENTS="$TMPDIR/events"
printf '[{"vmid":101,"status":"running"},{"vmid":102,"status":"running"}]\n' >"$PVE_INVENTORY_FILE"
cat >"$TMPDIR/bin/vzdump" <<'MOCK'
#!/usr/bin/env bash
set -eu
[[ $# == 5 && $2 == --compress && $3 == zstd && $4 == --storage && $5 == local ]] || exit 90
printf 'backup:%s\n' "$1" >>"$CONTRACT_EVENTS"
[[ "${DEPARTED_ID:-}" != "$1" ]]
MOCK
cat >"$TMPDIR/bin/pct" <<'MOCK'
#!/usr/bin/env bash
set -eu
case "$1" in
  config) [[ "${DEPARTED_ID:-}" != "$2" ]] ;;
  exec)
    [[ $# == 4 && $3 == -- && $4 == update ]] || exit 90
    printf 'update:%s\n' "$2" >>"$CONTRACT_EVENTS"
    ;;
  *) exit 91 ;;
esac
MOCK
cat >"$TMPDIR/bin/curl" <<'MOCK'
#!/usr/bin/env bash
echo 'unexpected curl' >>"$CONTRACT_EVENTS"
exit 90
MOCK
chmod +x "$TMPDIR/bin/"{curl,vzdump,pct}

check() {
  local backup=$1 expected_code=$2 expected=$3 code=0
  shift 3
  printf '%s\n' 'CONTAINERS=101,102' "BACKUP=$backup" 'BACKUP_STORAGE=local' 'NOTIFY=no' \
    'UPSTREAM_REFRESH=no' 'ALLOW_CACHED_UPSTREAM=yes' 'HEALTHCHECK_URL=' >"$UPDATE_COMMUNITY_APPS_CONFIG_FILE"
  : >"$CONTRACT_EVENTS"
  bash "$ROOT/update-community-apps.sh" "$@" >"$TMPDIR/output" 2>&1 || code=$?
  if [[ "$code" != "$expected_code" || "$(cat "$CONTRACT_EVENTS")" != "$expected" ]]; then
    printf 'Expected exit %s and events:\n%s\nActual exit %s and events:\n' "$expected_code" "$expected" "$code" >&2
    cat "$CONTRACT_EVENTS" "$TMPDIR/output" >&2
    exit 1
  fi
}
check yes 0 $'backup:101\nupdate:101\nbackup:102\nupdate:102'
check no 0 $'update:101\nupdate:102'
check yes 0 $'check:101\ncheck:102' --dry-run
DEPARTED_ID=101 check no 0 'update:102'
DEPARTED_ID=101 check yes 235 'backup:101'
echo 'ok - audited upstream backup order, dry-run backup suppression and late-departure failure contract'
