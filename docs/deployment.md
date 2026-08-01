# Deployment and seven-cycle validation

Phase 6 being code-complete does **not** mean V3 has been installed in
production. Production cutover, timer activation and seven successful real
cycles are three separate approvals. Discuss the production server before
executing any command there.

## Prerequisites and backup

Install Bash, Bats, ShellCheck, jq, rsync, rclone, msmtp, util-linux (`flock`
and `rtcwake`) and systemd tooling. Record the current V2 units and timer state,
copy `/etc/backup-system` and email/rclone credentials to protected storage,
and record the current Docker container list. Never add credentials to Git.

Configure the desired provider separately with `sudo rclone config`. V3 does
not create credentials or mounts. Set `RCLONE_REMOTE` (for example `gdrive:`),
`RCLONE_PATH` and `RCLONE_CONFIG_FILE` in `backup.conf`, then confirm the remote
with `sudo rclone lsd REMOTE: --max-depth 1 --config CONFIG_FILE`.
Provider-specific mount units used by other applications are outside V3
installer ownership and are neither replaced nor removed during cutover.

Optional application mounts can be declared provider-neutrally in
`RCLONE_MOUNTS` as `NAME|REMOTE_PATH|LOCAL_PATH|MODE`. `REMOTE_PATH` includes
the configured rclone remote, for example:

```bash
RCLONE_MOUNTS=(
    "backup|gdrive:SERVER-BACKUP|/SERVER-BACKUP|writes"
    "fotos|gdrive:Pictures/Fotos|/FOTOS|readonly"
)
```

After installation, validate and explicitly enable only approved instances:

```bash
sudo /opt/backup-system/current/bin/rclone-mount check backup
sudo systemctl enable --now rclone-mount@backup.service
```

The installer never enables a mount instance, and `backup.service` never
depends on one. Existing provider-specific units remain untouched until their
operator deliberately retires them.

On a disposable Linux host, run the safe verification first:

```bash
sudo tests/real-phase6-check.sh
```

The default command cannot call `rtcwake -m off`. A real five-minute S5 test
requires both `--rtcwake-off-test` and the exact confirmation environment value
printed by the script. Obtain explicit approval immediately before that test.

## Production cutover checklist (deferred)

1. Confirm a maintenance window and that rollback to the server's V2 copy is
   available.
2. Back up configuration and capture `systemctl is-enabled`/`is-active` for all
   V2 units.
3. Run `sudo ./install.sh --dry-run --release-id RELEASE_ID` and review every
   reported mutation.
4. Resolve any enabled `backup.service` conflict. `--retire-v2` is permitted
   only at the approved cutover; it does not enable V3.
5. Run the installer, inspect `/opt/backup-system/current/VERSION`, and verify
   all installed units with `systemd-analyze verify`.
6. Run one manual `backup.service` and confirm Docker recovery, the local
   snapshot/archive, configured rclone remote size/checksum result and delivered
   email.
7. Apply the intended backup calendar with `backupctl apply-config`.
8. Enable the backup timer as a distinct, reviewed action. Do not enable the
   power-cycle timer yet.

## Progressive RTC test

Run `power-cycle check`, then `power-cycle show`, then
`power-cycle test --seconds 300`. Confirm the alarm without a shutdown. Only in
an approved window run `power-cycle run --seconds 300`, observe shutdown and
wake, and verify Docker and backup state afterward. Firmware support for S5
wake varies; keep the existing BIOS/cron startup fallback until seven real
cycles pass. The installer never enables `power-cycle.timer`.

## Seven-cycle evidence

Do not call the V3 rollout finished until seven consecutive real cycles have
evidence in every column.

| Cycle | Wake/time | Backup result | Docker recovered | Local archive verified | Rclone remote verified | Email received | Operator/sign-off |
|------:|-----------|---------------|------------------|------------------------|-------------------|----------------|-------------------|
| 1 | | | | | | | |
| 2 | | | | | | | |
| 3 | | | | | | | |
| 4 | | | | | | | |
| 5 | | | | | | | |
| 6 | | | | | | | |
| 7 | | | | | | | |

Rollback triggers include failed Docker recovery, missing/invalid artifacts,
unverified remote uploads, missing reports, unexpected timer activation or a
failed RTC wake. Stop timers and follow [recovery.md](recovery.md).
