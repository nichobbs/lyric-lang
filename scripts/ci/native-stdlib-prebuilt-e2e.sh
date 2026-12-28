#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-stdlib-prebuilt-e2e.sh: the release layout builds native programs with no stdlib source (docs/76 N-P2).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-stdlib-prebuilt-e2e.sh
#
# Copies the compiler to a directory outside the checkout, stages lib/native-std/ and lib/lyric_rt.a beside it as a
# release does, and leaves lib/std out.  A program that uses a spread of the standard library is built from source
# (with the checkout's stdlib) and from the release layout, and both must print the same.  Records the build times
# and the size of the prebuilt set.  A set from another compiler, and a missing archive, are refused (B0070).
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"
# A symlinked ./bin/lyric points into the AOT output directory; copy that directory.
lyric_bin="$(readlink -f "$lyric_bin")"

make -C lyric-rt > /dev/null
rt="$REPO_ROOT/lyric-rt/build/lyric_rt.a"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
release="$work/release"
mkdir -p "$release/lib"
cp -R "$(dirname "$lyric_bin")/." "$release/"
rm -rf "$release/lib/std" "$release/lib/native-std"
cp "$rt" "$release/lib/lyric_rt.a"
exe="$release/$(basename "$lyric_bin")"

stage_start=$(date +%s)
bash scripts/stage-native-stdlib.sh "$lyric_bin" "$release/lib"
echo "staged the prebuilt native stdlib in $(( $(date +%s) - stage_start ))s"
du -sh "$release/lib/native-std"
du -sh "$release/lib/native-std"/*/libLyric.Stdlib.a "$release/lib/native-std"/*/libLyric.Stdlib.lto.a

# Every standard library package must be servable from the set: a `source_only` record makes a program that reaches
# it compile the whole library from source (#10368).
if grep -l '^source_only = true' "$release/lib/native-std"/*/*.native.toml; then
  echo "native-stdlib-prebuilt-e2e: FAILED: the packages above are source_only" >&2
  exit 1
fi

mkdir "$work/app"
cat > "$work/app/app.l" <<'LYRIC'
package App

import Std.Core
import Std.Collections
import Std.Console
import Std.String as Str
import Std.File as File
import Std.Math as Math
import Std.Time
import Std.Sort
import Std.JsonValue
import Std.Task
import Std.Linalg

record Item {
  name: String
  count: Int
}

func label(i: in Item): String {
  format2("{0}x{1}", toString(i.count), i.name)
}

func main(): Int {
  val items: List[Item] = newList()
  items.add(Item(name = "b", count = 2))
  items.add(Item(name = "a", count = 1))
  for i in items {
    Console.println(label(i))
  }
  val words: List[String] = newList()
  words.add("pear")
  words.add("apple")
  val sorted = sortStrings(words.toArray())
  Console.println(Str.join(", ", sorted))
  val m: Map[String, Int] = newMap()
  m.add("k", 41)
  match mapGet(m, "k") {
    case Some(v) -> Console.println(toString(v + 1))
    case None -> Console.println("missing")
  }
  match File.writeText("out.txt", "hello") {
    case Ok(_) -> match File.readText("out.txt") {
      case Ok(t) -> Console.println(t)
      case Err(_) -> Console.println("unreadable")
    }
    case Err(_) -> Console.println("unwritable")
  }
  Console.println(toString(Math.absInt(-3)))
  // A generic whose carried body calls a private extern and the collection constructors.
  match runWithin(1000, { -> 5 }) {
    case Some(v) -> Console.println(toString(v))
    case None -> Console.println("timed out")
  }
  // `@derive(Add, Sub)` must survive the interface.
  val a = Vec3(x = 1.0, y = 2.0, z = 3.0)
  Console.println(toString((a + a).x))
  0
}
LYRIC

now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }

build_and_run() { # label compiler env...
  local name="$1" compiler="$2"
  shift 2
  local out="$work/$name"
  mkdir -p "$out"
  cp "$work/app/app.l" "$out/"
  (
    cd "$out"
    local start end
    start=$(now_ms)
    env "$@" "$compiler" build --target native app.l -o app >&2
    end=$(now_ms)
    echo "$name build: $(( end - start )) ms" >&2
    ./app
  )
}

echo "== from source =="
build_and_run source "$lyric_bin" LYRIC_STD_PATH="$REPO_ROOT/lyric-stdlib/std" LYRIC_RT_PATH="$rt" > "$work/source.out"
echo "== from the release layout =="
(
  unset LYRIC_STD_PATH LYRIC_RT_PATH LYRIC_NATIVE_STDLIB_DIR
  build_and_run release "$exe" > "$work/release.out"
)
if ! diff -u "$work/source.out" "$work/release.out"; then
  echo "native-stdlib-prebuilt-e2e: FAILED: the release layout printed something else" >&2
  exit 1
fi
cat "$work/release.out"

expect_b0070() { # what
  if (cd "$work/release" && env -u LYRIC_STD_PATH -u LYRIC_RT_PATH "$exe" build --target native app.l -o app) \
    > "$work/err.log" 2>&1; then
    echo "native-stdlib-prebuilt-e2e: FAILED: $1 was accepted" >&2
    exit 1
  fi
  if ! grep -q 'B0070' "$work/err.log"; then
    echo "native-stdlib-prebuilt-e2e: FAILED: $1 did not report B0070:" >&2
    cat "$work/err.log" >&2
    exit 1
  fi
}

# Std.Buffer's generics have quantified contracts; the set still serves them, with no standard library source (#10368).
cat > "$work/app/buffer.l" <<'LYRIC'
package BufferApp

import Std.Core
import Std.Buffer

func main(): Int {
  val b: buffer[Int] = filled(3, 7)
  println(toString(b.length + b[0]))
  0
}
LYRIC
mkdir -p "$work/buffer"
cp "$work/app/buffer.l" "$work/buffer/"
got="$(cd "$work/buffer" && env -u LYRIC_STD_PATH -u LYRIC_RT_PATH "$exe" build --target native buffer.l -o buffer >&2 && ./buffer)"
if [ "$got" != "10" ]; then
  echo "native-stdlib-prebuilt-e2e: FAILED: the Std.Buffer program printed '$got'" >&2
  exit 1
fi

triple_dir="$(echo "$release"/lib/native-std/*)"
cp "$triple_dir/libLyric.Stdlib.a" "$work/saved.a"
rm "$triple_dir/libLyric.Stdlib.a"
expect_b0070 "a set without its archive"
cp "$work/saved.a" "$triple_dir/libLyric.Stdlib.a"
printf 'x' >> "$triple_dir/libLyric.Stdlib.a"
expect_b0070 "an archive the records were not written with"
cp "$work/saved.a" "$triple_dir/libLyric.Stdlib.a"
sed 's/^compiler = .*/compiler = "0.0.0 other"/' "$triple_dir/Std.Core.native.toml" > "$work/core.toml"
cp "$work/core.toml" "$triple_dir/Std.Core.native.toml"
expect_b0070 "a set written by another compiler"

echo "native-stdlib-prebuilt-e2e: OK"
