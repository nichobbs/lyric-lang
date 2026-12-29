#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-prebuilt-link-e2e.sh: separate compilation on --target native (docs/76 N-P0).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-prebuilt-link-e2e.sh
#
# An app depends on two libraries, Np.A and Np.B, that share a third, Np.Shared.  The fixtures
# cover generics (with a private helper, a hidden export), arity overloads, interfaces and impls
# across packages, a protected type, async and module values.  The app is built from source,
# with each path dependency in its own archive (`LYRIC_NATIVE_PREBUILT=objects`), and with
# ThinLTO bitcode (`=lto`); every build must print the same output.  One leg
# instruments everything, archives, program and lyric-rt, with AddressSanitizer.  An interface with
# a generic method is refused (B0066).
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# macOS has no llvm-nm and prefixes every C symbol with an underscore.
if [ "$(uname -s)" = Darwin ]; then
  nm_defined() { nm -gU "$1" 2>/dev/null | sed 's/ _/ /'; }
  nm_all() { nm "$1" 2>/dev/null; }
else
  llvm_nm="$(clang -print-prog-name=llvm-nm)"
  nm_defined() { "$llvm_nm" --defined-only --extern-only "$1" 2>/dev/null; }
  nm_all() { "$llvm_nm" "$1" 2>/dev/null; }
fi

project() { # dir package deps...
  local dir="$1" pkg="$2"
  shift 2
  mkdir -p "$work/$dir/src"
  {
    printf '[package]\nname = "%s"\nversion = "0.1.0"\n\n[dependencies]\n' "$pkg"
    for dep in "$@"; do printf '"%s" = { path = "../%s" }\n' "${dep%:*}" "${dep#*:}"; done
    printf '\n[project]\nname = "%s"\noutput_assembly = "%s.dll"\n\n[project.packages]\n"%s" = "src/lib.l"\n' "$pkg" "$pkg" "$pkg"
  } > "$work/$dir/lyric.toml"
}

project shared Np.Shared
cat > "$work/shared/src/lib.l" <<'LYRIC'
package Np.Shared

import Std.Core
import Std.Console

func announce(name: in String): String {
  Console.println("init " + name)
  name
}

pub val sharedName: String = announce("shared")

pub interface Shape {
  func area(): Int
}

pub record Square {
  side: Int
}

impl Shape for Square {
  func area(): Int {
    self.side * self.side
  }
}

pub func pick(a: in Int): Int {
  a
}

pub func pick(a: in Int, b: in Int): Int {
  a * 10 + b
}

func kindName(): String {
  "value"
}

pub func describe[T](x: in T): String {
  kindName() + " " + toString(x)
}

pub func totalArea(first: in Shape, second: in Shape): Int {
  first.area() + second.area()
}

pub val limit: Int = 7
pub val label: String = "L"
pub val big: Long = 5000000000i64
pub val ratio: Double = 2.5

// The default comes before `name` alphabetically and after it in the declaration: a vtable numbers by the latter.
pub interface Named {
  func name(): String
  func greet(): String {
    "hi " + self.name()
  }
}

pub record Tag {
  text: String
}

impl Named for Tag {
  func name(): String {
    self.text
  }
}

pub opaque type Token {
  value: Int
}

pub func makeToken(v: in Int): Token {
  Token(value = v)
}

pub func readToken(t: in Token): Int {
  t.value
}

pub config Server {
  port: Int = 8080
}
LYRIC

project a Np.A Np.Shared:shared
cat > "$work/a/src/lib.l" <<'LYRIC'
package Np.A

import Std.Core
import Std.Console
import Np.Shared

func announceA(): String {
  Console.println("init a over " + sharedName)
  "a"
}

pub val aName: String = announceA()

pub record Circle {
  radius: Int
}

impl Shape for Circle {
  func area(): Int {
    3 * self.radius * self.radius
  }
}

pub async func later(n: in Int): Int {
  n + 1
}

pub func aDescribe(n: in Int): String {
  describe(n) + " from " + aName
}

// An impl of a shared interface whose default method the library inherits, called through the interface.
pub record Label {
  text: String
}

impl Named for Label {
  func name(): String {
    self.text
  }
}

func greetNamed(n: in Named): String {
  n.greet()
}

pub func aGreet(): String {
  greetNamed(Label(text = "a"))
}
LYRIC

project b Np.B Np.Shared:shared
cat > "$work/b/src/lib.l" <<'LYRIC'
package Np.B

import Std.Core
import Std.Console
import Np.Shared

pub protected type Tally {
  var count: Int

  entry add(n: in Int) {
    count = count + n
  }

  entry total(): Int {
    return count
  }
}

pub val bName: String = "b"

pub func squares(a: in Int, b: in Int): Int {
  totalArea(Square(side = a), Square(side = b))
}

pub func bDescribe(s: in String): String {
  describe(s) + " from " + bName
}
LYRIC

project app Np.App Np.A:a Np.B:b Np.Shared:shared
perl -pi -e 's|^"Np.App" = "src/lib.l"|"Np.App" = "src/main.l"|' "$work/app/lyric.toml"
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.App

import Std.Core
import Std.Console
import Np.Shared
import Np.A
import Np.B

record Dog {
  nick: String
}

impl Named for Dog {
  func name(): String {
    "dog " + self.nick
  }
}

func say(n: in Named): String {
  n.greet()
}

config Main from Np.Shared.Server {
}

async func run(): Int {
  val n = await later(41)
  n
}

func main(): Unit {
  val tally = Tally(count = 1)
  tally.add(pick(2))
  tally.add(pick(3, 4))
  println("tally " + toString(tally.total()))
  println(aDescribe(7))
  println(bDescribe("x"))
  println(describe(true))
  println("areas " + toString(totalArea(Circle(radius = 1), Square(side = 2))))
  println("squares " + toString(squares(3, 4)))
  println("async " + toString(await run()))
  println(sharedName + aName + bName)
  println(say(Tag(text = "tag")) + ", " + say(Dog(nick = "rex")) + ", " + aGreet())
  println(toString(limit) + label + toString(big) + " " + toString(ratio))
  println("token " + toString(readToken(makeToken(9))))
  println("port " + toString(Main.port))
}
LYRIC

build() { # output-name, then env assignments
  local out="$1"
  shift
  env "$@" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native -o "$work/$out" >"$work/$out.log" 2>&1 \
    || { cat "$work/$out.log"; echo "::error::native build '$out' failed"; exit 1; }
  "$work/$out" > "$work/$out.txt" || { cat "$work/$out.txt"; echo "::error::'$out' exited with $?"; exit 1; }
}

build source LYRIC_NATIVE_PREBUILT=
cat "$work/source.txt"
grep -q '^hi tag, hi dog rex, hi a$' "$work/source.txt" || { echo "::error::the default method did not dispatch"; exit 1; }
grep -q '^tally 37$' "$work/source.txt" || { echo "::error::unexpected output from the source build"; exit 1; }
for mode in objects lto; do
  build "$mode" "LYRIC_NATIVE_PREBUILT=$mode"
  diff "$work/source.txt" "$work/$mode.txt" || { echo "::error::'$mode' output differs from the source build"; exit 1; }
  for lib in Np.Shared Np.A Np.B; do
    [ -f "$work/$mode.prebuilt/lib$lib.a" ] || { echo "::error::no archive for $lib"; exit 1; }
  done
done

echo "=== an archive defines only its own package ==="
for lib in Np.Shared Np.A Np.B; do
  if nm_defined "$work/objects.prebuilt/lib$lib.a" \
      | grep -E ' [A-Z] ' | awk '{print $NF}' | grep -vE "^((mv|mvf|mvensure)\.)?$lib\.|^(lyric_coro_|wire)" ; then
    echo "::error::lib$lib.a defines symbols of another package"
    exit 1
  fi
done

echo "=== the linkage table names the exports, hidden ones flagged ==="
"$lyric_bin" interface dump "$work/objects.prebuilt/Np.Shared.lyri" >"$work/dump.txt"
for row in 'pick(Int) => ::Np.Shared.pick.1 ' 'pick(Int,Int) => ::Np.Shared.pick.2 ' 'kindName() => ::Np.Shared.kindName.0 [c1] flags 1' \
  'Square.Shape.area/1 => ::Np.Shared.Square.Shape.area.1 ' '::__lyric_init/0 => ::Np.Shared.__lyric_init '; do
  grep -qF "$row" "$work/dump.txt" || { cat "$work/dump.txt"; echo "::error::linkage table lacks: $row"; exit 1; }
done

echo "=== the objects are reproducible ==="
cp -r "$work/objects.prebuilt" "$work/objects.first"
build objects LYRIC_NATIVE_PREBUILT=objects
for lib in Np.Shared Np.A Np.B; do
  cmp "$work/objects.first/lib$lib.a" "$work/objects.prebuilt/lib$lib.a" \
    || { echo "::error::lib$lib.a differs between two builds"; exit 1; }
done

echo "=== the library sources deleted: the program is built from the interfaces and archives ==="
prebuilt="$work/prebuilt-libs"
rm -rf "$prebuilt"
cp -r "$work/objects.prebuilt" "$prebuilt"
for lib in shared a b; do
  mv "$work/$lib/src" "$work/$lib/src.deleted"
done
build interface "LYRIC_NATIVE_PREBUILT=" "LYRIC_NATIVE_PREBUILT_DIR=$prebuilt"
diff "$work/source.txt" "$work/interface.txt" || { echo "::error::output differs when the libraries are consumed from their interfaces"; exit 1; }
for lib in shared a b; do
  mv "$work/$lib/src.deleted" "$work/$lib/src"
done

echo "=== --lto links the bitcode archives; it refuses a set without them or one from a newer LLVM (B0078) ==="
ltolibs="$work/lto-libs"
rm -rf "$ltolibs"
cp -r "$work/lto.prebuilt" "$ltolibs"
lto_build() { # library directory, log
  LYRIC_NATIVE_PREBUILT_DIR="$1" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --lto \
    -o "$work/lto.bin" >"$2" 2>&1
}
lto_build "$ltolibs" "$work/lto-flag.log" || { cat "$work/lto-flag.log"; echo "::error::--lto against bitcode archives failed"; exit 1; }
"$work/lto.bin" >"$work/lto-flag.txt" || { echo "::error::the --lto program exited with $?"; exit 1; }
diff "$work/source.txt" "$work/lto-flag.txt" || { echo "::error::--lto output differs"; exit 1; }
if lto_build "$prebuilt" "$work/lto-none.log"; then
  echo "::error::--lto against a set without bitcode was accepted"
  exit 1
fi
grep -q 'B0078.*without bitcode' "$work/lto-none.log" || { cat "$work/lto-none.log"; echo "::error::B0078 not reported"; exit 1; }
perl -pi -e 's/^llvm_major = .*/llvm_major = 999/' "$ltolibs/Np.Shared.native.toml"
if lto_build "$ltolibs" "$work/lto-new.log"; then
  echo "::error::bitcode from a newer LLVM was accepted"
  exit 1
fi
grep -q 'B0078.*newer than this clang' "$work/lto-new.log" || { cat "$work/lto-new.log"; echo "::error::B0078 not reported"; exit 1; }

echo "=== a dependency of prebuilt libraries built from source, matching what they were compiled against ==="
mixed="$work/mixed-libs"
rm -rf "$mixed"
cp -r "$prebuilt" "$mixed"
rm "$mixed"/Np.Shared.lyri "$mixed"/Np.Shared.native.toml "$mixed"/libNp.Shared.a
for lib in a b; do
  mv "$work/$lib/src" "$work/$lib/src.deleted"
done
build mixed "LYRIC_NATIVE_PREBUILT=" "LYRIC_NATIVE_PREBUILT_DIR=$mixed"
diff "$work/source.txt" "$work/mixed.txt" || { echo "::error::output differs when a dependency of prebuilt libraries is built from source"; exit 1; }

echo "=== the same, with the source changed since the libraries were built (B0068) ==="
cp "$work/shared/src/lib.l" "$work/shared.orig"
mixed_fails() { # what, grep pattern
  if LYRIC_NATIVE_PREBUILT_DIR="$mixed" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native -o "$work/mixed.bin" >"$work/mixed-drift.log" 2>&1; then
    echo "::error::$1 was accepted"
    exit 1
  fi
  grep -q "$2" "$work/mixed-drift.log" || { cat "$work/mixed-drift.log"; echo "::error::$1: B0068 not reported"; exit 1; }
}
perl -pi -e 's/^  side: Int$/  side: Int\n  tag: Int = 0/' "$work/shared/src/lib.l"
grep -q 'tag: Int = 0' "$work/shared/src/lib.l" || { echo "::error::the record edit did not apply"; exit 1; }
mixed_fails "a source dependency with a changed record" "B0068.*Np.Shared::Square.*has changed"
cp "$work/shared.orig" "$work/shared/src/lib.l"
perl -pi -e 's/^\Qpub func totalArea(first: in Shape, second: in Shape): Int {\E$/pub func totalArea(first: in Shape, second: in Shape, extra: in Int = 0): Int {/' "$work/shared/src/lib.l"
grep -q 'extra: in Int = 0' "$work/shared/src/lib.l" || { echo "::error::the signature edit did not apply"; exit 1; }
mixed_fails "a source dependency with a changed signature" "B0068.*Np.Shared::totalArea"
cp "$work/shared.orig" "$work/shared/src/lib.l"
for lib in a b; do
  mv "$work/$lib/src.deleted" "$work/$lib/src"
done

echo "=== a dependency that changed after a library was built is refused (B0068) ==="
cp "$work/shared/src/lib.l" "$work/shared.orig"
perl -pi -e 's/^  side: Int$/  side: Int\n  tag: Int = 0/' "$work/shared/src/lib.l"
build drifted LYRIC_NATIVE_PREBUILT=objects
drift="$work/drift-libs"
rm -rf "$drift"
cp -r "$prebuilt" "$drift"
for f in Np.Shared.lyri Np.Shared.native.toml libNp.Shared.a; do
  cp "$work/drifted.prebuilt/$f" "$drift/$f"
done
cp "$work/shared.orig" "$work/shared/src/lib.l"
for lib in shared a b; do
  mv "$work/$lib/src" "$work/$lib/src.deleted"
done
if LYRIC_NATIVE_PREBUILT_DIR="$drift" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native -o "$work/drift.bin" >"$work/drift.log" 2>&1; then
  echo "::error::a library built against another version of its dependency was accepted"
  exit 1
fi
for lib in shared a b; do
  mv "$work/$lib/src.deleted" "$work/$lib/src"
done
grep -q "B0068.*Np.Shared::Square.*has changed" "$work/drift.log" || { cat "$work/drift.log"; echo "::error::B0068 not reported"; exit 1; }

echo "=== AddressSanitizer, everything instrumented ==="
asan_rt="$work/asan-rt"
make -C lyric-rt BUILD="$asan_rt" CFLAGS="-O1 -g -std=c11 -Wall -Wextra -Werror -fPIC -fsanitize=address" "$asan_rt/lyric_rt.a" >/dev/null
build asan LYRIC_NATIVE_PREBUILT=objects LYRIC_NATIVE_PREBUILT_ASAN=1 "LYRIC_RT_PATH=$asan_rt/lyric_rt.a"
diff "$work/source.txt" "$work/asan.txt" || { echo "::error::AddressSanitizer output differs"; exit 1; }
for lib in Np.Shared Np.A Np.B; do
  nm_all "$work/asan.prebuilt/lib$lib.a" | grep __asan >/dev/null \
    || { echo "::error::lib$lib.a is not instrumented"; exit 1; }
done

echo "=== an interface with a generic method is refused (B0066) ==="
project gen Np.Gen
cat > "$work/gen/src/lib.l" <<'LYRIC'
package Np.Gen

pub interface Maker {
  func make[T](x: in T): T
}
LYRIC
project genapp Np.GenApp Np.Gen:gen
perl -pi -e 's|^"Np.GenApp" = "src/lib.l"|"Np.GenApp" = "src/main.l"|' "$work/genapp/lyric.toml"
cat > "$work/genapp/src/main.l" <<'LYRIC'
package Np.GenApp

import Np.Gen

func main(): Unit {
  ()
}
LYRIC
if LYRIC_NATIVE_PREBUILT=objects "$lyric_bin" build --manifest "$work/genapp/lyric.toml" --target native -o "$work/genapp.bin" >"$work/gen.log" 2>&1; then
  echo "::error::a prebuilt library with a generic interface method built"
  exit 1
fi
grep -q 'B0066.*Np.Gen.Maker' "$work/gen.log" || { cat "$work/gen.log"; echo "::error::B0066 not reported"; exit 1; }

echo "native-prebuilt-link-e2e: OK"
