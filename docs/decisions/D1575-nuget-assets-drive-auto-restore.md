# D1575 - A .NET build restores when its NuGet assets are stale, and publish leaves them alone

**Status:** shipped (#10352)

## Decision

1. `lyric build` (dotnet) restores when `obj/project.assets.json` is missing or does not record every `[nuget]` entry and registry dependency at its declared version (a range or floating version by name only), as well as when `lyric.lock` is stale. `--no-restore` still opts out.
2. `lyric publish` writes its temporary nuspec and pack project under `<package>/obj/lyric-pack/`.

## Why

`lyric.lock` records neither the `[nuget]` table nor whether `obj/` still holds its restore. In `publish.yml`, publishing `lyric-db` ran `dotnet pack` on a dependency-less csproj in `lyric-db/`, which rewrote `obj/project.assets.json` with no packages. Building `lyric-testing` then rebuilt `lyric-db` as a dependency (no feature stamp), saw a current lock, did not restore, and failed with T0120 on `Npgsql.NpgsqlConnection` (v0.7.16 to v0.7.18). A clean checkout of a library with a `[nuget]` table and a current lock, or no `[dependencies]` at all, failed the same way.

## Consequences

Editing a `[nuget]` version now takes effect on the next build without `lyric restore`. `[maven]` edits are still not detected.
