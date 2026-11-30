# Testing

From a Git checkout with Bash, system Perl, `flock`, and ShellCheck:

```bash
bash tests/validate.sh
```

This runs `bash -n` separately for each tracked Bash script (including shell files without a `.sh` suffix), runs ShellCheck on the same files without exclusions, checks the installer/worker shared section for drift, and runs these offline suites:

```bash
bash tests/run.sh
bash tests/cache-config-lock.sh
bash tests/cron-path.sh
bash tests/migration.sh
bash tests/notification-noise.sh
bash tests/selection.sh
bash tests/upstream-contract.sh
bash tests/installer-selection.sh
```

The tests mock Proxmox commands, upstream downloads, notifications, Healthchecks, and installer dialogs with isolated temporary files. They do not require root, a live node, or network access.

## Required check

The **Script validation** workflow reports one aggregate check named **`script-validation`** on every pull request targeting `main`, including docs-only changes, on pushes to `main`, and for merge-queue check requests. Docs build and deployment are separate workflows.

To configure the check if it is not already required: once a PR to `main` shows a successful `script-validation` job, open **Settings → Rules → Rulesets → main**. Enable **Require status checks to pass**, add `script-validation` from **GitHub Actions**, and save. Do not change the existing deletion, non-fast-forward or pull-request rules, bypass list, or review requirements. Reopen the ruleset to verify the exact check, and confirm a PR targeting `main` lists it as required. A successful run alone does not set the requirement.

## Documentation build

```bash
npm ci
npm run docs:build
```
