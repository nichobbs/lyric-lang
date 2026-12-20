# D1330: manifests that use Microsoft.Data.Sqlite pin the patched SQLitePCLRaw native package directly

**Status:** accepted; implemented.

## Context

`Microsoft.Data.Sqlite` 8.0.3 depends on `SQLitePCLRaw.bundle_e_sqlite3` 2.1.6, which brings `SQLitePCLRaw.lib.e_sqlite3` 2.1.6, flagged by NuGet audit as GHSA-2m69-gcr7-jv3q (NU1903). Versions 2.1.7, 2.1.10 and 2.1.11 are flagged too; 2.1.14 is the first release the audit accepts. The generated restore project of `lyric restore` does not treat warnings as errors, so no build failed, but the warning is a real advisory on a native library that ships with user programs.

## Decision

`lyric-db`, `lyric-testing` and the `db-sqltext-negative-test.sh` manifest add `"SQLitePCLRaw.lib.e_sqlite3" = "2.1.14"` to `[nuget]`. NuGet resolves the direct reference over the transitive one (nearest wins), and the package layout (`runtimes/<rid>/native/`) is unchanged, so native-asset staging needs no change. Microsoft.Data.Sqlite stays at 8.0.3: a bump of the ADO.NET driver is a larger change than the advisory needs. The JVM path (`org.xerial:sqlite-jdbc` 3.53.4.0) is unaffected.

Verified with `lyric restore` (audit on, no NU1903) and the `lyric-db` suite on dotnet, with `LD_LIBRARY_PATH` at the 2.1.14 native directory (4 of 4 modules, including `Db.SqliteTests`).
