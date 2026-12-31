# `assertPanics` works on Windows native (#9157, D1693)

`Std.Testing.assertPanics` and `assertPanicsWith` run the body under `lyric_guarded_call` on
Windows. `assert_panics_native_tests.l` is now part of `scripts/ci/windows-native-tests.sh`.
wasm32-wasi still fails the assertion with a message.
