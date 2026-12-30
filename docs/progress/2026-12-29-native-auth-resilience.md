# `lyric-auth` and `lyric-resilience` build on `--target native` (#10467)

Both libraries now have one implementation for every target (D1646): `Auth.Jwt` replaces the two auth kernels, and the
circuit breaker runs on `CircuitBreakerState` instead of two kernel copies. Their suites and lyric-web's
`Web.SecurityAspectWeavingTests` (circuit-breaker case now on every target) run on native in CI.
