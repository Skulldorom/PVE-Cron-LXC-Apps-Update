#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT
export TMPDIR

mkdir -p "$TMPDIR/bin" "$TMPDIR/configs" "$TMPDIR/upstream-logs"
install -m 0755 "$ROOT/tests/fixtures/pvesh" "$TMPDIR/bin/pvesh"
export PATH="$TMPDIR/bin:$PATH"
export UPDATE_COMMUNITY_APPS_LOG_DIR="$TMPDIR/logs"
export UPDATE_COMMUNITY_APPS_UPSTREAM_LOG_DIR="$TMPDIR/upstream-logs"
export UPDATE_COMMUNITY_APPS_STATUS_FILE="$TMPDIR/status"
export UPDATE_COMMUNITY_APPS_CONFIG_FILE="$TMPDIR/settings"
export UPDATE_COMMUNITY_APPS_CACHE_DIR="$TMPDIR/cache"
export UPDATE_COMMUNITY_APPS_LOCK_FILE="$TMPDIR/lock"
export UPDATE_COMMUNITY_APPS_TEMPLATE_DIR="$TMPDIR/templates"
export UPDATE_COMMUNITY_APPS_UPSTREAM_SCRIPT_URL=https://upstream.test/update-apps.sh
export PVE_INVENTORY_FILE="$TMPDIR/inventory" PVE_CONFIG_DIR="$TMPDIR/configs" PVE_EVENTS="$TMPDIR/events"
export TEST_NEXT_INVENTORY="$TMPDIR/next-inventory" TEST_EVENTS="$PVE_EVENTS" TEST_NEXT_TAGS=''
export TEST_NOTIFY="$TMPDIR/notification" TEST_HC_BODY="$TMPDIR/healthcheck-body"
export TEST_UPSTREAM="$TMPDIR/upstream.sh"
export LC_ALL=C.UTF-8

cat >"$TMPDIR/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
out='' url='' data=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift 2 ;;
    --data-binary) data=$2; shift 2 ;;
    --connect-timeout|--max-time|--retry|--retry-delay) shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
case "$url" in
  https://hc.test/id*)
    echo "healthcheck:${url#https://hc.test/id}" >>"$TEST_EVENTS"
    if [ -n "$data" ]; then cp "${data#@}" "$TEST_HC_BODY"; fi
    ;;
  https://upstream.test/update-apps.sh)
    echo 'download' >>"$TEST_EVENTS"
    cp "$TEST_UPSTREAM" "$out"
    if [ -s "$TEST_NEXT_INVENTORY" ]; then
      cp "$TEST_NEXT_INVENTORY" "$PVE_INVENTORY_FILE"
      rm "$TEST_NEXT_INVENTORY"
    fi
    case "$TEST_NEXT_TAGS" in
      narrow)
        printf '{"tags":"community-script-dev"}\n' >"$PVE_CONFIG_DIR/101.json"
        printf '{"tags":"community-script"}\n' >"$PVE_CONFIG_DIR/103.json"
        rm "$PVE_CONFIG_DIR/105.json" ;;
      remove-only) printf '{"tags":"other"}\n' >"$PVE_CONFIG_DIR/101.json" ;;
      fail-only) rm "$PVE_CONFIG_DIR/101.json" ;;
    esac
    ;;
  *) exit 91 ;;
esac
MOCK
cat >"$TMPDIR/bin/perl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = -MPVE::Notify ]; then
  { printf 'severity=%s\n' "$SEVERITY"; cat "$MESSAGE_FILE"; } >"$TEST_NOTIFY"
else
  exec /usr/bin/perl "$@"
fi
MOCK
chmod +x "$TMPDIR/bin/"{curl,perl}
cat >"$TEST_UPSTREAM" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$var_container" =~ ^[0-9]+(,[0-9]+)*$ ]]
[[ "$var_unattended" == yes && "$var_skip_confirm" == yes && "$var_continue_on_error" == yes ]]
printf 'upstream:%s:dry=%s:backup=%s:storage=%s:reboot=%s\n' "$var_container" "$var_dry_run" "$var_backup" "${var_backup_storage:-}" "$var_auto_reboot" >>"$TEST_EVENTS"
case "${TEST_UPSTREAM_RESULT:-ok}" in
  no-update) echo 'No application updates available' ;;
  partial|restored)
    result=FAILED
    [ "$TEST_UPSTREAM_RESULT" != restored ] || result=RESTORED
    printf '━━━━━━\n  CTID     Service                Status     Details\n━━━━━━\n'
    printf '  101      demo                   %s     failure\n  102      demo                   OK         updated\n━━━━━━\n' "$result"
    ;;
  failure) echo 'Unrelated upstream error'; exit 7 ;;
  *) echo 'completed app update' ;;
esac
MOCK

fail() { printf 'FAIL: %s\n' "$*" >&2; cat "$TMPDIR/out" "$PVE_EVENTS" "$UPDATE_COMMUNITY_APPS_STATUS_FILE" >&2; exit 1; }
assert_line() { grep -qxF "$2" "$1" || fail "missing '$2' in $1"; }
status() { assert_line "$UPDATE_COMMUNITY_APPS_STATUS_FILE" "$1"; }
event() { assert_line "$PVE_EVENTS" "$1"; }
absent_event() { if grep -qE "$1" "$PVE_EVENTS"; then fail "unexpected event matching $1"; fi; }
run() {
  local expected=$1 code=0
  shift
  : >"$PVE_EVENTS"
  rm -f "$TEST_NOTIFY" "$TEST_HC_BODY"
  bash "$ROOT/update-community-apps.sh" "$@" >"$TMPDIR/out" 2>&1 || code=$?
  [[ "$code" == "$expected" ]] || fail "expected exit $expected, got $code"
}
configure() {
  printf '%s\n' 'BACKUP=no' 'NOTIFY=yes' 'AUTO_REBOOT=no' 'HEALTHCHECK_URL=https://hc.test/id' "$@" >"$UPDATE_COMMUNITY_APPS_CONFIG_FILE"
  cp "$UPDATE_COMMUNITY_APPS_CONFIG_FILE" "$TMPDIR/saved-settings"
}
inventory() {
  local id rows=() state
  for id in "$@"; do
    state=running
    [ "$id" != 102 ] || state=stopped
    rows+=("{\"vmid\":$id,\"status\":\"$state\",\"type\":\"lxc\"}")
  done
  (IFS=,; printf '[%s]\n' "${rows[*]}") >"$PVE_INVENTORY_FILE"
}
for pair in '101:community-script' '102:other;proxmox-helper-scripts' '103:community-script-dev;not-community-script' '104:' '105:community-script' '108:community-script'; do
  printf '{"tags":"%s","description":"tags: community-script"}\n' "${pair#*:}" >"$PVE_CONFIG_DIR/${pair%%:*}.json"
done
printf '{"description":"community-script;community-script"}\n' >"$PVE_CONFIG_DIR/104.json"

inventory 105 102 101 103 104
configure 'CONTAINER_MODE=all' 'BACKUP=yes' 'BACKUP_STORAGE=local'
run 0 --preview
assert_line "$TMPDIR/out" 'Effective mode: all'
assert_line "$TMPDIR/out" 'Selected now (3): 101,102,105'
assert_line "$TMPDIR/out" 'Skipped IDs: 103:untagged,104:untagged'
run 0 --preview 103,900,102
assert_line "$TMPDIR/out" 'Effective mode: include'
assert_line "$TMPDIR/out" 'Selected now (2): 103,102'
assert_line "$TMPDIR/out" 'Missing or non-local IDs: 900'
absent_event '/config$'
absent_event '^(download|upstream:|healthcheck:)'
inventory 106 102
run 1 --preview
assert_line "$TMPDIR/out" 'Selected now (1): 102'
assert_line "$TMPDIR/out" '[ERROR] Incomplete preview; eligibility lookup failed for: 106'
absent_event '^(download|upstream:|healthcheck:)'
PVE_INVENTORY_FAIL=yes run 1 --preview
absent_event '^(download|upstream:|healthcheck:)'
run 2 --preview --dry-run
absent_event '.*'
run 2 --preview 102 local
absent_event '.*'
for path in "$UPDATE_COMMUNITY_APPS_LOG_DIR" "$UPDATE_COMMUNITY_APPS_CACHE_DIR" "$UPDATE_COMMUNITY_APPS_STATUS_FILE" "$UPDATE_COMMUNITY_APPS_LOCK_FILE" "$TEST_NOTIFY" "$TEST_HC_BODY"; do
  [ ! -e "$path" ] || fail "preview wrote $path"
done
cmp "$UPDATE_COMMUNITY_APPS_CONFIG_FILE" "$TMPDIR/saved-settings"
inventory 102
run 0 --dry-run
event download
event 'upstream:102:dry=yes:backup=yes:storage=local:reboot=no'
echo 'ok - preview reads selection only and differs from upstream dry-run'

inventory 105 102 101 103 104
configure 'CONTAINERS="102, 101,102,00101,900"'
run 0
status 'last_invocation_configured_mode=include'
status 'last_invocation_include_ids=102,101,900'
status 'last_invocation_selected_ids=102,101'
status 'last_invocation_selected_count=2'
status 'last_invocation_missing_ids=900'
status 'last_invocation_skipped_ids=900:not_local'
status 'containers=102,101'
status 'container_count=2'
absent_event '/config$'
event 'upstream:102,101:dry=no:backup=no:storage=:reboot=no'
event 'healthcheck:/start'
event 'healthcheck:'
grep -qF 'Missing or non-local IDs: 900' "$TEST_NOTIFY" || fail 'missing notification warning'
cmp "$UPDATE_COMMUNITY_APPS_CONFIG_FILE" "$TMPDIR/saved-settings"

configure 'CONTAINER_IDS=104,102' 'CONTAINERS="104 102"'
run 0 --dry-run
status 'last_invocation_selected_ids=104,102'
event 'upstream:104,102:dry=yes:backup=no:storage=:reboot=no'
completed=$(grep '^log_file=' "$UPDATE_COMMUNITY_APPS_STATUS_FILE")
configure 'CONTAINERS=900,901'
run 0
absent_event '^(download|upstream:)'
status 'last_invocation_result=skipped'
status 'last_invocation_reason=no_local_selection'
status 'last_invocation_selected_count=0'
status "$completed"
event 'healthcheck:'
grep -qF 'Skipped (no-op)' "$TEST_HC_BODY" || fail 'no-op healthcheck body missing'
grep -qF 'Skipped (no-op)' "$TEST_NOTIFY" || fail 'no-op notification missing'
if grep -q 'completed app update' "$TEST_HC_BODY"; then fail 'stale upstream log reused'; fi
inventory
run 0 --dry-run
status 'last_invocation_selected_ids='
absent_event '^(download|upstream:)'
echo 'ok - legacy include, aliases, stable order, stopped containers, deleted IDs, safe no-op and healthcheck'

export PVE_INVENTORY_FAIL=yes
run 1
unset PVE_INVENTORY_FAIL
status 'last_invocation_result=failed'
status 'last_invocation_reason=inventory_error'
status 'last_invocation_selected_count=0'
status "$completed"
event 'healthcheck:/fail'
absent_event '^(download|upstream:)'
grep -qx 'severity=error' "$TEST_NOTIFY" || fail 'inventory failure notification severity'
grep -qF 'Local LXC inventory query failed' "$TEST_HC_BODY" || fail 'inventory failure log missing'
for malformed in '' '{}' '[{"vmid":101}]' '[{"vmid":101,"status":"running","type":"qemu"}]' \
    '[{"vmid":101,"status":"running","node":"another-node"}]' \
    '[{"vmid":101,"status":"running"},{"vmid":101,"status":"stopped"}]'; do
  printf '%s\n' "$malformed" >"$PVE_INVENTORY_FILE"
  run 1 --dry-run
  status 'last_invocation_reason=inventory_error'
  grep -q '^last_invocation_inventory_error=Malformed' "$UPDATE_COMMUNITY_APPS_STATUS_FILE" || fail 'wrong inventory error'
  absent_event '^(download|upstream:)'
done
export PVE_INVENTORY_FAIL=yes
run 0 --status
absent_event '^pvesh:'
run 0 --refresh-upstream-cache
absent_event '^(pvesh:|healthcheck:|upstream:)'
exec 7>"$UPDATE_COMMUNITY_APPS_LOCK_FILE"
flock -n 7
run 0
status 'last_invocation_reason=already_running'
absent_event '.*'
flock -u 7
exec 7>&-
unset PVE_INVENTORY_FAIL
echo 'ok - fail-closed inventory, status and cache isolation, lock before discovery'

inventory 105 104 103 102 101
configure 'CONTAINER_MODE=exclude' 'EXCLUDE_CONTAINERS="102, 0108,102"'
run 0
status 'last_invocation_excluded_ids=102,108'
status 'last_invocation_effective_mode=exclude'
status 'last_invocation_selected_ids=101,105'
status 'last_invocation_missing_ids=108'
status 'last_invocation_skipped_ids=102:excluded,103:untagged,104:untagged'
inventory 108 105 103 102
run 0
status 'last_invocation_selected_ids=105'
status 'last_invocation_missing_ids='
status 'last_invocation_skipped_ids=102:excluded,103:untagged,108:excluded'
cmp "$UPDATE_COMMUNITY_APPS_CONFIG_FILE" "$TMPDIR/saved-settings"
configure 'CONTAINER_MODE=exclude' 'EXCLUDE_CONTAINERS=""'
run 0 --dry-run
status 'last_invocation_selected_ids=102,105,108'
event 'upstream:102,105,108:dry=yes:backup=no:storage=:reboot=no'
configure 'CONTAINER_MODE=exclude' 'EXCLUDE_CONTAINERS="102 103 105 108"'
run 0
status 'last_invocation_selected_count=0'
absent_event '^(download|upstream:)'
configure 'CONTAINER_MODE=all'
run 0
status 'last_invocation_selected_ids=102,105,108'
inventory 106 104 101
run 1
status 'last_invocation_selected_ids=101'
status 'last_invocation_eligibility_errors=106'
status 'last_invocation_skipped_ids=104:untagged,106:config_lookup_failed'
event 'upstream:101:dry=no:backup=no:storage=:reboot=no'
event 'healthcheck:/fail'
inventory 106
printf '{"tags":{}}\n' >"$PVE_CONFIG_DIR/106.json"
run 1
status 'last_invocation_reason=eligibility_lookup_failed'
absent_event '^(download|upstream:)'
inventory 101 102 103 105 108
for mode in all exclude; do
  configure "CONTAINER_MODE=$mode"
  run 0 '103,102' dry-run
  status "last_invocation_configured_mode=$mode"
  status 'last_invocation_effective_mode=include'
  status 'last_invocation_selected_ids=103,102'
  event 'upstream:103,102:dry=yes:backup=no:storage=:reboot=no'
  absent_event '/config$'
  run 0 --dry-run 103
  status 'last_invocation_selected_ids=103'
  run 2 --dry-run ''
  absent_event '.*'
  run 0 900
  absent_event '^(download|upstream:)'
done
echo 'ok - dynamic modes, exact tags, eligibility failure, re-enrollment and narrowing CLI overrides'

for bad in 'CONTAINER_MODE=' 'CONTAINER_MODE=everything' 'CONTAINERS=101x' 'CONTAINERS=' 'EXCLUDE_CONTAINERS=101'; do
  configure "$bad"
  run 2
  absent_event '.*'
done
configure 'CONTAINER_MODE=all' 'CONTAINERS=101'
run 2 101
configure 'CONTAINER_MODE=all' 'EXCLUDE_CONTAINERS=101'
run 2
configure 'CONTAINER_MODE=include' 'CONTAINERS=101' 'CONTAINER_IDS=102'
run 2
configure 'CONTAINER_MODE=all' 'CONTAINER_MODE=exclude'
run 2
for bad in 'abc' ',,,' '101,,102' '101,'; do
  configure 'CONTAINER_MODE=exclude' "EXCLUDE_CONTAINERS=$bad"
  run 2
  absent_event '.*'
done
configure 'CONTAINER_MODE=exclude' "EXCLUDE_CONTAINERS=\$(touch $TMPDIR/not-executed)"
run 2
[ ! -e "$TMPDIR/not-executed" ]
absent_event '.*'
echo 'ok - invalid, empty and conflicting settings never reach discovery or upstream'

for mode in all exclude; do
  for id in 101 105; do printf '{"tags":"community-script"}\n' >"$PVE_CONFIG_DIR/$id.json"; done
  printf '{"tags":"other"}\n' >"$PVE_CONFIG_DIR/103.json"
  inventory 105 103 102 101
  configure "CONTAINER_MODE=$mode"
  TEST_NEXT_TAGS=narrow run 1
  status 'last_invocation_selected_ids=102'
  status 'last_invocation_skipped_ids=103:untagged,101:tag_removed_before_dispatch,105:config_lookup_failed_before_dispatch'
  status 'last_invocation_eligibility_errors=105'
  event 'upstream:102:dry=no:backup=no:storage=:reboot=no'
  event 'healthcheck:/fail'
done
inventory 101
printf '{"tags":"community-script"}\n' >"$PVE_CONFIG_DIR/101.json"
TEST_NEXT_TAGS=remove-only run 0
status 'last_invocation_reason=no_local_selection'
status 'last_invocation_skipped_ids=101:tag_removed_before_dispatch'
absent_event '^upstream:'
printf '{"tags":"community-script"}\n' >"$PVE_CONFIG_DIR/101.json"
TEST_NEXT_TAGS=fail-only run 1
status 'last_invocation_reason=eligibility_lookup_failed'
status 'last_invocation_skipped_ids=101:config_lookup_failed_before_dispatch'
absent_event '^upstream:'
TEST_NEXT_TAGS=remove-only run 0 101
event 'upstream:101:dry=no:backup=no:storage=:reboot=no'
absent_event '/config$'
echo 'ok - dispatch rechecks tags in dynamic modes without expanding selection or filtering explicit IDs'

configure 'CONTAINERS=101,102' 'BACKUP=yes' 'BACKUP_STORAGE=local'
inventory 101 102
printf '[{"vmid":102,"status":"stopped"},{"vmid":103,"status":"running"}]\n' >"$TEST_NEXT_INVENTORY"
run 0
status 'last_invocation_selected_ids=102'
status 'last_invocation_skipped_ids=101:departed_before_dispatch'
event 'upstream:102:dry=no:backup=yes:storage=local:reboot=no'
inventory 101 102
printf '[]\n' >"$TEST_NEXT_INVENTORY"
run 0
status 'last_invocation_reason=no_local_selection'
absent_event '^upstream:'
inventory 101 102
TEST_UPSTREAM_RESULT=no-update run 0
status 'exit_code=0'
TEST_UPSTREAM_RESULT=partial run 1
status 'upstream_partial_failure_ids=101'
status 'exit_code=1'
event 'healthcheck:/fail'
TEST_UPSTREAM_RESULT=restored run 1
status 'upstream_partial_failure_ids=101'
TEST_UPSTREAM_RESULT=failure run 7
status 'exit_code=7'
[[ $(grep -c '^upstream:' "$PVE_EVENTS") == 1 ]] || fail 'upstream replayed'
event 'healthcheck:/fail'
echo 'ok - dispatch recheck, backup flags, no-update, partial failure, restore and upstream exit propagation'
