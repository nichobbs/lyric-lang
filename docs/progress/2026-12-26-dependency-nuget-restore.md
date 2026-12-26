# A dependency's NuGet packages are restored as in a direct build (#10352, D1575)

`lyric publish` no longer overwrites a library's `obj/project.assets.json` with its pack project's restore, and a `.NET` build restores whenever that file is missing or does not match the manifest's NuGet references. Fixes `lyric-testing` failing to publish because its `lyric-db` dependency could not resolve `Npgsql`. `scripts/ci/auto-restore-on-build-e2e.sh` covers the clean checkout, publish-then-build, removed `obj/` and changed-version cases.
