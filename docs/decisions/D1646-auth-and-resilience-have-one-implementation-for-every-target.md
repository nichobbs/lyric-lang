# D1646 — lyric-auth and lyric-resilience have one implementation for every target (#10467)

**Status:** shipped

`Lyric.Auth` and `Lyric.Resilience` had a `dotnet` and a `jvm` kernel each and nothing for native, so a native build
erased their gated functions and failed with T0020. #10467 proposed a native kernel for each. Instead the kernels are
gone:

- The JWT and API-key code was plain Lyric in both auth kernels except HMAC-SHA256. It is now one package,
  `Auth.Jwt`, over `Std.Hash.hmacSha256` and `Std.Hash.constantTimeEquals`. `Std.Hash` takes SHA-256 from the BCL,
  the JDK or its own native code, so only the HMAC construction (RFC 2104) is in Lyric.
- The circuit breaker's runtime path now uses `CircuitBreakerState`, the protected type that already modelled the
  state machine, one instance per circuit name in a protected registry. The three per-target copies of the
  state machine become one.

A third copy of about a thousand lines of authentication code would have had to be kept in step by hand, and only the
HMAC call differed. Both manifests declare a `native` feature so dependents can build with
`--no-default-features --features native`. Public APIs are unchanged; `Auth.Kernel.*` and `Resilience.Kernel.*` were
internal and are removed. HS256 is still the only supported algorithm (`ALG_UNSUPPORTED` otherwise, #443), on native
as elsewhere.
