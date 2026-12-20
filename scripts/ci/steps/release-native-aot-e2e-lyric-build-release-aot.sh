#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Release Native AOT e2e (lyric build --release --aot)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping release e2e"
  exit 1
fi
bin_abs="$(pwd)/$lyric_bin"
work="$(mktemp -d)"
cat > "$work/hello.l" <<'LYR'
package Hello
import Std.Core
import Std.Console as Console
import Std.Collections
pub func main(): Int {
  val xs: List[Int] = newList()
  xs.add(40); xs.add(2)
  Console.println("native release: " + toString(xs[0] + xs[1]))
  0
}
LYR
"$bin_abs" build --release --aot "$work/hello.l"
test -x "$work/hello" || { echo "expected native binary $work/hello"; exit 1; }
out="$("$work/hello")"
echo "binary output: $out"
[ "$out" = "native release: 42" ] || { echo "unexpected output: $out"; exit 1; }
# A --rid naming a platform other than the host is rejected up front
# on the JVM target (native-image cannot cross-compile) -- asserted
# here because it needs no GraalVM install.
if "$bin_abs" build --release --aot --target jvm "$work/hello.l" --rid osx-arm64 \
     >"$work/xcompile.out" 2>&1; then
  echo "expected non-zero exit for --release --aot --target jvm --rid osx-arm64"; exit 1
fi
grep -q "cannot cross-compile" "$work/xcompile.out" || {
  echo "expected a cross-compile diagnostic"; cat "$work/xcompile.out"; exit 1; }
echo "Release Native AOT e2e passed"
