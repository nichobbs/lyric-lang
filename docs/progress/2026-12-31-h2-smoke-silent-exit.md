# h2 scheduler smoke: no silent exit (#9009)

`scripts/ci/h2-scheduler-smoke.sh` reports the line, status and command when a probe fails
outside its four checks (a `curl` timeout under `set -e` ended it with no message).

The intermittent failure itself has not been reproduced: no h2 curl smoke step appears among
the last 400 failed `ci.yml` runs after 2026-11-05, and 60 local iterations on two cores with
six busy loops passed.
