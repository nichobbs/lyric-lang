//! tests/aspect_weaving_tests.l — `from`-instances of lyric-web's own rate-limit
//! templates, woven from another package.  These need nothing but
//! `Web.Kernel.Runtime`, so they also run on `--target native` (#10445), where
//! `security_aspect_weaving_tests.l` cannot: lyric-auth and lyric-resilience
//! have no native backend.
@test_module
package Web.AspectWeavingTests

import Std.Core
import Std.Testing
import Std.Time as Time
import Web
import Web.Aspects

aspect RateEnforced from Web.Aspects.RateLimit {
  matches: name like "rateLimited*"
  config {
    requestsPerMinute: Int = 2
    burstSize: Int = 1
  }
}

pub func rateLimitedHandler(): Result[String, Web.ApiError] {
  return Ok("ok")
}

test "RateLimit aspect: call after requestsPerMinute + burstSize exhausted is denied with 429" {
  // Exhaust the RPM budget (2) and the burst budget (1): three allowed calls.
  val _ = rateLimitedHandler()
  val _ = rateLimitedHandler()
  val _ = rateLimitedHandler()
  // The fourth call must be short-circuited before the handler runs.
  match rateLimitedHandler() {
    case Ok(_) -> assertTrue(false, "an over-limit call must not reach the handler")
    case Err(e) -> assertEqualInt(e.status, 429, "over-limit call short-circuits with 429 Too Many Requests")
  }
}

// ─── RateLimitByClient ─────────────────────────────────────────────────────────
// Each client has its own budget, so one client exhausting it does not lock
// out another (#7249).
aspect RateByClient from Web.Aspects.RateLimitByClient {
  matches: name like "perClientLimited*"
  config {
    requestsPerMinute: Int = 1
    burstSize: Int = 1
  }
}

pub func perClientLimitedHandler(clientId: in String): Result[String, Web.ApiError] {
  return Ok("ok:" + clientId)
}

test "RateLimitByClient aspect: one client's exhausted budget does not deny another client" {
  val alice = "alice-" + toString(Time.nowEpochMillis())
  val bob = "bob-" + toString(Time.nowEpochMillis())
  val _ = perClientLimitedHandler(alice)
  val _ = perClientLimitedHandler(alice)
  match perClientLimitedHandler(alice) {
    case Ok(_) -> assertTrue(false, "alice's third call must be denied")
    case Err(e) -> assertEqualInt(e.status, 429, "alice is rate limited")
  }
  match perClientLimitedHandler(bob) {
    case Ok(v) -> assertEqual(v, "ok:" + bob, "bob still has his own budget")
    case Err(_) -> assertTrue(false, "bob must not be limited by alice's calls")
  }
}
