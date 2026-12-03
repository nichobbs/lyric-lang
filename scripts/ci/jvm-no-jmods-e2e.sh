#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-no-jmods-e2e.sh -- `--target jvm` must work on a JDK that has no jmods.
#
#   bash scripts/ci/jvm-no-jmods-e2e.sh <lyric-binary>
#
# JDK 24 and later may be built without `jmods/` (JEP 493; Eclipse Temurin 25
# is), and `Jvm.AutoFfi` used to read JDK class metadata from the jmods alone:
# every JDK call of the standard library then failed to resolve (D1021).  It
# reads the runtime image `lib/modules` now.
#
# The script makes a JDK like that out of the one on JAVA_HOME (a directory of
# links to everything in it except `jmods`), points JAVA_HOME at it, and builds
# and runs a program on `--target jvm` that calls the JDK through `extern type`:
# a static method, `Thread.startVirtualThread` with a lambda, a constructor and
# instance methods.  When the JDK is 24 or later the program also calls
# `Math.powExact`, which is new in 24: it resolves only from that JDK's own
# metadata, not from the jmods of an older JDK that happens to sit under
# /usr/lib/jvm, so the run proves the image was read.
#
# Needs JAVA_HOME to name a JDK (the CI jobs that install one set it).
set -euo pipefail

lyric_bin="${1:?usage: jvm-no-jmods-e2e.sh <lyric-binary>}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
home="${JAVA_HOME:?JAVA_HOME must name the JDK to derive the jmods-free JDK from}"
[ -e "$home/lib/modules" ] || { echo "FAIL: $home has no lib/modules" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir "$work/jdk"
for entry in "$home"/*; do
  name="$(basename "$entry")"
  [ "$name" = "jmods" ] && continue
  ln -s "$entry" "$work/jdk/$name"
done
[ ! -e "$work/jdk/jmods" ] || { echo "FAIL: the derived JDK still has jmods" >&2; exit 1; }
[ -e "$work/jdk/lib/modules" ] || { echo "FAIL: the derived JDK lost lib/modules" >&2; exit 1; }

major="$(sed -n 's/^JAVA_VERSION="\([0-9]*\).*/\1/p' "$home/release" | head -n 1)"
major="${major:-0}"

mkdir "$work/app"
{
  cat <<'L'
package Main

import Std.Core

extern type JMath = "java.lang.Math"

extern type JThread = "java.lang.Thread"

extern type JStringBuilder = "java.lang.StringBuilder"

func main(): Int {
  val larger = JMath.max(3, 7)
  val worker = JThread.startVirtualThread({ -> () })
  worker.join()
  val sb = JStringBuilder.new()
  sb.append("no-jmods")
  println(sb.toString())
  println("max=" + larger.toString())
L
  if [ "$major" -ge 24 ]; then
    echo '  println("powExact=" + JMath.powExact(2, 10).toString())'
  fi
  cat <<'L'
  0
}
L
} > "$work/app/main.l"

echo "JDK $major without jmods: $work/jdk"
export JAVA_HOME="$work/jdk"
export PATH="$work/jdk/bin:$PATH"
cd "$work/app"
out="$("$lyric_bin" run --target jvm main.l 2>&1)" || { echo "$out" >&2; echo "FAIL: the build or run failed on a JDK without jmods" >&2; exit 1; }
echo "$out"

for expected in "no-jmods" "max=7"; do
  grep -qx "$expected" <<<"$out" || { echo "FAIL: the output lacks '$expected'" >&2; exit 1; }
done
if [ "$major" -ge 24 ]; then
  grep -qx "powExact=1024" <<<"$out" || { echo "FAIL: Math.powExact (JDK $major only) did not resolve from the runtime image" >&2; exit 1; }
fi
echo "jvm-no-jmods-e2e: ok"
