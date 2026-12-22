# D1558: interface format 14 records the compiler build and a self-hash (docs/70 phase 5b, #10279)

**Status:** accepted; implemented (the field, the hash and the rejection). The same-compiler fast path of #10279 is not part of this decision.

## Decision

1. **The header names the compiler.** From format 14 the header records, after `verifier`, `IfHeader.compilerBuild` (`Lyric.Version.VERSION()`) and `IfHeader.compilerBuildId` (`Lyric.Version.BUILD_ID()`); `lyric interface dump` prints them as `compiler:`. The version alone is not enough: every development build reports `0.1.0`, so it would call two different compilers the same one. The build id is the git commit the compiler was built from, `-dirty` when the tree was not clean, empty when unknown; `scripts/bootstrap.sh` exports `LYRIC_BUILD_ID` once and `Lyric.Cli.Aot.csproj` bakes it (or computes it) into the trampoline, which passes it to the self-hosted CLI. A rule that trusts an interface because the same compiler wrote it treats an empty value or one ending `-dirty` as never equal.
   - A hash of the compiler's own assemblies was rejected. The interface is embedded in every DLL the compiler builds, the compiler's included: stage 2 would embed the hash of stage 1's assemblies and stage 3 that of stage 2's, so the stage-2/stage-3 byte compare could never converge, and identical sources would give different library bytes on every compiler build. The id must be a function of the source.
2. **A self-hash ends the image.** A format 14 image ends in the 64 hex digits of the SHA-256 of every byte before them (`ifaceSelfHashProblem`, `Lyric.Iface`). The canonical re-encoding check of `decodeIface` covers it.
3. **A mismatch is a diagnostic, `I0013`.** `loadRestoredPackage` and `loadRestoredPackageJvm` verify the self-hash of every interface an artifact embeds and fail with `CorruptInterface`, before any bridge or checker reads the artifact, so an edited interface is never skipped in favour of the contract metadata. `decodeIface` rejects the same image with the same code. An interface of format 13 or earlier has no hash and is read as before: readers accept 8 to 14, as with the format 13 bump (D1544). Compilers that read only up to 13 cannot read a format 14 interface, so libraries built by this compiler must be republished for older consumers.

The hash detects corruption and hand editing, not forgery: whoever can change the bytes can recompute it. Signatures are the answer to that (docs/69 §12).

## Verification

`lyric-compiler/lyric/iface_self_test.l` (round trip, a tampered byte, a format 13 image) `lyric-compiler/lyric/restored_packages_self_test.l` (a jar whose interface fails the hash is refused by `loadRestoredPackageJvm`) and `scripts/ci/linkage-restored-e2e.sh`, which edits one byte of the built library's DLL and expects the application build to fail with `I0013`.  On the JVM a path dependency is compiled from source (#6771), so only a prebuilt JAR dependency reads its interface; the self-test covers that reader.
