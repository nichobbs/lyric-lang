# D1736: one `Match` record for `tryMatchOne`, and time-outs classified by the kernel

**Status:** accepted. Closes #10620 and #10621.

## Context

`Std.RegexSafe.tryMatchOne` returned the kernel's match object: a .NET `Match`, a `java.util.regex.Matcher` or a
native record. Reading `success` or `value` failed to compile on dotnet (T0275) and the JVM (J009).

`Std.Regex.isTimeout` searched the whole panic message for "time-out" or "timed out". A compile message carries the
pattern, so a bad pattern with those words was taken for a time-out.

## Decision

- `Std.Regex.Match` is a public record (`success`, `index`, `length`, `value`). `tryMatchOne` returns it on every
  target. Positions are in the units of the target `String` (UTF-16 on dotnet and the JVM, UTF-8 bytes on native), so
  `input.substring(index, length)` is `value`. A search that finds nothing has zero positions and an empty `value`.
- Each kernel answers `hostIsTimeout(typeName, message)`. Dotnet checks the exception type
  (`RegexMatchTimeoutException`), then the start of the runtime's message. The JVM and native kernels match the start of
  their own messages. `isTimeout(msg)` uses the same rule on the message alone.
- The kernels return a record, not a host match object. The JVM no longer needs to disarm its deadline-checked input
  after `tryMatchOne`, because the matcher does not outlive the call.

## Consequence

`tryMatchOne`'s return type changes. The old type could not be read in portable code.
