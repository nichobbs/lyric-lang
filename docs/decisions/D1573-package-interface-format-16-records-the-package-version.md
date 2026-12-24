# D1573: package interface format 16 records the package's version and declaration stability (docs/70 phase 5c)

**Status:** accepted; implemented. Amends D1572 before any release writes format 16.

## Context

D1565 removes the contract metadata, but a consumer still reads one thing from it that no interface recorded: the dependency's own `[package].version`. The MSIL backend writes its major and minor into the AssemblyRef to the dependency, and every dependent's `IfHeader.builtAgainst` and the W0044 message record the full string.

## Decision

1. `IfHeader.packageVersion` follows the compiler build id in format 16. A build without a version records `0.0.0` (a JVM build records the `0.1.0` it already writes into the manifest and the contract resource).
2. The backends fill it in when they embed the interface (`Lyric.IfaceBuild.withPackageVersionBytes`), as they do the linkage tables; the builder records `0.0.0` until then.
3. A consumer takes a restored package's version from an interface of format 16 or later, and keeps the contract metadata's for format 15.
4. An empty value in a format-16 interface is rejected as malformed, not defaulted: no writer produces one, and defaulting would put a wrong version in an AssemblyRef without saying so.
5. The surface hash sets the version to `0.0.0`, so releasing a new version of a library with the same public surface is not a stale dependency.

## Declaration stability, and the `public-api-diff` fix

6. `IfAttrs.stability` records a declaration's or member's annotation in format 16: `experimental`, `stable:X.Y` for `@stable(since = "X.Y")`, or empty; `experimental` wins when both are written. The surface hash leaves it out, since a consumer compiles the same either way.
7. `lyric public-api-diff` compares two sets of package interfaces instead of the contract metadata. This fixes a bug: the self-hosted contract writer recorded no stability (and no `requires:` or `ensures:`), so the `@experimental` exemption of D040 never applied to a real library and contract changes were never reported. Removing an experimental declaration is now compatible, removing a stable one is breaking, and clause changes are reported as `docs/01` describes.
8. An assembly with no `Lyric.Interface` resource cannot be diffed (exit 1).
9. A baseline with interfaces of format 8 to 15 is diffed, not refused: its declarations are treated as stable (the behaviour before this change), the command prints a `note:` naming the format, and a new `@experimental` annotation is not reported as a change against it. Refusing was rejected because the usual old side of a diff is a release an earlier compiler built, and refusing it would switch the SemVer gate off for exactly that comparison.

No format bump is needed: the last released compiler (v0.7.17) writes format 15, and v0.7.18 is cut after this change.
