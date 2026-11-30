# Status

```bash
/usr/local/bin/update-community-apps.sh --status
```

The worker and installer Status menu show current configuration, configured mode and IDs, configuration warnings, upstream cache information, the last invocation, and the last completed run. Status does not query live inventory. It shows saved settings and results of prior invocations, not a prediction for the next run.

Raw status file:

```bash
cat /var/log/update-community-apps-last-status
```

| Fields | Meaning |
| --- | --- |
| `last_invocation_result`, `last_invocation_reason`, `last_invocation_timestamp` | Latest recorded invocation outcome. `skipped/already_running` means lock contention; `skipped/no_local_selection` means no-op. Inventory and preflight eligibility failures have separate reasons. `completed` means run processing finished, not necessarily success. |
| `last_invocation_configured_mode`, `last_invocation_effective_mode` | Saved mode and mode used after positional overrides. |
| `last_invocation_include_ids`, `last_invocation_excluded_ids` | Normalized saved lists. They are never changed by discovery. |
| `last_invocation_selected_ids`, `last_invocation_selected_count` | Effective selection. A zero count is recorded as `0`, not `1`. Selection is not proof that every LXC was updated. |
| `last_invocation_missing_ids`, `last_invocation_skipped_ids` | IDs absent from the local inventory and comma-separated `id:reason` pairs. Missing exclusions remain saved. |
| `last_invocation_eligibility_errors`, `last_invocation_inventory_error` | Failed LXC config lookups and local inventory errors, respectively. |
| `last_invocation_exit_code`, `last_invocation_log_file` | Outcome and log for this invocation. Selection and log fields are not recorded for lock contention. |
| `timestamp`, `exit_code`, `containers`, `container_count`, `errors_count`, `log_file`, backup and cache fields | Existing last-completed-run values. `containers` and `container_count` describe the selected IDs submitted for that run, not a count of successful updates. `errors_count` remains a log-derived heuristic. Skipped invocations and preflight failures do not replace completed-run evidence. |
| `upstream_partial_failure_ids` | IDs reported as `ERROR`, `FAILED`, or `RESTORED` in the recognized upstream summary for that run. Nonzero upstream exits are preserved; detected partial failures with exit zero become worker exit `1`. |

`upstream_used=fresh` means the worker used a validated download. `upstream_used=cached` means it used the last-known-good cache. See [Healthchecks](healthchecks.md) for ping outcomes.
