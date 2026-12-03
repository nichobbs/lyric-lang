# JVM `@externTarget` wrappers leave the TIR fallback inventory (D1049)

docs/70 phase 4b part 6, #8613. A JVM function with `@externTarget` is emitted from its declaration, not lowered from TIR, so the census reports it as `extern wrappers emitted from their declarations` instead of the fallback `no body` (about 750 of the standard library's functions). The totals count neither a lowered function nor a fallback for it.
