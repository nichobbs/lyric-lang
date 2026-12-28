#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-prebuilt-panic-e2e.sh: `runGuarded` recovers a panic whose frames are in a separately compiled library
# archive (docs/76 N-P0, #10341).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-prebuilt-panic-e2e.sh
#
# An app calls a library that panics, breaks a contract and indexes out of bounds, from inside
# `Std.HttpServerHost.runGuarded` (on native a setjmp recovery point, D1509): each time the guard recovers, the
# locks the library's frames held are free for another thread, and the program goes on.  The app is built from
# source, with the library in its own archive (`LYRIC_NATIVE_PREBUILT=objects`) and as ThinLTO bitcode (`=lto`);
# every build must print the same.  On Windows this links the archives with `lld-link` against the MSVC CRT.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/lib/src" "$work/app/src"
cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Np.Boom"
version = "0.1.0"

[project]
name = "Np.Boom"
output_assembly = "Np.Boom.dll"

[project.packages]
"Np.Boom" = "src/lib.l"
TOML
cat > "$work/lib/src/lib.l" <<'LYRIC'
package Np.Boom

import Std.Core
import Std.Collections
import Std.HttpServerHost

pub protected type Tally {
  var count: Int

  entry add(n: in Int) {
    if n < 0 {
      panic("negative")
    }
    count = count + n
  }

  entry total(): Int {
    return count
  }
}

func deeper(m: in Mutex, n: in Int): Int {
  lock(m)
  if n == 0 {
    panic("boom in the library")
  }
  unlock(m)
  n + deeper(m, n - 1)
}

pub func explode(m: in Mutex): Int {
  deeper(m, 3)
}

pub func positive(n: in Int): Int
  requires: n > 0
{
  n
}

pub func third(xs: in List[Int]): Int {
  xs[2]
}
LYRIC

cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Np.BoomApp"
version = "0.1.0"

[dependencies]
"Np.Boom" = { path = "../lib" }

[project]
name = "Np.BoomApp"
output_assembly = "Np.BoomApp.dll"

[project.packages]
"Np.BoomApp" = "src/main.l"
TOML
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.BoomApp

import Std.Core
import Std.Collections
import Std.HttpServerHost
import Std.String as Str
import Np.Boom

func guarded(label: in String, expect: in String, work: in () -> Unit): Unit {
  runGuarded(work, { msg: String ->
    if Str.contains(msg, expect) {
      println("recovered " + label)
    } else {
      println("recovered " + label + " with the wrong message: " + msg)
    }
  })
}

// Whether another thread can take `m`: a lock an abandoned frame still held would keep it waiting.
func freeForAnotherThread(m: in Mutex): Bool {
  val done = newSem(0)
  startTask({ ->
    lock(m)
    unlock(m)
    semPost(done)
  })
  semWaitFor(done, 10000)
}

func tallyFromAnotherThread(t: in Tally): Bool {
  val done = newSem(0)
  startTask({ ->
    t.add(1)
    semPost(done)
  })
  semWaitFor(done, 10000)
}

func main(): Unit {
  val m = newMutex()
  val tally = Tally(count = 0)
  val none: List[Int] = newList()
  var round = 0
  while round < 3 {
    guarded("panic", "boom in the library", { ->
      val _ = explode(m)
    })
    println("lock free: " + toString(freeForAnotherThread(m)))
    guarded("contract", "requires", { ->
      val _ = positive(0)
    })
    guarded("bounds", "index", { ->
      val _ = third(none)
    })
    guarded("entry", "negative", { -> tally.add(-1) })
    println("protected type free: " + toString(tallyFromAnotherThread(tally)))
    round = round + 1
  }
  println("total " + toString(tally.total()))
}
LYRIC

build() { # output-name, then env assignments
  local out="$1"
  shift
  env "$@" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native -o "$work/$out" >"$work/$out.log" 2>&1 \
    || { cat "$work/$out.log"; echo "::error::native build '$out' failed"; exit 1; }
  "$work/$out" > "$work/$out.txt" 2>"$work/$out.err" \
    || { cat "$work/$out.txt" "$work/$out.err"; echo "::error::'$out' exited with a failure: the guard did not recover"; exit 1; }
  # Windows ends lines with CRLF.
  tr -d '\r' < "$work/$out.txt" > "$work/$out.lines"
}

build source LYRIC_NATIVE_PREBUILT=
cat "$work/source.lines"
[ "$(grep -c '^recovered panic$' "$work/source.lines")" = 3 ] || { echo "::error::the library panic was not recovered"; exit 1; }
[ "$(grep -c '^lock free: true$' "$work/source.lines")" = 3 ] || { echo "::error::a lock stayed held"; exit 1; }
[ "$(grep -c '^protected type free: true$' "$work/source.lines")" = 3 ] || { echo "::error::a protected type stayed locked"; exit 1; }
grep -q 'wrong message' "$work/source.lines" && { echo "::error::a recovered panic carried the wrong message"; exit 1; }
grep -q '^total 3$' "$work/source.lines" || { echo "::error::unexpected tally"; exit 1; }
for mode in objects lto; do
  build "$mode" "LYRIC_NATIVE_PREBUILT=$mode"
  diff "$work/source.lines" "$work/$mode.lines" || { echo "::error::'$mode' output differs from the source build"; exit 1; }
  [ -f "$work/$mode.prebuilt/libNp.Boom.a" ] || { echo "::error::no archive for Np.Boom"; exit 1; }
done

echo "native-prebuilt-panic-e2e: OK"
