# lyric-web: the native suites that can run are in CI (#9361)

`Web.WebTlsConfigTests` test 2 failed on native because a native `config { }`
block reads its environment once, at program start (`lyric_config.c`, D-N-003's
sibling: module-level globals), while the test sets the variable with `Env.setVar`
in an earlier test, which is observed on dotnet and the JVM (first touch). This is
the designed native behaviour, not a defect, so the variable is exported by the CI
script instead; the test header says so.

`scripts/ci/native-backend-self-tests.sh` now runs the seven lyric-web suites that
build and pass on native (cors guard, rate limit, dispatch, serve TLS, WebTls
config, WebSocket, concurrent dispatch; 82 tests). `SecurityAspectWeavingTests`
needs a cross-package aspect template (#3498) and the crash-isolation and
panicking-tick suites need a catchable panic (D-N-003), so they stay off native.
