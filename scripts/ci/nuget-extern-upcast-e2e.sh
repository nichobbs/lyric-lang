#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# nuget-extern-upcast-e2e.sh — an extern type from one NuGet assembly is used
# where its base class from another is expected (#10221).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/nuget-extern-upcast-e2e.sh
#
# `Hangfire.InMemory.InMemoryStorage` derives from `Hangfire.JobStorage` (in
# Hangfire.Core) and implements interfaces internal to Hangfire.InMemory.  The
# host's supertype walk used to give up at the first supertype the public type
# index did not hold, so the typed IR builder had no upcast for the binding.
# `Quartz.CronScheduleBuilder` has a supertype internal to Quartz too, and a local bound to one of its static results
# (`val b = CronScheduleBuilder.CronSchedule(x)`) is read where the interface `IScheduleBuilder` is wanted: the member
# lookup and that read each need the same upcast.
# Needs nuget.org (the same restore every NuGet-using job does).
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run the NuGet extern upcast e2e" >&2
  exit 1
fi
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "Nu.Upcast"
version = "0.1.0"
targets = ["dotnet"]

[project]
name = "Nu.Upcast"
output_assembly = "Nu.Upcast.dll"

[project.packages]
"Nu.Upcast" = "src/main.l"

[nuget]
"Hangfire.Core" = "1.8.25"
"Hangfire.InMemory" = "1.0.0"
"Newtonsoft.Json" = "13.0.4"
"Quartz" = "3.22.10"
TOML
cat > "$work/src/main.l" <<'LYRIC'
package Nu.Upcast

import Std.Console

pub extern type NStorage = "Hangfire.JobStorage"
extern type NInMemory = "Hangfire.InMemory.InMemoryStorage"

func inMemoryStorage(): NStorage {
  val s: NStorage = NInMemory.new()
  s
}

pub extern type NScheduleBuilder = "Quartz.IScheduleBuilder"
extern type NCronSchedule = "Quartz.CronScheduleBuilder"

func cronSchedule(expr: in String, doNothingOnMisfire: in Bool): NScheduleBuilder {
  val b = NCronSchedule.CronSchedule(expr)
  if doNothingOnMisfire {
    b.WithMisfireHandlingInstructionDoNothing()
  } else {
    b
  }
}

func main(): Unit {
  val s = inMemoryStorage()
  val c = cronSchedule("0 0 12 * * ?", true)
  println("upcast-ok")
}
LYRIC

(cd "$work" && "$lyric_bin" restore --manifest lyric.toml > "$work/restore.log" 2>&1) || {
  cat "$work/restore.log" >&2
  echo "::error::lyric restore of the NuGet packages failed" >&2
  exit 1
}
out="$(cd "$work" && "$lyric_bin" run --manifest lyric.toml 2>&1)" || true
if printf '%s\n' "$out" | grep -qx 'upcast-ok'; then
  echo "PASS: dotnet"
else
  echo "FAIL: dotnet" >&2
  printf '%s\n' "$out" >&2
  exit 1
fi
