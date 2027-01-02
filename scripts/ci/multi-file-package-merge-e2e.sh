#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# multi-file-package-merge-e2e.sh: a package of several files builds from its
# files' own parses (#8234, docs/19).  Through the real CLI, on each target:
#   - a package whose files carry leading comments, `//!` docs, file-level
#     annotations (one per file, one shared, two on a line), a block comment
#     in the header, an import with a trailing comment, and a file of
#     comments only, builds and runs;
#   - declarations a header block comment hides stay hidden, even when the
#     comment's delimiters share lines with annotations (`trick_hid2`);
#   - a file that declares another package is B0013, against its own path
#     and line;
#   - a file whose header does not parse (`otherpkg`) is reported against its
#     own path, with B0013 for the other package its tokens name;
#   - a file with no `package` declaration is P0020, against its own path;
#   - files that disagree on the verification level are B0014;
#   - a file-level `@cfg(target = ...)` keeps each target's own file only;
#   - an import alias two files bind to different packages is each file's own (#8690);
#   - imports are per file (docs/70 §4.1): a name only a sibling file
#     imports is T0219 naming the sibling and the import to add, and a bare
#     name or rename two files import from different packages is each
#     file's own (#8690);
#   - a package of one file that declares another package is B0013;
#   - a sub-package whose directory is inside its parent's builds as its own
#     package, and a plain subdirectory's files stay in the parent;
#   - a single file built beside a manifest is named by its real `package`
#     declaration (one behind a block comment, one on a one-line header).
#
#   bash scripts/ci/multi-file-package-merge-e2e.sh [dotnet] [jvm] [native]
# LYRIC_BIN overrides the binary (default: the AOT build for BUILD_CONFIG).
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin" >&2
  exit 1
fi
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=(dotnet jvm)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail=0

# project <name>: a fresh project whose one package, `Mf`, is `src/`.
project() {
  local dir="$work/$1"
  rm -rf "$dir"
  mkdir -p "$dir/src"
  cat > "$dir/lyric.toml" <<'TOML'
[package]
name = "Mf"
version = "0.1.0"

[project]
name = "Mf"
output = "single"
output_assembly = "Mf.dll"

[project.packages]
"Mf" = "src"
TOML
  echo "$dir"
}

out_path() {
  case "$1" in
    dotnet) echo "out/Mf.dll" ;;
    jvm) echo "out/Mf.jar" ;;
    native) echo "out/mf" ;;
  esac
}

# runs <label> <dir> <target> <expected stdout>
runs() {
  local label="$1" dir="$2" target="$3" want="$4" got rc=0
  (cd "$dir" && "$lyric_bin" build --manifest lyric.toml --target "$target" -o "$(out_path "$target")") > "$work/log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL [$target] $label: the build failed"; cat "$work/log"; fail=1; return
  fi
  rc=0
  got="$(cd "$dir" && "$lyric_bin" run --manifest lyric.toml --target "$target" 2>"$work/err")" || rc=$?
  got="$(printf '%s\n' "$got" | grep -v '^built ' || true)"
  if [ "$rc" -ne 0 ] || [ "$got" != "$want" ]; then
    echo "FAIL [$target] $label: expected '$want', got '$got' (exit $rc)"; cat "$work/err"; fail=1; return
  fi
  echo "PASS [$target] $label"
}

# runs_file <label> <dir> <file> <target> <expected stdout>: a single-file
# `lyric run` from inside <dir> (which may hold a lyric.toml).
runs_file() {
  local label="$1" dir="$2" file="$3" target="$4" want="$5" got rc=0
  got="$(cd "$dir" && "$lyric_bin" run "$file" --target "$target" 2>"$work/err")" || rc=$?
  got="$(printf '%s\n' "$got" | grep -v '^built ' || true)"
  if [ "$rc" -ne 0 ] || [ "$got" != "$want" ]; then
    echo "FAIL [$target] $label: expected '$want', got '$got' (exit $rc)"; cat "$work/err"; fail=1; return
  fi
  echo "PASS [$target] $label"
}

# rejected <label> <dir> <target> <regex the output must match>...
rejected() {
  local label="$1" dir="$2" target="$3" rc=0
  shift 3
  (cd "$dir" && "$lyric_bin" build --manifest lyric.toml --target "$target" -o "$(out_path "$target")") > "$work/log" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "FAIL [$target] $label: the build succeeded"; cat "$work/log"; fail=1; return
  fi
  local pat
  for pat in "$@"; do
    if ! grep -Eq -- "$pat" "$work/log"; then
      echo "FAIL [$target] $label: no line matches '$pat'"; cat "$work/log"; fail=1; return
    fi
  done
  echo "PASS [$target] $label"
}

for target in "${targets[@]}"; do
  # A well-formed package of several files, with every kind of header.
  d="$(project shapes)"
  cat > "$d/src/a_main.l" <<'EOF'
// Copyright line before the docs.
//! The package's entry file.
@runtime_checked
package Mf

import Std.Core // the prelude, spelled out
import Std.String as Str

func main(): Unit {
  println(Str.toUpper(greeting()) + " " + toString(answer()) + " " + toString(counted()))
}
EOF
  cat > "$d/src/b_values.l" <<'EOF'
/* A block comment before the package line:
package Wrong
import Not.A.Package
@proof_required
*/
@runtime_checked @io
package Mf

/* and one between the header and the items */
pub func greeting(): String {
  "hello"
}

pub func answer(): Int {
  42
}
EOF
  cat > "$d/src/c_more.l" <<'EOF'
//! Another file, with no annotation of its own.
package Mf

import Std.String as Str
import Std.Collections

pub func counted(): Int {
  val xs: List[String] = newList()
  xs.add(Str.toLower("A"))
  xs.count
}
EOF
  cat > "$d/src/d_notes.l" <<'EOF'
// A file of comments only adds nothing to the package.
/* not even
   this */
EOF
  runs "every header shape merges" "$d" "$target" "HELLO 42 1"

  # trick_hid2's comment: the declarations between the two annotation lines
  # are commented out, so `pick` is b's alone.
  d="$(project hidden)"
  cat > "$d/src/a_main.l" <<'EOF'
@runtime_checked
package Mf

func main(): Unit {
  println(toString(pick()))
}
EOF
  cat > "$d/src/b_pick.l" <<'EOF'
@runtime_checked /*
pub func pick(): Int {
  2
}
@runtime_checked */
package Mf

pub func pick(): Int {
  1
}
EOF
  runs "a header block comment hides what it holds" "$d" "$target" "1"

  # trick_hid2 as reported: the files also disagree on the verification level.
  d="$(project trick)"
  cp "$d/../hidden/src/a_main.l" "$d/src/a_main.l"
  sed -i 's/^@runtime_checked$/@proof_required/' "$d/src/a_main.l"
  cp "$d/../hidden/src/b_pick.l" "$d/src/b_pick.l"
  rejected "files disagreeing on the verification level" "$d" "$target" \
    "src/b_pick\.l: error\[B0014\] 1:1: this file is @runtime_checked, but .*a_main\.l:1 is @proof_required"

  # A file that declares another package.
  d="$(project otherpkg)"
  printf 'package Mf\n\nfunc main(): Unit {\n  println("x")\n}\n' > "$d/src/a_main.l"
  printf '//! Lost.\n\npackage Elsewhere\n\npub func f(): Int {\n  1\n}\n' > "$d/src/b_other.l"
  rejected "a file of another package" "$d" "$target" \
    "src/b_other\.l: error\[B0013\] 3:9: this file declares package Elsewhere, but it is a file of package Mf"

  # otherpkg as reported: a broken annotation before another package line.
  d="$(project broken)"
  printf '@proof_required\npackage Mf\n\nfunc main(): Unit {\n  println("x")\n}\n' > "$d/src/a_main.l"
  printf '@runtime_checked(((\npackage Elsewhere\n\npub func f(): Int {\n  1\n}\n' > "$d/src/b_other.l"
  rejected "a file whose header does not parse" "$d" "$target" "src/b_other\.l: error\[P[0-9]{4}\] " \
    "src/b_other\.l: error\[B0013\] 2:9: this file declares package Elsewhere"

  # A file with no package declaration.
  d="$(project headerless)"
  printf 'package Mf\n\nfunc main(): Unit {\n  println("x")\n}\n' > "$d/src/a_main.l"
  printf '// helpers\npub func f(): Int {\n  1\n}\n' > "$d/src/b_bare.l"
  rejected "a file with no package declaration" "$d" "$target" "src/b_bare\.l: error\[P0020\] 2:1: "

  # One file per target, chosen by a file-level `@cfg(target = ...)`.
  d="$(project targets)"
  printf 'package Mf\n\nfunc main(): Unit {\n  println(toString(which()))\n}\n' > "$d/src/a_main.l"
  printf '@cfg(target = "dotnet")\npackage Mf\n\nfunc which(): Int {\n  1\n}\n' > "$d/src/b_dotnet.l"
  printf '@cfg(target = "jvm")\npackage Mf\n\nfunc which(): Int {\n  2\n}\n' > "$d/src/c_jvm.l"
  printf '@cfg(target = "native")\npackage Mf\n\nfunc which(): Int {\n  3\n}\n' > "$d/src/d_native.l"
  case "$target" in dotnet) want=1 ;; jvm) want=2 ;; native) want=3 ;; esac
  runs "a file-level @cfg(target) picks the target's file" "$d" "$target" "$want"

  # One alias, two packages: each file's `X` is its own import (#8690).
  d="$(project alias)"
  printf 'package Mf\nimport Std.String as X\n\nfunc main(): Unit {\n  println(X.toUpper("x") + toString(other()))\n}\n' > "$d/src/a_main.l"
  printf 'package Mf\nimport Std.Math as X\n\npub func other(): Int {\n  X.absInt(-3)\n}\n' > "$d/src/b_other.l"
  runs "an alias bound to two packages" "$d" "$target" "X3"

  # The same alias in type, constructor, pattern, call and contract positions,
  # bound to Std.Core in one file and to Std.String in the other.
  d="$(project alias2)"
  printf 'package Mf\nimport Std.Core as X\nimport Std.String\n\nfunc pick(n: in Int): X.Option[Int]\n  requires: n >= 0\n{\n  if n > 2 { X.Some(value = n) } else { X.None }\n}\n\nfunc main(): Unit {\n  val r = match pick(5) {\n    case X.Some(v) -> v\n    case X.None -> 0\n  }\n  println(toString(r) + toString(count()))\n}\n' > "$d/src/a_main.l"
  printf 'package Mf\nimport Std.String as X\n\npub func count(): Int {\n  X.length("ab")\n}\n' > "$d/src/b_other.l"
  runs "an alias bound to two packages in every position" "$d" "$target" "52"

  # Two files import the same bare name from different packages
  # (Std.String.join and Std.Path.join): each call is its own file's (#8690).
  d="$(project samename)"
  printf 'package Mf\nimport Std.String\n\nfunc main(): Unit {\n  val parts: slice[String] = ["x", "y"]\n  println(join(",", parts) + " " + joined())\n}\n' > "$d/src/a_main.l"
  printf 'package Mf\nimport Std.Path\n\npub func joined(): String {\n  join("a", "b")\n}\n' > "$d/src/b_path.l"
  case "$target" in native | dotnet | jvm) want="x,y a/b" ;; esac
  runs "a name two files import from different packages" "$d" "$target" "$want"

  # A rename in one file may reuse a name a sibling file imports (#8690).
  d="$(project rename)"
  printf 'package Mf\nimport Std.Math.{absInt as join}\n\nfunc main(): Unit {\n  println(toString(join(-3)) + " " + joined())\n}\n' > "$d/src/a_main.l"
  printf 'package Mf\nimport Std.Path\n\npub func joined(): String {\n  join("a", "b")\n}\n' > "$d/src/b_path.l"
  runs "a rename that a sibling file imports as itself" "$d" "$target" "3 a/b"

  # A name only a sibling file imports is T0219 naming the sibling and the
  # import to add.
  d="$(project sibling)"
  printf 'package Mf\nimport Std.String as Str\n\nfunc main(): Unit {\n  println(Str.toUpper(low()))\n}\n' > "$d/src/a_main.l"
  printf 'package Mf\n\nfunc low(): String {\n  Str.toLower("Hi")\n}\n' > "$d/src/b_low.l"
  rejected "a name only a sibling file imports" "$d" "$target" \
    'src/b_low\.l: error\[T0219\] 4:3: .*only `import Std\.String as Str` in .*src/a_main\.l makes it visible, and a file.s imports are its own: add `import Std\.String as Str` to this file'

  # A package of one file that declares another package.
  d="$(project single)"
  printf 'package Elsewhere\n\nfunc main(): Unit {\n  println("x")\n}\n' > "$d/src/a_main.l"
  rejected "a one-file package declaring another package" "$d" "$target" \
    "src/a_main\.l: error\[B0013\] 1:9: this file declares package Elsewhere, but it is a file of package Mf"

  # A sub-package nested in its parent's directory is its own entry; a plain
  # subdirectory's files belong to the parent.
  d="$(project subpkg)"
  cat > "$d/lyric.toml" <<'TOML'
[package]
name = "Acc"
version = "0.1.0"

[project]
name = "Acc"
output = "single"
output_assembly = "Mf.dll"

[project.packages]
"Account" = "src/account"
"Account.Internal" = "src/account/internal"
TOML
  mkdir -p "$d/src/account/internal" "$d/src/account/more"
  printf 'package Account\nimport Account.Internal\n\nfunc main(): Unit {\n  println(toString(Account.Internal.k() + two()))\n}\n' > "$d/src/account/a.l"
  printf 'package Account\n\npub func two(): Int {\n  2\n}\n' > "$d/src/account/more/b.l"
  printf 'package Account.Internal\n\npub func k(): Int {\n  9\n}\n' > "$d/src/account/internal/k.l"
  runs "a sub-package nested in its parent's directory" "$d" "$target" "11"

  # `call.caller` (D1720) is the position of the direct call, in the file that writes it.
  d="$(project caller)"
  cat > "$d/src/a_main.l" <<'EOF'
package Mf

import Std.Core

func main(): Unit {
  println(whereFrom())
  println(whereFrom())
  val f: () -> String = whereFrom
  println(f())
}
EOF
  cat > "$d/src/b_woven.l" <<'EOF'
package Mf

import Std.Core

aspect Where {
  matches: name in { whereFrom }
  around(args) -> ret {
    ret = match call.caller {
      case Some(at) -> at.file + ":" + toString(at.line)
      case None -> proceed(args)
    }
  }
}

func whereFrom(): String {
  "no caller"
}
EOF
  runs "call.caller is the direct call's position" "$d" "$target" $'a_main.l:6\na_main.l:7\nno caller'

  # Single files beside a manifest that contributes features: each is named
  # by its real package declaration.
  d="$work/beside"
  rm -rf "$d"; mkdir -p "$d"
  printf '[package]\nname = "Beside"\nversion = "0.1.0"\n\n[features]\ndefault = []\nextra = []\n' > "$d/lyric.toml"
  printf '/*\npackage Old\n*/\npackage Mf\nfunc main(): Unit {\n  println("ok")\n}\n' > "$d/a.l"
  printf 'package Mf; func main(): Unit { println("ok2") }\n' > "$d/b.l"
  runs_file "a single file whose header comment names another package" "$d" a.l "$target" "ok"
  runs_file "a single file with a one-line header" "$d" b.l "$target" "ok2"
done

if [ "$fail" -ne 0 ]; then
  exit 1
fi
