#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-e2e.sh - `lyric build --target dotnet --via-tir` end to end
# (docs/70 phase 4c, D961, D1510): the typed IR is the only body lowering, so a
# function it cannot lower is the build error I0004.
#
# Builds each fixture of scripts/ci/msil-via-tir/ with --via-tir, runs it under
# `dotnet`, requires the output and exit code the program is specified to print,
# and requires the build's census to report every function lowered from TIR (a
# fallback is a regression of the lowering, printed with its reason).
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

lyric_bin="${LYRIC_BIN:-./bin/lyric}"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir.XXXXXX")"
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

# build_and_run <name> tir: prints nothing; leaves $work/<name>.tir.out (stdout and the exit code) and .err.
build_and_run() {
  local name="$1" mode="$2"
  mkdir -p "$work/$mode"
  build_reporting "$work/$name.$mode.census.txt" --target dotnet --via-tir "scripts/ci/msil-via-tir/$name.l" -o "$work/$mode/$name.dll"
  local rc=0
  (cd "$work/$mode" && dotnet exec "$name.dll" > "$work/$name.$mode.out" 2> "$work/$name.$mode.err") || rc=$?
  echo "exit $rc" >> "$work/$name.$mode.out"
}

# check_fixture <name> <expected census> <expected output (printf format, including the exit line)>
check_fixture() {
  local name="$1" census="$2" expected="$3"
  build_and_run "$name" tir
  cat "$work/$name.tir.census.txt"
  grep -q "^msil via-TIR: $census functions lowered from TIR" "$work/$name.tir.census.txt" || {
    echo "::error::$name: expected the census '$census functions lowered from TIR'"
    exit 1
  }
  if grep -q '^  fallback:' "$work/$name.tir.census.txt"; then
    echo "::error::$name has a TIR fallback"
    exit 1
  fi
  printf -- "$expected" | diff -u - "$work/$name.tir.out"
  echo "$name: output as specified"
}

# check_tir_only <name> <expected census> <expected output (printf format, including the exit line)>
# For a program only the TIR lowering can compile: the build lowers every function from TIR and prints what the program is
# specified to print.
check_tir_only() {
  local name="$1" census="$2" expected="$3"
  build_and_run "$name" tir
  cat "$work/$name.tir.census.txt"
  grep -q "^msil via-TIR: $census functions lowered from TIR" "$work/$name.tir.census.txt" || {
    echo "::error::$name: expected the census '$census functions lowered from TIR'"
    exit 1
  }
  if grep -q '^  fallback:' "$work/$name.tir.census.txt"; then
    echo "::error::$name has a TIR fallback"
    exit 1
  fi
  printf "$expected" | diff -u - "$work/$name.tir.out"
  echo "$name: built only via TIR, output as specified"
}

# check_tir_correct <name> <expected census> <expected output (printf format, including the exit line)>
# For a program the retired AST lowering compiled to invalid IL: the build lowers every function from TIR and prints what the
# program is specified to print.
check_tir_correct() {
  local name="$1" census="$2" expected="$3"
  build_and_run "$name" tir
  cat "$work/$name.tir.census.txt"
  grep -q "^msil via-TIR: $census functions lowered from TIR" "$work/$name.tir.census.txt" || {
    echo "::error::$name: expected the census '$census functions lowered from TIR'"
    exit 1
  }
  if grep -q '^  fallback:' "$work/$name.tir.census.txt"; then
    echo "::error::$name has a TIR fallback"
    exit 1
  fi
  printf "$expected" | diff -u - "$work/$name.tir.out"
  echo "$name: built via TIR, output as specified"
}

# check_spec_only <name> <expected census> <expected output (printf format, including the exit line)>
# For a program the AST lowering does not compile correctly (or at all): only the via-TIR build is run; it lowers every function and prints
# what the program is specified to print.
check_spec_only() {
  local name="$1" census="$2" expected="$3"
  build_and_run "$name" tir
  cat "$work/$name.tir.census.txt"
  grep -q "^msil via-TIR: $census functions lowered from TIR" "$work/$name.tir.census.txt" || {
    echo "::error::$name: expected the census '$census functions lowered from TIR'"
    exit 1
  }
  if grep -q '^  fallback:' "$work/$name.tir.census.txt"; then
    echo "::error::$name has a TIR fallback"
    exit 1
  fi
  printf "$expected" | diff -u - "$work/$name.tir.out"
  echo "$name: built from TIR, output as specified"
}

# Scalar functions (docs/70 phase 4c, D961): arithmetic, comparisons, `if`, `match`, loops, calls.
# A function value that is not a lambda literal, for a parameter the host types as a delegate, is re-wrapped as that delegate (D1474, F0026 retired; a closed generic host member's delegate is closed with the declared type arguments, `Predicate<int>` of `List<int>.FindIndex`, D1477).
check_spec_only delegate_adapt "13 of 13" 'worker one\na[1]b[22]\nx<7>\niteration 5\n1\n-1\nexit 0\n'
# The default methods of an interface and the members of an `impl` of an extern CLR interface lower from TIR (D1473).
check_fixture ifacedefault "15 of 15" 'sq:16/48\ncustom rect/30\nsq:4\n1,2\nexit 0\n'
check_fixture externimpl "4 of 4" 'r:1\nr:2\nr:3\n3\nexit 0\n'
check_fixture cctor_inits "5 of 5" 'hello\n1.5\n7\n14\n2\ntrue\nx\nexit 0\n'
# Module-level values of the narrow and unsigned widths and a `Long`, hoisted into `.cctor` calls (the review of #10127).
check_fixture cctor_inits_widths "6 of 6" '200\n2000000003\n3\n8000000000\nexit 0\n'
check_fixture scalars "12 of 12" '10\n20\n500\n0\n10\n7\n20\n5\nfalse\n6000000000\n6\n6\n3628800\n35\n15\n4\nexit 0\n'
# Strings: literals, `+`, comparison, interpolation, `match` on strings, `println` of each scalar.
check_fixture strings "8 of 8" 'Hello, world\nabab\nneg\nzero\npos\nfirst\nsecond\nother\n-1\n0\n1\nneg,zero,pos,\nhey!\ntrue\nfalse\nx\ntrue\n\nexit 0\n'
# D163: checked arithmetic on Int and Long, the boundary values that do not overflow, then an uncaught overflow.
check_fixture overflow "8 of 8" '2147483647\n-2147483648\n-2147483648\n2147483647\n2147395600\n-2147483648\n-2147483648\n-2147483647\n9223372036854775807\n-9223372036854775808\n9223372030926249001\n-9223372036854775808\n-9223372036854775807\n-9223372036854775808\nexit 134\n'
# Records (D961): construction with defaults, field reads, nested records and `.copy`.
check_fixture records "7 of 7" '7\n11\n0\npt@x\n8\n4\n2\n3\nother\n8\nexit 0\n'
# A record constructed through an alias (#9602): named arguments and a default, single-file.
check_fixture alias_ctor "2 of 2" '11\n15\n5\nexit 0\n'
# Unions (D961): cases with and without payloads, `match` with bindings and guards, a record pattern in a case.
check_fixture unions "5 of 5" '27\n20\n15\n0\nbig circle\ncircle\nsquare\nrect\ndot\nempty\n12\ntrue\nfalse\nexit 0\n'
# Enums (D961): the cases as ordinals, `match` and `==`.
check_fixture enums "4 of 4" 'red\ngreen\nred\ntrue\nfalse\ntrue\nexit 0\n'
# Calls of functions of the bundled standard library (D961).
check_fixture xpkg "3 of 3" 'a/b\n9\n4\nexit 0\n'
# A record declared in the bundled standard library, built and read (D963).
check_fixture xrecords "4 of 4" 'k=v\nstring\nexit 0\n'
# `toString` of each scalar, interpolation of numbers, `println` of floating point (D964).
check_fixture tostring "7 of 7" '7,-7\n5000000000\ntruefalse\nq\n1.5/2.25\nn=3 s=x half=1.5\n3.14\n0.30000000000000004\n10000000000\nexit 0\n'
# Module-level `val`s: an inlined `Int` literal, a `String`, a `Double` and a `Long` static field (D965).
check_fixture globals "7 of 7" '100\n7\nhi there\n5\n5000000001\nexit 0\n'
# Instance methods a record declares in its body, and calls of them (D966).
check_fixture methods "6 of 6" '20\nfrom 10 by 5\nfalse\ntrue\n55\nexit 0\n'
# Records and unions nested in records and unions, with nested constructor patterns (D962).
check_fixture nested "4 of 4" '5\n10\n-1\n50\n1\nexit 0\n'
# `==` on arrays of records that compare by identity (a `var` field: no structural equality function, D1462) compares the elements by reference, as `==` on one
# record does (D1404); a lambda and a collection among functions that lower.
check_fixture fallbacks "7 of 7" '8\n2\n2\n7\n7\nexit 0\n'
# `List` values: `newList`, literals, `add`, `count`, indexing, `set`, `contains`, `removeAt` and `for` (D968).
check_fixture lists "8 of 8" '30\nbac\none1two2\n4\n100\ntrue\ntrue\nexit 0\n'
# Assignment to the `var` fields of a `ref record`, compound assignment on a field, and `String.length` (D969).
check_fixture fields "4 of 4" '21\nab!!\n6\n6\n0\n1\nexit 0\n'
# `impl` members, calls through an interface and on the concrete type (D970).
check_fixture impls "9 of 9" 'square 4 has area 16, scaled 48\nrect 2x5 has area 10, scaled 30\n26\n16\nrect 2x5\nexit 0\n'
# Unions declared in the bundled standard library: construction, parameters and `match` (D971).
check_fixture xunions "5 of 5" 'abc is not digits\n300 outside 0..255\n1\n2\n0\nexit 0\n'
# The standard library's generic `Option` and `Result` and an in-bundle generic union: construction, patterns, `?` (D972).
check_fixture options "11 of 11" '5\n0\n3\n0\nn3\nnone\nok 3\nerr bad x\nerr bad y\nunit ok\nno\n2\n9\nexit 0\n'
# A `?` after another operand returns with that operand on the stack: the hoist pass binds the operands ahead of it, so the function lowers (D972, D1169).
check_fixture propagate_operand "4 of 4" '14\nbad x\nexit 0\n'
# A `?` in an interpolation part and in an element assignment behind other operands (D1169).
check_fixture propagate_operand_nested "5 of 5" 'sum=7/7\nbad x\n11\nbad x\nexit 0\n'
# The checked narrowing `.toChar()` on `Int`, `Long`, `Double`, `Float` and `Byte`, and `String.codeUnitAt`; the surrogate faults (D-progress-1006).
check_fixture tochar "7 of 7" 'A\nB\nC\nD\n55295\nE\n233\nexit 134\n'
# A bare sibling call inside an `impl` member that writes no `self` (nichobbs/lyric-lang#8613, the 3c part 11 repro).
check_fixture impl_bare_call "7 of 7" 'abab\n54\n101\nexit 0\n'
# `UInt` and `ULong`: literals past the sign bit, the unsigned orderings and division, the checked `+`, `-` and `*`; the last call carries (docs/70 phase 4c part 10).
check_fixture unsigned "9 of 9" 'true\nfalse\ntrue\ntrue\ntrue\ntrue\ntrue\ntrue\ntrue\ntrue\n3000000000\n18000000000000000000\na=3000000000\nexit 134\n'
# Lambdas of the members a strict build drops (own type parameters of a generic record's members, D1485) are not counted: the lambdas of the next item keep the lift's numbers (#8284, D1489).
check_fixture lambda_after_erased_member "3 of 3" '5\n42\nexit 0\n'
# A host `Int16`, `UInt16`, `SByte` or `UInt32` result is `Int` or `Long`: an unannotated module-level `val` and local initialised from one (the F0047 case, D1489).
check_fixture host_short_val "6 of 6" '-1\n40001\n3000000001\n-6\n14\nexit 0\n'
# Instances of a generic async generator: the generator class and its MoveNext are synthesised from the instance's typed declaration, with no AST copy (D1452, D1489).
check_fixture genericgen "3 of 3" '14\n105\nexit 0\n'
# An `Int` or `Long` narrowed to a host `SByte`, `Int16`, `UInt16`, `UInt32` or `UInt64` argument, with the range check (D1451); the last call is out of range.
check_fixture narrowhost "1 of 1" 'true\nfalse\ntrue\ntrue\ntrue\ntrue\ntrue\nfalse\nexit 134\n'
# The unsigned chain `Byte < UInt < ULong`: zero-extending widenings, `toULong`, `toInt`, `Byte.toUInt` and logical shifts (docs/70 phase 4c part 10).
check_fixture unsigned_conv "9 of 9" '3000000000\n3000000000\n200\n255\n-1294967296\n187500000\n9223372036854775808\ntrue\nexit 0\n'
# The checked `ULong.toLong` (D278), `ULong.toDouble`, and `UInt.toLong`/`toDouble` zero-extended, over `Tir.Unsigned`'s `CvReinterpret` blocks (docs/70 phase 4c part 11); the last call panics.
check_fixture unsigned_checked "5 of 5" 'true\ntrue\ntrue\ntrue\ntrue\ntrue\nexit 134\n'
# Module-level values whose initialiser is a call are `__val_init_<name>()` methods the `.cctor` calls, in source order, lowered from TIR (docs/70 phase 4c part 19, D1346).
check_fixture module_vals "8 of 8" '10,15,25,1\n4\nfirstsecondthirdplain\nexit 1\n'
# A slice's `.toArray()` is the identity and lowers from TIR (docs/70 phase 4c part 19).
check_fixture slice_to_array "2 of 2" '12\n3\n7\nexit 0\n'
# An await in the first element of a list or slice literal lowers from TIR: the await-hoist pass binds it ahead of the literal (docs/70 phase 4c part 22, #10044).
check_fixture await_list_literal "5 of 5" '6\n2\n6\nexit 0\n'
# Value-generic type instances, toSlice of arrays of arrays and a Long index in an array element compound assignment lower from TIR (docs/70 phase 4c part 22, #10045).
check_fixture value_generic_arrays "5 of 5" '6\n11\n1\n42\nexit 0\n'
# A free generic called inside a member of a generic type at the type's own parameters (`Box[T].echo` calling `ident[T]`) is an owner instance: a static
# method of a generic class over the same parameters, called through the open instantiation (docs/70 phase 4c part 24, D1425).
check_fixture owner_instances "10 of 10" '41\n7\nhi\n2\nhi\nx\nexit 0\n'
# A member of a generic record that renders its type parameter (`toString(self.value)`): `UInt` and `ULong` are the CLR's `int` and `long`, so
# a reified `Box[UInt]` cannot tell the value was unsigned; `Box[UInt]` is a type of its own with its own copies of the members (D1525, D1555).
check_fixture layoutmember "15 of 15" '<x>\n<7>\n<3000000000>\n<200>\n<18446744073709551615>\n[<3000000000>]\n4\n3000000000/5\nplain\na/9\nexit 0\n'
# An `impl` of a generic record that renders its type parameter, reached directly and through an interface: `Box[UInt]` and `Box[Int]` are one
# CLR type `Box<int>`, so dispatch could not tell which member to run.  `Tir.Mono` makes `Box[UInt]` and `Box[ULong]` types of their own
# (docs/70 phase 4c, D1525, D1539, #10207): each class carries its `InterfaceImpl` and the member's instance, so a direct call, an interface
# call and the `ULong` maximum print what the language specifies, and `Box[Int]` stays the one reified type.
check_fixture layoutimpl "5 of 5" '<3000000000>\n<3000000000>\n<18446744073709551615>\n<7>\n<7>\nexit 0\n'
# Three instance records at once (a record of three fields, a record of two type parameters, a record holding another instance), each with an
# `impl` reached through an interface and directly, and structural `==` of an instance: pins the field and method rows of consecutive instance
# classes (D1539).
check_fixture layoutrecords "8 of 8" 'u:3000000000x2\n18446744073709551615/200\n[w:4000000000x3|3000000001]\nu:3000000000x2\n[w:4000000000x3|3000000001]\ni:7x1\ntrue\nfalse\nexit 0\n'
# A generic union whose `impl` renders its type parameter, reached directly and through an interface: `Wrap[UInt]` and `Wrap[Int]` are one reified CLR
# type, so an interface call could not tell which member to run.  `Tir.Mono` makes `Wrap[UInt]` and `Wrap[ULong]` unions of their own (docs/70 phase
# 4c, D1525, D1546, #10207): an abstract base carrying the interface and a class per case (a nullary case a singleton), so a direct call, an
# interface call, the `ULong` maximum, the nullary case and structural `==` print what the language specifies, and `Wrap[Int]` stays reified.
check_fixture layoutunion "5 of 5" '(3000000000 4000000000)\n(3000000000 4000000000)\n<18446744073709551615>\n-\n(7 8)\ntrue\nfalse\nexit 0\n'
# A `ref record` at a layout-divergent argument has identity equality, a value record at it field-wise equality (#10261).
check_fixture layoutrefrecord "5 of 5" 'false\ntrue\ntrue\nh3000000000 p3000000000\nexit 0\n'
# A generic interface implemented at layout-divergent arguments by a record and a union (D1557).
check_fixture layoutgeniface "18 of 18" '3000000000\ntrue\ni3000000000\nfalse\nu:18446744073709551615\n4000000000\nw-\nn5\nexit 0\n'
# A layout instance named by a signature, a field, a union case, a type argument, a module `val` or an async result (#10291).
check_fixture layoutsig "10 of 10" '<3000000000>\n<3000000000>\n<3000000000>\n<3000000000>\n<7>\n<3000000000>\n-\n<3000000000>\n<3000000000>\n<3000000000>\n<3000000000>\n<4000000000>\n<3000000002>\nexit 0\n'
# A `slice[Float]` passed for a host `Single[]` (`Marshal.Copy(float[], int, IntPtr, int)`): the resolver accepts the CLR's `System.Single` element for a `Float`
# and the crossing is the `float32[]` the slice is, read back through unmanaged memory (D1533, #10219).
check_fixture slice_float_host "6 of 6" '1069547520\n1074790400\n-1069547520\nexit 0\n'
# An `impl` of an interface for an `opaque type` of the build: the opaque class carries the impl methods and the interface, a direct call and a call through
# the interface reach the same method (#9038).
check_fixture opaque_impl "4 of 4" 'x\nx\nexit 0\n'
# A method of an interface with type parameters of its own: the slot erases them to `object`, the call boxes a value-typed argument and narrows the result, and the
# `impl` member is lowered with its parameters as `object` (docs/70 phase 4c part 24, D1426).
check_fixture iface_generic_methods "16 of 16" '5\n8\ntrue\n7\ns\n11\n15\nexit 0\n'
# The zero value of an array of a distinct scalar type and `==` of arrays of generic unions lower from TIR (docs/70 phase 4c part 24, D1430).
check_fixture array_distinct_option "1 of 1" '0/250\ntrue\nfalse\nexit 0\n'
# An `out` or `inout` argument of a method of a generic type is the address of the place, at the type's arguments (docs/70 phase 4c part 24, D1428).
check_fixture generic_byref_args "3 of 3" '7\nb\n5/9\nexit 0\n'
# A host call whose result is a narrow or unsigned CLI integer (`SByte`, `UInt16`, `UInt32`) lowers from TIR, widened as the AST lowering widens it (docs/70 phase 4c part 24, D1431).
check_fixture host_narrow_results "1 of 1" '-128\n65535\n4000000000\n4294967295\nexit 0\n'
# A `Self` result of a method of a generic type (`impl[T] I for Box[T]`) is the slot's erased `object`, narrowed by the call to the closed type (docs/70 phase 4c part 24, D1429).
check_fixture generic_self_result "3 of 3" '2\ny\nexit 0\n'
# Compound assignment to an element of a `Map` (`m[k] += v`) lowers from TIR (docs/70 phase 4c part 19, D1403).
check_fixture map_compound "1 of 1" '15\n-7\nabcd\nexit 0\n'
# Compound assignment to a range-refined variable or field: the result is range-checked before the store (docs/70 phase 4c part 22, #10049); the last call leaves the range.
check_fixture refined_compound "5 of 5" '3\n2\n10\n0.75\n3\nexit 134\n'
# Range patterns on Double and Float (a NaN matches none), a float constant pattern, List.toList and List.remove lower from TIR (docs/70 phase 4c part 22, #10047).
check_fixture float_patterns_lists "6 of 6" '1\n1\n0\n0\n1\ntrue\nfalse\n44\nexit 0\n'
# A Long index at an inout array element, a Byte module value and Int.toInt lower from TIR (docs/70 phase 4c part 22, #10047).
check_fixture index_widths "2 of 2" '4\n7\n42\n3\nexit 134\n'
# Generic functions at `UInt` and `ULong` past the sign bit: the instance's comparison and division are unsigned (docs/70 phase 4c part 19, D1311).
check_fixture generic_unsigned "5 of 5" 'true\n9223372036854775807\ntrue\n2147483647\nexit 0\n'
# A record `.copy` in a generic function and in a generic record: the shapes M0005/M0006 refused on the AST path (docs/70 phase 4c part 19, D1311).
check_fixture generic_copy "4 of 4" 'ab7\nx!3\nrs\nexit 0\n'
# Range patterns over `UInt` and `ULong` past the sign bit, `Byte.toLong` and `toString` of a `Byte` (docs/70 phase 4c part 11).
check_fixture unsigned_ranges "4 of 4" '1\n2\n3\n3\n1\n2\n3\n200\n255\nexit 0\n'
# Distinct and range subtypes: `from` (a range violation throws), the unwrap and `tryFrom` (docs/70 phase 4c part 10); the last call violates the range.
check_fixture distinct "6 of 6" '41\nok 7\nerr Age.tryFrom: value out of range [0, 150]\n10\nexit 134\n'
# Operators, derived arithmetic (re-wrapped through `from`), compound assignment, `toString` and `println` of distinct and range subtypes; the last call leaves the range (D1203).
check_fixture distinct_ops "7 of 7" 'true\nfalse\n1000\n3\n42\n100\n2.5\ntotal=3\nexit 134\n'
# A wire's generated `bootstrap` and exposed accessor are static calls from TIR (D1204).
check_fixture wire "2 of 2" 'svc/3\nexit 0\n'
grep -q '^  wires lowered from TIR: 1' "$work/wire.tir.census.txt" || {
  echo "::error::wire: the wire's bootstrap was not lowered from TIR"
  exit 1
}
# A `bootstrap` built from the TIR (D1445): a forward read, an unannotated `val`, a `bind`, a `match` initialiser, two exposed bindings.
check_spec_only wire2 "3 of 3" 'hello ann x1 none none 0 hello ann x1\nhello bob x5 some some 4 hello bob x5\nexit 0\n'
grep -q '^  wires lowered from TIR: 1' "$work/wire2.tir.census.txt" || {
  echo "::error::wire2: the wire's bootstrap was not lowered from TIR"
  exit 1
}
# A lambda in an initialiser that reads another binding captures it.
check_spec_only wire3 "1 of 1" 'hey!\nexit 0\n'
grep -q '^  wires lowered from TIR: 1' "$work/wire3.tir.census.txt" || {
  echo "::error::wire3: the wire's bootstrap was not lowered from TIR"
  exit 1
}
# A function without `pub` is a hidden export: the package carries `LyricHiddenAttribute` (D1205).
check_fixture hidden "3 of 3" '4\nexit 0\n'
[ -f "$work/tir/hidden.dll" ] && grep -aq "LyricHiddenAttribute" "$work/tir/hidden.dll" || {
  echo "::error::hidden: LyricHiddenAttribute is missing"
  exit 1
}
# Generic records of the build: the closed instance as a type, construction and a field read at `Int`, `String` and `UInt` (D1206).
check_fixture generic_records "5 of 5" '4\nx\n1\n3000000000\nexit 0\n'
# A refusal is the error I0004 (D1207, D1510): a program whose functions all lower builds.  No shape is refused any more (D1489: nothing is tolerated), so there is no program left to pin `I0004` with; the census check of every fixture below is what notices a function
# the lowering stops covering.
"$lyric_bin" build --target dotnet --via-tir scripts/ci/msil-via-tir/unsigned.l -o "$work/strict_ok.dll" > /dev/null 2> "$work/strict_ok.err" || {
  cat "$work/strict_ok.err"
  echo "::error::a program whose functions all lower was refused"
  exit 1
}
echo "a program whose functions all lower builds"
# The typed IR is the only body lowering (D1510): `--no-via-tir` is an error for dotnet that names the flag, and the old environment switches
# opt out of nothing.
if "$lyric_bin" build --target dotnet --no-via-tir scripts/ci/msil-via-tir/unsigned.l -o "$work/novia.dll" > "$work/novia.log" 2>&1; then
  echo "::error::--no-via-tir was accepted with --target dotnet"
  exit 1
fi
grep -q -- "--no-via-tir does not apply to --target dotnet" "$work/novia.log" || {
  echo "::error::--no-via-tir with --target dotnet was refused without naming the flag"
  cat "$work/novia.log"
  exit 1
}
LYRIC_MSIL_VIA_TIR=0 LYRIC_MSIL_TIR_STRICT=0 "$lyric_bin" build --target dotnet scripts/ci/msil-via-tir/fallbacks.l -o "$work/off.dll" > "$work/off.log" 2>&1 || {
  cat "$work/off.log"
  echo "::error::a program whose functions all lower failed to build with the old switches set"
  exit 1
}
echo "typed-IR only: --no-via-tir is refused for dotnet, LYRIC_MSIL_VIA_TIR=0 and LYRIC_MSIL_TIR_STRICT=0 are not read"
# An or-pattern whose alternatives bind a name lowers from TIR: the alternatives store into the same locals (D1276).
check_fixture or_binding "2 of 2" '5\n10\nexit 0\n'
# Host `Map` values and the `String` members `substring` and `contains` (D973).
check_fixture maps "7 of 7" '2\ntrue\nfalse\ntrue\nfalse\ntrue\nfalse\n1\nhe\nlo\ntrue\nfalse\nexit 0\n'
# A public callable's omitted parameter defaults lower from TIR.
check_fixture paramdefaults "3 of 3" 'x!\n6\nexit 0\n'
# More `String` members, `==` on an enum of the standard library and element assignment on lists and maps (D974).
check_fixture strings2 "7 of 7" 'HI\ntrue\nfalse\n2\n-1\naba\ntrue\nfalse\n42\nexit 0\n'
# `mapGet`, `isSome`, `isNone` and `unwrapOr`, lowered in place (D974).
# The instances of `mapGet` and the others `Tir.Mono` makes lower now that `tryGetValue` does (D1144); a strict program has no AST copy of a generic (D1489).
check_fixture stdgenerics "10 of 10" '7\n-1\ntrue\nfalse\nfalse\ntrue\ny\nnone\nexit 0\n'
# Generic functions called at concrete types: the `Tir.Mono` instances are lowered from TIR into `__TirInstances` classes (D975).
# A strict program has no AST copies (`ident__Int`, ...): every function is the typed IR's (D1489).
check_fixture generics "15 of 15" '42\nst\n1\nb\n7\ntw\n5\nw\n-1\n3\n22\nexit 0\n'
# `slice[T]` as a CLI array for scalar and `String` elements: literals, index reads, `length`, `for`, `append`, `concat`, `slice`
# and slices across function and record boundaries (D976, D1103).
check_fixture slices "10 of 10" '6\n4\n65\nabc\n9000000000\n505\n302\n24\nexit 0\n'
# slices of records and unions: the AST lowering's List<object> behind a T[]-typed signature (D1133).
check_fixture slices_listbacked "11 of 11" '6310\n2503\n36\n92\nexit 0\n'
check_fixture slices_listbacked_bounds "2 of 2" '10\n20\nexit 134\n'
# host members (static, constructor, instance, property read) planned by the code both lowerings share (D1134).
check_fixture hostcalls "15 of 15" '9\n5\nabcd\n5\nc.txt\n2\n0\nQ\nunset\n1069547520\n1.5\n0\ntrue\ntrue\nexit 0\n'
# reads of static host constants and fields (D1140).
check_fixture hostfields "6 of 6" '2147483647\n-9223372036854775808\ntrue\n[]\n2147483640\nexit 0\n'
# await of a call through an interface, in an async function and in main (D1142); the async methods of the `impl` are lowered from TIR too.
check_fixture asyncifaces "4 of 4" 'msaved\nm4,m5\nexit 0\n'
# operators on Byte (D1143).
check_fixture byteops "7 of 7" '200\n7\n255\n35\n5\ntrue\nfalse\nexit 134\n'
# `for` over a host collection (the IEnumerable protocol with disposal), with break, continue and return (D1146); the `@externTarget` stubs lower from their TIR types (D1163).
check_fixture hostiter "7 of 7" '12\n4\nalpha\nnone\nexit 0\n'
# `@externTarget` stubs emitted from their TIR types: static, instance and constructor targets, a `Unit` result, an overloaded member (D1163).
check_fixture externstubs "8 of 8" '9\n1024\nabcd\ntrue\nfalse\n2\nexit 0\n'
# A stub with a nullable reference result lowers from its TIR types, and its caller narrows the wrapper's `object` result to the `String` (D1163, D1273).
check_fixture externstubs_nullable "2 of 2" 'a/b\nnone\nexit 0\n'
# Instances of generic `@externTarget` functions over a closed generic host class lower from their TIR types; a strict program has no generic originals and no AST copies, so there is no fallback (D1166, D1489).
check_fixture externgeneric "16 of 16" 'true\nfalse\none\nnone\n7\n-1\n1\n2\n2\nexit 0\n'
# An instance whose signature is an extern alias of a `List` host class lowers from its TIR types: the closed `List<T>` is the one representation (D1449).
check_fixture externgeneric_list "3 of 3" '3\nexit 0\n'
# A stub with a function-typed parameter is the delegate type the member's metadata names; the lambda argument of its caller is built as that delegate, a closed `Func` or a named delegate over host types (D1353).
check_fixture externdelegates "9 of 9" 'task done\na<1>b<22>\nworker ran\njoined\nexit 0\n'
# The constructor, a method and a property of a closed generic host type (`List`1[System.Int32]`): the arity is that of the type's head, not of its type arguments (D1476, #10131).
check_spec_only externgeneric_closed "4 of 4" '2\nexit 0\n'
# A closed generic host type whose type argument is itself a closed generic (`Dictionary`2[Int32,List`1[Int32]]`): the arity is that of the head of the name (D1476, #10135).
check_spec_only externgeneric_nested "7 of 7" '2\ntrue\nfalse\nexit 0\n'
# `String + scalar` and `default()` at a list type, through the `mapGet` instance at a `List` value (D1145).
check_fixture strcat "8 of 8" 'n=42\nl=9000000000\nc=x\nb=true\nd=1.5\n2\n-1\nexit 0\n'
# host `byte[]` results and arguments as `slice[Byte]` (D1147).
check_fixture hostconv "4 of 4" 'aGVsbG8=\n131\nexit 0\n'
# `requires:` and `ensures:` on async functions (D1148): the last call violates a precondition.
check_fixture asynccontracts "3 of 3" '5\n10\n0\nexit 134\n'
# `mapKeys` and `mapValues` (the instances over the host's key and value views, D1149).
check_fixture mapviews "6 of 6" '3\n321\na;b;c;\nexit 0\n'
# `a ?? b` over a nullable host string, and the slice builtins with operands on the evaluation stack (D1160).
check_fixture coalesce "2 of 2" 'none\ntrue\nexit 0\n'
check_fixture slicepending "4 of 4" '326\n1013\n26\nexit 0\n'
# the `Unit` payload of a generic case bound by a pattern (D1161).
check_fixture unitpayload "4 of 4" 'ok\nbad!\nexit 0\n'
# `NativePtr[T]` is a `native int` (D1162).
check_fixture nativeptr "6 of 6" 'true\ntrue\nexit 0\n'
# tuples, destructuring let, union equality and map index reads (D1136).
check_fixture tuples "11 of 11" '7seven\n42\n123\n105\ntrue\nfalse\ntrue\ntrue\n42\ntrue\nfalse\n42\nexit 0\n'
check_fixture never "3 of 3" '42\nexit 134\n'
check_fixture implies "2 of 2" '4\n-3\nexit 134\n'
check_fixture stringindex "2 of 2" 'e\ny\nexit 134\n'
# `Byte` values, `slice[Byte]`, `List[Byte]` and `slice[String]` (D976).
check_fixture bytes "6 of 6" '1\n208\n255\n9000000000000\n250\nxyz\nexit 0\n'
# `.wrappingAdd`/`.wrappingSub`/`.wrappingMul`/`.wrappingNeg()` on the five integer types and `println` of a `Byte` (docs/70 phase 4c part 15).
check_fixture wrapping "10 of 10" '-2147483648\n0\n44\n255\n255\n4294967295\n18446744073709551614\n-2147483648\n1841309506\n200\nexit 0\n'
# A bare function used as a value (`apply(double, 5)`): a forwarding closure over the erased delegate ABI (docs/70 phase 4c part 15).
check_fixture funcrefs "12 of 12" '10\n14\n7\nhey!\nnote 1\nnote 2\nexit 0\n'
# A slice of a closed generic union (`slice[Option[Int]]`) (docs/70 phase 4c part 15).
check_fixture slicegeneric "4 of 4" '6\n3\n7\nexit 0\n'
# `await` of a host `Task` (`Std.Task.delay`), in a state machine and in a plain function (docs/70 phase 4c part 15).
check_fixture awaithost "4 of 4" '3\n4\nexit 0\n'
# `recv.field = value` on an instance of a generic record (docs/70 phase 4c part 15); the AST middle end's copies of the generic have no TIR body.
check_fixture genfieldset "4 of 4" '2\nb\n5\ny\nexit 0\n'
# `Set[T]`: `newSet`, `add`, `contains`, `remove`, `count` and a `for` over a set (docs/70 phase 4c part 15).
check_fixture sets "7 of 7" '2\ntrue\nfalse\ntrue\nfalse\n1\n2\n8\nexit 0\n'
# try/catch/finally (D1078): statement and value forms, `return`/`break`/`continue` out of protected regions (`leave`).
check_fixture trycatch "9 of 9" '10\n-1\n10\nafter\ncaught\nafter\nfinally\n100\nno return\nfinally\n7\nfrom body\nfrom catch\n508\ninner finally\n10\ninner finally\n-2\n10\ninner caught\n-3\nexit 0\n'
# defer (D1079): LIFO order, early return, `break`, panic unwind, `defer` with `try`.
check_fixture defer "6 of 6" 'body\nsecond deferred\nfirst deferred\ncleanup\n1\nnot early\ncleanup\n2\n33\nran on panic\ncaught\nouter defer\ndone\nexit 0\n'
# `requires:` and `ensures:` clauses as asserts in the body, the postconditions at every way out; the last call violates a
# precondition and both builds panic with the same message (D977).
check_fixture contracts "3 of 3" '5\n10\n0\n4\nexit 134\n'
# `out` and `inout` parameters (a managed pointer read with `ldind`, written with `stind`) and arguments that are locals, parameters
# and record fields (`ldloca`, `ldarga`, `ldflda`) (D978).
check_fixture outparams "9 of 9" '6c!\n111\n6\n12\n407\nright,left\nexit 0\n'
# Function values passed, returned and called from TIR (the erased `Func`/`Action` delegates of the AST lowering, D979) and the
# lambdas that make them (D1104).
check_fixture funcvalues "9 of 9" '18\nran\ntrue\n6\nhi bob!\n50\n0\n1\n201\nexit 0\n'
# Lambda expressions and closures (D1104): a closure class with typed capture fields, a heap cell per captured `var`, nested lambdas.
check_fixture lambdas "13 of 13" '6\nran\n0\n1\n15\n121\n16\n7\n36\n8\n24\nx3y2.5\nexit 0\n'
# A function whose body the typed IR holds has no AST body lowered and no lambda lifted out of it (D1515): the assembly of a program whose lambdas
# are all in plain functions holds no `__lambda_N` method.
check_fixture lambdas_plain "3 of 3" '7\n10\nexit 0\n'
if grep -aq "__lambda_" "$work/tir/lambdas_plain.dll"; then
  echo "::error::lambdas_plain: the assembly holds a lifted lambda for a function the typed IR lowers"
  exit 1
fi
echo "lambdas_plain: no lifted lambda stub for a function the typed IR lowers"
# The members of records, `impl` blocks, interfaces and protected types are built as headers too (D1516): no lambda is lifted out of one.
check_fixture lambdas_members "7 of 7" '6\n9\n18\n7\n21\nexit 0\n'
if grep -aq "__lambda_" "$work/tir/lambdas_members.dll"; then
  echo "::error::lambdas_members: the assembly holds a lifted lambda for a member the typed IR lowers"
  exit 1
fi
echo "lambdas_members: no lifted lambda stub for a member the typed IR lowers"
# A member of a generic record that no instance calls keeps its erased body (D1555), and the program runs.
check_fixture elided_unused_member "4 of 4" '<7>\nexit 0\n'
check_fixture lambda_edges "9 of 9" '11\n11\n18\n6\na!\n8\n2\n2\n4\nexit 0\n'
# A generic function whose lambda lowers in one round of the instance fixpoint and whose callee instance is dropped in the next: neither the
# instance nor its closure class is emitted (D1104).
check_fixture lambda_instances "5 of 5" '2\n42\n42\nexit 0\n'
# A function value made by one path is called by the other (D1104); with or-patterns that bind lowered (D1276) every function is on TIR.
check_fixture lambda_cross "9 of 9" '17\n13\nunit\n2\n2\n2\n102\nexit 0\n'
# Parameters, results, locals and fields of `extern type`s pass through TIR-lowered functions, and the members of the two structs (`DateTime.Year`,
# `TimeSpan.Minutes`) are called on their address (D1105, D1259).
check_fixture externtypes "7 of 7" 'kept \n2027\n5\nexit 0\n'
# Interface methods with an implicit receiver (`func handle(req: in Request): Response`): the interface as a parameter, result and
# local type and calls through it (D1106).
check_fixture ifaces_implicit "7 of 7" '200\nhello /a\n404\nmissing\n[log] hello /w\nexit 0\n'
# The `Option[Int]` `indexOf`/`lastIndexOf`, `Char.toInt`, `List.toArray`, the `message` of a caught exception (D1107) `newListWithCapacity` (D1120) and `default()` of a scalar or a reference type (D1121).
check_fixture builtins2 "9 of 9" '4\n-1\n3\n-1\n65\n7\np,q,\n7\n0.5\nfine\ntoo big: 5\nexit 0\n'
# `Result.value`, `Result.error` and `Option.value`, `hashCode`, `Char.toFloat`, `Nat` and `append`/`toList` of a slice of records (D1355).
check_fixture builtins_monad_nat "22 of 22" '3\n2/x\n2\n5\nbad\n9\ns\ntrue\n42\n7\n-1\ntrue\n12\n7\n65\n65\n5\nnegative\n8\nexit 0\n'
# An `in` parameter and a result of an inline range type: the entry check, the result check at tail, `if`, `match` and `return` positions, and the panic text (D1356).
check_fixture refined_params "6 of 6" '25\n2\n6\n3\n3\n2\n5\n3\nexit 134\n'
check_fixture refined_param_bad "2 of 2" '49\nexit 134\n'
# The bitwise methods of `Int` and `Long` and the wrapping `toByte` (D980).
check_fixture bitwise "6 of 6" '303\n20\n-256\n42949672967\n44\n255\n1\nexit 0\n'
# `slice(start, end)` outside the bounds panics with the AST lowering's message (D1103).
check_fixture slicebounds "2 of 2" '2\n4\nexit 134\n'
# A slice is a genuine array or a `List`-backed one (#2539): index reads, `length` and `for` over a slice an extern binding returned as a
# `List<object>` fall back to `IList` with the switch on as they do with it off (D1103).
for fast in slice_fastpath_listbacked_dotnet_self_test slice_fastpath_self_test; do
  if [ -f "lyric-compiler/lyric/$fast.l" ]; then
    "$lyric_bin" test --target dotnet "lyric-compiler/lyric/$fast.l" > "$work/$fast.on.txt" 2>&1 || {
      cat "$work/$fast.on.txt"
      echo "::error::$fast fails"
      exit 1
    }
    grep -q '^# fail  0' "$work/$fast.on.txt" || { echo "::error::$fast reports failures"; exit 1; }
    echo "$fast: builds and passes"
  fi
done
# Host generic structs (`ValueTuple`, `ValueTask`), generic static host methods, struct default arguments in scratch locals, instance members of
# a closed generic struct called on the receiver's address (D1465), and sets and maps of tuples, which the AST lowering holds as
# `HashSet<object>` and `Dictionary<object, object>` (D1466): each self-test builds strict, so a function the lowering refuses fails the build.
for strict_test in host_generic_value_self_test auto_ffi_self_test structural_equality_collections_self_test erased_receiver_narrowing_self_test; do
  "$lyric_bin" test --target dotnet "lyric-compiler/lyric/$strict_test.l" > "$work/$strict_test.strict.txt" 2>&1 || {
    cat "$work/$strict_test.strict.txt"
    echo "::error::$strict_test fails with strict mode on"
    exit 1
  }
  echo "$strict_test: builds and passes strict"
done
# The diagnostics of an `@externTarget` stub (F0015, F0027) survive strict mode: the stub is counted as lowered when its stub is built, which
# must not make the build drop the diagnostics of its own body.  The test compiles with the self-hosted compiler bundle.
LYRIC_LOAD_COMPILER=1 "$lyric_bin" test --target dotnet lyric-compiler/lyric/msil_codegen_diag_self_test.l > "$work/codegen_diag.strict.txt" 2>&1 || {
  cat "$work/codegen_diag.strict.txt"
  echo "::error::msil_codegen_diag_self_test fails with strict mode on"
  exit 1
}
echo "msil_codegen_diag_self_test: the extern stub diagnostics survive strict mode"
# Members of a closed generic host type read from source (`ValueTuple<int, int>.Item1`, `Equals`, `KeyValuePair<int, string>.Key`,
# `ValueTask<int>.Result`, D1478, #10114): a project package builds strict (the AST lowering reports T0121 for each), and the program prints the
# members' values.  A single-file build keeps the AST lowering's diagnostics, so the fixture is a project.
hostgeneric_dir="$work/hostgeneric"
mkdir -p "$hostgeneric_dir"
cp -r scripts/ci/msil-via-tir-hostgeneric/. "$hostgeneric_dir/"
hostgeneric_lyric="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
(cd "$hostgeneric_dir" && "$hostgeneric_lyric" build --manifest lyric.toml --target dotnet -o "$hostgeneric_dir/out.dll" > "$work/hostgeneric.build.txt" 2>&1) || {
  cat "$work/hostgeneric.build.txt"
  echo "::error::the generic host member fixture fails with strict mode on"
  exit 1
}
printf '3\n4\ntrue\n7\nseven\n9\n' | diff -u - <(cd "$hostgeneric_dir" && dotnet exec out.dll)
echo "msil-via-tir-hostgeneric: members of closed generic host types lower strict and print as specified"
# A lambda nested in a lambda inside a member of a generic record (D1404): the member is lowered from the typed IR, so the enclosing lambda's lifted
# body is dead and the inner lambda's closure class is never built; a strict project package builds and prints the captured values.
nestedlambda_dir="$work/nestedlambda"
mkdir -p "$nestedlambda_dir"
cp -r scripts/ci/msil-via-tir-nested-lambda/. "$nestedlambda_dir/"
nestedlambda_lyric="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
(cd "$nestedlambda_dir" && "$nestedlambda_lyric" build --manifest lyric.toml --target dotnet -o "$nestedlambda_dir/out.dll" > "$work/nestedlambda.build.txt" 2>&1) || {
  cat "$work/nestedlambda.build.txt"
  echo "::error::the nested lambda fixture fails with strict mode on"
  exit 1
}
printf '5\n5\nfive\n' | diff -u - <(cd "$nestedlambda_dir" && dotnet exec out.dll)
echo "msil-via-tir-nested-lambda: lambdas nested in a generic record member lower strict and print as specified"
# A trailing `if`/`match` whose every path `return`s under `ensures:`: no store of the missing value (D977).
check_fixture retensures "3 of 3" 'non-negative\nnegative\nred\nblue\nexit 0\n'
# `async func`s: the MoveNext body of the state machine is lowered from TIR (D1087); `main` awaits from a plain function (D1090).
check_fixture asyncs "11 of 11" '10\n10\n9\n4\nbig!\nsmall 2\nchecked\nyes\nchecked\nno\nexit 0\n'
# try/catch/finally and defer inside async funcs (D1088): an await after a `defer` re-enters its region through the region's own
# dispatch, and the deferred block runs once, at the end.
check_fixture asyncs_region "10 of 10" '5\n0\nfinally ran\n3\nafter first await\ndeferred once\n5\ninner deferred\nouter deferred\n5\ncleanup\n6\ncleanup\n3\n205\n7\nexit 0\n'
# A `defer` whose block awaits (D1089, #9502): the block runs after the region; return, break, continue and a panic continue after it.
check_tir_only asyncs_defer_await "9 of 9" 'deferred await 8\n3\ndeferred await 8\n0\nfell off\n30\nsecond declared\nfirst declared\n4\n204\ninner 1\ninner 2\nouter\n2000\ncleanup after panic\ncaught the panic\nexit 0\n'
# Lambdas in `async func`s (D1298): captures kept across an `await`, a captured `var`, a nested lambda, a `Unit` lambda, a
# lambda passed on and one in an async generator; the AST lowering's lifted bodies of a function the TIR took are stubs.
check_fixture async_lambdas "9 of 9" '14\n7\n22\n15\n> one\n> two1\n5\n10\nexit 0\n'
# An async function the typed IR holds has no AST body lowered, scanned or prepared (D1517): no lambda stub is lifted out of one.
if grep -aq "__lambda_" "$work/tir/async_lambdas.dll"; then
  echo "::error::async_lambdas: the assembly holds a lifted lambda for an async function the typed IR lowers"
  exit 1
fi
echo "async_lambdas: no lifted lambda stub for an async function the typed IR lowers"
# Generic interfaces and their impls (D1299): a closed interface type as a parameter, calls through it, an `impl` of a generic
# interface for a non-generic record, and a generic `impl` over a generic record and a generic union called on a closed receiver;
# a strict program has no AST copy of `readAny` (D1489).
check_fixture generic_ifaces "16 of 16" '40\n41\n5\nfive\nsix\n8\n15\nlbl\nlbl:tagged\nexit 0\n'
# The members of an `impl` of a non-generic union and calls of them (D1313).
check_fixture impl_union "5 of 5" '3\n16\n32\nexit 0\n'
# A generic union's `impl` member called directly at a closed, non-instance argument and from inside its own erased body (#10267).
check_fixture union_impl_calls "3 of 3" 'wrap:5\n(1 (2 3))\nexit 0\n'
# The bodies of the members of a generic type (D1312): a method declared in a generic record's body and the members of an `impl` of a
# generic interface for a generic record and a generic union, and (D1314) the lambdas in them, hosted by closure and cell classes
# generic over the type's parameters; a strict program has no AST copy of `readAny` (D1489).
check_fixture generic_members "14 of 14" '5\nfive\nsix\nseven\n5\n8\n5\n2\nz\n5\nseven\ntrue\nseven\n5\nexit 0\n'
# A `List` of tuples as a parameter and a result, which the AST lowering registers as `object` (D1315, #9738).
check_fixture list_tuples "4 of 4" '3\nab\nexit 0\n'
# The conversion methods of `Char` and `Byte` and the bitwise methods of a host enum (D1316).
check_fixture conv_misc "9 of 9" '65000000000000\n65.5\n65\n3.5\n8\n44\ntrue\ntrue\nexit 0\n'
# `==` and `!=` on lists of scalars, strings and unions (D1319).
check_fixture list_eq "7 of 7" 'true\nfalse\nfalse\nfalse\ntrue\ntrue\nfalse\nexit 0\n'
# Refined `Long`, `Double` and `Float` locals: the range check (a `Long` or `Double` bound, a negative bound, an exclusive upper bound) and the panic text; the last call violates a `Double` range (D1344).
check_fixture refined_numeric "6 of 6" '42\n0.25\n3\ntrue\n-10\n1.999\nexit 134\n'
# Extern stubs declared with a bracket-suffixed alias (`List<string>`) take the closed generic type of the member from TIR (D1341).
check_fixture extern_alias "4 of 4" '2\nexit 0\n'
# A slice of records or unions through an erased function value, as a parameter and as a result: the `List`-backed value is left as it is (D1366).
check_fixture erased_slice "7 of 7" '3\n1\n2\nexit 0\n'
# A scalar slice an erased function value returns is copied into a genuine array by one `CopyTo` call, so an operand pending
# (`1 + g(7).length`) is no obstacle (D1366, D1404).
check_fixture erased_scalar_slice_pending "3 of 3" '3\nexit 0\n'
# `toString` of a host value type: a `DateTime` in the ISO round-trip form and a `Decimal` through `IFormattable` with the invariant culture (D1363).
check_fixture host_tostring "3 of 3" '1970-01-01T00:00:00.0000000Z\n1970-01-02T00:00:00.0000000Z\n1234.50\nexit 0\n'
# `assert(cond)` with no message panics with "assertion failed"; with a message, that message (D1365).
check_fixture assert_plain "3 of 3" '2\n3\nexit 134\n'
# Compound assignment to a field of a generic record: a read of the closed field, the operator, a store (D1364).
check_fixture generic_field_compound "4 of 4" '2\n15\nhi!\nexit 0\n'
# A slice of a host class (`Task[]`, `Assembly[]`): a local, a `toArray()` result, a host call's parameter and result, `length` and a `for` (D1342).
check_fixture host_slices "7 of 7" '0\ntrue\n2\n0\n2\nexit 0\n'
# A slice of `System.Object` is a genuine `object[]` at a host call, as a literal and as a parameter: `MethodBase.Invoke` through a stub and through a member call (D1353).
check_fixture host_object_slice "5 of 5" '0\n2\ninvoked\n1\nexit 0\n'
# An extern stub whose result is a `ValueTask<T>` alias takes the closed generic value type from TIR (D1343).
check_fixture valuetask_stub "2 of 2" 'stub declared\nexit 0\n'
# A lambda for a host delegate over host types whose result is a `ValueTask<T>` is built as the closed delegate (`SocketsHttpHandler.ConnectCallback`, D1353).
check_fixture host_delegate_valuetask "6 of 6" 'callback set\nexit 0\n'
# A member with type parameters of its own, at closed owner and own arguments, gets a monomorphised instance in the instances package (D1320).
check_fixture own_params "5 of 5" '5\n1\n4/k\n5/7\n5/3\nexit 0\n'
# `main` with parameters is no hidden export: the function list and the AST rule agree on it (D1486).
check_fixture main_args "1 of 1" '0\nexit 0\n'
# A `var` of type `Unit` (D1315).
check_fixture unit_vars "3 of 3" '1\n-1\n10\n3\nexit 0\n'
# An `async` function with a `Unit` parameter: the AST lowering emits invalid IL for the state machine (an `object` field read as a value); a `Unit` parameter has no local from TIR (D1333); the plain function that calls it blocks on the task (D1334).
check_tir_correct async_unit "3 of 3" '5\nexit 0\n'
# A call of an async function in a plain function blocks on its task, as the AST lowering does (D1334).
check_fixture async_plain "3 of 3" '4\n9\n8\nexit 0\n'
# A `return` in an `if` branch or a `match` arm operand behind another operand: the AST lowering emits invalid IL for both (D1169).
check_tir_correct propagate_operand_return "6 of 6" '3\n100\n14\nbad x\nbad x\nexit 0\n'
# `scope`, `spawn` and the handles `await` joins, and the blocking `await` from a plain function (D1090).
check_fixture spawns "12 of 12" '14\n11\nhey!\nspawned\n42\n22\n18\nblocking\n16\nmain!\nexit 0\n'
# Async generators (D1091): the MoveNext body of the generator class is lowered from TIR (yield in loops, `try`/`finally`, after a `defer`,
# dispose by an early `break`, a blocking await); `main`'s `for` over a generator (a plain function) is lowered from TIR too, with its enumerator
# disposed on every exit from the loop (docs/70 phase 4c part 15).
check_fixture generators "10 of 10" '6\n1\n2\n3\n4\n0\n20\n40\n60\na\nbb\nccc\n1\n2\nguarded finally\n3\n10\n20\ndeferred ran\n1\nguarded finally\n10\ndeferred ran\n0\n1\n2\n3\nexit 0\n'
# Loops wholly inside `finally` and `defer` bodies keep their `break`/`continue` as branches inside the handler (D1080).
check_fixture finallyloops "3 of 3" '9\n106\n100\nexit 0\n'
# Loop `invariant:` clauses (D1212): `Tir.Loops` lowers them to asserts, so a function with one no longer falls back; the last call violates one.
check_fixture loopinvariants "5 of 5" '6\n6\n100\n2\nexit 134\n'
# An aggregate built in a generic body from a parameter-typed value at `array[2, Int]` owns a copy (#9760, D1215): the fixed arrays lower from TIR
# (D1241), so no function is left on the AST path: a strict program has no AST copy of a generic (D1234, D1489).
check_fixture arrayagg "9 of 9" '1\n1\n1\n1\nexit 0\n'
# Slices of slices of a scalar or `String` (each element a genuine array behind the `List` that holds the slices), and a protected type
# with no fields (D1209).
check_fixture slice_of_slices "7 of 7" '5\n5\ny\n7\n2\n6\n2\n4\n3\nexit 0\n'
# `array[N, T]` as a `List[T]` (D167): bounds-checked reads and writes with the AST lowering's panic text, `length`, `toSlice`, the zero value,
# a stored array that owns a copy, a record `.copy` that carries its array over as a copy, an array element as an `inout` argument, `+=` on an
# element, `==` of two arrays, a `Long` index and a `for` loop (D1241); the last read panics.
check_fixture fixed_arrays "5 of 5" '9\n4\n14\n0 100\n4\ntrue\n7 9\n11\n9\ntrue\nfalse\n9\n1.5\n14\ntrue\nexit 134\n'
# Arrays of arrays (D1242): a stored array copies each element array, the zero value fills element arrays and record elements, a record `.copy`
# carries a nested array over as a copy and `toSlice` of an array of arrays.
check_fixture nested_arrays "3 of 3" '0 9\n5 14\n4 8\n0 false\n2\nexit 0\n'

# `buffer[T]` as the copy-on-write handle (D1243, docs/67 section 4.4): element reads and writes, copies, `for`, `inout` and `Std.Buffer`.
# A strict program has no AST copies of the generic `Std.Buffer` functions (D1489).
check_fixture buffers "18 of 18" '1 7 50 1\n16 24 3\n1 99\n301000\n1 41 40\n2.5 0\n5 4 -1 5\n4 0 0\nexit 0\n'
# Equality of arrays of strings, unions and arrays (D1244).
check_fixture array_eq "4 of 4" 'true false\nfalse true\ntrue false\nexit 0\n'
# `String.normalize`, `String.isNormalized` and `List.indexOf`/`lastIndexOf` (D1244).
check_fixture string_list_builtins "5 of 5" 'false 1 true\n0 2 -1\nexit 0\n'
# A `func(): Never` value is an `Action` and a call through it ends the path (D1253); a function with a refined parameter is checked on entry from TIR (D1356).
check_fixture never_refined "4 of 4" '7\n7\nexit 134\n'
# A value checked against an inline `Int` range lowers from TIR; a violation panics with the AST path's text (D1254).
check_fixture range_check "4 of 4" 'false\n8080\n10\nexit 134\n'
# Function values through erased positions (a `List` of them, an `Option` of one, a function over functions, a slice a function value returns) (D1273).
check_fixture erased_funcs "5 of 5" '3\n5\n-1\n18\n3\nexit 0\n'
# A generic record of the standard library (`MapEntry[String, String]`) is built, read and carried through `mapEntries` (D1274).
check_fixture std_generic_record "5 of 5" 'ab\nx=1;\nexit 0\n'
# Two packages declare a type of one short name (`Msg`) and both reach one generic (#9879, D1280): each type has its own copy
# (`unbox__Same_A_Logic_Msg`, `unbox__Same_B_Logic_Msg`), where one shared copy was an invalid program. The same project runs
# on the JVM in jvm-via-tir-e2e.sh and on native in native-via-tir-e2e.sh, with the same output.
build_reporting "$work/samename.census.txt" --manifest scripts/ci/jvm-via-tir/samename/lyric.toml --target dotnet --via-tir -o "$work/samename.dll"
cat "$work/samename.census.txt"
dotnet exec "$work/samename.dll" > "$work/samename.out"
printf '1\nx\n3\nx!!\n' | diff -u - "$work/samename.out"
# Every package is strict (D1404): none runs the AST monomorphiser, so there are no AST specialisation copies and no fallback at all.
if grep -q '^  fallback:' "$work/samename.census.txt"; then
  echo "::error::samename has a TIR fallback"
  exit 1
fi
echo "samename: output as specified"
# An or-pattern whose alternatives bind the same names, a float literal pattern and a `Unit` binding (D1276).
check_fixture patterns_misc "6 of 6" '3\n4\n0\nhalf\none\nother\ntenth\nhalf\nother\nnoted\n7\nexit 0\n'
# `==` and `!=` on instances of a generic union are the structural `Object.Equals` of the case classes (D1277).
check_fixture option_eq "3 of 3" 'true\nfalse\ntrue\nfalse\ntrue\nfalse\nexit 0\n'
# Arithmetic on a range-typed operand is of the underlying type and is checked where it is assigned, so the fourth increment of a
# variable in `0 ..= 3` panics (D1281); a sum bound to an unrefined `val` and a negation are not checked.
check_fixture rangearith "4 of 4" '3\n11\n-2\nexit 134\n'
# A `Unit` parameter is the `object` of the AST lowering's signature that nothing reads, and a `Unit` argument is evaluated for its effects and passed
# as `null` (D271, D1284).
check_fixture unitparam "5 of 5" '8\n7\neffect\n7\n3\nexit 0\n'
# Generics at `Unit`, a `Unit` field, a function value over `Unit` and a captured `Unit` local (D1450); the generic originals the AST middle end copies have no TIR body.
check_fixture unitgeneric "8 of 8" '()\neffect\n()\napplied\n5\nexit 0\n'
# A value that never exists read at the type its use gives it (`CvFromNever`): the operand ends the path and no value is made (D1284).
check_fixture nevermatch "3 of 3" 'stop\n5\nelse\nexit 0\n'
# A host overload chosen from a `Float` argument (D1374): the `Single` overload is the exact fit, not the widening to `Double`.
check_fixture host_float "5 of 5" '2.5\n1.5\n2.5\n3\nexit 0\n'
# The members of an `impl` called on a record whose field default is a call (the `Stubbable` stub record's `makeStubCounter()`), and an
# `await` of an `impl` member of the stub (D1376).
check_fixture stub_impl_call "7 of 7" '7\nfound\nexit 0\n'
# An unawaited call of an async function in an async function is made an explicit `await` by the typed IR builder, so the await-hoist pass moves the
# operands ahead of it off the evaluation stack (`"<" + label(5) + ">"`, D1377).
check_fixture implicit_await_operand "5 of 5" '<n5> 9\nexit 0\n'
# An async `match` arm that binds through a nested constructor, tuple or `@` pattern and then awaits (docs/70 phase 4c part 23, D1416).
check_fixture async_match_nested "4 of 4" 'a7\nnone\n4/4\nexit 0\n'
# A generic function with a `?` in an operand that follows another operand: each instance is lowered from the hoisted package (docs/70 phase 4c part 23, D1417).
check_fixture generic_instance_try "7 of 7" '4\nb\n6\nexit 0\n'
# An `inout Self` argument of a local through the erased `object&` slot, derived record operators in generic bodies and a compound assignment whose value awaits
# (docs/70 phase 4c part 23): every function is lowered from TIR, the generic originals having no AST body to keep (D1489).
check_fixture erased_inout_derived "7 of 7" '12\n11 22\n3 4\n39\nexit 0\n'
# `.toSlice()` of a bracket literal and `slice(start, end)` of a slice of classes or functions; the last call leaves the range (docs/70 phase 4c part 23, D1423).
check_fixture slice_builtins "6 of 6" '8\n223\n18\n1115\nexit 134\n'
# `val Only(n, hue) = t`, a constructor pattern of a union with one case (docs/70 phase 4c part 23, D1418).
check_fixture let_ctor "3 of 3" '60\n50\nexit 0\n'
# A field of a generic record passed as an `inout` argument (docs/70 phase 4c part 23, D1427).
check_fixture generic_field_byref "3 of 3" '42\nhi!\nexit 0\n'
# An `if` or `match` operand whose arm awaits as the first element of a tuple (docs/70 phase 4c part 23, D1424).
check_fixture await_tuple_first "7 of 7" '1001\n6\n1002\n7\nexit 0\n'
# An async generic called at a value type and at a reference type (`identity[Int]`, `identity[String]`, `firstOf[String]`): each instance
# `Tir.Mono` made is the MoveNext body of the AST copy of the generic that has its types, and the callers call that copy's kickoff (D1378).
check_fixture async_generic_instance "5 of 5" 'answer 42 x\nexit 0\n'
# An operator on a host `short` result and an `Int` (D1390): `System.Int16.Parse(s) + 1`, the .NET counterpart of the JVM's hostshortop (D1373).
check_fixture host_short_op "6 of 6" '42\ntrue\nfalse\n15\n42\n7\nexit 0\n'

# A `for` over an async generator or a host collection whose body suspends, in an `async func` (docs/70 phase 4c part 25, D1439).
check_fixture async_for_enumerators "7 of 7" '10\n60\n3\ngot 1\ngot 2\ngen finally\nafter loop\nexit 0\n'
# An `async func` whose typed-IR state machine needs more fields than the AST pre-scan predicts (a loop keeps every local live across two awaits, as in `lyric-search`'s `msAwaitTask`): the build reruns with the exact count (D1490) and lowers it, no fallback.
check_fixture async_fields_exceed "4 of 4" 'disposed\ndisposed\ndisposed\ndisposed\ntb3\nexit 0\n'
# A captured `var` passed to an erased `inout Self` parameter: the cell holds an `object` and its address is the argument (docs/70 phase 4c part 25).
check_fixture captured_inout_cell "7 of 7" '100100\n5\n305\nexit 0\n'

# The singles of the strict census (docs/70 phase 4c part 27, D1453): a `Never` operand of an interpolation and of a tuple, `spawn` of an operand that
# is not a call, a record pattern of a generic record of the build, an `inout Self` record field reached another way, an `inout` parameter a lambda
# captures.
check_fixture long_tail27 "8 of 8" 'interp\ntuple\n4\n3\ns\nother\n11\n11\n1\n5\nexit 0\n'
# Value-generic protected types are one class per length (`Ring[3]` is `Ring__V3`, with a type argument beside the length a generic class `Slots__V2`),
# a buffer of arrays and an array of buffers copy as D226 says, `==` of arrays of records and of options holding arrays is structural, the carried array
# of a generic record's copy is its own, and the overloads of a generic record's method are each their own method (docs/70 phase 4c part 28, D1462).
check_fixture long_tail28 "15 of 15" '3\n18\na2\n0\n14\n1\n7\ntrue\ntrue\ntrue\nfalse\n4012\n3001\n10\n99\nexit 0\n'
# A compound assignment to a range-typed array, list or map element is checked after the operation (`element must be in Int range 0 ..= 10`), as the
# AST path's assert is; the last statement leaves the range (docs/70 phase 4c part 28, D1464, closes #10049).
check_fixture refined_elem_compound "2 of 2" '2\n6\n0\nexit 134\n'
# A `Map` field of a generic type is the field's slot type with the type's arguments substituted (docs/70 phase 4c part 28, D1463).
check_fixture generic_map_field "7 of 7" '2\n10\ntrue\nexit 0\n'

# `a == b` at a type parameter instantiated at a record calls the builder's `__lyric_eq_P`, emitted from the typed IR (docs/70 phase 4c part 25, D1448).
check_fixture eq_helper "3 of 3" 'true\nfalse\nexit 0\n'
# `a == b` at a type parameter instantiated at a generic record whose argument is a `Double`, a `List` or a record of them: the instantiated equality function, with the `NaN` rule on a
# `Float`/`Double` leaf (D172) and a `List` compared by contents (docs/70 phase 3c, #9500).
check_fixture recordeqargs "14 of 14" 'true\ntrue\nfalse\nfalse\ntrue\nfalse\ntrue\nfalse\ntrue\ntrue\nfalse\ntrue\ntrue\nexit 0\n'
# `==` through a type parameter at a tuple, union, distinct type or array, alone or in a generic record (#10245).
check_fixture shapeeqargs "14 of 14" 'true\nfalse\nfalse\ntrue\ntrue\nfalse\ntrue\nfalse\ntrue\nfalse\ntrue\ntrue\ntrue\ntrue\ntrue\nexit 0\n'

# `toString` of a consumer's record through a library's generics, a `List` among them (#8652).
build_reporting "$work/xs.err" --manifest scripts/ci/xpkg-show/lyric.toml --target dotnet -o "$work/xs.dll"
printf 'P(x = 1)\n[P(x = 2)]\nWrap(value = P(x = 3))\nSome(value = P(x = 4))\n(P(x = 5), a)\n' | diff -u - <(dotnet exec "$work/xs.dll")
echo "xpkg-show: output as specified"
# An `out` or `inout` local ahead of an argument that returns (`?`) or awaits (docs/70 phase 4c part 25, D1441).
check_fixture byref_before_exit "11 of 11" 'ok 7\nok 4\nerr bad\n8\nexit 0\n'

# A call of an `impl` member of a protected type, on the type and through the interface (docs/70 phase 4c part 25, D1440).
check_fixture protected_impl_calls "4 of 4" '5\n17\n10\nexit 0\n'

# `print` of a scalar, `xor` of two `Bool`s and `String + range subtype` (docs/70 phase 4c part 25, D1442).
check_fixture scalar_forms "2 of 2" '42true1.5\ntrue\nfalse\nage 42\nexit 0\n'

# `==` on tuples, sets, maps and lists of lists or doubles (docs/70 phase 4c part 25, D1442).
check_fixture structural_eq "6 of 6" 'true\nfalse\ntrue\nfalse\ntrue\nfalse\ntrue\ntrue\nfalse\nexit 0\n'

# The members of a protected type with fields (an `entry` and a `func`, a generic type, a `when:` barrier with a `requires:`) hold the instance lock and
# are lowered from the typed IR (D1392); the last call's `requires:` fails at once, before the barrier is waited on (docs/08 section 8.2).
check_fixture protected_members "11 of 11" '3\n-1\n3\ncaught\n4\ntrue\n7\n7\nfalse\nb\nexit 134\n'
# Two type parameters, a `Unit` result, a record argument and an await in a loop (docs/70 phase 4c part 21).
check_fixture async_generic_more "8 of 8" 'discarded\ndiscarded\ntag 7 63\nexit 0\n'
# The same program as a project: the AST monomorphiser is skipped, so no AST copy of an async generic exists and each instance is a state machine
# synthesised from its typed declaration (D1391).
LYRIC_MSIL_VIA_TIR=1 \
  build_reporting "$work/agskip.census.txt" --manifest scripts/ci/msil-via-tir/async_generic_skip/lyric.toml --target dotnet --no-restore \
  -o "$work/agskip.dll"
cat "$work/agskip.census.txt"
grep -q "^msil via-TIR: 8 of 8 functions lowered from TIR" "$work/agskip.census.txt" || {
  echo "::error::async_generic_skip: expected 8 of 8 functions lowered from TIR"
  exit 1
}
dotnet exec "$work/agskip.dll" > "$work/agskip.out"
printf 'discarded\ndiscarded\ntag 7 63\n' | diff -u - "$work/agskip.out"
if grep -qa "pairOf__" "$work/agskip.dll"; then
  echo "::error::async_generic_skip: an AST copy of an async generic exists"
  exit 1
fi
echo "async_generic_skip: output as specified, no AST copy"
# An async function bound to a local and awaited through it: `val g = fetchOne; await g()`, with parameters, a `Unit` result, an implicit await (`val t = g()`) and in a generic
# instance (the state machine holds a local of a function type; docs/70 phase 4c part 22, D1402).  Strict only: the AST path fails these with T0115 (it
# is being deleted, #8613), so the program is built from the typed IR (a strict build skips the AST monomorphiser) and run.
LYRIC_MSIL_VIA_TIR=1 \
  build_reporting "$work/asyncfv.census.txt" --manifest scripts/ci/msil-via-tir/async_func_values/lyric.toml --target dotnet --no-restore \
  -o "$work/asyncfv.dll"
cat "$work/asyncfv.census.txt"
grep -q "^msil via-TIR: 8 of 8 functions lowered from TIR" "$work/asyncfv.census.txt" || {
  echo "::error::async_func_values: expected 8 of 8 functions lowered from TIR"
  exit 1
}
dotnet exec "$work/asyncfv.dll" > "$work/asyncfv.out"
printf '8\n12\n7\na\nunit value\n' | diff -u - "$work/asyncfv.out"
echo "async_func_values: an async function value awaited through a local runs as specified"
# A lambda that captures the parameters of an `async` member of an `impl` and is passed to a generic (`sort`): the AST monomorphiser is skipped, so the
# AST body of the member is dead (its call of the generic has no AST copy) and the lambda lifted out of it must be dead too (D1393).
LYRIC_MSIL_VIA_TIR=1 \
  build_reporting "$work/implam.census.txt" --manifest scripts/ci/msil-via-tir/impl_lambda_strict/lyric.toml --target dotnet --no-restore \
  -o "$work/implam.dll"
dotnet exec "$work/implam.dll" > "$work/implam.out"
printf '111\n' | diff -u - "$work/implam.out"
echo "impl_lambda_strict: output as specified"
# The `internal` raw-handle accessors of `Std.Tls` (`Identity.rawHandle`, `Certificate.rawHandles`) have a callee in the per-package build of
# the kernels that call them (D1375): `Std.TcpHost` and `Std.HttpHost` build under strict mode, where a refused function is the error `I0004`,
# and no function is counted as a fallback.  A build, not a census: it fails by itself if the accessors stop resolving.
tlsdir="$work/tls-accessors"
mkdir -p "$tlsdir/out"
cat > "$tlsdir/driver.l" <<'DRV'
package MsilTlsAccessors
import Std.Tls
import Std.TcpHost
import Std.HttpHost
func main(): Unit { }
DRV
if ! LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" --internal-perpackage-build "$tlsdir/driver.l" "$tlsdir/out" --target dotnet \
  > "$tlsdir/log" 2>&1; then
  tail -20 "$tlsdir/log"
  echo "::error::the per-package build of Std.TcpHost and Std.HttpHost fails under strict mode"
  exit 1
fi
if grep -E 'I0004|rawHandle' "$tlsdir/log"; then
  echo "::error::a Std.Tls raw-handle accessor is a fallback in a per-package build"
  exit 1
fi
echo "tls accessors: the sibling kernels build under strict mode"
# A `ULong` index of a fixed-size array is checked at 64 bits and the panic names it unsigned; `T.new()` of a host value type is its zero (docs/70 phase 4c part 27, D1455).
check_fixture ulong_index_zero "2 of 2" '3\n00:00:00\nexit 134\n'
# `List[Unit]` and `Map[_, Unit]`: a `Unit` element is `null` in an `object` slot (docs/70 phase 4c part 27, D1456).
check_fixture list_unit "3 of 3" '3\n2\n2\n()\nexit 0\n'
# Strict only: the AST lowering emits an invalid program for a `Map[_, Unit]` assignment and read.
LYRIC_MSIL_VIA_TIR=1 \
  build_reporting "$work/mapunit.census.txt" --target dotnet scripts/ci/msil-via-tir/map_unit.l -o "$work/mapunit.dll"
cat "$work/mapunit.census.txt"
grep -q "^msil via-TIR: 3 of 3 functions lowered from TIR" "$work/mapunit.census.txt" || {
  echo "::error::map_unit: expected 3 of 3 functions lowered from TIR"
  exit 1
}
dotnet exec "$work/mapunit.dll" > "$work/mapunit.out"
printf '2\n1\n2\n' | diff -u - "$work/mapunit.out"
echo "map_unit: a Map[_, Unit] stores and reads Unit values"
# `return` of a `Never` value, the derived `Hash` of a union (docs/70 phase 4c part 27, D1454).
check_fixture never_return "3 of 3" 'true\ntrue\n2\nexit 0\n'
# A refined `inout` parameter, an annotated generic record at a range-typed instance (`BoxV[Int range 0 ..= 3]`) with a compound assignment to its field, and a `for` over range-typed bounds lower from TIR (docs/70 phase 4c part 30, D1470); the last call leaves the range.
check_fixture refined_shapes "6 of 6" '3\n3\n11\nexit 134\n'
# An integer literal initialising an annotated `Long` module value is pushed at the value's width.  Strict only: the AST lowering registers it at `Int`
# and prints 3 for the sum, so the program is built from the typed IR alone and run.
LYRIC_MSIL_VIA_TIR=1 \
  build_reporting "$work/mvl.census.txt" --target dotnet scripts/ci/msil-via-tir/module_val_long.l -o "$work/mvl.dll"
cat "$work/mvl.census.txt"
grep -q "^msil via-TIR: 1 of 1 functions lowered from TIR" "$work/mvl.census.txt" || {
  echo "::error::module_val_long: expected 1 of 1 functions lowered from TIR"
  exit 1
}
dotnet exec "$work/mvl.dll" > "$work/mvl.out"
printf '3000000002\n1\n' | diff -u - "$work/mvl.out"
echo "module_val_long: a Long module value initialised by an Int literal reads at its own width"

# Module values initialised from another module value (a copy, a widening) are hoisted into `__val_init_<name>()` and lowered from TIR (docs/70 phase 4c, D1484).
check_fixture module_val_derived "4 of 4" '-2000000000\n-2000000000\ntrue\nexit 0\n'

# An inline range over `UInt` and `ULong` (docs/70 phase 4c, D1482): the entry check and the checked value compare unsigned.  The AST lowering's own
# check is signed and rejects a `UInt` above 2^31 - 1, so only the via-TIR build runs; the last call is below the range and panics.
check_spec_only unsigned_range "4 of 4" '3500000000\n18446744073709551615\n9223372036854775809\nexit 134\n'

# An inline range over `Byte` (D1482): a value above 127 is in range, one below it panics.  Only the via-TIR build is run: its violation text names the bounds as values.
check_spec_only byte_range "3 of 3" '200\n150\nexit 134\n'

# `==` on arrays of maps, sets, tuples and lists compares the elements by structure, in any insertion order (#10149, D172, D206).  Only the via-TIR build
# is run: the AST lowering compares the sets of an array by reference (`{1, 2}` is not `{2, 1}`).
check_spec_only array_elem_eq "12 of 12" 'true\ntrue false\ntrue\ntrue\ntrue false\ntrue false\ntrue false\nexit 0\n'

# A static host call the platform metadata does not declare is T0119 naming the member and class, not an internal error (I0002):
# the same message a member added by a newer Java or .NET release gets on an older one.
cat > "$work/nohost.l" <<'LYRIC'
package NoHost

import Std.Core

extern type Host = "System.Math"

func main(): Int {
  val x = Host.noSuchStatic(1)
  0
}
LYRIC
if "$lyric_bin" build --target dotnet "$work/nohost.l" -o "$work/nohost.dll" > "$work/nohost.log" 2>&1; then
  echo "::error::a call of a host static method that does not exist was built"
  exit 1
fi
grep -q "error\[T0119\].*no static method 'noSuchStatic' of System.Math takes 1 argument" "$work/nohost.log" || {
  echo "::error::an unknown host static call was not reported as T0119"
  cat "$work/nohost.log"
  exit 1
}
echo "unknown host static call: T0119"

# An `Option` slice over a host member that returns a `List` has no place to convert the value: F0015 (#9272).
cat > "$work/optslice.l" <<'LYRIC'
package OptSlice

import Std.Core

@externStatic
@externTarget("System.Linq.Enumerable.ToList")
func asSlice(xs: in slice[String]): Option[slice[String]] = None

func main(): Unit {
  println(toString(isSome(asSlice(["a"]))))
}
LYRIC
if "$lyric_bin" build --target dotnet "$work/optslice.l" -o "$work/optslice.dll" > "$work/optslice.log" 2>&1; then
  echo "::error::an Option slice over a host List was built"
  exit 1
fi
grep -q "error\[F0015\].*needs a member that returns an array" "$work/optslice.log" || {
  echo "::error::an Option slice over a host List was not reported as F0015"
  cat "$work/optslice.log"
  exit 1
}
echo "Option slice over a host List: F0015"
