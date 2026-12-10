# lyric-db and lyric-testing: patched SQLitePCLRaw native package (D1330, #9926)

Restoring the Microsoft.Data.Sqlite 8.0.3 pin with NuGet audit on reported NU1903 for the transitive `SQLitePCLRaw.lib.e_sqlite3` 2.1.6 (GHSA-2m69-gcr7-jv3q). `lyric-db`, `lyric-testing` and `scripts/ci/db-sqltext-negative-test.sh` now pin `SQLitePCLRaw.lib.e_sqlite3` 2.1.14 in `[nuget]`. `lyric restore` is clean and the `lyric-db` suite passes on dotnet.
