# D960 - The 3b span cleanup waits for the AST backends to leave (docs/70 phase 3b, #8613)

**Status:** accepted. Records where phase 3b stands after D390 to D393 and why its last step is deferred. No code changes.

## Where 3b stands

D370's slices S1 to S3 and the post-weave cleanup shipped: derives run before the check (D390), local aspects (D391) and every aspect including library templates (D392) are woven before it, and the second mono pass over the woven file is deleted (D393). The docs/70 status line still described S2 to S4 as waiting; it now says what is done.

## What is left, and why it waits

D370 item 4's end state is that a generated node's span is the span of the declaration that caused it, with the checker's tables keyed by `NodeId`, so `Lyric.Expand`'s span allocator, `origins` and the weaver's and mono's `synSpan()`/`noSourceSpan()` can go. The per-node tables the TIR builder reads (`calleeByNode`, `callSigByNode`, `methodCallByNode`, ... eleven of them) are keyed by `NodeId` already, and `renumberNodeIds` (D325) gives generated nodes ids like any other. But the checker still records 53 span-keyed `*Sites` tables (`spanKey`, start:end offsets) that the dotnet and JVM AST backends read: argument conversions, covariant and `Show` sites, record copies, unsolved calls, tuple-pattern bindings, hoisted operand types and the rest. Two generated nodes that shared a cause span would collide in every one of them, which is why the allocator exists.

Re-keying those tables by `NodeId` would touch the checker, the mono rewrites, both AST bridges and every consumer, to serve backends that phases 4b (JVM) and 4c (MSIL) replace with TIR lowerings. The cleanup is therefore done by those phases, not before them: when the last backend reads TIR, the span-keyed tables and the AST consumers are deleted, and with them the allocator, `origins` and the placeholder spans (generated nodes then carry their cause's span).

## Consequences

- No behaviour change. The next 3b work is the deletion above, scheduled with the AST-path removal (docs/70 §13 phase 4 and 5).
- A generated node still has the span of a placeholder in `origins` until then; diagnostics in generated code are already relocated to the cause (D390).
