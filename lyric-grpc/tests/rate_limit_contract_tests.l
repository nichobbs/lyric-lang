//! tests/rate_limit_contract_tests.l — `Grpc.checkRateLimit`'s `requires:`
//! clauses (docs/72 slice 10). Split from `rate_limit_tests.l` because these
//! catch the contract violation, and `--target native` has no exception
//! unwinding (N0007, D-N-003); the behaviour tests there run on native too.
@cfg(not(target = "native"))
@test_module
package Grpc.RateLimitContractTests

import Std.Core
import Std.Testing
import Grpc

test "checkRateLimit: requestsPerMinute=0 violates its contract" {
  var raised = false
  try {
    val _ = Grpc.checkRateLimit("svc/BadRpm", 0, 1)
  } catch Bug as _ {
    raised = true
  }
  assertTrue(raised, "a zero rate is a contract violation")
}

test "checkRateLimit: burstSize=0 violates its contract" {
  var raised = false
  try {
    val _ = Grpc.checkRateLimit("svc/BadBurst", 1, 0)
  } catch Bug as _ {
    raised = true
  }
  assertTrue(raised, "a zero burst is a contract violation")
}
