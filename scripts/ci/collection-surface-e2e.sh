#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# collection-surface-e2e.sh — every member the checker lists for List, Map and
# Set (T0113's `stdCollectionSurface`) builds and runs on every target that
# supports the type, with the same output (#8930, #8985).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/collection-surface-e2e.sh [target...]
#
# The member lists are not copied here: each is read from the checker's own
# T0113 message for a member that does not exist, so a member the checker
# starts to accept must get a snippet below (this script fails until it has
# one) and must lower on every backend.  Default targets: dotnet jvm native;
# `Set` has no native lowering and is checked on dotnet and the JVM only.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run collection-surface e2e" >&2
  exit 1
fi
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm native)
fi

python3 - "$lyric_bin" "$work" "${targets[@]}" <<'PY'
import re, subprocess, sys, os

lyric, work, *targets = sys.argv[1:]

# One snippet per member, in an order that keeps the state each one reads.  A
# member the checker lists with no snippet here fails the script.
SNIPPETS = {
    "List": ("val xs: List[Int] = newList()\n  xs.add(3)\n  xs.add(4)\n  xs.add(3)", [
        ("count", 'println("count=" + toString(xs.count))'),
        ("contains", 'println("contains=" + toString(xs.contains(4)))'),
        ("indexOf", 'println("indexOf=" + toString(xs.indexOf(4)))'),
        ("lastIndexOf", 'println("lastIndexOf=" + toString(xs.lastIndexOf(3)))'),
        ("toArray", 'println("toArray=" + toString(xs.toArray().length))'),
        ("toList", 'println("toList=" + toString(xs.toList().count))'),
        ("set", 'xs.set(1, 9)\n  println("set=" + toString(xs[1]))'),
        ("remove", 'println("remove=" + toString(xs.remove(3)))'),
        ("removeAt", 'xs.removeAt(0)\n  println("removeAt=" + toString(xs.count))'),
        ("clear", 'xs.clear()\n  println("clear=" + toString(xs.count))'),
    ], ["dotnet", "jvm", "native"]),
    "Map": ('val m: Map[String, Int] = newMap()\n  m.add("a", 1)', [
        ("count", 'println("count=" + toString(m.count))'),
        ("containsKey", 'println("containsKey=" + toString(m.containsKey("a")))'),
        ("containsValue", 'println("containsValue=" + toString(m.containsValue(1)))'),
        ("set", 'm.set("b", 2)\n  println("set=" + toString(m.count))'),
        ("remove", 'println("remove=" + toString(m.remove("a")))'),
        ("clear", 'm.clear()\n  println("clear=" + toString(m.count))'),
    ], ["dotnet", "jvm", "native"]),
    "Set": ("val s: Set[Int] = newSet()\n  s.add(1)\n  s.add(2)", [
        ("count", 'println("count=" + toString(s.count))'),
        ("contains", 'println("contains=" + toString(s.contains(1)))'),
        ("remove", 'println("remove=" + toString(s.remove(1)))'),
        ("clear", 's.clear()\n  println("clear=" + toString(s.count))'),
    ], ["dotnet", "jvm"]),
}
BOGUS = {
    "List": "val xs: List[Int] = newList()\n  val a = xs.__no_such_member",
    "Map": 'val xs: Map[String, Int] = newMap()\n  val a = xs.__no_such_member',
    "Set": "val xs: Set[Int] = newSet()\n  val a = xs.__no_such_member",
}
HEAD = "package P\n\nimport Std.Core\nimport Std.Collections\n\nfunc main(): Int {\n  "
failed = False

def run(args, cwd=None):
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True)

for kind in ("List", "Map", "Set"):
    # The checker's own list of members, from its T0113 message.
    src = os.path.join(work, f"{kind.lower()}_bogus.l")
    open(src, "w").write(HEAD + BOGUS[kind] + "\n  0\n}\n")
    r = run([lyric, "build", src, "-o", os.path.join(work, "bogus.dll")])
    m = re.search(r"has only the members ([^\n]*)", r.stdout + r.stderr)
    if not m:
        print(f"::error::{kind}: the checker did not report its member list:\n{r.stdout}{r.stderr}", file=sys.stderr)
        failed = True
        continue
    listed = [x.strip().lstrip(".") for x in m.group(1).split(",")]
    prelude, snippets, kind_targets = SNIPPETS[kind]
    known = {name for name, _ in snippets} | {"add"}
    for name in listed:
        if name not in known:
            print(f"::error::{kind}.{name} is accepted by the checker but has no snippet in collection-surface-e2e.sh", file=sys.stderr)
            failed = True
    body = [code for name, code in snippets if name in listed]
    prog = HEAD + prelude + "\n  " + "\n  ".join(body) + "\n  0\n}\n"
    path = os.path.join(work, f"{kind.lower()}_surface.l")
    open(path, "w").write(prog)
    outputs = {}
    for target in [t for t in targets if t in kind_targets]:
        r = run([lyric, "run", "--target", target, path])
        out = "\n".join(l for l in r.stdout.splitlines() if "=" in l and not l.startswith(("built", "warning")))
        if r.returncode != 0:
            print(f"::error::{kind} members on --target {target} did not build and run:\n{r.stdout}{r.stderr}", file=sys.stderr)
            failed = True
            continue
        outputs[target] = out
        print(f"ok   {kind} on {target}: {len(body)} members")
    if len(set(outputs.values())) > 1:
        print(f"::error::{kind} members print different output per target: {outputs}", file=sys.stderr)
        failed = True
sys.exit(1 if failed else 0)
PY
