//! tests/rate_limit_tests.l — `Grpc.checkRateLimit`, the `Lyric.Resilience`
//! token bucket (#5409, #6557, docs/72 slice 10). The `requires:` clauses are in
//! `rate_limit_contract_tests.l`.
//!
//! Target neutral: one implementation on dotnet and the JVM. A bucket holds
//! `requestsPerMinute + burstSize` permits, starts full and refills at
//! `requestsPerMinute` a minute, so the tests use `requestsPerMinute = 1` (a
//! permit comes back only every 60 s). Each test uses its own method name: the
//! bucket registry is process-wide.
@test_module
package Grpc.RateLimitTests

import Std.Core
import Std.Testing
import Grpc

test "checkRateLimit: rpm + burst permits are allowed at once, the next call is denied" {
  val method = "svc/Burst"
  assertTrue(Grpc.checkRateLimit(method, 1, 2), "1st of 3 permits")
  assertTrue(Grpc.checkRateLimit(method, 1, 2), "2nd of 3 permits")
  assertTrue(Grpc.checkRateLimit(method, 1, 2), "3rd of 3 permits")
  assertFalse(Grpc.checkRateLimit(method, 1, 2), "4th call exceeds rpm + burst and nothing has refilled")
}

test "checkRateLimit: a denied call stays denied until a permit refills" {
  val method = "svc/DeniedStaysDenied"
  assertTrue(Grpc.checkRateLimit(method, 1, 1), "1st of 2 permits")
  assertTrue(Grpc.checkRateLimit(method, 1, 1), "2nd of 2 permits")
  assertFalse(Grpc.checkRateLimit(method, 1, 1), "exhausted")
  assertFalse(Grpc.checkRateLimit(method, 1, 1), "a denial consumes nothing and does not corrupt the bucket")
}

test "checkRateLimit: different method names have independent buckets" {
  assertTrue(Grpc.checkRateLimit("svc/IndependentA", 1, 1), "first method's 1st of 2 permits")
  assertTrue(Grpc.checkRateLimit("svc/IndependentA", 1, 1), "first method's 2nd of 2 permits")
  assertFalse(Grpc.checkRateLimit("svc/IndependentA", 1, 1), "first method is exhausted")
  assertTrue(Grpc.checkRateLimit("svc/IndependentB", 1, 1), "second method is unaffected")
}

test "checkRateLimit: a different (rpm, burst) for the same method gets its own bucket (#7247)" {
  val method = "svc/Reconfigured"
  assertTrue(Grpc.checkRateLimit(method, 1, 1), "1st configuration's 1st of 2 permits")
  assertTrue(Grpc.checkRateLimit(method, 1, 1), "1st configuration's 2nd of 2 permits")
  assertFalse(Grpc.checkRateLimit(method, 1, 1), "1st configuration is exhausted")
  assertTrue(Grpc.checkRateLimit(method, 2, 1), "a changed rpm starts a fresh bucket")
}
