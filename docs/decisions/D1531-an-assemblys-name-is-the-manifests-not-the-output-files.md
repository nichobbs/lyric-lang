# D1531 - A project build names its assembly from the manifest, not from `-o` (#9342)

**Status:** shipped.

## Context

`lyric build --manifest m.toml -o <path>` named the assembly after the stem of `<path>`. A stdlib bundle built with `-o /tmp/x-Lyric.Stdlib.dll` was therefore the assembly `x-Lyric.Stdlib`, and a consumer that references `Lyric.Stdlib` failed at run time with a `FileNotFoundException` that named no cause (#9342, found by docs/73 S3).

## Decision

The assembly identity of a project build is the stem of the manifest's `[project].output_assembly`, or the project name when it sets none, the same name `lyric check` and the default `bin/` path already use. `-o` chooses where the file is written and what it is called on disk, nothing else. A consumer resolves a dependency by the manifest's name (`resolveDepDllPath`), so the two now agree for every `-o`.

A single-file build (`lyric build <file.l>`) has no manifest name and keeps naming the assembly after its output file.

## Consequences

`-o` can no longer produce an assembly its consumers cannot load. A caller that relied on `-o` to rename an assembly (none in the repository's scripts does: every `-o` there names the manifest's own file) renames the project instead.
