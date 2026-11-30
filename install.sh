#!/usr/bin/env bash
# Community Apps Update — Installer
# Installs update-community-apps.sh and provides interactive cron configuration.
#
# Usage:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Skulldorom/PVE-Cron-LXC-Apps-Update/main/install.sh)"

set -euo pipefail

REPO_URL="https://raw.githubusercontent.com/Skulldorom/PVE-Cron-LXC-Apps-Update/main"
SCRIPT_URL="${REPO_URL}/update-community-apps.sh"
LOGROTATE_URL="${REPO_URL}/logrotate.conf"
LOCAL_SCRIPT="${UPDATE_COMMUNITY_APPS_LOCAL_SCRIPT:-/usr/local/bin/update-community-apps.sh}"
LOG_FILE="${UPDATE_COMMUNITY_APPS_CRON_LOG:-/var/log/update-community-apps-cron.log}"
LOGROTATE_FILE="${UPDATE_COMMUNITY_APPS_LOGROTATE_FILE:-/etc/logrotate.d/update-community-apps}"
CONFIG_FILE="${UPDATE_COMMUNITY_APPS_CONFIG_FILE:-/etc/update-community-apps.conf}"
OLD_CONFIG_FILE="${UPDATE_COMMUNITY_APPS_OLD_CONFIG_FILE:-/etc/update-community-apps/config}"
WRAPPER_SCRIPT="${UPDATE_COMMUNITY_APPS_WRAPPER_SCRIPT:-/usr/local/bin/update-community-apps-wrapper.sh}"
NODE_NAME="$(hostname -s 2>/dev/null || true)"
declare -A LXC_LABELS=()

# ── Colour helpers ───────────────────────────────────────────────────────────
RED='\e[31m'; GREEN='\e[32m'; YELLOW='\e[33m'; BLUE='\e[36m'; NC='\e[0m'
msg_info()  { echo -e "  ${BLUE}[Info]${NC}  $*"; }
msg_ok()    { echo -e "  ${GREEN}[OK]${NC}    $*"; }
msg_error() { echo -e "  ${RED}[Error]${NC} $*" >&2; }

# ── Banner ───────────────────────────────────────────────────────────────────
banner() {
  clear
  cat <<'BANNER'

  Community Apps Update — Cron Installer
  https://github.com/Skulldorom/PVE-Cron-LXC-Apps-Update

  DISCLAIMER: This project is NOT affiliated with, endorsed by, or
  connected to community-scripts / Proxmox VE Helper Scripts in any way.
  It is an independent wrapper that automates their update-apps.sh tool.

BANNER
}

# ── Prerequisite checks ──────────────────────────────────────────────────────
check_root() {
  if [ "$(id -u)" -ne 0 ]; then
    msg_error "This script must be run as root."
    exit 1
  fi
}

check_whiptail() {
  if ! command -v whiptail &>/dev/null; then
    msg_error "whiptail is required. Install the Debian package with: apt install whiptail"
    exit 1
  fi
}

check_deps() {
  local missing=()
  for cmd in curl pct pvesh vzdump; do
    command -v "$cmd" &>/dev/null || missing+=("$cmd")
  done
  if [ ${#missing[@]} -gt 0 ]; then
    msg_error "Missing required commands: ${missing[*]}"

    local apt_packages=()
    local needs_proxmox_tools=0
    local cmd
    for cmd in "${missing[@]}"; do
      case "$cmd" in
        curl) apt_packages+=("$cmd") ;;
        pct|pvesh|vzdump) needs_proxmox_tools=1 ;;
      esac
    done

    if [ ${#apt_packages[@]} -gt 0 ]; then
      msg_info "Install missing Debian packages with: apt install ${apt_packages[*]}"
    fi
    if [ "$needs_proxmox_tools" -eq 1 ]; then
      msg_info "This installer must run on a Proxmox VE host with Proxmox tools (pct, pvesh, vzdump) available."
    fi
    exit 1
  fi
}

# BEGIN SHARED SELECTION (kept identical in the standalone installer and worker)
normalize_container_list() {
  local value=${1//[[:space:]]/,} id result='' seen=,
  local -a ids
  IFS=, read -ra ids <<<"$value"
  for id in "${ids[@]}"; do
    [ -n "$id" ] || continue
    if [[ "$id" =~ ^[0-9]+$ ]]; then
      id=${id#"${id%%[!0]*}"} # canonical decimal, never Bash octal arithmetic
      id=${id:-0}
    fi
    [[ "$seen" == *",$id,"* ]] && continue
    result+="${result:+,}$id"
    seen+="$id,"
  done
  printf '%s\n' "$result"
}

list_has_id() { [[ ",$1," == *",$2,"* ]]; }
valid_id_list() { [[ "$1" =~ ^[0-9]+(,[0-9]+)*$ ]]; }

read_settings() {
  local file=$1 line key value
  local -A selection_keys=()
  CONFIG_LOAD_ERROR=""
  CONTAINER_MODE=include CONTAINERS='' EXCLUDE_CONTAINERS=''
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    [ -z "$line" ] && continue
    if [[ ! "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      CONFIG_LOAD_ERROR="Malformed config line in $file (expected KEY=value)"
      return 2
    fi
    key="${line%%=*}"
    value=$(printf '%s\n' "${line#*=}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/^"//; s/"$//')
    [ "$key" != CONTAINER_IDS ] || key=CONTAINERS
    case "$key" in
      CONTAINERS)
        # A spelling that means no IDs must not make stale input look like
        # explicit opt-in to a dynamic mode.
        if [[ "$value" == *,* && ! "$value" =~ [^,[:space:]] ]]; then
          CONFIG_LOAD_ERROR="Invalid CONTAINERS: expected numeric IDs or an empty value"
          return 2
        fi
        ;;
      EXCLUDE_CONTAINERS)
        # Unlike a legacy include list, punctuation-only input must not
        # normalize to an empty exclusion list (which would enroll all LXCs).
        if [[ ! "$value" =~ ^[[:space:]]*$ && ! "$value" =~ ^[[:space:]]*[0-9]+(([[:space:]]*,[[:space:]]*|[[:space:]]+)[0-9]+)*[[:space:]]*$ ]]; then
          CONFIG_LOAD_ERROR="Invalid EXCLUDE_CONTAINERS: expected numeric IDs or an empty list"
          return 2
        fi
        ;;
    esac
    case "$key" in
      CONTAINERS|EXCLUDE_CONTAINERS) value=$(normalize_container_list "$value") ;;
    esac
    case "$key" in
      CONTAINER_MODE|CONTAINERS|EXCLUDE_CONTAINERS)
        if [[ ${selection_keys[$key]+set} && ${selection_keys[$key]} != "$value" ]]; then
          CONFIG_LOAD_ERROR="Conflicting $key settings (CONTAINERS and CONTAINER_IDS are aliases)"
          return 2
        fi
        selection_keys[$key]=$value
        printf -v "$key" '%s' "$value"
        ;;
      BACKUP_STORAGE|BACKUP|NOTIFY|DRY_RUN|AUTO_REBOOT|UPSTREAM_REFRESH|ALLOW_CACHED_UPSTREAM|HEALTHCHECK_URL)
        printf -v "$key" '%s' "$value"
        ;;
    esac
  done <"$file" || { CONFIG_LOAD_ERROR="Cannot read config: $file"; return 2; }
  return 0
}

validate_selection() {
  local mode=$1 includes=$2 excludes=$3 allow_empty_include=${4:-no}
  case "$mode" in
    include)
      if ! valid_id_list "$includes" && [[ -n "$includes" || "$allow_empty_include" != yes ]]; then
        echo "Container IDs must be a comma-separated list of numeric IDs"; return 2
      fi
      if [ -n "$excludes" ]; then echo "EXCLUDE_CONTAINERS requires exclude mode"; return 2; fi
      ;;
    exclude|all)
      if [ -n "$includes" ]; then echo "CONTAINERS must be empty in $mode mode"; return 2; fi
      if [ -n "$excludes" ] && { [ "$mode" = all ] || ! valid_id_list "$excludes"; }; then
        echo "EXCLUDE_CONTAINERS requires exclude mode and numeric IDs"; return 2
      fi
      ;;
    *) echo "Invalid CONTAINER_MODE: expected include, exclude, or all"; return 2 ;;
  esac
}

discover_local_lxcs() {
  local data rows id state name
  LOCAL_LXC_IDS=()
  LXC_LABELS=()
  INVENTORY_ERROR=""
  if [[ ! "$NODE_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]*$ ]]; then
    INVENTORY_ERROR="Cannot determine local Proxmox node name"; return 1
  fi
  if ! data=$(pvesh --noproxy get "/nodes/$NODE_NAME/lxc" --output-format json); then
    INVENTORY_ERROR="Local LXC inventory query failed (node $NODE_NAME)"; return 1
  fi
  # Parse the per-node, LXC-only API. JSON::PP ships with Perl; do not
  # interpret a failed command, blank output, or a partial response as [].
  if ! rows=$(LOCAL_NODE="$NODE_NAME" perl -MJSON::PP -0777 -ne '
    my $rows = decode_json($_);
    die "expected an LXC array\n" unless ref($rows) eq "ARRAY";
    my %seen;
    for my $row (@$rows) {
      die "invalid LXC row\n" unless ref($row) eq "HASH" &&
        !ref($row->{vmid}) && ($row->{vmid} // "") =~ /\A[1-9][0-9]{0,8}\z/ &&
        ($row->{status} // "") =~ /\A(?:running|stopped)\z/ &&
        (!exists($row->{type}) || ($row->{type} // "") eq "lxc") &&
        (!exists($row->{node}) || ($row->{node} // "") eq $ENV{LOCAL_NODE}) &&
        !$seen{$row->{vmid}}++;
    }
    for my $row (sort { $a->{vmid} <=> $b->{vmid} } @$rows) {
      my $name = $row->{name} // "";
      $name = "" if ref $name;
      $name =~ s/[^a-zA-Z0-9._-]/?/g;
      printf "%s\t%s\t%s\n", $row->{vmid}, $row->{status}, $name;
    }
  ' 2>/dev/null <<<"$data"); then
    INVENTORY_ERROR="Malformed local LXC inventory (node $NODE_NAME)"; return 1
  fi
  while IFS=$'\t' read -r id state name; do
    [ -n "$id" ] || continue
    LOCAL_LXC_IDS+=("$id")
    LXC_LABELS[$id]="${name:-CT$id} ($state)"
  done <<<"$rows"
}

# Return 0 for an exact eligible tag, 1 for no tag, 2 for an unknown result.
check_community_tags() {
  local config tags
  config=$(pvesh --noproxy get "/nodes/$NODE_NAME/lxc/$1/config" --output-format json) || return 2
  tags=$(perl -MJSON::PP -0777 -ne '
    my $config = decode_json($_);
    die "invalid LXC config\n" unless ref($config) eq "HASH";
    if (exists $config->{tags}) {
      die "invalid tags field\n" unless defined($config->{tags}) && !ref($config->{tags}) &&
        $config->{tags} =~ /\A[a-zA-Z0-9_+.\-;,\s]*\z/;
      print $config->{tags};
    }
  ' 2>/dev/null <<<"$config") || return 2
  tags=${tags//[[:space:],]/;}
  [[ ";$tags;" == *';community-script;'* || ";$tags;" == *';proxmox-helper-scripts;'* ]]
}

# Selection is separate from inventory, and does not alter configured lists.
select_local_lxcs() {
  local mode=$1 includes=$2 excludes=$3 id tag_status
  local -a ids
  SELECTED_IDS=() MISSING_IDS=() SKIPPED_IDS=() ELIGIBILITY_ERRORS=()
  if [ "$mode" = include ]; then
    IFS=, read -ra ids <<<"$includes"
    for id in "${ids[@]}"; do
      if [[ ${LXC_LABELS[$id]+local} ]]; then
        SELECTED_IDS+=("$id")
      else
        MISSING_IDS+=("$id")
        SKIPPED_IDS+=("$id:not_local")
      fi
    done
  else
    IFS=, read -ra ids <<<"$excludes"
    for id in "${ids[@]}"; do
      [[ ${LXC_LABELS[$id]+local} ]] || MISSING_IDS+=("$id")
    done
    for id in "${LOCAL_LXC_IDS[@]}"; do
      if list_has_id "$excludes" "$id"; then
        SKIPPED_IDS+=("$id:excluded")
      elif check_community_tags "$id"; then
        SELECTED_IDS+=("$id")
      else
        tag_status=$?
        if [ "$tag_status" -eq 2 ]; then
          ELIGIBILITY_ERRORS+=("$id")
          SKIPPED_IDS+=("$id:config_lookup_failed")
        else
          SKIPPED_IDS+=("$id:untagged")
        fi
      fi
    done
  fi
}

join_ids() { local IFS=,; printf '%s' "$*"; }
# END SHARED SELECTION

# ── Discover backup-capable storages ─────────────────────────────────────────
# Uses the same detection logic as the upstream community-scripts update-apps.sh,
# with the addition of per-node filtering (nodes directive in storage.cfg).
discover_storages() {
  STORAGE_ITEMS=()
  local node_name
  node_name=$(hostname -s)

  local storages
  storages=$(awk -v node="$node_name" '
    function node_allowed(nodes) {
      if (nodes == "") return 1
      split(nodes, node_items, /[[:space:],]+/)
      for (i in node_items) {
        if (node_items[i] == node) return 1
      }
      return 0
    }
    /^[a-z]+:/ {
      if (name != "" && (has_backup || (!has_content && type == "dir")) && node_allowed(nodes)) {
        print name
      }
      split($0, a, ":")
      type = a[1]
      name = a[2]
      gsub(/^[ \t]+|[ \t]+$/, "", name)
      has_content = 0
      has_backup = 0
      nodes = ""
    }
    /^[ \t]*content[ \t]/ {
      has_content = 1
      if ($0 ~ /backup/) has_backup = 1
    }
    /^[ \t]*nodes[ \t]/ {
      sub(/^[ \t]*nodes[ \t]+/, "", $0)
      nodes = $0
    }
    END {
      if (name != "" && (has_backup || (!has_content && type == "dir")) && node_allowed(nodes)) {
        print name
      }
    }
  ' /etc/pve/storage.cfg)

  while read -r storage; do
    [ -n "$storage" ] && STORAGE_ITEMS+=("$storage" "")
  done <<<"$storages"
}

select_backup_storage() {
  local title="${1:-Backup Storage}"
  discover_storages

  if [ ${#STORAGE_ITEMS[@]} -eq 0 ]; then
    whiptail --backtitle "Community Apps Update" --title "No Storage Found" \
      --msgbox "No backup-capable storage accessible from node '$(hostname -s)' was found in /etc/pve/storage.cfg.\n\nMake sure a storage has backup content enabled and either no nodes restriction or includes this node." 12 70
    return 1
  fi

  whiptail --backtitle "Community Apps Update" --title "$title" \
    --menu "Select storage for pre-update backups:" 15 60 8 \
    "${STORAGE_ITEMS[@]}" \
    3>&1 1>&2 2>&3
}


# ── Log management ───────────────────────────────────────────────────────────
write_logrotate_config() {
  local retention_days="${1:-28}"
  local cron_rotations="${2:-3}"

  local tmp
  tmp=$(mktemp "${LOGROTATE_FILE}.tmp.XXXXXX") || return 1
  if ! cat >"$tmp" <<EOF
# Timestamped worker logs created by update-community-apps.sh.
# These files do not receive additional writes after each run finishes, so
# maxage is the retention mechanism that removes old timestamped logs.
/var/log/update-community-apps-[0-9]*_[0-9]*.log {
    weekly
    maxage ${retention_days}
    maxsize 10M
    missingok
    notifempty
    compress
    delaycompress
}

# Stable cron wrapper log that receives stdout/stderr from scheduled runs.
/var/log/update-community-apps-cron.log {
    daily
    rotate ${cron_rotations}
    maxsize 10M
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
}
EOF
  then
    rm -f -- "$tmp"; return 1
  fi
  if ! chmod 0644 "$tmp" || ! mv -Tf -- "$tmp" "$LOGROTATE_FILE"; then
    rm -f -- "$tmp"; return 1
  fi
}

current_log_retention() {
  if [ -f "$LOGROTATE_FILE" ]; then
    awk '/update-community-apps-\[0-9\]/ { in_worker=1; next } in_worker && /^[[:space:]]*maxage[[:space:]]+/ { print $2; exit } /^}/ { in_worker=0 }' "$LOGROTATE_FILE"
  fi
}

change_log_retention() {
  local current retention
  current=$(current_log_retention)
  current=${current:-28}

  retention=$(whiptail --backtitle "Community Apps Update" --title "Log Retention" \
    --inputbox "Keep timestamped worker logs for how many days?\n\nCurrent: ${current} days" 10 60 "$current" \
    3>&1 1>&2 2>&3) || return

  if ! [[ "$retention" =~ ^[0-9]+$ ]] || [ "$retention" -lt 1 ]; then
    whiptail --backtitle "Community Apps Update" --title "Invalid Retention" \
      --msgbox "Retention must be a positive whole number of days." 8 60
    return
  fi

  if ! write_logrotate_config "$retention" 3; then
    msg_error "Could not save logrotate configuration."; return 0
  fi
  msg_ok "Log retention set to ${retention} days in ${LOGROTATE_FILE}"
  echo ""
  read -rp "Press Enter to continue..."
}

view_logs() {
  local logs=() log size modified selected
  while IFS= read -r log; do
    [ -e "$log" ] || continue
    size=$(du -h "$log" 2>/dev/null | awk '{print $1}')
    modified=$(stat -c '%y' "$log" 2>/dev/null | cut -d. -f1)
    logs+=("$log" "${size:-?}  ${modified:-unknown}")
  done < <(find /var/log -maxdepth 1 \( -name 'update-community-apps-[0-9]*_[0-9]*.log' -o -name 'update-community-apps-cron.log*' \) -type f -printf '%T@ %p\n' 2>/dev/null | sort -rn | awk '{ $1=""; sub(/^ /, ""); print }')

  if [ ${#logs[@]} -eq 0 ]; then
    whiptail --backtitle "Community Apps Update" --title "Logs" \
      --msgbox "No update-community-apps logs were found in /var/log." 8 65
    return
  fi

  selected=$(whiptail --backtitle "Community Apps Update" --title "Logs" \
    --menu "Select a log to view:" 20 90 12 \
    "${logs[@]}" \
    3>&1 1>&2 2>&3) || return

  whiptail --backtitle "Community Apps Update" --title "$selected" \
    --textbox "$selected" 30 110
}

delete_logs() {
  local count=0
  count=$(find /var/log -maxdepth 1 \( -name 'update-community-apps-[0-9]*_[0-9]*.log' -o -name 'update-community-apps-cron.log*' \) -type f 2>/dev/null | wc -l)

  if [ "$count" -eq 0 ]; then
    whiptail --backtitle "Community Apps Update" --title "Delete Logs" \
      --msgbox "No update-community-apps logs were found in /var/log." 8 65
    return
  fi

  if ! whiptail --backtitle "Community Apps Update" --title "Delete Logs" \
    --yesno "Delete ${count} update-community-apps log file(s) from /var/log?\n\nThis includes timestamped worker logs and cron logs/rotations." 10 70; then
    return
  fi

  find /var/log -maxdepth 1 \( -name 'update-community-apps-[0-9]*_[0-9]*.log' -o -name 'update-community-apps-cron.log*' \) -type f -delete 2>/dev/null || true
  msg_ok "Deleted update-community-apps logs."
  echo ""
  read -rp "Press Enter to continue..."
}

logs_menu() {
  while true; do
    local current choice
    current=$(current_log_retention)
    current=${current:-not configured}

    choice=$(whiptail --backtitle "Community Apps Update" --title "Logs" \
      --menu "Log retention: ${current} day(s)\n\nSelect an option:" 16 70 6 \
      "Retention" "Change timestamped worker log retention" \
      "View"      "See all update-community-apps logs" \
      "Delete"    "Delete current update-community-apps logs" \
      "Back"      "Return to main menu" \
      3>&1 1>&2 2>&3) || return

    case "$choice" in
      "Retention") change_log_retention ;;
      "View")      view_logs ;;
      "Delete")    delete_logs ;;
      "Back")      return ;;
    esac
  done
}

# Recognize the updater command, not comments or other jobs mentioning its path.
cron_entries() {
  local action=$1
  CRON_REPLACEMENT=${2:-} awk -v worker="$LOCAL_SCRIPT" -v wrapper="$WRAPPER_SCRIPT" -v action="$action" '
    function unquote(s) {
      if (s ~ /^".*"$/ || s ~ /^\047.*\047$/) return substr(s, 2, length(s)-2)
      return s
    }
    {
      if ($1 ~ /^@/) command = 2
      else if ($1 ~ /^[0-9*]/ && NF >= 6) command = 6
      else command = 0
      if (!command) {
        if (action == "replace") print
        next
      }
      # Also accept cron entries using environment assignments or bash.
      while ($command ~ /^[a-zA-Z_][a-zA-Z_0-9]*=/) command++
      path = unquote($command)
      if (path ~ /(^|\/)bash$/) path = unquote($(command+1))
      matches = $1 !~ /^#/ && (path == worker || path == wrapper)
    }
    action == "first" && matches { print; exit }
    action == "all" && matches { print }
    action == "replace" {
      if (!matches) print
      else if (!replaced++) {
        if (ENVIRON["CRON_REPLACEMENT"] != "") print ENVIRON["CRON_REPLACEMENT"]
      }
    }
    END {
      if (action == "replace" && !replaced && ENVIRON["CRON_REPLACEMENT"] != "") print ENVIRON["CRON_REPLACEMENT"]
    }
  '
}

read_crontab() {
  local error output diagnostic code=0
  error=$(mktemp) || { msg_error "Cannot capture crontab diagnostics."; return 1; }
  output=$(LC_ALL=C crontab -l -u root 2>"$error") || code=$?
  diagnostic=$(<"$error")
  rm -f -- "$error"
  if [ "$code" -eq 0 ] && [ -z "$diagnostic" ]; then
    printf '%s' "$output"
  elif [ "$code" -eq 1 ] && [ -z "$output" ] && [ "$diagnostic" = 'no crontab for root' ]; then
    return 0
  else
    msg_error "Cannot read root crontab (exit $code): ${diagnostic:-no diagnostic}. No cron changes applied."
    return 1
  fi
}

get_cron_entry() {
  local existing
  existing=$(read_crontab) || return 1
  cron_entries first <<<"$existing"
}

replace_cron_entry() {
  local entry=$1 expected=$2 existing replacement
  existing=$(read_crontab) || return 1
  if [ "$existing" != "$expected" ]; then
    msg_error "Root crontab changed while preparing the operation. No cron changes applied; retry."
    return 1
  fi
  # Finish preparing the entire input before handing any of it to crontab.
  replacement=$(printf '%s' "$existing" | cron_entries replace "$entry") || { msg_error "Could not prepare root crontab."; return 1; }
  if [ "$existing" != "$replacement" ]; then
    if ! crontab -u root - <<<"$replacement"; then
      msg_error "Could not install root crontab. Check crontab -l before retrying."
      return 1
    fi
  fi
}

# Stage next to each destination so publishing is a rename, not a copy over
# the live file. Save old files for rollback if a later step fails.
stage_file() {
  local dest=$1 i=${#destinations[@]}
  stage=$(mktemp "${dest}.tmp.XXXXXX") || { msg_error "Cannot stage $dest."; return 1; }
  destinations+=("$dest") staged+=("$stage") backups+=("")
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    if [ ! -f "$dest" ] && [ ! -L "$dest" ]; then
      msg_error "Not a regular file: $dest"; return 1
    fi
    backups[i]=$(mktemp "${dest}.rollback.XXXXXX") || { msg_error "Cannot stage rollback for $dest."; return 1; }
    if ! cp -aT -- "$dest" "${backups[i]}"; then
      msg_error "Cannot save previous $dest."; return 1
    fi
  fi
}

stage_config() {
  local storage=$1 notify=$2 backup=$3 dry=$4
  mkdir -p -- "$(dirname -- "$CONFIG_FILE")" || { msg_error "Cannot create config directory."; return 1; }
  stage_file "$CONFIG_FILE" || return 1
  if ! cat > "$stage" <<CFGEOF
# Community Apps Update — configuration
# Generated by install.sh on $(date)
CONTAINER_MODE="${CONTAINER_MODE:-include}"
CONTAINERS="${CONTAINERS:-}"
EXCLUDE_CONTAINERS="${EXCLUDE_CONTAINERS:-}"
BACKUP_STORAGE="${storage}"
BACKUP="${backup}"
NOTIFY="${notify}"
AUTO_REBOOT="${AUTO_REBOOT:-yes}"
UPSTREAM_REFRESH="${UPSTREAM_REFRESH:-yes}"
ALLOW_CACHED_UPSTREAM="${ALLOW_CACHED_UPSTREAM:-yes}"
DRY_RUN="${dry}"
HEALTHCHECK_URL="${HEALTHCHECK_URL:-}"
CFGEOF
  then
    msg_error "Cannot write configuration: $CONFIG_FILE"; return 1
  fi
}

stage_wrapper() {
  stage_file "$WRAPPER_SCRIPT" || return 1
  if ! {
    printf '%s\n' '#!/bin/bash' '# Legacy cron wrapper (compatibility shim)' 'set -uo pipefail' &&
      printf 'exec %q "$@"\n' "$LOCAL_SCRIPT"
  } >"$stage" || ! chmod 0755 "$stage"; then
    msg_error "Cannot generate legacy wrapper: $WRAPPER_SCRIPT"; return 1
  fi
}

stage_worker() {
  local candidate=$1
  stage_file "$LOCAL_SCRIPT" || return 1
  if [ ! -s "$candidate" ] || ! bash -n "$candidate" || ! install -m 0755 -- "$candidate" "$stage"; then
    msg_error "Cannot install worker: $LOCAL_SCRIPT"; return 1
  fi
}

persist_installation() (
  local candidate=$1 config=$2 change_cron=$3 expected=$4 entry=$5
  shift 5
  local stage i committed=0 published=0
  local -a destinations=() staged=() backups=()
  # shellcheck disable=SC2317 # Called by the EXIT trap in this subshell.
  recover_installation() {
    local result=$? i dest previous
    if [ "$committed" -eq 0 ] && [ "$published" -gt 0 ]; then
      for ((i=published-1; i>=0; i--)); do
        dest=${destinations[i]} previous=${backups[i]}
        if [ -n "$previous" ]; then
          if ! mv -Tf -- "$previous" "$dest"; then
            msg_error "Rollback failed for $dest. Previous file retained at $previous."
            backups[i]=''
          fi
        elif ! rm -f -- "$dest"; then
          msg_error "Rollback could not remove new file: $dest"
        fi
      done
    fi
    for i in "${staged[@]}" "${backups[@]}"; do
      [ -z "$i" ] || rm -f -- "$i"
    done
    return "$result"
  }
  trap recover_installation EXIT
  # Finish staging everything before publishing any live files.
  if [ -n "$candidate" ]; then stage_worker "$candidate" || return 1; fi
  stage_wrapper || return 1
  if [ "$config" = yes ]; then stage_config "$@" || return 1; fi
  for i in "${!staged[@]}"; do
    if ! mv -Tf -- "${staged[i]}" "${destinations[i]}"; then
      msg_error "Cannot publish ${destinations[i]}."; return 1
    fi
    published=$((published + 1))
  done
  # crontab installs the replacement as a unit. Never blindly write an old
  # snapshot back after an error; another editor may have changed it.
  if [ "$change_cron" = yes ]; then replace_cron_entry "$entry" "$expected" || return 1; fi
  committed=1
)

read_config() {
  local file="$CONFIG_FILE"
  [ -f "$file" ] || file="$OLD_CONFIG_FILE"
  local error
  [ -f "$file" ] || return 1
  BACKUP_STORAGE='' BACKUP=yes NOTIFY=yes DRY_RUN=no AUTO_REBOOT=yes
  UPSTREAM_REFRESH=yes ALLOW_CACHED_UPSTREAM=yes HEALTHCHECK_URL=''
  if ! read_settings "$file"; then
    msg_error "$CONFIG_LOAD_ERROR"
    return 1
  fi
  if ! error=$(validate_selection "$CONTAINER_MODE" "$CONTAINERS" "$EXCLUDE_CONTAINERS" yes); then
    msg_error "$error"
    return 1
  fi
}

schedule_fields() {
  if [ -z "$1" ]; then
    echo '0 0 * * 0'
  else
    awk 'NF < 6 || $1 ~ /^@/ { exit 1 } { print $1,$2,$3,$4,$5 }' <<<"$1"
  fi
}

# ── Migration from previous installation ─────────────────────────────────────
migrate_legacy_config() {
  # A worker update can be part of this transaction so a failed migration
  # doesn't leave the new worker installed with only the old config layout.
  local candidate=${1:-}
  if [ -f "$CONFIG_FILE" ] || [ ! -f "$OLD_CONFIG_FILE" ]; then
    if [ -n "$candidate" ]; then persist_installation "$candidate" no no '' '' || return 1; fi
    return 0
  fi

  # Keep migration settings scoped to this operation, not later menu actions.
  local CONTAINER_MODE CONTAINERS EXCLUDE_CONTAINERS CONFIG_LOAD_ERROR
  local BACKUP_STORAGE BACKUP NOTIFY DRY_RUN AUTO_REBOOT UPSTREAM_REFRESH ALLOW_CACHED_UPSTREAM HEALTHCHECK_URL
  read_config || return 1
  if [ "$CONTAINER_MODE" = include ] && [ -z "$CONTAINERS" ]; then
    if [ -n "$candidate" ]; then persist_installation "$candidate" no no '' '' || return 1; fi
    return 0
  fi

  local existing entry schedule change_cron=no replacement=''
  existing=$(read_crontab) || return 1
  entry=$(cron_entries first <<<"$existing") || return 1
  if [ -n "$entry" ]; then
    schedule=$(schedule_fields "$entry") || { msg_error "Cannot migrate this cron schedule automatically."; return 1; }
    change_cron=yes
    replacement="$schedule $LOCAL_SCRIPT >>$LOG_FILE 2>&1"
  fi
  msg_info "Migrating configuration from ${OLD_CONFIG_FILE} to ${CONFIG_FILE}..."
  persist_installation "$candidate" yes "$change_cron" "$existing" "$replacement" "$BACKUP_STORAGE" "$NOTIFY" "$BACKUP" "$DRY_RUN" || return 1

  msg_ok "Migration complete. Legacy config kept at ${OLD_CONFIG_FILE}."
}


# ── Selection dialogs ───────────────────────────────────────────────────────
preview_selection() {
  local mode=$1 includes=$2 excludes=$3
  if ! discover_local_lxcs; then
    SELECTION_PREVIEW="Unavailable: $INVENTORY_ERROR"
    return 1
  fi
  select_local_lxcs "$mode" "$includes" "$excludes"
  local selected
  selected=$(join_ids "${SELECTED_IDS[@]}")
  SELECTION_PREVIEW="Selected now (${#SELECTED_IDS[@]}): ${selected:-none}"
  if [ "${#MISSING_IDS[@]}" -gt 0 ]; then
    SELECTION_PREVIEW+=$'\n'"Saved IDs not local: $(join_ids "${MISSING_IDS[@]}")"
  fi
  if [ "${#ELIGIBILITY_ERRORS[@]}" -gt 0 ]; then
    SELECTION_PREVIEW+=$'\n'"Incomplete preview, config lookup failed: $(join_ids "${ELIGIBILITY_ERRORS[@]}")"
  fi
}

select_containers() {
  local mode current choice id label state selected
  local -a menu=() saved_ids choices
  local -A offered=()
  mode=$(whiptail --backtitle "Community Apps Update" --title "Container Selection Mode" \
    --default-item "${CONTAINER_MODE:-include}" \
    --menu "Choose which local LXCs to update. Changing mode clears inactive lists." 14 72 3 \
    include "Include: Update only checked IDs" \
    exclude "Exclude: Automatically enroll tagged LXCs except checked IDs" \
    all "All: Automatically enroll all tagged LXCs" \
    3>&1 1>&2 2>&3) || return 1
  case "$mode" in
    include) current=${CONTAINERS:-} ;;
    exclude) current=${EXCLUDE_CONTAINERS:-} ;;
    all) current='' ;;
    *) return 1 ;;
  esac
  if [ "$mode" != all ]; then
    if ! discover_local_lxcs; then
      whiptail --title "Container inventory" --msgbox "$INVENTORY_ERROR" 9 65 || true
      return 1
    fi
    # Display persisted IDs first, in saved order. Missing IDs remain checked
    # unless deliberately unchecked. New choices follow in numeric order.
    IFS=, read -ra saved_ids <<<"$current"
    for id in "${saved_ids[@]}" "${LOCAL_LXC_IDS[@]}"; do
      case "$id" in ''|*[!0-9]*) continue ;; esac
      state=OFF
      [[ ! ${offered[$id]+set} ]] || continue
      if list_has_id "$current" "$id"; then state=ON; fi
      label=${LXC_LABELS[$id]:-Missing or on another node}
      menu+=("$id" "$label" "$state")
      offered[$id]=1
    done
    if [ "${#menu[@]}" -eq 0 ] && [ "$mode" = include ]; then
      whiptail --title "Container Selection" --msgbox "No local LXCs found." 8 55 || true
      return 1
    fi
    current=''
    if [ "${#menu[@]}" -gt 0 ]; then
      if [ "$mode" = include ]; then
        label="Select the LXCs to update. Include mode does not filter by tag."
      else
        label="Select the LXCs NOT to update. An empty list excludes none."
      fi
      choice=$(whiptail --title "Container Selection" --checklist "$label" 20 75 12 \
        "${menu[@]}" 3>&1 1>&2 2>&3) || return 1
      selected=$(normalize_container_list "${choice//\"/}")
      IFS=, read -ra choices <<<"$selected"
      for id in "${choices[@]}"; do
        [[ ${offered[$id]+set} ]] || return 1
      done
      current=$selected
    fi
  fi

  local includes='' excludes='' explanation
  case "$mode" in
    include) includes=$current; explanation="Only the configured IDs are considered." ;;
    exclude) excludes=$current; explanation="New or migrated-in eligible tagged LXCs will automatically be enrolled unless excluded." ;;
    all) explanation="All eligible tagged LXCs, including future containers, will automatically be enrolled." ;;
  esac
  if ! validate_selection "$mode" "$includes" "$excludes" >/dev/null; then
    whiptail --title "Container Selection" --msgbox "Include mode requires at least one ID." 8 65 || true
    return 1
  fi
  if ! preview_selection "$mode" "$includes" "$excludes"; then
    whiptail --title "Container Selection Preview" --msgbox "$SELECTION_PREVIEW" 9 70 || true
    return 1
  fi
  whiptail --title "Container Selection Preview" --defaultno --scrolltext --yesno \
    "Mode: $mode\n$explanation\n\n$SELECTION_PREVIEW\n\nUse this selection?" 18 76 || return 1
  CONTAINER_MODE=$mode CONTAINERS=$includes EXCLUDE_CONTAINERS=$excludes
}

ask_change_setting() {
  local title="$1" setting="$2" current="$3" choice
  choice=$(whiptail --backtitle "Community Apps Update" --title "$title" \
    --menu "${setting}\n\nCurrent: ${current}\n\nKeep the current value or change it?" 13 72 2 \
    "keep"   "Keep current value" \
    "change" "Change this setting" \
    3>&1 1>&2 2>&3) || return 2

  [ "$choice" = "change" ]
}

prompt_yes_no_value() {
  local title="$1" message="$2" current="${3:-yes}"

  local answer=0
  local -a opts=()
  [ "$current" = yes ] || opts+=(--defaultno)
  whiptail --backtitle "Community Apps Update" --title "$title" \
    "${opts[@]}" --yesno "$message" 10 65 || answer=$?
  case "$answer" in
    0) PROMPT_YES_NO_VALUE=yes ;;
    1) PROMPT_YES_NO_VALUE=no ;;
    *) return 1 ;;
  esac
}

configure_backup_flow() {
  local title_prefix="$1" current_backup="${2:-yes}" backup storage

  prompt_yes_no_value "${title_prefix} — Backups" \
    "Allow pre-update backups?\n\nIf enabled, the next screen will ask which storage to use for vzdump backups." \
    "$current_backup" || return 1
  backup="$PROMPT_YES_NO_VALUE"

  if [ "$backup" = "yes" ]; then
    storage=$(select_backup_storage "${title_prefix} — Backup Storage") || return 1
    if [ -z "$storage" ]; then
      msg_info "No storage selected. Aborting."
      return 1
    fi
  else
    storage=""
  fi

  BACKUP_FLOW_BACKUP="$backup"
  BACKUP_FLOW_STORAGE="$storage"
}

edit_config() {
  # Edit the installed configuration without reinstalling.
  # Each setting can be kept as-is or changed, so users only touch the pieces
  # that actually need changing.
  local legacy=no
  if [ ! -f "$CONFIG_FILE" ] && [ -f "$OLD_CONFIG_FILE" ]; then legacy=yes; fi
  if [ ! -f "$CONFIG_FILE" ] && [ "$legacy" = no ]; then
    whiptail --backtitle "Community Apps Update" --title "Edit Config" \
      --msgbox "No config file found.\n\nRun 'Install' first to create one." 8 60
    return
  fi

  local CONTAINER_MODE CONTAINERS EXCLUDE_CONTAINERS CONFIG_LOAD_ERROR
  local BACKUP_STORAGE BACKUP NOTIFY DRY_RUN AUTO_REBOOT UPSTREAM_REFRESH ALLOW_CACHED_UPSTREAM HEALTHCHECK_URL
  local SELECTION_PREVIEW
  read_config || {
    whiptail --backtitle "Community Apps Update" --title "Edit Config" \
      --msgbox "Failed to read config file: ${CONFIG_FILE}" 8 70
    return
  }

  local storage="${BACKUP_STORAGE:-}"
  local backup="${BACKUP:-yes}"
  local notify="${NOTIFY:-yes}"
  local dry="${DRY_RUN:-no}"

  # Parse current schedule
  local cur_min cur_hour cur_day cur_month cur_dow existing entry schedule
  existing=$(read_crontab) || return 0
  entry=$(cron_entries first <<<"$existing") || return 0
  schedule=$(schedule_fields "$entry") || { msg_error "Unsupported cron schedule; edit it manually first."; return 0; }
  read -r cur_min cur_hour cur_day cur_month cur_dow <<<"$schedule"

  local selection_changed=no schedule_changed=no
  # Canceling any edit prompt aborts before config/wrapper/cron changes.
  if ask_change_setting "Edit Config — Containers" "LXC selection" "$CONTAINER_MODE: ${CONTAINERS:-${EXCLUDE_CONTAINERS:-none}}"; then
    select_containers || return 0
    selection_changed=yes
  elif [ "$?" -eq 2 ]; then
    return 0
  fi

  # ── Edit: Backups + Storage ───────────────────────────────────────────────
  local storage_display="${storage:-not selected}"
  if ask_change_setting "Edit Config — Backups" "Backups and backup storage" "backups=${backup}, storage=${storage_display}"; then
    # configure_backup_flow drives whiptail dialogs. Do not capture or redirect
    # its stdout; Proxmox's shell console may send dialog paint bytes there.
    if ! configure_backup_flow "Edit Config" "$backup"; then
      return
    fi
    backup="$BACKUP_FLOW_BACKUP"
    storage="$BACKUP_FLOW_STORAGE"
  elif [ "$?" -eq 2 ]; then
    return 0
  fi

  # ── Edit: Schedule ────────────────────────────────────────────────────────
  local current_schedule_desc
  current_schedule_desc=$(cron_to_human "$cur_min" "$cur_hour" "$cur_day" "$cur_month" "$cur_dow" 2>/dev/null || echo "${cur_min} ${cur_hour} ${cur_day} ${cur_month} ${cur_dow}")

  if ask_change_setting "Edit Config — Schedule" "Cron schedule" "$current_schedule_desc"; then
    schedule_changed=yes
    local new_freq new_hour new_dow new_day
    new_freq=$(whiptail --backtitle "Community Apps Update" --title "Edit Config — Frequency" \
      --menu "Current schedule: ${current_schedule_desc}\n\nHow often should updates run?" 14 60 3 \
      "daily"   "Every day" \
      "weekly"  "Once a week" \
      "monthly" "Once a month" \
      3>&1 1>&2 2>&3) || return 0

    new_hour=""
    case "$new_freq" in
      daily)
        new_hour=$(whiptail --backtitle "Community Apps Update" --title "Edit Config — Hour" \
          --menu "Select hour for daily updates:" 15 50 8 \
          "0" "00:00" "1" "01:00" "2" "02:00" "3" "03:00" "4" "04:00" \
          "5" "05:00" "6" "06:00" "7" "07:00" "8" "08:00" "9" "09:00" \
          "10" "10:00" "11" "11:00" "12" "12:00" "13" "13:00" "14" "14:00" \
          "15" "15:00" "16" "16:00" "17" "17:00" "18" "18:00" "19" "19:00" \
          "20" "20:00" "21" "21:00" "22" "22:00" "23" "23:00" \
          3>&1 1>&2 2>&3) || return 0
        cur_min=0; cur_hour="$new_hour"; cur_day="*"; cur_month="*"; cur_dow="*"
        ;;
      weekly)
        new_dow=$(whiptail --backtitle "Community Apps Update" --title "Edit Config — Day" \
          --menu "Select day of week:" 15 50 8 \
          "0" "Sunday" "1" "Monday" "2" "Tuesday" "3" "Wednesday" \
          "4" "Thursday" "5" "Friday" "6" "Saturday" \
          3>&1 1>&2 2>&3) || return 0
        new_hour=$(whiptail --backtitle "Community Apps Update" --title "Edit Config — Hour" \
          --menu "Select hour:" 15 50 8 \
          "0" "00:00" "1" "01:00" "2" "02:00" "3" "03:00" "4" "04:00" \
          "5" "05:00" "6" "06:00" "7" "07:00" "8" "08:00" "9" "09:00" \
          "10" "10:00" "11" "11:00" "12" "12:00" "13" "13:00" "14" "14:00" \
          "15" "15:00" "16" "16:00" "17" "17:00" "18" "18:00" "19" "19:00" \
          "20" "20:00" "21" "21:00" "22" "22:00" "23" "23:00" \
          3>&1 1>&2 2>&3) || return 0
        cur_min=0; cur_hour="$new_hour"; cur_day="*"; cur_month="*"; cur_dow="$new_dow"
        ;;
      monthly)
        new_day=$(whiptail --backtitle "Community Apps Update" --title "Edit Config — Day" \
          --menu "Select day of month:" 15 50 8 \
          "1" "1st" "2" "2nd" "3" "3rd" "4" "4th" "5" "5th" \
          "6" "6th" "7" "7th" "8" "8th" "9" "9th" "10" "10th" \
          "11" "11th" "12" "12th" "13" "13th" "14" "14th" "15" "15th" \
          "16" "16th" "17" "17th" "18" "18th" "19" "19th" "20" "20th" \
          "21" "21st" "22" "22nd" "23" "23rd" "24" "24th" \
          "25" "25th" "26" "26th" "27" "27th" "28" "28th" \
          3>&1 1>&2 2>&3) || return 0
        new_hour=$(whiptail --backtitle "Community Apps Update" --title "Edit Config — Hour" \
          --menu "Select hour:" 15 50 8 \
          "0" "00:00" "1" "01:00" "2" "02:00" "3" "03:00" "4" "04:00" \
          "5" "05:00" "6" "06:00" "7" "07:00" "8" "08:00" "9" "09:00" \
          "10" "10:00" "11" "11:00" "12" "12:00" "13" "13:00" "14" "14:00" \
          "15" "15:00" "16" "16:00" "17" "17:00" "18" "18:00" "19" "19:00" \
          "20" "20:00" "21" "21:00" "22" "22:00" "23" "23:00" \
          3>&1 1>&2 2>&3) || return 0
        cur_min=0; cur_hour="$new_hour"; cur_day="$new_day"; cur_month="*"; cur_dow="*"
        ;;
    esac
  elif [ "$?" -eq 2 ]; then
    return 0
  fi

  # ── Edit: Notifications ──────────────────────────────────────────────────
  if ask_change_setting "Edit Config — Notifications" "Notifications" "$notify"; then
    prompt_yes_no_value "Edit Config — Notifications" "Enable notifications?" "$notify" || return 0
    notify="$PROMPT_YES_NO_VALUE"
  elif [ "$?" -eq 2 ]; then
    return 0
  fi

  # ── Edit: Dry-run ─────────────────────────────────────────────────────────
  if ask_change_setting "Edit Config — Mode" "Dry-run mode" "$dry"; then
    prompt_yes_no_value "Edit Config — Mode" "Enable dry-run mode?\n\nChecks for updates without applying them. Stopped containers may start." "$dry" || return 0
    dry="$PROMPT_YES_NO_VALUE"
  elif [ "$?" -eq 2 ]; then
    return 0
  fi

  # ── Review ───────────────────────────────────────────────────────────────
  local schedule_desc review_storage
  schedule_desc=$(cron_to_human "$cur_min" "$cur_hour" "$cur_day" "$cur_month" "$cur_dow" 2>/dev/null || echo "${cur_min} ${cur_hour} ${cur_day} ${cur_month} ${cur_dow}")
  review_storage="${storage:-not used}"
  preview_selection "$CONTAINER_MODE" "$CONTAINERS" "$EXCLUDE_CONTAINERS" || true
  local cron_note=""
  if [ "$selection_changed" = yes ] || [ "$legacy" = yes ]; then
    cron_note="Existing updater cron entries will be replaced by a config-driven entry."
  elif [ "$schedule_changed" = yes ]; then
    cron_note="Cron timing will change; existing worker arguments will be retained."
  else
    cron_note="Existing cron entry is unchanged, including any positional override."
  fi

  if ! whiptail --backtitle "Community Apps Update" --title "Edit Config — Review" \
    --defaultno --scrolltext --yesno "Review your changes:

  Selection mode:  ${CONTAINER_MODE}
  Included:        ${CONTAINERS:-none}
  Excluded:        ${EXCLUDE_CONTAINERS:-none}
  ${SELECTION_PREVIEW}
  ${cron_note}
  Backups:         ${backup}
  Backup Storage:  ${review_storage}
  Schedule:        ${schedule_desc}
  Notifications:   ${notify}
  Dry-run:         ${dry}

Apply changes?" 22 76; then
    msg_info "Edit cancelled."
    return
  fi

  local change_cron=no replacement='' command cron_time
  cron_time="$cur_min $cur_hour $cur_day $cur_month $cur_dow"
  if [ "$selection_changed" = yes ] || [ "$legacy" = yes ]; then
    change_cron=yes
    replacement="$cron_time $LOCAL_SCRIPT >>$LOG_FILE 2>&1"
  elif [ "$schedule_changed" = yes ]; then
    change_cron=yes
    command=$(awk '{ sub(/^[[:space:]]*([^[:space:]]+[[:space:]]+){5}/, ""); print }' <<<"$entry") || return 0
    replacement="$cron_time ${command:-$LOCAL_SCRIPT >>$LOG_FILE 2>&1}"
  fi
  persist_installation '' yes "$change_cron" "$existing" "$replacement" "$storage" "$notify" "$backup" "$dry" || return 0

  msg_ok "Configuration updated."
  msg_ok "Schedule: ${schedule_desc}"
  echo ""
  read -rp "Press Enter to continue..."
}

# ── Human-readable cron description ───────────────────────────────────────────
cron_to_human() {
  # Parse cron fields (min hour day month dow) into a human-readable description.
  # Supports daily, weekly, and monthly schedules.
  local min hour day month dow dow_label
  min="$1" hour="$2" day="$3" month="$4" dow="$5"

  if [ "$day" = "*" ] && [ "$month" = "*" ] && [ "$dow" = "*" ]; then
    # Daily
    printf 'Daily at %02d:%02d' "$hour" "$min"
  elif [ "$day" = "*" ] && [ "$month" = "*" ] && [ "$dow" != "*" ]; then
    # Weekly
    case "$dow" in
      0) dow_label="Sunday" ;; 1) dow_label="Monday" ;;   2) dow_label="Tuesday" ;;
      3) dow_label="Wednesday" ;; 4) dow_label="Thursday" ;; 5) dow_label="Friday" ;;
      6) dow_label="Saturday" ;; *) dow_label="day $dow" ;;
    esac
    printf 'Weekly: %s at %02d:%02d' "$dow_label" "$hour" "$min"
  elif [ "$day" != "*" ] && [ "$month" = "*" ] && [ "$dow" = "*" ]; then
    # Monthly
    printf 'Monthly: day %s at %02d:%02d' "$day" "$hour" "$min"
  else
    # Generic
    printf '%s %s %s %s %s' "$min" "$hour" "$day" "$month" "$dow"
  fi
}

# ── Status ───────────────────────────────────────────────────────────────────
show_status() {
  echo ""
  if [ -f "$LOCAL_SCRIPT" ]; then
    local hash installed
    hash=$(sha256sum "$LOCAL_SCRIPT" | awk '{print $1}')
    installed=$(stat -c '%y' "$LOCAL_SCRIPT" 2>/dev/null | cut -d. -f1)
    msg_ok "Script installed: ${LOCAL_SCRIPT}"
    echo -e "      SHA256:  ${hash}"
    echo -e "      Installed: ${installed}"
  else
    msg_error "Script not installed"
  fi

  local entry cron_fields schedule_desc
  local -a fields
  if ! entry=$(get_cron_entry); then
    msg_error "Cron status unavailable."
  elif [ -n "$entry" ]; then
    if cron_fields=$(schedule_fields "$entry"); then
      read -ra fields <<<"$cron_fields"
      schedule_desc=$(cron_to_human "${fields[@]}" 2>/dev/null || echo "$cron_fields")
    else
      schedule_desc=${entry%%[[:space:]]*}
      schedule_desc=${schedule_desc:-custom schedule}
    fi
    msg_ok "Cron active: ${schedule_desc}"
    echo -e "      Full entry: ${entry}"
  else
    msg_error "Cron not configured"
  fi

  if [ -f "$LOCAL_SCRIPT" ]; then
    echo ""
    bash "$LOCAL_SCRIPT" --status || msg_error "Worker status unavailable."
  fi

  if [ -f "$LOG_FILE" ]; then
    local log_size
    log_size=$(du -h "$LOG_FILE" | awk '{print $1}')
    echo -e "  ${BLUE}[Info]${NC}  Log: ${LOG_FILE} (${log_size})"
  else
    echo -e "  ${BLUE}[Info]${NC}  Log: (no runs yet)"
  fi

  echo ""
  read -rp "Press Enter to continue..."
}

# ── View script / cron ───────────────────────────────────────────────────────
view_config() {
  echo ""
  echo -e "  ${YELLOW}─── Installed Script ─────────────────────────────────────────${NC}"
  if [ -f "$LOCAL_SCRIPT" ]; then
    cat "$LOCAL_SCRIPT"
    echo ""
    echo -e "  ${BLUE}SHA256:${NC} $(sha256sum "$LOCAL_SCRIPT" | awk '{print $1}')"
  else
    msg_error "No script installed."
  fi
  echo ""
  echo -e "  ${YELLOW}─── Config File ──────────────────────────────────────────────${NC}"
  if [ -f "$CONFIG_FILE" ]; then
    cat "$CONFIG_FILE"
  else
    msg_error "No config file found."
  fi
  echo ""
  echo -e "  ${YELLOW}─── Cron Configuration ────────────────────────────────────────${NC}"
  local existing entries
  if existing=$(read_crontab) && entries=$(cron_entries all <<<"$existing"); then
    if [ -n "$entries" ]; then printf '%s\n' "$entries"; else msg_error "No cron entry configured."; fi
  fi
  echo ""
  read -rp "Press Enter to continue..."
}

# ── Refresh upstream cache ──────────────────────────────────────────────────
refresh_upstream_cache() {
  if [ ! -f "$LOCAL_SCRIPT" ]; then
    msg_error "No script installed. Use 'Install & Configure' first."
    read -rp "Press Enter to continue..."
    return
  fi
  msg_info "Refreshing cached upstream update-apps.sh..."
  if bash "$LOCAL_SCRIPT" --refresh-upstream-cache; then
    msg_ok "Upstream cache refreshed."
  else
    msg_error "Upstream cache refresh failed; existing cache (if any) left untouched."
  fi
  echo ""
  read -rp "Press Enter to continue..."
}

# ── Run now ──────────────────────────────────────────────────────────────────
run_now() {
  if [ ! -f "$LOCAL_SCRIPT" ]; then
    msg_error "No script installed. Use 'Install & Configure' first."
    read -rp "Press Enter to continue..."
    return
  fi
  migrate_legacy_config || return 0
  clear
  msg_info "Running update script now..."
  echo ""
  if bash "$LOCAL_SCRIPT" 2>&1 | tee -a "$LOG_FILE"; then
    msg_ok "Run completed. Log appended to ${LOG_FILE}"
  else
    msg_error "Run failed. See ${LOG_FILE}"
  fi
  echo ""
  read -rp "Press Enter to continue..."
}

# ── Read-only selection preview ─────────────────────────────────────────────
preview_current_selection() {
  local CONTAINER_MODE CONTAINERS EXCLUDE_CONTAINERS CONFIG_LOAD_ERROR
  local BACKUP_STORAGE BACKUP NOTIFY DRY_RUN AUTO_REBOOT UPSTREAM_REFRESH ALLOW_CACHED_UPSTREAM HEALTHCHECK_URL
  local SELECTION_PREVIEW
  if ! read_config || ! validate_selection "$CONTAINER_MODE" "$CONTAINERS" "$EXCLUDE_CONTAINERS" >/dev/null; then
    whiptail --title "Preview Selection" --msgbox "No valid saved container selection. Configure it first." 9 70 || true
    return 0
  fi
  preview_selection "$CONTAINER_MODE" "$CONTAINERS" "$EXCLUDE_CONTAINERS" || true
  whiptail --title "Preview Selection" --scrolltext --msgbox \
    "Read-only selection from saved config (no upstream execution).

Mode: $CONTAINER_MODE
Included: ${CONTAINERS:-none}
Excluded: ${EXCLUDE_CONTAINERS:-none}
$SELECTION_PREVIEW

Does not apply positional overrides from a cron entry." 18 76 || true
}

# ── Dry run ──────────────────────────────────────────────────────────────────
dry_run() {
  if [ ! -f "$LOCAL_SCRIPT" ]; then
    msg_error "No script installed. Use 'Install & Configure' first."
    read -rp "Press Enter to continue..."
    return
  fi
  migrate_legacy_config || return 0
  clear
  msg_info "Running upstream dry-run (no app update or backup; containers may start)..."
  echo ""
  if bash "$LOCAL_SCRIPT" --dry-run 2>&1 | tee -a "$LOG_FILE"; then
    msg_ok "Dry-run completed. Log appended to ${LOG_FILE}"
  else
    msg_error "Dry-run failed. See ${LOG_FILE}"
  fi
  echo ""
  read -rp "Press Enter to continue..."
}

# ── Remove ───────────────────────────────────────────────────────────────────
remove_all() {
  local keep_config=no
  if [ -f "$CONFIG_FILE" ] || [ -f "$OLD_CONFIG_FILE" ]; then
    if whiptail --backtitle "Community Apps Update" --title "Remove" \
      --yesno "Keep configuration files?\n\nSelect 'Yes' to preserve ${CONFIG_FILE}\nso a future reinstall retains your settings." 11 70; then
      keep_config=yes
    fi
  fi

  if ! whiptail --backtitle "Community Apps Update" --title "Remove" \
    --yesno "Remove the cron schedule and local script?\n\nThis will delete:\n  • Cron entry\n  • ${LOCAL_SCRIPT}\n  • Cached upstream update-apps.sh\n\nLog files will be kept." 13 65; then
    return
  fi

  local existing entry
  existing=$(read_crontab) || return 0
  entry=$(cron_entries first <<<"$existing") || return 0
  if [ -n "$entry" ]; then
    replace_cron_entry '' "$existing" || return 0
    msg_ok "Removed cron schedule"
  fi
  if [ -f "$LOCAL_SCRIPT" ]; then
    rm -f "$LOCAL_SCRIPT"
    msg_ok "Removed ${LOCAL_SCRIPT}"
  fi
  if [ -f "$WRAPPER_SCRIPT" ]; then
    rm -f "$WRAPPER_SCRIPT"
    msg_ok "Removed ${WRAPPER_SCRIPT}"
  fi
  # Cached upstream script and metadata
  rm -f /usr/local/lib/update-community-apps/update-apps.sh \
        /usr/local/lib/update-community-apps/update-apps.meta 2>/dev/null || true
  msg_ok "Removed cached upstream update-apps.sh"
  # Last-run status file
  rm -f /var/log/update-community-apps-last-status 2>/dev/null || true
  msg_ok "Removed last-run status file"

  if [ "$keep_config" = yes ]; then
    msg_info "Configuration kept."
  else
    if [ -f "$CONFIG_FILE" ]; then rm -f "$CONFIG_FILE"; msg_ok "Removed ${CONFIG_FILE}"; fi
    if [ -f "$OLD_CONFIG_FILE" ]; then rm -f "$OLD_CONFIG_FILE"; msg_ok "Removed ${OLD_CONFIG_FILE}"; fi
  fi
  msg_info "Log files kept in /var/log (remove manually if desired)."
  echo ""
  read -rp "Press Enter to continue..."
}

# ── Update ───────────────────────────────────────────────────────────────────
publish_logrotate_update() {
  local tmp
  tmp=$(mktemp "${LOGROTATE_FILE}.tmp.XXXXXX") || return 1
  if ! install -m 0644 -- "$1" "$tmp" || ! mv -Tf -- "$tmp" "$LOGROTATE_FILE"; then
    rm -f -- "$tmp"
    return 1
  fi
}

update_script() {
  if [ ! -f "$LOCAL_SCRIPT" ]; then
    msg_error "No local script found. Use 'Install & Configure' first."
    read -rp "Press Enter to continue..."
    return
  fi

  local tmp wrapper_written=no
  tmp=$(mktemp) || { msg_error "Cannot stage worker download."; return 0; }

  # ── Update: Worker script ───────────────────────────────────────────────
  msg_info "Downloading latest worker script..."
  if ! curl -fsSL -o "$tmp" "$SCRIPT_URL"; then
    msg_error "Failed to download: ${SCRIPT_URL}"
    rm -f "$tmp"
    read -rp "Press Enter to continue..."
    return
  fi

  local new_hash old_hash
  new_hash=$(sha256sum "$tmp" | awk '{print $1}')
  old_hash=$(sha256sum "$LOCAL_SCRIPT" | awk '{print $1}')

  if [ "$new_hash" = "$old_hash" ]; then
    msg_ok "Worker script already up-to-date (no changes)."
    rm -f "$tmp"
  else
    if command -v diff &>/dev/null; then
      diff --color=always "$LOCAL_SCRIPT" "$tmp" 2>/dev/null || true
    fi

    echo ""
    echo -e "  ${BLUE}Current SHA256:${NC} ${old_hash}"
    echo -e "  ${BLUE}New SHA256:${NC}     ${new_hash}"
    echo ""

    if whiptail --backtitle "Community Apps Update" --title "Update" \
      --yesno "Update worker script?\n\nCurrent: ${old_hash}\nNew:      ${new_hash}" 10 60; then
      if ! migrate_legacy_config "$tmp"; then
        rm -f -- "$tmp"
        return 0
      fi
      wrapper_written=yes
      rm -f -- "$tmp"
      msg_ok "Updated ${LOCAL_SCRIPT}"
    else
      rm -f "$tmp"
      msg_info "Worker script update skipped."
    fi
  fi

  # ── Update: Logrotate config ────────────────────────────────────────────
  local logrotate_tmp
  logrotate_tmp=$(mktemp) || { msg_error "Cannot stage logrotate download."; return 0; }
  msg_info "Checking logrotate config..."
  if curl -fsSL -o "$logrotate_tmp" "$LOGROTATE_URL"; then
    if [ -f "$LOGROTATE_FILE" ]; then
      # Carry forward the user's custom retention settings from the installed
      # logrotate config so updates don't silently reset them to defaults.
      local user_maxage user_rotate
      user_maxage=$(awk '/^[[:space:]]*maxage[[:space:]]/ { print $2; exit }' "$LOGROTATE_FILE")
      user_rotate=$(awk '/^[[:space:]]*rotate[[:space:]]/ { print $2; exit }' "$LOGROTATE_FILE")
      if [ -n "$user_maxage" ]; then
        sed -i "s/^\([[:space:]]*maxage[[:space:]]\+\).*/\1${user_maxage}/" "$logrotate_tmp"
      fi
      if [ -n "$user_rotate" ]; then
        sed -i "s/^\([[:space:]]*rotate[[:space:]]\+\).*/\1${user_rotate}/" "$logrotate_tmp"
      fi

      local logrotate_new logrotate_old
      logrotate_new=$(sha256sum "$logrotate_tmp" | awk '{print $1}')
      logrotate_old=$(sha256sum "$LOGROTATE_FILE" | awk '{print $1}')

      if [ "$logrotate_new" = "$logrotate_old" ]; then
        msg_ok "Logrotate config already up-to-date."
      else
        if command -v diff &>/dev/null; then
          diff --color=always "$LOGROTATE_FILE" "$logrotate_tmp" 2>/dev/null || true
        fi

        echo ""
        if whiptail --backtitle "Community Apps Update" --title "Update Logrotate Config" \
          --yesno "Update logrotate config?\n\nCurrent: ${logrotate_old}\nNew:      ${logrotate_new}" 10 60; then
          if ! publish_logrotate_update "$logrotate_tmp"; then
            msg_error "Could not save logrotate configuration."
            rm -f -- "$logrotate_tmp"
            return 0
          fi
          msg_ok "Updated ${LOGROTATE_FILE}"
        else
          msg_info "Logrotate config update skipped."
        fi
      fi
    else
      # No existing logrotate config; install it fresh
      if ! publish_logrotate_update "$logrotate_tmp"; then
        msg_error "Could not save logrotate configuration."
        rm -f -- "$logrotate_tmp"
        return 0
      fi
      msg_ok "Installed logrotate config to ${LOGROTATE_FILE}"
    fi
  else
    msg_info "Skipping logrotate update (could not download ${LOGROTATE_URL})"
  fi
  rm -f "$logrotate_tmp"

  # The wrapper only delegates. Do not rewrite the authoritative config on
  # self-update; this also preserves comments and fields from newer releases.
  if [ "$wrapper_written" = no ]; then
    if [ -f "$CONFIG_FILE" ]; then
      persist_installation '' no no '' '' || return 0
      msg_ok "Regenerated ${WRAPPER_SCRIPT} (configuration unchanged)"
    else
      migrate_legacy_config || return 0
    fi
  fi

  echo ""
  read -rp "Press Enter to continue..."
}

# ── Install & Configure ──────────────────────────────────────────────────────
install_and_configure() {
  local CONTAINER_MODE=include CONTAINERS='' EXCLUDE_CONTAINERS='' CONFIG_LOAD_ERROR
  local BACKUP_STORAGE='' BACKUP=yes NOTIFY=yes DRY_RUN=no AUTO_REBOOT=yes
  local UPSTREAM_REFRESH=yes ALLOW_CACHED_UPSTREAM=yes HEALTHCHECK_URL=''
  local SELECTION_PREVIEW
  # Reinstalling over retained settings must not silently reset them.
  local retained=no
  if [ -f "$CONFIG_FILE" ] || [ -f "$OLD_CONFIG_FILE" ]; then
    read_config || return 0
    if [ -f "$LOCAL_SCRIPT" ]; then edit_config; return; fi
    retained=yes
  fi
  select_containers || return 0

  # ── Step 2: Schedule — Frequency ─────────────────────────────────────────
  FREQ=$(whiptail --backtitle "Community Apps Update" --title "Schedule — Frequency" \
    --menu "How often should updates run?" 14 50 3 \
    "daily"   "Every day" \
    "weekly"  "Once a week" \
    "monthly" "Once a month" \
    3>&1 1>&2 2>&3) || return 0

  [ -z "$FREQ" ] && { msg_info "Aborted."; return; }

  HOUR=""
  DOW=""
  DAY=""

  case "$FREQ" in
    daily)
      HOUR=$(whiptail --backtitle "Community Apps Update" --title "Schedule — Daily Hour" \
        --menu "Select hour for daily updates (24h format):" 15 50 8 \
        "0"  "00:00 (midnight)" \
        "1"  "01:00" \
        "2"  "02:00" \
        "3"  "03:00" \
        "4"  "04:00" \
        "5"  "05:00" \
        "6"  "06:00" \
        "7"  "07:00" \
        "8"  "08:00" \
        "9"  "09:00" \
        "10" "10:00" \
        "11" "11:00" \
        "12" "12:00 (noon)" \
        "13" "13:00" \
        "14" "14:00" \
        "15" "15:00" \
        "16" "16:00" \
        "17" "17:00" \
        "18" "18:00" \
        "19" "19:00" \
        "20" "20:00" \
        "21" "21:00" \
        "22" "22:00" \
        "23" "23:00" \
        3>&1 1>&2 2>&3) || return 0
      [ -z "$HOUR" ] && { msg_info "Aborted."; return; }
      ;;

    weekly)
      DOW=$(whiptail --backtitle "Community Apps Update" --title "Schedule — Day of Week" \
        --menu "Select day of week:" 15 50 8 \
        "0" "Sunday" \
        "1" "Monday" \
        "2" "Tuesday" \
        "3" "Wednesday" \
        "4" "Thursday" \
        "5" "Friday" \
        "6" "Saturday" \
        3>&1 1>&2 2>&3) || return 0
      [ -z "$DOW" ] && { msg_info "Aborted."; return; }

      HOUR=$(whiptail --backtitle "Community Apps Update" --title "Schedule — Hour" \
        --menu "Select hour for weekly updates (24h format):" 15 50 8 \
        "0"  "00:00 (midnight)" \
        "1"  "01:00" \
        "2"  "02:00" \
        "3"  "03:00" \
        "4"  "04:00" \
        "5"  "05:00" \
        "6"  "06:00" \
        "7"  "07:00" \
        "8"  "08:00" \
        "9"  "09:00" \
        "10" "10:00" \
        "11" "11:00" \
        "12" "12:00 (noon)" \
        "13" "13:00" \
        "14" "14:00" \
        "15" "15:00" \
        "16" "16:00" \
        "17" "17:00" \
        "18" "18:00" \
        "19" "19:00" \
        "20" "20:00" \
        "21" "21:00" \
        "22" "22:00" \
        "23" "23:00" \
        3>&1 1>&2 2>&3) || return 0
      [ -z "$HOUR" ] && { msg_info "Aborted."; return; }
      ;;

    monthly)
      DAY=$(whiptail --backtitle "Community Apps Update" --title "Schedule — Day of Month" \
        --menu "Select day of month:" 15 50 8 \
        "1"  "1st" \
        "2"  "2nd" \
        "3"  "3rd" \
        "4"  "4th" \
        "5"  "5th" \
        "6"  "6th" \
        "7"  "7th" \
        "8"  "8th" \
        "9"  "9th" \
        "10" "10th" \
        "11" "11th" \
        "12" "12th" \
        "13" "13th" \
        "14" "14th" \
        "15" "15th" \
        "16" "16th" \
        "17" "17th" \
        "18" "18th" \
        "19" "19th" \
        "20" "20th" \
        "21" "21st" \
        "22" "22nd" \
        "23" "23rd" \
        "24" "24th" \
        "25" "25th" \
        "26" "26th" \
        "27" "27th" \
        "28" "28th" \
        3>&1 1>&2 2>&3) || return 0
      [ -z "$DAY" ] && { msg_info "Aborted."; return; }

      HOUR=$(whiptail --backtitle "Community Apps Update" --title "Schedule — Hour" \
        --menu "Select hour for monthly updates (24h format):" 15 50 8 \
        "0"  "00:00 (midnight)" \
        "1"  "01:00" \
        "2"  "02:00" \
        "3"  "03:00" \
        "4"  "04:00" \
        "5"  "05:00" \
        "6"  "06:00" \
        "7"  "07:00" \
        "8"  "08:00" \
        "9"  "09:00" \
        "10" "10:00" \
        "11" "11:00" \
        "12" "12:00 (noon)" \
        "13" "13:00" \
        "14" "14:00" \
        "15" "15:00" \
        "16" "16:00" \
        "17" "17:00" \
        "18" "18:00" \
        "19" "19:00" \
        "20" "20:00" \
        "21" "21:00" \
        "22" "22:00" \
        "23" "23:00" \
        3>&1 1>&2 2>&3) || return 0
      [ -z "$HOUR" ] && { msg_info "Aborted."; return; }
      ;;
  esac

# ── Step 5: Notifications ────────────────────────────────────────────────
  if [ "$retained" = no ]; then
    prompt_yes_no_value "Notifications" "Enable update notifications?" yes || return 0
    NOTIFY=$PROMPT_YES_NO_VALUE
    configure_backup_flow "Install" yes || return 0
    BACKUP=$BACKUP_FLOW_BACKUP BACKUP_STORAGE=$BACKUP_FLOW_STORAGE
    prompt_yes_no_value "Dry-run" "Check for updates instead of applying them? Stopped containers may start." no || return 0
    DRY_RUN=$PROMPT_YES_NO_VALUE
  fi

  # ── Step 7: Review & Confirm ─────────────────────────────────────────────
  local schedule_desc
  case "$FREQ" in
    daily)
      schedule_desc="Daily at $(printf '%02d' "$HOUR"):00"
      ;;
    weekly)
      local dow_label
      case "$DOW" in
        0) dow_label="Sunday" ;; 1) dow_label="Monday" ;;   2) dow_label="Tuesday" ;;
        3) dow_label="Wednesday" ;; 4) dow_label="Thursday" ;; 5) dow_label="Friday" ;;
        6) dow_label="Saturday" ;;
      esac
      schedule_desc="Weekly: ${dow_label} at $(printf '%02d' "$HOUR"):00"
      ;;
    monthly)
      schedule_desc="Monthly: day ${DAY} at $(printf '%02d' "$HOUR"):00"
      ;;
  esac

  preview_selection "$CONTAINER_MODE" "$CONTAINERS" "$EXCLUDE_CONTAINERS" || true
  whiptail --backtitle "Community Apps Update" --title "Review Configuration" \
    --defaultno --scrolltext --yesno "Please review your configuration:\n\n\
  Mode:            ${CONTAINER_MODE}\n\
  Included:        ${CONTAINERS:-none}\n\
  Excluded:        ${EXCLUDE_CONTAINERS:-none}\n\
  ${SELECTION_PREVIEW}\n\
  Backups:         ${BACKUP}\n\
  Backup Storage:  ${BACKUP_STORAGE:-not used}\n\
  Schedule:        ${schedule_desc}\n\
  Notifications:   ${NOTIFY}\n\
  Dry-run:         ${DRY_RUN}\n\
\n\
  Install to:      ${LOCAL_SCRIPT}\n\
  Log file:        ${LOG_FILE}\n\
\nProceed with installation?" 23 76 || {
    msg_info "Installation cancelled."
    return
  }

  local tmp existing
  existing=$(read_crontab) || return 0
  msg_info "Downloading update-community-apps.sh..."
  tmp=$(mktemp) || { msg_error "Cannot stage worker download."; return 0; }
  if ! curl -fsSL -o "$tmp" "$SCRIPT_URL"; then
    msg_error "Failed to download: ${SCRIPT_URL}"
    rm -f -- "$tmp"
    return 0
  fi

  # Write config file and wrapper script for Edit Config support
  local cron_min cron_hour cron_day cron_month cron_dow
  cron_min="0"
  cron_hour="$HOUR"
  case "$FREQ" in
    daily)   cron_day="*";   cron_month="*"; cron_dow="*" ;;
    weekly)  cron_day="*";   cron_month="*"; cron_dow="$DOW" ;;
    monthly) cron_day="$DAY"; cron_month="*"; cron_dow="*" ;;
  esac
  local replacement="$cron_min $cron_hour $cron_day $cron_month $cron_dow $LOCAL_SCRIPT >>$LOG_FILE 2>&1"
  if ! persist_installation "$tmp" yes yes "$existing" "$replacement" "$BACKUP_STORAGE" "$NOTIFY" "$BACKUP" "$DRY_RUN"; then
    rm -f -- "$tmp"
    return 0
  fi
  rm -f -- "$tmp"
  msg_ok "Installed to ${LOCAL_SCRIPT} and wrote ${CONFIG_FILE}"

  if [ "$retained" = no ] || [ ! -f "$LOGROTATE_FILE" ]; then
    if write_logrotate_config 28 4; then
      msg_ok "Installed logrotate config to ${LOGROTATE_FILE}"
    else
      msg_error "Worker and cron installed, but logrotate configuration could not be saved."
      return 0
    fi
  fi
  msg_ok "Cron schedule added: ${schedule_desc}"

  echo ""
  echo -e "  ${GREEN}╔══════════════════════════════════════════════════════════════╗${NC}"
  echo -e "  ${GREEN}║               Installation Complete!                         ║${NC}"
  echo -e "  ${GREEN}╚══════════════════════════════════════════════════════════════╝${NC}"
  echo ""
  echo -e "  ${BLUE}Script:${NC}  ${LOCAL_SCRIPT}"
  echo -e "  ${BLUE}Log:${NC}     ${LOG_FILE}"
  echo -e "  ${BLUE}Cron:${NC}    ${schedule_desc}"
  echo -e "  ${BLUE}Notify:${NC}  ${NOTIFY}"
  echo -e "  ${BLUE}Backups:${NC} ${BACKUP}"
  [ "$DRY_RUN" = "yes" ] && echo -e "  ${YELLOW}Mode:    DRY-RUN (no updates applied)${NC}"
  echo ""
  echo "  Run manually: ${LOCAL_SCRIPT}"
  echo ""
  read -rp "Press Enter to continue..."
}

# ─────────────────────────────────────────────────────────────────────────────
# Main Menu
# ─────────────────────────────────────────────────────────────────────────────
main_menu() {
  while true; do
    banner

    # Show quick status line without treating an unreadable crontab as absent.
    local entry active_schedule
    if ! entry=$(get_cron_entry); then
      echo -e "  ${YELLOW}Status: Cron unavailable${NC}"
    elif [ -n "$entry" ]; then
      active_schedule=$(schedule_fields "$entry" || printf '%s' 'custom schedule')
      echo -e "  ${GREEN}Status: Active — ${active_schedule}${NC}"
    else
      echo -e "  ${YELLOW}Status: Not configured${NC}"
    fi
    echo ""

    local choice
    choice=$(whiptail --backtitle "Community Apps Update" --title "Main Menu" \
      --menu "Select an option:" 22 76 12 \
      "Install"    "Install script & configure cron schedule" \
      "Update"     "Update local script from GitHub" \
      "Status"     "Show installation status & last run" \
      "Edit"       "Edit containers, schedule & settings" \
      "Remove"     "Remove cron schedule & local script" \
      "Preview"    "Show saved container selection without running upstream" \
      "Dry Run"    "Check app versions via upstream; may start LXCs" \
      "Run Now"    "Run update script now (manual trigger)" \
      "Refresh Cache" "Refresh cached upstream update-apps.sh" \
      "Logs"       "Manage retention, view logs, delete logs" \
      "View"       "View installed script & cron config" \
      "Exit"       "Exit" \
      3>&1 1>&2 2>&3) || exit 0

    case "$choice" in
      "Install")     install_and_configure ;;
      "Update")  update_script ;;
      "Status")  show_status ;;
      "Edit") edit_config ;;
      "Remove")  remove_all ;;
      "Preview") preview_current_selection ;;
      "Dry Run") dry_run ;;
      "Run Now") run_now ;;
      "Refresh Cache") refresh_upstream_cache ;;
      "Logs")    logs_menu ;;
      "View")    view_config ;;
      "Exit")    clear; exit 0 ;;
    esac
  done
}

# ── Entry point ──────────────────────────────────────────────────────────────
if [ "${1:-}" = "--migrate-only" ]; then
  migrate_legacy_config || exit 1
  exit 0
fi

check_root
check_whiptail
check_deps
main_menu
