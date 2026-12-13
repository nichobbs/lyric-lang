#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Ambiguous primitive-array overload fails loud on JVM (native lyric build --target jvm)" (it ran under `bash -e`).
set -e
set -euo pipefail
if [ ! -d .bootstrap/stage1 ] || [ ! -f .bootstrap/stage1/Lyric.Lyric.Cli.dll ]; then
  echo "::error::stage 1 bundle missing; skipping ambiguous-overload JVM negative test"
  exit 1
fi
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping ambiguous-overload JVM negative test"
  exit 1
fi
dir="$(mktemp -d)"
neg="$dir/ambig.l"
cat > "$neg" <<'LYRIC'
package Ambig
import Std.Core
extern type JString = "java.lang.String"
func main(): Int {
  val a: slice[Char] = ['h', 'i']
  val b: slice[Char] = ['b', 'y']
  val cond = true
  val chosen = if cond { a } else { b }
  val s = JString.new(chosen)
  println(s.toString())
  0
}
LYRIC
# The typed IR knows the element type of the `slice[Char]` argument, so it picks `String(char[])` where the AST lowering, whose erased
# slice carries no element type, could only fail loud (docs/70 phase 4b part 20, D1395).  The program must build and print "hi".
if ! "$lyric_bin" build --target jvm "$neg" -o "$dir/ambig.jar" > "$dir/ambig.out" 2>&1; then
  echo "::error::a slice[Char] argument of String's constructor did not build"; cat "$dir/ambig.out"; exit 1
fi
if [ "$(java -jar "$dir/ambig.jar" 2>/dev/null)" != "hi" ]; then
  echo "::error::the slice[Char] argument of String's constructor did not print hi"; java -jar "$dir/ambig.jar"; exit 1
fi
echo "OK: a slice[Char] argument selects String(char[]) from its element type and prints hi."
