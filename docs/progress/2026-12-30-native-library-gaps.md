# Native gaps that stopped released libraries building natively

- A `@CONST` match pattern lowers on `--target native` (`lyric-proto`, `lyric-otel`).
- `Std.Format` has a native kernel, so hex and fixed-point formatting work there (`lyric-docker`). Its tests run on
  native.
- A project's own packages named under `Std.` (`Std.Logging` in `lyric-logging`) are no longer looked up in the
  standard library by a native project build (`native-std-head-package-e2e.sh`).
