# Plan 06-01 Summary: Versioned deployment and rollback

Implemented a conservative V3 deployment layout with immutable releases under
`/opt/backup-system/releases`, an atomic `current` symlink, external preserved
configuration, recorded release/commit metadata, dry-run, explicit V2 retirement
gate, validated rollback, and allowlisted non-destructive uninstall.

Validation covers traversal rejection, byte-for-byte configuration preservation,
executable modes, no implicit timer activation, incomplete rollback refusal, and
preservation of configuration, state, logs, releases, credentials and backup data.
Real `systemd-analyze verify`, isolated install of two releases, rollback and
uninstall passed on a disposable Ubuntu host.
