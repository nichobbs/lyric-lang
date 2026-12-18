//! tests/rate_limit_contract_tests.l — `Grpc.checkRateLimit`'s `requires:`
//! clauses (docs/72 slice 10), on every target. `assertPanics` observes the
//! contract violation (a forked child on native, D608).
@test_module
package Grpc.RateLimitContractTests

import Std.Core
import Std.Testing
import Grpc

test "checkRateLimit: requestsPerMinute=0 violates its contract" {
  assertPanics("a zero rate", { -> val _ = Grpc.checkRateLimit("svc/BadRpm", 0, 1) })
}

test "checkRateLimit: burstSize=0 violates its contract" {
  assertPanics("a zero burst", { -> val _ = Grpc.checkRateLimit("svc/BadBurst", 1, 0) })
}
