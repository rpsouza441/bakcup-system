# Recovery and rollback

These procedures preserve configuration, credentials, state, logs, releases,
local archives and remote objects. Production changes require a separately
approved maintenance window.

## Inspect the installed release

Resolve `/opt/backup-system/current` and read its `VERSION` file. Record the
`release_id`, `git_commit` and `installed_at` values before changing anything.
List the target release under `/opt/backup-system/releases` and verify that it
contains `VERSION`, executable `bin/backup-run`, `bin/docker-recover`, `lib/`
and `systemd/`.

## Stop scheduling and recover Docker first

Stop the V3 timers before rollback. If
`/run/backup-system/docker-running.list` is non-empty, run the currently
installed `bin/docker-recover` and confirm every recorded container is running.
Do not switch releases while Docker recovery remains pending.

## Select a prior V3 release

Preview the operation first:

```bash
sudo /path/to/source/install.sh --dry-run --rollback RELEASE_ID
sudo /path/to/source/install.sh --rollback RELEASE_ID
```

The installer rejects an incomplete release and changes only the `current`
symlink after validation. It reloads systemd but does not enable or start a
timer.

## V2 boundary

Restoring V2 is not part of automatic rollback. It is a separate production
cutover requiring explicit approval, confirmation that V3 timers are disabled,
and review of the old service paths and schedule. Never run V2 and V3 schedules
at the same time.

## Verify after rollback

Confirm Docker container state, run `systemd-analyze verify` on installed units,
inspect `backupctl status`, and check that all V3 timers remain in the intended
disabled/stopped state. Only then apply the desired schedule and enable the
single approved timer.

## Non-destructive uninstall

Preview with `sudo ./uninstall.sh --dry-run`. A normal uninstall disables and
removes only the allowlisted V3 units and `/opt/backup-system/current` symlink.
It intentionally preserves releases, `/etc/backup-system`, runtime history,
logs, credentials, local backup data and remote objects.
