#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Genuine primitive-array argument rejected for an Object[]-only overload on JVM (native lyric build --target jvm)" (it ran under `bash -e`).
set -e
set -euo pipefail
if [ ! -d .bootstrap/stage1 ] || [ ! -f .bootstrap/stage1/Lyric.Lyric.Cli.dll ]; then
  echo "::error::stage 1 bundle missing; skipping genuine-primitive-array JVM negative test"
  exit 1
fi
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping genuine-primitive-array JVM negative test"
  exit 1
fi
dir="$(mktemp -d)"
neg="$dir/genuine_prim_array.l"
cat > "$neg" <<'LYRIC'
package GenuinePrimArray
import Std.Core
import Std.Collections
extern type JArrays = "java.util.Arrays"
func main(): Int {
  val src: slice[Int] = [1, 2, 3]
  val grown = JArrays.copyOf(src, 5)
  val xs = JArrays.asList(grown)
  println("size=" + xs.size().toString())
  0
}
LYRIC
# The typed IR calls `Arrays.copyOf(int[], int)` and boxes its `int[]` result into the `Object[]` that `Arrays.asList` takes, where the
# AST lowering passed the `int[]` itself and had to be refused (docs/70 phase 4b part 20, D1395).  The program must build and print size=5.
if ! "$lyric_bin" build --target jvm "$neg" -o "$dir/genuine_prim_array.jar" > "$dir/genuine_prim_array.out" 2>&1; then
  echo "::error::a primitive-array result passed to an Object[] overload did not build"; cat "$dir/genuine_prim_array.out"; exit 1
fi
if [ "$(java -jar "$dir/genuine_prim_array.jar" 2>/dev/null)" != "size=5" ]; then
  echo "::error::a primitive-array result passed to an Object[] overload did not print size=5"; java -jar "$dir/genuine_prim_array.jar"; exit 1
fi
echo "OK: a primitive-array result is boxed into the Object[] an Object[]-only overload takes."
