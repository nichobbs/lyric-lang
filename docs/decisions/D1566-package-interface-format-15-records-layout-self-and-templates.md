# D1566: package interface format 15 records opaque fields, a written `Self` return and library templates (docs/70 phase 5c)

**Status:** accepted; implemented. Follows D1565 and D157.

## Context

A consumer reads a restored library from its package interface (D1565) except where the interface was short of the contract metadata: an opaque type had no fields, so neither backend could lay one out or decide whether it is a value (D157); a method returning `Self` lost the spelling; and an aspect, wire or config template is expanded in the consuming package before checking, so it cannot travel as typed IR. A template from a registry or JAR dependency could not be instantiated at all (#10306).

## Decision

1. **Every opaque type records its fields**, in the record detail. This exposes nothing new: the contract metadata and the compiled assembly already carry them, and the interface is compile-time data, not a reflection surface. Consumer code still cannot name or construct an opaque type's fields (T0100, T0102). The fields are left out of the surface hash (W0044), so a change to a private field does not make dependents stale.
2. **A method's written `Self` return is recorded** (`IfAttrs.retSpelling`). Parameters need nothing: their key respells them.
3. **Each `pub aspect`, `pub wire` and `pub config` is carried as printed source** (`IfDTemplate`, printed by `Lyric.Fmt`'s AST printer, so the text does not depend on comments or layout), with the declaring file's imports and local type names. The producer reads its own text back, and a template that does not print to the same text is `I0016`. Consumers parse it and weave or expand it as they do a path dependency's.
4. Readers accept formats 8 to 15. An older library carries no templates: a `from` is `A0045`, whose message now says to rebuild and republish it.

## Verification

`iface_template_self_test.l` (round trips); `scripts/ci/template-restored-e2e.sh` (a library published to a feed and restored by version: aspect, config and wire); `restored_default_args_self_test.l` (restored opaque type and `Self`, and refused construction and field reads, dotnet and JVM).
