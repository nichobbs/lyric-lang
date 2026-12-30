# D1636: names in spliced aspect and wire template nodes resolve in the template's file (docs/70 §4.1, #8894)

**Status:** accepted; implemented.

## Context

A `from` aspect instance and an `include`d wire template splice another file's nodes into the consumer. Their names were judged by the consumer's scope. For aspects the weaver made that work by adding the template file's imports to the consumer's `imports`, so the consumer's own code could use names it never imported. Wire templates relied on the bridges rewriting template aliases to full paths, and the checker reported only type mismatches for wire members, because the consumer's scope could not resolve them.

## Decision

- `SourceFile.spliceFiles` has one `FileHeader` per template file of another package: its path, package, and the imports its spliced code needs. Its nodes' `Position.fileId` is moved to `spliceFileBase(file) + index`.
- `Lyric.Resolve` builds a scope per splice file (the consumer's written imports plus the header's). The checker and the typed-IR builder judge each node by the scope of the file its span names.
- The imports a splice adds to `SourceFile.imports`, for linking the spliced code, are listed in `linkImports` and give the consumer's own files no name.
- All diagnostics of a spliced wire member are reported, no longer only type mismatches. A diagnostic in spliced code names the template's file; for a template read from a package interface, which has no source file, it is moved to the `from` or `include`.
- The language server neither weaves nor expands wires, so it has no splice diagnostics to move.

## Not done here

The bridges still run `Aliases.rewriteFile` over template files before collection; removing it is the next step of #8894, once it is checked that nothing later reads the written names.

On `--target jvm` a wire member whose type comes from another package does not build, spliced or not (#10482).
