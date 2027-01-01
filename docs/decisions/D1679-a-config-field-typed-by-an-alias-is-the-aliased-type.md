# D1679 - A `config` field typed by an alias is the aliased type (#8894)

**Status:** accepted; implemented. Extends D1689 (aliases in the checker and the typed IR).

## Problem

Native expanded an alias-typed `config` field before the type check (matching aliases by written name across the package's files). Dotnet and the JVM did not, so the same program was `G0009` there.

## Decision

`Lyric.Resolve.expandConfigFieldAliases` retypes a module-scope `config` field whose type names an alias as what the alias stands for, resolving the path in the field's file scope through the resolver, following chains in each declaring package's scope, and keeping a range alias's range. It runs in `Lyric.Pipeline.pipeCheckFront` for every target, and on native also before the reader functions are written, which choose their reader by the type's name. A field that writes its own range over a range alias keeps its written type (`G0009`).
