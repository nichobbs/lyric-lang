# D1434 — A reserved accessor name on a host class is the host's method, not a builtin (docs/70 phase 4b part 23, #10051)

**Status:** shipped

The checker's `recordUntypedBuiltinMember` recorded a call as the builtin `<Receiver>.<name>` for any receiver when the member was one of the six reserved `Result`/`Option` accessor names (`isOk`, `isErr`, `value`, `error`, `isSome`, `isNone`) and the call had no typed signature. A host class whose metadata the checker holds (a JDK class) is typed, so the record never fired; a class from a Maven jar was untyped when `LYRIC_FFI_JARS` named no jar at check time, but even with the jar the second record, `recordExternMemberCall`, lost to the builtin one in `Tir.Build` (`builtinByNode` is asked first), so `io.grpc.Status.isOk()` and `Status$Code.value()` reached `Jvm.TirLower` as `builtin .value(extern io.grpc.Status$Code)` and stayed on the AST path (the third shape of #10051, first thought to be every method of a jar class).

The builtin is now recorded only when `monadAccessorType` confirms the receiver is `Std.Core.Result` or `Option` and the name is one of that type's accessors. Any other receiver falls through to `externByNode`, and `Tir.Build` resolves the member from the same host metadata (the checker's `externIterResolver`, which reads `LYRIC_FFI_JARS` and the restored Maven jars through one `buildAutoFfiCtx`), so no second jar list exists. Every other instance method of a jar class already lowered from TIR.

Fixture `scripts/ci/jvm-via-tir/externjar.l`, over a jar the script builds with `javac` from `scripts/ci/jvm-via-tir/externjar/Box.java` and names in `LYRIC_FFI_JARS`: `isOk`, `value` and `twice` of a jar class, all lowered from TIR (`scripts/ci/jvm-via-tir-e2e.sh`).
