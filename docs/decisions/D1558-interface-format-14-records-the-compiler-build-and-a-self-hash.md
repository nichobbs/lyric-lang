# D1558: interface format 14 records the compiler build and a self-hash (docs/70 phase 5b, #10279)

**Status:** accepted; implemented (the field, the hash and the rejection). The same-compiler fast path of #10279 is not part of this decision.

## Decision

1. **The header names the compiler.** `IfHeader.compilerBuild` is `Lyric.Version.VERSION()` of the compiler that built the interface, written after `verifier` from format 14; `lyric interface dump` prints it as `compiler:`. Every development build reports the same version, so the field names a release and not a build: nothing may treat two equal values as proof that the same compiler wrote both (the fast path of #10279 needs a real build identity first).
2. **A self-hash ends the image.** A format 14 image ends in the 64 hex digits of the SHA-256 of every byte before them (`ifaceSelfHashProblem`, `Lyric.Iface`). The canonical re-encoding check of `decodeIface` covers it.
3. **A mismatch is a diagnostic, `I0013`.** `loadRestoredPackage` and `loadRestoredPackageJvm` verify the self-hash of every interface an artifact embeds and fail with `CorruptInterface`, before any bridge or checker reads the artifact, so an edited interface is never skipped in favour of the contract metadata. `decodeIface` rejects the same image with the same code. An interface of format 13 or earlier has no hash and is read as before: readers accept 8 to 14, as with the format 13 bump (D1544). Compilers that read only up to 13 cannot read a format 14 interface, so libraries built by this compiler must be republished for older consumers.

The hash detects corruption and hand editing, not forgery: whoever can change the bytes can recompute it. Signatures are the answer to that (docs/69 §12).

## Verification

`lyric-compiler/lyric/iface_self_test.l` (round trip, a tampered byte, a format 13 image) `lyric-compiler/lyric/restored_packages_self_test.l` (a jar whose interface fails the hash is refused by `loadRestoredPackageJvm`) and `scripts/ci/linkage-restored-e2e.sh`, which edits one byte of the built library's DLL and expects the application build to fail with `I0013`.  On the JVM a path dependency is compiled from source (#6771), so only a prebuilt JAR dependency reads its interface; the self-test covers that reader.
