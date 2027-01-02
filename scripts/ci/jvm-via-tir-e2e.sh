#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-via-tir-e2e.sh - `lyric build --target jvm --via-tir` end to end
# (docs/70 phase 4b, D930, D1438): the typed IR is the JVM's only lowering, so
# every function of a fixture is lowered from TIR and a function it does not
# lower is a build error (J0010).
#
# Builds each fixture of scripts/ci/jvm-via-tir/ with --via-tir, runs it under
# `java`, requires the output the program is specified to print, and requires
# the build's census to report every function lowered from TIR.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/jvm-via-tir-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

# These scripts read the census a build prints on stderr, so a job that collects the census in files
# (LYRIC_JVM_TIR_CENSUS_FILE, D1122) does not apply to them; every build below names its own path with a flag.
unset LYRIC_JVM_TIR_CENSUS_FILE LYRIC_JVM_TIR_REPORT LYRIC_JVM_VIA_TIR_TRACE

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

lyric_bin="${LYRIC_BIN:-./bin/lyric}"
work="$(mktemp -d "${TMPDIR:-/tmp}/jvm-via-tir.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# build_reporting <stderr-file> <lyric build arguments...>: runs `lyric build` with stderr in <stderr-file> (the census) and stdout beside it.  A build that fails prints both and ends the run, so a compiler crash is not a silent exit 1.
build_reporting() {
  local log="$1"
  shift
  local rc=0
  "$lyric_bin" build "$@" 2> "$log" > "$log.stdout" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "::error::lyric build failed (exit $rc): $*"
    cat "$log.stdout" "$log"
    exit 1
  fi
}

# check_fixture <name> <expected census line> <expected output (printf format)>
check_fixture() {
  local name="$1" census="$2" expected="$3"
  local src="scripts/ci/jvm-via-tir/$name.l"
  build_reporting "$work/$name.census.txt" --target jvm --via-tir "$src" -o "$work/$name.tir.jar"
  cat "$work/$name.census.txt"
  java -jar "$work/$name.tir.jar" > "$work/$name.tir.out"
  grep -q "^jvm via-TIR: $census functions lowered from TIR" "$work/$name.census.txt" || {
    echo "::error::$name: expected the census '$census functions lowered from TIR'"
    exit 1
  }
  if grep -q '^  fallback:' "$work/$name.census.txt"; then
    echo "::error::$name has a TIR fallback"
    exit 1
  fi
  # The output the program is specified to print.
  printf "$expected" | diff -u - "$work/$name.tir.out"
  echo "$name: output as specified"
}

# check_tir_output <name> <expected census line> <expected output (printf format)>
# For a program whose output is checked only against what it is specified to print: the via-TIR build is run, lowers every function, and prints it.
check_tir_output() {
  local name="$1" census="$2" expected="$3"
  local src="scripts/ci/jvm-via-tir/$name.l"
  build_reporting "$work/$name.census.txt" --target jvm --via-tir "$src" -o "$work/$name.tir.jar"
  cat "$work/$name.census.txt"
  grep -q "^jvm via-TIR: $census functions lowered from TIR" "$work/$name.census.txt" || {
    echo "::error::$name: expected the census '$census functions lowered from TIR'"
    exit 1
  }
  if grep -q '^  fallback:' "$work/$name.census.txt"; then
    echo "::error::$name has a TIR fallback"
    exit 1
  fi
  java -jar "$work/$name.tir.jar" > "$work/$name.tir.out"
  printf "$expected" | diff -u - "$work/$name.tir.out"
  echo "$name: built from TIR, output as specified"
}


# Scalar functions (docs/70 phase 4b, D932): arithmetic, comparisons, `if`, `match`, loops, calls.
check_fixture scalars "12 of 12" '10\n20\n500\n0\n10\n7\n20\n5\nfalse\n6000000000\n6\n6\n3628800\n35\n15\n4\n'
# Strings (D933): literals, `+`, comparison, `length`, `toString`, `println`.
check_fixture strings "9 of 9" 'Hello, world\nabab\nneg\nzero\npos:7\n01234\nfallback\nfirst\nshort\nabcd!\ntrue\nfalse\n4,3,1,\n'
# Interpolation, `match` on strings, `toString` of Bool, Char and Long, ordering (D933).
check_fixture text "5 of 5" 'n=7 s=q!\n2\n0\nok=true c=x big=9000000000\n-1\n0\n1\n'
# Records (D934): construction, field reads, nested records, `.copy`, assignment to a `var` field.
check_fixture records "8 of 8" '7\n17\nhi ann\n42\n14\n10\n'
# Unions (D935): cases with and without payloads, `match` with bindings and guards, an erased generic payload.
check_fixture unions "8 of 8" '12\n12\n9\n0\ncircle\nwide\nrect\nn\nempty\n5\n7\nhas x\nnone\n'
# The unions of another package (D936): `Option` and `Result` of Std.Core.
check_fixture xpkg "6 of 6" '5\n0\nok 3\nerr neg\nann\nnobody\n'
# Record patterns, destructuring `val`, `?` on Result and Option (D937).
check_fixture patterns "9 of 9" '7\n300\n7\nR4\nleaf!\nleaf2\n42\nok 3\nerr odd\nerr odd\n5\n-1\n'
# `try`/`catch`, uninitialised `var`, line markers (D938).
check_fixture control "6 of 6" '5\n-1\nfine\ncaught\n23\nfine\nboom 7\n4\n9\n'
# Unsigned arithmetic and module-level vals (D940).
check_fixture numeric "10 of 10" '105\nhi ann\ntrue\nfalse\n1333333333\n3\n18446744073709551615\ntrue\n4000000000\n-2147483648\n-9223372036854775808\n'
# `async func` and `await` as the synchronous methods the JVM has (D942).
check_fixture asyncs "6 of 6" '42\nhello ann!\n48\n'
# An async function bound to a local and awaited through it, with parameters, a `Unit` result, an implicit await and a generic instance (D1410, #10034).
check_tir_output async_func_values "8 of 8" '8\n12\n7\na\nunit value\n'
# Enums (D944).
check_fixture enums "5 of 5" '10\n20\n10\ntrue\nfalse\nfalse\ntrue\n'
# Record-body methods (D945): instance methods with `this` in slot 0, calls through `invokevirtual`, a method that mutates a `var` field.
check_fixture methods "7 of 7" '7\n21\n21\n10\n110\n'
# `impl` members and interface calls (D946): impl members as instance methods, `invokeinterface`, an upcast to an interface.
check_fixture impls "6 of 6" '12\n37\n22\n50\n'
# A `Unit` value in an erased slot (D946): `Ok(())`.
check_fixture unitok "4 of 4" 'ok\nbad\n'
# Generic functions (D947): `Tir.Mono` under the JVM policy instantiates them; the instances are lowered from TIR.
check_fixture generics "6 of 6" '3\n4\nb\n7\ndone\n'
# `String` methods and integer bit operations (D948).
check_fixture builtins "7 of 7" 'HELLO|hello  |  Hello\nononana\ncse\n108748\n23\n44\n200\n'
# `List` values (D949): `newList`, `add`, `set`, `removeAt`, `contains`, `count`, indexing, assignment to an index, `for`.
check_fixture lists "9 of 9" '5\n20\n0\n99\n20\na,bc,\nx\n12\n'
# A `for` with a destructuring pattern: the element is stored once and the pattern binds its names from it (D1223).
check_fixture forpattern "5 of 5" '14\n21\na1b2\n3\n'
# A `List` with a reserved capacity and `clear` (D1052).
check_fixture listcap "3 of 3" '4\n4\n0\n0\n'
# `Map` values (D981): `newMap`, `add`, `containsKey`, `remove`, `count`, indexing and assignment to an index.
check_fixture maps "5 of 5" '3\n10\n30\n-1\n2001\nseveneight\n'
# A bare call a sibling method shadows (#9577, D959): the checker records the method, so it lowers from TIR.
check_fixture shadows "6 of 6" '2\n1\n205\n'
# Once the fixture of what stays on the AST path (D949, D981): its last fallback, the `Twin.dup` impl method with `Self` in its descriptor,
# lowers since D1221, so all of it lowers from TIR now.
check_fixture collfallbacks "17 of 17" '11\n2\n-1\n23\n42\n42\nx3\n4\n200\nhigh\n12\n1\n1\n'
# An aggregate built in a generic body from a parameter-typed value at `array[2, Int]` owns a copy (#9760, D1215).
check_fixture arrayagg "9 of 9" '1\n1\n1\n1\n'
# Compound assignment to a `List` element and `indexOf`/`lastIndexOf` (D1115).
check_fixture listops "9 of 9" '36\n2\n-1\n2\nab!c\n2.5\n5000000017\n223\n'
# Host calls taking and returning a `byte[]` (D1116).
check_fixture hostbytes "6 of 6" '4501\n4\n3468\n4\n2\n'
# Host arrays of scalars, strings and host classes, and a host `Object` result unboxed to a scalar (D1127).
check_fixture hostarrays "11 of 11" '[3, 1, 2]\n[10, 20]\n5\n[3, 1, 2, 0, 0]\nhéllo\n3\n3\nc\ntrue\nfalse\ntrue\n24\n9000000000\n'
# Numeric conversion methods, the Option-returning string search, and slice/array conversions (D1129).
check_fixture builtinconv "5 of 5" '10\n1142\n11\n2\n'
# An array indexed by a Long, Byte, UInt or ULong, range checked before it is narrowed (D1129).
check_fixture wideindex "7 of 7" '30\n20\n10\n20\n75\ncaught\ncaught\n'
# A spawn capturing an array (the task gets a copy), a Unit in a collection, a method returning Self (D1129).
check_fixture lowerings "8 of 8" '6\n6\n2\n9\n'
# A Byte widened to Long and ULong, Byte wrapping arithmetic, hashCode, Float.toChar, compound assignment to Byte elements (D1130).
check_fixture hostmisc "8 of 8" '201\n201\n4240196\n3119\nA\n253060050\n255150\n'
# A C function bound with `extern func`, pointers as longs, C memory and callbacks (D1131).
check_fixture cbinding "2 of 2" '42\n'
# toString of a host object, compound assignment to a String array element and a generic field (D1132).
check_fixture hostiter "4 of 4" 'a/b\na!b?\n10000000014\n'
# A wire's generated factory: `bootstrap(provided...)` and the accessor of an exposed binding (D1132).
check_fixture wires "3 of 3" 'LOG\nDEBUG\n'
grep -q '^  wires lowered from TIR: 1' "$work/wires.census.txt" || {
  echo "::error::wires: the wire's binding initialisers were not lowered from TIR"
  exit 1
}
# Binding initialisers lowered from TIR (D1444): a forward read of a later binding, an unannotated `val`, a `bind`, a lambda that reads a
# binding, a `match` in an initialiser.
check_fixture wires2 "3 of 3" 'hello ann x1 hey! none\nhello bob x5 hey! some\n'
grep -q '^  wires lowered from TIR: 1' "$work/wires2.census.txt" || {
  echo "::error::wires2: the wire's binding initialisers were not lowered from TIR"
  exit 1
}
# The accessors of an exposed `@provided` member and of an exposed `bind` (D1447).
check_fixture wires3 "2 of 2" '4\nhello x5\n'
# A Byte captured by a closure, `m[k] op= v` on a Map, a type-test pattern and Std.Environment.args (D1128).
check_fixture morelower "5 of 5" '251\n252\n16\n5000000007\n7\n0\n'
# A lambda passed to a host functional interface (D1126).
check_fixture hostlambda "5 of 5" '7\n35\nran\nran\n321\nabc!\n'
# A `match` whose arms all return, one through a `try` (D1117).
check_fixture nevertry "4 of 4" 'tf\n'
# The checker's `__lyric_str_N` renderers are typed functions in the TIR since D1034, so `main`'s structured `toString` lowers
# too; the guard keeps the renderers from ever being counted as a missing body again (D1006).
check_fixture astonly "3 of 3" 'P(x = 1, y = 2)\n[7]\n'
if grep -q "no TIR body" "$work/astonly.census.txt"; then
  echo "::error::astonly: the checker's synthesised helpers are counted as 'no TIR body'"
  exit 1
fi
# `LYRIC_JVM_VIA_TIR_TRACE=1` names each function with no typed-IR lowering: a function named in `LYRIC_JVM_VIA_TIR_SKIP` is refused as if it had none.
# The build fails (J0010), so the trace is read from stderr whatever its status.
LYRIC_JVM_VIA_TIR_SKIP=useIface LYRIC_JVM_VIA_TIR_TRACE=1 "$lyric_bin" build --target jvm --via-tir scripts/ci/jvm-via-tir/unitgeneric.l -o "$work/unitgeneric.trace.jar" 2> "$work/unitgeneric.trace.txt" >/dev/null || true
grep -q '^    fallback fn useIface: skipped by LYRIC_JVM_VIA_TIR_SKIP' "$work/unitgeneric.trace.txt" || {
  echo "::error::unitgeneric: LYRIC_JVM_VIA_TIR_TRACE=1 did not name the function with no typed-IR lowering"
  exit 1
}
# `out` and `inout` parameters (D982) and arguments (D983): locals in heap cells, fields, parameters passed on.
check_fixture outparams "9 of 9" '6c!\n111\n6\n12\n407\nright,left\n'
# Functions with `inout` parameters of several kinds that nothing calls: the jar starts, the `Lyric$Ref$<K>` interfaces their descriptors name are emitted (#10138).
check_fixture uncalledinout "6 of 6" 'started\n'
# An opaque type of another package (D992): `StringBuilder` as a local, parameter and result.
check_fixture opaque "3 of 3" 'ababab\n'
# Slices (D991): `slice[T]` as an `Object[]`: literal, index, `length`, `append`, `concat`, `slice`, `for`, a record field.
check_fixture slices "16 of 16" '6\n4\n65\nabc\n9000000000\n505\n302\n24\n54\n0\n4/2\n63\n25\n11\n'
# Lambdas and calls through function values (D984): captures by value and by reference, nested lambdas.
check_fixture closures "10 of 10" '42\n42\n15\n4\noh hey!\n112\n7\n6\n'
# `toString` of `Double` (D985): .NET's text, through the package helper.
check_fixture floats "3 of 3" '1500\n0.5\n0.30000000000000004\n-2.5\n300\nv=1E+20\n'
# The raw `String` searches and the Unicode forms (D1050).
check_fixture strsearch "6 of 6" '1\n3\n-1\n-1\n131\n1\nfalse\ntrue\n'
# Calls of methods and constructors of host classes (D988): the overload the class's metadata gives.
check_fixture hostcalls "5 of 5" '9\n10000000000\na7true\n12\n'
# `scope`, `spawn` and `await` of a handle (D995): the executor closed on every exit, a task failure through `await`.
check_fixture spawns "11 of 11" '14\n11\nhi!\n7\n-1\n'
# `try`/`finally` and `defer` (D994): the finalizer on the fall-off, before `return`/`break`/`continue`, and on a panic.
check_fixture finals "11 of 11" '1 body,fin,\n10 fin,\n20 late,fin,\n2 f1,f2,f3,f4,\n-1 fin,caught,\n1 inner,outer,\n7 work,deferred,\n3 d1,\n4 rest,d1,\n69 d,d,\n'
# A `Byte` in a boxed or erased slot and `slice[Byte]` (D1024): the canonical 0..255 form through a slice, `Option`, `List`, a record field and a call result.
check_fixture byteslots "9 of 9" '200460\ntrue\n3379\n1200\n1253\n1255\n54200\n'
# `stringToUtf8Bytes` as a boxed byte slice (D1027): the bytes of a non-ASCII string, read as unsigned values.
check_fixture utf8 "2 of 2" '3468\n'
# A call through a generic interface (D1023): the value an `Object`, the receiver cast, the erased result unerased.
# A bound call of a `Self`-typed method of a generic instance lowers from TIR since the `Self` parameter takes the AST lowering's erased descriptor (D1221).
check_fixture selfbound "3 of 3" '11\n5\n'
check_fixture geniface "6 of 6" '3\nhi!\n6\n'
# Members of a generic type and calls of them (D1022): `T` erased to `Object`, the receiver cast, the result unerased.
check_fixture generics2 "5 of 5" '5\n8\n5\nhi!\n9\n'
# `array[N, T]` of a primitive element: the typed Java array (D1081).
check_fixture arrays "10 of 10" '24\n27\n7\n203\n199\nac2\nxz\n'
# By-reference array elements and arrays (D1084): `a[i]` as an `out`/`inout` argument, an `out`/`inout` parameter of an array type.
check_fixture arrayrefs "11 of 11" '116\nxy!\n33\n1018\n71\n'
# Compound assignment to a field, an element of a typed array and a `String` (D1086).
check_fixture compound "4 of 4" '10\n10000000004\nx!4\n29\nab3\n'
# `Set` values: `newSet`, `setAdd`, `setContains`, `setRemove`, `setSize` (D1099).
check_fixture sets "10 of 10" '4\ntrue\nfalse\ntrue\nfalse\n3\n2\ntrue\n'
# `for` over a `Set` (D1101).
check_fixture setloops "6 of 6" '27\n20\n5\n'
# Widening a `Byte` to `Int` and `UInt`, and a `UInt` to `ULong` (D1100).
check_fixture widen "5 of 5" '201\n200\n4000000000\n250\n'
# `Byte` arithmetic, comparisons, compound assignment and `toString` (D1102).
check_fixture bytes "5 of 5" '450\n27\n20\n249\n150\n250\n'
# An opaque type of the package: construction and a field read through `$name()` (D1113).
check_fixture opaques "5 of 5" '7\nb=4\n250\n'
check_fixture opaqueinout "5 of 5" 'c=3\n'
check_fixture recordeq "3 of 3" 'true\nfalse\n'
# `==` at a type parameter met at an instance of a generic record is the built-in comparison, not an equality function (D1264).
check_fixture recordeqgeneric "2 of 2" 'true\nfalse\n'
# The same comparison at a generic record with a `Double`, a `List` or a record of them as its argument (#9500).
check_fixture recordeqargs "9 of 9" 'true\ntrue\nfalse\nfalse\ntrue\nfalse\ntrue\nfalse\ntrue\ntrue\nfalse\ntrue\ntrue\n'
# `==` through a type parameter at a tuple, union, distinct type or array, alone or in a generic record (#10245).
check_fixture shapeeqargs "14 of 14" 'true\nfalse\nfalse\ntrue\ntrue\nfalse\ntrue\nfalse\ntrue\nfalse\ntrue\ntrue\ntrue\ntrue\ntrue\n'

# `toString` of a consumer's record through a library's generics, a `List` among them (#8652).
"$lyric_bin" build --manifest scripts/ci/xpkg-show/lyric.toml --target jvm -o "$work/xs.jar" >/dev/null
printf 'P(x = 1)\n[P(x = 2)]\nWrap(value = P(x = 3))\nSome(value = P(x = 4))\n(P(x = 5), a)\n' | diff -u - <(java -jar "$work/xs.jar")
echo "xpkg-show: output as specified"
# A function that returns `Never` and calls of one in a branch (D1114).
check_fixture nevers "4 of 4" '42\nok5\n'
# `String + Char` and the checked narrowings to `Char` (D1056).
check_fixture charops "4 of 4" 'x=k\nA\nB\n'
# `.value` / `.error` of `Result` and `.value` of `Option` in a contract (D1306).
check_fixture monadaccessors "5 of 5" 'ok 3\nerr negative\nerr negative\n7\n'
# `for` over a host class with no or several type parameters, or a raw one (D1303).
check_fixture externiter "3 of 3" 'xyz\na/b/c/\n'
# A call of the member of an `impl` of a host interface, with a `slice[Byte]` argument copied into the host's `byte[]` (D1301).
check_fixture externbytes "6 of 6" '5\n'
# A `byte[]` parameter read element by element (D1433): the AST lowering's own body fails verification on `b[off]`, so only the typed IR's output is checked.
check_tir_output externbytesread "6 of 6" '15\n'
# `impl` members of host interfaces that return an array (D1422): the slice is converted to the host's `byte[]` or `T[]` on every way out.
check_fixture externarrays "7 of 7" '3:3\n1\n0\n'
# The members of a class from a jar (`LYRIC_FFI_JARS`), among them `isOk` and `value`, the names of the `Result`/`Option` accessors (D1434).
# Needs a JDK (`javac`, `jar`), not only a JRE.
javac -d "$work/externjar-classes" scripts/ci/jvm-via-tir/externjar/Box.java
jar cf "$work/externjar.jar" -C "$work/externjar-classes" .
LYRIC_FFI_JARS="$work/externjar.jar" check_fixture externjar "4 of 4" 'true 5 10\n'
# A `..` in a `LYRIC_FFI_JARS` entry resolves the same jar (#10080).
mkdir -p "$work/externjar-up"
LYRIC_FFI_JARS="$work/externjar-up/../externjar.jar" check_fixture externjar "4 of 4" 'true 5 10\n'
# `impl` members of a host interface with `int[]`, `long[]`, `double[]`, `float[]`, `boolean[]` and `char[]` parameters (D1435).
# Needs a JDK (`javac`, `jar`), not only a JRE.
javac -d "$work/externprim-classes" scripts/ci/jvm-via-tir/externprim/*.java
jar cf "$work/externprim.jar" -C "$work/externprim-classes" .
LYRIC_FFI_JARS="$work/externprim.jar" check_tir_output externprimarrays "8 of 8" '6 30 2 1 2 ab\n'
# ... and that return primitive arrays other than `byte[]` (D1435).
LYRIC_FFI_JARS="$work/externprim.jar" check_tir_output externprimreturns "7 of 7" '3:7 5000000000 2.5 1.5 truefalse ok\n'
# An `out` or `inout` parameter, or a `short[]`, of a member of a host interface cannot be implemented: J014 and J015 (D1436).
check_rejects() { # check_rejects <fixture> <code>
  local name="$1" code="$2"
  if LYRIC_FFI_JARS="$work/externprim.jar" "$lyric_bin" build --target jvm --via-tir "scripts/ci/jvm-via-tir/rejects/$name.l" -o "$work/$name.jar" > "$work/$name.log" 2>&1; then
    echo "::error::$name built, but it must be refused with $code"
    exit 1
  fi
  if [ -e "$work/$name.jar" ]; then
    echo "::error::$name was refused ($code) but a jar was written"
    exit 1
  fi
  grep -q "error\[$code\]" "$work/$name.log" || {
    echo "::error::$name was refused without $code"
    cat "$work/$name.log"
    exit 1
  }
  if grep -qiE "panic|exception|stack ?trace|^[[:space:]]+at [A-Za-z]" "$work/$name.log"; then
    echo "::error::$name was refused with $code but the output has panic or stack text"
    cat "$work/$name.log"
    exit 1
  fi
  echo "$name: refused with $code"
}
check_rejects externshort J015
check_rejects externinout J014
# A wire the typed IR cannot lower (D1125): a diagnostic naming it, no jar.
check_rejects wirescoped J0010
# A `LYRIC_FFI_JARS` entry that is not a readable jar is J016 naming the path (D1458), before any lowering: no jar, no I0002, no panic text.
check_bad_ffi_jar() { # check_bad_ffi_jar <label> <entry> [flags...]: the flags are given to `lyric build` (`--via-tir`)
  local label="$1" entry="$2"
  shift 2
  local name="badjar-$label${1:+-tir}"
  rm -f "$work/$name.jar"
  if LYRIC_FFI_JARS="$entry" "$lyric_bin" build --target jvm "$@" scripts/ci/jvm-via-tir/externjar.l -o "$work/$name.jar" > "$work/$name.log" 2>&1; then
    echo "::error::$name built, but LYRIC_FFI_JARS=$entry is not a readable jar"
    exit 1
  fi
  grep -q "error\[J016\].*$entry" "$work/$name.log" || {
    echo "::error::$name was not refused with J016 naming the path"
    cat "$work/$name.log"
    exit 1
  }
  if [ -e "$work/$name.jar" ] || grep -qiE "I0002|panic|exception|^[[:space:]]+at [A-Za-z]" "$work/$name.log"; then
    echo "::error::$name wrote a jar or the output has I0002, panic or stack text"
    cat "$work/$name.log"
    exit 1
  fi
  echo "$name: refused with J016"
}
check_bad_ffi_jar missing "$work/no-such-dir/missing.jar"
echo "not a jar" > "$work/notajar.jar"
check_bad_ffi_jar notajar "$work/notajar.jar"
# The same refusal on the typed-IR path, which `--via-tir` selects.
check_bad_ffi_jar missing "$work/no-such-dir/missing.jar" --via-tir
check_bad_ffi_jar notajar "$work/notajar.jar" --via-tir
# The long tail's single lowerings (D1300): toSlice of a bracket literal, a Char widened at a host parameter, toString of a Never.
check_fixture tailmisc "4 of 4" '3\n3\nb\nn=4\nZ\n'
# `Unit` locals: no slot, the initializer and assignments run for their effects (D1055); a lambda that captures one reads it as a
# value-less local of its own (D1266).
check_fixture unitlocals "3 of 3" '0\n3\n'
check_fixture unitcapture "3 of 3" '1\n'
# A `Unit` parameter and argument, a generic method called through an interface, a typed array read from a generic record (D1193).
check_fixture unitgeneric "5 of 5" '5\n7\n5\n'
# A `for` over the call of an async generator, closing the iterator on every exit (D1194).
check_fixture generators "6 of 6" '10\n6\nproducer closed\n3\nproducer closed\n-1\n'
# The producers of async generators: parameters read from the generator's fields, `yield` coerced to the element type (D1224).
check_fixture genproducers "6 of 6" 'w0\nw1\nw2\n210\n20\n0\n10\nclosing done\n42\n'
# `buffer[T]`: the copy-on-write handle, reads and writes, copies at stores, `for` over the value the loop started with (D1246).
check_fixture buffers "18 of 18" '1 7 50 1\n16 24 3\n1 99\n301000\n1 41 40\n2.5 0\n5 4 -1 5\n4 0 0\n'
# Operators and compound assignments on a distinct type, and a method with an `inout` parameter (D1252).
check_fixture distinctarith "6 of 6" '750\ntrue\n750\n15\n16\n'
# An inline range parameter or value over `UInt` compares unsigned (D1192, D1265).
check_fixture unsignedparam "3 of 3" '5\n7\n'
# A payload bound by a pattern keeps its static type: a field store through `case Some(c)`, `List[slice[Byte]].add` and `.length` (#9398, #9399, #9515).
check_fixture patternbound "3 of 3" 'true 2\nbad\n1\n3\n3\n'
# `.toNat()` (checked), `Nat.toInt`, `Nat.toLong` and `toString` of a `Unit` (D1269).
check_fixture natconv "6 of 6" '3\n5000000000\neffect\n()\n'
# A loop invariant with a quantified conjunct is checked without the quantifier (D1271).
check_fixture loopquantifier "2 of 2" '3\n'
# `==` and `!=` of a distinct type over `Byte` compare the unsigned bytes (D1270).
check_fixture bytedistinct "3 of 3" 'true\ntrue\nfalse\n'
# A generic function of another package called with concrete types, and `mapGet` (D1082).
check_fixture xgeneric "3 of 3" 'true\n5\n-1\n'
# `==` and `!=` of two host values (D1082).
check_fixture hosteq "3 of 3" 'true\nfalse\ntrue\n'
# Range patterns on `UInt` and `ULong`, ordered unsigned (D1054).
check_fixture unsignedrange "4 of 4" 'tiny\nlow\nhigh\ntiny\nlow\nhigh\n4000000000\n'
# Named distinct and range types, `from`, `tryFrom`, unwrapping, printing, and an inline range parameter checked on entry (D1192).
check_fixture distinct "7 of 7" '42\n7\n11\n0.5\n3\nok 42\nerr Age.tryFrom: value out of range [0, 150]\n'
# Tuples, `implies` and `??` (D1053).
check_fixture tuples "8 of 8" 'zero:a\n7b\n42\n7\n-1\ntrue\nfalse\ntrue\nnone\ntrue\n'
# Host members with `Char` and `Byte` values and host constants (D1051).
check_fixture hostmembers "8 of 8" 'true\nfalse\nA\n2147483647\n3.141592653589793\n100\n200\n200\n'
# An interface and an enum of another package (D993): `HttpClient` and `HttpMethod` as parameters and results.
check_fixture kinds "3 of 3" 'get\n'
# An `impl` method whose interface signature mentions `Self`, and a record method that names it (D1221, D1713).
check_fixture selfimpl "5 of 5" '3\n1\n4\n11\n1\n2\n'
# Structural `toString` (docs/70 phase 3c, D1034): the synthesised rendering functions are typed functions in the TIR.
check_fixture structtostring "7 of 7" 'p=Point(x = 1, name = a)\nCircle(r = 1.5)\nPair(a = 1, b = 2)\nNothing\nGreen\n[1, 2]\nBox(v = Point(x = 1, name = a))\nc=Red\n'
# Structural `toString` of a generic function's instance (D1093): `showIt[T]` at a record and an `Int`.  The `List` instance takes a renderer too (#8652).
check_fixture structtostring_generic "11 of 11" 'P(x = 1, y = 2)\n[1, 2]\nSome(value = 1)\n5\n(1, a)\n<P(x = 3, y = 4)|P(x = 3, y = 4)>\n'
# Instances of a generic that is not the first of an overload set, Std.Core's `Option` and `Result` predicates and `unwrapOr`, and
# `inout` arguments of a method and an `impl` member, and methods overloaded by parameter count (docs/70 phase 4b part 13, D1260).
check_fixture overloads "9 of 9" '1\n2\n1\n1114\nw\n7\nw2\n10\n101\n103\n'
# Functions of one name differing in parameter count, some filled from defaults (docs/70 phase 4b part 13, D1261).
check_fixture fnoverloads "6 of 6" '6\n3\n6\n3003\n4004\n'
# `Byte` places passed by reference: `Lyric$Ref$B`, masked on every read (docs/70 phase 4b part 13, D1262).
check_fixture byrefbyte "4 of 4" '44\n250\n188\n128199\n'
# Operators derived for a homogeneous numeric record, as an expression, through a bounded generic and as `+=` (docs/70 phase 4b part 13, D1262).
check_fixture derivedops "3 of 3" '1122\n716\n5\n34\n'
# `impl[T] I for R[T]` members called directly on an instance (docs/70 phase 4b part 13, D1262).
check_fixture genericimpl "5 of 5" '8\n7\n10\n13\nbox\n'
# The value copy of an array of arrays, row by row, to any depth (docs/70 phase 4b part 13, D1262).
check_fixture arrayrows "2 of 2" '1\n99\n6\n106\n8\n80\n'
# A primitive place passed to an `inout` parameter of a generic type: the erased `Lyric$Ref$L` that boxes (docs/70 phase 4b part 13, D1262).
check_fixture erasedref "2 of 2" '9\n20\n43\n6000000000\n'
# `out` and `inout` arguments of an interface method called through the interface (docs/70 phase 4b part 13, D1262).
check_fixture ifaceref "4 of 4" '51\nstep\n'
# Generic opaque types: an `Object` in a descriptor, boxed payload fields and a setter for a `var` field (docs/70 phase 4b part 13, D1262).
check_fixture genericopaque "4 of 4" '5\n1\nb\n'
# `==` and `!=` of arrays and tuples, and the wrapping integer operators (docs/70 phase 4b part 13, D1262).
check_fixture arrayeq "1 of 1" 'true\ntrue\ntrue\ntrue\ntrue\ntrue\n-2147483648\n-2\n-2\n1\n'
# A binding pattern with a sub-pattern in a `val`, and `==` at a type parameter (docs/70 phase 4b part 13, D1262).
check_fixture patterneq "5 of 5" '34\n7\n16\ntrue\nfalse\ntrue\n'
# Distinct and range types over `UInt` and `ULong`: the wrapper class's own unsigned bounds (docs/70 phase 4b part 13, D1262).
check_fixture unsigneddistinct "2 of 2" 'ok 3000000000\nerr Population.tryFrom: value out of range [1000, 4000000000]\n4000000000\n9000000000000000000\npop 4000000000\n'
# `toLong()` on a range type over `ULong` is its 64-bit pattern, on a plain `ULong` it is checked (D1322).
check_fixture ulongbits "3 of 3" 'bits=-1\nchecked=7\n'
# A `return` in a lambda widens to the lambda's result type (D1321).
check_fixture lamreturn "2 of 2" '6000000000\n'
# Instances of a generic function at a function type (`Fn_Int_Int`), and a lambda with a `Unit` parameter (docs/70 phase 4b part 13, D1262).
check_fixture funcinst "5 of 5" '7\nn=7\n42\n4\n'
# `List.remove` by value on a `Long`, `assert` without a message and a `match` on a `Byte` (docs/70 phase 4b part 13, D1262).
check_fixture smallbuiltins "2 of 2" 'true\nfalse\n2\n7\ntrue\nhigh\nmid\nlow\n'
# A protected type over a value parameter is a class per value (`Ring__V3`) (docs/70 phase 4b part 13, D1262); its members are the one generic member lowered from the typed IR with the value bound (D1420).
check_fixture protectedvalue "9 of 9" '3\n12\n12\n'
# A row of an array of arrays passed by reference is the callee's own copy (docs/70 phase 4b part 13, D1262).
check_fixture rowref "3 of 3" '0\n7\n0\nab\nRb\n'
# A member of a generic record calls a free generic at the record's parameter: Tir.Mono's erased instance (`ident[param(Box,0)]`), emitted
# from the TIR under `__erased_...` (docs/70 phase 4b part 19, D1360); no dead AST copy is left since the AST monomorphiser is skipped (D1406).
check_fixture erasedinst "8 of 8" '7\nhi\n2\n3\n'
# A member of a generic record that renders its type parameter (`toString(self.value)`, directly, through a free generic and through
# another member): `Box[Char]`, `Box[UInt]`, `Box[Byte]` and `Box[ULong]` are types of their own with their own copies of the members, so
# each prints the language's rendering, which the erased boxed value cannot give (D1525, D1555, #10161).
check_fixture layoutmember "17 of 17" '<x>\n<7>\n<3000000000>\n<200>\n<18446744073709551615>\n<s>\n[<3000000000>]\n4\n3000000000/5\nplain\na/9\n'
# An instance of a generic function over a `Task[T]` handle: `Task_Int` (docs/70 phase 4b part 13, D1262).
check_fixture taskinst "4 of 4" '21\n'
# `==` and `!=` on a record, union and option are value equality through __lyricKeyEq (D1220).
check_fixture valueeq "7 of 7" 'T\nF\nT\nT\nF\nT\nF\nT\n'
# Instances of generic functions at an applied type argument (D1039): found under the AST lowering's `name__Msg_Int` spelling.
check_fixture generics_nested "4 of 4" '7\nx\n'
# A record with a value type argument and an `array[N, T]` field: the array is converted at the ArrayList field, the instance is named `first__V3__Int` (D1199).
check_fixture valuegeneric "7 of 7" '24\n50\n66\n5\n7\n6\n1\n'
# A call on the concrete type of an `impl` member whose defaults differ from its interface's, across packages (D1040): the
# impl member's default (3), not the interface method's (2); a call through the interface still takes the interface's.
idf=scripts/ci/jvm-via-tir/impldefaults/lyric.toml
"$lyric_bin" build --manifest "$idf" --target jvm --via-tir -o "$work/id_tir.jar" >/dev/null
java -jar "$work/id_tir.jar" > "$work/id_tir.out" 2>/dev/null
printf '12\n8\n' | diff -u - "$work/id_tir.out"
# A generic of a third package is instantiated at types of two packages, and a function of another package is used as a value (D1257):
# the AST copies are matched to their instances and `A.update` is a function reference. Every function is lowered from TIR.
ssf=scripts/ci/jvm-via-tir/crosspkgvalue/lyric.toml
build_reporting "$work/ss_census.txt" --manifest "$ssf" --target jvm --via-tir -o "$work/ss_tir.jar"
cat "$work/ss_census.txt"
java -jar "$work/ss_tir.jar" > "$work/ss_tir.out" 2>/dev/null
printf '3\nx!!\n' | diff -u - "$work/ss_tir.out"
if grep -q '^  bundled fallback:\|^  fallback:' "$work/ss_census.txt"; then
  echo "::error::crosspkgvalue has a TIR fallback"
  exit 1
fi
# A generic interface and a value-generic opaque type of another package (docs/70 phase 5b part 4, #9933, #9934): a parameter, argument and
# call through `Holder[Int]` (a default method included) and a field read of `Win[2]` in the consumer's instance of `Win.sum` are lowered from
# TIR, with the classes and descriptors the declaring package emits.  Every function is lowered.
rgf=scripts/ci/jvm-via-tir/restoredgeneric/lyric.toml
build_reporting "$work/rg_census.txt" --manifest "$rgf" --target jvm --via-tir -o "$work/rg_tir.jar"
cat "$work/rg_census.txt"
java -jar "$work/rg_tir.jar" > "$work/rg_tir.out" 2>/dev/null
printf '3\n4\n9\nz\n9\n' | diff -u - "$work/rg_tir.out"
if grep -q '^  bundled fallback:\|^  fallback:' "$work/rg_census.txt"; then
  echo "::error::restoredgeneric has a TIR fallback"
  exit 1
fi
# Arithmetic on a range-typed operand is of the underlying type and is checked where it is assigned, so the fourth increment of a
# variable in `0 ..= 3` panics (D1281); a sum bound to an unrefined `val` and a negation are
# not checked.
build_reporting "$work/ra.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/rangearith.l -o "$work/ra.tir.jar"
cat "$work/ra.census.txt"
java -jar "$work/ra.tir.jar" > "$work/ra.tir.out" 2> "$work/ra.tir.err" && { echo "::error::rangearith (TIR) did not panic"; exit 1; }
printf '3\n11\n-2\n' | diff -u - "$work/ra.tir.out"
grep -q 'RangeViolated' "$work/ra.tir.err" || { echo "::error::rangearith: the panic is not RangeViolated"; cat "$work/ra.tir.err"; exit 1; }
grep -q '^jvm via-TIR: 4 of 4 functions lowered from TIR' "$work/ra.census.txt" || { echo "::error::rangearith: expected every function lowered from TIR"; exit 1; }
if grep -q '^  fallback:' "$work/ra.census.txt"; then
  echo "::error::rangearith has a TIR fallback"
  exit 1
fi
# Two packages declare a type of one short name (`Msg`) and both reach one generic (#9879): the AST specialisation copies are named
# by each argument's whole package path, so each type has its own copy and the AST lowering no longer rejects (J009) or
# miscompiles (ClassCastException) the program. Outputs are identical on both lowerings and every function is lowered from TIR.
snf=scripts/ci/jvm-via-tir/samename/lyric.toml
build_reporting "$work/sn_census.txt" --manifest "$snf" --target jvm --via-tir -o "$work/sn_tir.jar"
cat "$work/sn_census.txt"
java -jar "$work/sn_tir.jar" > "$work/sn_tir.out" 2>/dev/null
printf '1\nx\n3\nx!!\n' | diff -u - "$work/sn_tir.out"
if grep -q '^  bundled fallback:\|^  fallback:' "$work/sn_census.txt"; then
  echo "::error::samename has a TIR fallback"
  exit 1
fi
# Two specialisations of one generic whose body calls another generic, the call's type argument fixed only by the expected type: the second
# does not take the first's expected types, so its own copy of the callee exists (docs/70 phase 3c part 14).
check_fixture expectedspec "5 of 5" '2\n'
# A `Unit` parameter a lambda captures: the parameter is an `object` slot nothing reads, and the lambda calls a function with it (D271, D1284).
check_fixture unitparamcapture "5 of 5" '8\n7\neffect\n7\n3\n'
# A public callable's omitted parameter defaults lower from TIR.
check_fixture paramdefaults "3 of 3" 'x!\n6\n'
# The covariant and Never-function conversions are the same value on the JVM (D1198).
check_fixture convs "8 of 8" 'hello 3\nhello 4\nerr bad\nnot called\n'
# An instance of a generic function at an array type is found under the AST lowering's `ArrV2_Int` spelling (D1150).
check_fixture arrayinst "3 of 3" '1\n'
# A function without `pub` is `public static` and `ACC_SYNTHETIC`, a `pub` one and `main` are not (D1222).
check_fixture hidden "3 of 3" '2\n'
for kind in tir; do
  javap -p -v -cp "$work/hidden.$kind.jar" Fixtures.HiddenViaTir > "$work/hidden.$kind.javap"
  grep -A2 ' helper(int);' "$work/hidden.$kind.javap" | grep -q 'ACC_PUBLIC, ACC_STATIC, ACC_SYNTHETIC' || {
    echo "::error::hidden ($kind): the private helper is not public static synthetic"; grep -A2 ' helper(int);' "$work/hidden.$kind.javap"; exit 1
  }
  if grep -A2 ' api(int);' "$work/hidden.$kind.javap" | grep -q ACC_SYNTHETIC; then
    echo "::error::hidden ($kind): the pub function is synthetic"; exit 1
  fi
  if grep -A2 ' main();' "$work/hidden.$kind.javap" | grep -q ACC_SYNTHETIC; then
    echo "::error::hidden ($kind): main is synthetic"; exit 1
  fi
done
# A pattern binding of type `Never` (`Err(..)?` or `None?` as a statement, a tuple element) reads nothing (D1196).
check_fixture neverbind "7 of 7" 'err stopped\nok 1\nerr discarded\nok 2\nerr tuple\nok 5\nnone\nsome 3\n'
# An instance of a generic function at extern types is lowered and linked (D1098).
check_fixture externinst "3 of 3" '0\n'

check_fixture externobject "2 of 2" '[]\n'
# A copy of a record with an `array[N, String]` field copies the array and shares a `List` field (D1197).
check_fixture recordcopyarray "3 of 3" 'zb|ay|22|1\n'
# `String + <scalar>` renders the operand as `toString` renders it (D1195).
check_fixture strconcat "8 of 8" 'n=-42\nl=9000000000\nb=true\ny=200\nu=3000000000 v=18446744073709551615\nd=1500\na1b2c\n'
# Integer overflow panics (D163): the last line overflows uncaught.
overflow_expected='3\noverflow\n12\noverflow\n-2\noverflow\n1000000000000\noverflow\n-5\noverflow\n3\noverflow\n3\noverflow\n4294836225\noverflow\n42\n'
build_reporting "$work/o.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/overflow.l -o "$work/o.tir.jar"
cat "$work/o.census.txt"
grep -q '^jvm via-TIR: 10 of 10 functions lowered from TIR' "$work/o.census.txt" || {
  echo "::error::expected every function of overflow.l to be lowered from TIR"
  exit 1
}
java -jar "$work/o.tir.jar" > "$work/o.tir.out" 2> "$work/o.tir.err" || true
printf "$overflow_expected" | diff -u - "$work/o.tir.out"
tir_msg="$(grep -m1 -E 'Exception|Error' "$work/o.tir.err" | grep -v 'Picked up' || true)"
want_msg='Exception in thread "main" java.lang.RuntimeException: arithmetic overflow: Int addition'
[ "$tir_msg" = "$want_msg" ] || { echo "::error::the uncaught overflow is '$tir_msg', expected '$want_msg'"; exit 1; }
echo "overflow: output as specified and the final overflow panics"
# Contract clauses (D939): the fixture with a violated precondition panics with the clause's message.
contracts_expected='5\n10\n0\n4\n'
build_reporting "$work/c.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/contracts.l -o "$work/c.tir.jar"
cat "$work/c.census.txt"
grep -q '^jvm via-TIR: 3 of 3 functions lowered from TIR' "$work/c.census.txt" || {
  echo "::error::expected every function of contracts.l to be lowered from TIR"
  exit 1
}
java -jar "$work/c.tir.jar" > "$work/c.tir.out" 2> "$work/c.tir.err" || true
printf "$contracts_expected" | diff -u - "$work/c.tir.out"
# The violated clause (half(-4)) panics with the clause's message.
tir_msg="$(grep -m1 -E 'Exception|Error' "$work/c.tir.err" | grep -v 'Picked up' || true)"
want_msg='Exception in thread "main" java.lang.RuntimeException: PreconditionViolated: ContractsViaTirJvm.half requires n >= 0'
[ "$tir_msg" = "$want_msg" ] || { echo "::error::the violated precondition panics with '$tir_msg', expected '$want_msg'"; exit 1; }
echo "contracts: output as specified and the violation panics"
# The clauses an `impl` member inherits from an interface of its own file (D1032, D1159): the member lowers from TIR
# and asserts them; a violated inherited `ensures:` panics with the clause's message.
build_reporting "$work/i.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/ifacecontracts.l -o "$work/i.tir.jar"
cat "$work/i.census.txt"
grep -qE '^jvm via-TIR: ([0-9]+) of \1 functions lowered from TIR' "$work/i.census.txt" || {
  echo "::error::expected every function of ifacecontracts.l to be lowered from TIR"
  exit 1
}
java -jar "$work/i.tir.jar" > "$work/i.tir.out" 2> "$work/i.tir.err" || true
printf '5\n3\n' | diff -u - "$work/i.tir.out"
tir_msg="$(grep -m1 -E 'Exception|Error' "$work/i.tir.err" | grep -v 'Picked up' || true)"
want_msg='Exception in thread "main" java.lang.RuntimeException: PostconditionViolated: IfaceContractsViaTirJvm.Plain.half ensures result <= x'
[ "$tir_msg" = "$want_msg" ] || { echo "::error::the violated inherited clause panics with '$tir_msg', expected '$want_msg'"; exit 1; }
echo "ifacecontracts: output as specified and the inherited violation panics"
# A derived result outside a distinct type's range panics through `from` (D1255).
build_reporting "$work/do.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/distinctoverflow.l -o "$work/do.tir.jar"
grep -q '^jvm via-TIR: 2 of 2 functions lowered from TIR' "$work/do.census.txt" || {
  echo "::error::expected every function of distinctoverflow.l to be lowered from TIR"
  cat "$work/do.census.txt"
  exit 1
}
java -jar "$work/do.tir.jar" > "$work/do.tir.out" 2> "$work/do.tir.err" || true
printf '700\n' | diff -u - "$work/do.tir.out"
do_tir="$(grep -m1 -E 'Exception|Error' "$work/do.tir.err" | grep -v 'Picked up' || true)"
do_want='Exception in thread "main" java.lang.RuntimeException: Cents.from: value out of range [0, 1000]'
[ "$do_tir" = "$do_want" ] || { echo "::error::the distinct overflow panics with '$do_tir', expected '$do_want'"; exit 1; }
echo "distinctoverflow: the range violation panics"

# The inferred result of a lambda over a range-typed parameter is not range-checked (D1285): `f(two())` yields 4, outside the range.
check_fixture lamrange "2 of 2" 'true\n'
# A `UInt` range with bounds above 2^31 compares unsigned (D1265).  The AST path's signed check is wrong for it (#9786), so only the TIR path runs.
build_reporting "$work/uh.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/unsignedhigh.l -o "$work/uh.tir.jar"
grep -q '^jvm via-TIR: 2 of 2 functions lowered from TIR' "$work/uh.census.txt" || {
  echo "::error::expected every function of unsignedhigh.l to be lowered from TIR"
  cat "$work/uh.census.txt"
  exit 1
}
java -jar "$work/uh.tir.jar" > "$work/uh.tir.out" 2> "$work/uh.tir.err" || true
printf '3500000000\n4000000000\n' | diff -u - "$work/uh.tir.out"
grep -q 'RangeViolated: .* must be in UInt range 3000000000 ..= 4000000000' "$work/uh.tir.err" || {
  echo "::error::a UInt below a bound above 2^31 did not panic RangeViolated"
  cat "$work/uh.tir.err"
  exit 1
}
echo "unsignedhigh: bounds above 2^31 compare unsigned"
# Const patterns `@NAME` compare the scrutinee with the named `val` (D1268).
check_fixture constpatterns "4 of 4" 'zero\ntwo\nother\ntrue\nfalse\n1\n0\n'
# A buffer nested with an array copies on the first write to either level (D226, D1337).
check_fixture bufarrays "8 of 8" '5950\n2781\n'
# The zero value of an `array[N, T]` of records or distinct types is written out as ordinary nodes by `Tir.Mono` (D1338).
check_fixture zerorecs "3 of 3" '540\n7\n'
# The zero value of an array of arrays of records, and the 256-element limit of the nodes `Tir.Mono` writes out (D1359).
check_fixture zeronested "5 of 5" 'nested=5\nedge=7\nbuckets=5\nrows=7\n'
# An array longer than 256 elements, or wider than the 4096 nodes `Tir.Mono` writes out, is filled by a loop (D1370).
check_fixture zerobound "3 of 3" 'big=7\nwide=3\n'
# A compound assignment on a place of an inline range type lowers from TIR (D1267).
check_fixture rangeops "2 of 2" '2\n3\n'
# An operator on a range-typed operand lowers from TIR now that the builder gives the result the underlying type, so `c = c + 1` is checked
# at the assignment (D1281; it kept the AST path under D1267).
check_fixture rangebinary "2 of 2" '9\n18\n'
# Comparisons on operands of an inline integer range type (D1305).
check_fixture rangecmp "7 of 7" 'true\ntrue\nfalse\n6\n3\ntrue\n'
# `==` and `!=` on `String?` operands are `Objects.equals` (D1328), so a host call's string result compares with another without a fallback.
check_fixture nullablestrings "4 of 4" 'yes\nno\nno\nyes\n'
# An absent `String?` equals itself and no present string; the AST path's `equals` throws on it, so only the TIR path runs.
build_reporting "$work/nsa.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/nullablestringsabsent.l -o "$work/nsa.tir.jar"
cat "$work/nsa.census.txt"
java -jar "$work/nsa.tir.jar" > "$work/nsa.tir.out"
printf 'yes\nno\nno\nyes\nno\n' | diff -u - "$work/nsa.tir.out"
grep -q '^jvm via-TIR: 4 of 4 functions lowered from TIR' "$work/nsa.census.txt" || {
  echo "::error::expected every function of nullablestringsabsent.l to be lowered from TIR"
  exit 1
}
# Inline range types over `Double` and `Float`: the bounds are floating on the typed IR (D1327), so the checks lower from TIR on a parameter, a
# binding and a compound assignment.
check_fixture doublerange "6 of 6" '0.25\n0.5\n50\n-1.5\n1.25\n0.999\n1\n'
# A NaN lies in no range: it panics `RangeViolated`, naming the range.
build_reporting "$work/dp.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/doublerangepanic.l -o "$work/dp.tir.jar"
cat "$work/dp.census.txt"
java -jar "$work/dp.tir.jar" > "$work/dp.tir.out" 2> "$work/dp.tir.err" && { echo "::error::doublerangepanic (TIR) did not panic"; exit 1; }
printf '0.75\n' | diff -u - "$work/dp.tir.out"
grep -q 'RangeViolated: .* must be in Double range 0.0 ..= 1.0' "$work/dp.tir.err" || {
  echo "::error::doublerangepanic: the TIR panic is not RangeViolated for Double range 0.0 ..= 1.0"
  cat "$work/dp.tir.err"
  exit 1
}
grep -q '^jvm via-TIR: 3 of 3 functions lowered from TIR' "$work/dp.census.txt" || {
  echo "::error::expected every function of doublerangepanic.l to be lowered from TIR"
  exit 1
}
# A generic `impl` member called directly and through its interface: the instances a call through the interface asked for are not overloads of it (D1367).
check_fixture implgenericmember "3 of 3" '8\nz\n3a\n'
# Zero-filled arrays of an enum, of a record with an enum field and of `ref record`s: written out as nodes under the JVM policy (D1362).
check_fixture arrayzeros "1 of 1" 'true\ntrue\n0\n5\n0\n'
# The `Float` form: a NaN lies in no range either (D1327).
build_reporting "$work/fp.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/floatrangepanic.l -o "$work/fp.tir.jar"
cat "$work/fp.census.txt"
java -jar "$work/fp.tir.jar" > "$work/fp.tir.out" 2> "$work/fp.tir.err" && { echo "::error::floatrangepanic (TIR) did not panic"; exit 1; }
printf '0.75\n' | diff -u - "$work/fp.tir.out"
grep -q 'RangeViolated: .* must be in Float range 0.0 ..= 1.0' "$work/fp.tir.err" || {
  echo "::error::floatrangepanic: the panic is not RangeViolated for Float range 0.0 ..= 1.0"
  cat "$work/fp.tir.err"
  exit 1
}
grep -q '^jvm via-TIR: 3 of 3 functions lowered from TIR' "$work/fp.census.txt" || {
  echo "::error::expected every function of floatrangepanic.l to be lowered from TIR"
  exit 1
}
# A compound assignment that leaves the range panics `RangeViolated`; the message names the function and the variable, as the AST path's does (#9888).
build_reporting "$work/rp.census.txt" --target jvm --via-tir scripts/ci/jvm-via-tir/rangeopspanic.l -o "$work/rp.tir.jar"
grep -q '^jvm via-TIR: 2 of 2 functions lowered from TIR' "$work/rp.census.txt" || {
  echo "::error::expected every function of rangeopspanic.l to be lowered from TIR"
  cat "$work/rp.census.txt"
  exit 1
}
java -jar "$work/rp.tir.jar" > "$work/rp.tir.out" 2> "$work/rp.tir.err" || true
printf '2\n' | diff -u - "$work/rp.tir.out"
rp_tir="$(grep -m1 -E 'Exception|Error' "$work/rp.tir.err" | grep -v 'Picked up' || true)"
case "$rp_tir" in *"RangeViolated: Fixtures.RangeOpsPanicViaTir.bump x must be in Int range 0 ..= 3"*) ;; *) echo "::error::the range panic does not name the function and variable: TIR '$rp_tir'"; exit 1;; esac
echo "rangeopspanic: the range violation panics"

# An array element with a `Long` index passed `inout`, and `==` on slices (D1323).
check_fixture longindexslice "5 of 5" 'index=11\nsame=true\nother=true\n'
# A host method answering a primitive for a box-class extern type (D1324), a `Unit` record field (D1325), an `inout` parameter read by a lambda (D1326).
check_fixture hostprimbox "3 of 3" 'parsed=2.5\n'
check_fixture unitfield "3 of 3" 'tag=9\nnum=5\n'
check_fixture captureinout "3 of 3" 'run=15\n'
# A member of a generic record of another package called at two instantiations in one function (#9952, D1351): the member's declared
# signature is recorded from its declaration, not from the first call, so the second call verifies and lowers from TIR.
tif=scripts/ci/jvm-via-tir/twoinst/lyric.toml
build_reporting "$work/ti_census.txt" --manifest "$tif" --target jvm --via-tir -o "$work/ti_tir.jar"
cat "$work/ti_census.txt"
java -jar "$work/ti_tir.jar" > "$work/ti_tir.out" 2>/dev/null
printf '3\nq\n' | diff -u - "$work/ti_tir.out"
if grep -q '^  bundled fallback:\|^  fallback:' "$work/ti_census.txt"; then
  echo "::error::twoinst has a TIR fallback"
  exit 1
fi
# A method call on a union receiver (`invokeinterface` on the union's base) and a protected type over a type and a value parameter (D1339).
check_fixture unionrecv "4 of 4" 'doubled=18\nsize=5\n'
check_fixture spawncell "2 of 2" 'spawned=8\n'
check_fixture genericfield "5 of 5" 'v=6\ns=set\n'
check_fixture nullablestring "2 of 2" 'p=null q=x prev=null\n'
check_fixture returnmatch "4 of 4" 'same=true\ndiffer=true\npick=10,8\n'
check_fixture slicehostclass "2 of 2" 'tag=9\n'
check_fixture valueprotected "7 of 7" 'first=a\nsize=2\nlong=9\n'
# A host method that answers a `short` is widened to an `Int` (D1372): `Short.parseShort`, `Short.shortValue`.
check_fixture hostshort "3 of 3" '12\n-7\n41\n'
# An operator on a host `short` result and an `Int` (D1373): the host operand is widened in the builder.
check_fixture hostshortop "4 of 4" '42\ntrue\nfalse\n15\n'
# A host overload chosen from a `Float` argument (D1374): the `float` overload is the exact fit, not the widening to `double`.
check_fixture hostfloat "6 of 6" '2.5\n1.5\n3\n2.5\n3\n'
# A carried generic over a generic invariant type, called from the application and from its test package (#9931, D1371): the declaring
# package's own checker and the one the consumer writes for its boundary are one instance under one AST name, so the checker is no
# longer "an overloaded function" in either unit.  The library is built first, so the application reads its interface.
ctd=scripts/ci/jvm-via-tir/carrytank
rm -rf "$work/ct"
cp -r "$ctd" "$work/ct"
"$lyric_bin" build --manifest "$work/ct/lib/lyric.toml" --target jvm >/dev/null
LYRIC_JVM_VIA_TIR_TRACE=1 "$lyric_bin" test --manifest "$work/ct/app/lyric.toml" --target jvm > "$work/ct.out" 2> "$work/ct.err" || {
  cat "$work/ct.out" "$work/ct.err"
  echo "::error::carrytank: the tests failed"
  exit 1
}
if grep -q 'an overloaded function' "$work/ct.err"; then
  grep 'an overloaded function' "$work/ct.err"
  echo "::error::carrytank has an overloaded-function fallback"
  exit 1
fi
grep -q '^# pass  1$' "$work/ct.out" && grep -q '^# fail  0$' "$work/ct.out" || { cat "$work/ct.out"; echo "::error::carrytank: the test did not pass"; exit 1; }
echo "carrytank: tests pass, no overloaded-function fallback"
# Fixtures of the shapes that only the typed IR lowers, since a strict package skips the AST monomorphiser (docs/70 phase 4b part 21, D1397,
# D1398): a generic extern wrapper called by an instance, the members of a generic protected type (and of one with a `when:` barrier), an
# instance of a generic async generator, an instance at `Unit` and a value-generic helper.
check_fixture envoverlay "1 of 1" 'set\n7070\nlocalhost\n'
check_fixture protectedgenericcall "10 of 10" '5\n2\n9\n3\nb\n'
check_fixture generatorgeneric "4 of 4" '46\n105\n15\n'
check_fixture unitinstance "5 of 5" 'some\n3\n'
check_fixture protectedbarrier "5 of 5" '4\n9\n1\n'
# The members of `impl Iface for P` where `P` is a protected type (D1408): the builder gives them the type's invariants, the lowering the lock and the wake-up.
check_fixture protectedimpl "7 of 7" '2\n2\nbug\n2\nbug\n5\n5\n2\n'
check_fixture externimplgeneric "4 of 4" 'ran\nran\n2\n'
check_tir_output exposedmethods "5 of 5" '7\npt\n'
check_fixture valuegenericprim "3 of 3" 'a\n9\nn\n'
# The default methods of an interface, generic or not (D1419, D1421): instance methods of the JVM interface, lowered from the typed IR; an impl inherits or overrides one.
check_fixture ifacedefault "15 of 15" 'sq:16/48\ncustom rect/30\nsq:4\n1,2\n'
# An `impl` of a generic record that renders its type parameter, reached directly and through an interface: `Box[UInt]` and `Box[Int]` are one
# erased class `Box`, so dispatch could not tell which member to run (J0010 before).  `Tir.Mono` makes `Box[UInt]` and `Box[ULong]` classes of
# their own (docs/70 phase 4c, D1525, D1540, #10207): each implements the interface and calls the static member the typed IR made, so a direct
# call, an interface call and the `ULong` maximum print what the language specifies, and `Box[Int]` stays the one erased class.
check_fixture layoutimpl "5 of 5" '<3000000000>\n<3000000000>\n<18446744073709551615>\n<7>\n<7>\n'
# Three instance records at once (three fields, two type parameters, a record holding another instance), each with an `impl` reached through an
# interface and directly, and structural `==` of an instance (D1540).
check_fixture layoutrecords "8 of 8" 'u:3000000000x2\n18446744073709551615/200\n[w:4000000000x3|3000000001]\nu:3000000000x2\n[w:4000000000x3|3000000001]\ni:7x1\ntrue\nfalse\n'
# A generic union at a layout-divergent argument is a sealed interface of its own with a case class per case (D1547): `Wrap[UInt]`,
# `Wrap[ULong]` and `Wrap[Int]` print the same value through a direct call, an interface call and structural `==`, and `Wrap[Int]` stays
# the one erased union.
check_fixture layoutunion "5 of 5" '(3000000000 4000000000)\n(3000000000 4000000000)\n<18446744073709551615>\n-\n(7 8)\ntrue\nfalse\n'
# A `ref record` at a layout-divergent argument has identity equality, a value record at it field-wise equality (#10261).
check_fixture layoutrefrecord "5 of 5" 'false\ntrue\ntrue\nh3000000000 p3000000000\n'
# A generic interface implemented at layout-divergent arguments by a record and a union (D1557).
check_fixture layoutgeniface "18 of 18" '3000000000\ntrue\ni3000000000\nfalse\nu:18446744073709551615\n4000000000\nw-\nn5\n'
# A layout instance named by a signature, a field, a union case, a type argument, a module `val` or an async result (#10291).
check_fixture layoutsig "9 of 9" '<3000000000>\n<3000000000>\n<3000000000>\n<3000000000>\n<7>\n<3000000000>\n-\n<3000000000>\n<3000000000>\n<3000000000>\n<3000000000>\n<4000000000>\n<3000000002>\n'
# The instance slots are `Object` on the JVM with a cast on the reading side: run it again under -Xverify:all, so a missing cast is a VerifyError.
java -Xverify:all -jar "$work/layoutsig.tir.jar" 2>/dev/null | diff -u "$work/layoutsig.tir.out" -
# The package that declares the generic holds its instances: a consumer calls the declaring package's exported functions, which build
# `Box[UInt]` and `Box[ULong]` there and call their members directly and through the interface (D1540).  The consumer never names an instance.
lc=scripts/ci/jvm-via-tir/layoutcross/lyric.toml
build_reporting "$work/lc_census.txt" --manifest "$lc" --target jvm --via-tir -o "$work/lc_tir.jar"
cat "$work/lc_census.txt"
java -jar "$work/lc_tir.jar" > "$work/lc_tir.out" 2>/dev/null
printf '<3000000000>\n<18446744073709551615>\n' | diff -u - "$work/lc_tir.out"
if grep -q '^  bundled fallback:\|^  fallback:' "$work/lc_census.txt"; then
  echo "::error::layoutcross has a TIR fallback"
  exit 1
fi
# The typed IR is the only lowering (D1125, D1438): a function it does not lower is a build error, J0010.  A function named in
# `LYRIC_JVM_VIA_TIR_SKIP` (a test hook) is one the lowering refuses, so `unitgeneric` does not build then; `charops` lowers every function and builds.
if LYRIC_JVM_VIA_TIR_SKIP=useIface "$lyric_bin" build --target jvm --via-tir scripts/ci/jvm-via-tir/unitgeneric.l -o "$work/strict.bad.jar" > "$work/strict.bad.log" 2>&1; then
  echo "::error::a program with a function the typed IR does not lower was built"
  exit 1
fi
grep -q "error\[J0010\]: no typed-IR lowering: .*useIface: skipped by LYRIC_JVM_VIA_TIR_SKIP" "$work/strict.bad.log" || {
  echo "::error::a function with no typed-IR lowering was not reported as J0010"
  cat "$work/strict.bad.log"
  exit 1
}
"$lyric_bin" build --target jvm --via-tir scripts/ci/jvm-via-tir/charops.l -o "$work/strict.ok.jar" > /dev/null 2>&1 || {
  echo "::error::a program every function of which lowers from TIR was refused"
  exit 1
}
# `LYRIC_JVM_TIR_STRICT=0` and `LYRIC_JVM_VIA_TIR=0` no longer opt out of anything.
if LYRIC_JVM_TIR_STRICT=0 LYRIC_JVM_VIA_TIR=0 LYRIC_JVM_VIA_TIR_SKIP=useIface "$lyric_bin" build --target jvm scripts/ci/jvm-via-tir/unitgeneric.l -o "$work/strict.off.jar" > /dev/null 2>&1; then
  echo "::error::LYRIC_JVM_TIR_STRICT=0 or LYRIC_JVM_VIA_TIR=0 still lets a function stay unlowered"
  exit 1
fi
# `--no-via-tir` is the .NET backend's flag: with `--target jvm` it is an error that names the flag, not ignored.
if "$lyric_bin" build --target jvm --no-via-tir scripts/ci/jvm-via-tir/charops.l -o "$work/novia.jar" > "$work/novia.log" 2>&1; then
  echo "::error::--no-via-tir was accepted with --target jvm"
  exit 1
fi
grep -q -- "--no-via-tir does not apply to --target jvm" "$work/novia.log" || {
  echo "::error::--no-via-tir with --target jvm was refused without naming the flag"
  cat "$work/novia.log"
  exit 1
}
echo "typed-IR only: a function with no lowering is J0010, the old switches opt out of nothing, --no-via-tir is refused for the JVM"
# A `slice[Byte]` crosses the host boundary as one bulk copy (D1521, #9245).
LYRIC_BIN="$lyric_bin" bash scripts/ci/slice-byte-benchmark.sh
# A `buffer[T]` of a scalar keeps a primitive array: an element write does not box (D1523, #8821).
LYRIC_BIN="$lyric_bin" bash scripts/ci/buffer-benchmark.sh
# A static host call the platform metadata does not declare is T0119 naming the member and class, not an internal error (I0002):
# the same message a member added by a newer Java or .NET release gets on an older one.
cat > "$work/nohost.l" <<'LYRIC'
package NoHost

import Std.Core

extern type Host = "java.lang.Thread"

func main(): Int {
  val x = Host.noSuchStatic(1)
  0
}
LYRIC
if "$lyric_bin" build --target jvm "$work/nohost.l" -o "$work/nohost.jar" > "$work/nohost.log" 2>&1; then
  echo "::error::a call of a host static method that does not exist was built"
  exit 1
fi
grep -q "error\[T0119\].*no static method 'noSuchStatic' of java.lang.Thread takes 1 argument" "$work/nohost.log" || {
  echo "::error::an unknown host static call was not reported as T0119"
  cat "$work/nohost.log"
  exit 1
}
echo "unknown host static call: T0119"
echo "jvm via-TIR e2e: ok"
