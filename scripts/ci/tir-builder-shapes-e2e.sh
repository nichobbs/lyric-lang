#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# tir-builder-shapes-e2e.sh - source shapes the TIR builder must build (docs/70
# phase 3a, D483).  Each program is built with `lyric build --verify-ir`; every
# function body must build and the verifier must report nothing.  Programs that
# return an exit code are also run, so the shape means what it says.
#
# Usage: tir-builder-shapes-e2e.sh [path/to/lyric]
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LYRIC="${1:-$REPO_ROOT/bin/lyric}"
LYRIC="$(cd "$(dirname "$LYRIC")" && pwd)/$(basename "$LYRIC")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export NuGetAudit=false
fail=0

# Runs the program a case built.  A build that failed leaves no jar, and `java -jar` on a missing file exits 1, which reads as the
# program's own exit code: say that the build produced nothing and print the build log's first errors (exit status 125).
run_built_jar() {
  local name="$1"
  if [[ ! -f "$WORK/$name.jar" ]]; then
    echo "FAIL ($name): the build produced no jar; the build log's first errors:" >&2
    grep -m3 -E "error" "$WORK/$name.log" >&2 || true
    return 125
  fi
  (cd "$WORK" && java -jar "$name.jar" >/dev/null 2>&1)
}

# check NAME EXIT_CODE <<< source
check() {
  local name="$1" want="$2" src="$WORK/$1.l" log="$WORK/$1.log"
  cat > "$src"
  (cd "$WORK" && "$LYRIC" build --verify-ir "$src" -o "$WORK/$name.dll" >"$log" 2>&1)
  local line
  line="$(grep "^TIR build census" "$log" | head -1)"
  local built total
  built="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$line")"
  total="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$line")"
  if [[ -z "$line" || "$built" != "$total" ]]; then
    echo "FAIL ($name): $built of $total bodies built"; grep -E "first error" "$log" | head -3; fail=1; return
  fi
  if ! grep -q "^I0003 census .*: 0 diagnostic" "$log"; then
    echo "FAIL ($name): the verifier rejected a built body"; grep "I0003" "$log" | head -3; fail=1; return
  fi
  if [[ -n "$want" ]]; then
    (cd "$WORK" && dotnet "$name.dll" >/dev/null 2>&1)
    local got=$?
    if [[ "$got" != "$want" ]]; then echo "FAIL ($name): exit code $got, want $want"; fail=1; return; fi
  fi
  echo "ok   $name"
}

# check_counted NAME <<< source: the program must reach the end of the build (a hang is the failure
# this guards against) and the verifier must report nothing, but a body may stay counted.
check_counted() {
  local name="$1" src="$WORK/$1.l" log="$WORK/$1.log"
  cat > "$src"
  (cd "$WORK" && timeout 180 "$LYRIC" build --verify-ir "$src" -o "$WORK/$name.dll" >"$log" 2>&1)
  local rc=$?
  if [[ $rc -eq 124 ]]; then echo "FAIL ($name): the build did not finish in 180s"; fail=1; return; fi
  if ! grep -q "^TIR build census" "$log" || ! grep -q "^I0003 census .*: 0 diagnostic" "$log"; then
    echo "FAIL ($name): no census, or the verifier rejected a built body"; grep -E "I0003|error" "$log" | head -3; fail=1; return
  fi
  echo "ok   $name"
}

# A generic function over `array[N, Int]` that stores its argument in a `var` and returns it: the typed IR copies the read at
# the generic span (D1231), so the instance does not write into its caller's array.
check value_generic_array_copy 0 <<'LYRIC'
package ValueGenericCopy
func doubledOf[N: Nat](a: in array[N, Int]): array[N, Int] {
  var r = a
  for i in 0 ..< N {
    r[i] = a[i] * 2
  }
  r
}
func main(): Int {
  val a: array[3, Int] = [1, 2, 3]
  val d = doubledOf(a)
  if a[0] == 1 and d[0] == 2 { 0 } else { 1 }
}
LYRIC

# A bound call of an interface method that takes and returns `Self`: the method's signature names `Self`, which the
# builder converted without the interface and so left the callee with no symbol entry (I0003, D1230).
check self_typed_bound_call 0 <<'LYRIC'
package SelfBound
interface Pick { func pk(self: in Self, other: in Self, c: in Bool): Self }
record Acc { n: Int }
impl Pick for Acc {
  func pk(self: in Self, other: in Self, c: in Bool): Self {
    if c { self } else { Acc(n = other.n + self.n) }
  }
}
func viaBound[T](x: in T, y: in T, c: in Bool): T where T: Pick = x.pk(y, c)
func main(): Int {
  val r = viaBound(Acc(n = 5), Acc(n = 6), false)
  if r.n == 11 { 0 } else { 1 }
}
LYRIC

# A value-generic `var r: array[N, Int]` with no initializer starts as its zero value in the instance (D1235), as in the AST path.
check value_generic_array_zero 0 <<'LYRIC'
package ValueGenericZero
func filledWith[N: Nat](v: in Int): array[N, Int] {
  var r: array[N, Int]
  for i in 0 ..< N {
    r[i] = v + i
  }
  r
}
func main(): Int {
  val a = filledWith[3](10)
  if a[0] == 10 and a[1] == 11 and a[2] == 12 { 0 } else { 1 }
}
LYRIC

# A function with a doc comment, passed by name as a value before its declaration: the item's span
# starts at the doc comment, the signature's at `func`, and the reference must still resolve to the
# function (the builder counted it "a name that is not a local", #8613).
check documented_function_value 9 <<'LYRIC'
package Shapes0
func apply(f: in (Int) -> Int, x: in Int): Int = f(x)

func main(): Int {
  apply(triple, 3)
}

/// Three times `n`.
/// A second line of documentation.
func triple(n: in Int): Int {
  n * 3
}
LYRIC

check collection_arguments 7 <<'LYRIC'
package Shapes1
import Std.Core
import Std.Collections

record Holder {
  items: List[Int]
  names: List[String] = newList()
}

func count(xs: in List[Int]): Int { xs.count }

func keysOf[K, V](m: in Map[K, V]): List[K] {
  val result: List[K] = newListWithCapacity(m.count)
  result
}

func main(): Int {
  val h = Holder(items = newList())
  h.items.add(7)
  val none: Map[String, Int] = newMap()
  count(newList()) + keysOf(none).count + h.items[0]
}
LYRIC

# Calls with open type arguments inside a call with open type arguments (each takes its own parameter types).
check nested_open_calls 2 <<'LYRIC'
package Shapes5
import Std.Core
import Std.Collections

func both[T](a: in List[T], b: in List[T]): List[T] {
  val r: List[T] = newList()
  r
}

func main(): Int {
  val xs: List[Int] = both(both(newList(), newList()), both(newList(), newList()))
  xs.add(1)
  xs.add(2)
  xs.count
}
LYRIC

check branches_that_leave 3 <<'LYRIC'
package Shapes2
import Std.Core

func pick(o: in Option[Int]): Option[Int] {
  match o {
    case Some(e) -> return Some(value = e + 1)
    case None -> return o
  }
  return o
}

func main(): Int {
  match pick(Some(value = 2)) {
    case Some(v) -> v
    case None -> 0
  }
}
LYRIC

check interface_upcasts 5 <<'LYRIC'
package Shapes3
import Std.Core

interface Link {
  func id(self: in Link): Int
}

record Direct { n: Int }

impl Link for Direct {
  func id(self: in Direct): Int { self.n }
}

record Conn {
  link: Option[Link]
}

func make(flag: in Bool): Link {
  if flag { Direct(n = 5) } else { Direct(n = 6) }
}

func main(): Int {
  val c = Conn(link = Some(value = Direct(n = 5)))
  val none = Conn(link = None)
  match c.link {
    case Some(l) -> if make(true).id() == l.id() { l.id() } else { 0 }
    case None -> 0
  }
}
LYRIC

# A record method beside a dot-named function of another arity (#9106, #8098): each call takes its own.
check method_beside_dot_named 174 <<'LYRIC'
package Shapes4
import Std.Core

record Oe {
  n: Int
  func m(self: in Oe, x: in Int, y: in Int): Int {
    80 + x + y
  }
}

func Oe.m(o: in Oe, x: in Int): Int {
  90 + x
}

func main(): Int {
  val e = Oe(n = 0)
  e.m(1) + e.m(1, 2)
}
LYRIC

# Defaults a source-loaded package declares as a bare case (`Tls12`, `None`): each is the case of the
# field's own union or enum (D485).
check stdlib_case_defaults 0 <<'LYRIC'
package Shapes7
import Std.Core
import Std.Tls

func minOf(c: in TlsServerConfig): Int {
  match c.minVersion {
    case Tls12 -> 0
    case Tls13 -> 1
  }
}

func main(): Int {
  match Identity.fromPem("a", "b") {
    case Ok(id) -> {
      val c = TlsServerConfig(identity = id)
      val none = match c.clientCa { case None -> 0; case Some(_) -> 1 }
      minOf(c) + none
    }
    case Err(_) -> 0
  }
}
LYRIC

# A binding whose initializer leaves a type argument open takes the type its uses fix, and a name a
# pattern then binds from it is a local (D486).
check open_binding_uses 8 <<'LYRIC'
package Shapes8
import Std.Core

func viaAlias(): Int {
  val o = None
  val o2 = o
  val x: Option[Int] = o2
  match o {
    case Some(v) -> v
    case None -> 3
  }
}

func tupled(): Int {
  val t = (None, 5)
  match t {
    case (o, n) -> addOpt(o, n)
  }
}

func addOpt(o: in Option[Int], n: in Int): Int {
  match o {
    case Some(v) -> v + n
    case None -> n
  }
}

func main(): Int = viaAlias() + tupled()
LYRIC

# A union value used at the same union with other type arguments (`Result[English, String]` where a
# `Result[Greeter, String]` is wanted) as an argument, a tail expression and an annotated binding (D487).
check covariant_union_values 30 <<'LYRIC'
package Shapes9
import Std.Core

interface Greeter {
  func greet(self: in Greeter): Int
}

record English { n: Int }

impl Greeter for English {
  func greet(self: in English): Int = self.n
}

func okEnglish(n: in Int): Result[English, String] = Ok(value = English(n = n))

func describe(r: in Result[Greeter, String]): Int {
  match r {
    case Ok(g) -> g.greet()
    case Err(_) -> 0
  }
}

func viaArgument(n: in Int): Int = describe(okEnglish(n))

func viaTail(n: in Int): Result[Greeter, String] = okEnglish(n)

func viaBinding(): Int {
  val r: Result[Greeter, String] = okEnglish(5)
  describe(r)
}

func main(): Int = viaArgument(10) + describe(viaTail(7)) + viaBinding() + 8
LYRIC

# A generic record value used at the same record with other type arguments, and a recursive union
# (a first version of the union rule never finished building, D488) is a covariant conversion node (D524).
check covariant_record_values 17 <<'LYRIC'
package Shapes10
import Std.Core

interface Greeter {
  func greet(self: in Greeter): Int
}

record English { n: Int }

impl Greeter for English {
  func greet(self: in English): Int = self.n
}

record Box[T] { item: T, tag: Int }

func boxed(n: in Int): Box[English] = Box(item = English(n = n), tag = 2)

func open(b: in Box[Greeter]): Int = b.item.greet() + b.tag

func viaArgument(n: in Int): Int = open(boxed(n))

func viaBinding(): Int {
  val b: Box[Greeter] = boxed(4)
  open(b)
}

func main(): Int = viaArgument(5) + viaBinding() + 4
LYRIC

check covariant_recursive_union_values 3 <<'LYRIC'
package Shapes11
import Std.Core

interface Greeter {
  func greet(self: in Greeter): Int
}

record English { n: Int }

impl Greeter for English {
  func greet(self: in English): Int = self.n
}

union Tree[T] {
  case Leaf(value: T)
  case Node(left: Tree[T], right: Tree[T])
}

func leaf(n: in Int): Tree[English] = Leaf(value = English(n = n))

func widen(t: in Tree[English]): Tree[Greeter] = t

func main(): Int {
  match widen(leaf(3)) {
    case Leaf(g) -> g.greet()
    case Node(_, _) -> 0
  }
}
LYRIC

# A collection of unions used at a collection of the interface-typed unions (D524).  Built and
# verified only: the MSIL backend casts the list at run time and fails (#9171), so it is not run.
check covariant_collection_values "" <<'LYRIC'
package Shapes11b
import Std.Core
import Std.Collections

interface Greeter {
  func greet(self: in Greeter): Int
}

record English { n: Int }

impl Greeter for English {
  func greet(self: in English): Int = self.n
}

func okEnglish(n: in Int): Result[English, String] = Ok(value = English(n = n))

func total(xs: in List[Result[Greeter, String]]): Int {
  var sum = 0
  for r in xs {
    match r {
      case Ok(g) -> {
        sum = sum + g.greet()
      }
      case Err(_) -> {
      }
    }
  }
  sum
}

func main(): Int {
  val xs: List[Result[English, String]] = newList()
  xs.add(okEnglish(2))
  xs.add(okEnglish(3))
  total(xs)
}
LYRIC

# `forall` and `exists` in contract clauses are built as quantifier nodes over their binder locals
# (D525).  A runtime-checked build skips the quantifier conjunct, so the program still runs.
check quantifier_clauses 7 <<'LYRIC'
package Shapes12
import Std.Core

func below(n: in Int): Int
  requires: n > 0 and forall (i: Int) where i > 0 and i < n { i < n }
{
  n - 1
}

func has(n: in Int): Int
  ensures: exists (k: Int) k == n
{
  n
}

func main(): Int = below(5) + has(3)
LYRIC

# The FFI intrinsics the checker types by name (`nativeNullPtr()`, `nativeAddrOf(x)`, the byte
# accessors) are built-in calls (D526).  Built and verified only: the dotnet backend does not lower
# `NativePtr`.
check ffi_intrinsics "" <<'LYRIC'
package Shapes13
import Std.Core

@unsafe_ffi
func nothing(): NativePtr[Byte] {
  nativeNullPtr()
}

@unsafe_ffi
func touch(): Int {
  val p = nativeNullPtr()
  nativeStoreByte(p, 0, 7u8)
  nativeLoadByte(p, 0).toInt()
}

func main(): Int = 0
LYRIC

# An array with no initializer is its zero value, and an array stored from a place is a copy (D489).
check array_copy_and_zero 27 <<'LYRIC'
package Shapes12
import Std.Core

record Grid {
  cells: array[3, Int]
}

func sumOf(a: in array[3, Int]): Int = a[0] + a[1] + a[2]

func filled(): array[3, Int] {
  var a: array[3, Int]
  a[0] = 4
  a[1] = 5
  a
}

func main(): Int {
  val a = filled()
  var b = a
  b[2] = 9
  val g = Grid(cells = b)
  var zero: array[3, Int]
  sumOf(a) + sumOf(g.cells) + sumOf(zero)
}
LYRIC

# The operand of `?` that is a construction leaving a type argument open takes its success type from
# its payload and its error type from the enclosing function (D490).
check propagate_open_operand 7 <<'LYRIC'
package Shapes13
import Std.Core

func okInit(): Result[Int, String] {
  val m = Ok(value = "bb")?
  Ok(value = m.length)
}

func someInit(): Option[Int] {
  val s = Some(value = "abc")?
  Some(value = s.length)
}

func main(): Int {
  val a = match okInit() { case Ok(v) -> v; case Err(_) -> 100 }
  val b = match someInit() { case Some(v) -> v; case None -> 100 }
  a + b + 2
}
LYRIC

# A float literal passed where a `Float` is expected is a `Float` literal, not a conversion (D491).
check float_literal_argument 5 <<'LYRIC'
package Shapes14
import Std.Core

func half(x: in Float): Float = x

func main(): Int {
  val h = half(0.5)
  if h > 0.25 and half(2.0) > 1.5 { 5 } else { 0 }
}
LYRIC

# Arithmetic on a record that derives Add builds as its fields' operator in a record built from them,
# never as a plain `+` on two records (D422); the program is also run.
check record_arith 1 <<'LYRIC'
package Shapes16
import Std.Core

@derive(Add)
record Vec2 {
  x: Float
  y: Float
}

func sum(): Float {
  val a = Vec2(x = 0.25, y = 1.0)
  val b = Vec2(x = 0.5, y = 2.0)
  var c = a + b
  c += a
  c.x + c.y
}

func main(): Int = if sum() > 3.0 { 1 } else { 0 }
LYRIC

check host_compound_write 6 <<'LYRIC'
package Shapes12
extern type SB = "System.Text.StringBuilder"

func grow(sb: in SB): Unit {
  sb.Length += 3
}

func main(): Int {
  val sb = SB.new()
  grow(sb)
  grow(sb)
  sb.Length
}
LYRIC

# A host property whose declared result is a subclass of the class the context declares: `HttpRequestMessage.Headers`
# is an `HttpRequestHeaders`, read as the `HttpHeaders` the function returns (D417).  Every body must build and the
# verifier must accept it.
check host_property_upcast 0 <<'LYRIC'
package Shapes40
extern type HttpRequestMessage = "System.Net.Http.HttpRequestMessage"
extern type ByteArrayContent = "System.Net.Http.ByteArrayContent"
extern type HttpHeaders = "System.Net.Http.Headers.HttpHeaders"

func requestHeaders(req: in HttpRequestMessage): HttpHeaders {
  req.Headers
}

func contentHeaders(content: in ByteArrayContent): HttpHeaders {
  content.Headers
}

func main(): Int { 0 }
LYRIC

# A write to a public host field (D478) is a `stfld` of the host's field (#9164).
check host_field_write 4 <<'LYRIC'
package Shapes13
extern type Sla = "System.Runtime.InteropServices.StructLayoutAttribute"
extern type LayoutKind = "System.Runtime.InteropServices.LayoutKind"

func pack(a: in Sla): Unit {
  a.Pack = 4
}

func main(): Int {
  val a = Sla.new(LayoutKind.Sequential)
  pack(a)
  a.Pack
}
LYRIC


# A bare case name two enums share (`On` of `Beam` and `Ray`), read where the expected type decides
# which enum it is, builds as that enum's case (D446).
check shared_enum_case 11 <<'LYRIC'
package Shapes16

enum Beam {
  case Off
  case On
}

enum Ray {
  case On
  case Idle
}

func beamOn(): Beam {
  On
}

func rayOn(): Ray {
  On
}

func main(): Int {
  val b = match beamOn() {
    case Beam.On -> 5
    case Beam.Off -> 0
  }
  val r = match rayOn() {
    case Ray.On -> 6
    case Ray.Idle -> 0
  }
  b + r
}
LYRIC

# The same for a nullary case of two unions (`Idle` of `Job` and `Lane`): the expected type decides
# which union it is (D446).
check shared_union_case 11 <<'LYRIC'
package Shapes17

union Job {
  case Idle
  case Run(n: Int)
}

union Lane {
  case Idle
  case Closed
}

func idleJob(): Job {
  Idle
}

func idleLane(): Lane {
  Idle
}

func main(): Int {
  val j = match idleJob() {
    case Job.Idle -> 5
    case Job.Run(n) -> n
  }
  val l = match idleLane() {
    case Lane.Idle -> 6
    case Lane.Closed -> 0
  }
  j + l
}
LYRIC

# A field of a generic record read inside a function generic over the record's parameter keeps its
# type (`List[D]` for `many: List[D]`), so the read and a loop over it build (D492).
check rigid_nested_field 9 <<'LYRIC'
package Shapes15
import Std.Core
import Std.Collections

record A[D] {
  one: D
  many: List[D]
}

func first[D](a: in A[D]): D = a.one

func rest[D](a: in A[D]): List[D] = a.many

func countOf[D](a: in A[D]): Int {
  var n = 0
  for x in a.many {
    n = n + 1
  }
  n
}

func main(): Int {
  val xs: List[Int] = newList()
  xs.add(4)
  xs.add(5)
  val a = A(one = 3, many = xs)
  first(a) + rest(a).count + countOf(a) + 2
}
LYRIC

mkdir -p "$WORK/proj/src/a" "$WORK/proj/src/b"
cat > "$WORK/proj/lyric.toml" <<'TOML'
[package]
name = "Shapes"
version = "0.1.0"

[project]
name = "Shapes"
output = "single"
output_assembly = "Shapes.dll"

[project.packages]
"A" = "src/a"
"B" = "src/b"
TOML
cat > "$WORK/proj/src/a/a.l" <<'LYRIC'
package A
import Std.Core

pub record Err2 { code: Int }

pub func Err2.message(e: in Err2): String { "code" }

type Id = String

pub func Id.shout(s: in Id): Int { 4 }
LYRIC
cat > "$WORK/proj/src/b/b.l" <<'LYRIC'
package B
import A as Pk
import Std.Core

pub func main(): Int {
  val e = Pk.Err2(code = 1)
  Pk.Err2.message(e).length
}
LYRIC
(cd "$WORK/proj" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/proj.log" 2>&1)
if grep -q "TIR build census \[.*src/b/b.l\]: 1 of 1 function bodies built" "$WORK/proj.log" && \
   grep -q "I0003 census \[.*src/b/b.l\]: 0 diagnostic" "$WORK/proj.log"; then
  echo "ok   package_qualified_type_function"
else
  echo "FAIL (package_qualified_type_function)"; grep -E "first error" "$WORK/proj.log" | head -3; fail=1
fi
# A list literal given where a `List[T]` is wanted (a generic record's field, a map's value) builds as that
# `List`, and `newList()` passed to a map's `add` takes the map's value type (D426); the program is run.
check list_literal_arguments 7 <<'LYRIC'
package Shapes17
import Std.Collections

record GBox[T] {
  items: List[T]
}

func boxOf[T](x: in T): GBox[T] {
  GBox(items = [x, x])
}

func imports(): Map[String, List[String]] {
  val m: Map[String, List[String]] = newMap()
  m.add("a", ["b"])
  m.add("c", newList())
  m
}

func main(): Int {
  boxOf(3).items[1] + imports().count + 2
}
LYRIC
# A case name two enums of another package share, read through the package where the annotated type
# decides which enum it is (`val b: Lib.Beam = Lib.On`), builds as that enum's case (D423).
mkdir -p "$WORK/shared/src/lib" "$WORK/shared/src/app"
cat > "$WORK/shared/lyric.toml" <<'TOML'
[package]
name = "SharedCase"
version = "0.1.0"

[project]
name = "SharedCase"
output = "single"
output_assembly = "SharedCase.dll"

[project.packages]
"SiblingEnums" = "src/lib"
"SiblingEnumsValueApp" = "src/app"
TOML
cat > "$WORK/shared/src/lib/lib.l" <<'LYRIC'
package SiblingEnums

pub enum Beam {
  case Off
  case On
}

pub enum Ray {
  case On
  case Idle
}
LYRIC
cat > "$WORK/shared/src/app/app.l" <<'LYRIC'
package SiblingEnumsValueApp
import SiblingEnums

pub func main(): Int {
  val beam: SiblingEnums.Beam = SiblingEnums.On
  val ray: SiblingEnums.Ray = SiblingEnums.On
  match beam {
    case SiblingEnums.On -> 1
    case SiblingEnums.Off -> 0
  }
}
LYRIC
(cd "$WORK/shared" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/shared.log" 2>&1)
if grep -q "TIR build census \[.*src/app/app.l\]: 1 of 1 function bodies built" "$WORK/shared.log" && \
   grep -q "I0003 census \[.*src/app/app.l\]: 0 diagnostic" "$WORK/shared.log"; then
  echo "ok   package_qualified_shared_enum_case"
else
  echo "FAIL (package_qualified_shared_enum_case)"; grep -E "first error" "$WORK/shared.log" | head -3; fail=1
fi
# A union case of a package a facade re-exports (`pub use`), constructed through the facade's alias
# (`L.Circle(r = 3)`), has a callee and a signature (D425).
mkdir -p "$WORK/facade/src/client" "$WORK/facade/src/lib" "$WORK/facade/src/app"
cat > "$WORK/facade/lyric.toml" <<'TOML'
[package]
name = "Facade"
version = "0.1.0"

[project]
name = "Facade"
output = "single"
output_assembly = "Facade.dll"

[project.packages]
"Pu.Client" = "src/client"
"Pu" = "src/lib"
"Pu.Main" = "src/app"
TOML
cat > "$WORK/facade/src/client/c.l" <<'LYRIC'
package Pu.Client

pub union Shape {
  case Dot
  case Circle(r: Int)
}

pub func areaOf(s: in Shape): Int {
  match s {
    case Dot -> 0
    case Circle(r) -> r * r
  }
}
LYRIC
cat > "$WORK/facade/src/lib/lib.l" <<'LYRIC'
package Pu

import Pu.Client
pub use Pu.Client

pub func facadeOwn(): Int {
  1
}
LYRIC
cat > "$WORK/facade/src/app/app.l" <<'LYRIC'
package Pu.Main
import Pu as L

pub func main(): Int {
  L.areaOf(L.Circle(r = 3))
}
LYRIC
(cd "$WORK/facade" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/facade.log" 2>&1)
if grep -q "TIR build census \[.*src/app/app.l\]: 1 of 1 function bodies built" "$WORK/facade.log" && \
   grep -q "I0003 census \[.*src/app/app.l\]: 0 diagnostic" "$WORK/facade.log"; then
  echo "ok   facade_qualified_case"
else
  echo "FAIL (facade_qualified_case)"; grep -E "first error" "$WORK/facade.log" | head -3; fail=1
fi
# A function of another package used as a value through its alias (`AL.update`), its full package path
# (`Reg.Lib.update`) or an import of the name builds as that function's reference (D424).
mkdir -p "$WORK/fnval/src/lib" "$WORK/fnval/src/app"
cat > "$WORK/fnval/lyric.toml" <<'TOML'
[package]
name = "FnVal"
version = "0.1.0"

[project]
name = "FnVal"
output = "single"
output_assembly = "FnVal.dll"

[project.packages]
"Reg.Lib" = "src/lib"
"Reg.App" = "src/app"
TOML
cat > "$WORK/fnval/src/lib/lib.l" <<'LYRIC'
package Reg.Lib

pub func update(x: in Int): Int = x + 1

pub record Prog[M] {
  step: (M) -> M
}

pub func apply[M](p: in Prog[M], m: in M): M = p.step(m)
LYRIC
cat > "$WORK/fnval/src/app/app.l" <<'LYRIC'
package Reg.App
import Reg.Lib as AL
import Reg.Lib.{Prog, apply, update}

pub func main(): Int {
  val pa = Prog(step = AL.update)
  val f: (Int) -> Int = Reg.Lib.update
  val g: (Int) -> Int = update
  val h: (Int) -> Int = AL.update
  apply(pa, 1) + f(1) + g(1) + h(1)
}
LYRIC
(cd "$WORK/fnval" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/fnval.log" 2>&1)
if grep -q "TIR build census \[.*src/app/app.l\]: 1 of 1 function bodies built" "$WORK/fnval.log" && \
   grep -q "I0003 census \[.*src/app/app.l\]: 0 diagnostic" "$WORK/fnval.log"; then
  echo "ok   package_qualified_function_value"
else
  echo "FAIL (package_qualified_function_value)"; grep -E "first error" "$WORK/fnval.log" | head -3; fail=1
fi
# A host call chain whose middle result is a host class no `extern type` names, built for the JVM
# (D444): `m.entrySet().iterator()` is typed from the host metadata.  The program is also run.
cat > "$WORK/jvm_host_chain.l" <<'LYRIC'
package JvmHostChain
extern type HM = "java.util.HashMap"
extern type It = "java.util.Iterator"

func hasEntries(m: in HM): Bool {
  val it: It = m.entrySet().iterator()
  it.hasNext()
}

func main(): Int {
  val m: HM = HM.new()
  if hasEntries(m) { 1 } else { 0 }
}
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_chain.l" -o "$WORK/jvm_host_chain.jar" >"$WORK/jvm_host_chain.log" 2>&1)
jline="$(grep "^TIR build census" "$WORK/jvm_host_chain.log" | head -1)"
if [[ -z "$jline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$jline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$jline")" ]]; then
  echo "FAIL (jvm_host_chain): not every body built"; grep -E "first error" "$WORK/jvm_host_chain.log" | head -3; fail=1
elif ! grep -q "^I0003 census .*: 0 diagnostic" "$WORK/jvm_host_chain.log"; then
  echo "FAIL (jvm_host_chain): the verifier rejected a built body"; fail=1
else
  run_built_jar jvm_host_chain; got=$?
  if [[ "$got" != "0" ]]; then echo "FAIL (jvm_host_chain): exit code $got, want 0"; fail=1; else echo "ok   jvm_host_chain"; fi
fi
# A host array result (`readAllBytes()`) is the checker's slice, not a plain host class, so a chain on a
# host value does not type it as the host array (D444): the verifier must report nothing.
cat > "$WORK/jvm_host_array_result.l" <<'LYRIC'
package JvmHostArrayResult
extern type JFIS = "java.io.FileInputStream"

func readAll(path: in String): slice[Byte] {
  val fis = JFIS.new(path)
  try {
    val all = fis.readAllBytes()
    fis.close()
    all
  } catch Bug as b {
    fis.close()
    panic(b.message)
  }
}

func main(): Int { 0 }
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_array_result.l" -o "$WORK/jvm_host_array_result.jar" >"$WORK/jvm_host_array_result.log" 2>&1)
if ! grep -q "^I0003 census \[.*jvm_host_array_result.l\]: 0 diagnostic" "$WORK/jvm_host_array_result.log"; then
  echo "FAIL (jvm_host_array_result): the verifier rejected a built body"; grep "I0003" "$WORK/jvm_host_array_result.log" | head -3; fail=1
else
  echo "ok   jvm_host_array_result"
fi
# An untyped host array result of host objects (`HashSet.toArray()`) returned as the slice of a type
# parameter (the JVM kernel's `setToSlice`): the erased arrays share a representation, so it is a
# `CvFromHost` conversion the verifier accepts.
cat > "$WORK/jvm_host_array_erased.l" <<'LYRIC'
package JvmHostArrayErased
extern type JSet = "java.util.HashSet"

func snapshot[T](s: in JSet): slice[T] {
  s.toArray()
}

func main(): Int {
  val s: JSet = JSet.new()
  val xs: slice[String] = snapshot[String](s)
  xs.length
}
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_array_erased.l" -o "$WORK/jvm_host_array_erased.jar" >"$WORK/jvm_host_array_erased.log" 2>&1)
eline="$(grep "^TIR build census" "$WORK/jvm_host_array_erased.log" | head -1)"
if [[ -z "$eline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$eline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$eline")" ]] || \
   ! grep -q "^I0003 census \[.*jvm_host_array_erased.l\]: 0 diagnostic" "$WORK/jvm_host_array_erased.log"; then
  echo "FAIL (jvm_host_array_erased): not every body built, or the verifier rejected one"; grep -E "first error|I0003" "$WORK/jvm_host_array_erased.log" | head -3; fail=1
else
  echo "ok   jvm_host_array_erased"
fi
# The host expressions the checker leaves untyped (docs/01 section 2.11), each typed by the builder from the
# host's metadata (D445): a static field read on an extern type, a static call whose result is the next
# call's receiver, a host call's string result as `String?`, a call of a host member on a value of a type
# parameter's type, and `Method.invoke`'s root-object result.  Every body must build, the verifier must
# accept it, and the program must run.
cat > "$WORK/jvm_host_static_shapes.l" <<'LYRIC'
package JvmHostStaticShapes
extern type JCharacter = "java.lang.Character"
extern type JClass = "java.lang.Class"
extern type JMethod = "java.lang.reflect.Method"
extern type JObject = "java.lang.Object"

func primitiveChar(): JClass {
  val c: JClass = JCharacter.TYPE
  c
}

func nameViaStaticChain(): Bool {
  val n = JClass.forName("java.lang.String").getName()
  n == "java.lang.String"
}

func classOf[A](x: in A): JClass {
  val c: JClass = x.getClass()
  c
}

func methodName(m: in JMethod): Bool {
  m.getName() == "length"
}

extern type JArrayList = "java.util.ArrayList"
extern type JKeyStore = "java.security.KeyStore"

// A host call's string passed for a host string parameter: `getDefaultType()` is `String?`.
func defaultKeyStoreType(): JKeyStore {
  JKeyStore.getInstance(JKeyStore.getDefaultType())
}

// An untyped host array result (`toArray()`) passed on as a slice.
func arrayOf(l: in JArrayList): slice[JObject] {
  l.toArray()
}

func main(): Int {
  if defaultKeyStoreType().getType() != JKeyStore.getDefaultType() {
    return 4
  }
  if arrayOf(JArrayList.new()).length != 0 {
    return 5
  }
  if primitiveChar().getName() != "char" {
    return 1
  }
  if not nameViaStaticChain() {
    return 2
  }
  if classOf("s").getName() != "java.lang.String" {
    return 3
  }
  0
}
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_static_shapes.l" -o "$WORK/jvm_host_static_shapes.jar" >"$WORK/jvm_host_static_shapes.log" 2>&1)
sline="$(grep "^TIR build census \[.*jvm_host_static_shapes.l\]" "$WORK/jvm_host_static_shapes.log" | head -1)"
if [[ -z "$sline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$sline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$sline")" ]]; then
  echo "FAIL (jvm_host_static_shapes): not every body built"; grep -E "first error" "$WORK/jvm_host_static_shapes.log" | head -3; fail=1
elif ! grep -q "^I0003 census \[.*jvm_host_static_shapes.l\]: 0 diagnostic" "$WORK/jvm_host_static_shapes.log"; then
  echo "FAIL (jvm_host_static_shapes): the verifier rejected a built body"; fail=1
else
  run_built_jar jvm_host_static_shapes; got=$?
  if [[ "$got" != "0" ]]; then echo "FAIL (jvm_host_static_shapes): exit code $got, want 0"; fail=1; else echo "ok   jvm_host_static_shapes"; fi
fi
# Host overloads of one arity that differ in their result, chosen by the argument types where the checker
# left the call untyped (D416): `Math.round(double)` is a `Long` and `Math.round(float)` an `Int`, a static
# host chain whose result is a value class (`Duration.ofNanos(Math.round(..))`), and `Thread.join(long)` is
# void where `join(Duration)` answers a `Boolean`.  A host array bound at a declared local through `??`
# (`File.listFiles()` is null for a non-directory) is a slice of the host class.
cat > "$WORK/jvm_host_overload_shapes.l" <<'LYRIC'
package JvmHostOverloadShapes
extern type JMath = "java.lang.Math"
extern type Duration = "java.time.Duration"
extern type JThread = "java.lang.Thread"
extern type JFile = "java.io.File"

func nanosOf(n: in Double): Duration {
  Duration.ofNanos(JMath.round(n * 1000000.0))
}

func waitFor(t: in JThread, ms: in Long): Unit {
  t.join(ms)
}

extern type JProcess = "java.lang.Process"

// A host call whose value a `Unit` block discards keeps its host result type.
func stopIf(p: in JProcess, flag: in Bool): Unit {
  if flag {
    p.destroyForcibly()
  }
}

extern type JBuf = "java.nio.ByteBuffer"

// A host `float` result is a `Float` (the checker types `getDouble` but not `getFloat`), a member the checker has
// no case for on a language `String` is the host string's own, and an `if`/`else` whose branches are untyped void
// host calls is `Unit` (D418).
func floatText(b: in JBuf): String {
  b.getFloat(0).toString()
}

func stringByteCount(s: in String): Int {
  JBuf.wrap(s.getBytes("US-ASCII")).remaining()
}

func joinEither(t: in JThread, quick: in Bool): Unit {
  if quick {
    t.join(1i64)
  } else {
    t.join()
  }
  ()
}

func childCount(path: in String): Int {
  val d = JFile.new(path)
  val children: slice[JFile] = d.listFiles() ?? []
  var n = 0
  var i = 0
  while i < children.length {
    val c: JFile = children[i]
    if c.isFile() {
      n = n + 1
    }
    i = i + 1
  }
  n
}

func main(): Int {
  val d = nanosOf(2.5)
  if d.toNanos() != 2500000 {
    return 1
  }
  if childCount("/definitely/not/a/directory") != 0 {
    return 2
  }
  val t = JThread.new()
  waitFor(t, 1)
  joinEither(t, true)
  joinEither(t, false)
  if stringByteCount("abc") != 3 {
    return 3
  }
  0
}
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_overload_shapes.l" -o "$WORK/jvm_host_overload_shapes.jar" >"$WORK/jvm_host_overload_shapes.log" 2>&1)
oline="$(grep "^TIR build census \[.*jvm_host_overload_shapes.l\]" "$WORK/jvm_host_overload_shapes.log" | head -1)"
if [[ -z "$oline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$oline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$oline")" ]]; then
  echo "FAIL (jvm_host_overload_shapes): not every body built"; grep -E "first error" "$WORK/jvm_host_overload_shapes.log" | head -3; fail=1
elif ! grep -q "^I0003 census \[.*jvm_host_overload_shapes.l\]: 0 diagnostic" "$WORK/jvm_host_overload_shapes.log"; then
  echo "FAIL (jvm_host_overload_shapes): the verifier rejected a built body"; fail=1
else
  run_built_jar jvm_host_overload_shapes; got=$?
  if [[ "$got" != "0" ]]; then echo "FAIL (jvm_host_overload_shapes): exit code $got, want 0"; fail=1; else echo "ok   jvm_host_overload_shapes"; fi
fi
# A call on a restored package's concrete type takes the default of the `impl` method it resolves to,
# not the interface's (language reference 6.1): the interface carries a declaration for each non-generic
# `impl` member that declares a default (D447).  Two types implement the same interface method (the language
# rejects two impls of one type that share a method name, T0139), each with its own default: 4 * 3, 5 * 7 and an
# explicit 5 * 2 add to 57, on both targets.
restored_impl_defaults() {
  local target="$1" dir="$WORK/impldef-$1"
  mkdir -p "$dir/lib/src" "$dir/app/src"
  cat > "$dir/lib/lyric.toml" <<'TOML'
[package]
name = "Id.Lib"
version = "0.1.0"

[project]
name = "Id.Lib"
output = "single"
output_assembly = "IdLib.dll"

[project.packages]
"IdLib" = "src/lib.l"
TOML
  cat > "$dir/lib/src/lib.l" <<'LYRIC'
package IdLib

pub interface Shape {
  func area(self: in Self, scale: in Int = 1): Int
}

pub record Sq {
  s: Int
}

pub record Circle {
  r: Int
}

impl Shape for Sq {
  func area(self: in Sq, scale: in Int = 3): Int {
    self.s * scale
  }
}

impl Shape for Circle {
  func area(self: in Circle, scale: in Int = 7): Int {
    self.r * scale
  }
}
LYRIC
  cat > "$dir/app/lyric.toml" <<'TOML'
[package]
name = "Id.App"
version = "0.1.0"

[dependencies]
"Id.Lib" = { path = "../lib" }

[project]
name = "Id.App"
output = "single"
output_assembly = "IdApp.dll"

[project.packages]
"IdApp" = "src/app.l"
TOML
  cat > "$dir/app/src/app.l" <<'LYRIC'
package IdApp
import IdLib

func main(): Int {
  val q = Sq(s = 4)
  val c = Circle(r = 5)
  q.area() + c.area() + c.area(2)
}
LYRIC
  (cd "$dir" && "$LYRIC" build --manifest "$dir/lib/lyric.toml" --target "$target" >"$dir/lib.log" 2>&1) || { echo "FAIL (restored_impl_defaults $target): the library did not build"; tail -3 "$dir/lib.log"; fail=1; return; }
  (cd "$dir" && "$LYRIC" build --verify-ir --manifest "$dir/app/lyric.toml" --target "$target" >"$dir/app.log" 2>&1) || { echo "FAIL (restored_impl_defaults $target): the consumer did not build"; tail -3 "$dir/app.log"; fail=1; return; }
  local line built total
  line="$(grep "^TIR build census \[.*app.l\]" "$dir/app.log" | head -1)"
  built="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$line")"
  total="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$line")"
  if [[ -z "$line" || "$built" != "$total" ]]; then
    echo "FAIL (restored_impl_defaults $target): $built of $total consumer bodies built"; grep -E "first error" "$dir/app.log" | head -3; fail=1; return
  fi
  if ! grep -q "^I0003 census \[.*app.l\]: 0 diagnostic" "$dir/app.log"; then
    echo "FAIL (restored_impl_defaults $target): the verifier rejected a built body"; fail=1; return
  fi
  local got
  (cd "$dir" && "$LYRIC" run --manifest "$dir/app/lyric.toml" --target "$target" >/dev/null 2>&1); got=$?
  if [[ "$got" != "57" ]]; then echo "FAIL (restored_impl_defaults $target): exit code $got, want 57"; fail=1; return; fi
  echo "ok   restored_impl_defaults $target"
}
restored_impl_defaults dotnet
restored_impl_defaults jvm

# A call on a restored package's generic record through an interface it implements through a generic
# `impl[T]` is a dispatch on the interface: the checker resolves it to the interface's member (the
# package interface keeps no `impl` member), and the receiver's own type arguments are not the callee's
# owner generics (D402).  `Box(v = 1).size(4)` is 4 * 2 = 8, on both targets.
restored_generic_impl_call() {
  local target="$1" dir="$WORK/genimpl-$1"
  mkdir -p "$dir/lib/src" "$dir/app/src"
  cat > "$dir/lib/lyric.toml" <<'TOML'
[package]
name = "Gi.Lib"
version = "0.1.0"

[project]
name = "Gi.Lib"
output = "single"
output_assembly = "GiLib.dll"

[project.packages]
"GiLib" = "src/lib.l"
TOML
  cat > "$dir/lib/src/lib.l" <<'LYRIC'
package GiLib

pub interface Sized {
  func size(self: in Self, scale: in Int): Int
}

pub record Box[T] {
  v: T
}

impl[T] Sized for Box[T] {
  func size(self: in Box[T], scale: in Int): Int {
    scale * 2
  }
}
LYRIC
  cat > "$dir/app/lyric.toml" <<'TOML'
[package]
name = "Gi.App"
version = "0.1.0"

[dependencies]
"Gi.Lib" = { path = "../lib" }

[project]
name = "Gi.App"
output = "single"
output_assembly = "GiApp.dll"

[project.packages]
"GiApp" = "src/app.l"
TOML
  cat > "$dir/app/src/app.l" <<'LYRIC'
package GiApp
import GiLib

func main(): Int {
  Box(v = 1).size(4)
}
LYRIC
  (cd "$dir" && "$LYRIC" build --manifest "$dir/lib/lyric.toml" --target "$target" >"$dir/lib.log" 2>&1) || { echo "FAIL (restored_generic_impl_call $target): the library did not build"; tail -3 "$dir/lib.log"; fail=1; return; }
  (cd "$dir" && "$LYRIC" build --verify-ir --manifest "$dir/app/lyric.toml" --target "$target" >"$dir/app.log" 2>&1) || { echo "FAIL (restored_generic_impl_call $target): the consumer did not build"; tail -3 "$dir/app.log"; fail=1; return; }
  local line built total
  line="$(grep "^TIR build census \[.*app.l\]" "$dir/app.log" | head -1)"
  built="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$line")"
  total="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$line")"
  if [[ -z "$line" || "$built" != "$total" ]]; then
    echo "FAIL (restored_generic_impl_call $target): $built of $total consumer bodies built"; grep -E "first error" "$dir/app.log" | head -3; fail=1; return
  fi
  if ! grep -q "^I0003 census \[.*app.l\]: 0 diagnostic" "$dir/app.log"; then
    echo "FAIL (restored_generic_impl_call $target): the verifier rejected a built body"; fail=1; return
  fi
  local got
  (cd "$dir" && "$LYRIC" run --manifest "$dir/app/lyric.toml" --target "$target" >/dev/null 2>&1); got=$?
  if [[ "$got" != "8" ]]; then echo "FAIL (restored_generic_impl_call $target): exit code $got, want 8"; fail=1; return; fi
  echo "ok   restored_generic_impl_call $target"
}
restored_generic_impl_call dotnet
restored_generic_impl_call jvm

# `x.toString()` on a range-subtype or distinct value: the checker records no callee for it, so the builder
# builds the built-in `toString` of the value (D406).  "5" and "12" have 3 characters.
check range_to_string_method 3 <<'LYRIC'
package RangeToStringMethod

pub type Cents = Long range 0 ..= 1000000
pub type Tag = Int

func show(c: in Cents): String {
  c.toString()
}

func showTag(t: in Tag): String {
  t.toString()
}

func main(): Int {
  show(Cents.from(5)).length + showTag(Tag.from(12)).length
}
LYRIC

# A host `String` result is a Lyric `String`, so `length` is the property: built, verified and run (exit code 5,
# the length of "12345").
cat > "$WORK/jvm_host_string_length.l" <<'LYRIC'
package JvmHostStringLength
extern type JString = "java.lang.String"

func main(): Int {
  JString.valueOf(12345).length
}
LYRIC
(cd "$WORK" && timeout 600 "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_string_length.l" -o "$WORK/jvm_host_string_length.jar" >"$WORK/jvm_host_string_length.log" 2>&1)
if ! grep -q "^TIR build census \[.*jvm_host_string_length.l\]: 1 of 1 function" "$WORK/jvm_host_string_length.log" ||
  ! grep -q "^I0003 census \[.*jvm_host_string_length.l\]: 0 diagnostic" "$WORK/jvm_host_string_length.log"; then
  echo "FAIL (jvm_host_string_length): not built and verified"; grep -E "error|census" "$WORK/jvm_host_string_length.log" | head -5; fail=1
else
  run_built_jar jvm_host_string_length
  got=$?
  if [[ "$got" != "5" ]]; then echo "FAIL (jvm_host_string_length): exit code $got, want 5"; fail=1; else echo "ok   jvm_host_string_length"; fi
fi

# Host chains the builder does not type stay counted and the verifier reports nothing: a chain on a
# boxed number, and a member the host class has no overload for.  Every body that builds must verify
# (D444, D445).
cat > "$WORK/jvm_host_chain_counted.l" <<'LYRIC'
package JvmHostChainCounted
extern type JInteger = "java.lang.Integer"
extern type JArrayList = "java.util.ArrayList"

func boxedHash(): Int {
  JInteger.valueOf(7).hashCode()
}

func firstOfEmpty(): Int {
  val l: JArrayList = JArrayList.new()
  l.toArray().length
}

func main(): Int { 0 }
LYRIC
(cd "$WORK" && timeout 600 "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_chain_counted.l" -o "$WORK/jvm_host_chain_counted.jar" >"$WORK/jvm_host_chain_counted.log" 2>&1)
if ! grep -q "^I0003 census \[.*jvm_host_chain_counted.l\]: 0 diagnostic" "$WORK/jvm_host_chain_counted.log"; then
  echo "FAIL (jvm_host_chain_counted): the verifier rejected a built body or the build did not finish"; grep "I0003" "$WORK/jvm_host_chain_counted.log" | head -3; fail=1
else
  echo "ok   jvm_host_chain_counted"
fi
# A local bound to a static host call's result is a host receiver, a void host call on a chain is typed
# Unit, and a static host call whose result is a `java.util.concurrent` class no `extern type` names is
# an argument to a host call (D434): the shape of `Std.HttpServer.startListener`.  Built and run.
cat > "$WORK/jvm_host_local_receiver.l" <<'LYRIC'
package JvmHostLocalReceiver
extern type JHttpServer = "com.sun.net.httpserver.HttpServer"
extern type JExchange = "com.sun.net.httpserver.HttpExchange"
extern type JInet = "java.net.InetSocketAddress"
extern type JExecutors = "java.util.concurrent.Executors"

func start(): Int {
  val addr = JInet.new(0)
  val server = JHttpServer.create(addr, 0)
  server.createContext("/", { ex: JExchange -> () })
  server.setExecutor(JExecutors.newVirtualThreadPerTaskExecutor())
  server.start()
  server.stop(0)
  0
}

func main(): Int { start() }
LYRIC
(cd "$WORK" && timeout 600 "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_local_receiver.l" -o "$WORK/jvm_host_local_receiver.jar" >"$WORK/jvm_host_local_receiver.log" 2>&1)
jline="$(grep "^TIR build census \[.*jvm_host_local_receiver.l\]" "$WORK/jvm_host_local_receiver.log" | head -1)"
if [[ -z "$jline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$jline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$jline")" ]]; then
  echo "FAIL (jvm_host_local_receiver): not every body built"; grep -E "first error" "$WORK/jvm_host_local_receiver.log" | head -3; fail=1
elif ! grep -q "^I0003 census \[.*jvm_host_local_receiver.l\]: 0 diagnostic" "$WORK/jvm_host_local_receiver.log"; then
  echo "FAIL (jvm_host_local_receiver): the verifier rejected a built body"; fail=1
else
  run_built_jar jvm_host_local_receiver; got=$?
  if [[ "$got" != "0" ]]; then echo "FAIL (jvm_host_local_receiver): exit code $got, want 0"; fail=1; else echo "ok   jvm_host_local_receiver"; fi
fi
# A `Std.*` package sees the `internal` functions of another `Std.*` package (`Std.Tls`'s `rawHandle`
# accessors, D432) and a user package does not: with `Std.TlsServerContext` imported, the two kernel functions
# that call them are built, and a user call of the accessor stays unresolved.
cat > "$WORK/std_internal_sigs.l" <<'LYRIC'
package StdInternalSigs
import Std.Core
import Std.TlsServerContext
import Std.Tls

func peek(id: in Identity): Int { 0 }

func main(): Int { 0 }
LYRIC
(cd "$WORK" && LYRIC_TIR_CENSUS_BODIES=1 timeout 900 "$LYRIC" build --verify-ir --target jvm "$WORK/std_internal_sigs.l" -o "$WORK/std_internal_sigs.jar" >"$WORK/std_internal_sigs.log" 2>&1)
if grep -q "^TIR body.unbuilt.Std.TlsServerContext::build\(Identity\|ClientCa\)KeyStore" "$WORK/std_internal_sigs.log" || ! grep -q "^TIR body.built.Std.TlsServerContext::buildIdentityKeyStore" "$WORK/std_internal_sigs.log"; then
  echo "FAIL (std_internal_sigs): a Std.TlsServerContext body that calls Std.Tls's internal accessor was not built"; fail=1
else
  echo "ok   std_internal_sigs"
fi
cat > "$WORK/user_internal_hidden.l" <<'LYRIC'
package UserInternalHidden
import Std.Core
import Std.Tls
import Std.TlsHost

func raw(id: in Identity): CertHandle { id.rawHandle() }

func main(): Int { 0 }
LYRIC
(cd "$WORK" && LYRIC_TIR_CENSUS_BODIES=1 timeout 900 "$LYRIC" build --verify-ir --target jvm "$WORK/user_internal_hidden.l" -o "$WORK/user_internal_hidden.jar" >"$WORK/user_internal_hidden.log" 2>&1)
if grep -q "^TIR body.built.UserInternalHidden::raw" "$WORK/user_internal_hidden.log" || ! grep -q "uncovered callee: .rawHandle" "$WORK/user_internal_hidden.log"; then
  echo "FAIL (user_internal_hidden): a user package called Std.Tls's internal accessor, or the call was not reported unresolved"; fail=1
else
  echo "ok   user_internal_hidden"
fi
# A user package that merely carries a `Std.` name is not the standard library (D432): it sees `pub` items only.
cat > "$WORK/user_std_named.l" <<'LYRIC'
package Std.MyOwn
import Std.Core
import Std.Tls
import Std.TlsHost

func raw(id: in Identity): CertHandle { id.rawHandle() }

func main(): Int { 0 }
LYRIC
(cd "$WORK" && LYRIC_TIR_CENSUS_BODIES=1 timeout 900 "$LYRIC" build --verify-ir --target jvm "$WORK/user_std_named.l" -o "$WORK/user_std_named.jar" >"$WORK/user_std_named.log" 2>&1)
if grep -q "^TIR body.built.Std.MyOwn::raw" "$WORK/user_std_named.log" || ! grep -q "uncovered callee: .rawHandle" "$WORK/user_std_named.log"; then
  echo "FAIL (user_std_named): a user package named Std.* called Std.Tls's internal accessor"; fail=1
else
  echo "ok   user_std_named"
fi
# A call on a generic host class applied to the function's own type parameters (`HashMap<K, V>.get`,
# the JVM kernel's `tryGetValue`): the checker records no type for the host's erased `Object` result, so
# the builder types it as the host `Object` and converts it where `V` is wanted.  Every function must build
# and the verifier must accept it.
cat > "$WORK/jvm_host_generic_result.l" <<'LYRIC'
package JvmHostGenericResult
extern type JMap[K, V] = "java.util.HashMap"

func tryGet[K, V](m: in JMap[K, V], key: in K, value: out V): Bool {
  value = m.get(key)
  m.containsKey(key)
}

func main(): Int { 0 }
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_generic_result.l" -o "$WORK/jvm_host_generic_result.jar" >"$WORK/jvm_host_generic_result.log" 2>&1)
gline="$(grep "^TIR build census \[.*jvm_host_generic_result.l\]" "$WORK/jvm_host_generic_result.log" | head -1)"
if [[ -z "$gline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$gline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$gline")" ]] || \
   ! grep -q "^I0003 census \[.*jvm_host_generic_result.l\]: 0 diagnostic" "$WORK/jvm_host_generic_result.log"; then
  echo "FAIL (jvm_host_generic_result): not every body built, or the verifier rejected one"; grep -E "first error|I0003" "$WORK/jvm_host_generic_result.log" | head -3; fail=1
else
  echo "ok   jvm_host_generic_result"
fi
# A host array result read as the host `Object` the context declares (`Std.HttpHost.buildClientSslContext`:
# `val tm: JObject = tmf.getTrustManagers()`): the call keeps the array type and an upcast gives `Object` (D434).
cat > "$WORK/jvm_host_array_as_object.l" <<'LYRIC'
package JvmHostArrayAsObject
extern type JTmf = "javax.net.ssl.TrustManagerFactory"
extern type JObj = "java.lang.Object"

func managers(t: in JTmf): Int {
  val o: JObj = t.getTrustManagers()
  0
}

func main(): Int { 0 }
LYRIC
(cd "$WORK" && timeout 600 "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_array_as_object.l" -o "$WORK/jvm_host_array_as_object.jar" >"$WORK/jvm_host_array_as_object.log" 2>&1)
if ! grep -q "^TIR build census \[.*jvm_host_array_as_object.l\]: 2 of 2" "$WORK/jvm_host_array_as_object.log" || \
   ! grep -q "^I0003 census \[.*jvm_host_array_as_object.l\]: 0 diagnostic" "$WORK/jvm_host_array_as_object.log"; then
  echo "FAIL (jvm_host_array_as_object): not every body built, or the verifier rejected one"; grep -E "first error|I0003" "$WORK/jvm_host_array_as_object.log" | head -3; fail=1
else
  echo "ok   jvm_host_array_as_object"
fi
# A local bound to a host result the checker leaves unchecked (`val v = m.computeIfAbsent(..)`, the host's
# `Object`) and read where a `String` is wanted: the read converts with `CvFromHost`, so the local's type
# and the read agree and the verifier accepts it (the I0003 `local-type` rule).
cat > "$WORK/jvm_host_local_read.l" <<'LYRIC'
package JvmHostLocalRead
extern type JHashMap = "java.util.HashMap"

func lookup(): String {
  val prefix = "v:"
  val m = JHashMap.new()
  val v = m.computeIfAbsent("key", { k: String -> prefix + k })
  v
}

func main(): Int { 0 }
LYRIC
(cd "$WORK" && "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_local_read.l" -o "$WORK/jvm_host_local_read.jar" >"$WORK/jvm_host_local_read.log" 2>&1)
if ! grep -q "^I0003 census \[.*jvm_host_local_read.l\]: 0 diagnostic" "$WORK/jvm_host_local_read.log"; then
  echo "FAIL (jvm_host_local_read): the verifier rejected a built body"; grep "I0003" "$WORK/jvm_host_local_read.log" | head -3; fail=1
else
  echo "ok   jvm_host_local_read"
fi

# A record and a function reached through an alias of a package that re-exports them (`pub use`):
# `L.Leaf(v = n)` and `L.ident(4)` have recorded callees (D420).
reexport_qualified() {
  local dir="$WORK/reexport_qualified"
  mkdir -p "$dir/src"
  cat > "$dir/lyric.toml" <<'TOML'
[package]
name    = "Fac"
version = "0.1.0"

[project]
name            = "Fac"
output          = "single"
output_assembly = "Fac.dll"

[project.packages]
"Pu.Inner" = "src/inner.l"
"Pu" = "src/pu.l"
"Pu.Main" = "src/main.l"
TOML
  cat > "$dir/src/inner.l" <<'LYRIC'
package Pu.Inner

pub record Leaf {
  v: Int
}

pub func ident(n: in Int): Int = n
LYRIC
  cat > "$dir/src/pu.l" <<'LYRIC'
package Pu

import Pu.Inner
pub use Pu.Inner

pub func own(): Int = 1
LYRIC
  cat > "$dir/src/main.l" <<'LYRIC'
package Pu.Main

import Pu as L

func leafOf(n: in Int): L.Leaf {
  L.Leaf(v = n)
}

func main(): Int {
  val a = L.ident(4)
  val b = leafOf(5).v
  a + b
}
LYRIC
  (cd "$dir" && "$LYRIC" build --verify-ir --manifest "$dir/lyric.toml" >"$dir/build.log" 2>&1) || { echo "FAIL (reexport_qualified): the project did not build"; tail -3 "$dir/build.log"; fail=1; return; }
  local line built total
  line="$(grep "^TIR build census \[.*main.l\]" "$dir/build.log" | head -1)"
  built="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$line")"
  total="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$line")"
  if [[ -z "$line" || "$built" != "$total" ]]; then
    echo "FAIL (reexport_qualified): $built of $total bodies built"; grep -E "first error" "$dir/build.log" | head -3; fail=1; return
  fi
  if ! grep -q "^I0003 census \[.*main.l\]: 0 diagnostic" "$dir/build.log"; then
    echo "FAIL (reexport_qualified): the verifier rejected a built body"; fail=1; return
  fi
  echo "ok   reexport_qualified"
}
reexport_qualified

# A module value initialised from another module value takes the value the checker resolved (#9161, D1701): its own
# package's, an imported one over a same-named constant of a package it does not import, and a qualified read.
module_value_reads() {
  local dir="$WORK/module_value_reads"
  mkdir -p "$dir/lib" "$dir/other" "$dir/app"
  cat > "$dir/lyric.toml" <<'TOML'
[package]
name = "ModVals"
version = "0.1.0"

[project]
name = "ModVals"
output = "single"
output_assembly = "ModVals.dll"

[project.packages]
"Mv.Lib" = "lib"
"Mv.Other" = "other"
"Mv.App" = "app"
TOML
  cat > "$dir/lib/lib.l" <<'LYRIC'
package Mv.Lib

pub val Shared: Int = 11
pub val Flag: Bool = true
LYRIC
  cat > "$dir/other/other.l" <<'LYRIC'
package Mv.Other

pub val Shared: Int = 99
LYRIC
  cat > "$dir/app/main.l" <<'LYRIC'
package Mv.App

import Mv.Lib

val A: Int = 7
val B: Int = A
val C: Int = Shared
val D: Long = A
val F: Bool = Flag
val g = A
val h = Shared
val j = Mv.Lib.Shared

func main(): Int {
  if B != 7 or C != 11 or D != 7i64 or not F or g != 7 or h != 11 or j != 11 {
    return 1
  }
  0
}
LYRIC
  (cd "$dir" && "$LYRIC" build --verify-ir --manifest "$dir/lyric.toml" >"$dir/build.log" 2>&1) || { echo "FAIL (module_value_reads): the project did not build"; tail -3 "$dir/build.log"; fail=1; return; }
  (cd "$dir" && dotnet bin/ModVals.dll >/dev/null 2>&1) || { echo "FAIL (module_value_reads): wrong values"; fail=1; return; }
  echo "ok   module_value_reads"
}
module_value_reads

# An aspect's `config` read from the environment (docs/26 section 8, D1695); the native target's run is in
# native-via-tir-e2e.sh.
LYRIC_BIN="$LYRIC" bash "$REPO_ROOT/scripts/ci/aspect-config-env.sh" dotnet jvm || fail=1

# Names re-exported by name (`pub use P.{a, b}`, D1686): a function, a union with its cases and a module `val`,
# seen bare, qualified and through a further re-export, on both managed targets.
reexport_names() {
  local dir="$WORK/reexport_names" t out
  mkdir -p "$dir/money" "$dir/facade" "$dir/outer" "$dir/app"
  cat > "$dir/lyric.toml" <<'TOML'
[package]
name    = "Rn"
version = "0.1.0"

[project]
name    = "Rn"

[project.packages]
"Money" = "money"
"Facade" = "facade"
"Outer" = "outer"
"App" = "app"
TOML
  cat > "$dir/money/money.l" <<'LYRIC'
package Money

pub union Coin {
  case Penny
  case Note(value: Int)
}

pub val limit: Int = 9

pub func amount(): Int { 42 }

pub func worth(c: in Coin): Int {
  match c {
    case Penny -> 1
    case Note(v) -> v
  }
}

pub func other(): Int { 7 }
LYRIC
  printf 'package Facade\n\npub use Money.{amount, Coin, worth, limit}\n' > "$dir/facade/facade.l"
  printf 'package Outer\n\npub use Facade.{amount}\n' > "$dir/outer/outer.l"
  cat > "$dir/app/app.l" <<'LYRIC'
package App

import Facade
import Facade.{amount as amt}
import Outer as O
import Std.Console

func main(): Unit {
  println(toString(amount() + amt() + Facade.amount() + O.amount() + Facade.limit + worth(Coin.Penny)))
  println(toString(worth(Note(value = 5))))
}
LYRIC
  for t in dotnet jvm; do
    out="$( (cd "$dir" && "$LYRIC" run --manifest lyric.toml --target "$t") 2>&1 )" || { echo "FAIL (reexport_names $t): did not run"; echo "$out" | tail -4; fail=1; continue; }
    if ! grep -qx "178" <<<"$out" || ! grep -qx "5" <<<"$out"; then
      echo "FAIL (reexport_names $t): expected 178 and 5"; echo "$out" | tail -4; fail=1
    else
      echo "ok   reexport_names ($t)"
    fi
  done
}
reexport_names

# `b.withMutPointer(f)` on a buffer and `w.upgrade()` on a `NativeWeak` have no declared callee: the
# checker records them as built-in calls by name (D421).  Native only, so built for native.
native_member_intrinsics() {
  local src="$WORK/native_member_intrinsics.l" log="$WORK/native_member_intrinsics.log"
  cat > "$src" <<'LYRIC'
package App

import Std.Core

extern func cMemset(p: NativePtr[Byte], c: Int, n: Long): NativePtr[Byte] = "memset"

record Node {
  name: String
}

@unsafe_ffi
func fillSeven(b: inout buffer[Byte]): Unit {
  val _ = b.withMutPointer({ p: NativePtr[Byte] ->
    val _ = cMemset(p, 7, 4)
    0
  })
}

func lengthOf(w: in NativeWeak[Node]): Int {
  match w.upgrade() {
    case Some(n) -> n.name.length
    case None -> 0
  }
}

func main(): Int = 0
LYRIC
  (cd "$WORK" && "$LYRIC" build --verify-ir --target native "$src" -o "$WORK/native_member_intrinsics" >"$log" 2>&1)
  local line built total
  line="$(grep "^TIR build census" "$log" | head -1)"
  built="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$line")"
  total="$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$line")"
  if [[ -z "$line" || "$built" != "$total" ]]; then
    echo "FAIL (native_member_intrinsics): $built of $total bodies built"; grep -E "first error" "$log" | head -3; fail=1; return
  fi
  if ! grep -q "^I0003 census .*: 0 diagnostic" "$log"; then
    echo "FAIL (native_member_intrinsics): the verifier rejected a built body"; grep "I0003" "$log" | head -3; fail=1; return
  fi
  echo "ok   native_member_intrinsics"
}
native_member_intrinsics

# A bare `None` returned from a generic function (`return None` in `Option[T]`): the checker leaves it untyped,
# so the `return` settles it to the function's declared return type (D409).  `c(0, 5)` is `None` and `c(1, 5)` is
# `Some(5)`: 0 + 5 = 5.
check return_hole_in_generic 5 <<'LYRIC'
package ReturnHoleInGeneric
import Std.Core

func pick[T](n: in Int, x: in T): Option[T] {
  if n == 0 {
    return None
  }
  Some(value = x)
}

func main(): Int {
  val a: Option[Int] = pick(0, 5)
  val b: Option[Int] = pick(1, 5)
  val x = match a {
    case Some(v) -> v
    case None -> 0
  }
  val y = match b {
    case Some(v) -> v
    case None -> 0
  }
  x + y
}
LYRIC

# The host shapes of the JVM kernels (D435, D436): a host string held in a local and read as a `String`
# (`Web.Kernel.Runtime.buildJvmRequest`), `.length` of a local holding a host byte array
# (`Std.HashHost.hostSha512File`), a raw `Map.Entry`'s `Object` key and value passed to `String` parameters
# (`Std.EnvironmentHost.hostForEachOverlayVar`), and the erased `Object` result of a `String` map read at `String?`
# (`hostSetEnvironmentVariable`).  Every body builds and the verifier accepts it; the program is run.
cat > "$WORK/jvm_host_kernel_shapes.l" <<'LYRIC'
package JvmHostKernelShapes
extern type JUri = "java.net.URI"
extern type JFis = "java.io.FileInputStream"
extern type JMap = "java.util.HashMap"
extern type JIter = "java.util.Iterator"
extern type JEntry = "java.util.Map$Entry"
extern type JCm[K, V] = "java.util.concurrent.ConcurrentHashMap"
extern type JExecutorService = "java.util.concurrent.ExecutorService"
extern type JRunnable = "java.lang.Runnable"
extern type JSb = "java.lang.StringBuilder"

record Req { path: String }

func stringLocal(u: in JUri): Req {
  val path = u.getPath()
  Req(path = path)
}

func arrayLength(s: in JFis): Int {
  var chunk = s.readNBytes(4)
  var rounds = 0
  while chunk.length > 0 {
    rounds = rounds + 1
    chunk = s.readNBytes(4)
  }
  rounds
}

func entries(m: in JMap, action: in (String, String) -> Unit): Unit {
  val it: JIter = m.entrySet().iterator()
  while it.hasNext() {
    val e: JEntry = it.next()
    action(e.getKey(), e.getValue())
  }
}

func putIgnored(m: in JCm[String, String]): Unit {
  val _: String? = m.put("a", "b")
}

func submitIgnored(e: in JExecutorService, r: in JRunnable): Unit {
  val _ = e.submit(r)
}

func appendTail(sb: in JSb, text: in String): Unit {
  sb.append(text)
}

func ignoreEntry(k: in String, v: in String): Unit {
  ()
}

// The shapes run, not only build: each is called with a real host value (`putIgnored` and `submitIgnored` need a
// generic or interface host value a program cannot construct yet, docs/48 Q48-001, so they are built only).
func main(): Int {
  if stringLocal(JUri.create("http://h/p/q")).path != "/p/q" {
    return 1
  }
  val sb = JSb.new()
  appendTail(sb, "ab")
  appendTail(sb, "cd")
  if sb.toString() != "abcd" {
    return 2
  }
  val m = JMap.new()
  entries(m, ignoreEntry)
  0
}
LYRIC
(cd "$WORK" && timeout 600 "$LYRIC" build --verify-ir --target jvm "$WORK/jvm_host_kernel_shapes.l" -o "$WORK/jvm_host_kernel_shapes.jar" >"$WORK/jvm_host_kernel_shapes.log" 2>&1)
kline="$(grep "^TIR build census \[.*jvm_host_kernel_shapes.l\]" "$WORK/jvm_host_kernel_shapes.log" | head -1)"
if [[ -z "$kline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$kline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$kline")" ]] || \
   ! grep -q "^I0003 census \[.*jvm_host_kernel_shapes.l\]: 0 diagnostic" "$WORK/jvm_host_kernel_shapes.log"; then
  echo "FAIL (jvm_host_kernel_shapes): not every body built, or the verifier rejected one"; grep -E "first error|I0003" "$WORK/jvm_host_kernel_shapes.log" | head -4; fail=1
else
  run_built_jar jvm_host_kernel_shapes; got=$?
  if [[ "$got" != "0" ]]; then echo "FAIL (jvm_host_kernel_shapes): exit code $got, want 0"; fail=1; else echo "ok   jvm_host_kernel_shapes"; fi
fi
# `format1`-`format4` take their arguments of any type, as `println` does (the checker types their
# parameters with holes), so an `Int` or a `Bool` argument is not an argument the builder cannot check
# (D407).  The program formats a number, a bool and a string and exits with their text's length: "a=42" is 4.
check format_builtin_args 4 <<'LYRIC'
package FormatBuiltinArgs

func main(): Int {
  val a = format1("a={0}", 42)
  val b = format3("{0}-{1}-{2}", 1, true, "x")
  val c = format2("{0}{1}", 1.5, 'c')
  val d = format4("{0}{1}{2}{3}", 1, 2, true, "z")
  println(b)
  println(c)
  println(d)
  a.length
}
LYRIC

# A package-qualified enum case (`Std.Http.GET` with `import Std.Http`) is typed as its enum and
# recorded as the case, so the builder builds it (#8613).
check package_qualified_enum_case 3 <<'LYRIC'
package Shapes0
import Std.Core
import Std.Http

func code(m: in HttpMethod): Int {
  match m {
    case GET -> 3
    case _ -> 4
  }
}

func main(): Int {
  code(Std.Http.GET)
}
LYRIC

# Package-qualified calls in aspect advice copied from another package's template
# (`Resilience.sleepMs(delay)` in `Resilience.Retry`) are folded like the consumer's own, so
# the weaver-synthesized B-mode specialisations in lyric-resilience's tests build (#8613).
bmode_log="$WORK/bmode_qualified_calls.log"
(cd "$REPO_ROOT" && LYRIC_VERIFY_IR=1 timeout 900 "$LYRIC" test --manifest lyric-resilience/lyric.toml >"$bmode_log" 2>&1)
bline="$(grep "^TIR build census \[.*resilience_tests.l\]" "$bmode_log" | head -1)"
if [[ -z "$bline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$bline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$bline")" ]] || \
   ! grep -q "^== summary: 1 passed, 0 failed" "$bmode_log"; then
  echo "FAIL (bmode_qualified_calls): not every body of lyric-resilience's tests built, or they failed"; grep -E "first error|no callee" "$bmode_log" | head -4; fail=1
else
  echo "ok   bmode_qualified_calls"
fi

# `.toArray()` of a slice is the identity and typed as the slice, so a call on one builds and its
# result reads like any slice (#8613).
check slice_to_array 3 <<'LYRIC'
package Shapes0
import Std.Core

record Ann {
  name: String
  args: slice[String]
}

func total(xs: in slice[Int]): Int {
  xs.toArray().length
}

func main(): Int {
  val a = Ann(name = "x", args = [])
  if a.args.toArray().length != 0 {
    return 1
  }
  total([1, 2, 3])
}
LYRIC

# A read of a `config` block field (`Settings.port`) is a module value of the package, built as one
# named `Pkg::Settings::port` (#8613).
check config_field_read 7 <<'LYRIC'
package Shapes0
import Std.Core

config Settings {
  port: Int = 7
  host: String = "localhost"
}

func portPlusOne(): Int {
  Settings.port + 1
}

func main(): Int {
  val h: String = Settings.host
  if h.length == 0 {
    return 1
  }
  portPlusOne() - 1
}
LYRIC

# `LogLevel.Info` where two packages declare an enum `LogLevel` (`Std.Log`, `Std.Logging`): the checker
# leaves the read to the expected type, and the builder settles it as that enum's case (#8613).
sline_log="$WORK/logging_shared_case.log"
(cd "$REPO_ROOT" && LYRIC_VERIFY_IR=1 timeout 900 "$LYRIC" test --manifest lyric-logging/lyric.toml >"$sline_log" 2>&1)
sline="$(grep "^TIR build census \[.*logging_tests.l\]" "$sline_log" | head -1)"
if [[ -z "$sline" || "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\1/' <<<"$sline")" != "$(sed -E 's/.*: ([0-9]+) of ([0-9]+) function.*/\2/' <<<"$sline")" ]] || \
   ! grep -q "^== summary: 1 passed, 0 failed" "$sline_log"; then
  echo "FAIL (logging_shared_case): not every body of lyric-logging's tests built, or they failed"; grep -E "first error" "$sline_log" | head -4; fail=1
else
  echo "ok   logging_shared_case"
fi

# A generic record constructed in a lambda whose parameter types the checker erased (`{ k, v -> out.add(Ent(key = k,
# value = v)) }` against a generic callee's `(K, V) -> Unit`): the checker recorded no constructor signature, so
# the fields are the record's at the arguments the node settled at (D408).  One entry is added: exit 1.
check settled_record_ctor 1 <<'LYRIC'
package SettledRecordCtor
import Std.Collections

pub record Ent[K, V] {
  key: K
  value: V
}

func entries[K, V](m: in Map[K, V]): List[Ent[K, V]] {
  val result: List[Ent[K, V]] = newListWithCapacity(m.count)
  dictForEachEntry(m, { k, v -> result.add(Ent(key = k, value = v)) })
  result
}

func main(): Int {
  val m: Map[String, Int] = newMap()
  m.add("a", 1)
  entries(m).count
}
LYRIC

# `Err(e)?` and `None?` never yield: the failure is the operand itself.  As a statement, bound to a
# local that is read, as the left operand of `==`, and as a condition, each builds and runs (#8613).
check propagate_never 15 <<'LYRIC'
package Shapes0
import Std.Core

func a(fail: in Bool): Result[Int, String] {
  if fail {
    Err(error = "stopped")?
  }
  Ok(value = 1)
}

func b(fail: in Bool): Option[Int] {
  if fail {
    None?
  }
  Some(value = 2)
}

func c(fail: in Bool): Option[Int] {
  if fail {
    val s = None?
    return Some(value = s.length)
  }
  Some(value = 3)
}

func d(fail: in Bool): Result[Int, String] {
  if fail {
    if Err(error = "eq")? == "s" {
      return Ok(value = 9)
    }
  }
  Ok(value = 4)
}

func e(fail: in Bool): Result[Int, String] {
  if fail {
    if Err(error = "c")? {
      return Ok(value = 9)
    }
  }
  Ok(value = 5)
}

func unwrapped(r: in Result[Int, String]): Int {
  match r {
    case Ok(v) -> v
    case Err(_) -> 100
  }
}

func main(): Int {
  val ob = match b(false) { case Some(v) -> v; case None -> 100 }
  val oc = match c(false) { case Some(v) -> v; case None -> 100 }
  unwrapped(a(false)) + ob + oc + unwrapped(d(false)) + unwrapped(e(false))
}
LYRIC

# `?` of an `if`, `match` or block whose every branch fails, a tuple element and a member of a value that never
# exists, and a bare `None` assigned into a field of a generic protected type each build and run (#8613, D618).
check propagate_compound 112 <<'LYRIC'
package Shapes0
import Std.Core

func ifAll(c: in Bool): Result[Int, String] {
  val s = (if c { Err(error = "then") } else { Err(error = "else") })?
  Ok(value = s.length)
}

func matchAll(n: in Int): Option[Int] {
  val s = (match n { case 0 -> None; case _ -> None })?
  Some(value = s.length)
}

func tupleMember(fail: in Bool): Result[Int, String] {
  if fail {
    val (s, n) = (Err(error = "t")?, 1)
    return Ok(value = s.length + n)
  }
  Ok(value = 3)
}

protected type Slot[T] {
  var item: Option[T] = None
  entry put(v: in T): Unit {
    item = Some(value = v)
  }
  entry take(): Option[T] {
    val taken = item
    item = None
    taken
  }
}

func unwrapped(r: in Result[Int, String]): Int {
  match r {
    case Ok(v) -> v
    case Err(_) -> 100
  }
}

func main(): Int {
  val a = match ifAll(true) { case Ok(v) -> v; case Err(_) -> 4 }
  val b = match matchAll(0) { case Some(v) -> v; case None -> 5 }
  val s: Slot[Int] = Slot()
  s.put(3)
  val t = match s.take() { case Some(v) -> v; case None -> 0 }
  a + b + unwrapped(tupleMember(true)) + t
}
LYRIC

# A bracket literal mixing a typed construction with an open one (`[Some(1), None]`, `[Ok(1), Err("e")]`), and
# an equality whose left operand is open (`None == f()`): the open parts take the type their neighbours give,
# each built with `--verify-ir` and run (#8613).
check list_literal_open_elements 9 <<'LYRIC'
package Shapes0
import Std.Core

func mixed(): slice[Option[Int]] {
  val xs = [Some(1), None, Some(3)]
  xs
}

func results(): slice[Result[Int, String]] {
  val rs = [Ok(1), Err("abc"), Ok(5)]
  rs
}

func five(): Option[Int] {
  Some(5)
}

func main(): Int {
  var t = 0
  for o in [None, Some(2), None] {
    match o {
      case Some(v) -> {
        t = t + v
      }
      case None -> {
      }
    }
  }
  val same = if None == five() { 0 } else { 1 }
  mixed().length + results().length + t + same
}
LYRIC

# A local whose type its uses fix (`var xs = newList()` then `xs.add(Seed(...))`, a map filled by `add` and an
# index store, an element of an open tuple), the binder of a `for` over it, `T.default()` in a generic body, a
# bracket literal passed as a `List` parameter, a tuple assigned over an open
# one: each takes the type its context fixes (D680).
check open_local_shapes 240 <<'LYRIC'
package Shapes2
import Std.Core
import Std.Collections

record Seed {
  n: Int
}

func zeroOf[T](x: in T): T
  where T: Default
{
  T.default()
}

func storesOnly(): Int {
  var xs = newList()
  xs.add(Seed(n = 10))
  xs.add(Seed(n = 11))
  var t = 0
  for s in xs {
    t = t + s.n
  }
  t
}

func mapSet(): Int {
  val m = newMap()
  m.add("a", 1)
  m["b"] = 2
  m["a"] + m["b"]
}

func tupleStores(): Int {
  val t = (newList(), 3)
  val (xs, n) = t
  xs.add(n)
  xs.add(4)
  xs.count * 100 + xs[0] + xs[1]
}

func countSome[T](xs: in List[Option[T]]): Int {
  xs.count
}

func optionsOf[T](x: in T): Int {
  countSome([Some(value = x), None])
}

func viaArm(c: in Bool): Int {
  var t = (Err("abc"), 1)
  if c {
    t = (Ok(5), 2)
  }
  match t {
    case (Ok(v), n) -> v + n
    case (Err(_), n) -> n
  }
}

func main(): Int {
  storesOnly() + mapSet() + tupleStores() + optionsOf(1) + zeroOf(5) + viaArm(true)
}
LYRIC

# A yielded `None` takes the generator's declared type, as a returned one takes the function's (D680).
check generator_yield_none "" <<'LYRIC'
package Shapes3
import Std.Core

async func options(): Option[Int] {
  yield Some(value = 4)
  yield None
  yield Some(value = 6)
}

func main(): Int { 0 }
LYRIC

# A bare case name of a payload-bearing case matches the case whatever its payload is, and builds as the case
# with a wildcard per payload field (D685, #8230): `Err` here, not a binding.
check bare_payload_case 0 <<'LYRIC'
package Shapes4
import Std.Core

func isErr(r: in Result[Int, String]): Int {
  match r {
    case Err -> 1
    case _ -> 0
  }
}

func main(): Int {
  isErr(Ok(value = 1)) + isErr(Err(error = "x")) - 1
}
LYRIC

# An interface method with type parameters of its own, called on an interface-typed value, is an interface call
# carrying the call's type arguments (D687).
check interface_generic_method 12 <<'LYRIC'
package Shapes5
import Std.Core

interface Echo {
  func id[U](self: in Self, x: in U): U
}

record R {
  n: Int
}

impl Echo for R {
  func id[V](self: in R, x: in V): V = x
}

func main(): Int {
  val e: Echo = R(n = 1)
  e.id(5) + e.id(7)
}
LYRIC

# A package-qualified callee under explicit type arguments, and an alias-qualified call through
# `import P as A`, record their callee (D688).
check qualified_generic_and_alias_calls 8 <<'LYRIC'
package Shapes6
import Std.Core
import Std.Buffer as Buf

func main(): Int {
  val o: Option[Int] = None
  val b = Buf.fromSlice([1u8, 2u8, 3u8])
  Core.unwrapOr[Int](o, 5) + Buf.toSlice(b).length
}
LYRIC

# `Nat` conversions: `toNat` of an `Int` and `Double`, then `toInt`/`toLong` of the `Nat` (D689).
check nat_conversions 9 <<'LYRIC'
package Shapes7
import Std.Core

func main(): Int {
  val i: Int = 5
  val d: Double = 3.7
  val l: Long = i.toNat().toLong()
  i.toNat().toInt() + d.toNat().toInt() + l.toInt() - 4
}
LYRIC

# A plain function called by method syntax on a primitive receiver binds to its first parameter (D691).
check primitive_method_syntax 5 <<'LYRIC'
package Shapes9
import Std.Core
import Std.String

func shout(s: in String, n: in Int): Int = s.length + n

func main(): Int {
  val s = "abc"
  val same = s.equalsCaseInsensitive("ABC")
  if same { s.shout(2) } else { 0 }
}
LYRIC

# A lambda whose body ends in a `try` yields the value of the `try`, a catch that panics included (D690).
check lambda_ending_in_try 6 <<'LYRIC'
package Shapes8
import Std.Core

func three(): Int = 3

func main(): Int {
  val f: () -> Int = { -> try { three() } catch Bug as b { panic(b.message) } }
  f() + f()
}
LYRIC

# Arguments the checker left open take their parameter's type: a bare `None` and a construction through a function
# value, and a tuple holding `None` as a union case's payload (D692).
check open_arguments 7 <<'LYRIC'
package Shapes10
import Std.Core

union Wrapped {
  case Held(p: (Option[Int], Int))
  case Empty
}

func pairSum(p: in (Option[Int], Int)): Int {
  match p {
    case (Some(x), n) -> x + n
    case (None, n) -> n
  }
}

func main(): Int {
  val f = { o: Option[Int] -> match o { case Some(v) -> v; case None -> 0 } }
  val g = { r: Result[Int, String] -> match r { case Ok(v) -> v; case Err(e) -> e.length } }
  val w = Held((None, 6))
  val a = match w {
    case Held(p) -> pairSum(p)
    case Empty -> 0
  }
  a + f(None) + g(Err(error = "x"))
}
LYRIC

# A `for` over the result of an instance method of an `import extern` type iterates through the host's protocol (D693).
check host_iteration_element 3 <<'LYRIC'
package Shapes11
import Std.Core
import extern System.Text.RegularExpressions.{Regex}

func main(): Int {
  val re = Regex.new("a+")
  var count = 0
  for m in re.Matches("a aa aaa") {
    count = count + 1
  }
  count
}
LYRIC

# A method call on a Result or Option naming a plain function is that function called with the receiver
# first (D785): the checker types it, so the builder has a callee and a result type.
check monad_plain_function_method_call 5 <<'LYRIC'
package Shapes12
import Std.Core

func twice(r: in Result[Int, String]): Int {
  2
}

func some(o: in Option[Int]): Int {
  3
}

func main(): Int {
  val r: Result[Int, String] = Ok(value = 1)
  val o: Option[Int] = Some(value = 1)
  r.twice() + o.some()
}
LYRIC

# A binary operator between an Int and a Long operand, on either side (#9078): the builder states the
# widening on the narrower operand, so a backend never sees two operand types.
check mixed_width_binary 0 <<'LYRIC'
package Shapes13

func main(): Int {
  val i: Int = 2147483647
  val l: Long = 1i64
  val a = i + l
  val b = l + i
  val c = l < i
  if a == 2147483648i64 and b == 2147483648i64 and c == true { return 0 }
  return 1
}
LYRIC

# A match arm of a type from a package the file does not import joined with an open `newList()` (D769): the
# checker spells the join's type by its package (`Rep.A.Prop`), which the builder resolves without the
# file's import rule, as a spelling the checker made and no source of the file's.
mkdir -p "$WORK/unimp/src"
cat > "$WORK/unimp/lyric.toml" <<'TOML'
[package]
name = "Unimp"
version = "0.1.0"

[project]
name = "Unimp"
output = "single"
output_assembly = "Unimp.dll"

[project.packages]
"Rep.A" = "src/a.l"
"Rep.B" = "src/b.l"
"Rep.Main" = "src/main.l"
TOML
cat > "$WORK/unimp/src/a.l" <<'LYRIC'
package Rep.A

pub record Prop {
  name: String
  value: String
}
LYRIC
cat > "$WORK/unimp/src/b.l" <<'LYRIC'
package Rep.B
import Std.Core
import Std.Collections
import Rep.A.{Prop}

pub union Wire {
  case WEl(tag: String, props: List[Prop])
  case WEmpty
}

pub func getWire(i: Int): Option[Wire] {
  if i > 0 { Some(value = WEl(tag = "a", props = newList())) } else { None }
}
LYRIC
cat > "$WORK/unimp/src/main.l" <<'LYRIC'
package Rep.Main
import Std.Core
import Std.Collections
import Rep.B.{Wire, WEl, WEmpty, getWire}

func pick(i: Int): Int {
  val g = match getWire(i) { case Some(WEl(_, props)) -> props; case _ -> newList() }
  g.count
}

func main(): Int {
  pick(1) + pick(0)
}
LYRIC
(cd "$WORK/unimp" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/unimp.log" 2>&1)
if grep -q "TIR build census \[.*src/main.l\]: 2 of 2 function bodies built" "$WORK/unimp.log" && \
   grep -q "I0003 census \[.*src/main.l\]: 0 diagnostic" "$WORK/unimp.log"; then
  echo "ok   unimported_type_in_open_join"
else
  echo "FAIL (unimported_type_in_open_join)"; grep -E "first error" "$WORK/unimp.log" | head -3; fail=1
fi

# A `for` over an async generator's call (D1038): the iterable is the direct call, typed by the yielded type, which the
# verifier accepts only as a `for` iterable; the generator may be declared in another package of the build.
check generator_for "" <<'LYRIC'
package Shapes18

async func three(): Int {
  yield 1
  yield 2
  yield 3
}

func total(): Int {
  var s = 0
  for x in three() {
    s = s + x
  }
  s
}
LYRIC
mkdir -p "$WORK/genproj/src/lib" "$WORK/genproj/src/app"
cat > "$WORK/genproj/lyric.toml" <<'TOML'
[package]
name = "GenShapes"
version = "0.1.0"

[project]
name = "GenShapes"
output = "single"
output_assembly = "GenShapes.dll"

[project.packages]
"GenShapes.Lib" = "src/lib"
"GenShapes.App" = "src/app"
TOML
cat > "$WORK/genproj/src/lib/lib.l" <<'LYRIC'
package GenShapes.Lib

pub async func three(): Int {
  yield 1
  yield 2
  yield 3
}
LYRIC
cat > "$WORK/genproj/src/app/app.l" <<'LYRIC'
package GenShapes.App

import GenShapes.Lib

func total(): Int {
  var s = 0
  for x in three() {
    s = s + x
  }
  s
}
LYRIC
(cd "$WORK/genproj" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/genproj.log" 2>&1)
if grep -q "TIR build census \[.*src/app/app.l\]: 1 of 1 function bodies built" "$WORK/genproj.log" && \
   grep -q "I0003 census \[.*src/app/app.l\]: 0 diagnostic" "$WORK/genproj.log"; then
  echo "ok   generator_for_other_package"
else
  echo "FAIL (generator_for_other_package)"; grep -E "first error|I0003" "$WORK/genproj.log" | head -3; fail=1
fi

# A generic of a restored package is taken from its interface's carried body unless the body reaches a private helper nothing
# emits yet (docs/70 section 9.4, D1232): `ident` is specialised, `viaHidden` is held back.
mkdir -p "$WORK/carriedproj/src/lib" "$WORK/carriedproj/src/app"
cat > "$WORK/carriedproj/lyric.toml" <<'TOML'
[package]
name = "CarriedShapes"
version = "0.1.0"

[project]
name = "CarriedShapes"
output = "single"
output_assembly = "CarriedShapes.dll"

[project.packages]
"CarriedShapes.Lib" = "src/lib"
"CarriedShapes.App" = "src/app"
TOML
cat > "$WORK/carriedproj/src/lib/lib.l" <<'LYRIC'
package CarriedShapes.Lib

func hidden(n: in Int): Int {
  n + 1
}

pub func ident[T](x: in T): T {
  x
}

pub func viaHidden[T](x: in T): T {
  val k = hidden(1)
  x
}
LYRIC
cat > "$WORK/carriedproj/src/app/app.l" <<'LYRIC'
package CarriedShapes.App

import CarriedShapes.Lib

func main(): Int {
  val a = ident(3)
  val b = viaHidden(4)
  a + b - 7
}
LYRIC
(cd "$WORK/carriedproj" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/carriedproj.log" 2>&1)
# dotnet emits every private function public in its host class (D1205) and adopts the carried-body provider (D1208), so `viaHidden`'s body that
# reaches the hidden `hidden` is complete: both generics are specialised from a carried body and none is held back.
if grep -q "mono carried census \[.*src/app/app.l\]: 2 generic(s) specialised from a carried body, 0 held back, 0 verifier diagnostic" "$WORK/carriedproj.log"; then
  echo "ok   carried_generic_census"
else
  echo "FAIL (carried_generic_census)"; grep -E "carried census|held back" "$WORK/carriedproj.log" | head -3; fail=1
fi

# A carried generic over a generic invariant type gets the type's boundary checks through a generic checker written in the
# consumer, so it is no longer held back (D1239); a violated invariant panics with the AST path's text and a satisfied one runs.
mkdir -p "$WORK/geninvproj/src/lib" "$WORK/geninvproj/src/app"
sed -e 's/CarriedShapes/GenInvShapes/g' "$WORK/carriedproj/lyric.toml" > "$WORK/geninvproj/lyric.toml"
cat > "$WORK/geninvproj/src/lib/lib.l" <<'LYRIC'
package GenInvShapes.Lib

pub record Box[U] {
  v: U
  n: Int
  invariant: n >= 0
}

pub func make[T](v: in T, n: in Int): Box[T] {
  Box(v = v, n = n)
}
LYRIC
for want in ok bad; do
  n=5
  if [ "$want" = bad ]; then n=-1; fi
  cat > "$WORK/geninvproj/src/app/app.l" <<LYRIC
package GenInvShapes.App

import GenInvShapes.Lib

func main(): Int {
  val b = make(1, $n)
  b.n - 5
}
LYRIC
  # The native cases of this fixture are in native-via-tir-e2e.sh: this script runs in the census job, which has no native toolchain.
  targets="dotnet"
  for target in $targets; do
    if [ "$want" = ok ] && [ "$target" = dotnet ]; then
      (cd "$WORK/geninvproj" && "$LYRIC" build --verify-ir --manifest lyric.toml --target dotnet >"$WORK/geninv_census.log" 2>&1)
    fi
    (cd "$WORK/geninvproj" && "$LYRIC" run --manifest lyric.toml --target "$target" >"$WORK/geninv_${want}_$target.log" 2>&1)
    rc=$?
    if [ "$want" = ok ]; then
      if [ "$rc" -eq 0 ]; then
        echo "ok   carried_generic_invariant_satisfied_$target"
      else
        echo "FAIL (carried_generic_invariant_satisfied_$target)"; tail -3 "$WORK/geninv_${want}_$target.log"; fail=1
      fi
    elif grep -q 'InvariantViolated: GenInvShapes.Lib.Box invariant n >= 0' "$WORK/geninv_${want}_$target.log"; then
      echo "ok   carried_generic_invariant_violated_$target"
    else
      echo "FAIL (carried_generic_invariant_violated_$target)"; tail -3 "$WORK/geninv_${want}_$target.log"; fail=1
    fi
  done
  if [ "$want" = ok ]; then
    if grep -q "mono carried census \\[.*src/app/app.l\\]: .* 0 held back, 0 verifier diagnostic" "$WORK/geninv_census.log"; then
      echo "ok   carried_generic_invariant_census"
    else
      echo "FAIL (carried_generic_invariant_census)"; grep -E "carried census|held back" "$WORK/geninv_census.log" | head -3; fail=1
    fi
  fi
done

# The same on the JVM: every private function is `public static` in its package's class (D1222), so the declaring package emits its hidden
# exports and `viaHidden`'s carried body is complete: both generics are specialised, nothing is held back (D1248).
(cd "$WORK/carriedproj" && "$LYRIC" build --verify-ir --manifest lyric.toml --target jvm >"$WORK/carriedproj_jvm.log" 2>&1)
if grep -q "mono carried census \[.*src/app/app.l\]: 2 generic(s) specialised from a carried body, 0 held back, 0 verifier diagnostic" "$WORK/carriedproj_jvm.log"; then
  echo "ok   carried_generic_census_jvm"
else
  echo "FAIL (carried_generic_census_jvm)"; grep -E "carried census|held back" "$WORK/carriedproj_jvm.log" | head -3; fail=1
fi

# A generic union, an enum and a distinct type declare no invariants, and the interface says so (D1256): a carried generic over
# `Box[T]` of a restored dependency is specialised in the consumer, not held back, so the MSIL census finds a Tir.Mono instance
# for each of the AST's specialisation copies.
mkdir -p "$WORK/unionlib/lib/src" "$WORK/unionlib/app/src"
cat > "$WORK/unionlib/lib/lyric.toml" <<'TOML'
[package]
name = "UnionLib"
version = "0.1.0"

[project]
name = "UnionLib"
output = "single"
output_assembly = "UnionLib.dll"

[project.packages]
"Un.Lib" = "src"
TOML
cat > "$WORK/unionlib/lib/src/lib.l" <<'LYRIC'
package Un.Lib

pub union Box[T] {
  case Full(value: T)
  case Empty
}

pub func makeFull[T](v: in T): Box[T] {
  Full(value = v)
}

pub func unwrapOrBox[T](b: in Box[T], default: in T): T {
  match b {
    case Full(v) -> v
    case Empty -> default
  }
}
LYRIC
cat > "$WORK/unionlib/app/lyric.toml" <<'TOML'
[package]
name = "UnionApp"
version = "0.1.0"

[project]
name = "UnionApp"
output = "single"
output_assembly = "UnionApp.dll"

[project.packages]
"Un.App" = "src"

[dependencies]
"UnionLib" = { path = "../lib" }
TOML
cat > "$WORK/unionlib/app/src/app.l" <<'LYRIC'
package Un.App

import Un.Lib

func main(): Int {
  unwrapOrBox(makeFull(42), 0) - 42
}
LYRIC
(cd "$WORK/unionlib/lib" && "$LYRIC" build --manifest lyric.toml --target dotnet >"$WORK/unionlib_lib.log" 2>&1)
(cd "$WORK/unionlib/app" && "$LYRIC" build --verify-ir --via-tir --manifest lyric.toml --target dotnet >"$WORK/unionlib_app.log" 2>&1)
if grep -q "mono carried census \\[.*src/app.l\\]: .* 0 held back, 0 verifier diagnostic" "$WORK/unionlib_app.log" &&
  ! grep -q "AST specialisation copies\|^  fallback:" "$WORK/unionlib_app.log"; then
  echo "ok   carried_generic_union_not_held_back"
else
  echo "FAIL (carried_generic_union_not_held_back)"; grep -E "carried census|held back|specialisation" "$WORK/unionlib_app.log" | head -4; fail=1
fi
(cd "$WORK/unionlib/app" && dotnet bin/UnionApp.dll >/dev/null 2>&1) || { echo "FAIL (carried_generic_union_runs)"; fail=1; }

exit $fail
