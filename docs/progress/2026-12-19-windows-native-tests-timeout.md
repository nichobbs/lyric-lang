# Windows native-tests job timeout raised from 60 to 90 minutes

The `native-tests` job of `windows-build.yml` takes 47 to 58 minutes when it succeeds, and it timed out five or more times on 2026-12-18 at its 60-minute limit. Its `timeout-minutes` is 90 now; the `graphics` job keeps 60.
