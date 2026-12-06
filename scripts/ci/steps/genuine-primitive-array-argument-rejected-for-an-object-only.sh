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
if "$lyric_bin" build --target jvm "$neg" -o "$dir/genuine_prim_array.jar" > "$dir/genuine_prim_array.out" 2>&1; then
  echo "::error::a genuine int[] argument (Arrays.copyOf's real return type) compiled against Arrays.asList's Object[]-only overload with no coercion — scoreParamMatch's reverse-compatibility arm fired for a non-narrowed argument"; cat "$dir/genuine_prim_array.out"; exit 1
fi
if ! grep -qi "no matching static overload" "$dir/genuine_prim_array.out"; then
  echo "::error::genuine int[] argument against an Object[]-only overload failed without the expected diagnostic"; cat "$dir/genuine_prim_array.out"; exit 1
fi
echo "OK: a genuine primitive-array argument correctly fails loud against an Object[]-only overload instead of silently miscompiling."
