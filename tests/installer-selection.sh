#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT
export TMPDIR
mkdir -p "$TMPDIR/bin" "$TMPDIR/pve-configs" "$TMPDIR/installed" "$TMPDIR/etc"
install -m 0755 "$ROOT/tests/fixtures/pvesh" "$TMPDIR/bin/pvesh"
export PATH="$TMPDIR/bin:$PATH"
export UPDATE_COMMUNITY_APPS_LOCAL_SCRIPT="$TMPDIR/installed/update-community-apps.sh"
export UPDATE_COMMUNITY_APPS_WRAPPER_SCRIPT="$TMPDIR/installed/update-community-apps-wrapper.sh"
export UPDATE_COMMUNITY_APPS_CONFIG_FILE="$TMPDIR/etc/settings"
export UPDATE_COMMUNITY_APPS_OLD_CONFIG_FILE="$TMPDIR/etc/legacy"
export UPDATE_COMMUNITY_APPS_CRON_LOG="$TMPDIR/cron.log"
export UPDATE_COMMUNITY_APPS_LOGROTATE_FILE="$TMPDIR/etc/logrotate"
export PVE_INVENTORY_FILE="$TMPDIR/inventory" PVE_CONFIG_DIR="$TMPDIR/pve-configs" PVE_EVENTS="$TMPDIR/inventory-events"
export TEST_CRON="$TMPDIR/crontab" TEST_CURRENT_OPTION="$TMPDIR/option"
export TEST_DIALOGS="$TMPDIR/dialogs" TEST_CASE='' TEST_ROOT="$ROOT" TEST_MENU=Edit
export TEST_FAILURE='' TEST_CRON_WRITES="$TMPDIR/cron-writes" TEST_CRON_READS="$TMPDIR/cron-reads" TEST_DOWNLOADS="$TMPDIR/downloads"
worker=$UPDATE_COMMUNITY_APPS_LOCAL_SCRIPT
settings=$UPDATE_COMMUNITY_APPS_CONFIG_FILE
shim=$UPDATE_COMMUNITY_APPS_WRAPPER_SCRIPT
cp "$ROOT/update-community-apps.sh" "$worker"
cp "$ROOT/logrotate.conf" "$UPDATE_COMMUNITY_APPS_LOGROTATE_FILE"
printf '[{"vmid":102,"status":"stopped","name":"demo"},{"vmid":101,"status":"running","name":"one"}]\n' >"$PVE_INVENTORY_FILE"
printf '{"tags":"community-script"}\n' >"$PVE_CONFIG_DIR/101.json"
printf '{"tags":"proxmox-helper-scripts"}\n' >"$PVE_CONFIG_DIR/102.json"

cat >"$TMPDIR/bin/id" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == -u ]] || exit 90
printf '0\n'
MOCK
cat >"$TMPDIR/bin/crontab" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  '-l -u root')
    printf 'read\n' >>"$TEST_CRON_READS"
    case "$TEST_FAILURE" in
      cron-read) [[ ! -e "$TEST_CRON" ]] || head -n 1 "$TEST_CRON"; echo 'permission denied' >&2; exit 1 ;;
      cron-publish-read)
        if [[ $(wc -l <"$TEST_CRON_READS") == 3 ]]; then echo 'I/O error' >&2; exit 1; fi ;;
      cron-changed)
        if [[ $(wc -l <"$TEST_CRON_READS") == 3 ]]; then printf '8 8 * * * /usr/bin/true\n' >>"$TEST_CRON"; fi ;;
    esac
    if [[ -e "$TEST_CRON" ]]; then cat "$TEST_CRON"; else echo 'no crontab for root' >&2; exit 1; fi ;;
  '-u root -')
    printf 'write\n' >>"$TEST_CRON_WRITES"
    if [[ "$TEST_FAILURE" == cron-write ]]; then cat >/dev/null; echo 'cron rejected replacement' >&2; exit 1; fi
    cat >"$TEST_CRON" ;;
  *) exit 90 ;;
esac
MOCK
cat >"$TMPDIR/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == -fsSL && "$2" == -o && "$4" == https://raw.githubusercontent.com/Skulldorom/PVE-Cron-LXC-Apps-Update/main/* ]] || exit 90
printf '%s\n' "$4" >>"$TEST_DOWNLOADS"
case "$4" in
  */update-community-apps.sh) cp "$TEST_ROOT/update-community-apps.sh" "$3" ;;
  */logrotate.conf) cp "$TEST_ROOT/logrotate.conf" "$3" ;;
  *) exit 91 ;;
esac
MOCK
for cmd in pct vzdump clear; do
  printf '#!/usr/bin/env bash\nexit %s\n' "$([ "$cmd" = clear ] && echo 0 || echo 90)" >"$TMPDIR/bin/$cmd"
done
cat >"$TMPDIR/bin/whiptail" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
args=("$@")
printf '%s\n' "$@" >>"$TEST_DIALOGS"
title=''
while [ "$#" -gt 0 ]; do
  if [ "$1" = --title ]; then title=$2; break; fi
  shift
done
answer() { printf '%s\n' "$1" >&2; }
case "$title" in
  'Main Menu')
    if [ -f "$TEST_CURRENT_OPTION" ]; then answer Exit; else touch "$TEST_CURRENT_OPTION"; answer "$TEST_MENU"; fi ;;
  'Edit Config — Containers')
    case "$TEST_CASE" in
      keep-missing|all|cancel-all|include) answer change ;;
      escape) exit 255 ;;
      *) answer keep ;;
    esac ;;
  'Edit Config — Notifications')
    if [[ " ${args[*]} " == *' --yesno '* ]]; then
      case "$TEST_CASE" in notify-escape) exit 255 ;; *) exit 0 ;; esac
    fi
    case "$TEST_CASE" in notify|review-cancel|notify-escape) answer change ;; *) answer keep ;; esac ;;
  'Edit Config — Schedule') if [ "$TEST_CASE" = schedule ]; then answer change; else answer keep; fi ;;
  'Edit Config — Frequency') answer daily ;;
  'Edit Config — Hour') answer 6 ;;
  'Edit Config — Backups'|'Edit Config — Mode') answer keep ;;
  'Container Selection Mode')
    case "$TEST_CASE" in
      include) answer include ;;
      all|cancel-all|fresh) answer all ;;
      keep-missing) answer exclude ;;
      *) exit 90 ;;
    esac ;;
  'Container Selection')
    case "$TEST_CASE" in
      keep-missing)
        [[ " ${args[*]} " == *' 108 Missing or on another node ON '* ]] || exit 90
        answer '"108" "102"' ;;
      include)
        [[ " ${args[*]} " == *' 200 Missing or on another node ON '* ]] || exit 90
        answer '"200" "102"' ;;
      *) exit 90 ;;
    esac ;;
  'Container Selection Preview')
    [[ " ${args[*]} " == *' --defaultno '* ]] || exit 90
    if [ "$TEST_CASE" = cancel-all ]; then exit 1; fi ;;
  'Edit Config — Review')
    if [ "$TEST_CASE" = review-cancel ]; then exit 1; fi ;;
  'Schedule — Frequency') answer daily ;;
  'Schedule — Daily Hour') answer 6 ;;
  Notifications) exit 0 ;;
  'Install — Backups'|'Dry-run') exit 1 ;;
  'Review Configuration'|'Preview Selection'|Update) exit 0 ;;
  *) printf 'Unexpected dialog: %s\n' "$title" >&2; exit 91 ;;
esac
MOCK
cat >"$TMPDIR/bin/install" <<'MOCK'
#!/usr/bin/env bash
if [[ "$TEST_FAILURE" == worker-stage ]]; then exit 1; fi
exec /usr/bin/install "$@"
MOCK
cat >"$TMPDIR/bin/cat" <<'MOCK'
#!/usr/bin/env bash
if [[ "$TEST_FAILURE" == config-write && $# == 0 && $(readlink /proc/$$/fd/1) == "$UPDATE_COMMUNITY_APPS_CONFIG_FILE".tmp.* ]]; then
  printf 'partial config\n'
  exit 1
fi
exec /usr/bin/cat "$@"
MOCK
cat >"$TMPDIR/bin/chmod" <<'MOCK'
#!/usr/bin/env bash
if [[ "$TEST_FAILURE" == wrapper-stage && ${2:-} == "$UPDATE_COMMUNITY_APPS_WRAPPER_SCRIPT".tmp.* ]]; then exit 1; fi
exec /usr/bin/chmod "$@"
MOCK
cat >"$TMPDIR/bin/mv" <<'MOCK'
#!/usr/bin/env bash
if [[ "$TEST_FAILURE" == config-publish && ${3:-} == "$UPDATE_COMMUNITY_APPS_CONFIG_FILE".tmp.* ]]; then exit 1; fi
exec /usr/bin/mv "$@"
MOCK
chmod +x "$TMPDIR/bin/"*

run_installer() {
  rm -f "$TEST_CURRENT_OPTION"
  : >"$TEST_DIALOGS"
  if ! bash "$ROOT/install.sh" >"$TMPDIR/output" 2>&1 <<<""; then
    cat "$TMPDIR/output" "$TEST_DIALOGS" >&2
    exit 1
  fi
}
assert_field() { grep -qxF "$1" "$settings" || { printf 'Missing config field: %s\n' "$1" >&2; cat "$settings" "$TEST_DIALOGS" >&2; exit 1; }; }

cat >"$settings" <<'CFG'
CONTAINER_MODE="exclude"
CONTAINERS=""
EXCLUDE_CONTAINERS="108"
BACKUP_STORAGE="retained-storage"
BACKUP="no"
NOTIFY="no"
AUTO_REBOOT="no"
UPSTREAM_REFRESH="no"
ALLOW_CACHED_UPSTREAM="no"
DRY_RUN="yes"
HEALTHCHECK_URL="https://hc.test/secret"
CFG
printf '12 3 * * 4 %s "101" "local" >>%s 2>&1\n' "$worker" "$UPDATE_COMMUNITY_APPS_CRON_LOG" >"$TEST_CRON"
cp "$settings" "$TMPDIR/previous"
cp "$TEST_CRON" "$TMPDIR/previous-cron"

for TEST_CASE in escape cancel-all review-cancel notify-escape; do
  run_installer
  cmp "$settings" "$TMPDIR/previous"
  cmp "$TEST_CRON" "$TMPDIR/previous-cron"
  [ ! -f "$shim" ]
done
echo 'ok - cancel mode confirmation, setting menus, Yes/No escape and final review without writes'

TEST_CASE=notify run_installer
cmp "$TEST_CRON" "$TMPDIR/previous-cron"
for field in 'CONTAINER_MODE="exclude"' 'EXCLUDE_CONTAINERS="108"' 'CONTAINERS=""' 'NOTIFY="yes"' \
    'BACKUP="no"' 'BACKUP_STORAGE="retained-storage"' 'AUTO_REBOOT="no"' 'UPSTREAM_REFRESH="no"' \
    'ALLOW_CACHED_UPSTREAM="no"' 'HEALTHCHECK_URL="https://hc.test/secret"' 'DRY_RUN="yes"'; do
  assert_field "$field"
done
grep -Fq 'Selected now (2): 101,102' "$TEST_DIALOGS"
grep -Fq 'Existing cron entry is unchanged' "$TEST_DIALOGS"

TEST_CASE=keep-missing run_installer
assert_field 'EXCLUDE_CONTAINERS="108,102"'
grep -Fq 'Selected now (1): 101' "$TEST_DIALOGS"
grep -Fq 'Saved IDs not local: 108' "$TEST_DIALOGS"
grep -qxF "12 3 * * 4 $worker >>$UPDATE_COMMUNITY_APPS_CRON_LOG 2>&1" "$TEST_CRON"
TEST_CASE=all run_installer
assert_field 'CONTAINER_MODE="all"'
assert_field 'CONTAINERS=""'
assert_field 'EXCLUDE_CONTAINERS=""'
grep -Fq 'including future containers, will automatically be enrolled' "$TEST_DIALOGS"
printf 'CONTAINER_IDS="200,102"\nBACKUP=no\nNOTIFY=no\n' >"$settings"
TEST_CASE=include run_installer
assert_field 'CONTAINER_MODE="include"'
assert_field 'CONTAINERS="200,102"'
grep -Fq 'Selected now (1): 102' "$TEST_DIALOGS"
echo 'ok - settings round trip, missing selections retained, opt-in and inactive keys cleared'

printf '\n# Preserve fields unknown to this installer\nNEW_FIELD=yes\n' >>"$settings"
cp "$settings" "$TMPDIR/before-update"
cp "$TEST_CRON" "$TMPDIR/before-update-cron"
rm "$shim"
: >"$PVE_EVENTS"
TEST_MENU=Update run_installer
cmp "$settings" "$TMPDIR/before-update"
cmp "$TEST_CRON" "$TMPDIR/before-update-cron"
[ -x "$shim" ]
bash -n "$shim"
[ ! -s "$PVE_EVENTS" ]
grep -qxF "exec $worker \"\$@\"" "$shim"
echo 'ok - self-update regenerates wrapper without rewriting config or querying Proxmox'

cp "$shim" "$TMPDIR/saved-shim"
: >"$TEST_DOWNLOADS"
: >"$TEST_CRON_WRITES"
TEST_MENU=Preview run_installer
cmp "$settings" "$TMPDIR/before-update"
cmp "$TEST_CRON" "$TMPDIR/before-update-cron"
cmp "$shim" "$TMPDIR/saved-shim"
[ ! -s "$TEST_DOWNLOADS" ] && [ ! -s "$TEST_CRON_WRITES" ]
grep -Fq 'Read-only selection from saved config' "$TEST_DIALOGS"
grep -Fq 'Selected now (1): 102' "$TEST_DIALOGS"
echo 'ok - preview reads saved selection without downloading or changing installation'

cat >"$TMPDIR/unrelated-cron" <<CRON
# Keep this comment mentioning $worker
MAILTO=root
4 2 * * * /usr/bin/logger $worker
@reboot /usr/bin/true
CRON
cat "$TMPDIR/unrelated-cron" >"$TEST_CRON"
printf '12 3 * * 4 %s "101" "local" >>%s 2>&1\n' "$worker" "$UPDATE_COMMUNITY_APPS_CRON_LOG" >>"$TEST_CRON"
cp "$TEST_CRON" "$TMPDIR/edit-cron"
for failure in config-write config-publish wrapper-stage cron-read cron-publish-read cron-write; do
  : >"$TEST_CRON_WRITES"
  : >"$TEST_CRON_READS"
  TEST_FAILURE=$failure TEST_CASE=all run_installer
  cmp "$settings" "$TMPDIR/before-update"
  cmp "$shim" "$TMPDIR/saved-shim"
  cmp "$TEST_CRON" "$TMPDIR/edit-cron"
  if [ "$failure" = cron-write ]; then [ "$(wc -l <"$TEST_CRON_WRITES")" -eq 1 ]; else [ ! -s "$TEST_CRON_WRITES" ]; fi
  grep -Fq '[Error]' "$TMPDIR/output"
  ! grep -Fq 'Configuration updated.' "$TMPDIR/output" || exit 1
done
: >"$TEST_CRON_WRITES"
: >"$TEST_CRON_READS"
TEST_FAILURE=cron-changed TEST_CASE=all run_installer
cat "$TMPDIR/edit-cron" <(printf '8 8 * * * /usr/bin/true\n') | cmp "$TEST_CRON" -
cmp "$settings" "$TMPDIR/before-update"
cmp "$shim" "$TMPDIR/saved-shim"
[ ! -s "$TEST_CRON_WRITES" ]
grep -Fq 'Root crontab changed' "$TMPDIR/output"
cp "$TMPDIR/edit-cron" "$TEST_CRON"
TEST_CASE=schedule run_installer
head -n 4 "$TEST_CRON" | cmp "$TMPDIR/unrelated-cron" -
grep -qxF "0 6 * * * $worker \"101\" \"local\" >>$UPDATE_COMMUNITY_APPS_CRON_LOG 2>&1" "$TEST_CRON"
TEST_CASE=all run_installer
head -n 4 "$TEST_CRON" | cmp "$TMPDIR/unrelated-cron" -
[ "$(wc -l <"$TEST_CRON")" -eq 5 ]
echo 'ok - edit rolls back on staging, publish and cron failures; unrelated cron jobs survive'

mv "$settings" "$UPDATE_COMMUNITY_APPS_OLD_CONFIG_FILE"
printf '\n# older installed worker\n' >>"$worker"
cp "$worker" "$TMPDIR/old-worker"
cp "$shim" "$TMPDIR/old-shim"
printf '12 3 * * 4 %s >>%s 2>&1\n' "$shim" "$UPDATE_COMMUNITY_APPS_CRON_LOG" >"$TEST_CRON"
cp "$TEST_CRON" "$TMPDIR/legacy-cron"
TEST_FAILURE=cron-write TEST_MENU=Update run_installer
[ ! -e "$settings" ]
cmp "$worker" "$TMPDIR/old-worker"
cmp "$shim" "$TMPDIR/old-shim"
cmp "$TEST_CRON" "$TMPDIR/legacy-cron"
! grep -Eq 'Migration complete|\[OK\].*Updated ' "$TMPDIR/output" || exit 1
if TEST_FAILURE=cron-write bash "$ROOT/install.sh" --migrate-only >"$TMPDIR/output" 2>&1; then exit 1; fi
[ ! -e "$settings" ]
cmp "$TEST_CRON" "$TMPDIR/legacy-cron"
TEST_MENU=Update run_installer
cmp "$worker" "$ROOT/update-community-apps.sh"
assert_field 'CONTAINER_MODE="all"'
grep -qxF "12 3 * * 4 $worker >>$UPDATE_COMMUNITY_APPS_CRON_LOG 2>&1" "$TEST_CRON"
echo 'ok - migration failure rolls back worker update and can be retried'

rm "$settings" "$worker" "$shim" "$UPDATE_COMMUNITY_APPS_OLD_CONFIG_FILE"
cp "$TMPDIR/unrelated-cron" "$TEST_CRON"
for failure in worker-stage config-publish cron-write; do
  TEST_FAILURE=$failure TEST_MENU=Install TEST_CASE=fresh run_installer
  [ ! -e "$settings" ] && [ ! -e "$worker" ] && [ ! -e "$shim" ] || exit 1
  cmp "$TMPDIR/unrelated-cron" "$TEST_CRON"
  grep -Fq '[Error]' "$TMPDIR/output"
  ! grep -Eq 'Installation Complete|Installed to|Cron schedule added' "$TMPDIR/output" || exit 1
done
if find "$TMPDIR/installed" "$TMPDIR/etc" \( -name '*.tmp.*' -o -name '*.rollback.*' \) | grep -q .; then exit 1; fi
echo 'ok - failed fresh install leaves no worker, wrapper, config or temporary files'

rm "$TEST_CRON"
TEST_MENU=Install TEST_CASE=fresh run_installer
assert_field 'CONTAINER_MODE="all"'
assert_field 'EXCLUDE_CONTAINERS=""'
assert_field 'CONTAINERS=""'
assert_field 'BACKUP="no"'
grep -qxF "0 6 * * * $worker >>$UPDATE_COMMUNITY_APPS_CRON_LOG 2>&1" "$TEST_CRON"
[ -x "$worker" ] && [ -x "$shim" ]
echo 'ok - fresh install of dynamic mode with an explicit preview and safe isolated cron write'
