# 2026-12-08: a carried generic keeps its contract clauses (D1237)

`readCarriedBody` places the contract an interface records on the carried declaration, and `pipeCarriedProvider` elaborates it before `Tir.Mono` specialises the body, so an instance of a restored generic asserts its `requires:` and `ensures:` under the build's contract policy. The backends can adopt the provider.
