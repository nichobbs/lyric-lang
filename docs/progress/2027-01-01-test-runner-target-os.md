# `lyric test` honours `@cfg(target_os = ...)` (#10596)

The test runner decides which files and `test` blocks exist before the build,
and it left `target_os.<os>` out of that feature set. On a native build a
`test` gated `not(target_os = "linux")` was still called by the synthesised
`main` on Linux (T0020), and one gated `target_os = "linux"` was silently not
run. `Cli.testCfgFeatures` now adds the host's `target_os` for native tests, as
the backend does. `lyric-stdlib/tests/cfg_target_os_native_tests.l` covers it
on the Linux, macOS and Windows native jobs.
