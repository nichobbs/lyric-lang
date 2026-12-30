# lyric-web static files are tested on Windows (#8584)

The portable static-file cases moved from `dispatch_tests.l` to `lyric-web/tests/static_files_tests.l`, which makes
directory links with `mklink /J` on Windows and `ln -s` elsewhere, and `scripts/ci/windows-native-tests.sh` runs it with
`--target native`. This was the last open item of #8584. File symlinks and link chains stay in the POSIX-only tests.
