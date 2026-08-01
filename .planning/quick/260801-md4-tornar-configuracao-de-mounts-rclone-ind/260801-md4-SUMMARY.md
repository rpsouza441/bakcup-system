---
quick_id: 260801-md4
status: complete
commit: a0326c7
---

# Quick Task 260801-md4 Summary

Implemented provider-neutral optional rclone mounts.

- Replaced the provider-bound example with `RCLONE_MOUNTS`, using
  `NAME|REMOTE_PATH|LOCAL_PATH|MODE`.
- Added `bin/rclone-mount` with strict validation, named lookup and
  `writes`/`readonly`/`full` modes.
- Added the inactive-by-default `rclone-mount@.service` template.
- Kept `backup.service` independent from every rclone mount.
- Updated install/release validation and safe instance shutdown on uninstall.
- Added Bats coverage for parsing, multiple providers, invalid configuration,
  duplicate names, installation and uninstall.

Validation performed locally: Bash syntax, `git diff --check`, provider-neutral
list/check/run smoke checks with both `gdrive:` and `s3:`. Full Bats and
ShellCheck require the Linux validation host before production update.
