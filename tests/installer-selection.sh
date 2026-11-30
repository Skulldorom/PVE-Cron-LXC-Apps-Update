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
  '-l -u root') cat "$TEST_CRON" ;;
  '-u root -') cat >"$TEST_CRON" ;;
  *) exit 90 ;;
esac
MOCK
cat >"$TMPDIR/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == -fsSL && "$2" == -o && "$4" == https://raw.githubusercontent.com/Skulldorom/PVE-Cron-LXC-Apps-Update/main/* ]] || exit 90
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
  'Edit Config — Backups'|'Edit Config — Schedule'|'Edit Config — Mode') answer keep ;;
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
  'Review Configuration') exit 0 ;;
  *) printf 'Unexpected dialog: %s\n' "$title" >&2; exit 91 ;;
esac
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
grep -qxF "exec \"$worker\" \"\$@\"" "$shim"
echo 'ok - self-update regenerates wrapper without rewriting config or querying Proxmox'

rm "$settings" "$worker" "$shim"
: >"$TEST_CRON"
TEST_MENU=Install TEST_CASE=fresh run_installer
assert_field 'CONTAINER_MODE="all"'
assert_field 'EXCLUDE_CONTAINERS=""'
assert_field 'CONTAINERS=""'
assert_field 'BACKUP="no"'
grep -qxF "0 6 * * * $worker >>$UPDATE_COMMUNITY_APPS_CRON_LOG 2>&1" "$TEST_CRON"
[ -x "$worker" ] && [ -x "$shim" ]
echo 'ok - fresh install of dynamic mode with an explicit preview and safe isolated cron write'
