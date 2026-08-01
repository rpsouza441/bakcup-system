# Plan 06-02 Summary: Guarded power cycle and host validation

Implemented `bin/power-cycle` with `check`, `show`, alarm-only `test`, explicit
`run`, bounded intervals, the backup runner's shared `flock`, pending Docker
recovery refusal, sync-before-off ordering, and disabled-by-default systemd
service/timer units. Added deployment/recovery runbooks and a seven-cycle
production evidence table.

On a disposable Ubuntu 24.04 host, Bash syntax, ShellCheck and all 310 Bats tests
passed. Real RTC capability/show and a five-minute `rtcwake -m no` alarm passed
without shutdown. The destructive S5 test, production installation, V2 retirement,
timer activation and seven real production cycles remain explicit operator
checkpoints and were not performed.

During validation, a Windows archive lost the Docker stub's executable bit and an
early run reached the disposable host's real Docker. Previously active containers
were recovered and the pre-existing exited migration remained stopped. The test
helper now creates a per-test regular stub with mode `0755`, preventing recurrence.
