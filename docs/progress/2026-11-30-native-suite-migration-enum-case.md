# The native enum-case resolution suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_enum_case_resolve_self_test.l` no longer calls `codegenNativePackage`; every case goes through `compileToNativeWithFlags`. The case "a bare case name shared by an enum and a union resolves to the enum" was blocked until the checker typed such a name from the expected type (#9544, D919, #9547); it now passes through the bridge.
- "a bare catch-all bind over a plain Int scrutinee is never reinterpreted as an enum-case test" (#6969) was deleted. Its program (`match n { case Http1_1 -> ... }` over an `Int`, where `Http1_1` is also a case of an unrelated enum) is rejected by the checker (T0129, the pattern is a case of a different type and can never match an `Int`) before any backend runs, so the backend reinterpretation it guarded against is unreachable for a checked program.
