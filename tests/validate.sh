#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Include tracked shell entry points without a .sh suffix as well.
scripts=()
tracked=$(mktemp)
trap 'rm -f "$tracked"' EXIT
git ls-files -z >"$tracked"
while IFS= read -rd '' file; do
  if [[ "$file" == *.sh ]] || head -n 1 "$file" | grep -Eq '^#!.*\b(bash|sh)([[:space:]]|$)'; then
    scripts+=("$file")
    bash -n "$file"
  fi
done <"$tracked"
shellcheck --norc -- "${scripts[@]}"

# Keep the published scripts standalone. A build/install step is not needed
# for either, and CI rejects changes that make the shared logic diverge.
shared_section() { sed -n '/^# BEGIN SHARED SELECTION /,/^# END SHARED SELECTION$/p' "$1"; }
worker_selection=$(shared_section update-community-apps.sh)
[[ -n "$worker_selection" && "$worker_selection" == "$(shared_section install.sh)" ]]

for suite in run cache-config-lock cron-path migration notification-noise selection upstream-contract installer-selection; do
  bash "tests/$suite.sh"
done
