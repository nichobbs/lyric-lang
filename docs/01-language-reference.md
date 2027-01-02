# 01 — Language Reference (v0.1)

This document is the authoritative description of the Lyric language at the v0.1 design stage. It is not yet a formal specification; sections marked **[TBD]** require Phase 0 work before implementation.

## 0. Release channels

### 0.1 Channel status

Lyric compiles to several targets. They do not all carry the same stability promise at v1.0.

| Channel | Status at v1.0 |
|---|---|
| `--target dotnet` | The reference channel. Lyric SemVer applies to the language and to the `@stable` standard library (`lyric-stdlib/STABILITY.md`, D040). |
| `--target jvm` | Supported and tested, but carries **no v1.0 SemVer guarantee**: breaking changes may land in minor releases until JVM support is declared stable in a future release. It has its own independent versioning (G1, D-progress-620; `docs/44-jvm-production-readiness-plan.md`). |
| `--target native` (LLVM) and `--triple wasm32-wasi` (`--shape module`, `--shape component`) | Not part of v1.0. Supported and tested, but carry **no v1.0 SemVer guarantee** and are versioned independently of the compiler (D548). |

The graphics and UI libraries (`lyric-ui`, `lyric-window`, `lyric-gpu`, `lyric-gpu-window`, `lyric-text`, `lyric-draw`, `lyric-game`, `lyric-unicode`, `lyric-access`) are **experimental** at v1.0: their APIs may change in any release (D548). Ecosystem libraries declare `[package] stability` (`stable`, `experimental` or `incomplete`), mirrored in each library's README and in the library availability matrix of the book (Chapter 29), and are versioned independently of the compiler; a backend that is not implemented is removed from the public API instead of shipping as `NOT_IMPLEMENTED` (D552, which superseded the first item of D549). At v1.0 a restored library's `requires:` and `ensures:` clauses are not enforced across the package boundary; cross-package contracts (docs/70 phase 6) follow v1.0 (D549).

## 1. Lexical structure

### 1.1 Source representation

Source files are UTF-8 encoded. The file extension is `.l`. Line endings may be LF or CRLF; the lexer normalizes to LF. Source files are case-sensitive.

### 1.2 Identifiers

Identifiers conform to **Unicode UAX #31** (Default Identifier Syntax) with the following restrictions:

- ASCII identifiers are recommended. Non-ASCII identifiers are permitted but the formatter normalizes Unicode identifiers to NFC.
- Identifiers may not begin with `_` followed by a single uppercase letter (reserved for compiler-generated names).
- Identifiers may not match a reserved keyword.
- An annotation name may not begin with `__lyric_` (**P0346**), on a declaration or in an aspect's `annotated:` matcher: the compiler reserves those names for the markers its own passes attach to declarations, each of which changes how a body is compiled (#8264).

Naming conventions (enforced by the formatter, not the compiler):
- `lowerCamelCase` for values, functions, and parameters
- `UpperCamelCase` for types, interfaces, and packages
- `SCREAMING_SNAKE` for compile-time constants

### 1.3 Keywords

Reserved keywords:

```
alias       and          as           async        await
bind        case         do           else         end
ensures     entry        enum         exposed      extern
false       fixture      for          func         generic
if          impl         import       in           inout
internal    interface    invariant    is           let
match
mut         not          old          opaque       or
out         package      property     protected    pub
record      requires     result       return       scope
scoped      self         singleton    spawn        test
then        throw        true         try          type
union       use          val          var          when
where       while        wire         with         xor
yield
```

A reserved keyword cannot name a declaration, parameter or binding: it is **P0051**, which names the keyword and asks for a different name (#7936). `spawn` is the case that matters for FFI: because `spawn(a, b)` is always the keyword applied to the tuple `(a, b)` (§7.4), no function can be called `spawn`. To call a host function named `spawn` (a C `spawn`, `Runtime.spawn`), declare it under another Lyric name and map it with `@externTarget`.

`result` is a **contextual** keyword (D086): its only language-level meaning is the
return-value reference inside an `ensures:` clause (§9). The compiler also accepts
`result` as an ordinary local binding / parameter name, and a `result` binding in
scope shadows the contract reference — a read resolves to the binding before the
return-value keyword. Outside an `ensures:` clause (where no such binding exists) a
bare `result` has no meaning.

After a `.`, only a name can follow, so a member access also accepts the position-introducer keywords `entry`, `type`, `record`, `union`, `enum`, `interface`, `wire`, `fixture`, `property`, `test` and `alias`, the clause words `when`, `invariant` and `result`, and the parameter-mode and bitwise words `in`, `out`, `inout`, `and`, `or`, `xor` (`c.entry.name`, `System.in`, #8310). Any other reserved word there, such as `x.if` or `x.return`, is **P0081**.

Annotation-style keywords (always preceded by `@`):

```
@axiom         @bench           @bench_module          @generate
@experimental  @global_clock_unsafe  @hidden           @opaqueHandle
@projectable   @proof_required  @provided              @runtime_checked
@stable        @stubbable       @test_module
```

**Stability annotations** (`@stable` / `@experimental`) mark the API stability of `pub` items (D040):

- `@stable(since="X.Y")` — the item's API is stable from version X.Y and is covered by SemVer guarantees.
- `@experimental` — the item may change without a SemVer major bump.

The compiler enforces one direction: a non-experimental `pub` function may not call an `@experimental` item in the same package (diagnostic S0001). `lyric public-api-diff` uses the stability field to decide whether a removal or signature change is a SemVer-major event (experimental removals are no-ops SemVer-wise).

### 1.4 Literals

**Integer literals** follow Rust's syntax:
```
42          // decimal
0xFF        // hex
0o755       // octal
0b1010      // binary
1_000_000   // underscore separators permitted
100u32      // type suffix: u8, u16, u32, u64, i8, i16, i32, i64
```

An unsuffixed integer literal is an `Int` when its value fits `Int` (`-2147483648 ..= 2147483647`) and a `Long` otherwise; it is never a wrapped `Int` (#7346).  `-2147483648` is an `Int`.  Next to an operand of another integer type the literal takes that type when its value fits it (`b == 200` with `b: Byte`).  Where a `Byte`, `UInt` or `ULong` is required, the literal is of that type when its value fits it: the initialiser of a binding, the value of an assignment or of a compound assignment (`x %= 7` with `x: UInt`), an argument, a field, a return value, a list or slice element, and a literal pattern or range-pattern bound against such a scrutinee, and the value a lambda returns where its function type expects one (`{ -> 5 }` as a `() -> Byte`) (#7841, #7842, #7865). An unsuffixed integer literal never becomes a `Double` or `Float`: `val d: Double = 2` is `T0060`, since a literal adopts the type of its position only among the integer types; write `2.0` (or `2.0f32`), or convert a value with `.toDouble()` (#7881).  An unsuffixed literal outside the range of the plain integer type a binding declares or an assignment targets is `T0015` (`val x: Int = 3000000000`, `x += -1` with `x: UInt`), and so is a literal pattern or range bound a `Byte`/`UInt`/`ULong` scrutinee cannot hold (`case -1` on a `UInt`); as a call argument it is an ordinary type mismatch.

A literal's magnitude must fit its suffix's type, or the lexer reports `L0010`.  A `u64` literal takes the whole unsigned 64-bit range in every base (`18446744073709551615u64`, `0xFFFF_FFFF_FFFF_FFFFu64`), and `u8`/`u16`/`u32` literals are bounded by `255`/`65535`/`4294967295` (`4294967296u32` is `L0010`) (#7839).  A signed suffix bounds its literal by the signed range of its width: `i8` by `127`, `i16` by `32767`, `i32` by `2147483647` and `i64` by `9223372036854775807`; an unsuffixed literal is bounded like `i64` (`3000000000i32` and `300i8` are `L0010`, and the message names the range).  A literal's digits are always a magnitude, never a bit pattern, in every base: `0xFFi8` is 255 and so `L0010`, while `0x7Fi8` is 127.  A signed type's minimum is written as a unary minus applied to the magnitude one past its maximum — `-128i8`, `-32768i16`, `-2147483648i32`, `-9223372036854775808i64`, `-9223372036854775808` — in any base (`-0x80i8`, `-0x8000_0000i32`).  That magnitude is accepted only as the direct operand of the minus: bare (`128i8`), parenthesised (`-(128i8)`) or on the right of a binary minus (`0 - 2147483648i32`) it is `L0010` (#7847).

A suffix fixes its literal's type: `i8`, `i16` and `i32` are `Int`, `i64` is `Long`, `u8` is `Byte`, `u16` and `u32` are `UInt`, and `u64` is `ULong`.  Lyric has no 8- or 16-bit signed type, so the two narrow signed suffixes only bound the value; in particular an `i8` literal is not a `Byte`, which is unsigned and cannot hold `-128` (write `u8` for a `Byte` literal) (#7847).

C-style leading-zero octal (`0755`) is rejected by the lexer.

A literal's suffix is the whole run of ASCII letters, digits and underscores that starts with a letter right after its digits, so `100xyz` is one literal with the suffix `xyz` rather than `100` followed by an identifier.  An unrecognised suffix is a lexer error (`L0015`) whose message names the suffix and lists the valid ones (`100xyz`, `1u7`, `2i128`, `5U8`; #7854).  A decimal integer literal takes the integer suffixes `i8` `i16` `i32` `i64` `u8` `u16` `u32` `u64` or the float suffixes `f32` `f64` (`100f32` is a `Float`); a hexadecimal, octal or binary literal takes only the integer suffixes (`0b1f32` is `L0015`); a float literal takes only `f32` and `f64` (`1.5i32` is `L0015`).  A hexadecimal literal's digits run on through every hex digit first, so `0xFFu8` is 255 as a `Byte` but `0x1f32` is the integer `0x1F32`.  `.` starts a fraction only before a digit, so `1..5` and `1.toString()` are not suffixes, and a malformed exponent (`1e`, `2e+`) is the one `L0011` for the literal. A radix prefix with no digit after it, separators aside (bare `0x`, `0b`, `0o`, or `0b___` with only underscores), is the lexer error `L0016`, reported on the prefix and naming the base; it is the literal's only diagnostic, with no follow-on `L0010`.  A suffix after an empty prefix is part of the same literal and adds no `L0015`, so `0xu8` and `0xzz` are each one `L0016` (#7899).  A digit outside the base's digit set (`0b12`, `0o9`, `0o18`, `0b1_2`) is the lexer error `L0017`, reported on the first offending digit alone and naming the base and its valid digits; it is the literal's only diagnostic, with no `L0010` or `L0015` (#7913).

**Float literals**:
```
3.14
2.5e10
1_000.5
3.14f32     // type suffix: f32, f64
```

**String literals**:
```
"hello, world"
"line one\nline two"
"interpolation: ${name}"        // expression interpolation
"escaped: \${not interpolated}"
```

Triple-quoted multiline strings:
```
"""
multi-line
string
"""
```

Raw strings (no escape processing, no interpolation):
```
r"C:\path\to\file"
r#"contains "quotes""#         // hash delimiters for embedded quotes
```

**Character literals**: `'a'`, `'\n'`, `'\u{20AC}'`. Single UTF-16 code unit (BMP scalar, U+0000–U+FFFF excluding the surrogate range U+D800–U+DFFF). Non-BMP code points require a string literal; use `"\u{1F600}"` (or the character itself, `"😀"`) to embed emoji. A `\u{…}` escape in the surrogate range is **L0023** in any literal; a non-BMP escape or a non-BMP character typed directly into a char literal (`'\u{1F600}'`, `'😀'`) is **L0022**. Supplementary-plane characters are otherwise ordinary source text: string literals, comments and doc comments may contain them verbatim, and a stray one outside a literal is a single **L0030** "unexpected character" diagnostic.

**Boolean literals**: `true`, `false`.

### 1.5 Comments

```
// line comment
/* block comment, may /* nest */ arbitrarily */
/// doc comment for following item (markdown)
//! doc comment for enclosing module (markdown)
```

Doc comments surface in `lyric doc`, which reads them from source. Doctest code blocks are extracted and run by the test harness.

`///` (an *outer* doc comment) attaches to the **item that follows it** and so must precede an item declaration. `//!` (an *inner* doc comment) documents the **enclosing module** and is the correct form for a file-header doc block at the top of a source file — i.e. *before* the `package` declaration. A `///` placed before `package` has no item to attach to and is rejected with `error[P0020]: a '///' doc comment before 'package' has no item to document; use '//!' for a module-level doc comment`.

### 1.6 Whitespace and significance

Whitespace is not significant beyond token separation. Statements are terminated by newlines; semicolons are optional but permitted for multiple statements on one line. Blocks use braces.

A consequence of newline termination: the postfix call and index forms bind only on the **same line** as the expression they follow. A line beginning with `(` or `[` starts a new statement — it is never a call or index applied to the previous line's result. So `val cp = toInt(c)` followed by a parenthesized expression on the next line is two statements, not the call `toInt(c)(…)`. The same holds for operators (D1501, #9376): a line that begins with `-` is a new statement (a unary negation), so `chk(x)` followed by `-1` is two statements; a line that begins with any other binary-only operator (`+ * / % == != < <= > >= ?? .. ..= ..< and or xor`) cannot start a statement and is **P0350**, which asks for the operator at the end of the previous line instead. The one exception is a line that begins with `.`, which continues the previous expression (a member chain). Inside parentheses and brackets a newline is never a terminator, so an operator may begin a line there. A trailing operator (`a +` then `b`) continues on every line.

## 2. Type system

### 2.1 Primitive types

| Type | Description | Range |
|---|---|---|
| `Bool` | Boolean | `true`, `false` |
| `Byte` | 8-bit unsigned | `0 ..= 255` |
| `Int` | 32-bit signed | `-2_147_483_648 ..= 2_147_483_647` |
| `Long` | 64-bit signed | full Int64 range |
| `UInt` | 32-bit unsigned | `0 ..= 4_294_967_295` |
| `ULong` | 64-bit unsigned | `0 ..= 2^64 - 1` |
| `Nat` | non-negative Long | `0 ..= 2^63 - 1` |
| `Float` | 32-bit IEEE 754 | per IEEE 754-2019 |
| `Double` | 64-bit IEEE 754 | per IEEE 754-2019 |
| `Char` | UTF-16 code unit (BMP scalar) | U+0000..U+FFFF excl. U+D800..U+DFFF |
| `String` | immutable UTF-8 | unbounded |
| `Unit` | unit type | single value `()` |
| `Never` | bottom type | uninhabited |

**`Unit` is an ordinary type with exactly one value, `()` (D271, #8236, #8266).** It is not "no value": wherever something needs storage for a `Unit` -- a parameter (in any mode), a field, a local, a closure capture, a return slot read through a generic or a function value, or a type argument -- the value `()` is materialised, identically on `--target dotnet`, `--target jvm` and `--target native`. So `Result[Unit, E]`, `Option[Unit]`, `List[Unit]`, a generic record with a `Unit` field, a generic function instantiated at `T = Unit`, a lambda that takes or returns `Unit`, a function value of type `(Unit) -> Unit`, and `func g(u: in Unit): Int` all type check and run. A `Unit`-typed argument expression is evaluated once, for its effects, like any other. `func f(): Unit` keeps its void calling convention where nothing reads the result, so the rule costs nothing to a program that does not store a `Unit`. A `Unit` carries no information and has no identity. Pinned on all three targets by `lyric-compiler/lyric/unit_value_self_test.l`.

**`Float` is 32-bit (D155).** Every backend lowers it to IEEE 754 binary32 (`float32` on .NET, `float` on the JVM and in LLVM IR), and `Float` arithmetic rounds to binary32 after every operation, so `0.1f32 + 0.2f32` is the `Float` nearest `0.3` on every target. A float literal is a `Double` unless it carries the `f32` suffix (`1.5f32`) or appears where a `Float` is required: the other operand of a `Float` (`f * 2.0` with `f: Float`), the initializer of a `Float` binding, an argument to a `Float` parameter (a default value included), a `Float` field, return value, list element or range bound, a pattern against a `Float` scrutinee, and the same positions inside a `requires:`/`ensures:` clause or a record or protected-type invariant. This is the same rule an unsuffixed integer literal follows. Such a literal denotes the binary32 value nearest its decimal text, rounded once (round-to-nearest-even), not the binary64 value rounded again. `.toFloat()` converts a `Byte`, `Int`, `Long` or `Double` (and is the identity on a `Float`) with round-to-nearest-even; a `Float` widens to `Double` exactly and implicitly (§4.3's `Float < Double` chain), so a `Float` operand mixed with a `Double` computes in binary64. A `Float` receiver takes the same `.toInt()`/`.toLong()`/`.toDouble()`/`.toChar()`/`.toByte()` methods a `Double` does. All three backends are pinned to this by `lyric-compiler/lyric/float32_self_test.l`.

Integer arithmetic on `Byte`, `Int`, `Long`, `UInt` and `ULong` panics on overflow in a `debug` build (the default) and wraps (two's complement, modulo 2^width) in a `release` build (D163). This covers `+`, `-`, `*`, the compound assignments `+=`, `-=`, `*=`, and unary `-` on `Int` and `Long` (unary `-` on an unsigned type is T0147); the panic message is `arithmetic overflow: <type> <addition|subtraction|multiplication|negation>` on every target, so `maxInt + 1` panics in a debug build and is `-2147483648` in a release build. Range-constrained subtypes panic on an out-of-range result in every build. A `Byte op Byte` sum, difference or product is a `Byte` (#7852), so `200u8 + 100u8` panics in a debug build and is `44` in a release build; an `Int` operand widens the result to `Int` instead (§4.3's `Byte < Int` chain). `.wrappingAdd(y)`, `.wrappingSub(y)`, `.wrappingMul(y)` and `.wrappingNeg()` on those five types wrap in every build, for arithmetic that is meant to be modular (hashes, checksums, random number generators): `h.wrappingMul(16777619)`. The standard library's own arithmetic always wraps, whichever profile the program is built with. An operator on a type parameter bounded by `Add`, `Sub` or `Mul` (D224) is checked per specialisation: `sum2[Int](2147483647, 1)` panics in a debug build exactly as `2147483647 + 1` does, and wraps in a release build, for each of the five types (#8532). `Nat`, division, remainder, shifts and the conversion methods are unaffected (`.toByte()` reduces modulo 256, `.toInt()` truncates).

Floating-point follows IEEE 754-2019 with default rounding mode (round-to-nearest-even) and traps disabled. NaN comparisons follow the standard: every ordered comparison involving NaN (`<`, `<=`, `>`, `>=`) is `false`, `NaN == x` is `false`, and `NaN != x` is `true`, for all `x` including NaN. A NaN matches no range pattern (`case 0.0 ..= 1.0`) and is rejected by every floating-point range subtype's `from`/`tryFrom`. All three backends implement this (on MSIL, `<=`/`>=` and range bounds use the unordered compares `cgt.un`/`clt.un`, #7240).

Stringifying a `Double` (`.toString()`, the free `toString(x)` function, string interpolation, `+` concatenation, and `println`/`print`) never emits a trailing `.0` for a whole value: `1500.0.toString()` is `"1500"`, matching .NET's default `Double.ToString()` ("G" format). A value with a genuine fractional part keeps its digits (`1500.5.toString()` is `"1500.5"`). This is normalized identically on the MSIL, JVM and native backends — Java's `Double.toString()`/`String.valueOf(double)` would otherwise always render at least one fractional digit (`"1500.0"`); the JVM backend strips the trailing `.0` at every stringification call site to match (#4688). Beyond the trailing-`.0` case, the JVM backend also matches .NET's fixed-vs-scientific-notation switchover: a value renders in fixed-point notation when its decimal exponent is in `[-4, 16]` (`10000000000000000.0` → `"10000000000000000"`) and in scientific notation outside that range (`1e17` → `"1E+17"`, `0.00001` → `"1E-05"`), matching .NET's own `Double.ToString()` threshold exactly rather than Java's own (different) default rules (#5660); native renders with the same rules in `lyric-rt` (D155). A `Float` renders the same way with .NET's `Single.ToString()` rules: the shortest decimal that round-trips to the same binary32 value (`(1.0f32 / 3.0f32).toString()` is `"0.33333334"`), fixed-point when the decimal exponent is in `[-4, 8]` and scientific outside it (`1e9f32` → `"1E+09"`), with `"NaN"`, `"Infinity"`, `"-Infinity"` and `"-0"` for the special values. On an exact tie between two shortest decimals, the even digit wins (`63769.3125f32` is `"63769.312"`). Two known differences remain: for a few `Double` powers of two (`2^-25` among them) .NET prints a decimal that does not parse back to the value, where native and the JVM print the shortest one that does; and the JVM prints the smallest subnormals with two digits (`4.9E-324`, #7987). (Compound-assignment `s += <rhs>` onto a `String` **plain variable** accepts any RHS type, mirroring `+`'s "any operand + String = String" — `s += true`/`s += 3.5`/`s += 42` stringify the RHS and append it. Field (`obj.f += x`) and indexed (`xs[i] += x`) String targets still require a `String` RHS for now.)

Stringifying a `Bool` (the same four call sites — `.toString()`, `toString(x)`, string interpolation, `+` concatenation) always renders lowercase `true`/`false`, matching the language's own `Bool` literals and `Std.Json`: `true.toString()` is `"true"`, never `"True"`. This is normalized identically on both backends — .NET's default `Boolean.ToString()` would otherwise render `"True"`/`"False"` on `--target dotnet` while Java's `String.valueOf(boolean)` already renders lowercase on `--target jvm`; the MSIL backend pins lowercase at every stringification call site to match (#5552).

The built-in `println(x)` writes exactly the text `toString(x)` returns (#7858). On `--target dotnet` and `--target jvm` that holds for a value of any type: a `Double` in the invariant format above, a `Bool` lowercase, a `Byte` or `UInt`/`ULong` unsigned, a record, union, list or slice by the structural text below, and an extern value (a .NET struct such as `System.TimeSpan`/`System.DateTime`, a JDK object such as `java.time.Duration`) through its own `ToString()`/`toString()` — a `System.DateTime` in the round-trip `"o"` format `toString` uses, and on `--target dotnet` an extern value type that implements `System.IFormattable` (`System.Decimal`, `System.Single`, `System.TimeSpan`, ...) formatted with the invariant culture, so `toString` of a `Decimal` 1.25 is `"1.25"` under any process culture (#7902). `--target native` prints a `String` or a scalar (`Int`, `Long`, `Byte`, `UInt`, `ULong`, `Bool`, `Double`, `Char`) this way, even when `Std.Console` (whose own `println` takes only a `String`) is imported, and a record, union, enum, tuple, `List`, `Map`, `Set` or slice by the structural text below; any other argument (an extern value, a function value) it rejects at compile time. On `--target native`, `String + x` and `s += x` stringify a scalar operand the same way, an `Int` and a `Char` included: both lower to a 32-bit integer there, so the type checker marks each stringified operand whose checked type is `Char` (the middle end spells it as the identity `.toChar()`, as it spells an unsigned operand `.toUInt()`), and `"" + c`, `c.toString()`, `toString(c)`, `"${c}"` and `println(c)` render the character whatever bound `c`: a `match` pattern, a tuple pattern, a `for` variable, a lambda parameter, a field, a `Map` lookup, a call's result or a type parameter bound to `Char` (#9089). A generic function of any package of the build (the package being compiled, a sibling package of the project or a path or workspace dependency) is specialised and checked per type argument, so the same holds inside it for `x: T` bound to `Char` (#9131); one case is rejected at compile time instead: inside a generic function of the bundled standard library, or a method of a generic record, that native instantiated itself at `Int` or `Char` (it shares that instantiation between the two types), `String + x` for an `x` of either type is an error (N0007), since the value cannot be told apart there. An integer literal with a `u8` suffix is a `Byte` on every target, so on native too `200u8 + 100u8` wraps to `44` and `Box(value = 255u8)` is a `Box[Byte]`.

The polymorphic built-ins are generic functions: `println[T](x: T)`, `print[T](x: T)`, `toString[T](x: T): String` and `formatN[A1..AN](template: String, a1: A1, ..., aN: AN): String` (N from 1 to 4); each type parameter is bound to its argument's type at the call, so any argument type is accepted and the arity is checked (D334).

The built-in `print(x)` takes the same argument as `println(x)` and writes the same text without the trailing newline (#7893). Both are built-ins that need no import: `Std.Console.print` and `Std.Console.println` are the `String`-only functions, reachable qualified. `println()` with no argument is legal and writes an empty line (#7912); `print()` needs its argument. `--target native` lowers `print(x)` as it does `println(x)`.

Stringifying a record, union, enum, tuple, `List`, `Map`, `Set` or slice is the same text on every target, whichever of the positions above it is in (D282, #7892). It is chosen by the static type of the operand, and the text is built from the parts:

| Type | Text | Example |
|---|---|---|
| record | `Name(field = value, ...)`; type arguments are not shown | `P(x = 1, y = 2)`, `Box(v = 3)`, `Empty()` |
| union case | `Case(field = value, ...)`; a case with no fields is its bare name; a positional field is the value alone | `Circle(radius = 5)`, `Unit`, `Pair(1, 2)` |
| `Option`, `Result` | ordinary unions | `Some(value = 3)`, `None`, `Ok(value = 1)`, `Err(error = boom)` |
| enum | the case name | `Red` |
| tuple | `(a, b, ...)` | `(1, x)` |
| `List`, `slice` | `[a, b, ...]` | `[1, 2]`, `[]` |
| `Map` | `{k: v, ...}`, in the order of the rendered key text | `{a: 1, b: 2}` |
| `Set` | `{a, b, ...}`, in the order of the rendered text | `{1, 2}` |

Parts are separated by `", "` and are rendered by the same rules, so values nest. A scalar part renders as it does standing alone (a `Double` in the invariant format, a `Bool` lowercase, a `Byte`, `UInt` or `ULong` unsigned); a `String` or `Char` part is its text, with no quotes and no escaping. `Map` and `Set` members are ordered by the code-unit order of their rendered text, not of the value (`10` precedes `9`), because the hosts' own iteration orders differ. A `ref record` shows `...` in place of a `ref record` more than 32 levels below the one printed, so a cycle through it terminates. A value of an extern, opaque, protected or interface type, a function value, and a distinct or range type (its underlying value) are rendered by the host, as is an `array[N, T]`; a record holding one renders that part with the host's text. A generic function declared in the same package stringifies the type it is specialised at; one declared in another package (the standard library's generics, say) renders a type parameter with the host's text. An explicit `toString` method of the type, called as `x.toString()`, is still used by that call.

Stringification does not depend on the host locale (#7911). `toString`, string interpolation, `+`, `+=`, `.toString()`, `format1`-`format4`, `print` and `println` render a `Double`, a `Float`, a `Decimal` and every integer, negative ones included, as they would in the invariant culture, under any process culture: `1.5` is `"1.5"` and `-5` is `"-5"` (an ASCII hyphen) under `de_DE` and `sv_SE` alike. On `--target dotnet`, `main` pins `CultureInfo.CurrentCulture` and `CultureInfo.DefaultThreadCurrentCulture` to the invariant culture before its first statement, so the guarantee covers every thread that is started after `main` begins and every path, including a generic `T` instantiated with a formattable value.

The built-ins `format1(template, a)` through `format4(template, a, b, c, d)` substitute their arguments into `template` and return the resulting `String`, identically on every target (#7840). Each argument is stringified exactly as `toString` stringifies it (so a `Double` is culture-invariant, a `Byte` or `UInt`/`ULong` unsigned), then `Std.String.formatArgs(template, args)` performs the substitution; that function is also public, for any number of already-stringified arguments. The template grammar: `{n}`, where `n` is one or more decimal digits, is replaced by argument `n` (zero-based; a placeholder may repeat or appear in any order); `{{` is a literal `{` and `}}` a literal `}`; every other character is copied unchanged. An argument no placeholder names is ignored. A placeholder whose index has no argument, a `{` that does not begin `{{` or a well-formed `{n}` (including .NET-style alignment `{0,5}` and format strings `{0:X}`, which are not supported), and a `}` that does not begin `}}` all panic, naming the offending offset and the template; when the template is a string literal the same checks run at compile time instead (**T0199**), with the same scanner, `Std.String.formatTemplateProblem(template, argCount)`, and the same text. The template is evaluated first, then each argument once, left to right; the template need not be a literal. On `--target native` the arguments are limited to the types `toString` accepts there (a `String` or a scalar).

A `Char` value is a BMP scalar value, never a lone surrogate, and every way of obtaining one enforces it (D-progress-1003, D-progress-1006):

- `Std.Char.fromInt(n)` has a `requires:` precondition (`n` in `0..=0xFFFF`, outside `0xD800..=0xDFFF`); `Std.Char.tryFromInt(n)` returns `None` for the same inputs.
- `.toChar()` on an `Int`, `Long` or `Double` is a checked conversion that fails on the same inputs (§4.1, "Numeric / character conversions").
- `s[i]` fails when the code unit at `i` is a surrogate half, the same class of failure as an out-of-range index (§12.1). `s.codeUnitAt(i)` reads the raw unit as an `Int`, and `Std.String.codePointAt`/`codePoints` decode whole scalar values.
- A `String` is not iterable (`for c in s` is **T0126**); iterate `Std.String.codePoints(s)` instead.

- A `char` that an auto-FFI call, a static property or field read, or a constant returns is checked at the boundary: a UTF-16 surrogate half panics (`OverflowException` on .NET, `ArithmeticException` on the JVM) instead of becoming a `Char` (D221, #8225). `@externTarget` kernel declarations are audited and not checked.

A supplementary-plane code point has no `Char` today; `Std.Encoding.codepointToString(cp)` builds its `String` (a surrogate pair in UTF-16 terms).

**Decided, not yet implemented (D221, #8225):** `Char` becomes a Unicode scalar value, U+0000..U+10FFFF excluding U+D800..U+DFFF, identical on every target and carried as a 32-bit value (native already is). `'😀'` and `'\u{1F600}'` become valid literals (L0022 is retired, L0023 stays); `Std.Char` classification and case mapping, `toInt`, `fromInt`/`tryFromInt` and `.toChar()` work on the whole range; a `Char` above U+FFFF passed to a .NET/JDK `char` parameter panics rather than truncating. Strings stay code-unit indexed (`s.length`, `s[i]`, `s.codeUnitAt(i)`), with `Std.String.scalarAt` and `scalars` decoding whole pairs. Until the staged change lands, the BMP rules above and in §4.1 and §12.1 are what every target enforces.

### 2.2 Range subtypes

A range subtype constrains a numeric type to a contiguous range:

```
type Age = Int range 0 ..= 150
type Cents = Long range 0 ..= 1_000_000_000_00
type DiceRoll = Int range 1 ..= 6
```

Range subtypes are **distinct types**. `Age + Int` is a compile error; conversion is explicit:

```
val age: Age = Age.tryFrom(human.years)?
val total: Int = age.toInt() + 5
```

A range or distinct value stringifies as its underlying value: `.toString()`, `toString(x)`, interpolation and `+` concatenation render `Age.from(42)` as `42`, on both targets (a `UInt`/`ULong`-backed type formats unsigned). `from`/`tryFrom` accept any argument that widens to the underlying type, so `Cents.from(5000)` takes an `Int` literal.

Range-violating values cause a runtime check failure on construction (`tryFrom` returns `Result`; `from` panics — `System.ArgumentOutOfRangeException` on `--target dotnet`, `java.lang.RuntimeException` on `--target jvm`). Both messages carry the identical `"<TypeName>.from: value out of range [lo, hi]"` (or `)` for a half-open upper bound) text, but not identically shaped end to end: on `--target jvm` that text IS the exception's `.message` verbatim; on `--target dotnet` the emitter constructs `ArgumentOutOfRangeException` via its single-`String` constructor, which .NET interprets as the `paramName` overload rather than a message, so the caught `.message` reads `"Specified argument was out of the range of valid values. (Parameter '<TypeName>.from: value out of range [lo, hi]')"` — the same core text, wrapped in .NET's default boilerplate. `Int`/`Long`/`Byte`/`Float`/(named)`Double` range subtypes bounds-check identically in this sense on both backends (#5956; the historical `#2997` JVM gap is closed). `UInt`/`ULong`-backed range (and plain distinct) subtypes work on both targets: `--target jvm` erases them to `int`/`long` (#6661, #6695), and `--target dotnet` erases them to the same `Int`/`Long` MSIL representation, with unsigned-aware bounds checking (`clt.un`/`cgt.un`) on construction (#6756). Every `UInt`/`ULong` value's relational comparison (`<`/`>`/`<=`/`>=`), division/remainder (`/`/`%`, `/=`/`%=`), and stringification (`println`/`print`, `.toString()`/`toString(x)`, `format1`–`format4` arguments, string interpolation, `+` and `+=` concatenation) are unsigned on both targets, whatever the expression's shape: a local, a record field, a slice/`List` element, a `Map` value, a function, method or function-value call's result, a generic instance's field, a tuple element or a match binding all render `18446744073709551615u64` as `18446744073709551615` and compare it above `1u64`. The type checker records each such operand whose checked type is `UInt`/`ULong`, and the middle end spells it as the identity `.toUInt()`/`.toULong()` the backends lower unsigned (#7812). A range pattern against a `UInt`/`ULong` scrutinee orders unsigned too, and a literal pattern compares the literal's unsigned value (`case 3000000000 ..= 4000000000`, `case 18446744073709551615u64`; #7842). A generic function is type-checked once, over its type parameters, so an operand of type `T` is known to be unsigned only where `T` is bound: each specialisation whose type arguments mention `UInt` or `ULong` is type-checked again as the non-generic function it is, in the scope of the package that declares the generic, and its operands are made unsigned from those types, whether `T` reaches them through a parameter, a field, a method or function-value result, or a closure (#7842). A specialisation that does not type-check once its type arguments are substituted, or whose declaring package is not available to check it in, is **M0007**: its operations on unsigned values could not be made unsigned, so it is rejected rather than compiled signed. A generic called from an aspect's `requires:`/`ensures:` is specialised after weaving, without these re-checks; one whose specialisation would need the unsigned, equality or operator semantics of its type arguments is **M0009** (D304). Inside a `@proof_required` module, `lyric prove` discharges the range obligation statically: `T.from(x)` obliges `x` to lie in `T`'s range, and every value of a range subtype — a parameter, a record or protected-type field, a callee's result, a binding, a value assigned to a range-typed variable, a `forall`/`exists` bound variable — carries its bound into the proof as a hypothesis, stated in the base type's sort (unsigned for a `UInt`/`ULong` base); a quantifier therefore ranges only over the type's values, so `exists (i: Small) i == 70` is not proved for `type Small = Int range 0 ..= 10` (#8214). `T.tryFrom(x)` checks at runtime and carries no obligation, and `x.value` is the underlying value (#7872). `lyric build` does not run the prover, so the runtime check stays (#7227).

Range syntax:
- `a ..= b` — closed range, both endpoints included
- `a .. b` — half-open, `b` excluded
- `..= b` — `MIN ..= b`
- `a ..` — `a ..= MAX`

Each bound must be a value of the base type: a negative bound on `Byte`, `UInt`, `ULong` or `Nat`, `300` on a `Byte`, or `2147483648` on an `Int` is **T0190** at the bound, naming the base type and its range (`type B = Byte range 0 ..= 300`; the exclusive end of `lo ..< hi` may be one past the maximum, so `Byte range 0 ..< 256` is accepted).  The check applies to named subtypes and to inline refinements alike (#7900).

A range refinement may also appear inline as a type annotation
(`val x: Int range 0 ..= 9 = 5`). An inline refinement is transparent for type
equivalence — it is interchangeable with its underlying numeric type — but when
the initialiser is an integer literal outside the declared bounds the compiler
rejects it at compile time (**T0015**). Every other value is checked at
runtime, with the same bounds (#7226):

- a parameter with a refined type, on entry to the function (before its
  `requires:` clauses);
- a refined return type, like an `ensures:` clause on `result`;
- a refined `val`/`var`/`let`, after its initializer;
- a refined `var` (or `out`/`inout` parameter), after every assignment to it,
  compound assignments included. A later binding of the same name (in an
  inner block, a pattern, a loop or a lambda) shadows the refinement.

A value reaching an inline range type anywhere else is checked where it
arrives (#8031): a record, exposed-record or union field at construction
(named or positional) and in a `.copy(...)`; an assignment to a `var` field or
to an element, compound assignments included; an element of a list or array
literal, of a tuple literal and of a collection (`xs.add(x)`,
`m.add(k, v)`, `xs[i] = x`) whose element type is a range; an argument through
a function value whose parameter is a range (`{ k: Int range 0 ..= 3 -> k }`);
an argument to a type parameter instantiated with a range; and a union case's
payload where an instantiation with a range is expected
(`val o: Option[Int range 0 ..= 3] = Some(x)`). This holds on every target.

A failure raises `RangeViolated: <Pkg.function> <name> must be in <type>`
(e.g. `RangeViolated: P.digit parameter d must be in Int range 0 ..= 9`), a
`Bug` like any contract violation. A check at one of the positions above names
what it checks instead: `RangeViolated: P.bump x must be in Int range 0 ..= 3` (a local `var` or `inout` parameter, also for a compound assignment),
`RangeViolated: Slot field i must be in Int range 0 ..= 3`,
`RangeViolated: element must be in ...`, `RangeViolated: argument 1 must be in
...`. NaN is in no range. A module-level `val` with a refined type is checked
only by T0015.

### 2.3 Distinct types

Type aliases vs. distinct types:

```
alias Distance = Long          // structurally identical to Long
type UserId = Long             // distinct nominal type
type OrderId = Long            // also distinct from UserId
```

A type alias is fully transparent: `alias Distance = Long` introduces no new type, and `alias` may re-export a type from another module (`alias Random = Std.RandomHost.Random`) so callers need only import the re-exporting module. Alias targets are resolved transitively through chains (`alias B = Foo; alias C = B`); a cyclic alias chain (`alias A = B` with `alias B = A`) does not denote a type and is rejected at compile time (**T0017**). An alias target is read in the package that declares the alias, so importing the alias (`import P.{Handler}`) does not require importing the types its target names. A generic alias (`alias R[T] = Result[T, String]`) stands for its target with the parameters replaced by the arguments written where it is used, so `R[Int]` is `Result[Int, String]`; writing it with a different number of arguments is **T0270**. Transparency is display-only where diagnostics are concerned: a type-checker diagnostic on a value annotated with an alias names the alias the user wrote alongside its underlying type (e.g. `alias Meters = Long; func f(): Meters { "oops" }` reports `declared return type is Meters (aka Long)`, not the bare `Long`) wherever that rendering has been wired (D-progress-765).

`UserId + OrderId` is a compile error. `UserId.toLong()` and `Long.toUserId(x)` (where the latter exists only if explicitly declared) are the conversion paths. Distinct types from underlying primitives may declare which arithmetic operations are inherited:

```
type Cents = Long range 0 ..= 1_000_000_000_00 derives Add, Sub, Compare
type UserId = Long derives Compare, Hash    // no arithmetic on user IDs
```

Available derives: `Add`, `Sub`, `Mul`, `Div`, `Mod`, `Compare`, `Ord`, `Hash`, `Equals`, `Default`. `Ord` synthesises a total ordering (`compare(self, other): Int` returning negative/zero/positive); valid on records, unions, enums, and distinct types. Numeric distinct types with `Add`/`Sub` permit operations only with values of the *same* type. A record whose fields all have the same numeric type (a *homogeneous numeric record*, such as `record Vec3 { x: Float; y: Float; z: Float }`) may also derive `Add` and `Sub` (`@derive(Add, Sub)`): the operator applies field by field and accepts only two values of that record type, each operand evaluated once, and `r += s` / `r -= s` assign the result (the target must be a variable or field, T0134). A record that derives `Mul`, `Div` or `Mod`, or derives `Add`/`Sub` while being generic, having an `invariant:`, or having fields of different or non-numeric types, is **T0152** (D155). Scaling, products and other vector operations are methods, not operators. `derives Default` is rejected when the underlying primitive's default value falls outside the declared range. One `@derive(...)` may list several markers, and each is derived. A generic record or union derives `Equals`, `Hash`, `Show` and `Ord` too, with helpers over the type's own parameters; a derived `Ord` requires each type parameter to be `Compare`. A derived `hash` combines the hashes of the fields with wrapping arithmetic, so it does not panic in a `debug` build, and values that compare equal (§2.4) hash alike. `hashCode(x)` and `@derive(Hash)` work on every target; the numbers differ between targets. The closed marker set is fixed by D034; see `docs/03-decision-log.md`.

A distinct value's operators act on its underlying value. `==` and `!=` compare underlying values for every distinct type. The derived comparisons (`<`, `<=`, `>`, `>=` under `Compare`) order by it. Derived arithmetic produces `T.from(a.value op b.value)`, so a range subtype's result is range-checked exactly as a construction is (`from` panics outside the range). A compound assignment `x op= y` becomes `x = T.from(x.value op y.value)`, so it needs the same `derives` marker as `x op y` (`+=` needs `Add`, `-=` needs `Sub`, and so on; otherwise **T0030**), and its target must be a variable or a field path; any other target (`xs[i] += y`) is **T0134**. `x.value` reads the underlying value on every target, typed as the underlying type. A distinct type does not expose its underlying type's members: any other member read on a distinct value (`x.owner` for `type Tagged = Entry`, `e.length` for `type Email = String`) is **T0113**, and the member is read through `x.value` instead (`x.value.owner`). `T.from(x)` has type `T`, and `T.tryFrom(x)` has type `Result[T, String]`, whose `Err` carries `"<T>.tryFrom: value out of range [lo, hi]"`. On dotnet and the JVM a distinct value is a wrapper class whose equality and hash delegate to the underlying value, so a distinct value works as a `Map` or `Set` key; native represents distinct values as their underlying scalar.

**Interfaces on distinct types (D1663).** A distinct type or range subtype takes an `impl` like a record or union does, on every target: its values have the impl's methods, and can be used as the interface (parameters, `val g: I = x`, collections). Inside the impl, `self` is the distinct value. Two distinct types over one primitive have separate impls. `==` on two interface values holding the same distinct type compares the underlying values.

### 2.4 Records

```
record Point {
  x: Double
  y: Double
}

record Customer {
  id: CustomerId
  email: Email
  joinedAt: Instant
  isActive: Bool
}
```

**Record equality (D164).** `==` and `!=` on a record with no `var` field (and not marked `ref record`) compare the two records field by field, on every backend: a field that is itself such a record is compared by its fields, a field of a distinct type by its underlying value, and every other field with its own type's `==` (a `String` by its text, a union structurally (§2.5), a mutable or `ref` record by identity). A `Float` or `Double` field is equal when `==` holds or both are `NaN`, so `0.0` equals `-0.0` and a record holding a `NaN` equals itself (D172); `==` on a bare `Float`/`Double` stays IEEE. Each operand is evaluated once, left to right; a record with no fields compares equal. A record with a `var` field or declared `ref record` has identity (below), and `==` on it asks whether both sides are the same instance, unless it is annotated `@derive(Equals)`, which gives it the same field-by-field `==`. `==` on a record that compares field by field and has a function-typed field (at any depth of the expansion) is **T0153**, since functions have no `==`. How a backend represents a record is not observable through `==`.

**Structural equality (D172).** One relation compares every value compared by structure: a record that compares field by field, a union, a tuple, an `array[N, T]`, and a distinct type over one of them. It is the field-by-field rule above, with a `Float`/`Double` leaf equal when `==` holds or both are `NaN`. The operators `==`/`!=`, a union's payload comparison, a `Map`/`Set` key or `List.contains`/`List.indexOf` element that is a record or union, and the derived `T.equals` of `@derive(Equals)` all use it.
- On dotnet and the JVM, every record that compares field by field gets host `Equals`/`GetHashCode` (`equals`/`hashCode`) overrides implementing it, generic records included. Union cases have the same overrides.
- The hash agrees with the relation: both zeros hash alike, all `NaN`s do, and an array (or any `List`-represented field, which shares the array's host representation) hashes element by element.
- A mutable or `ref` record that does not derive `Equals` keeps identity, as a key too.
- `==` inside a generic body compares like the type the monomorphiser binds its type parameter to: a value record field by field, a mutable or `ref` record by identity. A tuple, union, distinct type or array bound to it, alone or as a generic record's argument, compares part by part as it does where the type is written (D1648).
- On `--target native`, `List.contains`/`indexOf`/`lastIndexOf`/`remove` compare under this relation for every element type (a scalar by value, a `String` by text, a union or value record structurally; #7429), and a `Map` key may be a `String`, a scalar, a union, a value or `Equals`-deriving record, or an array, hashed and compared by the same relation (#8167); a tuple, list, map or closure key is still **N0007**, and `Set` is not lowered. `indexOf`, `lastIndexOf` and `remove` on a `List` of tuples find the element by this relation on every target (#8668; dotnet erases such a list to `List<object>` and used to lower them as `String` or `Map` methods).
- A tuple used directly as a `Map` key or `Set` member is found by structure on dotnet and the JVM (D289): a tuple is an instance of a synthesised host-list subclass whose `Equals`/`GetHashCode` (`equals`/`hashCode`) follow the relation above, element by element, with nested tuples, lists, records and `Double` elements (`(1, 0.0)` and `(1, -0.0)` are one key). `--target native` keeps **N0007** for a tuple key.

**Collection equality (D206, #8169).** `==` and `!=` on two tuples or two `List` values compare their elements in order, and on two `Map` or two `Set` values compare their contents without regard to order: equal sizes, and every key of one in the other with an equal value. A `List`, `Map` or `Set` is not compared by identity even though it is mutable (D157's identity rule is for records with `var` fields or `ref record`): the host collections already compared this way on the JVM, and a record holding a `List` field compares equal to another with an equal list under D172's host `Equals`, so `==` agrees with it. Elements and values are compared by the structural relation above. `--target dotnet` lowers `==` on these types inline (it used to call `Object.Equals`, which compares a `List<T>`, a `Dictionary` or a `HashSet` by reference, so two equal tuples or lists were unequal); the JVM uses `equals`. The JVM lowers `==` on a non-`String` reference through the package's `__lyricKeyEq` helper, which has `ArrayList`, `HashSet` and `HashMap` arms, and `--target native` lowers `==` on a `List` to a synthesised element-wise function, so a `Double` element is equal when `==` holds or both are `NaN` on every target (`[0.0] == [-0.0]`). A record holding a `Set` or `Map` hashes through the same relation, so records that compare equal also hash alike. `--target native` lowers `==` on a `Map` the same way (equal sizes, then every key of one present in the other with an equal value, through the runtime's `lyric_map_equal`), and a record or union holding a `List` or `Map` hashes by contents there, so it can be a `Map` key (#8600); `Set` is not lowered on native, which has no `Set`.

**Interface equality (D1647).** `==` and `!=` on two values of an interface type, generic interfaces included, use the implementing value's own equality: the two are equal when they hold the same concrete type and that type's `==` says so (a value record field by field, a mutable or `ref` record by identity unless it derives `Equals`, a union structurally, a protected or opaque type by identity). Values of different concrete types are never equal, even with equal fields. The same rule applies to an interface value held in a record, union or `List`.

**Values and mutable records (D157, D222, D415).** A record with no `var` field (and not declared `ref record`) is a value: it cannot be mutated, so whether a backend copies or shares it is unobservable, and a changed value is derived with `.copy(...)`. A record with a `var` field (a *mutable record*) or declared `ref record` has identity: assigning it, passing it (including as an `in` argument, which prevents rebinding but does not freeze the record, §4.4), returning it, and storing it in a field, collection or closure all share one instance, so a write to a `var` field is seen through every binding that refers to it, and `==` / `!=` compare whether two bindings refer to the same instance unless `@derive(Equals)` is present. `.copy()` on a mutable or `ref` record makes a new, independent instance. Every backend behaves this way (pinned by `record_semantics_self_test.l`): a `ref record` is always heap-allocated (a reference class on dotnet and the JVM, an ARC-managed heap allocation on native) and is treated as a reference type by the mode checker. A mutable record is declared with the `ref` marker, `ref record Counter { var count: Int }` (D222, #7955): `ref` is a contextual keyword recognised only directly before `record`, after any visibility (`pub ref record`). A `var` field in a record not marked `ref` is the warning **W0031**, with the fix of adding the marker; it will become an error in a later release. `ref` on a record with no `var` field is accepted and gives the record reference identity and heap allocation on every target (D415). `exposed record` may not have `var` fields, so it takes no marker; `.copy()` and `@derive(Equals)` behave the same on marked and unmarked records. Synthesised records (a protected type's lowering) carry the marker themselves.

Construction:

```
val p = Point(x = 1.0, y = 2.0)
val p2 = p.copy(x = 3.0)        // non-destructive update
```

All fields must be named at construction. Positional construction is rejected by the parser.

**Non-destructive update (`.copy`).** `r.copy(f = v, ...)` produces a new value of `r`'s type with the named fields replaced and every other field copied from `r` (a shallow copy: a reference-typed field is shared, not duplicated). `r.copy()` with no arguments is a shallow copy. Every argument must be named (**T0127** for a positional argument or a field named twice), name a field of the record (**T0101**), and be assignable to that field exactly as a constructor argument would be (**T0104**); a generic record's fields are checked at the receiver's instantiation. The receiver and each argument are evaluated exactly once, left to right as written. A record that declares its own `copy` method calls that method instead. The compiler lowers `.copy` to an ordinary constructor call; two diagnostics are specific to that lowering: **M0005** when two different `.copy` calls in synthesized (span-less) code cannot be told apart, and **M0006** when a `.copy` inside a generic from another package cannot be lowered because the receiver's record type is unknown after specialisation (give the receiver an explicit record type in that generic).

**Function-typed fields.** A field whose type is a function type is called like a method: `r.f(args)` invokes the function the field holds (`record Handler { apply: (Int) -> Int }`, `h.apply(2)`). A method of the same name declared on the record takes precedence.

**Qualified constructor calls (D159).** A constructor may be named bare, when its type is visible bare (§9.2), or qualified by its package's path or alias: `Point(x = 1.0, y = 2.0)`, `Geo.Point(x = 1.0, y = 2.0)`, `G.Point(...)` after `import Geo as G`. A union case may be qualified by its union, itself bare or qualified: `Shape.Circle(r = 1)`, `G.Shape.Circle(r = 1)`, and a nullary case `G.Shape.Empty`. The written qualifier decides which constructor is meant, so a qualified call builds the qualifier's type even when the current package declares a record or case with the same simple name. The import rule of §9.2 still applies: a qualifier must name a package the file can reach.

**Bare names are resolved one scope at a time (#9130).** A bare call `f(...)` means the declaration of that name in the calling package, whatever its kind (function, record, union case, generic or not, distinct type), else the one in a package it imports, and only then, when nothing in either scope declares it, the single declaration of the bundle. A same-named declaration of another kind in a package the caller cannot see never captures the call: a union case `Token` of an unrelated package does not turn a call of the function `Token(10)` into a construction, and a function `Marker` does not capture a call of the case `Marker(tag = 4)`. This holds on every target and for every order of the packages of a build; a function's default expressions and the contract clauses an `impl` inherits from an interface of another package are resolved in the same order.

Every type reference in a declaration position is validated when the package is checked: record and exposed-record fields, union case fields, interface member signatures, opaque and protected type fields, member function signatures, `alias` targets, and module-level `val`/`const` annotations. A name that resolves to no type in scope is a compile error at the declaration (**T0010** for an unknown simple name, **T0014** for an unknown qualified path, **T0013** when the name resolves to a non-type) — it never degrades silently to a host `Object`.

Every **declared initialiser** is checked against its declared type exactly like an annotated local binding's initialiser: an annotated module-level `val`'s initialiser, a record, exposed-record or opaque field's default, a protected type's field initialiser, and a parameter's default (on a function, a record or protected member, an interface member, or an `impl` method). A mismatch is **T0060** and an out-of-range integer literal is **T0015**, each reported once, at the declaration, in the declaring package. An unannotated module-level `val`'s initialiser is likewise checked once at its declaration, whether or not the value is used; reading a module value, in its own package or an importing one, never re-reports its initialiser's errors, and an importer reads the value at the declaring package's type even when the initialiser calls a function the importer cannot see (#7777). The initialiser sees the package's module-level names but no locals, so a parameter default cannot refer to another parameter. A lossless widening there (§4.1) behaves as at a binding: a `UInt` default for a `ULong` parameter or field, or a `ULong` module value initialised from a `UInt`, zero-extends (#7811). A `config { }` field default is restricted further, to a literal of the field's type (**G0010**).

**Mutable record fields (`var`):** A field may be prefixed with `var` to signal that it is intended to be mutated by the record's owning code. A record with a `var` field has identity and is declared `ref record` (D157, D222):

```
ref record Counter {
  var count: Int
  label: String
}
```

The `var` prefix is accepted by the parser, which carries it into `FieldDecl.isMutable`. Only a `var` field is a place: a write to a field not declared `var`, by assignment or compound assignment (`r.field = …`, `r.field op= …`), is **V0015** ("cannot reassign immutable field"), through every receiver the type checker can resolve to a record: a `var`, `val` or `let` local, an `in`, `inout` or `out` parameter, `self` inside a method, a field chain (`o.inner.n = …` needs `n` to be `var` in the record `inner` has), and a record declared in another file or package, restored ones included (their contract metadata keeps `var`). Construction (`Rec(field = x)`) and `.copy(field = x)` are never writes. The rule is part of the type checker (the writes it judges are in `typechecker_exprs.l` and `typechecker_stmts.l`), so a program it rejects never reaches a later stage; the mode checker's narrower V0015 pass (`lyric-compiler/lyric/mode_checker/`), which sees only same-file `var` locals, `inout` parameters and `self`, stays as the input of the emitter-level audit below. A `foreign record` is exempt, in the mode checker's V0015 pass as in the type checker's (its in-place writes, a field or an element of an array field, are judged by T0180, D926). A protected type's field is judged by its own rules: a bare `let` field written in a member is T0087, and a bare name reaches only the receiver's fields. A write to a `var` field of a `record` that is not `ref` through an `in` parameter is still V0038 (§5.2, D303), and a `ref record` handle's `var` fields may be written through an `in` handle. Decided in #9008; it supersedes the narrow coverage of issue #1815 parts 1-2 and #6203/#6181 (see the decision record for this change). Emitter-level enforcement ships (issue #1815 part 2, #6596): the MSIL and JVM backends mark a non-`var` field `initonly`/`ACC_FINAL` — but ONLY when a whole-build write-safety audit (`Lyric.ModeChecker.computeFieldLockSafetyForBuild`, run once across every in-build package's source before any package's codegen) finds no write to that field NAME anywhere in the build through a shape V0015 above does not resolve — a nested field-access chain (`c.inner.n = …`), a write through a `val`-bound receiver, or the field passed as an `out`/`inout` call argument in a call the mode checker itself cannot resolve as the checked `inout`-cursor idiom above. A field caught by any of those unchecked shapes is left unlocked at the IL/bytecode level rather than risk emitting a store that violates `initonly`/`ACC_FINAL` (invalid IL CoreCLR tolerates at runtime but the JVM verifier rejects with `IllegalAccessError` — a silent cross-target divergence otherwise). The audit is keyed by bare field name, not per-record, so it is sound but occasionally more conservative than a fully precise per-record analysis; a record imported from a separately restored/precompiled dependency is outside what it can see, the same residual gap V0015 itself already discloses for cross-file writes. Widening the mode-checker rule itself to cross-file types and bare implicit-self writes is tracked as further follow-up work. The syntax is intentionally similar to local `var` declarations so that the intention is clear in code review.

**Record-body method bodies are type-checked.** A `func` declared inside a `record { }` body (D037's in-body method form, §2.12 below covers `impl` methods) has its BODY — not just its parameter/return types — fully type-checked like an ordinary function (D-progress-774, #6487): both field-access spellings resolve — `self.field` (the explicit-receiver form) and a bare `field` reference (the same implicit-`self` fallback protected types get, #6173) — against the record's own declared fields, substituted through the record's own generic parameters for a generic record. A bare name resolves as it does in a protected member: a parameter or a local, pattern or lambda binding of the field's name shadows the field for its own scope, and the field in turn shadows a module-level `val` of the same name (#8264). A lambda in a member of a type with type parameters (a generic record, `impl` target or protected type) may read the receiver — `self.f`, a field by bare name, or a local bound to `self` — and, in a protected type, write its fields, and use the type's parameters (#8284, #7792); on `--target dotnet` its body is a method of a closure class generic over the type's parameters, instantiated at the member's own. A `var` such a lambda captures is shared with it on dotnet and the JVM; on native a closure captures a variable's value (#7891), as everywhere on that target. An unknown name in either spelling is **T0020**, a write-type mismatch is **T0063**, and an ill-typed trailing expression is **T0070**. A record method takes leading annotations like an `impl` method (`@pure func isPositive(self: in Money): Bool { ... }`, #7383), so a contract clause may call a `@pure` one (§6.3); the annotation also crosses a package boundary. A bare call to another method of the SAME record (`dup()` with no receiver, #1722/#6435) also dispatches on the implicit `self` — and when a free function of the same bare name is also visible at the call site, the sibling method wins, identically on both targets (#6489; a qualified call `Pkg.f()` always resolves the free function). A bare call to a function-typed FIELD of the record (`choose(n)` where `choose: (Int) -> Option[T]`) likewise calls the field ahead of a same-named free function, in a generic record too, on both targets. A call of a generic function in a record's method is specialised like one in a free function (#8271); when its type arguments are the record's own type parameters (`func echo(self: in Box[T]): T = ident(self.v)`), the specialisation becomes a method of the record, since `T` is in scope only there (#8370).
### 2.5 Unions (sum types)

```
union Shape {
  case Circle(radius: Double)
  case Rectangle(width: Double, height: Double)
  case Triangle(base: Double, height: Double)
}

union Result[T, E] {
  case Ok(value: T)
  case Err(error: E)
}
```

A tuple pattern in a `match` arm must have as many elements as the tuple it matches (**T0198**), and a tuple pattern over a scrutinee of known non-tuple type (`case (a, b)` over an `Int`) is T0198 too. A `match` arm that no value can reach is an error (**T0196**): one that follows an unguarded catch-all arm (`case _`, a bare binding), or that names a union or enum case the earlier unguarded arms already match whole (a literal sub-pattern, `case B(1)`, does not match the case whole).

Pattern matching is exhaustive. The compiler refuses to compile a `match` that doesn't cover all cases or include a wildcard (**T0016**); a guarded arm (`case … if …`) does not count toward coverage because its guard may fail. For union and enum scrutinees every case must be matched (or a `_`/binding catch-all supplied); a `Bool` match must cover both `true` and `false`; a match on an unbounded scalar (`Int`, `String`, `Char`, …) requires a `_` arm:

```
val area = match shape {
  case Circle(r) -> 3.14159 * r * r
  case Rectangle(w, h) -> w * h
  case Triangle(b, h) -> 0.5 * b * h
}
```

Adding a new variant to a `pub` union is a breaking change.

Unions have structural equality by default (`==`/`!=`), unconditionally — no
`@derive(Equals)` annotation is needed, and this applies equally to a generic
union such as `Option[T]`/`Result[T, E]`. Two values compare equal iff they
are the same case AND every field of that case compares equal (recursively,
so a case field that is itself a record/union/nested `Option` is compared
structurally too, provided that nested type also has real structural
equality — see the `@derive(Equals)` caveat on records in §2.4). A
`Float`/`Double` payload is equal when `==` holds or both are `NaN`, so a
union holding a `NaN` equals itself on every target (D172). Before
D-progress-888 this held only for `Some(x) == Some(x)` where both sides were
the literal same expression evaluated twice (or coincided by reference); every
other comparison — including `None == None` and two independently-constructed
`Some` values with equal payloads — silently fell back to reference/tag
identity (issues #6835, #6120).

Two unions of one package may declare a case of the same name. A bare use of
that name, with fields (`Both(n = 1)`) or without (`Idle`), is the case of the
union the position expects: a binding's declared type, a parameter, a return
type, a function's value. The checker resolves it there and every target
builds that union's case; with no expected type the name is the last union
declared (#8481, #8649).

### 2.6 Enums

```
enum Color {
  case Red
  case Green
  case Blue
}
```

Enums are unions with no payload. A bare case name with no expected type (`println(Green)`, `val c = Green`) is a value of its enum, so it renders by case name and is rejected where a `String` or an integer is required; a case name that two symbols share (two enums, or an enum and a payload-less union case of the same package) is typed from the expected type or scrutinee instead (#8652, D919). Values are distinct from integers; explicit conversion is required to interoperate with numeric APIs. Ordinals are non-negative — `.toNat()` returns the zero-indexed ordinal as `Nat`, and `Color.fromNat(n): Option[Color]` converts back (returning `None` for out-of-range values). **Status: specified; compiler synthesis of `toNat`/`fromNat` is planned for v1.0 and not yet shipped.**

### 2.7 Arrays and slices

```
var fixed: array[16, Byte]        // fixed-size, length in type, zero filled
val dynamic: slice[Int]            // dynamic length
val empty: slice[Int] = []
val literal = [1, 2, 3]            // type inferred as slice[Int]
```

Array indexing is bounds-checked. The check is elided, in every build, when the index type's range proves the access is in-bounds (this is one of the practical payoffs of range subtypes):

```
type Slot = Int range 0 ..= 99
var xs: array[100, Int]
val i: Slot = Slot.from(7)
val v = xs[i]                      // no runtime bounds check; proof discharged
```

`slice[T]` supports three non-mutating operations, each returning a new slice — there is no in-place mutation (see §5.2 on reference-immutability). An element write `xs[i] = v` or `xs[i] op= v` to a slice is **T0157**: every binding of a slice shares its storage, so a write through one would be seen through all of them. Use an `array[N, T]` or a `buffer[T]` (below) for data written in place, or build a new slice. The same holds at the host boundary: no kernel extern writes the elements of a slice that Lyric code holds (D400), so a slice's elements never change once it exists:

```
val ys = xs.append(v)              // new slice, v appended at the end
val zs = xs.concat(ys)              // new slice, xs's elements then ys's
val sub = xs.slice(start, end)       // new slice, the half-open sub-range [start, end)
```

`.slice(start, end)` panics if `start < 0`, `end < start`, or `end > xs.length` — the full range must satisfy `0 <= start <= end <= xs.length`.

A slice's members are `.length`, `.append`, `.concat`, `.slice`, `.toList()` and `.toArray()` (the identity); a method call naming any other member is **T0113** (#8471). A function from `Std.Iter` or elsewhere is not a method of a slice, so `xs.filter({ u -> u > k })` is written `filter(xs, { u -> u > k })`, and the message names that form when a plain function of the name exists.

The members of the stdlib collections are likewise closed (D-progress-1054, #7683). A `List` has `.add`, `.contains`, `.indexOf`, `.lastIndexOf`, `.remove`, `.removeAt`, `.clear`, `.count`, `.set`, `.toArray()` and `.toList()`; a `Map` has `.add`, `.containsKey`, `.containsValue`, `.remove`, `.clear`, `.count` and `.set`; a `Set` has `.add`, `.contains`, `.remove`, `.clear` and `.count`. `xs.set(i, v)` and `m.set(k, v)` are `Unit`, and their arguments are checked against the element, key and value types (D694). A method call naming any other member (`xs.insert(0, v)`, `m.get(k)`) is **T0113**, unless a plain function of that name binds by its first argument or a dot-named function of the type exists.

`==` on two `slice[T]` values does not compare contents: on `--target dotnet` it compares the slices by reference, so two slices holding equal elements can compare unequal. Compare `.length` and the elements, or `.toList()`, instead. (An `array[N, T]` compares element by element, below.) `lyric prove` fails closed (V0033) on a slice `==` (#8218). A bracket literal that is the receiver of `.toSlice()` is the array of its elements: `[1, 2].toSlice()` is the `slice[Int]` `[1, 2]` on every target (#8218). On `--target jvm` a slice of a scalar (`Byte`, `Int`, `UInt`, `Long`, `ULong`, `Double`, `Float`, `Bool`, `Char`) is the primitive array of that element (`byte[]`, `int[]`, ..., D1521, D1524) and every other slice an `Object[]` of boxed elements; a slice handed to a host array parameter, or taken from a host array result, is copied, so a host cannot change a slice.

`xs.toList()` returns a shallow-copied `List[T]` holding `xs`'s elements — the round-trip shuttle back from `List[T].toArray()` — on every target (`--target jvm` copies the array into an `ArrayList`, #7662, #8323).

`slice[T]` and `List[T]` have distinct runtime representations on every target (a real array vs. `List<T>`/`ArrayList`), so the conversion between them is always the explicit `.toList()` / `.toArray()` pair above — never implicit. A `slice[T]`-typed value (a variable, a call result, …) is rejected (**T0043**/**T0060**–**T0063**/**T0065**/**T0070**/**T0104**, depending on the position) wherever a `List[T]` is expected, and vice versa. The one exception is a bracket literal (`[...]`) used directly where a `List[T]` is expected — as a binding's initialiser, a constructor field argument, an ordinary call argument, or a **return position** (an explicit `return [...]`, a block's trailing/implicit value, an expression-bodied function's `= [...]` body, or an `if`/`match` arm whose value becomes one of those) — which types (and is built) as `List[T]` there, with no `.toList()` needed, since a literal's runtime shape is decided by the surrounding expected type, not fixed in advance like a value's is (D-progress-1025, extended to return position by D-progress-1026). This direct-typing rule resolves `List[T]` by its `Std.Collections`/`Std.CollectionsHost` identity, not by the bare name "`List`" — a package's own unrelated type named `List` never intercepts a bracket literal this way (D-progress-1026). The same holds for an ordinary call argument of a method, and for a constructor argument of a record or union case field. A generic callee's parameter, or a generic record's or union case's field, is instantiated from the other arguments before the literal is typed against it, the literals one at a time in parameter order, each seeing the ones before it; a type parameter left open takes the literal's element type: `size([1, 2, 3])` with `size[T](xs: List[T])` binds `T` to `Int`, `GBox(items = [1, 2])` for `record GBox[T] { items: List[T] }` is a `GBox[Int]`, and a literal passed to a bare `T` that another argument binds to a `List[E]` is that `List` (`pick(base, [1, 2])` with `base: List[Int]`); a literal at a bare `T` that no other argument binds stays a `slice` (#8191, #8193). A literal whose elements do not fit the instantiated parameter is **T0043** (**T0104** for a field), naming the type the other arguments give it: `k([1], ["s"])` with `k[T](xs: List[T], ys: List[T])`, `f(["a"], 1)` with `f[T](xs: List[T], y: T)`. Independently of literals, two arguments that bind one type parameter of a generic function to types neither of which satisfies the other (and neither widens to the other) are **T0043**: `k(a, c)` with `a: List[Int]` and `c: List[String]`. A bracket literal that is an element of a literal built as a `List`, `slice` or `array` whose element type is a `slice[E]` is built as that `slice[E]`, so `[[1], [5, 6]]` passed (or bound, stored in a field, or returned) as a `List[slice[Int]]` or a `slice[slice[Int]]` holds two slices (#8192).

A bracket literal takes its shape from every position that expects one, not only from a `List`: an argument for a `slice[Long]` parameter is a `slice[Long]` with its integer elements widened, as under a `val` annotation, and so is one for a `slice[List[Int]]` (each element a `List[Int]`); a tuple argument is checked against a tuple parameter component by component, so `([7, 8], 9)` is a `(array[2, Int], Int)` where that is expected (#8277, #8293). The type a generic call's result is expected to have binds a type parameter that no argument binds, so `val r: List[Long] = g([1, 2])` with `g[T](xs: List[T]): List[T]` builds a `List[Long]`, and a nested parameter `List[List[T]]` shapes `[[1], [2, 3]]` to a `List` of `List`s. A lambda whose expected return type is a `List[T]` may end in a bracket literal, and the literal is built as that `List` (`val f: () -> List[Long] = { -> [1, 2] }`, #7878). The receiver of a method call is never in such a position: `[s].toList()` converts the slice the literal is, whatever the call's own result is expected to be (#7908). A literal in an `Option[List[Int]]` payload, `Some(value = [1, 2])`, is built at the payload's `List[Int]`. Where an unsuffixed integer or float literal would have to become a different type to fit (`val d: Double = 2`), it does not: §1.4 lists the types a literal adopts.

A construction that leaves a type argument open (`None`, `Ok(1)`, `Nothing` of a generic union) is built at the type its position gives it: the type the other branches of an `if`/`match` join to, the other operand of `==`/`!=` (`r == Ok(2i64)` for `r: Result[Long, Int]` compares two values of one type), a component of a tuple held by a `List` (`ys.add((None, 1))`), the parameter type of a call through a function value, and a generic method's parameter instantiated from its receiver (`ss.matchy(None)` with `ss: Src[String]`). `newList[T]()` and `newMap[K, V]()` build the collection at the written type arguments, in a module-level `val` too (#7293, #7516, #8092, #8136, #8144, #8274, #8303, #8346). A type parameter that nothing binds, such as the `T` of `isNone(None)`, is instantiated at `Unit` on `--target native`, as the other targets erase it (#8352). The type expected of a function's returned value (an explicit `return`, the trailing value, an `if`/`match` arm that becomes one) drives the same rules, and with them generic-record-constructor inference and the disambiguation of a union case name that more than one imported package declares (#7707).

The same identity rule holds for every other place the checker treats a type as a stdlib collection or monad (#7737): iterating (`for x in xs`), indexing (`xs[i]`, `m[k]`), the built-in `List` members `.count`/`.toArray()`, the `.toList()`/`.toArray()` conversion hints, and the `Result` a range or distinct type's `tryFrom` returns / the `Option` `Std.String`'s method-spelling `.indexOf` returns. A package's own `record List[T]` (or `Map`, `Result`, `Option`, …) is never treated as the stdlib type because it shares its name: iterating it is **T0126**, `.count`/`.toArray()` on it is **T0113** unless it declares them, and a mismatch diagnostic involving it says it only shares the stdlib type's name. Indexing any Lyric-native record, union or enum — the stdlib `List`/`Map`, slices, arrays and `String` are the indexable types, plus extern types, whose indexing the backend resolves — is **T0143**. A mismatch diagnostic describes an empty bracket literal `[]` as "an empty list literal" rather than by its element-less inferred type, and suggests `.toList()`/`.toArray()` only when the conversion would actually produce the expected type.

`List[T]` is mutated in place. `xs.add(item)` appends `item`; `xs.add(index, item)` inserts it before position `index`, moving the element at `index` and every later one up by one place, so `xs.add(0, item)` prepends and `xs.add(xs.count, item)` appends. An `index` outside `0 ..= xs.count` raises at run time (`ArgumentOutOfRangeException` on `--target dotnet`, `IndexOutOfBoundsException` on `--target jvm`) and leaves the list unchanged. The inserted element is widened to `T` like any other numeric argument (`List[Long].add(0, 5)`). Which form a two-argument `add` is follows the receiver, never the arity: on a `Map[K, V]`, `m.add(key, value)` adds an entry (#7797). If `key` is already in the map, `add` replaces its value, the same as `m[key] = value`; it never raises. This holds on every target (#7301): `--target dotnet` lowers `add` to `Dictionary.set_Item`, not `Dictionary.Add`, which throws on a duplicate key. `--target native` lowers it to `lyric_list_insert`, which panics on an out-of-range index and leaves the list unchanged (#7800).

A `List[T]` sizes with `.count`; `.length` is the size member of `String`, `slice[T]` and arrays only. `xs.length` (or `xs.length()`) on the stdlib `List` is **T0207**, whose message names `.count` (#7218). It is a front-end error rather than a per-backend one: `--target dotnet` used to lower the bare name to `Count` while `--target jvm` rejected it (J009), so a program written against one target broke on the other. A package's own `record List[T]` is not the stdlib type, so `.length` on it follows the ordinary field rules. `.count` on a `slice[T]` is the error **T0228** (it was the warning W0042 until D358); a slice sizes with `.length`, on every target.

The members of the stdlib collections that take an element, key, value or index check their arguments like the arguments of an ordinary call (#7969): on `List[T]`, the element of `add(item)`, `add(index, item)`, `contains`, `indexOf`, `lastIndexOf` and `remove` must be a `T` and the index of `add(index, item)` and `removeAt` an `Int`; on `Map[K, V]`, `add(key, value)` takes a `K` and a `V`, and `containsKey` and `remove` a `K`; on `Set[T]`, `add`, `contains` and `remove` take a `T`. An argument widens along the lossless chains, a value of a type that implements an interface `T` satisfies `T`, and a bracket literal is accepted where the element is a `List`. Any other argument is **T0043**, naming the expected element, key, value or index type. An integer literal is an `Int`, so a `List[Byte]` takes `0u8` or `n.toByte()`, not `0`. `List[T]`'s `add(item)`, `add(index, item)` and `removeAt(index)`, and `Map[K, V]`'s `add(key, value)`, only change the collection: their result is `Unit`, so a lambda ending in one, `{ x: Int -> seen.add(x) }`, is a `(Int) -> Unit` (#8299).

**`array[N, T]` (D155, D167).** A fixed-length array: `N` is part of the type (`array[16, Byte]` and `array[32, Byte]` are different types) and `T` may be any type. Copying an array copies its elements; an element that is a reference stays a reference to the same object (D157).

- **Construction.** A bracket literal where an `array[N, T]` is expected builds one, by the rule that lets `[...]` build a `List[T]` (a binding's initialiser, an argument, a field, a `return`, an `if`/`match` arm's value): `val m: array[3, Int] = [1, 2, 3]`. The literal must have exactly `N` elements (**T0155**). A declaration without an initializer (`var a: array[16, Float]`) and a field of array type with no default are filled with `T`'s zero value. A construction that leaves such a field out fills it, wherever the record is declared (another package, or a restored dependency) and when the record is generic: `record Box[T] { var data: array[2, T] }` built as a `Box[Int]` gets two `0`s, while a `Box[String]` built without `data` is **T0105**, since `String` has no zero. A bracket literal given to such a field binds the type parameter: `Box(data = [1, 2])` is a `Box[Int]`. A type has a zero when it is a scalar primitive (`0`, `0.0`, `false`, `'\u{0}'`), an enum (its first case), a distinct type whose underlying type has a zero and whose range, if any, contains it, a record whose fields all have zeros or defaults, or an array of a type with a zero; a declaration whose element type has none (a `String`, a union, a function, a range excluding zero) is **T0156** unless it is initialized.
- **Value semantics.** Assigning, passing (`in`) or returning an array behaves as a copy: after `var b = a`, a write to `b` is never visible through `a`, and conversely. An element write `a[i] = v` (and `a[i] op= v`, `a[i][j] = v`) needs a writable place: a `var` local, an `out`/`inout` parameter, or a `var` field; anything else is **T0157**. An `inout` argument must be a mutable place (**T0085**). The rule is an ownership invariant: every writable place (a `var` local, an `out`/`inout` parameter, a `var` field) exclusively owns its array storage, and storage reachable from an immutable place (a `val`, an `in` parameter, a non-`var` field, a collection element, a temporary) is never mutated. So an array is copied when it is stored into a writable place (a `var` initialiser or assignment, a record construction or `.copy` argument) unless it is a fresh bracket literal of scalars, and when it is read from a writable place and the read escapes (bound to a `val`, passed to any parameter including `in` and generic ones, returned, captured, stored in a collection, union or non-`var` field, iterated by `for`); a read of an immutable place is never copied. A read used immediately (an index receiver, `.length`, a `.toSlice()` receiver, an `==` operand, an assignment target, an `inout`/`out` argument) is not copied. An element of a `List`, `Map` or slice is not a writable place, so `xs[0][1] = 5` is **T0157**, as is an `inout` array argument that is not a writable place. An element of an array that is a writable place is itself one, so it may be passed to an `out`/`inout` parameter (`swap(a[i], a[j])`, `fill(m[0])` for `m: array[2, array[3, Int]]`) or be the receiver of a method whose receiver is `inout` (`pts[i].reset()`), at any depth (`m[i][j]`, `r.a[i]`, `a[i].f` for a `var` field `f`) (#8180). Its computed indices run once, at the argument's turn in source order (D171); the array itself is never copied. The element is passed by copy in and copy out, on every target (D179), unlike every other place, which is passed by reference (D183, §5.2): it is read into a temporary after every argument of the call has run (an element that is itself an array is copied, as any array read into a `var` is), the callee reads and writes the temporary, and the temporary is stored back into the element when the call returns (not when it panics or a `?` in an argument returns early). So a write to the element that the callee makes is seen through the array only once the call returns, and if the same element is passed twice the store of the later argument is the one kept. An element of a `List`, `Map`, slice, `String` or extern type is not a place a call can write: passed to an `out`/`inout` parameter it is **T0085**, and as an `inout` receiver **T0166**; copy it into a `var`, pass that, and store it back. A closure that reads a captured `var` array shares the variable, as it does for any `var`. So exactly two models apply to a place passed to an `out`/`inout` parameter: an array element (at any depth, including an element of an array field or of an `inout` array parameter) is copied in and copied out; every other place — a local, an `out`/`inout` parameter, a field or field path, a protected type's field — is passed by reference, the parameter referring to the place itself while the call runs (D183). An array whose length or type cannot be spelled where it must be copied (a value-generic `N`, D167 item 6) is **T0160**.
- **Surface.** `a[i]` reads element `i`; the index is an integer (`Int`, `Long`, `Byte`, `UInt`, `ULong`) or a range subtype of one, including a literal with a suffix; a non-`Int` index is range checked as a `Long` before it is narrowed (**T0158** for any other type). An array has no members but `.length` and `.toSlice()` (**T0113**). `a.length` is `N`, a compile-time constant `Int`. `for x in a` iterates the elements in index order, over the array's value when the loop starts, so a write to `a` in the body is not seen by the iteration. `a.toSlice()` copies the elements into a new `slice[T]`; there is no implicit conversion between arrays, slices and lists. `==` and `!=` compare element by element with each element type's own `==` (D164 for records; a nested array element by element; a `Float`/`Double` element is equal when `==` holds or both are `NaN`, D172); an array of functions has no `==` (**T0153**). A record or union with a field that holds an array anywhere (directly, in an `Option`, tuple or collection, behind an alias, or in a nested record or union) derives none of `Equals`, `Hash`, `Show` or an ordering (**T0159**): derived code would treat the array by reference, so write the method by hand.
- **Bounds.** An index outside `0 ..< N` panics with `index <i> out of range for array[<N>]`. When the index is a literal in range or its type is a NAMED range subtype (`type Slot = Int range 0 ..= 3`) whose bounds lie within `0 ..= N - 1`, the access cannot fail and no check is emitted, on every target and in every build: every value of a named range subtype was made through its checked `from`. An inline range annotation (`i: Int range 0 ..= 3`) is not an elision proof: it is checked at every Lyric position a value reaches it (§2.2), but not on a value from an `extern func` or a module-level `val`, which only T0015 checks.
- **Representation.** `--target native` lowers `array[N, T]` to the LLVM array `[N x T]`, inline, when `T` is by-value (docs/67 §4.2), so an array of by-value elements is itself by-value and can sit inside a by-value record with no allocation; an array of any other element type is a reference-counted heap array, copied when stored into a writable place. `--target dotnet` represents an array as `List<T>` (`List<int>` and the like, so numeric elements are not boxed). `--target jvm` represents an array of a numeric, `Bool` or `Char` element (or a range subtype of one) as the typed Java array (`int[]`, `float[]`, `boolean[]`, ...), so its elements are not boxed either; an array of any other element type is an `ArrayList`. Both targets copy an array where it is stored, so writes through one binding are never seen through another. On the JVM a generic record's `array[N, T]` field is an `ArrayList` whatever `T` is, since `T` is erased; an array of a numeric `T` is converted when it is stored into or read from such a field, which is a copy and so changes nothing a program can observe. The language does not expose the representation, apart from the cost of a copy.
- **Value-generic records.** A record, exposed record, opaque type or union may declare value generic parameters beside its type parameters, in any order (`record FixedVec[T, N: Nat] { var data: array[N, T] }`, D169; `opaque type Window[N: Nat] { var cells: array[N, Int] }` and `union Shape[N: Nat] { case Poly(pts: array[N, Int]) case Empty }`, D175). Each parameter may size an array field, at any depth, and is an `Int` constant in the record's methods and invariants. `FixedVec[Int, 3]` names an instance: an argument at a value parameter's position is an integer literal, a constant, or a value generic parameter of the enclosing function, and one at a type parameter's position is a type. A length where a type is expected, or a type where a length is expected, is **T0163**. Instances of different lengths are different types. A construction binds each value parameter from the length of an array field argument (`FixedVec(data = a)` with `a: array[3, Int]` is a `FixedVec[Int, 3]`) or from the expected type (`val z: FixedVec[Int, 4] = FixedVec()` zero fills `data`). Two fields that give one parameter different lengths are **T0043**, and a parameter nothing binds is **T0110**; a constructor takes no explicit generic arguments. A value-generic function may take or build an instance (`func sum[N: Nat](v: in Ints[N]): Int`), binding `N` from its argument's instance. A method is a value-generic function named after the record (D173): `func sum(self: in Ints[N]): Int` declared in `record Ints[N: Nat]` is `func Ints.sum[N: Nat](self: in Ints[N]): Int`, called as `v.sum()` or `Ints.sum(v)`, and a field or sibling method its body names without `self.` is read on `self` unless a parameter or local of that name is in scope; a method with no visibility of its own has its record's. The method is checked once with its lengths symbolic, then again for each length a call uses, and compiled once per length with the length substituted, so `.length`, bounds checks, copies and `==` behave as for literal lengths; a value-generic function that passes its own `N` to another is specialised the same way. The record itself is one runtime type on dotnet and the JVM, whose array fields carry no length, and one layout per length on native, where an array is stored inline. A value-generic record has identity or not by the same rule as any record (D157): one with `var` fields has identity, so assigning it shares it and `==` compares references, while one without is a value compared field by field. A value-generic record may be used from any package, through an import or a restored dependency, and an instance built in one package is the same value in every other; its contract metadata carries the record with its value parameters and its methods as value-generic functions with their bodies. A method whose body does not type-check at one of its instance's lengths is **M0007**. An opaque type with value parameters follows the same rules, with its usual visibility: its fields are read and built only in its own package, so its methods are value-generic functions declared there (`func Window.total[N: Nat](self: in Window[N]): Int`), and another package names `Window[3]` as a type and calls them. A union with value parameters binds them at a case construction from its array arguments (`Poly(pts = a)` with `a: array[3, Int]` is a `Shape[3]`) or from the expected type (`val e: Shape[3] = Empty`), and is matched like any union (D175).
- **Value-generic length.** A function's value generic parameter may size an array: `func total[N: Nat](a: in array[N, Int]): Int`. A call binds `N` to the length of the array argument it sizes (`total(a)` with `a: array[3, Int]` binds `N = 3`), or explicitly (`total[3](a)`); two arguments that give `N` different lengths, or an argument whose length is not the explicit one, are **T0043**, a value generic parameter that neither an argument nor the call gives a length (`make()` for `func make[N: Nat](): array[N, Int]`) is **T0110** (write `make[4]()`), and a result type that mentions `N` has the bound length (`func doubled[N: Nat](a: in array[N, Int]): array[N, Int]` returns an `array[3, Int]` for that call). In the body `N` is an `Int` constant and `a.length` is `N`; the body is checked with `N` rigid: `array[N, T]` is an array of that length only, so an array of a literal length or of another parameter's length does not fit it, nor it them (**T0043**, **T0060**, **T0063**, **T0070**), and an explicit length of a call in the body is a constant or a bare length parameter (`total[N](a)`), any other expression over one being **T0160** (outside a protected type, which is checked again at each length); each length a program uses is its own specialisation, checked and compiled with `N` replaced by its value, so indexing, copying, `==`, `for` and zero fill behave as for a literal length. A record's, opaque type's or union's value generic parameter sizes its array fields the same way (D169, D175), see **Value-generic records** below; a protected type's sizes its array fields too, specialised whole per length and used in its own package only for now (**T0168** on a `pub` one, D178). Any other length must be a compile-time constant integer from 0 to 2147483647 (a literal, a constant or a constant expression); a length that is neither is **T0160** where the type is written.

#### Buffers

`buffer[T]` (D155; implemented on `--target dotnet` and `--target jvm` by D185, where it is a handle over a `List[T]` (a primitive array for a scalar element on the JVM, D1523) copied at each logical copy, and on `--target native` by D186, where it is a packed reference-counted block copied on write) is a contiguous, runtime-length sequence of packed, unboxed elements that can be written in place. It is the type for bulk numeric and graphics data: vertex and pixel data, audio samples, data handed to C libraries or the GPU.

```
func tint(vs: inout buffer[Vertex], c: in Rgba8) {
  for i in 0 ..< vs.length {
    vs[i] = vs[i].copy(color = c)
  }
}
```

- **Element type.** `T` must satisfy the `Plain` marker. A type is `Plain` when its bit pattern is its whole meaning: the scalar primitives; distinct types over a `Plain` type without a range constraint; records with no `var` field whose fields are all `Plain` and which declare no `invariant:` (so a buffer element is a value, updated with `b[i] = b[i].copy(...)`; D157); `array[N, T]` of a `Plain` type; enums. Range subtypes and records with invariants are not `Plain`, because foreign code writes buffer memory without running construction checks; convert at the boundary with `tryFrom`. An opaque type is not `Plain` outside its defining package, because a byte view would expose its representation.
- **Value semantics, by copy-on-write.** Assigning a buffer, passing it as `in`, storing it in a field, or capturing it in a `spawn` or (a `val` binding of it) in a closure produces a logical copy: a write through one binding is never visible through another. A closure over a `var` buffer shares the binding itself, as for any `var` (§5.4). Storage is copied only when a write meets storage that is shared, so writing in place through the only reference costs no copy.
- **Copy hint (W0030).** A `var` initialised by copying another buffer place, directly followed by a `for`, `while` or `loop` whose body writes `name[i] = v` (or `op=`, also inside an `if` or nested block), is a warning: the first write copies the whole buffer. Write through the original binding, or construct the buffer directly (`filled`, `fromSlice`). Only the statement right after the `var` is examined.
- **Writes.** `b[i] = v` needs a writable place, as for arrays. An `in buffer[T]` parameter is read-only to the callee.
- **Indexing** is bounds-checked against the runtime length (`index 3 out of range for buffer of length 3`). Range-subtype elision, which needs a constant length, does not apply. The receiver is a variable, a field path or an element of one selected by a literal or variable, or `result` in an `ensures:` clause (T0174). `b.length` is the length; `for x in b` iterates the value the loop started with; any other member is T0113. A buffer element must be `Plain` (T0173). `Std.Buffer` provides `filled`, `fromSlice`, `view`, `toSlice`, `grow` and `truncate`. Passing a buffer to a function, returning it or storing it is O(1) on every target: the storage is shared until a write meets it, and that write copies it once (D226). Native shares by reference count and copies only while another reference exists. On dotnet and the JVM a buffer is a handle over its storage (on the JVM a buffer of a scalar element keeps that storage in a primitive array, as an `array[N, T]` does, so an element write allocates nothing, D1523); a copy marks both handles, and the mark is never cleared on the handle the copy was taken from, so the last holder of shared storage can copy once more than native would. A record's `.copy(...)` copies a buffer field it carries over.
- **Interop.** Buffer memory reaches C only through `withPointer` and `withMutPointer` (§11.6), in kernel files and `@unsafe_ffi` functions.

**Not yet implemented** on any target (docs/67 phase G2); the operation surface (`Std.Buffer`) is specified with the implementation.

### 2.8 Opaque types

```
opaque type AccountId
opaque type Account {
  balance: Cents
  invariant: balance >= 0
}
```

An `opaque` declaration in the type's package specifies its existence; the body is only visible inside the same package. Outside the package:

- Clients can declare values of the type, pass them around, store them.
- Clients cannot read fields, construct values directly, or pattern-match on representation. The type checker enforces this: cross-package direct construction is a compile error (**T0100**, `.copy` included, which constructs a value), and cross-package reading of a field or pattern-matching of the representation (a record or constructor pattern) is a compile error (**T0102**). Binding or wildcard match arms remain legal — the value is opaque but usable.
- Reflection cannot inspect the type's fields. The compiler emits the type with sealed metadata: no public properties, no exposed constructor, fields marked invisible to .NET reflection (uses `[CompilerGenerated]` + sealed attribute scheme — see `docs/09-msil-emission.md` §7.2).
- The proof system can reason about the type's invariants because they're declared in the spec.

Inside the package, the opaque type is an ordinary record. Authoring functions provide controlled construction and access.

On `--target native` an opaque type that wraps a raw OS or C handle can name the C function that releases it with `@nativeDtor("symbol")` after the type name (`opaque type Handle @nativeDtor("close_fd") { fd: Int }`, D283). When the last reference drops, the compiler-synthesised destructor calls `void symbol(<first field>)` with the value of the type's first field, then releases the ref-typed fields; a type with the annotation always has a destructor, whether or not it has ARC-managed fields. The symbol must be a C identifier, the type must not be generic, and the first field must hold a scalar or `NativePtr` value (**N0104** otherwise). The function receives the field as stored, so it must accept a NULL pointer if the field can be `nativeNullPtr()`. The annotation has no effect on `--target dotnet` and `--target jvm`, which release such resources through their own `Dispose`/`Close` contracts.

An opaque type may declare type parameters (`opaque type Opq[T] { v: T }`). On `--target dotnet` a generic opaque type is a generic class, like a generic record, with fields internal to the declaring assembly (#8187, D177). A generic function from a separately built package that is specialised in another package over such a type cannot read its fields, which is **T0167** at the access; call it through a non-generic function in the declaring package.

### 2.9 Projectable opaque types

```
opaque type User @projectable {
  id: UserId
  email: Email
  createdAt: Instant
  passwordHash: PasswordHash @hidden
  invariant: email.isVerified or createdAt > now() - days(7)
}
```

The `@projectable` annotation directs the compiler to generate a sibling `exposed record UserView` with:

- All non-`@hidden` fields, recursively projected if their types are also `@projectable`
- Opaque field types kept as opaque handles if not `@projectable`
- A projection function `User.toView(self): UserView`
- A reverse function `UserView.tryInto(self): Result[User, String]`, emitted when the type has no `@hidden` field and no nested projectable field; when the type declares `invariant:` clauses it first checks each one on the view's values without panicking and returns `Err("InvariantViolated: Pkg.User invariant <clause>")` (the construction checker's message, naming the first clause that fails), and otherwise rebuilds the value through the constructor (D761, D511). `ContractViolation` is not a type: the error is a `String`.

The view, `toView` and `tryInto` are ordinary declarations the compiler adds before the type check (D761): they are checked, documented and resolved like declarations written by hand. A generic opaque type is not projected, and a field projects to `<FieldType>View` when its type names another non-generic `@projectable` opaque type of the build: declared in the same package, or in another source package of the build and imported by name (`import P.Inner`, `import P.{Inner}`) or written qualified (`P.Inner`). The other package's `<Name>View` is imported for the view. A field of a wrapped type (`Option[Other]`) or of a type from a restored (binary) dependency keeps its written type.

Configurable surfaces:

```
@projectable(json, sql)            // only generate for these targets
@projectable(version = 2)          // versioned views: UserViewV2
```

Cycles in the projection graph require explicit `@projectionBoundary` markers — see `docs/03-decision-log.md` D026 for the resolved syntax.

### 2.10 Exposed records

```
exposed record TransferRequest @generate(Json) {
  fromId: Guid
  toId: Guid
  amountCents: Long
}
```

`exposed` types are flat, host-visible, and may be inspected by reflection. They compile to plain .NET `record class` types. They cannot have invariants beyond what the type system enforces structurally (no `invariant:` clause). They are intended for wire-level shapes — DTOs, log payloads, config records.

`@generate(Json)`, `@generate(Sql)`, `@generate(Proto)` invoke built-in source generators that emit serializers at compile time — `@generate(Json)` synthesises `toJson(self): String`, `fromJson(json: String): Result[TypeName, String]`, and `fromJsonElement(elem: JsonElement): Result[TypeName, String]`. `fromJson` parses its argument once and decodes through `fromJsonElement`; nested `@generate(Json)` records and slice elements are decoded from their child elements, so one `fromJson` call parses the body exactly once. A hand-written `fromJson` or `fromJsonElement` replaces the synthesised one, and a hand-written `fromJson` alone gets a synthesised `fromJsonElement` that forwards to it. No runtime serialization library is needed. Third-party generators are invoked with dotted names (`@generate(Pkg.Name)`): the generator is a `path = "..."` or `{ workspace = true }` dependency whose manifest declares `kind = "source-generator"`, which the compiler builds for dotnet and runs (`dotnet exec`) over each annotated type while compiling, on every target, or a registry or git dependency restored as a signed plugin artifact whose key `lyric.lock` pins (§13.12, D266); it is never linked or imported. A generator is a plugin implementing the `Lyric.GeneratorSdk.SourceGenerator` point, with the compiler as its host (§15.9, D207). Its diagnostics are the X-series (X0001–X0009, appendix B); see `docs/40-source-generators.md`, D075 and D150. The request a generator receives (D151) describes the annotated type's fields, cases, annotations (with each argument's source text), invariants (as source text, with their `@message`) and the same-file enum, distinct and alias declarations it names. A generator's own imports are appended to the `package` line, so the file's own line numbers are unchanged.

An `opaque` type cannot have an `exposed` field. An `exposed` type may hold an opaque field, but only as an opaque handle — the inner representation remains hidden.

### 2.11 Generics

Generics are monomorphized. Each instantiation produces a concrete type at compile time. Type parameters appear in brackets immediately after the declared name:

```
func identity[T](x: T): T = x

func unwrapOr[T, E](r: Result[T, E], default: T): T = ...

record Box[T] {
  value: T
}
```

(The legacy `generic[T] func identity(x: in T): T = x` form parses for back-compat. Prefer the bracket form in new code; mixed-mode `: in T` is also still legal but redundant.)

Inside a generic declaration a type parameter is a rigid type: `T` is equal only to itself, never to `Int`, `String` or another declaration's parameter, so `val n: Int = x` with `x: T` is a type error (**T0060**), and so is passing `x` to a parameter of a concrete type (**T0043**). At a call the callee's own parameters are replaced by what the arguments bind them to before the arguments are checked; a parameter no argument fixes stays open until the expected type or a later argument decides it. To pass a generic value across the host boundary (a `List[JObject]` or an extern parameter), hand it to an extern call, which accepts any value (D329, docs/70 section 5.1).

A call to a generic function whose type arguments neither its arguments nor its expected type fix (`isNone(None)`, `isOk(Ok(value = 7))`) is the error **T0224** ("cannot infer type argument(s) 'T' of 'isNone' from the call's arguments or its expected type; write 'isNone[...](...)' or give the call an expected type"; it was specialised at `Object` before D335). Write the type arguments (`isNone[Int](None)`) or give the call an expected type (`val x: Option[Int] = f()`). The rule is the same for a generic declared in the package itself, and it is judged when the enclosing function body has been checked: a type argument nothing has fixed by then is T0224 at the call that introduced it, whether or not the result mentions it (`val b = newBag()` never used again, or a bare `emptyBox()`, is T0224; "type annotations needed"). The fix is an annotation (`val b: Bag[Int] = newBag()`) or a written type argument (`newBag[Int]()`); a later use that fixes the type counts, such as the argument of a method call on the result (`emptyBox().orDefault(5)` fixes `T` to `Int`) (D1381). A function that is an `@externTarget` host boundary keeps its erased default (D335, docs/70 section 5.2). The checker reports it (D339); the monomorphiser keeps the same error as a backstop. A union-case construction whose type argument nothing fixes (`val r = Ok(value = 7)`) is the same error **T0224** ("cannot infer type argument(s) 'E' of 'Ok' from the construction's arguments or its expected type; give it an expected type (an annotated binding, a parameter or a declared result)"; D353 reported it as the warning W0038, an error since D381). A construction in a position that fixes its type is not judged: an annotated binding, a parameter, a field, a declared result, a branch of an `if`/`match`/`try` or a lambda body whose whole has such a type, a list or tuple element, and the branches of a `?` operand (D380).

Every value expression has a type or a diagnostic. An expression the checker cannot type and reports nothing for is the internal error **I0001** (D359, docs/70 section 5.3), which always stops the build; a callee or qualifier position is exempt, and the values the checker leaves unchecked on purpose (a host call's result, an erased generic value, an unsolved type argument that T0224 or a later use settles) carry a named kind rather than being reported. A member read through a package-qualified name that names nothing the file can see, such as `P.missing` in package `P` or a member of a package that is not imported, is the error **T0020**; a member read off a primitive, `String` or slice that names none of its built-in members is **T0113**. Every function body of a checked package then builds as typed IR and the IR is verified (docs/70 sections 6 and 12.2, D347): a body the compiler cannot build is the internal error **I0002**, reported at the node it has no case for, and an ill-formed node is **I0003**, reported at the function. Both always stop the build, before any backend runs; like I0001 they are never a mistake in the program.

Constraints expressed via `where`:

```
func sum[T](xs: slice[T]): T
  where T: Add + Default
{
  var total = T.default()
  for x in xs { total = total + x }
  return total
}
```

Inside the body, an operator on a type parameter is valid when the `where` clause bounds the parameter by the operator's marker: `+` by `Add`, `-` by `Sub`, `*` by `Mul`, `/` by `Div`, `%` by `Mod`, and `<`, `<=`, `>`, `>=` by `Compare`, along with the compound assignments `+=`, `-=`, `*=`, `/=`, `%=`. Both operands are the one type parameter (`a + 1` over `T` is **T0031**, or **T0033** for a comparison), the result of an arithmetic operator is that parameter and the result of a comparison is `Bool`. An operator without the bound is **T0030** (**T0033** for a comparison), as before. The operator means what it means at the type the call binds: the primitive's own operator for a scalar primitive (`Int`, `Long`, `UInt`, `Double`, ..., and `String` for `+`), and for a type that derives the marker (`type Cents = Long derives Add`, `@derive(Add) record Vec3 { ... }`, D155) the derived operator, including a range subtype's bounds check on the result. Each specialisation at such a type is type-checked again as the non-generic function it is, so the operator is lowered exactly as if it had been written at that type. A generic declared in another package is checked again in that package's scope with the caller's own types added to it (D286), so an operator on a type parameter bound to a distinct or record type the caller declares is lowered for that type; a caller type that has the same name as a type of the generic's package is hidden by it, and its specialisation fails to check (**M0007**). `T.default()` under `where T: Default` is the zero value of the type argument: a scalar primitive's (`0`, `0.0`, `false`, `""`, ...), a distinct type's `X.from(<zero of the underlying type>)`, and a non-generic record's constructor with each field at its declared default or its own zero (#8531). A type argument that is a generic or recursive record, or a record with a field of a collection or option type, has no such zero and leaves the call as `X.default()`.

Constraints may be user-defined interfaces or built-in trait-like markers. The closed set of built-in markers is `Equals`, `Compare`, `Hash`, `Default`, `Add`, `Sub`, `Mul`, `Div`, `Mod` (see decision log D034, narrowed by D-progress-807: D034 also speced a structural `Copyable` marker asserting a type lowers to a CLR value type, but it was never implemented in the self-hosted checker or monomorphizer — a genuine implementation needs the MSIL backend's own per-type struct-vs-class lowering decision, which is not information the front end has, so `Copyable` is dropped from the practically-usable marker vocabulary until that information is exposed to it). All nine are also valid in `derives` clauses. A tenth marker, `Plain` (D155), is computed by the compiler from a type's structure and is valid only in `where` clauses, never in `derives`: see §2.7. `Plain` is implemented in the type checker: a `where T: Plain` bound is checked at each call, and a violation (T0108) names the part of the type that defeats it; `@derive(Plain)` is T0172. The `buffer[T]` type that consumes it is not yet implemented (docs/67 phase G2). A primitive type satisfies every marker its value supports structurally (e.g. `Int` satisfies `Add`/`Compare`/`Equals`/`Hash`/`Default`; `String` satisfies `Add` via concatenation plus `Compare`/`Equals`/`Hash`/`Default`) without an explicit `derives` clause — primitives have no `derives` list to opt into. Where the language requires a `Bool` (an `if`, `while` or match-guard condition, an operand of `and`/`or`/`not`, a contract clause, a quantifier's `where` guard or body), a value whose type is a bare type parameter is rejected (T0066, T0034, T0132): a `T` is not `Bool` for every instantiation (#8332). A field declared as the record's own type parameter and read through an instance at the enclosing generic's type parameter (`b.v` for `b: Box[T]`) has that type parameter as its type, so it is rigid like any other `T` value: passing it to an `inout Int` parameter or binding it as an `Int` is a type error, and a member read on it is T0197 (#8018, #8449). Inside a generic body a type parameter is rigid: a value of type `T` is only a `T` (it is not accepted where an `Int`, a `String` or a `List[Int]` is expected, `T0043`/`T0060`/`T0065`), and reading a member of it (`x.zork`) is **T0197**, because a type parameter has no fields; only the methods its bounds promise can be called on it. Iterating a value whose type is a type parameter (`for x in a` with `a: T`) is **T0230**, because no bound promises iteration: take `slice[T]` or `array[N, T]` (D682). Calling a method no bound promises (`x.zork()`, or `b.v.zork()` under `where T: Named`) is T0197 too; the names every value has (`toString`, `equals`, `hash`, `compare`, `show`, `toJson`) and a plain function of that name that binds by UFCS stay accepted, and so does any call on a type parameter of the enclosing record or `impl` (#8018). This is not yet checked for a plain read of a field declared as the record's own type parameter (`val n: Int = b.value` over a `Box[T]` is accepted; only a member read of it, `b.value.zork`, is T0197, #8018).

A method may declare its own `where` clause (`func greet[U](self: in Self, who: in U): String where U: Named`), in a record, protected type, interface or `impl`. Its bounds are in scope in the method body and are checked at each call, through the type or through the interface, as a function's are (D1725). An `impl` method that writes no `where` clause takes the bounds of the interface method it implements, matched to its type parameters by position. An `impl` method may not add a bound the interface method does not declare (**T0281**), because a caller through the interface could not meet it. An interface's own `where` clause is in scope, with the method's, in the contracts and default body of each of its methods (#10707), and is checked where it is declared (T0050, T0051). The bounds of the enclosing record's or `impl`'s own type parameters are not yet in scope in a method body.

A constraint may name an interface bare (`where T: Logger`, visible under the file's imports, §9.2) or by its package (`where T: Std.Log.Logger`, or `where T: Log.Logger` through `import Std.Log as Log`). The compiler records each interface constraint by its declaring package, so a call site checks it against that interface whatever the caller imports.

An unrecognised or unresolvable constraint name in a `where` clause is diagnosed at two independent points, for two different reasons, and both normally fire together for the same mistake. **T0051** (error) fires exactly once, at the `where` clause's own declaration site, whenever the name is neither a known marker nor a visible interface — this rejects a malformed constraint outright, at the point of authorship, regardless of whether the generic function is ever called. **T0111** (warning) fires separately, once at *each* call site that instantiates the generic against concrete type arguments, whenever that same name still cannot be resolved; the bound is treated as satisfied there rather than raising a second hard error, since a call against an already-malformed declaration should not additionally fail every call site too. In practice, calling a generic function whose `where` clause names an unknown constraint produces one T0051 (the malformed declaration) plus one T0111 per call site (each place that meaningless bound was silently waived rather than enforced) — not a single diagnostic chosen between the two severities.

Type arguments in instantiations (e.g. `Box[Int]`) must be type expressions. Writing a value expression where a type argument is expected is a compile error (**T0109**). Generic record and union constructors infer their type arguments from the supplied field values when every type parameter appears in at least one field (named arguments may be given in any order); `Pair(first = 1, second = "x")` types as `Pair[Int, String]` with no annotation. A field value that leaves a type parameter open does not hide what another field fixes, whatever the field order and whether the arguments are named or positional: `Holder(value = None, fallback = 5)` for `record Holder[T] { value: Option[T]; fallback: T }` is a `Holder[Int]`, and so is `Holder(None, 5)` (#7844). Such a value is built at its field's type on every target, with or without a type around the construction (`val h = Holder(value = None, fallback = 5)`). When one or more type parameters cannot be inferred — a phantom parameter that appears in no field, or an uninferable argument shape — the constructor call is a compile error (**T0110**) naming the unresolved parameter(s); give the binding or parameter its type so the constructor adopts it (`val t: Tagged[Int, Meters] = Tagged(value = 1)`). A constructor is never written with type arguments of its own: `Tagged[Int, Meters](value = 1)` is **T0208**, because the index form `name[T]` applies explicit type arguments only to a generic *function* (`id[Long](5)`). A missing required field is reported as a missing-field error (**T0105**), not T0110. **T0105** applies equally to a non-generic record/opaque constructor: omitting a required (no-default) field from an all-named-args construction (e.g. `Point(x = 1)` for `record Point { x: Int; y: Int }`) is a T0105 compile error, not a silent success (#6739). **T0105** also applies to a named-field union case construction: omitting a required named field from an all-named-args union-case construction (e.g. `ExecFailed(sql = "…")` for `case ExecFailed(sql: String, message: String)`) is a T0105 compile error (#7119). A union case field never has a default value, and a case's positional (unnamed) fields are exempt from this check the same way a mixed positional/named record construction is (#6739) — they can only be supplied positionally, so any positional argument in the call skips the check entirely.

A generic function's type arguments are inferred from its arguments, and an argument that leaves a type parameter open does not hide what a later one fixes (`pick(None, 5)` with `pick[T](a: in Option[T], b: in T): T` is an `Int`, #7844), including a lambda argument's checked type: `applyT({ -> v })` with `applyT[T](f: in () -> T): T` binds `T` to the type of `v` whatever `v` is (an unannotated module `val`, a field, a call) and whatever shape the lambda body ends in (an `if`, a `match`, a block), on every target (#7865). When two arguments pin the same type parameter to different numeric types and the narrower one is passed to a bare `T` parameter, `T` takes the wider type and that argument widens like any numeric argument: `collect(errs, r, 0)` with `r: Result[Long, E]` and `fallback: T` infers `T = Long` (D-progress-969). An unsuffixed integer literal, negated or not, adopts the integer type of the other operand of a comparison or arithmetic operator (`someLong == -1`).

A union or enum value is constructed through one of its **cases**
(`OpenFailed(message = …)`), never through the union/enum **type name**
itself: a union type has no constructor of its own. Calling the type name as
if it were a constructor (`DbError(message = …)` where `DbError` is a `union`)
is a compile error (**T0125**) that names the constructible cases. This is
reported at type-check time — the mistake is caught early with a clear
message rather than degrading to an unresolved-callee failure at code
generation (D-progress-875).

**Covariant type arguments (D211, #7774).** A value of a generic type whose type argument is a concrete type that implements an interface is accepted wherever the same generic type over that interface is declared: `Result[English, String]` for a `Result[Greeter, String]`, `List[Result[English, String]]` for a `List[Result[Greeter, String]]`, `Option[Tree[English]]` for an `Option[Tree[Greeter]]`. The places are a `return`, a function's tail expression, an argument (a parameter, a constructor or union-case field, a call through a function value), an annotated `val`/`var`/`let` binding, and an assignment. The value is *converted* into the declared instantiation where it flows in (`Result[English, E]` and `Result[Greeter, E]` are different types at run time on dotnet and native, so the caller's `match` would otherwise find none of the declared type's cases; the JVM, which erases type arguments, shares the value and converts nothing). The conversion rebuilds the value case by case and field by field, and a nested generic argument is converted the same way, so every generic type on the path must be one that can be rebuilt: a union (`Option`, `Result`, your own), a record with no `var` field, or the stdlib `List`. A `List` is copied, so a write through one is not seen through the other; a `Map`, a `Set`, a record with a `var` field, an opaque type or a protected type is invariant in its type arguments, and a value of one is not accepted where another instantiation is declared (**T0043**, **T0060**, **T0065**, **T0070**, **T0104** at the place). A value that already has the declared type is not converted. A flow inside a generic function between types that mention its type parameters is accepted but not converted (the instantiation is not known until the function is specialised).

Value generics:

```
generic[T, N: Nat] record FixedVec {
  data: array[N, T]
}
```

Functions of one name in a package may be overloaded when at least one is generic and their signatures differ (`two[T](x: in T)` and `two[T](x: in T, y: in T)`). A call binds to the declaration the arguments fit: of those it fits and whose parameter types the known argument types do not contradict, the one that leaves the fewest parameters to their defaults. Each overload is specialised under its own name, on every target (#8461).

A record method may declare type parameters of its own (`func wrap[U](self: in Box[T], x: in U): List[U]`), beside the record's. They are erased in the method's body, so a parameter passed by reference (`out` or `inout`) whose type mentions one is **T0214**: take the value with `in` and return the result, or declare the function outside the record, where it is specialised per type argument (#8241).

A call under explicit type arguments (`firstOf[Int](xs, 1)`) is checked against the signature those arguments instantiate: a wrong argument count is **T0042** and an argument that does not fit its instantiated parameter is **T0043**, as for a call without them. A package-qualified callee (`Core.unwrapOr[Int](o, 5)`) takes explicit type arguments on every target (#8282). Explicit type arguments on a record method (`s.pick[Int](4)`) are not yet supported.

Package generics (Ada-style parameterization of whole modules) are deferred to v2.

### 2.12 Interfaces

```
interface Repository[T, Id] {
  async func findById(id: in Id): T?
  async func save(entity: in T): Unit
}

@stubbable
interface Clock {
  func now(): Instant
}
```

Implementations declared with `impl`:

```
impl Repository[User, UserId] for PostgresUserRepository {
  async func findById(id: in UserId): User? {
    // ...
  }
  async func save(entity: in User): Unit {
    // ...
  }
}
```

**`Self` in a field (T0282).** A record, union case, opaque or protected field cannot have a type that names `Self`, at any depth: a field is not a method signature, so it names its type (`kids: slice[Tree]`).

**`Self` in an interface method.** A bare `Self` (a parameter, a result, or the receiver) is the implementing type in an impl and the interface through an interface value. `Self` nested in a type argument of a parameter or result, at any depth (`List[Self]`, `Map[String, Self]`, `Option[Self]`, a function type or a tuple over `Self`), is rejected on every target (**T0236**, D1488): through an interface value the result would be a mutable collection of the interface, while an impl returns a collection of its own type, so no one type describes it in the slot and in every impl. It is reported once, at the interface method, whatever the impls are. Name the interface or the implementing type instead.

**Where an `impl` may be declared (the orphan rule, D1657).** `impl I for T` must be declared in the package that declares the interface `I` or in the package that declares the type `T`; for a generic target, `T`'s head type (`Box` in `impl[T] I for Box[T]`). Any other `impl` is **T0266** on every target, so two packages can never give the same interface to the same type. A built-in type (a primitive, `String` included, a slice, an array, a tuple, a function type or a nullable, also named through an `alias`) cannot be the target of an `impl` in any package: it is **T0268** (D1661). Declare a record that holds the value and implement the interface for it (an `impl` for a distinct type does not build yet, #10509). The rule does not cover an interface or a target type that comes from `extern type` or `import extern` (docs/51), and a protected type keeps its stricter rule (§7.5, **T0136**). 

**An `impl` of a local interface for another package's type.** `--target native` adds the interface to the value as it does for any `impl`. The other two targets cannot add an interface to a class another package compiled, so a value converted to the interface (an argument, a result, a binding, a field, a list element) is wrapped in an adapter that holds it (D1658). Everything else behaves as for an `impl` beside the type: a method called on a value of the type is a static call that allocates nothing, `case x is T` on an interface value gives back the wrapped value, `==` on two interface values compares the wrapped values (§2.12), and default methods, generic interfaces and `Self` work. Such an `impl` cannot give a method a name the target type already uses (a method in its body or a `func T.m` of its package): **T0267**. A generic target (`impl[T] I for Box[T]` where `Box` is another package's) works on every target (a direct method call on such a value from a third package does not yet build, as for any generic `impl`, #10484).

**Impl-block generics and generic interface methods** are supported:

- An impl block can carry its own type parameters with `impl[T] Iface for Target[T] { … }`.
  The type parameters correspond to the target record's own class-level GTPBs:
  the impl applies to every instantiation of `Target`, and inside its methods
  `T` means exactly what it means in a method declared in `Target`'s own body —
  in signatures, in body type annotations (including inside closures and
  tuple patterns), and through `Self`, which is `Target[T]` (#7704). The
  target's type arguments must therefore be the impl's own type parameters,
  each named once, and every impl type parameter must appear among them
  (`impl[K, V] I for Pair[V, K]` is fine); an impl for one instantiation
  (`impl I for Box[Int]`), a repeated parameter (`impl[T] I for Two[T, T]`) or
  an impl parameter the target never names is **T0145**.
- The target of an impl may be a union: `impl Named for Shape { … }` makes every case of `Shape` a `Named`, so a
  value of any case flows into a `Named` parameter, and a default method of the interface is inherited by the
  union. `impl[T] Holder[T] for Wrap[T]` over a generic union works the same way at each instantiation on
  `--target dotnet` and `--target jvm`, where the methods live on the union's base type (an abstract base class, a
  sealed interface with default methods; D867). `--target native` lays out an impl for a non-generic union (the union
  stays a heap object, its vtable is built like a record's; D868); an impl for a generic union (`impl[T] Holder[T] for Wrap[T]`) is laid out per instance of the union there as well (D891)
  (#9470).
- An interface or impl method can be generic with the bare-bracket form
  `func name[U](x: in U): U`.  This makes the CLR method itself generic;
  call sites emit `MakeGenericMethod` with type arguments inferred from
  the argument expressions.
- Both forms may be combined:
  `impl[T] Transformer for Container[T] { func transform[U](x: in U): U = x }`.

The head of an `impl I for T` must name an interface: an unknown name is **T0010** (**T0014** when qualified) and a type that is not an interface is **T0273** (D1684); a host type is checked against the platform's metadata (§11.1).

A generic interface (`interface Holder[T]`) can be declared and implemented: `impl Holder[Int] for IntBox` is checked against it with the interface's type parameters replaced by the impl's arguments (an argument count that differs is **T0216**), and `impl[T] Holder[T] for Box[T]` implements it for every instantiation of a generic record. An impl method may rename the interface method's own type parameters. A value of type `Holder[Int]` is called like any interface value (`h.get()`, `h.put(3)`); a default method of the interface is inherited by an impl that omits it, with the interface's parameters replaced by the impl's arguments. This holds for an interface declared in another package too: its default method is called on the concrete implementor (`IntBox(v = 1).twice(9)`) or through the interface type, on `--target dotnet` and `--target jvm` (#9441, D862). On `--target dotnet` the interface is a generic CLR interface (reified); on `--target jvm` it is erased to `Object` with synthetic bridge methods where an impl method's descriptor is narrower. `--target native` lays out the interface per instantiation (`Holder[Int]`, `Pair[Int, String]`) for an impl on a concrete type, with interface-typed parameters, fields and bindings, calls through the interface and calls on the concrete record; an impl for a generic record or a generic union (`impl[T] Holder[T] for Box[T]`, `impl[T] Holder[T] for Wrap[T]`) is laid out per instance of the target, while an impl whose target is not a generic record or union applied to the impl's own parameters, or whose interface argument has no native layout, is **N0105**; an impl that omits a default method of an interface declared in another package inherits it on every target (#9451): dotnet and the JVM dispatch to the interface's own default method, and native runs the default's body from a function of the declaring package. Only a default native cannot lift that way (one with a `Self` in a parameter or result, an `async` default, or an `out`/`inout` parameter) is **N0106** there. A type parameter bounded by a generic interface (`where T: Holder[Int]`) is **T0233**; take the interface as the parameter's type instead. A method-level generic interface method (`func id[U](self: in Self, x: in U): U`) runs on `--target dotnet` and `--target jvm` at any instantiation of `U`, a value type included (#9533, D950), and a result that is a container of `U` (`Option[U]`, `List[U]`) is the caller's own instantiation (a list returned by the method is the list the method built or was given): on `--target dotnet` the method is a generic CLR method (D1676); `--target native` reports **N0007** for it.

Async state-machine lowering for generic impl methods (Phase B SM) is deferred;
generic async impl methods fall back to the `Task.FromResult` path.

Interfaces support default methods. Interfaces may be stable or `@stubbable` (generates a stub builder for tests; see §10). A `@stubbable` interface gets a `<Name>Stub` record and `impl` covering every method, `async` ones included (an `async` method's stub is an `async` function returning its `_value` field).

Multiple inheritance of interfaces is permitted; diamond conflicts are resolved by requiring explicit override.

A default method's body is type-checked once, where the interface is declared, whether or not any `impl` inherits it (an unknown name is **T0020**, a mismatched value **T0060**/**T0070**, as in any function); an `impl` that inherits it is checked again against its own target. A default method's `Self` is the interface itself, which owns no fields, so a default method body may only reference other interface members (`self.<member>()` or bare `<member>()`) — field access (`self.<field>` or `<otherSelfTypedParam>.<field>`) is rejected at compile time (**T0118**) on both targets; a body that needs a field must be overridden in the implementing `impl` block, where `Self` narrows to the concrete target type. The same rejection reaches through a chain of calls to other `Self`-returning interface members (`self.withX().field`, of arbitrary chain depth) and through a parenthesized receiver (`(other).field`), and correctly ignores a local binding that shadows a `Self`-typed parameter name inside a nested block — the shadow is block-scoped, so field access through the same name is rejected again once the shadowing block exits.

**An interface method that takes `Self` by reference cannot be called through the interface with an argument of another type (T0232, D751).** A parameter declared `out` or `inout` whose type mentions `Self` is written back by the callee, which can store only its own implementing type. Into a variable of the interface type that is sound, so `var o: Absorber = ...; a.absorb(o)` through `a: Absorber` is accepted; into a variable of one implementer's type it is not, because the value written back could be another implementer's. `val a: Absorber = Box(n = 3); var other = Box(n = 7); a.absorb(other)` with `func absorb(self: in Self, other: inout Self): Int` is therefore rejected: pass an `Absorber` variable, or call the method on a value of the concrete type (`val a: Box = Box(n = 3)`). `in` parameters of `Self` (`func merged(self: in Self, other: in Self): Self`) stay callable through the interface, the argument being upcast.

**An `impl` method may spell the target type where the interface says `Self`** (`func takeFrom(self: in Box, other: in Box): Int` implementing `func takeFrom(self: in Self, other: in Self): Int`), in a parameter of any mode and in the return position, on `--target dotnet` (#8313) and `--target jvm` (#8426) as on native. The interface slot erases `Self` to `object` / `Object`; dotnet encodes the impl method with the slot's erased signature and narrows the parameter in the prologue, and the JVM keeps the impl's own narrowed descriptor and emits a synthetic bridge method with the slot's descriptor that casts and forwards, so a call through an interface-typed value finds an implementation.

**`impl`-block method bodies are type-checked.** Once `Self` narrows to a concrete target (an `impl Iface for Target { }` block, above), the method BODY — not just its parameter/return types — is fully type-checked like an ordinary function (D-progress-774, #6487): `self` resolves to `Target`, so `self.field` and a bare `field` reference (the same implicit-`self` fallback protected types get, #6173) both resolve against `Target`'s declared fields, substituted through the impl's own generic parameters when the impl and/or its target are generic. A bare name resolves as in a protected member: a parameter or a local, pattern or lambda binding of a field's name shadows the field for its own scope, a bare `match`-arm pattern that names a union or enum case is that case and binds nothing (a `val`, `for` or destructuring pattern always binds its names), and the field in turn shadows a module-level `val` of the same name (#8264). An interface default method an `impl` inherits without overriding, and the interface's own `requires:`/`ensures:` clauses an `impl` method inherits, were written against the interface, which has no fields: a bare name in them never means one of `Target`'s fields, on every target. An unknown name in either spelling is **T0020**, a write-type mismatch is **T0063**, and an ill-typed trailing expression is **T0070** — with `Self` substituted to `Target` first when the declared return type is literally `Self` (the `Cloneable`-style `func dup(self: in Self): Self` shape), so a well-typed `Self`-returning body is never a false-positive T0070. A bare call to another method of the SAME impl (`dup()` with no receiver, #1722/#6435) also dispatches on the implicit `self` — and when a free function of the same bare name is also visible at the call site, the sibling method wins, identically on both targets (#6489; a qualified call `Pkg.f()` always resolves the free function). This is distinct from — and does not interact with — the default-method `Self` restriction above: an `impl` method's `self` is always the concrete target, never the bare interface.

**`impl` for a protected type.** When the target is a `protected type`, the impl's methods run under the type's instance lock like its own `entry` members; see §7.5 for the rules and the T0135/T0136 restrictions (#7457).

**A method name reachable directly on a non-protected impl target must be unambiguous.** An `impl` method may not share its name with the target's own record-body (D037) method, nor with a method of another `impl` for the same target (a second interface declaring a same-named method) — both are **T0139** (#7626/#7627). No backend can compile either shape: MSIL and JVM both fail codegen with a duplicate-member error, and `--target native` has no way to pick a winner consistently with the other two. This mirrors the protected-type restriction above (T0136), generalized to records, exposed records, unions, and opaque types; rename the impl method, the record's own method, or one of the two interface methods to disambiguate.

## 3. Visibility

### 3.1 Visibility tiers

Three visibility tiers are recognised:

| Modifier | Cross-project surface | Cross-package surface inside the project | Package-internal |
|---|---|---|---|
| `pub` | Visible | Visible | Visible |
| `internal` | Hidden | Visible | Visible |
| (unmarked) | Hidden | Hidden | Visible |

By default, declarations are package-private (visible only within the same package). The `pub` keyword exposes a declaration as part of the package's external contract; the `internal` keyword (Phase 5 §M5.1 stage 2c addition) exposes it across packages within the same project but hides it from external consumers.

Visibility is enforced at use sites: referencing a package-private declaration (no modifier) from another package is a compile error (**T0097**). This includes naming a package-private type as the receiver of a dotted type-associated-function call (`Widget.create(...)` or `Pkg.Widget.create(...)`, docs/49) from another package — T0097 whether or not the file imports the declaring package, since an import cannot make the type nameable (#7499). The same holds for a package-private type named in TYPE POSITION (`val w: Pkg.Widget`) and for a package-private union or enum's case named in a PATTERN head, qualified (`case Pkg.Kind.A -> ...`) or bare (`case A -> ...`) — T0097 there too, regardless of import (#7548, #7591). A bare pattern head matched against a value of a private type (one reached through a package-private function, say) is T0097 just as a qualified head is. A `pub func Widget.create(...)` on a package-private `Widget` is not itself an error at its declaration: its reach is capped by its receiver type's visibility, as is a method declared in a type's body.

**Exported signatures name only exported types (T0212, D280).** A `pub` or `internal` declaration may not name, in what it exposes, a type of its own package that is less visible than itself: a `pub` function's parameter and return types, a `pub` record's or exposed record's fields, a `pub` union's case payloads, a `pub` interface's method signatures, a `pub` distinct type's underlying type, a `pub` alias's target, and a `pub val`'s or `pub const`'s annotated type, including inside generic arguments, tuples, slices, arrays, nullable and function types (`View[NoMsg]`). The rule is checked against the declaration's *effective* visibility: a method in a type's body, and a dot-named `func T.m`, reach no further than `T`, so a `pub func Widget.create(): Widget` on a package-private `Widget` is accepted. An `internal` signature may name `internal` and `pub` types; a `pub` one only `pub` types. An opaque type's fields and a protected type's state are its own representation and are not checked. The diagnostic names the type and suggests marking it, or narrowing the declaration. Without the rule a package compiled, and every consumer of the built library then failed to load a signature naming a type its interface does not carry (#7214). `pub` and `internal` declarations are both referenceable across packages within a project; the cross-*project* hiding of `internal` is enforced by the publish/restore layer, which only includes `pub` declarations in a package's external contract. An alias is transparent, so a signature that names a less visible alias is judged by what the alias stands for: `pub func f(): Count` is accepted for a private `alias Count = Int` and rejected for a private alias of a private record (D1650). Extern types / extern packages (FFI host-binding declarations, e.g. the `List`/`Map` aliases) are not subject to these tiers — their cross-package use is governed by the kernel-boundary convention. The standard library is one project: a package loaded from the standard library's root sees the `internal` items of the other stdlib packages (the TLS kernels call `Std.Tls`'s `internal` handle accessors), while every other package, whatever its name, sees only a stdlib package's `pub` items (D432).

**Cross-package bare-name ambiguity (#6287):** when a bare (unqualified) name — a function, `val`/`const`, or union/enum case constructor — is declared by two or more packages imported at the same use site, referencing it unqualified is a compile error (**T0123**), rather than silently resolving to whichever package happened to register the name last. The fix is to qualify the reference with its declaring package (`Pkg.name`) or, for a pattern match against a scrutinee of known type, the compiler already resolves the case against the scrutinee's own union/enum without needing qualification. A local declaration that shadows the ambiguous import (a same-named `val`/parameter/function in the current scope) takes priority and is never flagged, in call position as well as in a plain reference: a module-level `val` or `const` of function type hides an imported function of the same name in a bare call (#8350); a name reachable through only one of the imports (no actual collision), or reachable only transitively through another package's own imports (the kernel/host re-export idiom), is likewise not ambiguous. Only names visible under the file's imports (§9.2) are candidates: a name from a package the file does not import, or reaches only through an alias or an unlisted selective import, is not a candidate and so cannot make a reference ambiguous. A method call whose receiver's type has no function of that name taking the call's arguments, and which two or more packages extend with one at the nearest import level, is **T0123** in the same way (§5.1, #8219).

**A package's own declaration shadows an import (W0037, D350, docs/70 §4.3).** A declaration of the package (any file) is found before a name a file imports, so a package-local `func twice` hides an imported `twice`, a `record Box` an imported `Box` and a module `val` an imported one, and every use of the name in a file that imports the other binds to the local one. That is the rule, not an error, but it is silent in the use sites, so the declaration is a warning, **W0037**, naming the imported package and the import: `'twice' declared here shadows the function 'twice' this package imports from 'Lib' (import Lib)`. One warning per declaration name; only a function, type or module value against the same kind, imported whole (directly, not through another package's `pub use`) or listed selectively, is compared; the prelude (`Option`, `Result`) and members and cases are not. To keep the import's meaning, rename the local declaration or import the name under an alias.

**An enum case no visible package declares (T0222, D312, D1475):** a bare enum case (`Error`, no `Enum.` prefix) with no expected enum type names the enum of the package the reference sits in, else the enum of a package the file imports (§9.2). When two or more enums in the program declare the case and none of them is the current package's, an imported package's, or the expected type's, no declaration can be chosen (registration order differs between a program and its built dependencies), so the reference is **T0222** on every target, reported by the type checker and naming every declaring enum. Qualify the case (`Sev.Error`) or import the package that declares the enum you mean. A case only one enum declares is never ambiguous (an invisible one is T0020).

A public function that exposes an **imported nested** host extern type (a CLR FQN containing `+`, e.g. `System.Text.Json.JsonElement+ArrayEnumerator`) in its signature emits a warning (**W0006**): these are host implementation-detail structs whose FFI boundary is meant to stay in the `_kernel/` layer. A kernel file that *declares* the extern type locally is exempt; the fix for a consumer is to wrap the host type in an opaque Lyric type (as `Std.Json` does with `JsonArrayCursor` / `JsonObjectCursor`). Top-level domain extern types (e.g. `JsonElement` itself) are deliberately re-exposable and are not flagged.

Because the check above is enforced at use sites, `lyric lint` (§13.8) flags the declaration-time symptom directly: **L007** warns when a `pub`/`internal` item's signature — a receiver, parameter, return type, `pub`/`internal` record or exposed-record field, union case payload, interface method signature, or `pub val` type, including through a generic argument or a transparent `alias` — names a package-private (unmarked) type declared in the same package (project mode sees every file of the package; single-file mode only that file). The item compiles at its declaration either way; L007 exists so the author sees the "unusable from another package" problem before a consumer hits T0097.

```
pub type AccountId = Long range 0 ..= MAX_ACCOUNT_ID
pub func openAccount(owner: in CustomerId): AccountId

internal func projectVisible(x: in Int): Int   // visible to other
                                                // packages in this project,
                                                // hidden from consumers

func packagePrivate(x: in Int): Int             // package-private
```

For records:

```
pub record Customer {
  pub id: CustomerId          // visible field
  pub email: Email
  internal billingId: Long    // cross-package within project
  internalNotes: String       // package-private field
}
```

A `pub` record may have non-`pub` fields, but constructing the record from outside the package requires every field to be `pub`. Outside callers use a constructor function the package provides.

For opaque types, `pub opaque type T` exposes the type's existence but not its representation. The fields inside `opaque type T { ... }` are always invisible to clients, regardless of `pub`/`internal` markers.

`internal` symbols are not part of the public surface of a published package (per §3.3): downstream consumers see only the `pub` surface. Internal-to-internal references resolve through the in-process symbol table when the project is built as a single DLL (per `docs/20-project-as-dll.md`); the tier is principally useful when paired with `output = "single"` mode.

### 3.2 Test-module access

Modules annotated `@test_module` may access non-`pub` declarations of the package they test:

```
@test_module
package Account

test "internal helper handles edge case" {
  expect(internalHelper(0) == 0)
}
```

This is the only mechanism for crossing the visibility boundary. Test modules have no access to opaque types' representations from packages they don't test (the boundary is per-package).

The mechanism is a merge: `lyric test` compiles a `@test_module` that declares the same package as a `[project.packages]` entry as one more file of that package (the files of a multi-file package included), so its tests are in the package and see everything in it. A `@test_module` of any other package name is a separate package and sees only `pub` items. See `docs/24-test-runner-plan.md` §4 and D245.

### 3.3 Contract metadata emission

A built library carries, inside its assembly or JAR (and beside the objects of a native build), one package interface per package: the checked public surface as binary data (signatures, contracts, generic parameters, default values, projection types), which `lyric interface dump` prints. It is stored as a `Lyric.Interface.<Pkg>` resource of the assembly, or a `META-INF/lyric/<Pkg>.lyri` entry of the JAR.

A downstream build reads only the interfaces (a library with none, or an older format, is I0014; §15.3). Body changes that don't affect the public surface leave the interface unchanged.

**What a specialised generic may call.** A generic function's body is compiled into each package that calls it, so every function the body calls must be reachable from the calling package: `pub` in the package that declares the generic, or in a package that one imports. The private *generic* helpers a `pub` generic reaches (directly or through other helpers) are the exception: they travel with it on every target, under package-unique names, including through the package interface of a built dependency (D215, #8427). The private *non-generic* helpers it reaches travel the same way when a copy is the same function (D273, #8427): the helper has a body, no contract clause or default argument, no annotation but `@pure` and `@io`, a name no other function of the package shares, and mentions no private module-level `val` or `const`, no private type and no case of a private union or enum. The copy is specialised once into each calling package, so it is not `pub` API and a library's private `scale` cannot collide with another's. A helper that fails any of these (one that reads module state would be duplicated per consumer) resolves on `--target native` only (the whole program is one module there); the JVM and .NET backends reject the call with **T0123** naming the helper (#8546); a restored (JAR) generic cannot be called on the JVM at all (#8089), so the JVM copy applies to source dependencies. Aspects are not applied to a copy. Code that must build on every target makes each such function a `pub` generic calls `pub`.

A generic function's contract entry also carries its body, so a consumer can specialise it. The body is recorded after the compiler's own desugaring, as Lyric text, and a consumer reads a package's metadata back as synthesised Lyric source. That source carries the file-level annotation `@contract_source`, under which an arrow-less brace expression `{ s1; s2 }` is a block expression rather than the zero-parameter lambda it is in hand-written source (a desugared body may contain block expressions, and synthesised lambdas are always written with their arrow). `@contract_source` is reserved for this synthesised source; it is not meant for hand-written files (#7755).

### 3.4 Optional split-file mode

Projects may opt into split-file authoring at the project level (in `lyric.toml`):

```toml
[project]
file_layout = "split"   # default: "unified"
```

In split mode, packages are authored as `<package>.lspec` (containing `pub` declarations only) and `<package>.lbody` (containing implementations). Semantics are identical to unified files; the split is purely an authoring choice for teams that want Ada-style discipline.

### 3.5 Build kind — `[build]`

**Recording proofs (`prove`).** `[build] prove = true`, or `lyric build --prove` on a project build, proves each of the project's own packages as `lyric prove` does, for the build's target and features, before it builds them, and records in each package's interface (docs/70 §10.3, D1187) which functions are `Proven`: every goal of the function's own proof discharged, and every callee whose `ensures:` it assumes is itself Proven (at the same verifier version) or `@axiom`. A refuted or undecided obligation fails the build with the diagnostics `lyric prove` prints. `--prove` needs z3 or cvc5 (`F0056` when neither is found) and a project build (`F0057` on a single file). A `@proof_required` consumer assumes an imported function's `ensures:` only when the function is Proven by the verifier version the consumer's compiler has, or is `@axiom` (D1188, D1216); a library built without `--prove` gives it nothing to assume. `lyric prove` alone reports and writes no artifact.

A project's `lyric.toml` may declare an output kind that controls what artifact `lyric build` produces on the **.NET** target:

```toml
[build]
kind = "exe"   # default: "lib"
```

| `kind` | Artifact | Runs as | Runtime needed? |
|---|---|---|---|
| `"lib"` | managed `<name>.dll` + `<name>.runtimeconfig.json` | `dotnet exec <name>.dll` | .NET runtime |
| `"exe"` | the above **plus** a native apphost launcher `<name>` (`<name>.exe` on Windows) | `./<name>` directly | .NET runtime (framework-dependent) |
| `"bundle"` | self-contained launcher with the runtime bundled | `./<name>` | none — *planned, not yet emitted; see `shape = "standalone"` below* |
| ~~`"aot"`~~ | **removed** — use `[build] shape = "aot"` (§13.1); declaring it is `F0042` | — | — |

The packaging axis is `[build] shape`, not `kind`:

| `shape` | Artifact | Runs as | Runtime needed? |
|---|---|---|---|
| `"portable"` *(default)* | whatever `kind` selects | per `kind` | .NET runtime |
| `"standalone"` | runtime bundled, still JIT (.NET) or interpreted (JVM), written as a directory | `./<name>/<name>` | none — Linux hosts (.NET), Linux and macOS hosts (JVM); builds for the host RID only (D297) |
| `"aot"` | native ahead-of-time compiled binary | `./<name>` | none — Linux (`x64`/`arm64`) and macOS; system compiler/linker required on `PATH` |

and the compile axis is `[build] profile` — `"debug"` (default) or `"release"`.

`kind = "exe"` writes a *native* launcher beside the managed DLL by binding the .NET SDK's apphost template (the launcher boots the CLR and runs the assembly), so the program starts with `./myapp` instead of `dotnet myapp.dll`. When several `Microsoft.NETCore.App.Host.<rid>` packs are installed, the one matching the host runtime identifier (`Std.Environment.runtimeIdentifier()`) is preferred, so the correct architecture is selected on cross-compilation machines. It is still framework-dependent — a .NET runtime must be installed. `bundle` is accepted by the manifest parser but not yet emitted; declaring it is a hard build error rather than a silent fallback. `kind = "aot"` was **removed** (docs/63): it named a packaging mode, not an artifact kind, and now lives on the separate `shape` axis. Declaring it is the hard error `F0042` naming `shape = "aot"` — never a silent remap, so a manifest cannot be quietly downgraded to a portable DLL. `[build] shape = "aot"` is implemented on Linux (`x64` and `arm64`) and macOS: `lyric build` invokes `ilc` and the platform linker (`clang` or `ld64`) directly — no generated C#, no `dotnet publish` — and produces a self-contained native binary with no .NET runtime dependency. A system linker must be on `PATH` (e.g. `apt install clang` on Debian/Ubuntu, or Xcode Command Line Tools on macOS). Windows is tracked in #1975. `[build] shape` and `[build] profile` take CLI-over-manifest-over-default precedence, matching the `--define` precedence rule (§13.1). On the **JVM** target, `kind` is currently a no-op (the `.jar` is already self-launching via `java -jar`). A manifest-declared `shape` other than `"aot"` on `--target native` raises the same `F0043` a conflicting `--shape` CLI flag would (#6268) — a native build is AOT by construction, so a `lyric.toml` that names `shape = "portable"`/`"standalone"` for a native project fails loud rather than being silently upgraded to `"aot"` the way it once was; only a manifest that says nothing about `shape` at all still defaults to `"aot"` on that target.

### 3.6 Native build defaults — `[native]`

A project's `lyric.toml` may declare defaults for `--target native` (LLVM
backend) builds:

```toml
[native]
triple     = "x86_64-unknown-linux-gnu"   # default: auto-detect the host triple
opt_level  = "2"                           # clang -O level (0|1|2|3|s); default "2"
extra_libs = ["ssl", "crypto"]             # extra clang -l<name> link flags
```

| key | Effect | Default |
|---|---|---|
| `triple` | LLVM target triple passed to clang as `--target=` | empty → host triple (`clang -print-effective-triple`) |
| `opt_level` | clang optimisation level (`-O<n>`); one of `0`, `1`, `2`, `3`, `s` | empty → `2` |
| `extra_libs` | additional `-l<name>` flags appended to the clang link line | none |

The CLI `--triple` and `--opt` flags **override** the manifest `triple` /
`opt_level` when supplied; `extra_libs` has no CLI counterpart and is applied
unconditionally (in addition to the always-linked `libm`/`libpthread` and any
`@link`-declared FFI libraries). A native build reads `[native]` from an
explicit `--manifest` or, failing that, the nearest discovered `lyric.toml`; an
out-of-range `opt_level` is rejected at parse time. `[native]` applies only to
`--target native` and is ignored by the .NET and JVM targets. Each
`extra_libs` entry must be a non-empty, whitespace-free **bare** library name
(it becomes a `-l<name>` flag) that does not start with `-` — write `"ssl"`,
not `"-lssl"`; a malformed entry (empty, containing space/tab/CR/LF, or
`-`-prefixed) is rejected at parse time. A header-only `[native]` table with no
keys is treated as absent (equivalent to declaring no `[native]` table at
all), so every default applies.

`lyric build --target native --lto`, or `[native] lto = true`, links with ThinLTO (docs/76 §2.2): the program is
compiled to bitcode, `lld` links it (the system linker on macOS, wasi-sdk's `wasm-ld` for wasm32), and prebuilt
libraries and the standard library contribute their bitcode archives. It is off by default in both profiles, applies
to executables only (a wasm32 command module included; `--shape` builds are refused with `N0027`), and is
`B0078` when a library was published without bitcode or by a newer LLVM than the one that links (compared as upstream LLVM majors, Apple clang's own numbering mapped): the local clang, or
wasi-sdk's for wasm32.

`[native] publish_triples` is the array of triples `lyric publish` builds a native library's satellites for (docs/76
§8.1). Without it every supported triple is built: `x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`,
`x86_64-apple-darwin`, `aarch64-apple-darwin`, `x86_64-pc-windows-msvc` and `wasm32-wasip1` (linked into wasm32
executables and `module` and `component` builds). Cross-building needs only a `clang` with
those targets and `llvm-ar`, not the targets' system libraries or SDKs. When a triple cannot be built, the others are
still tried and the publish then fails with `B0084`, naming each triple, what it needs and the `publish_triples` line
that keeps the rest; nothing is pushed. That includes a triple a published dependency has no satellite for (`B0074`,
then `B0084`). A library with no `[package] targets` supports native, so one that cannot (a
.NET-only or JVM-only extern, say) declares `targets` without `"native"` and publishes no satellites. An empty array, a repeated entry or an unsupported triple is a manifest error.

A library that supports native may declare `[native.variants.<name>]` tables:
settings `lyric publish` builds it in beside the implicit `debug` and `release`
variants (docs/76 §8.3). A name is 1 to 32 of `a-z`, `0-9` and `-`; `debug` and
`release` are reserved; at most 6 can be declared. Keys: `features` (added to the
defaults, each declared in `[features]`), `default_features` (default `true`),
`define` (a table of strings), `profile` (`"debug"`, the default, or
`"release"`), `release_contracts` (`"full"`, release only) and `contracts`
(default: the package's `[contracts]`). Any other key is a manifest error.

#### Features and defines on a dependency

A `[dependencies]` entry may name the features and build defines the dependency must be built with (D1655):

```toml
[dependencies]
"Acme.Store" = { version = "1.2.0", features = ["tls"], define = { region = "eu" } }
```

`features` is an array of names and `define` a table of strings; any other shape is a manifest error, so neither key
is ever ignored. Every manifest of a build (the root, the source dependencies it reaches and the manifests published
libraries ship) asks for its own, and the requests for one dependency are unioned; two values for one define are
`B0079`. A name the dependency does not declare in `[features]` is `B0080`, where its manifest can be read.

- A path, workspace or git dependency is built from source: the requested features are enabled in it, beside its
  defaults and the root's `--features`. A `define` on such an entry is `B0082`; a source dependency takes its defines
  from its own `[build.define]`. A path dependency that would otherwise be left for you to build is built for you when
  features are asked of it.
- A registry dependency built with `--target native` is linked from the published variant built with exactly the
  resulting features and defines (`B0077` when there is none).
- A registry dependency built with `--target dotnet` is checked against what its published build recorded in its
  package interface (format 17): `B0081` when it lacks a requested feature or define, or records none. `--target jvm`
  cannot use a registry dependency, so any request on one is `B0081`.

The keys are a requirement only: they never change what a published package contains. A published library whose
dependencies carry either key ships its `lyric.toml` in its package so its consumers see what it asks.

#### C libraries — `[native.libs.<name>]`

A native program that links a C library declares it in the manifest of the
project that binds it (docs/67 §6, D191):

```toml
[native.libs.sdl3]
version    = "3.2"            # with pkg_config: the minimum version
pkg_config = "sdl3"           # a system library, found with pkg-config
# or
[native.libs.cdep]
dir        = "native"         # a directory, relative to this manifest, holding libcdep.so / .dylib / .a
link       = "cdep"           # optional: the -l name, default the table key
```

A table names one source, `pkg_config`, `dir`, or one or more
`[native.libs.<name>.prebuilt.<triple>]` tables (below), else the manifest is
rejected; prebuilt tables may also sit beside `pkg_config`, which then serves
the triples they do not cover (SDL3 is a system package on Linux and a pinned
archive on Windows, D219). The build links each library (`-L<dir>` `-l<link>`, or the flags
`pkg-config --libs` prints) and takes the declarations of its dependencies as
well: a path or workspace dependency's `[native.libs]`, and those of its own
dependencies, join the application's, so an application that depends on a
binding library links what the library needs without repeating it. A library
named twice is resolved once, from the project nearest the application. A
`dir` library's shared files (`lib<link>.so`, `.so.N`, `.dylib`) are copied next
to the executable and the link adds a run path of `$ORIGIN` (on macOS
`@loader_path` and `@executable_path/../Frameworks`), so the program runs from
that directory without the original one. On macOS a dylib whose install name is
not `@rpath/...` (a bare `clang -shared` names its build path) is first copied
to `.lyric/native/_dylibs/<name>/`, renamed `@rpath/<file>` with
`install_name_tool -id` and signed ad hoc again, and the build links and bundles
that copy (D233).
On Windows (D205) a `dir` library is `<link>.lib`, a static library or the import
library of `<link>.dll`, which must be present; the DLL is copied next to the
`.exe`, where the Windows loader looks first, and there is no run path. A
`pkg_config` library is a system library and is not copied, except on Windows,
which has no system library directory the loader searches: there the DLL of
each `-l<name>` that pkg-config prints is copied when it sits beside an `-L`
directory's import library or in the `bin` directory next to it (the vcpkg and
CMake install layouts, D219). A missing
directory or an unknown pkg-config package fails the build naming the library,
and `[native.libs]` is an error with a `wasm32` triple. `@library("name")` on
an `extern func` (what `lyric bindgen --library` emits) names the library that
declaration needs; `[native.libs]` says where to find it.

#### macOS applications — `[native.app]`

```toml
[native.app]
identifier = "au.id.example.viewer"   # CFBundleIdentifier; default lyric.<executable>
name       = "Viewer"                 # CFBundleName / CFBundleDisplayName; default the executable
version    = "1.4.0"                  # CFBundleShortVersionString / CFBundleVersion; default [package] version
```

A native build of a project with this table, for a Darwin target (the host when no
triple is given), also writes `<output>.app` beside the executable
(`Contents/MacOS/<exe>`, `Contents/Frameworks/<bundled dylibs>`,
`Contents/Info.plist`); the loose executable is still produced. The table is
ignored for other targets, and it needs at least one key to be seen. Code
signing, hardened runtime and notarisation are not done (D233).

A library with no system package and no source checkout is a prebuilt
archive per target triple:

```toml
[native.libs.wgpu_native.prebuilt.x86_64-unknown-linux-gnu]
url     = "https://github.com/gfx-rs/wgpu-native/releases/download/v25.0.2.1/wgpu-linux-x86_64-release.zip"
sha256  = "<64 hex digits>"
members = ["lib/libwgpu_native.so"]     # zip or .tar.gz members to extract; omit for a bare .so/.dylib URL
```

An archive is a `.zip`, or a gzip-compressed tar (`.tar.gz` or `.tgz`, D232); both
need `members`. A tar member that is a symbolic or hard link (`libfoo.so ->
libfoo.so.1`) is followed and extracted under its own name. Both formats are read
by the compiler itself (`Std.Zip`), so `lyric restore` needs only `curl`; a zip
member or an uncompressed tar past 64 MiB is refused, as is an entry whose CRC-32
or length does not match, and `.tar.xz`, `.tar.bz2` and `.tar.zst` are not
read.

A `members` entry written `"<path> -> <file name>"` extracts that member under
another (bare) file name. A Windows import library may be given any name, since
it records the DLL it loads, so an archive's `x.dll.lib` can be extracted as
the library's `<link>.lib`; every `.dll` a Windows archive extracts is copied
beside the executable, so the library keeps its upstream DLL name (D219).

`lyric restore` downloads the file for the host triple and for `[native].triple`
(using `curl`, which also reads `file://` URLs), refuses it unless its SHA-256
equals `sha256`, extracts `members` into `.lyric/native/<name>/<triple>/`
beside the declaring manifest, and records the digest there, so a second
restore is a no-op. It restores the libraries of path and workspace
dependencies too. `lyric build` never downloads: for a prebuilt library that
is not restored it fails with "run `lyric restore`", and a triple with no
`prebuilt` table is an error naming the triples that exist. The restored
files are then linked and bundled like a `dir` library. The checksum lives in
the manifest rather than `lyric.lock` because the URL is the version
identity: changing either is a reviewed manifest change.

### 3.7 Contract compilation — `[contracts]`

A project's `lyric.toml` may control compile-time contract behavior:

```toml
[contracts]
enabled = true   # default: true
```

| key | Effect | Default |
|---|---|---|
| `enabled` | Whether runtime contract checks (`requires:`, `ensures:`, `invariant:`) are synthesized during compilation | `true` |

When `enabled = true` (the default), every `requires:` and `ensures:` clause is compiled into a runtime `assert(...)` statement in the function body. Every `invariant:` declared on a `protected` type is checked on entry and exit of every method. It is type-checked like a `requires:` clause, reading the type's fields by bare name as an entry body does; a clause that is not `Bool` is **T0132** (#7988). In `@runtime_checked` modules (§6.4), these checks execute in every build profile.

When `enabled = false`, contract clauses are parsed and type-checked (so errors in contract expressions are caught at compile time), but **user-level checks are omitted**: `requires:` assertions and `ensures:` assertions are not synthesized. However, **system-level checks always run regardless of this setting** — loop `invariant:` checks, protected-type `invariant:` checks, and range checks for refined types are never omitted. Additionally, modules annotated with `@proof_required` retain their `requires:` and `ensures:` checks at runtime even when `enabled = false`, since proof obligations must not be user-disableable (D-progress-994, #7227). The original contract syntax is preserved in contract metadata and remains visible to the prover (`lyric prove`), so proof obligations are unaffected by this setting. The setting applies only to the consuming project's own package(s): the standard library's and dependencies' own declared contracts are unaffected on every target (#7748). This is useful for optimizing production builds where contract overhead is unacceptable and all contracts have been formally verified offline, while still preserving language-level invariants, bounds checks, and proof obligations.

A `[contracts]` table with no keys is treated as absent (equivalent to declaring no `[contracts]` table at all), so the default applies. The manifest setting applies to the entire project; contract enforcement is a project-level decision, not a per-package one. If a project needs a mix of checked and unchecked code, split it across distinct `lyric.toml` projects and control the setting per project.

## 4. Expressions

### 4.1 Operator precedence

Lyric adopts the **Swift operator precedence table** as its base, with the following modifications:

- Bitwise operators are not symbolic — use `.and()`, `.or()`, `.xor()`, `.shl()`, `.shr()` methods on integer types. This sidesteps the C-family precedence trap with `&` and `==`. `&` is grammatically a prefix operator only (`&x`, no infix form — see the precedence table below), reserved for a planned function-reference form that no backend implements yet; using it in any position (`&x`, or the still-plausible-looking `x & y`, which parses as `x` followed by a separately re-entered `&y` rather than a binary `&`) is a compile-time error, **T0141**.
  - `.shl(n: Int)` — logical left shift by `n` bits.  Equivalent to multiplication by `2^n`; high bits are discarded.
  - `.shr(n: Int)` — **arithmetic** right shift on signed integer types (`Byte`, `Int`, `Long`).  Sign bit is replicated into the vacated high bits, so negative inputs stay negative (`-1.shr(1) == -1`).  Unsigned types (`UInt`, `ULong`) get **logical** right shift (zero-extended).  This matches the .NET runtime's distinction between `>>` on `int` (arithmetic) and `int.UnsignedRightShift` / `>>>` introduced in .NET 7.  Protobuf zigzag encoders rely on this signed/unsigned split — see lyric-proto #361 for the RFC vector tests that pin the behaviour.
- **Numeric / character conversions are explicit, except lossless widening** — Lyric performs no implicit narrowing, and widens implicitly only along the lossless chains `Byte < Int < Long`, `Byte < UInt < ULong` and `Float < Double`: an arithmetic or ordering (`<`, `<=`, `>`, `>=`) operand pair of two such types has the wider type (`i + l` with `i: Int`, `l: Long` is a `Long`, and `i < l` compares at 64 bits, on every target, a `UInt` zero-extending; #7350, #7382), while `==`/`!=` still require identical types (`T0032`), and a narrower value may initialise, be assigned (`=` and the compound `op=`), be passed, be returned, or be an element of a list or slice literal where a wider one of the same chain is declared — a function body's value and each value-producing `if`/`match` branch included.  The same holds for a scalar inside a value being built where the expected type fixes its slot: a constructor argument of a generic instance (`Some(u)` where an `Option[ULong]` is expected, `Ok(i)` for a `Result[Long, E]`, `Err(i)` for a `Result[T, Long]`, a generic record or union case) and a tuple element (`(u, 1)` for a `(ULong, Int)`), at any nesting (`Some((u, 1))` for an `Option[(ULong, Int)]`, `[(u, 1)]` for a `List[(ULong, Int)]`), in every position with an expected type: a binding, an assignment, an argument, a record field, a `return` or a body's value (#7813).  An existing container value never widens: an `Option[UInt]` is not an `Option[ULong]` and a `(UInt, Int)` is not a `(ULong, Int)` (**T0060** at a binding, whose message says the value must be rebuilt with its contents converted, e.g. `mapOption(o, { x -> x.toULong() })`), since the conversion applies to a scalar, not to a value already built at its own representation (D170).  Every such widening preserves the value: along `Byte < UInt < ULong` it **zero-extends** on every target, so a `UInt` of `4000000000` widens to the `ULong` `4000000000` (#7805).  `Char`, and conversions between chains (`Int` to `Double`, `Int` to `UInt`), are always explicit.  The numeric and character primitives `Byte`, `Int`, `Long`, `Float`, `Double`, and `Char` carry the conversion methods `.toByte()`, `.toInt()`, `.toLong()`, `.toChar()`, `.toFloat()` and `.toDouble()`, each yielding the named target type.  Widening (`Int.toLong()`, `Int.toDouble()`) is lossless; narrowing (`Long.toInt()`, `Double.toInt()`) truncates toward zero, and `.toByte()` reduces modulo 256 to the **unsigned** `0..255` range (`Byte` is unsigned).  A `Double` or `Float` whose truncated value is outside the target type **saturates** to that type's minimum or maximum, and NaN converts to `0`, on every target (`1e300.toLong()` is `Long.MAX`; `.toByte()` saturates to the `Long` range before keeping the low 8 bits, so `1e300.toByte()` is `255`; #8375).  These are the surface form for mixing widths — e.g. summing a `slice[Byte]` element into an `Int` accumulator is `acc + b.toInt()`, never `acc + b`.  `.toChar()` is the one **checked** conversion method: a `Char` is a BMP scalar value (§2.1), so on an `Int`, `Long` or `Double` receiver (a `Double` truncated toward zero first) it fails at runtime unless the value is in `0..65535` and outside the surrogate range `55296..57343` — NaN included — with the message `toChar: value out of range [0, 65535] or in the UTF-16 surrogate range [55296, 57343]` (`OverflowException` on .NET, `ArithmeticException` on the JVM, a `lyric_panic_msg` abort on native).  A `Byte` or `Char` receiver cannot fail, and `Std.Char.tryFromInt(n)` is the non-panicking form (D-progress-1006).  The other methods never fail; for a checked narrowing use `Std.Math.longToInt`, whose `requires:` rejects a value outside `Int`.  None of these methods reinterprets bits: for the IEEE 754 bit pattern of a `Float` or `Double` (and back) use `Std.Math.floatToBits` / `floatFromBits` (`Float` and `Int`) and `doubleToBits` / `doubleFromBits` (`Double` and `Long`), which keep every bit, NaN payloads included, on every target.  Conversion *functions* such as `longToInt` and `intToLong` are ordinary library functions, not built-ins: a bare call resolves through the normal scope rules (a declaration in the current package, then an import), exactly like any other name (#7465).  (`.toUInt()` and `.toULong()` are the explicit forms of the unsigned chain's widening: `.toUInt()` is available on `Byte` and `UInt` receivers, `.toULong()` on `Byte`, `UInt` and `ULong` receivers; both zero-extend, and either is a `T0103` error on any other primitive receiver (#7805, #7812). Conversions *between* the signed and unsigned chains (an `Int.toUInt()`, say) are not yet implemented. `.toNat()` is implemented on every target as a second **checked** conversion alongside `.toChar()`: `Nat` is documented as a non-negative `Long` (§2.1), so `.toNat()` is available on `Byte`, `Int`, `Long`, `Char`, and `Double` receivers (a `Double` truncated toward zero first, matching `.toInt()`/`.toLong()`) and panics with `toNat: value must be non-negative` (`OverflowException` on .NET, `ArithmeticException` on the JVM, a `lyric_panic_msg` abort on native) on a negative source value or NaN; `0` and `-0.5` (truncates to `0`) are both accepted, and a `Double` too large for `Long` saturates to `Long.MAX` like `.toLong()`. Conversion methods called *on* a `Nat` receiver (`n.toDouble()`, say) remain unimplemented as a distinct intrinsic path — both targets now have a real erased representation for `UInt`/`ULong`/`Nat` (#6756/#6661/#6695) and unsigned-aware comparison/division/stringification for every `UInt`/`ULong` value, so this is a remaining method-surface gap rather than a missing backend representation or unsigned-aware codegen; tracked separately (no issue filed yet). `.toFloat()` converts to the 32-bit `Float` with round-to-nearest-even (§2.1, D155). Calling a conversion method on `String`/`Bool`/`Unit` is a `T0103` error.) A `Nat` itself is a receiver of `.toInt()` and `.toLong()` only (the `Long` conversions, since a `Nat` is a non-negative `Long`); `n.toDouble()` and the other conversions of a `Nat` are not implemented (D689).
- **Unary minus requires a signed operand.** `-x` is defined on `Int`, `Long`, `Float` and `Double` (and a range subtype of one); on an unsigned operand — `Byte`, `UInt`, `ULong`, or a range over one (`UInt range 0 ..= 10`) — and on a `Nat`, it is **T0147**, because no non-zero unsigned or `Nat` value has a negation of its own type (`-(5u8)` used to type as a `Byte` and wrap to 251, #7854; `-n` for a `Nat` used to be a negative `Nat`, #7901).  Convert first: `-(b.toInt())` for a `Byte`, `-(x.toLong())` for a `UInt` or a `Nat`; a `ULong` converts with the checked `toLong` (see the next bullet).  The rule covers constants too: a negated unsigned constant in a range bound (`type Small = Int range -(1u8) ..= 5`, or `-B` for a `Byte` constant `B`) is T0147 where it is written rather than folding to a negative bound; a bound that reaches one through another constant's initialiser (`type Small = Int range K ..= 5` with `val K = -(5u8)`) is reported once, at that initialiser, and the bound is `T0093`.  A distinct type has no unary minus whatever its base (**T0036**).
- **Unsigned sources convert by value (#7901).** `u.toLong()`, `u.toDouble()` and `u.toFloat()` on a `UInt` give the unsigned value (`4000000000u32.toLong()` is `4000000000`): the `UInt` is zero-extended first, as `toULong()` does, on every target.  They used to reinterpret the 32 bits as an `Int` (`-294967296`).  A `ULong` converts by value too (#8450, D278): `w.toLong()` is **checked** and panics with `ULong value is above Long.MaxValue and does not fit in a Long` when `w > 9223372036854775807u64` (in every build profile; test with `w <= 9223372036854775807u64` first to avoid it), and `w.toDouble()` and `w.toFloat()` give the unsigned value rounded to nearest even (`18446744073709551615u64.toDouble()` is `2^64`), the same on every target; `w.toInt()` truncates to 32 bits like `Long.toInt()`.
- Chained comparisons follow **Rust's rule**: `a < b < c` is a parse error, not `(a < b) < c`. Comparison operators do not associate.
- The ternary `?:` operator does not exist. Use `if expr then a else b`.
- The `?` operator (error propagation) has its own precedence level immediately above postfix.

Full precedence table (from highest to lowest):

| Level | Operators | Associativity |
|---|---|---|
| postfix | `f(x)`, `a[i]`, `.field`, `?` (propagation) | left |
| prefix | `-x`, `not x`, `&x` | right |
| range | `..`, `..=` | non-associative |
| multiplicative | `*`, `/`, `%` | left |
| additive | `+`, `-` | left |
| nil-coalescing | `??` | right |
| comparison | `==`, `!=`, `<`, `<=`, `>`, `>=` | non-associative (no chaining) |
| logical-and | `and` | left |
| logical-or | `or`, `xor` | left |
| assignment | `=`, `+=`, `-=`, `*=`, `/=`, `%=` | right |

Reference: [Swift Language Reference — Expressions](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/expressions/), with the deltas above.

### 4.2 Pattern matching

```
val description = match shape {
  case Circle(r) where r > 100.0 -> "large circle"
  case Circle(r) -> "circle of radius ${r}"
  case Rectangle(w, h) if w == h -> "square"
  case Rectangle(w, h) -> "rectangle"
  case _ -> "other"
}
```

Patterns:
- Literal patterns: `42`, `"hello"`, `true`. An integer literal against a `Byte`/`UInt`/`ULong` scrutinee takes its type, so `case 4000000000` matches the `UInt` `4000000000u32`; one the type cannot hold (`case -1` on a `UInt`) is **T0015** (#7842).
- Variable binding: `x`. In a `match` arm, a bare name that names a nullary union or enum case is that case, not a binding; a `val`, `for` or destructuring pattern always binds its names, even one spelled like a case in scope, and a name inside a constructor or record pattern there takes the type of the field it binds (#8264).
- Wildcard: `_`
- Constructor patterns: `Circle(r)`, `Some(x)`. A constructor pattern has one sub-pattern per field of its case, `_` for a field it does not use: a pattern with fewer or more sub-patterns than the case has fields is a compile error (**T0229**, naming the case, its field count and the pattern's count). The case must belong to the scrutinee's own union or enum: `case Some(i)` against an `Int`, or `case Ok(v)` against an `Option`, a record or an unrelated enum, can never match and is a compile error (**T0129**). A bare nullary case (`case None`) is checked the same way. A constructor pattern whose head is no case of the scrutinee's own type is **T0129** too: an unknown name, or a record written with a constructor pattern (`case P(0, b)`); a record is destructured with a record pattern, `P { x = 0, y }` (#9024).
- Tuple patterns: `(a, b)`
- Record patterns: `Point { x, y }`, `Point { x = 0.0, y }` (destructure with literal match on `x`). The head must name the scrutinee's own record: a head naming a different record, a union/enum case, or an unresolvable name is a compile error (**T0137**) — the record-pattern counterpart of the constructor-pattern check above. A qualified head (`Pkg.Point { ... }`) is checked exactly like a qualified constructor-pattern head: **T0097** for a package-private record (whether or not its package is imported) and **T0020** for one whose package isn't reachable from the file's own imports. A *bare* head naming a package-private record from another package is T0097 too (#7591): a `pub` wrapper function can return a package-private record with no diagnostic at its own call site, so the bare pattern head may be the first point that names it; a bare head never gets the T0020 reachability check, since matching a scrutinee's own record already means that record's type was reachable however it was typed. Not checked when the scrutinee's type is unknown or open.
- Range patterns: `0 ..= 9`. Against a `UInt`/`ULong` scrutinee the bounds take its type and the test orders unsigned (`case 3000000000 ..= 4000000000` on a `UInt`); against a `Byte` it orders unsigned on every target. A bound the scrutinee's type cannot hold is **T0015** (#7842).
- Const patterns: `@NAME` — compares the scrutinee against the value of a compile-time `val` or `const` named `NAME`. The `@` prefix disambiguates from a binding pattern (`case x ->` always binds a new variable; `case @X ->` compares against the existing constant `X`). The referenced name must resolve to a `val` initialized with a literal, or a `const` declaration. Diagnostic T0069 is raised when the val is not compile-time constant, T0068 when the type does not match the scrutinee, T0071 when the const is generic, and T0072 when the name is not a val or const.
- Type patterns: `x is T` matches when the value is a `T` and binds it as `x` (of type `T`), as in `case t is Tag -> t.label` on an interface value. Type arguments are not known at run time, so a `T` with type arguments (`Box[String]`) is allowed only when it is the scrutinee's own type, where nothing has to be tested; any other scrutinee, one whose type would imply the arguments included, is **T0269** (D1662).
- Guard clauses: `case ... where condition`

Exhaustiveness is enforced. The compiler tracks variant coverage and rejects incomplete matches without `case _`.

An arm's body is an expression, a block, or an assignment statement (`case Some(v) -> x = v`, also `+=`, `-=`, `*=`, `/=`, `%=`): an assignment arm is a one-statement block of type `Unit` (#9390).

### 4.3 Control flow

`if`/`else` is an expression whose type is the **unified type of its branches**
— both arms must have compatible types (a mismatch is a compile error). A
branch that diverges (`return`/`throw`/`break`/`continue`/`panic`) has the bottom
type and does not constrain the other arm, so `if c { x } else { return d }` is
typed by its `then` branch. An `if` *without* an `else` produces no value on the
false path and so has type `Unit`.

Branch-type unification (`if`/`else` and `match` arms alike) is
**position-aware**: a lone `Unit` branch beside a value-producing branch
(e.g. one `if`/`match` arm ending `println(x)` and the other `y`) unifies
cleanly — and is rejected as a mismatch (**T0067**) — depending on
whether the whole `if`/`match` is itself in **value position** (bound to
a `val`/`var`, returned, or otherwise consumed as an operand) or
**statement position** (its result is discarded). In statement position,
a `Unit`-vs-value branch mismatch is accepted leniently (the discarded
branch's real type never surfaces); in value position, it is T0067,
since silently coercing the value branch away would lose data the
caller asked for. An **else-less** `if` always yields `Unit` regardless
of the outer expression's own position, since its then-branch's value is
unconditionally discarded either way — so a nested `if`/`match` inside
an else-less `if`'s then-branch is always checked leniently (statement
position), even when the else-less `if` itself sits in value position.
```
val x = if cond then a else b
```

When an `if`/`else` or `match` sits in a position with a **known expected
type** — a function body's trailing value or expression body (the declared
return type), a `return`, an annotated `val`/`var`/`let` initialiser, an
assignment, a call argument (the selected parameter's type), or a field of a
*non-generic* record constructor — each branch is **checked against that
type** instead of the branches being unified with each other. A *generic*
record constructor's fields supply no expected type — not even with explicit
type arguments or an expected type for the construction itself — so an
`if`/`match` there is unified bottom-up: `Box[Greeter](value = if c {
English(name = "x") } else { French(name = "x") })` is **T0067**. Bind the
branch value to an annotated local first (`val g: Greeter = if c { ... } else
{ ... }`, then `Box(value = g)`). The construct then has the
expected type as long as every branch that produces a value satisfies it
(diverging branches are ignored as above). So branches of *different*
concrete types are accepted whenever each one fits the position:
```
func pick(lang: in String): Greeter {
  if lang == "en" { English(name = "x") } else { French(name = "x") }
}

func make(lang: in String): Result[Greeter, String] {
  if lang == "en" { Ok(value = English(name = "x")) }
  else if lang == "fr" { Ok(value = French(name = "x")) }
  else { Err(error = "unknown language: " + lang) }
}
```
Here `English` and `French` share no type of their own, but each implements
`Greeter`. Only when some branch does *not* satisfy the expected type (or
there is no expected type, e.g. an unannotated `val`, or it is still generic,
e.g. a `T` return) are the branches unified bottom-up as described above,
with **T0067** for genuinely incompatible branches.

Likewise, a union-case construction checked against an expected
instantiation of its own union takes that instantiation:
`Ok(value = English(name = "x"))` where a `Result[Greeter, String]` is
expected *is* a `Result[Greeter, String]` (so it is accepted by an annotated
binding or a call argument, not just a return), rather than a
`Result[English, E]` with its error type left open. Each type argument must
either already match or be a non-generic interface the argument implements;
a *value* of type `Result[English, String]` is never implicitly a
`Result[Greeter, String]`. A named argument to a union-case constructor
must name one of the case's fields, like a record constructor's (**T0101**).
A record, opaque or union-case constructor given the same field more than
once — named twice (`Pt(x = 1, x = 2, y = 3)`), or named after a leading
positional argument already supplied it (`Pt(1, x = 2)`) — is **T0104**,
reported at the repeated argument (#7846).

An unannotated local whose initializer is an empty construction that fixes
no type arguments — the stdlib's `newList()`, `newListWithCapacity(n)`,
`newMap()` or `Option`'s `None`, bare or qualified — takes them from its uses
in the same function (#7788). The initializer is recognised by what it
resolves to, not its spelling: a package's own function named `newList`, or
its own union's `None` case, is an ordinary initializer (#7801):
```
func decode(): Result[List[Field], String] {
  val fields = newList()          // a List[Field]
  fields.add(nextField())
  Ok(value = fields)
}
```
The type of the first position the binding flows into decides: a call
argument, a returned or trailing value, a typed binding's initializer, a
constructor field (also inside a nested construction, as in
`Ok(value = Some(value = xs))`), or an assignment's value. When no such
position has a closed type (it is still generic, say `List[T]`), the values
stored into the binding decide instead, if they all agree: `xs.add(x)`,
`xs.add(i, x)`, `m.add(k, v)`, `xs[i] = x`, `m[k] = v`, `o = Some(x)`. In a
generic function a store may fix a type argument to one of the function's own
type parameters (`xs.add(x)` with `x: T` makes `xs` a `List[T]`), which each
specialisation then instantiates. A position's type never does this, because
a generic callee's `List[T]` names the callee's `T`. A store that only has to
fit, such as an `Int` added to a list returned as a `List[Long]`, is
widened. When the uses disagree, or none fixes the type, the
binding keeps its open type. Every use accepts that type, and a backend with
reified generics (`--target dotnet`) builds the value with `object`
elements. Annotate such a binding (`val xs: List[Field] = newList()`).

The same holds for a construction of the stdlib `Option` or `Result` that
fixes only some of its type arguments: `Ok(2)` fixes `T` but not `E`,
`Err("e")` fixes `E` but not `T` (#7855). And it holds for a tuple literal
whose elements leave type arguments open, each of them such a construction,
an open local, or a nested tuple of these (#7855):
```
func pick(): Int {
  val t = (None, 5)               // an (Option[Int], Int)
  val (o, n) = t
  addOpt(o, n)                    // addOpt(a: in Option[Int], b: in Int)
}
```
A use of the whole tuple (a call argument, a return, an assignment into it,
and so on) fixes each open element at its position, and so does a use of a
name a tuple pattern binds at that position, in a destructuring `val` of the
tuple or its literal or a `match` arm on it. A name bound to a nested tuple
holding open elements, or to the whole tuple in a `match` arm, is a use of
each of them: in `val (inner, n) = ((None, 1), 2)`, passing `inner` where an
`(Option[Int], Int)` is expected fixes the `None` (#7863). The tuple is typed
once every open element is.

An element fixed by a value of the enclosing generic function's type
parameter (`xs.add(x)` with `x: T`) is typed over that parameter, and so is
each name a tuple pattern binds from it; each specialization of the function
substitutes the parameter (#7863).

A tuple literal matched directly is typed the same way, from the names its
arms bind (#7863):
```
match (None, 5) {
  case (Some(x), n) -> x + n
  case (o, n) -> addOpt(o, n)     // fixes the None: an (Option[Int], Int)
}
```

An unannotated `val` or `var` initialised from a bare name that is itself open
is open too (#7887): `val o2 = o`, `val t2 = t` and any further hop. A use of
either name fixes the type of both, so
```
val o = None
val o2 = o
val x: Option[Int] = o2         // o and o2 are Option[Int]
```
builds the `None` as an `Option[Int]` on every target.

A name a `match` arm's constructor pattern binds to a payload typed by one of
the union's type parameters is open to that type argument when the matched
local leaves it open (#8250). In
```
val r = Ok(value = true)
match r {
  case Ok(v) -> Ok(value = v)
  case Err(e) -> Err(error = e)   // e flows into a String: r is Result[Bool, String]
}
```
what `e` flows into fixes `E`, and `r` is declared at the closed type.

The value of an assignment to a field or an element (`cell.o = v`,
`xs[i] = v`, `m[k] = v`) is built at the target's type, like a typed
binding's initializer: a `None`, `Ok(...)`, `Err(...)`, `newList()` or
`newMap()` in it, or in an arm of an `if`, `match` or block it is, takes the
type arguments of the field or element (#7855).

A list literal's element type is the join of its elements' types: a type
argument one element leaves open is taken from another element, so
`[Some(1), None, Some(3)]` is a `slice[Option[Int]]`, `[None, Some(5)]` is
too, and `[Ok(1), Err("e")]` is a `slice[Result[Int, String]]` (#7818).
Every element is built at the joined type on every target, whether the
literal is iterated, indexed, bound, passed or returned. A literal whose
elements fix nothing (`[None, None]`) keeps its open type; annotate it
(`val xs: slice[Option[Int]] = [None, None]`). Elements whose types disagree
after the join are **T0041**.

A brace-terminated `if` or `match` written in **statement position** (not as the
right-hand side of a binding or another expression) is a *complete statement*: a
binary operator after the closing `}` (whether on the same line or the next)
begins a **new** statement rather than continuing the block expression. So
```
if cond { return x }
-1                      // a separate statement — the fall-through value
```
is two statements, not `(if cond { return x }) - 1`. In value position the `if`
is an ordinary operand, so `val y = if c { a } else { b } + 1` parses as
`(if …) + 1` — wrap the block expression in parentheses if you need it as an
operator's left operand at statement position. (This mirrors Rust's
"expression-with-block" rule and resolves the `}`-then-leading-operator
ambiguity.)

`while` and `for` are statements:
```
while condition { ... }

for x in collection { ... }

for i in 0 ..< 10 { ... }
```

The `for` binding must be an **irrefutable** pattern — a name, `_`, or a tuple
of those (parentheses allowed). A refutable pattern (a constructor pattern such
as `Some(v)`, a record pattern, a literal, or a range) is a compile error
(**T0112**), because a `for` loop has no failure path for a non-matching
element. Destructure refutable shapes with a `match` inside the loop body
instead. A tuple pattern must have as many elements as the element it binds,
at every nesting depth, and a tuple pattern over an element that is not a
tuple is rejected too (**T0198**, #7804).

The iterated expression's type must be recognized as iterable: `slice[T]`,
`array[N, T]`, `List[T]`, `Map[K, V]`'s key/value collections, a range, a
generator call (an async generator, §7.2), or an `extern type`, whose iteration the host
collection protocol decides — a single-type-parameter one iterates its type
argument (the phantom-type-param idiom for a foreign collection, e.g.
`extern type JHttpStringCollection[T] = "java.util.Collection"`).

An extern type of no type parameters, or of two or more, takes its loop
variable's type from the host type's own metadata (#7809, D302): the compiler
reads the CLR type's `IEnumerable<T>` (or the JVM class's `Iterable<T>`, through
its generic `Signature`), substituting the extern type's type arguments, so
`extern type Keys[K, V] = "java.util.concurrent.ConcurrentHashMap$KeySetView"`
iterates `K`, and `extern type Words = "System.Collections.Generic.List`1[System.String]"`
iterates `String`. The element is typed as the `extern type` in scope bound to
the host element type (`KeyValuePair<K, V>` needs an `extern type Pair[K, V] =
"System.Collections.Generic.KeyValuePair`2"`); one host primitive maps to
`Int`, `Long`, `Bool`, `Double`, `String` or `Byte`. A host type that is only
the untyped protocol (`System.Collections.IEnumerable`, a raw `Iterable`)
yields the host `Object`, which needs an `extern type` bound to
`System.Object` / `java.lang.Object` in scope. If the host element type has no
`extern type` in scope the loop is **T0220**, never an unchecked variable. A host
type that implements neither protocol (`System.Text.StringBuilder`) is
**T0126**. Only a check with no host references (no reference pack or class
path) leaves the loop variable unchecked, as before.

A value the checker has no `extern type` for (the result of an auto-FFI call
such as `File.ReadLines(path)`, or of an instance method or property of an
`import extern` type) iterates through the same host protocol (#8604, D310). On
`--target dotnet` the lowered host type decides: a reference-pack class or closed
generic class that implements `IEnumerable<T>` yields `T` (so
`for line in File.ReadLines(path)` binds a `String`), one that only implements
`IEnumerable` yields `object`, and the enumerator is disposed on every exit of
the loop (D143). `--target jvm` iterates any `Iterable` result and closes an
`AutoCloseable` iterator the same way. A host collection need not be an `IList`.

Iterating any other type is a compile error (**T0126**), not a silent runtime failure:
a record, union, enum, opaque, protected, distinct or interface type of any
arity (`Option[T]`, #6720; `record Pair[A, B]`, #7781), a primitive, a tuple,
a function value, or the stdlib `Map[K, V]` itself (iterate
`mapKeys(m)`, `mapValues(m)` or `mapEntries(m)`). A distinct type is not its
underlying collection — iterate its `.value`. A `String` is not iterable
either (D-progress-1006): its elements would have to be UTF-16 code units,
and a surrogate half is not a `Char` (§2.1). Iterate `Std.String.codePoints(s)`
(Unicode scalar values as `Int`) or loop over indices with `s.codeUnitAt(i)`
(§12.1). The check applies to the type the iterator resolved to: a type
parameter or `Self` is not rejected, and an iterator that is itself an error
(an unknown name, say) is reported once, not again as T0126.

`do ... while` does not exist. Use `while true { ... if cond { break } }`.

Loop control: `break`, `continue`. Both may take a label for nested loops:
```
outer: for x in xs {
  for y in ys {
    if done { break outer }
  }
}
```

A label is written `name:` directly before `for`, `while` or `do` (the
unconditional loop `do { ... }`, which exits only through `break` or
`return`). `break label` leaves the labelled loop and every loop inside it;
`continue label` starts that loop's next iteration. Every `defer` in each
loop the jump leaves runs first, innermost first. Resolution rules:

- `break`/`continue` must sit inside a loop of the same function, and a
  label must name an enclosing loop; otherwise it is a compile error
  (**T0130**). A lambda body, a `defer` body and a `finally` block start
  with no enclosing loops, so a jump in one of them cannot target a loop
  outside it.
- A loop may not reuse the label of a loop it is nested in (**T0131**).
  Sibling loops may share a label.

Labels are statement-position only; an identifier followed by `:` is a
label only when a loop keyword comes next.

`defer { ... }` schedules a block to run when its enclosing scope exits, on
**every** path — normal fall-off, early `return`, `break`/`continue` out of the
scope, and exception unwind ("success or failure"). Use it for cleanup that must
always happen:
```
val src = makeCancelSource()
defer { disposeSource(src) }      // runs no matter how this scope ends
val result = work(src)
result
```
Multiple `defer`s in the same scope run in **reverse** declaration order (the
last `defer` runs first), mirroring nested cleanup. A `defer` block reads the
variables it references at scope-exit time, not at the point of declaration.

A `defer` block and a `finally` block cannot contain a `return` (**T0234**), at any depth (inside an `if`, a `match` arm or a loop of the block): the block runs while the function is already being left, by a `return`, a `break`, a `continue` or an exception, and a `return` in it would replace that exit, swallowing a panic in flight or discarding the value another `return` was about to produce. Compute the value before the `defer` or `try` and return it after. A postfix `?` is rejected in such a block by the same rule (**T0234**): it is an early return in the form of an operator (D1190). A `return` or `?` inside a lambda declared in the block returns from that lambda and is allowed; `break` and `continue` in such a block may only target a loop that lies wholly inside it (**T0130**).

**`--target native` (D-N-020):** `defer` is supported for normal-exit
paths — fall-off, `return`, `break`, `continue` — via a per-scope stack
of pending deferred blocks (mirroring the ARC scope-exit mechanism
already used for reference releases), run in reverse declaration order
before that scope's releases. A `defer` registered before a `panic` does
**not** run: native has no unwinding (D-N-003), so `panic`'s immediate
`abort()` (or the jump to a `catch`) bypasses every scope-exit event, deferred blocks included.

**`--target native`: `try` / `catch Bug` (D1584).** A `try` block runs behind a `setjmp` recovery point: a panic raised by compiled code inside it, on the same thread, runs the handler with the panic's message in `b.message` (`b.typeName` is `"Bug"`), and `finally` runs on every way out of the block, a panic included. A call inside the block may suspend an `async func`: the recovery point is put back when the task resumes, but a panic in an awaited task that the scheduler resumed is not caught and ends the process. `catch Bug` and `catch Exception` both mean every panic; any other type is `N0041`. A panic in a handler reaches the enclosing `try`, and one in a `Std.Task.runWithin` action that finishes in time is raised again on the caller. What the abandoned frames held stays as for `runGuarded` below: their `defer` blocks do not execute, reference counts they owned leak, and every Lyric lock taken inside the block is released. The panics `runGuarded` cannot recover are not caught either. A function with a `try` is compiled without optimisation. wasm32 has no recovery: there a panic in a `try` block ends the program.

**`--target native`: recovering a panic with `runGuarded` (D1509).** Besides `try`, `Std.HttpServerHost.runGuarded(work, onFailure)` recovers a panic: it runs `work` behind a `setjmp` recovery point (`lyric_guarded_call` in lyric-rt), and a panic raised by compiled code inside it (a contract failure, an explicit `panic`, a bounds check) hands its message and location to `onFailure` and returns to the caller, on the thread that called it. Nothing on the abandoned frames runs: a `defer` there does not execute, reference counts they owned leak (bounded per panicking call), and a half-made update stays half-made; every Lyric lock the thread took inside `work` is released. A panic in a task the scheduler resumes, in a callback a C function invokes, or in the runtime itself, and one after more than 32 locks were taken inside `work`, is not recovered and ends the process as above. On dotnet and the JVM `runGuarded` is `try`/`catch`, so `defer` blocks run.

### 4.4 Bindings

```
val x = 42                  // immutable
var y: Long = 100           // mutable
let z: Int = expensive()    // lazy, evaluated on first use
```

A local `val` takes a pattern (grammar `LocalBinding`), which destructures the
initializer with no failure path, so the pattern must match **every** value of
the initializer's type (of the annotation, when there is one):
```
val (lo, hi) = bounds()             // a 2-tuple
val (n, (s, _)) = (1, ("a", 2.5))   // nested, with a wildcard
val Point { x, y } = p              // a record pattern on a Point
val Only(v) = box                   // the sole case of a single-case union
```
A tuple pattern needs a tuple of the same arity, at every level; a constructor
pattern needs the only case of a single-case union; a record pattern must name
the initializer's own record and only that record's fields, and its field
patterns are held to the same rule. A pattern that can fail — `val (a, b) = 5`,
a tuple pattern of the wrong arity, `val Some(x) = opt` (one case of two),
`val Point { x, y } = n` for an `Int` `n`, a record pattern naming a field the
record lacks, or a literal, range, type-test, alternative or const pattern
anywhere in it — is a compile error (**T0146**, #7778, #7808); destructure such a value with a `match`, and
state a type with `val x: T = ...`, not `val x is T = ...`. A module-level `val`
follows the stricter rule of the next paragraphs (**T0144**).

`val` is the default; mutability requires explicit `var`. Lazy bindings (`let`) are thread-safe — the standard library uses .NET's `Lazy<T>` semantics.

A **module-level** `val` takes a pattern like a local one (grammar `ValDecl`), and every name the pattern binds is a module value of the package, with the declaration's visibility, doc comments and annotations:
```
val (lo, hi) = bounds()                 // lo and hi are module values
pub val (width, height): (Int, Int) = (640, 480)
val whole @ (first, _) = pair()
```
The pattern must be **irrefutable** — a name, `_`, `name @ <pattern>`, or a tuple of those, in any parentheses — because a module value has no failure path for an initializer that does not match. A refutable pattern (a constructor, record, literal, range, type-test, alternative or const pattern, at any depth) is a compile error (**T0144**) naming the form; write `val n: Int = 3`, not `val n is Int = 3`, to state a type. The initializer is evaluated once, **before `main` runs, whether or not anything reads the value** (D1726): packages are initialised in dependency order, each after every package it imports (in the order the imports are written), and within a package the module values are initialised in declaration order. A package that the program's entry package does not import, directly or through other packages, is not initialised. (`let` is the lazy binding.) A tuple literal binds element by element (so `val (a, b) = (1, 2)` gives `a` and `b` literal initializers, which every target, including `--target native`, can use), and any other initializer is held in a compiler-private module value that each name is projected from. A tuple type annotation types each element (`lo: Int`, `hi: Long` for `val (lo, hi): (Int, Long) = ...`). A `pub` destructuring `val`'s names are imported like any other `pub val`'s — including the `--target jvm` rule that an importing package needs a type annotation on a `pub val` whose initializer is not a literal, which a tuple annotation on the destructuring `val` supplies for every name (D144).

Type annotations are optional when inference can resolve the type. Function parameter types and return types are mandatory; `pub` declaration types are mandatory.

**Immutability of `val` and `in` bindings is reference-level, not deep.**  A `val`
binding or an `in` function parameter prevents *rebinding* — you cannot write
`x = newValue` — but it does not make the *referenced object* immutable.  If `items`
is a `val` or `in List[T]`, `items.add(x)` is a valid call because `add` mutates
the heap-allocated list object, not the binding itself.  This is standard
reference-immutability: the pointer is frozen, the data is not.

This is a common source of confusion with `in List[T]` parameters: callers may
expect the list to be read-only, but the callee can still append, remove, or clear
it.  If you need a read-only view of a collection, accept `in slice[T]` (slices do
not expose mutation methods) or copy on entry.  For the full mode rules see §5.2.
Attempting to rebind any immutable binding — a `val`, `let`, or `in` parameter
(e.g. `param = otherList`) — is a compile error (**T0087**).

### 4.5 Error propagation

The `?` operator propagates errors:

```
async func handleTransfer(req: TransferRequest): HttpResponse {
  val from = AccountId.tryFrom(req.fromId)?
  val amount = Amount.make(req.amountCents)?
  val result = transfer(from, ..., amount)?
  return HttpResponse.ok(result)
}
```

`?` works on `Result[T, E]` and `Option[T]`. For `Result`, `e?` evaluates `e`: on `Ok(v)` it yields `v` and execution continues; on `Err(x)` the enclosing function immediately returns `Err(x)`. For `Option`, `e?` yields `v` on `Some(v)` and returns `None` from the enclosing function on `None`. The signature must declare a compatible return type, or the compiler rejects the use with `F0020` (the enclosing function returns neither `Result` nor `Option`). The operand must be of the function's monad, and a `Result` operand's error type must be assignable to the function's error type, since `?` re-wraps the operand's error in the function's `Err` (an error type that widens, such as `Int` in a function returning `Result[T, Long]`, is converted to the function's); otherwise the use is **T0169** (`Err(error = 5)?` in a function returning `Result[Int, String]`, or an `Option` operand there). An operand that is neither a `Result` nor an `Option` (nor a `T?` nullable) is **T0195**: an `Int`, a record, or a block like `{ Ok(value = 1) }`, which is a lambda and not a `Result` (#8249). The operand's success type is its own, and an `if`/`match` operand takes each type argument from whichever branch fixes it. An operand that fixes none (`Err(error = x)?`, `None?`, or an `if`/`match` all of whose branches are such) never yields a value: the `?` always returns. Its success type is then the one the position consuming the `?` expects, when there is one — a binding's annotation, a parameter (a generic one instantiated from the type expected of the call's result, also when that call is itself an argument, at any depth), a record field, `Bool` for a condition, the other operand of a binary operator, or the type the branches of an `if`/`match` join to. Where nothing gives it one (a tuple element, an unannotated binding, a statement), the `?` is still accepted and no success type is fixed, since the value is never produced; reading a member of such a value (`val s = None?` then `s.length`) is accepted, and the compiler lowers the statement holding the `?` to the return itself, dropping the statements after it in the block, which can never run (#8257) (#8181). See `docs/03-decision-log.md` D027 for the resolved nullable rule.

**`T?`, a value that may be null (D1711).** A `T?` is the type of a host (.NET or Java) result or parameter that may be null. It is a type of its own, not an alias of `Option[T]`, and no Lyric value converts to it. It is used in three ways:

- Where an `Option[T]` is expected (an annotated binding, an argument, a return, a record field), the value is converted: `None` when it is null, else `Some` of it.
- `x.toOption()` converts it explicitly, so that `val o = x.toOption()` needs no annotation.
- `x ?? fallback` yields the value, or `fallback` when it is null.

A printed value that holds a `T?` (a record field, an element) renders it as the `Option[T]` it converts to, `Some(v)` or `None`. `==`/`!=` on a value that holds one (a record field, a union payload, a tuple or `List` element) compares it the same way: two nulls are equal, a null differs from any value, and two values compare as `T` does (#10732). Only a bare `T?` operand is **T0276**.

Every other use of a `T?` (a `case` pattern, `?`, a member or method, `==`/`!=`, `println`, `toString`, concatenation, interpolation) is **T0276**. On `--target native`, `T` must be a reference type (`String?`): a nullable scalar such as `Int?` is not lowered yet, and the build says so (N0007, nichobbs/lyric-lang#10629).

When `e` is a direct call to an `async func` — no literal `await` written — `e?` awaits it in place before matching, exactly as if `(await e)?` had been written; this holds with or without the `await` keyword on every target. Inside an `async func` on `--target dotnet` or `--target native` — both of which lower `async func` to a real suspend/resume mechanism — that implicit await is rejected with `F0045` when the `?` sits lexically inside one of the function's own `try`/`catch`/`finally` regions and the operand (or a branch of an `if`/`match`/block operand) is a call that binds to an `async func`: the CLR verifier (dotnet) / coroutine lowering (native) rejects a suspend/resume sequence physically inside a protected region; write the `await` explicitly before or after the `try` block instead, matching V0012's identical rejection of an explicit `await` in the same position. `F0045` never fires on `--target jvm`: its `async func` lowering is a synchronous stub with no suspend point at all, so the hazard does not apply there.

`?` is well-defined in operand position, not just as a whole statement's initializer — a call argument in every callee shape (`items.add(decodeItem(s)?)`, `addOne(41, parseNum(s)?)`, a call through a lambda-typed value), a binop operand, an index expression, a constructor argument, a string-interpolation segment, a `while` condition, a loop `invariant:` expression, the value of a member/index assignment (`b.field = parse(s)?`, `arr[i] = parse(s)?`, compound forms included), and inside record-body method bodies — including a `?` reachable only through a value-position `try { … } catch … { … }` expression (`items.add(try { parse(s)? } catch Bug as b { 0 })`; investigated and confirmed working end-to-end on both targets, #6458). One narrow position is not yet supported and is tracked: a `?` inside a `forall`/`exists` quantifier body or `old(...)` (#6457). `Lyric.Propagate`'s statement-level hoist (#6448, mirroring `Lyric.AwaitHoist`'s #5606 design for `await`) rewrites every such shape into hoisted `val` bindings before lowering the `?` into its `match`/early-return form, so the early return always lands as a safe statement-level initializer on both `--target dotnet` and `--target jvm`, regardless of what else is evaluated around it. Evaluation order is preserved left-to-right; nested `?` (`f(g()?)?`) and a `?` inside a re-evaluated `while` condition both work. A value-position `try` expression with **no** `?` anywhere is also well-defined in a stacked operand position (`items.add(try { risky() } catch Bug as b { 0 })`, no `?` involved): the try's mere presence is itself a stacking hazard `Lyric.Propagate`'s hoist detects and hoists out to a fresh `val` before the call, exactly like the `?`-bearing shape above (#6471).

The `??` operator is null-coalescing:
```
val name = user.nickname ?? user.email
```

## 5. Functions and parameter modes

### 5.1 Function declaration

```
func add(x: Int, y: Int): Int = x + y

func balanceOf(account: Account): Cents
  ensures: result == account.balance
{
  return account.balance
}

async func loadUser(id: UserId): User? {
  // ...
}
```

Parameters carry one of three modes: `in`, `out`, or `inout`. Omitting the keyword defaults to `in`, the read-only mode used by ~all parameters; `out` and `inout` must be written explicitly when wanted.

A parameter may carry leading annotations, written before the parameter name:

```
@post("/users")
func handleCreateUser(@body req: in CreateUserRequest, authToken: String): Result[String, ApiError]
```

The language itself attaches no semantics to parameter annotations; they are
metadata consumed by libraries and source generators. For example, lyric-web
reads `@body` to choose which parameter receives the deserialised request body
(falling back to the last non-path, non-query parameter when no `@body` is
present).

A concrete function with a non-`Unit` return type must have a body that
produces a value of the declared type; a declaration with no body — or an
empty block body — is a compile error (**T0114**). The legitimate body-less
forms are exempt: `@axiom` functions, `extern func` declarations,
`@externTarget` stubs (`= ()`), and interface method signatures.

Method-style calls `x.method(args)` on user-declared types are checked like
any other call: the checker resolves the method through the type's declared
members (record-body methods, `impl`-block methods, interface members, and
D037 dot-named functions), validates arity and argument types (**T0042** /
**T0043**), and gives the call its real declared return type. A member or
method name that does not exist on a record, exposed record, or interface
is a compile error (**T0113**) naming the receiver type, whether the type is
declared locally or imported from another package (a restored package's
contract carries its records' body methods and its `impl` blocks, so the
member surface is known either way). A method *call* on a union
that names none of its `impl` methods, no dot-named function and no function
the call binds to by its first argument is **T0113** as well (`r.unwrap()` on
a `Result`, #8319); reading a member of a union value that is not a call
stays lenient.

**Default arguments.** A parameter declared with a default (`x: in Int = 5`)
may be left out of a call. Arguments pair with parameters the same way for
every callee — a free function, a record, exposed-record or protected-type
member, an `impl` method, an interface member (abstract or default), or a
D037 dot-named function, whether called as `x.m(args)`, `T.m(x, args)` or as a
bare call to a sibling method inside a method body: each named argument goes
to the parameter it names, then the positional arguments fill the remaining
parameters left to right, and every parameter still without an argument
takes its declared default, evaluated at the call. A generic callee's type
arguments are inferred from each argument and the parameter it pairs with
by this rule, never from the parameter at the argument's position: for
`func pick[A, B](x: inout A, y: B): List[B]`, `pick(y = 5000000000, x = a)`
with `a: Int` is a `List[Long]`, and a `where` bound on `B` is checked
against the argument named `y` (#8240). A named argument that
names no parameter, or a parameter with no default left without an argument
(`f(b = 1)` for `f(a: Int, b: Int = 0)`), is **T0042**. So is a parameter
given more than once: named twice (`f(a = 1, a = 2)`), or named after a
positional argument already supplied it (`f(1, a = 2)`; the positional
arguments before the first named one take the leading parameters in order).
The diagnostic points at the repeated argument (#7846). A default is the
converted value §4.1 describes (a `UInt` default for a `ULong` parameter
zero-extends), whichever package makes the call (#7811, #7820).

**Argument evaluation order.** A call evaluates the receiver of a method
call (`o` in `o.m(...)`) first, then each argument exactly once, left to
right **as written**, positional and named alike, then the defaults of the
parameters it leaves out, and passes the values in parameter order (D171,
#8158). So `two(b = pos(x), a = zero(x))`, for `zero(x: inout Int)` that sets
`x = 0`, runs `pos(x)` while `x` still holds its old value, and a defaulted
parameter's default runs after every written argument even when it precedes
them in the declaration (`mid(b = g(), a = h())` for
`func mid(a: Int, d: Int = log(), b: Int)` runs `g()`, `h()`, `log()`). A
default cannot read the caller's locals; the defaults of one call run in
parameter order. The rule is the same for every callee the pairing rule
above covers, for a callee in a restored package, and for record,
exposed-record, opaque, protected-type and union-case constructors, and it
matches `.copy` (§2.4) and the `?`/`await` operand hoists (§4.5, §7). An
`out`/`inout` argument denotes its place, which the callee reads and writes
when it runs; the place is never copied, so `zap(x, g()?)` for
`zap(a: inout Int, b: in Int)` writes `x` itself. An index inside such a
place, or inside a method receiver that is a place (`i()` in
`xs[i()].m(...)`), runs exactly once, at the place's position in source
order. When a `?` or `await` argument
exits or suspends before the call, the arguments written before it have
run and the callee has not, so an `out`/`inout` place is not written
(#8171).

The default comes from the declaration the call **statically** resolves
through. A call on an interface-typed value (`sh.area()` where `sh: Shape`)
takes the interface member's defaults and dispatches to the implementation
with them; a call on the concrete type (`sq.area()` where `sq: Square`)
takes the `impl` method's own defaults. The two may differ, and neither is
inherited by the other: an `impl` method that omits a default the interface
member declares requires the argument on a concrete-typed call. Declaring
the same default in both places keeps the two call forms equivalent. When
an `impl` method's parameter has a different default from the interface
member's, or only one of the two declares a default, the compiler warns at
the `impl` method's parameter (**T0161**, a warning): defaults count as the
same when they mean the same value: both fold to the same integer constant
(`1 + 1` and `2`; each name is read in the package that declares it), or they
are written alike (any expression form, ignoring enclosing parentheses) and
every name in them resolves to the same declaration from both packages (two
packages' different `LIMIT` constants are different defaults). A default known
only from a restored package's metadata (below) is not compared (#7828, #8100).

A callee in a package restored from its compiled form (a `[dependencies]`
path or registry package consumed as a DLL or JAR) fills an omitted argument
the same way, by the same rule for whose default applies. The declaring
package records each default of its public callables in its package
interface, as typed expressions (D482, D1561, D1565), and the call evaluates
it where it is made, so the default may read the package's private values and
a widening default converts as it does within the package. A `pub` default
the interface cannot carry (one with a loop, `return`, `var` or another
statement, or one that mentions a generic record's parameters) is **I0015**
in the declaring library. A method of a generic `impl` exports its
defaults like any other method. **T0218** (a default the declaring package
could not export) is retired (D1574) and its code is not reused.

Methods of one name declared in one record, exposed record, interface or
`impl` must differ in their number of parameters, as two functions of one
name in a package must (**T0001**); two with the same count are **T0162**
(#8085). A protected type's entries and functions are not covered by
T0162 (nor are their defaults exported to a restored consumer, above). This is a
limit of this compiler's method dispatch, not of .NET or the JVM: its MSIL,
JVM and native backends identify a method by its type, name and parameter
count. When a type
has several methods of one name, a method call binds to the
overload the type checker selects, by the rule below, which a free function
of several overloads follows too.  Every backend dispatches the call to
that overload, so with `m(x: String)` and `m(x: Int, y: Int = 2)`, `o.m(1)`
calls the second on every target (#7828, #8077). The candidates include D037
dot-named functions of the receiver's type, and the backends dispatch to the
declaration selected, not only to its parameter count: with a record method
`m(self, x: Int, y: Int = 2)` and `func O.m(o: in O, x: Int)`, `o.m(1)` calls
the dot-named function and `o.m(1, 5)` the record method (#8098). The same
holds inside a generic function of another package (in the same build or a
restored dependency) once it is specialised for a call: its method calls
bind as the type checker resolved them in the package that declares it.

**Which overload a call binds (D210, #8355).**  A call that no declaration of
the name takes exactly, because it leaves a parameter to its default, used to
bind whichever overload was declared last (and dotnet emitted invalid IL for
it).  It binds by these rules, in order, for free functions (bare and
package-qualified), record, `impl` and interface methods, dot-named functions
called as methods or through their type, and generic overloads:

1. A declaration is a candidate when the call fits it (every parameter the
   call leaves out has a default and each named argument names one of its
   parameters) and the arguments' types satisfy its parameters.
2. A candidate whose whole parameter list the call supplies, with no default
   used, wins.
3. A named argument narrows the candidates: a name only one of them declares
   selects it.
4. Among the rest, the candidate that fills the fewest defaults wins.
5. If two or more still tie, the call is **T0200**, an ambiguity error: name
   an argument only one of them declares, or supply the parameters of the one
   meant.

Between candidates that fill the same number of defaults a non-generic
declaration is preferred to a generic one, and a call that supplies every
parameter of several declarations keeps the first in declaration order (the
stdlib's `toUpper(Char)` and `toUpper(String)`).  A method of the type answers
a method call before a dot-named function of the same shape does (D181,
#8098), so that pair is not a tie.  Two candidates fill the same number of
defaults only when they declare the same number of parameters, which the
language already rejects within a package (**T0001**, **T0162**) and across
imports (**T0123**), so T0200 is reported for the cases those leave, such as
the same-named methods of two `impl` blocks of one type (also **T0139**).  So with
`func f(x: Int, y: Int = 1)` and `func f(x: Int, y: Int = 10, z: Int = 100)`
the call `f(a)` is the first whichever is declared first, and `f(a, 2, 3)` is
the second.  A bare name two imported packages both declare is **T0123**,
before any of this (qualify the call).  `lyric prove`, the mode check and the
stability check see no argument types: they take every declaration the call
fits as reachable (V0002, S0001), and the verifier resolves a call only when
exactly one declaration fits it and fails closed otherwise.

A `@proof_required` caller of a function of another package is checked per callee from that package's interface (D1182, D1184, D1185): V0002 unless the callee is `@axiom`, `@pure` or at a level that dominates the caller's, whether the call is written by name or through a value, and W0043 when the dependency's interface cannot be read.

A dot-named function may be generic, over type parameters and over value
parameters (§2.11): `func Box.get[T](self: in Box[T]): T` and
`func Ints.sum[N: Nat](self: in Ints[N]): Int`. Both call forms, the method
call `b.get()` and the type-qualified call `Box.get(b)`, infer its arguments
from the call and are specialised per instantiation like any generic
function call, on every target (#8173). Inside the body, as in any function
whose first parameter is named `self`, `self` has the parameter's declared
type, so `self.data` on an `Ints[N]` is an `array[N, Int]`.

A dot-named function may also be declared for a primitive type
(`func Int.twice(self: in Int): Int = self * 2`,
`func String.shout(self: in String): String`). A method call on a value of
that type (`k.twice()`, `(4).twice()`, `"hi".shout()`, `k.twice().twice()`)
resolves among those functions and pairs and checks its arguments as a
method call on a user type does, and it is the same call as the
type-qualified form `Int.twice(k)` on every target (#8217). An `inout`
receiver (`func Int.inc(self: inout Int)`, `m.inc()`) writes the caller's
place under the rules of §5.2 (**T0166** for a receiver that is not one). A
built-in method of the primitive (`toString`, the conversions such as
`toLong`, the bitwise `shl`, the `String` methods such as `trim`, ...) keeps
its meaning in method syntax: a dot-named function of the same name is
reachable only through the type (`Int.toString(k)`). Any other method call
on a primitive other than `String` must name a dot-named function of it,
and one on a distinct type (§2.3) a function of the distinct type itself:
`a.twice()` for `type Age = Int` and `func Int.twice` is **T0113**, written
`a.value.twice()`. A dot-named function declared through an alias
(`alias Num = Int`, `func Num.neg(self: in Num): Num`) is a function of the
aliased type, whether the alias is declared in the package, imported
(`pub alias`) or reached through a chain (`alias N2 = Num`): `k.neg()`,
`Num.neg(k)`, `Int.neg(k)` and `Pkg.Num.neg(k)` all call it. An alias of a
type no dot-named function is declared for, such as a generic instance
(`alias Ints = List[Int]`), a function or a tuple type, cannot name one
(**T0171**); a generic instance's function is declared for the generic type
with the instance as the receiver's type
(`func List.total(self: in List[Int]): Int`).

A dot-named function may likewise be declared for a type another package
declares, an *extension* (`func Bag.extra(self: in Bag): Int` in a package
that imports the one declaring `Bag`); every dot-named function of a
primitive is one. A method call `b.m(args)` and a call through the type
`Bag.m(b, args)` (or `Pkg.Bag.m(b, args)`) bind one of the type's own
functions, declared in its body or by its declaring package, when one of
them is applicable, taking the call's arguments in number and type
(defaults included); an import never changes what such a call means. When
the type's package declares both a method in its body and a dot-named
function of that name, a method call binds the body method first, falling
back to the dot-named function when the body method does not take the
arguments, and a call through the type names the dot-named function only.
Otherwise it is an extension declared by a package the file's imports
reach, nearest first, as a bare name resolves (§3.1, §9.2): one the calling
package declares, then one of a package it imports whole or under an alias
(`import Net.Tls as Tls`: method syntax has no qualifier to name the alias,
D1530), then one of a package reached only through those packages' own whole
imports; at that
level an applicable extension is preferred. Two or more packages whose
extensions are left (an extension with defaulted parameters counting when
it takes the call's arguments) is **T0123**; the call names the one meant
through its package (`BLib.Bag.extra(b)`), which reaches that package's
function whether or not the package declares `Bag`. An extension of a
package the imports do not reach is not a candidate, so the call is
**T0113**, whose message names the package declaring it, and for a package
imported selectively, the call through it (`EB.Bag.extra(b)`). An extension whose parameters after the receiver have
the number and types of one of the type's own functions of that name is
never bound by either call form and is warned about at its declaration
(**T0170**). Every target calls the function the type checker binds,
inside a generic function of another package specialised for a call too
(#8219, D181).

Field-style access `x.name` (no call parens) to a name that exists **only**
as a D037 dot-named (UFCS) function — never as a real record/union field — is
a compile error (**T0116**), naming the receiver type and the call-syntax
fix (`x.name(...)`), regardless of whether the receiver type is locally
declared or imported: dot-named function signatures are known globally
(unlike record-field enumeration, which T0113 restricts to locally-declared
types), so this check also catches cross-package receivers such as the
standard library's `IOError` union (`e.message` must be written
`e.message()`). One narrow exception: inside an **opaque type**'s own
declaring package, a same-named accessor function's own body reading its
private field field-style (`pub func Config.path(config: in Config): String
{ config.path }`) is not flagged — opaque fields are only visible within
their declaring package, so this in-package pattern is indistinguishable
from genuine UFCS-only access and is deliberately left as lenient as before
this check existed. The same access from *outside* the opaque type's
declaring package is still T0116, since a real field is never legitimately
reachable there in the first place.

`Std.Core.Result[T, E]`/`Std.Core.Option[T]` carry six reserved field-style
accessors — `.isOk`/`.isErr`/`.value`/`.error` on `Result`, `.isSome`/
`.isNone`/`.value` on `Option` — resolved against the genuine `Std.Core`
declaration by type identity, not by the receiver's bare name: a
user- or library-defined union that happens to also be named `Result`
(2 type parameters) or `Option` (1 type parameter), declared outside
`Std.Core`, never receives this sugar. Accessing one of the six reserved
names on such a foreign `Result`/`Option` — when that type does not itself
define a matching member — is a compile error (**T0124**) naming the
lookalike shape, rather than silently miscompiling against the real
`Std.Core` case classes.

Any other bare member of a `Std.Core` `Result` or `Option` (`r.mapErr`) that
names no function in scope is **T0113**. Lyric has no trailing-lambda call
syntax, so `r.mapErr { e -> ... }` is the bare member `r.mapErr` followed by a
block, and the diagnostic says to pass the arguments in parentheses
(`r.mapErr(fn)`). A call `r.f(x)` whose name is a plain function in scope that takes
the `Result` or `Option` first calls that function with the receiver as its first
argument, and the checker types it as that call (D785).

### 5.2 Parameter modes

- `in`: parameter is read-only inside the function. **Default mode** when no keyword is given. The compiler may pass by value or by reference; the function cannot mutate.
- `out`: parameter must be assigned before the function returns. Used for output parameters; the caller passes an uninitialized binding. Equivalent to C# `out`. The type checker rejects an `out` parameter that is never assigned in the body (**T0086**); full all-paths definite-assignment (catching assignment on some but not all paths) is a planned refinement.
- `inout`: parameter is read/write. Caller passes a mutable binding; function may read and modify. Equivalent to C# `ref`.

**Variables with no valid default (T0191, #8226).** A `var` declared without an initializer holds its type's zero value until it is assigned.  When the zero value is outside the type — an inline range that excludes zero (`var y: Int range 5 ..= 10`) or any named range subtype (`type R = Int range 5 ..= 10`) — reading the variable before every path has assigned it is **T0191**, instead of observing an out-of-range value (or a null on `--target dotnet`).  A variable counts as assigned after a plain assignment, after an `if`/`match` whose every branch assigns it or leaves the function or loop, after a `do { }` loop that assigns it before each `break`, and after being passed to an `out` parameter of a function called by name; an argument to a method call is assumed to be an `out` argument.  A compound assignment (`y += 1`) reads the variable.  A range that includes zero (`Int range 0 ..= 10`) and unconstrained types keep their zero default.

At a call site, an argument bound to an `out`/`inout` parameter must be a writable l-value, whatever the parameter's type — a `var` local, an `out`/`inout` binding, a `var` field of any receiver (`obj.field`, where `field` is declared `var`; a protected type's `var` field named bare inside its member), or an element of an array that is one of these (`a[i]`, passed by copy in and copy out, §2.7, D179) (**T0085**). An element of a `List`, `Map`, slice, `String` or extern type is never one (**T0085**). A literal, a call result, an immutable (`val`/`let`/`in`) binding or a non-`var` field is rejected, because the callee may assign the parameter, which assigns the place (D183; a `String`, record or slice argument, and a non-`var` field, were once accepted). A callee that only changes the fields of a record it is given, or adds to a collection, takes it `in`: `in` forbids rebinding the parameter, not mutating what it refers to. The argument also has the parameter's own numeric type: a numeric width conversion (an `Int` variable for an `inout Long`) cannot apply to a place the callee writes through, so it is **T0043** (D916); an `in` parameter still widens.

**By reference (D183).** An `out`/`inout` parameter refers to the caller's place itself while the call runs, on every target: a local, the caller's own `out`/`inout` parameter, a field, a field path of any depth (`d.n.c.f`), or a protected type's field, whether named from outside the type (`c.addOut(c.total, 3)`) or bare inside one of its members. A write through the parameter is a write to the place, seen at once through every other path to it, and a write to the place through another path — a field of an object the callee was also given, the receiver's own field, a second argument naming the same place, a closure the callee calls that writes the caller's `var` — is seen through the parameter at its next read. So `bump(r.f, r)`, where `bump(x: inout Int, r: in R)` does `x = x + 1; r.f = r.f + 1`, leaves `r.f` at 2, and `twoRefs(x, x)` passes one place twice. Nothing is copied back when the call returns: a write made before the callee panics stays made, and a protected member writes the place while it holds its lock, so concurrent callers passing a shared place lose no update. An array element is the one exception: it is copied in and copied out (§2.7, D179). On the JVM, which has no interior pointers, the place is passed as an object whose `get`/`set` read and write it (a local passed by reference lives in a heap cell, as a local a closure captures does); on native, a closure captures a variable's value (#7891), so a closure cannot see a callee's write to a captured `var` there.

A lambda that names an enclosing function's `out`/`inout` parameter captures the parameter's value when the lambda is created, never the caller's place, which may not outlive the call: inside the lambda the name is immutable, so assigning it is **T0087** and passing it to an `out`/`inout` parameter is **T0085** (D183). Bind the value to a `var` inside the lambda, or assign the parameter outside it. A `spawn` operand is not a lambda: its task is joined by the enclosing `scope` before the function returns, so a parameter it names is the caller's place, as in the rest of the body.

```
func divmod(n: Int, d: Int, q: out Int, r: out Int) {
  q = n / d
  r = n % d
}

func incrementAll(xs: inout slice[Int]) {
  for i in 0 ..< xs.length {
    xs[i] = xs[i] + 1
  }
}
```

Mode rules:
- `out` parameters must be definitely assigned on every control-flow path before return.
- `inout` parameters must be passed mutable bindings; immutable values cannot be passed.
- An `async` function cannot have an `out` or `inout` parameter (**T0183**), on any target: the parameter would have to stay a live reference to the caller's place across every `await`, which the CLR state machine cannot hold and which a suspended task could write after the caller moved on (D205). Return the new value (a tuple for several), or pass a record and change its `var` fields. An interface member, an `impl` method and a record method are held to the same rule.
- An `out` or `inout` parameter cannot have a default value (**T0182**): it refers to the caller's place, so every call has to pass one (D269).
- A function with an `out` or `inout` parameter is not a function value (**T0128**): a function type has no by-reference parameters, so `val f = bump` and `run(bump)` are rejected where `bump(x: inout Int)`; wrap the call in a lambda over a `var` instead (D205).
- `in` prohibits **rebinding** the parameter (the name cannot be assigned a new value inside the function body). A record that is not `ref` is a value, and `in` also makes it read-only: writing a `var` field reached through it, by assignment, compound assignment, passing the field to an `out`/`inout` parameter, or calling a `self: inout` method on it, is **V0038** (D303), for `self: in T` and the bare field name of a method too. A `ref record` is a handle to a mutable object, so an `in` handle can have its fields written and a path through a `ref record` is not checked; take a value `inout` to change the caller's copy. It does not prevent mutation through a mutable container type. A parameter declared `in` may call mutating methods such as `list.add(x)` on a `List[T]` value — the reference itself is immutable, not the heap object it points to. Direct reassignment (`param = ...`) of an `in` parameter — like reassigning a `val`/`let` — is a compile error (**T0087**), enforced by the type checker for all packages (not only proof-required code). It fires only on direct assignment, not on mutating method calls. (The §5.2 draft originally numbered this rule `V0001`; that code is owned by the proof-import mode-checker rule, so the type-checker-enforced rule uses T0087.)

**Receiver modes.** A method's receiver is its first parameter, named `self` (D037), and takes a mode like any other parameter: `in` (the default) or `inout`. A method with `self: inout T` — a record-body method, a dot-named function `func T.m(self: inout T, ...)`, or a function whose first parameter is `self: inout T` — receives the caller's place by reference, so assigning `self`, or a field of it, writes that place: `func reset(self: inout Pt): Unit { self = Pt(x = 0, y = 0) }` called as `p.reset()`, `Pt.reset(p)` or, through the declaring package, `Geo.Pt.reset(p)` leaves `p` reset, on every target. This is how a method replaces a value record (D157), which has no field to mutate. In such a method, as in any record method, a field or sibling method named without `self.` is read on `self` unless a parameter or local of that name is in scope, and a bare call of a sibling method is a call on the same receiver. The receiver is evaluated first and passed as a place, never copied, including next to a `?` or `await` in an argument (D171). It must be a place the call can write, whatever its type: a `var`, an `out`/`inout` parameter (an `inout` `self` included), or a field path that starts at a named binding (`h.p.reset()`, where `h` may be a `val` or a module-level value: the field is written, not `h`); an element of an array that is such a place (`xs[i].reset()`, passed by copy in and copy out as §2.7 describes, D179) is one too; a `val`, an `in` receiver, a module-level binding, a call result, a field path starting at a call result, an element of an array that may not be written, an element of a `List`, `Map` or slice, or any other value is **T0166**. A module-level binding passed to any `out`/`inout` parameter is likewise **T0085**. An `out` receiver is **T0165**: a method is called on an existing value. So is an `inout` receiver on an interface method or an `impl` method, since a call through an interface value passes that value and has no place of the implementing type to assign, and an `out`/`inout` receiver on a protected type's entry or function, since a protected object is shared and never replaced. Assigning `self` where the receiver is not `inout` is **T0087**. A method with an `inout` receiver is still a record method: an aspect weaves it exactly as it weaves the record's other methods, which today is not at all. A generic record's method with an `inout` receiver is specialised into each package that calls it, and both the call and the record its body names are the declaring package's, never a same-named type or function of the caller; a call of another package's generic dot-named function, by method syntax or through its type and package (`g.peek()`, `Lib.Box.peek(g)`), likewise binds to the declaring package's function. A method call written on a dot-named function with any `out`/`inout` parameter passes those arguments by reference exactly as the type-qualified call does (#8183).

### 5.3 Return values

`Unit` is the default return type if omitted. A function with `Unit` return type may omit `return`.

Multiple return values use tuples:
```
func minMax(xs: in slice[Int]): (Int, Int) {
  // ...
}

val (lo, hi) = minMax(xs)
```

### 5.4 Closures and lambdas

```
val add = { x: Int, y: Int -> x + y }
val numbers = [1, 2, 3]
val doubled = numbers.map { x -> x * 2 }
```

Closures capture values by reference for `var` bindings, by value for `val` bindings (this matters across thread boundaries; capturing `var` across an `async` boundary requires explicit `mut` synchronization — see `docs/09-msil-emission.md` §11.5).

Inside a generic function, or a member of a type with type parameters (the type's own and the member's, `func map[U]`), a lambda may name those parameters in its parameter annotations (`{ x: T -> x }`) and capture and return values of their types; calling it yields the value at the instantiation's type, a value type included (#8205, #8292, #7671). This holds on dotnet and the JVM. On native, a lambda whose result type the type checker cannot name — one returning a field read through a type parameter, or a pattern variable of one, with no annotation — is rejected at compile time (`N0007`; annotate the binding, `val get: () -> T = { -> box.value }`). In a member of such a type a lambda may also read the receiver (§2.4, #8284).

A lambda whose body diverges (every path panics, throws, or `return`s) types as `() -> Never` when no function type is expected of it. Because `Never` is the bottom type, such a function value satisfies a function-typed parameter with **any** declared return type, provided the parameter lists match — `assertPanics("boom", { -> panic("x") })` passes a `() -> Never` lambda where `() -> Unit` is expected. The parameter types themselves are matched invariantly (the call ABI must agree).

A parenthesised parameter list followed by `->` is also accepted directly in expression position, without the `{ ... }` wrapper, when every parameter is a bare identifier — most useful as a call argument:

```
val sums = pairs.map((a, b) -> a + b)
```

`(a, b) -> a + b` and `{ a, b -> a + b }` are the same lambda; the bare form is sugar for the common case of a lambda passed as an ordinary (non-trailing) call argument. A parenthesised group that isn't immediately followed by `->`, or whose elements aren't all bare identifiers, is parsed as a tuple or parenthesised expression as usual (#4748).

**A lambda bound with no type to fix its parameters.** A lambda bound by a local or module-level `val` or `var` with no type annotation has no expected function type, so a parameter it leaves unannotated has a type nothing in the program fixes: `val f = { x -> false }` is the error **T0231**, naming the parameter. Annotate the parameter (`val f = { x: Int -> false }`) or the binding (`val f: (Int) -> Bool = { x -> false }`). A lambda whose parameter types come from an expected function type (an annotated binding, a call argument, a returned value, a record field) is unchanged (D757).

**Named functions as values.** A top-level function can be used as a value wherever a function type is expected: `apply(double, 21)`, `Holder(f = joinPair)`. This includes a function imported from another package, whether it is named bare (`import Pkg.{joinPair}`), through an alias or trailing segment (`Other.joinPair`), or by its full package path (`Pkg.Other.joinPair`). The reference resolves to the function the name denotes in the current scope, the same one a call would bind. A reference to another package's function stands for the forwarding lambda `{ p0: T0, ... -> Pkg.f(p0, ...) }`, so it is valid for a non-generic, synchronous function whose parameters are all `in`; any other function referenced this way is an error (**T0128**). When the package declares several functions of that name, a reference cannot pick an overload (**T0123**); write the lambda with typed parameters instead. When instead several packages end in the written qualifier (`Lib.Sub.Bar`, `Other.Sub.Bar` for `Sub.Bar.parse`) and none is imported, the reference is an ambiguous qualifier (**T0123**) and the message names the matching packages: write the full package path or import the one meant (#7368).

**Lambdas checked against a function type.** A lambda written where a function type is expected (an annotated binding, a call argument, a returned value) has that type. Each unannotated parameter has the expected parameter type; on every target the parameter is that type in the body, so `{ i -> i.toLong() }` where an `(Int) -> Long` is expected calls `Int.toLong`. The expected return type is the lambda's return type, as a function's declared return type is its own: the body's value, each value-producing `if`/`match` branch and each `return` in the body are checked against it and widen to it along the lossless chains (§4.1), so `val f: () -> Long = { -> 5 }` is accepted and `f()` is the `Long` `5`, and `{ c -> if c { 1 } else { 2 } }` is a `(Bool) -> Long` where one is expected. A narrowing is rejected as at a binding: `val g: () -> Byte = { -> 5 }` is **T0060**, as `val b: Byte = 5` is. A `return` in a lambda body, nested in a branch or not, returns from the lambda and is checked against the lambda's return type (**T0065**), never the enclosing function's. When no function type is expected, or its return type is a generic callee's still-unbound type parameter, the lambda's return type is its body's type. An expected `List[T]` return type is not adopted, so a bracket literal as the body's value stays a `slice[T]` there (#7865).

**Arguments to a function value.** A call through a function value checks its arguments against the function type exactly as a direct call does, including numeric widening: an `Int` argument satisfies a `Long` parameter. The widening is carried out at the call, so the function receives a value of its declared parameter type. A `Byte` or `UInt` argument for a `UInt` or `ULong` parameter zero-extends (#7805, #7812), and a `Float` argument for a `Double` parameter widens exactly (D155). Every widening chain of §4.3 has such a conversion; **T0043** is reserved for a widening the call could not carry out.

## 6. Contracts

### 6.1 Contract clauses

Functions may declare:

```
func divide(n: in Int, d: in Int): Int
  requires: d != 0
  ensures: result * d + (n % d) == n
{
  return n / d
}
```

- `requires`: precondition. Boolean expression evaluated on entry. Failure raises `PreconditionViolated` (a `Bug`).
- `ensures`: postcondition. Boolean expression evaluated on return. Has access to `result` (the return value) and `old(expr)` (value of `expr` at entry). Failure raises `PostconditionViolated`. Every `return` is checked, wherever it appears: at the top level of the body, in `if`/`match`/loop/`try`/`scope` bodies, inside a `val`/`var` initializer or an assignment's right-hand side, and in an expression-bodied match arm, as well as the trailing fall-off value. A `Unit` function that falls off its end is checked there too, whatever its last statement is (an assignment, a loop, `defer`, `scope`, `try`, a local binding) and when its body is empty; like at a `return`, the check runs before any pending `defer` blocks. The one exception is the early exit synthesized by `?` (§ error propagation): it returns the callee's `Err`/`None` unchanged and does not evaluate the postcondition, so write postconditions of `Result`/`Option`-returning functions in the `result.isOk implies ...` form. `lyric prove` checks the postcondition statically on that exit as on every other, since a caller assumes it of every value the function returns (D174).
- `decreases:` (a termination measure) and `raises:` are reserved clause names and are not accepted: a function that writes either is a syntax error today. Termination is not proved or checked, and the language has no `raises:` (see "There is no `raises:` clause" under error handling). docs/75 designs a termination obligation and a panic-freedom clause (D1537).
- Loop `invariant:` (on `while` and `for`, written between the header and the body): checked at the start of every iteration and again when the loop exits normally, that is when its condition is false or its iterator is exhausted, including a loop whose body never runs. An exit through `break` is not checked. Failure raises `LoopInvariantViolated`.
- The failure message names the violation kind, the owning function qualified by its package, and the clause as written: `PreconditionViolated: Division.divide requires d != 0`, `PostconditionViolated: Division.divide ensures result >= 0`. Methods are named `Pkg.Type.method`; protected-type invariants report `InvariantViolated: Pkg.Type.entry invariant ...` and loop invariants `LoopInvariantViolated: invariant ...`. The message is identical on every target. A call of a `pub` function from another package of the same build checks its `requires:` at the caller, and the message ends with where the clause is declared and the call site: `PreconditionViolated: Money.withdraw requires amount <= balance, declared at Money/money.l:4 (called at App/main.l:9:11)` (docs/70 §10.2). A call of a function of a built library, the standard library included, is checked the same way, except a generic function, a record method or a call with `inout`/`out` arguments, which report the clause without a site. A direct call of an `impl` method on a value of the implementing type, from another package, checks the interface's `requires:` at the caller too and names the interface's method, then the clauses the `impl` itself adds (§6.1.1), naming the `impl` method (`Money.Dial.set`). The clauses of a generic interface, and of an interface method with type parameters, are checked at the caller too, whether the call is on an interface value or on the record. A generic `impl` (`impl[T] ... for R[T]`), the clauses an `impl` of a generic interface or a method with type parameters adds, an interface with a value parameter, an `impl` that comes from a built library, an `impl` for a record declared in another file, and an added clause that reads a member's name and also binds that name (in a lambda, a quantifier, a `match` arm or a block) are checked in the callee. A call from the declaring package, or of any other member of a type, reports the clause without a site.
- `requires` and `ensures` clauses may be repeated for clarity:

```
func transfer(...): Result
  requires: amount > 0
  requires: from != to
  ensures: result.isOk implies fromBalance.decreased
{
  // ...
}
```

#### 6.1.1 Methods and interfaces

Contract clauses apply to every function form: top-level functions, dot-named functions (`func Box.scaled(...)`), methods declared inside a `record { }` body, and methods in an `impl` block.

A method signature in an `interface` may carry `requires:` and `ensures:` clauses. Every implementation of that method is checked against the interface's clauses **and** its own, the same additive composition aspects use (§ Aspects): an implementation may add preconditions and postconditions but cannot remove the interface's. Interface clauses refer to the interface method's parameter names; they are matched to the implementing method's parameters by position, so an implementation may rename a parameter freely. The check runs inside the implementation, so it applies whether the method is called on the concrete type or through an interface-typed value. A call through an interface-typed value of another package of the build also checks the interface's `requires:` before dispatching, so that violation names the interface's method and the caller's line. Interface default methods inherited by an `impl` (§ interfaces) carry their clauses with them. `lyric prove` proves an implementation against both, resolving the interface's clauses from source wherever the type checker sees the interface (§13.3); an implementation for a generic type reads that type's fields at the `impl`'s own type arguments (#8340). Inside an interface method's clauses `self` is the interface, and a bare call `m()` naming one of the interface's methods means `self.m()`, so it runs the implementation's `m`. The method wins over a free function of the same name, as in an `impl` body (#6489); this is not ambiguous and draws no diagnostic, and the qualified `Pkg.m()` calls the free function. A local or a parameter of that name shadows both. A method a clause calls must be `@pure` in the interface (T0133, §6.3).

Because an interface clause binds every implementation, it must describe programmer obligations, not untrusted input. A method whose arguments routinely come from outside the program (a storage key from an upload, a header value from a request) validates them in its body and returns an error value instead of declaring a precondition.

### 6.2 Type invariants

Records and opaque types may declare invariants:

```
opaque type Account {
  balance: Cents
  invariant: balance >= 0 and balance <= 1_000_000_000_00
}
```

An invariant reads the type's fields by bare name or as `self.<field>` (the two mean the same).

Invariants must hold:
- After every public function in the type's package returns
- At every observation by code outside the package
- On every parameter of the type passed into a function
- On every return value of the type

Internal mutations may temporarily violate the invariant; the invariant is checked when control returns to a public boundary.

**When the check runs (D284, #7222).** Every check calls the type's construction checker, so a violation panics with `InvariantViolated: <Package>.<Type> invariant <clause>`.

- *Construction:* every constructor call and every `.copy(...)` of the type, in any package.
- *Public boundary:* a `pub` top-level function, a method of a `pub` record or exposed record, or an `impl` method declared in a package other than the type's checks each `in` or `inout` parameter of the type before its `requires:` clauses, and its result, and each `inout` or `out` parameter, when the body finishes (before the `ensures:` clauses and the writeback).
- *`inout` and `out` in the declaring package:* a `pub` top-level function, a method of a `pub` record or exposed record, or an `impl` method of the type's own package re-checks its `inout` and `out` parameters of the type on exit. A non-`pub` function may leave the value broken; the next public crossing catches it.
- *Not checked:* a write to a `var` field (it is caught at the next boundary), a field read, and an intra-package call.

**What a boundary looks through (D1652).** The check covers a value named directly, and a value held in `Option`, `Result`, a tuple or a union case payload, nested in any combination; generic types are checked at the value's type arguments, and a type named through an `alias` or imported under another name is the same type. The cost is bounded by the declared types, never by the size of a value, so collections (`List`, `Map`, arrays, `slice` and the like) are **not** checked, and neither is a union payload whose type is the union itself (directly or through other unions), nor a record field. The `@projectable` `tryInto` result checks the invariant (§2.9, D511).

An invariant may carry a message for the user, written after its expression on the same line:

```
invariant: keyAccountLimitOk(tier, creditLimit) @message("Key accounts need a credit limit of at least 10000")
```

`@message` takes one string literal; any other annotation after an invariant, a second `@message`, or a non-string argument is **P0345**. The message does not change the runtime check (its failure still reports the clause as written). It is carried to source generators, so `@generate(Forms.Derive)` reports a violated invariant as a form-level error with this text (D151, docs/65 §11.4).

**Current enforcement (all targets).** Every construction of a record or opaque type that declares invariants is checked: a constructor call anywhere (including in another package of the same build, and inside generic functions), and every `.copy(...)`. Public-boundary and `inout`/`out` exit checks are enforced on `pub` top-level functions, methods of `pub` records and exposed records, and `impl` methods. A violation raises `InvariantViolated: <Pkg.Type> invariant <clause>`, one clause at a time in declaration order; a construction in the packages of the build also ends the message with where it was written, `(constructed at <package>/<file>:<line>:<column>)`. The check is a compiler-synthesized function `__lyric_checked_<Type>` in the declaring package, with the type's own visibility (`__lyric_sitechecked_<Type>` beside it takes the site). Invariant clauses are evaluated in the declaring package, so they may call that package's private helpers. Not enforced:

- immediate re-checking at the site of a `var` field write (caught at the next public boundary or `inout`/`out` exit);
- values held in collections, recursive union payloads or record fields at a public boundary (unchecked by rule, D1652);
- construction inside a generic function body that another package specialises;
- construction in a restored package built before invariant checking;
- construction in code synthesized after type checking (derived `@generate` deserializers).

### 6.3 Contract expression sublanguage

Contract expressions are pure: no side effects, no I/O, no mutation. They may use:
- Standard arithmetic and comparison operators
- Calls to functions explicitly marked `@pure`
- `forall` and `exists` (decidable fragment for proof). A quantifier's body is written bare (`forall (k: Byte) e`), in braces (`forall (k: Byte) { e }`), or after `implies`, bare or in braces (`forall (k: Byte) where g implies e`, `forall (k: Byte) where g implies { e }`; the braces after `implies` hold the body's block, not a lambda, #8322). The `where` guard and the body are propositions: either one not of type `Bool` is `T0132` (#8322), in a function's or protected type's clause and in a record's or opaque type's `invariant:`. A quantifier may appear only in a `requires:`, `ensures:` or `invariant:` clause; anywhere else it is `P0344`, including a `when:` barrier, which must be evaluated at runtime to decide whether a caller waits (#7404). Its domain is a type, so a runtime-checked build cannot evaluate it: the top-level `and`-conjunct of the clause that contains it is skipped with warning `W0002` (at the quantifier), and the clause's other conjuncts are still checked. Skipping the whole conjunct, rather than treating the quantifier as `true`, keeps the check sound under negation (`not exists ...`, #7228). In a proof, a quantifier's `where` clause and body are evaluated for each value of its domain, an `exists`'s too (it may try every value before it finds a witness), so each side condition in them (a callee's `requires:`, a non-zero divisor, a payload selector's variant) is an obligation for every bound value that reaches it: one in the `where` clause for every value of the domain, one in the body for every value the `where` clause admits. `forall (k: Byte) 10u8 / k >= 0u8` is therefore not proved, and `forall (k: Byte) where k > 0u8 { 10u8 / k >= 0u8 }` is (#8223)
- `old(expr)` in `ensures` clauses — captures the value of `expr` at function entry; the elaborator inserts a `let __old_N = expr` snapshot before any `requires` assertions. `old` is valid only inside an `ensures:` clause: of a function or method, an interface or extern signature, a protected `entry` or `func`, or an aspect. Anywhere else it is `T0080`, naming the position: a function, lambda, entry, test or aspect `around` body, a `requires:` clause, a `when:` barrier, a loop `invariant:` (it describes each iteration's head state; bind a value needed from entry to a `val` before the loop), a type `invariant:`, an initializer or default (including an aspect's `config` defaults), a type annotation (such as a range refinement's bounds, even in a quantifier binder inside `ensures:`), or a pattern. `old` cannot be nested (`old(old(x))`), and its operand cannot mention `result`, which does not exist at entry; both are also `T0080`
- `result` in `ensures` clauses
- `implies` (`a implies b` ≡ `not a or b`); a right operand in braces, `a implies { b }`, is a block, not a lambda, and the right operand (or a quantifier's body) may start on the line after `implies` (#8322). The closing brace of a braced `implies` body, binary or a quantifier's, ends the expression: an operator or postfix after it (`a implies { b } and c`, `forall (k: Byte) implies { e } and c`, `a implies { b }.f()`) is **P0347**; write `(a implies { b }) and c`

Contract expressions cannot:
- Call non-`@pure` functions
- Allocate
- Mutate state
- Throw

**Enforcement.** Each `requires:`, `ensures:` and `when:` clause and each loop
`invariant:` is type-checked in the function's scope (an interface method's clauses in the method's parameter scope, #8331) (`result` has the
declared return type) and must be `Bool`; otherwise it is **T0132**. A call in any of them that resolves to a
Lyric function not marked `@pure` is **T0133**. `@pure` is trusted, not
verified: the compiler does not inspect the callee's body. Built-in members
(`xs.count`, `s.length`) are not calls. A function, record method, `impl`
method or protected `func` is pure when it carries `@pure`; a call dispatched
through an interface is pure when the interface's method signature carries it,
and every implementation of that method must then carry it too (**T0192**,
#7410). In an interface method's clauses `self` is the interface, so
`self.m()`, or a bare `m()` naming one of its methods, calls the
implementation's `m`, which the interface must declare `@pure` (#10566). A compiled package records `@pure` on its
functions and record methods in its package interface, so a consumer's
clauses may call them; an `impl` method restored from another package is
seen through its interface's signature and is not. The allocation, mutation
and throw rules are not checked separately.

### 6.4 Module verification levels

Each package declares a verification level:

```
@runtime_checked
package Account
```

- `@runtime_checked` (default): contracts are runtime asserts. A `--release` build leaves `ensures:` and the `requires:` of non-`pub` functions unchecked (§13, D297, D307); range subtypes, type invariants and the `requires:` of `pub` functions are always checked.
- `@proof_required`: SMT solver must discharge every contract obligation at compile time. Checked arithmetic is enabled by default (D415): each signed or unsigned `+`, `-`, `*`, unary `-`, and compound assignment carries the obligation that its result fits its declared integer width (8-bit `Byte`/`SByte`, 16-bit `Short`/`UShort`, 32-bit `Int`/`UInt`, 64-bit `Long`/`ULong`). `@proof_required(checked_arithmetic)` is accepted as an explicit synonym; `@proof_required(unbounded_arithmetic)` opts out to mathematical unbounded integers. Modules at this level may only call other `@proof_required` modules, primitives, or modules behind explicit `@axiom` boundaries. `lyric prove` discharges the obligations. `lyric build` does not run the prover, so it keeps every contract clause of a `@proof_required` module as a runtime check, exactly as in a `@runtime_checked` one; a module that is never passed to `lyric prove` is therefore still checked at runtime. Importantly, `@proof_required` modules are **exempt from the `[contracts] enabled = false` setting** (§3.7): proof obligations must not be user-disableable, so their `requires:` and `ensures:` checks always run regardless of the manifest setting (D-progress-994, #7227). A quantifier conjunct is the exception: it has no runtime form, so only `lyric prove` checks it.
- `@proof_required(unsafe_blocks_allowed)`: as above, with `unsafe { ... }` escape hatches that the prover treats as opaque.

### 6.5 Axiom boundaries

Calling into unverified code (the .NET BCL, exposed external libraries) requires an axiom boundary:

```
@axiom("System.IO.File.ReadAllText reads the file content")
extern func readFile(path: in String): String
  ensures: result != null     // assumed, not proved
```

The contract on the extern declaration is treated as an axiom by the prover. Wrong axioms produce wrong proofs, so axiom boundaries are heavyweight by design — they're visible in code review and listed in the package's contract metadata.

## 7. Concurrency

### 7.1 Async functions

```
async func fetchUser(id: in UserId): User? {
  val response = await http.get("/users/${id}")
  return User.parseJson(response.body)
}
```

`async func` returns a value of type `Task[T]` (compiles to .NET `Task<T>` or `ValueTask<T>` per heuristic — see `docs/09-msil-emission.md` §14.2). `await` is a postfix operation in expression position.

A direct call to an `async func` awaits in place wherever it appears: a lambda body, a `val` initializer, a `match` scrutinee, an operand, a call argument, or a statement. Only `spawn` (§7.4) keeps the task instead. The `await` keyword makes the wait explicit but does not change its meaning. On `--target dotnet`, where an `async func` returns its task, the compiler inserts the await (#7838): a suspend point inside an `async func`, a blocking wait elsewhere. Inside an `async func`'s own `try`/`catch`/`finally` a suspend point cannot be lowered, so there a direct async call is rejected with `F0046`; await it explicitly before or after the `try` block, as `V0012` requires for a written `await`. The JVM (synchronous lowering) and native (hot tasks) targets await a direct call themselves and never report `F0046`.

A module-level `val` without a type annotation takes the type the checker gives its initializer, on every target. When the initializer is a host value the checker leaves unchecked (a host class or `Object` result, a `UInt64` or `Single`), a function that reads the `val` has no type for it and the build fails with `F0047`, asking for an annotation.

**`--target native` (D-N-022):** a non-generator `async func` compiles
to a real LLVM coroutine driven by a cooperative single-threaded
scheduler in the native runtime. Tasks are hot (the body runs at the
call site until its first genuine suspension — an `await` on an
incomplete task, or one of the async leaves inside an async body:
`Std.Time.sleepMillis` parks only the calling task instead of blocking
the thread, and `Std.Process.runCapture` (D-N-023) captures the
subprocess through a nonblocking op so other tasks keep running while
the child does — with `timeoutMs` honored on this path (deadline kill,
`timedOut = true`, exit code -2, matching the managed targets). A direct call to an async function awaits in place with or
without the `await` keyword — matching every target, where only
`spawn` (§7.4) defers consumption of the result; `await` on a `spawn`
binding parks the awaiting task (or, in a synchronous function such as
`main`, drives the scheduler to completion). Spawned tasks genuinely
interleave. Async generators (`yield` inside `async func`, §7.2) are
rejected with a dedicated diagnostic (`N0099`); the implicit
`cancellation` parameter (§7.3) is not yet supported (panics abort the
process, D-N-003).

**Restriction — `out`/`inout` parameters:** `out` and `inout` parameters refer to the caller's place, which cannot be kept across a suspension (the CLR prohibits byref field types on state-machine classes, and a suspended task could outlive the place). An `async func` that declares one is a compile error, **T0183** (D205); return the new value (a tuple for several) or pass a record and change its `var` fields instead.

### 7.2 Async generators

An `async func` whose body contains at least one `yield` expression is an *async generator*. Its declared return type is its element type `T`; the compiler infers the public signature as `IAsyncEnumerable[T]` (.NET) or `Iterable<T>` (JVM). The caller iterates with `for x in f(args) { … }`, and `x` has type `T` whatever `T` is: a primitive, a record, a union, a tuple, or a type such as `List[Int]` or `Option[Int]`, which is then the element itself, not a collection the loop iterates (#7750).

```
async func naturals(limit: in Int): Int {
  var i = 0
  while i < limit {
    yield i
    i = i + 1
  }
}

func main(): Unit {
  for n in naturals(5) {
    println(toString(n))  // prints 0 1 2 3 4
  }
}
```

`yield expr` is a statement-expression: it evaluates `expr`, queues the value, and continues. A `yield` inside a non-generator function or outside an `async func` is a compile error (T0094). The type of `expr` must match the function's declared element type (T0095); every `yield` in the same generator must produce a value of the same type.

**`yield` and protected regions.** A `yield` may appear anywhere in a generator body that ordinary statements may, including inside `match` arms and inside the protected body of a `try` (with `catch`, `finally`, or both) or the statements a `defer` guards. Suspending at such a `yield` does not run the enclosing `finally` or `defer` blocks; they run exactly once, when control leaves the region for good — by falling off its end, by `return`/`break`, or by an exception. A `yield` may **not** appear inside a `catch` handler, a `finally` block, or a `defer` block (`T0142`): those run while an exception or an exit is in flight, and a generator cannot suspend and later re-enter them. Record the value and yield it after the `try` instead. When the consumer stops early, a generator suspended inside a `try` runs its pending `finally`/`defer` blocks, innermost first, before control leaves the consumer's `for`; no `catch` handler runs. The `for` loop disposes the generator exactly once on **every** exit — running to the end, `break`, `return` (including `?` propagation), a labelled `break`/`continue` to an enclosing loop, or an exception — on both targets: `DisposeAsync` on `--target dotnet` (waited on until the disposal completes, #7767), the iterator's `close()` on `--target jvm` (D142, D143). The disposal runs before the consumer's own enclosing `finally`/`defer` blocks. An exception a generator's `finally`/`defer` block raises during disposal propagates from the `for` loop, unless the loop is already being left by an exception: then the exception already in flight wins, and the cleanup's exception is attached to it with `addSuppressed` on `--target jvm` and dropped on `--target dotnet`, which has no suppressed-exception list (D143). The same rules apply to any disposable iterator a `for` loop drives (an `IDisposable` enumerator on `--target dotnet`, an `AutoCloseable` iterator on `--target jvm`).

`yield` binds its argument tightly — `yield a * 2` means `yield (a * 2)`, not `(yield a) * 2`. Note that `await` uses postfix precedence — `await a * 2` means `(await a) * 2`. The asymmetry is deliberate; `yield` is a statement-level construct and binds with expression precedence, while `await` acts on a single postfix operand.

`await` is likewise well-defined in operand position on `--target dotnet`, not just as a whole statement's initializer: a call argument in every callee shape (including a call through a lambda-typed value or a callee expression), a binop operand, an index expression, a constructor argument, a string-interpolation segment, a `while` condition, a loop `invariant:` expression, and the value of a member/index assignment (`b.field = await e`, `arr[i] = await e`, compound forms included). An `await` reachable only through a `try` *expression* is not a gap here — V0012 already rejects `await` inside an async `try`, so the position is unreachable — and an `await` inside a `forall`/`exists` quantifier body or `old(...)` is detected but not hoisted (#6457), mirroring `?`'s own tracked gap above. `Lyric.AwaitHoist` (#5606) rewrites every such shape into hoisted `val` bindings before the async state-machine lowering runs, so a suspension never resumes with operands still on the evaluation stack. Evaluation order is preserved left-to-right; nested `await` and re-evaluated `while` conditions both work. A hoisted operand keeps the type its position expects: in `addOpt(None, await f())`, `[None, Some(await f())]`, `(None, await f())` wherever a tuple type is expected (an annotated binding, a return, an assignment, a parameter), `Pair(o = None, n = await f())`, `None == await g()`, `addOpt(if c { None } else { Some(await f()) }, 1)`, `cell.o = if c { None } else { Some(await f()) }` or `addRes(Err("e"), (await h())?)`, the `None`, `Ok(...)`, `Err(...)`, `newList()` or `newMap()` evaluated before the `await` (or `?`) is built at the parameter, element, field or operand type the type checker gave it, exactly as it is without the `await` (#7823, #7850). A method-call receiver whose own type leaves a type argument open (`emptyCell().orDefault(await f())` with `func emptyCell[T](): Cell[T]`) takes it from the method the type checker resolved: its receiver parameter, with the type parameters bound from the other arguments and then from the type expected of the call's result. When none of them fixes it, the call is a compile error (**T0154**) asking for the receiver to be bound to an annotated local, rather than being built at an open instantiation (#7844). The same typing applies to any method call whose receiver is itself a call leaving a type argument open, with no `await` or `?` in the arguments: `emptyCell().orDefault(5)` builds the receiver as a `Cell[Int]`, and is T0154 when neither the receiver, the arguments nor the expected result type fixes it (#8038). `--target jvm` was never affected by any of this — its lowering already spills these shapes to locals (#5936).

The lowering the compiler selects depends on the body's content:

**Lazy producer** (body has `yield` but no `await`) — the shipped strategy on both backends (D119). The generator is a genuine lazy state machine: the body runs incrementally, suspending at each `yield` and resuming on the consumer's next pull, so **only one value is materialised at a time and infinite or very-large yield sequences are supported** without buffering. On MSIL this is an `IAsyncEnumerable<T>` state machine (a `TaskCompletionSource<bool>` plus one resume label per `yield`, `synthesizeGeneratorMsil`); on JVM it is a virtual-thread producer with a per-element rendezvous over two `SynchronousQueue`s (#7720): the producer starts on the first pull and parks after every `yield` until the next pull, so on both targets no body code runs before the first pull, exactly one element is produced per pull, and a panic that escapes the body is rethrown to the consumer on the pull that reaches it. Correct for generator comprehensions, producer pipelines, and unbounded streams alike.

*Constraint (MSIL):* the generator instance is single-use — calling `GetAsyncEnumerator` on the same instance concurrently (e.g. passing the same generator value to two nested `for` loops) is unsupported and produces undefined behaviour. The `for x in f(args)` desugaring creates a fresh instance on each call to `f`, so well-formed Lyric code is unaffected. On JVM each `iterator()` call starts an independent iteration with its own producer state. *JVM note:* leaving the `for` by any route closes the iterator, which interrupts the producer parked at its last `yield` and waits for the body to unwind through its pending `finally`/`defer` blocks (D142, D143). An iterator abandoned without a `for` (dropped by hand after calling `iterator()`) leaves the producer parked; once the iterator becomes unreachable, a `java.lang.ref.Cleaner` interrupts it the same way. That reclamation is GC-driven, not synchronous. In both cases a typed `catch` in the body does not intercept the interrupt.

**Async-iterator** (body has both `yield` and `await`) — **works on MSIL, not on JVM** (D119, verified; the older "compile error, #1490" note is retired). Because the MSIL generator is itself an `IAsyncStateMachine`, an `await` between yields — including one that *genuinely suspends* (e.g. `await delay(ms)`) — suspends and resumes the generator step correctly; the consumer's next pull observes the awaited result. On **JVM** this form is unsupported: the generator runs on a synchronous virtual-thread producer with no state-machine suspension, and the `.NET`-only async leaf primitives (`Std.Task.delay` and friends) are not available on the JVM target at all, so a suspending `await` inside a JVM generator fails (unresolved primitive / `NoSuchMethodError`). Keep async-iterators to `--target dotnet`; on JVM use a lazy producer (`yield` only). Bringing JVM to parity is tracked in #1490.

*Note on `@hot` interaction:* if a generator function is also annotated `@hot`, `IsGenerator` takes priority and `@hot` is silently ignored — the synthesised class uses `AsyncTaskMethodBuilder`, not `AsyncValueTaskMethodBuilder`. Combining `@hot` with `yield` produces a `T0096` warning at compile time.

### 7.3 Cancellation

Every `async func` has an implicit `CancellationToken` parameter threaded by the compiler. It is accessible as `cancellation` inside the function and propagated to all child async calls automatically. Cancellation is cooperative: the function periodically checks the token at await points and on explicit `cancellation.checkOrThrow()` calls.

**Status (D119).** Cancellation is the mechanism structured concurrency (§7.4) uses to cancel sibling tasks on failure, and is being implemented alongside it. It is *not yet shipped* on any backend: the implicit `cancellation` parameter, ambient propagation, and `checkOrThrow()` land as slice S5 (MSIL) / S7 (JVM) of the D119 plan. On native, async suspension itself is now real (D-N-022), but cooperative cancellation is still absent — gated on native cancellation machinery (D-N-003: panics abort, no unwinding) — and is a native follow-up.

### 7.4 Structured scopes

```
async func loadDashboard(userId: in UserId): Dashboard {
  scope {
    val profile = spawn loadProfile(userId)
    val recent = spawn loadRecentActivity(userId)
    val notifications = spawn loadNotifications(userId)

    return Dashboard(
      profile = await profile,
      recent = await recent,
      notifications = await notifications
    )
  }
}
```

`scope { ... }` is specified to guarantee (see the **Status (D119)** note below for the per-backend shipped state — these guarantees are landing in slices, not yet fully shipped on MSIL/JVM):
- All spawned tasks complete (or are cancelled) before the scope exits
- If any spawned task fails, all sibling tasks are cancelled
- The first failure is propagated; subsequent failures are aggregated (accessible via the exception's `aggregated` field)
- The scope cannot leak spawned tasks beyond its lexical extent

This is the structured concurrency pattern; raw "fire and forget" is not available. The rule (D119) is that **every spawned task must be *consumed*** — either `await`ed, or joined by an enclosing `scope { }` — so no spawned task is silently dropped. A `spawn` used as a **statement outside a `scope { }`** (its handle discarded) is a compile error, **`V0014`**, in the shared front-end (mode checker) — so it fires identically on MSIL, JVM, and native. Inside a `scope`, a bare `spawn` statement is fine (the scope joins the task at exit); as an `await` operand or a binding initialiser it is consumed by construction. A spawned task that flows into a *value* position without an `await` is additionally rejected by the native backend at codegen (D-N-022). **A `spawn` is allowed only lexically inside a `scope { }` of the same function or lambda body; anywhere else it is the compile error `V0034`** (docs/68 §4). The scope is what joins the task, cancels its siblings and carries its failure; a lambda body needs a scope of its own, because a lambda may outlive an enclosing scope. A `spawn` statement whose handle is discarded outside a scope keeps its `V0014` (one diagnostic per spawn, never both). So the earlier idiom `val t = spawn f(); … ; await t` outside a scope no longer compiles; put it, and the `await`, inside a `scope`. (Broader consumption analysis — a `val` bound to a spawn but never awaited — is a tracked follow-up.)

**Status (D119).** The §7.4 guarantees are being implemented for real across MSIL and JVM in slices, not documented away. Shipped/landing state:
- **Structural (V0014)** — **shipped** (slice S2, D-progress-598): the shared front-end rejects a `spawn` used as a discarded statement outside a `scope`, closing the canonical fire-and-forget hole on all three backends. **V0034** widens this: every `spawn` outside a `scope` is rejected. Native additionally enforces the value-position case (D-N-022). Full consumption analysis (unused spawn bindings) is a follow-up.
- **JVM runtime** — genuine forked concurrency: each `spawn` forks a virtual thread under a `java.util.concurrent.StructuredTaskScope` (`ShutdownOnFailure`, JDK 21–23; JDK 24+ tracked in #2263), which joins all subtasks at scope exit, cancels siblings and rethrows on the first failure (slice S4).
- **MSIL runtime** — a BCL-only lowering (linked `CancellationTokenSource`, per-task fault→cancel continuation, `Task.WhenAll` join at scope exit, `AggregateException` propagation) that respects V0012 by keeping the join out of any protected region (slice S6, on the §7.3 token from S5).

**`Std.Task` on `--target native`.** The `Std.Task` surface (`makeScope`, `scopeSpawn`, `awaitAll`, cancellation tokens, the ambient token, `runWithin`) is provided on native by `lyric-stdlib/std/_kernel_native/task.l` over `pthread` threads (#8135). With no unwinding (D-N-003): a panic in a spawned action or a `runWithin` closure ends the process; `delayWithCancel` returns early on a cancelled token instead of panicking; `delay`, `delayWithCancel` and `awaitAll` block the calling thread and return a finished `Task`; `scopeSpawn` starts its action at once on its own thread and skips it if the scope was cancelled first; the ambient token is per thread and inherited by `scopeSpawn` children.

**`Std.Http` and cancellation on `--target native`.** A send given a `CancellationToken` (`HttpClient.sendWithCancel`, `sendWithCancelAsync`, `getWithCancelAsync`, `postWithCancelAsync` and the `*WithTimeoutAsync` wrappers) runs within the token's limits from the name lookup to the last body byte, over HTTP and HTTPS and across redirects (D605). The deadline of `makeCancelSourceTimeout` is one instant for the whole send, not an idle timeout; when it passes, the send ends with `HttpError.Timeout(url, durationMs)` (D612) and `isCancelled(token)` is already true. `cancelSource` or `cancelScope` from another thread ends the send at once with `ConnectionFailed(url, "request cancelled: cancellation was requested")`. A refused, unreachable or unresolved peer keeps its own cause. Sends without a token have no limit. No `Std.Http` send panics on a transport failure on native, so none needs `try`.

**Deadlines never fire early (D952).** On every target the token of `makeCancelSourceTimeout(ms)` reads as cancelled only once `ms` milliseconds have elapsed on the monotonic clock (`Std.Time.monotonicNanos`), `delay(ms)` and `delayWithCancel(ms, token)` complete no sooner than `ms`, and `runWithin(ms, f)` reports a timeout no sooner than `ms`. The .NET timers behind them count a millisecond tick clock and can end a few milliseconds early, so the dotnet kernels use a BCL timer only as a wake-up and re-arm it for what is left until the monotonic clock agrees; the JVM and native kernels compare against the monotonic clock directly. A non-positive `ms` is an already-elapsed deadline. On dotnet, `cancelSource` and `disposeSource` stop a deadline source's timer; the JVM and native deadlines are lazy checks with no timer, so what a disposed source's token reads after its deadline is unspecified there.

**`Std.Http` timeouts on every target (D612).** A send that ends because the deadline of its `makeCancelSourceTimeout` token passed is `HttpError.Timeout(url, durationMs)` on dotnet, the JVM and native, and `isCancelled(token)` is already true when it is reported (the JVM holds the report back until its lazy `System.nanoTime()` comparison agrees with the JDK timer). The JVM bounds the body read by the same deadline, as native does: the JDK request timeout ends at the response headers, so a watchdog closes a body stream that is still open at the deadline. Every other failure, a refused or unreachable connection included, stays `ConnectionFailed(url, message)`. .NET reports why a task was cancelled only as a cancellation, so there any cancellation that ends a send is `Timeout`; the JVM and native targets report an explicit `cancelSource` as `ConnectionFailed` with a message naming the cancellation.

**`Std.TcpHost` on the JVM (D611).** `Std.TcpHost` has the same `host*` surface on `--target jvm` as on dotnet (`_kernel_jvm/tcp_host.l`, over `java.net.Socket`, `ServerSocket` and `SSLSocket`): listen, accept, read, write, close, the I/O timeout, and server-side TLS (identity, minimum version, ALPN `h2` then `http/1.1`, mutual TLS). `hostConnect(host, port, connectTimeoutMs)` takes a connect timeout on every target (`0` = the operating system's own limit); an expired one is `Err(TransportFailed("connect timed out after N ms"))`.

**`Std.TcpHost` is fit to carry a server on dotnet and the JVM (D621).** `hostShutdown(conn)` (already on native) now exists on dotnet and the JVM: it ends a read or write blocked on `conn` from another thread without releasing the connection, and `hostClose` is still required. On the JVM a read fills a per-connection 16 KiB buffer in place (no per-call stream or buffer allocation beyond the returned slice; one read returns what has arrived, up to `maxBytes` and at most 16 KiB), and the write timeout of `hostSetIoTimeout` is enforced by one shared watchdog instead of a thread per write: a write of at most 64 KiB must complete as a whole within the limit, a larger write gets a fresh window per 64 KiB chunk, and a timed-out write closes the connection with `Err(TransportFailed("write timed out: ..."))`. Reads on one connection must not run concurrently with each other, nor writes with each other. The listen backlog is 128 on the JVM and native and the operating system's SOMAXCONN on dotnet. The JVM `Std.TcpHost` no longer imports `Std.HttpServer`; the server `SSLContext` helpers live in `Std.TlsServerContext` (re-exported by the JVM `Std.HttpServer`).

The redesign in `docs/68-structured-tasks-sketch.md` is partly implemented: `spawn` only inside a `scope` (D165) and the `Task[T]` handle type (D166). Until a backend's runtime slice lands, that backend keeps the interim behaviour (MSIL: `spawn` exposes the hot `Task<T>`, `scope` is a lexical block). See D119 for the full mechanism. On MSIL a `spawn` of a free `async func` is concurrent exactly when the callee suspends on a real `Task`: `Std.Http`'s free async functions (`getAsync`, `postAsync`, `sendAsync`, the `*WithCancelAsync` variants, `HttpResponse.bodyText`/`bodyBytes`) await the underlying `HttpClient` task without blocking a thread (#5608), so two requests started from one thread overlap. An `async func` declared inside an `impl` or as a record method is still lowered as an ordinary synchronous method on MSIL, so a call through it, such as `defaultClient().get(url)`, blocks until it finishes. `spawn e` has the built-in type `Task[R]` (`R` the callee's result; `Task[Unit]` for a `Unit` callee), written the same way in a parameter, `val`/`var` or `List[Task[R]]` annotation; `await t` of a `Task[R]` is `R`. A `Task[R]` is assignable to the bare `Task` of an `extern type Task` and a bare `Task` to `Task[Unit]`. A generic called with a handle is specialised over `Task[R]` (on `--target dotnet` the CLR `Task<R>`, or `Task` for `Unit`; on `--target jvm` the `Future` the scope's executor returns), so a generic `@externInstance` binding such as `Task.Wait` takes the handle as its receiver. A handle is the way to hold a task, since a direct call awaits in place (§7.1). The `Std.Task` API (`waitFor`, `isDone`, `cancel`, `awaitAll` over handles) and the rule that handles cannot escape their scope (V0037; V0035 is the verifier's) are the remaining slices of docs/68.

**Every `spawn` is inside a `scope { }` (`V0034`), so on the JVM every spawn forks onto a virtual thread** (the earlier degenerate-synchronous behaviour of a `spawn` outside a scope, D119/D120, can no longer be written). On error paths, a Throwable escaping a `scope` body interrupts outstanding spawned tasks (`shutdownNow`) and propagates immediately rather than waiting for them to finish (D-progress-652).

**`--target native` (D-N-021, D-N-022):** `spawn f(...)` runs `f`'s
body hot until its first suspension and binds the (possibly still
incomplete) task; a later `await` on that binding parks the awaiting
task until it completes, and spawned tasks genuinely interleave under
the runtime's cooperative scheduler (the async leaves inside an async
body: `Std.Time.sleepMillis` suspends only the calling task, and
`Std.Process.runCapture` captures its subprocess without blocking the
other tasks, D-N-023; an in-coroutine call is a call of the
`Std.Process.runCaptureAsync` twin, D1041).
`scope { }` is a lexical block whose ARC releases and `defer` blocks
run at scope exit. Of the guarantees above, completion-before-exit
holds when every spawned task is awaited (the compiler rejects a task
flowing un-awaited into a value position); sibling cancellation and
failure aggregation are not applicable on native — a failing task
aborts the process (panics abort, D-N-003).

**Multi-threaded scheduler (D217, D404).** A native program runs
coroutines on as many threads as the processors it may use (at most
256), or on `N` threads when started with `LYRIC_ASYNC_THREADS=N`: a
`spawn` queues its task for a worker instead of running its body on the
spawner, an awaited call still runs hot on the caller, and a suspended
coroutine resumes on whichever thread completes what it waits for.
`scope`, `await` and the completion-before-exit rule are unchanged.
Each scheduler thread keeps its own queue of ready tasks and idle
threads take work from the others (D403); when every thread is busy and
the spawner's queue already holds work to take, a `spawn` runs its body
on the spawner until its first suspension, as the cooperative scheduler
does. Which thread runs a task, and in what order ready tasks run, is
unspecified.
Inside an `async func`, a socket accept, read or write through
`Std.TcpHost` (plain TCP) waits on the scheduler's I/O reactor (D405):
only the calling task waits for the socket to become ready, so idle
connections do not hold scheduler threads. TLS connections, connect, file
I/O and `when:` barrier waits still block their thread (#8811).
Tasks running at the same time may share mutable state only through
`protected` types; collections and record `var` fields are
unsynchronised.
`LYRIC_ASYNC_THREADS=1` selects the cooperative single-threaded
scheduler; wasm32 always uses it.

**What a spawned task may share (D404).** A spawned task runs at the
same time as its spawner on every target, so the compiler checks what
crosses a `spawn`. A type is **`Send`** when tasks can share one value of
it without a race: the primitives (`String` included), `Unit` and enums;
a distinct type or range subtype over a `Send` type; a tuple, nullable,
`array[N, T]`, `slice[T]` or `buffer[T]` of `Send` elements; a record,
exposed record or opaque type with no `var` field whose fields are all
`Send`; a union whose case fields are all `Send` (so `Option[T]` and
`Result[T, E]` follow their arguments); every `protected type`; a
`Task[T]` handle of a `Send` `T`; and a type parameter bounded
`where T: Send`. Collections (`List`, `Map`, `Set`) and other host
objects, records with a `var` field, interfaces, function values and
`NativePtr` are not `Send`. Like `Plain`, `Send` is computed from a
type's structure: it is valid in `where` clauses, and `@derive(Send)` is
**T0172**. A kernel that binds a host type built for sharing between
threads (`CancellationToken`, a concurrent queue), or a record that
guards its state with the runtime's locks, marks it `@sendable`, with an
`@axiom("...")` on the declaration or its package saying why (docs/17
audits it); `@sendable` on any other declaration, or without an axiom, is
**T0227**.

- **T0225** — an argument of a spawned call, or its receiver, whose type
  is not `Send`, or that is passed `out` or `inout` (the task would
  write the spawner's variable while the spawner runs). A `spawn` of a
  call through a function value is T0225 too, since its captures cannot
  be checked: spawn a named function. The message says which part of
  the type is not `Send`; share the value through a `protected type`,
  pass an immutable copy (a slice), or build it inside the task.
- **T0226** — the spawned function, or a function of the same package it
  calls directly or transitively, reads a module-level `val` whose type
  is not `Send`. The message names the value and the call chain. Keep
  such state in a `protected type`. Calls into other packages are not
  followed (#8807), and closures run by `Std.Task` or `Std.Parallel`
  are not checked (#8808).

```
async func total(xs: in slice[Int]): Int { ... }
async func fill(xs: in List[Int]): Unit { ... }

async func run(xs: in List[Int]): Int {
  scope {
    val a = spawn total(xs.toArray())   // a slice is Send
    val b = spawn fill(xs)              // T0225: List[Int] is not Send
    await b
    return await a
  }
}
```

### 7.5 Protected types

```
protected type BoundedQueue[T] {
  var items: array[100, T]
  var count: Nat range 0 ..= 100

  invariant: count <= 100

  entry put(item: in T)
    when: count < 100
  {
    items[count] = item
    count += 1
  }

  entry take(): T
    when: count > 0
  {
    count -= 1
    return items[count]
  }

  func peek(): T?
    when: count > 0
  {
    return if count > 0 then Some(items[count - 1]) else None
  }
}
```

Semantics:
- A `protected type` wraps state with structurally-enforced mutual exclusion. There is no way to access the state without going through an `entry` or `func`. A field of a protected type is read or written by name only inside the type's own members (`entry`, `func`, invariant, and `impl` methods, §7.5 below): `c.total` or `c.total = 5` on a `Counter` anywhere else, in the declaring package or an importing one, is **T0221**, since it would bypass the instance lock (D305, #8672). A member reads its own fields by bare name or through `self.`, and may read the same type's fields through another value of that type; a contract clause may name them too, since it states a property rather than accessing state.
- `entry` operations are exclusive (one at a time), may have a `when:` barrier (caller blocks until barrier is true), and may mutate state.
- `func` operations are exclusive too — **[OPEN: should we allow concurrent reads? See 06-open-questions.md]**.
- Barriers are re-evaluated whenever any operation completes.
- Every `entry` and `func` holds the instance lock for its whole body: `Monitor.Enter`/`Exit(this)` in a `finally` on `--target dotnet`, a `synchronized` method on `--target jvm`, a `lyric-rt` monitor on `--target native` (#7363). A member's `requires:` clauses are checked before its `when:` barrier is waited on, so a precondition that fails fails at once instead of waiting (docs/08 §8.2). An `entry` or `func` whose `when:` barrier is false waits on that lock (`Monitor.Wait` / `Object.wait`, which release it), and every `entry` and `func` of a type with a barrier wakes all waiters on exit (`Monitor.PulseAll` / `notifyAll`, normal or exceptional exit), so each barrier is re-tested after every state change, whichever kind of member made it (#7384). Because the body runs under the lock, a protected `func` cannot be `async` or declare its own type parameters (`T0135`). On `--target native` the lock is a monitor in `lyric-rt` (a reentrant mutex and a condition): a false barrier waits on it with `lyric_mutex_wait`, which releases every nested level, and every member of a type with a barrier wakes all waiters on exit (D276, #8154).
- The invariant is checked after every entry/func returns control to the caller.
- `return` (including from inside nested `if`/`match`/`while`, not only as the body's literal last statement) and `?` are fully supported inside `entry` and `func` bodies on both the MSIL and JVM backends, routing correctly through the member's lock-release path (D-progress-771, #7363).
- `entry` and `func` member BODIES are fully type-checked like ordinary function bodies (D-progress-772, #6481): the protected type's fields are in scope as locals (a `let`/immutable field rejects writes with T0087; a parameter shadows a same-named field, and so does a `val`/`var`/`let`, a `match`-arm or `for` binding, or a lambda parameter, for the rest of its own scope — `var total = 100; total = total + 5` in a member of a type with a `total` field updates the local, and `self.total` still names the field — identically on every target, #8264; the type's `invariant:` is about its state, so it reads the field even in a member whose parameter shares the name), and ill-typed bodies are rejected at check time (T0070/T0020/T0043) instead of reaching the backends. Both field spellings are checked — the bare name (`count = v`) and the `self.` receiver form (`self.count = v`, D-progress-773, #6485); an unknown `self.<name>` in a member body is a T0020.
- A member body may call a SIBLING member of the same protected type — by bare name (`doubled()`) or through `self.` (`self.doubled()`) — including an `entry` calling another `entry`: the lock wrappers are reentrant on every target (CLR `Monitor`, JVM object monitors, and a recursive `pthread` mutex on `--target native`, which deadlocked on a sibling call before #7457), so the nested acquisition is a no-op (D-progress-776, #6483). The same shadowing rule as records and impls applies: a same-named free function loses to the sibling member (#6489).
- A protected type may implement an interface with `impl Iface for P { … }` (D-progress-1009, #7457). Each impl method becomes one of `P`'s own locked members, exactly like an `entry`: it holds the instance lock for its whole body, sees `P`'s fields by bare name and through `self.`, may call `P`'s other members (the lock is reentrant), wakes barrier waiters on exit when `P` has any `when:` barrier, and re-checks `P`'s invariant; the interface's own `requires:`/`ensures:` clauses still apply. A call through an `Iface`-typed value dispatches to it on `--target dotnet` and `--target jvm`; on `--target native` it dispatches through the vtable, whose slots point at the entries' lock wrappers. The impl must be declared in `P`'s own package and name `P` directly as its target (not through an `alias`), neither `P` nor the impl may be generic, and an impl method may not share its name with one of `P`'s own `entry`/`func` members or with a method of another impl for `P` (both would be the same locked method) — each is **T0136**. An `async` or method-generic impl method is **T0135**, as for a protected `func`. An impl method's signature may mention a bare `Self` — as a parameter or a return (`Self` nested in a type argument is T0236, §2.12) — on `--target dotnet` and `--target jvm` (D-progress-1013, #7550): the elaborator keeps `Self` unsubstituted in the moved entry's signature, so both targets erase it to `object`/`Object` exactly as they erase the interface slot itself, and the call result narrows back to the concrete receiver's type. `--target native` erases a BARE `Self` (a parameter, a return, or the implicit receiver's own type) to a pointer-width raw pointer in the interface's own vtable slot signature and substitutes it to the concrete protected type in the moved entry's own signature (#7585, D-progress-1016); a call dispatched through the interface unboxes a `Self`-typed argument and reboxes a `Self`-typed return, matching the "narrows back to the concrete receiver's type" behavior above.
- An `entry` or `func` (and an impl method moved into the type, above) may declare `out` and `inout` parameters, which take the caller's place by reference exactly as an ordinary function's do (§5.2): the arguments, named ones included, are evaluated in source order (D171), and an array element is copied in and out (D179). The member's own reads and writes of such a parameter happen while it holds the instance lock, after a `when:` barrier wait included; the caller's place receives the parameter's final value when the call returns, and that store is not part of the protected operation. A place that other threads also use therefore needs its own protection: make it a field of the protected object, reached only through its members. A member may pass its own field, or its own `out`/`inout` parameter, on by reference. A call through an interface value implemented by a protected type passes the place through the interface as for any implementer. This holds on `--target dotnet`, `--target jvm` and `--target native` (#8184). Only the receiver may not be `out`/`inout` (**T0165**).
- A protected type's members are told apart by name alone, so a protected type cannot overload them: two `entry`/`func` members of one name are **T0209** whatever their parameter counts (a record's methods may be overloaded by parameter count). The .NET lowering keys a protected member by name, so the second declaration's calls would otherwise bind to the first (#8104).
- **A `pub` protected type is usable from another package (D295, #8261).** An importing package constructs it as the declaring package does (`Counter()`, `Counter(total = 40)`, `Slot(v = "x")`; a field without an initialiser is an argument, a field with one may be left out) and calls its `entry` and `func` members, with `in`, `out` and `inout` parameters, defaulted parameters and named arguments, on `--target dotnet` and `--target jvm`; a restored dependency (a library built on its own and read through its contract metadata) and a sibling package of one project behave alike. The contract metadata carries a `pub` protected type as a `protected` declaration holding its fields (name, type, initialiser, in declaration order) and one bodyless head per `entry` and `func`; the `when:` barriers, the `invariant:`, the member bodies and the field-level annotations stay in the declaring package, where the lock, the barrier wait and the invariant check run inside the compiled member. A member's parameter default is carried as a call of the thunk the declaring package compiled it into, as a record method's is (D168). A field is reachable by name from outside the type's members, in the importing package as in the declaring one, which bypasses the lock; that is a gap in the field-privacy rule above, tracked in #8672, not something the export grants. A package-private protected type is exported as an opaque anchor, so its name can appear in a signature (`T0212` keeps it out of a `pub` one) but the type cannot be constructed elsewhere (**T0100**).
- A protected type may declare type parameters, as `BoundedQueue[T]` above does (#7830). Its fields and member signatures may use them, and one declaration serves every instantiation (`Chan[Int]`, `Chan[String]`, `Chan[Point]`). Construction is checked like a record's: field names and field types are verified (T0101, T0104), and the type arguments are inferred from the field arguments (`Cell(value = 1)` is a `Cell[Int]`) or taken from the expected type (`val s: Slot[String] = Slot()`). On `--target dotnet` it lowers to a reified generic class, like a generic record (docs/43); on `--target jvm` its type parameters erase to `Object`, like a generic record's, and a read through an instantiation is cast back. Exclusion, `when:` barriers and the invariant behave exactly as for a non-generic protected type. An `impl` for a generic protected type is still **T0136** (above). On `--target native` each instantiation is its own heap layout (the fields with the type arguments substituted, plus the lock buffer), and its members are generic functions instantiated per use, so the semantics match the other targets (#7864, D176).

### 7.6 Raw locks

There are no raw locks, no `Monitor.Enter`, no `lock` statement. Code that genuinely needs them must use a `@axiom` boundary to call into .NET primitives. This is intentional friction.

## 8. Error handling

### 8.1 Two error mechanisms

Lyric distinguishes:

- **Recoverable errors**: returned as `Result[T, E]`. Callers must explicitly handle or propagate via `?`.
- **Bugs**: contract violations (precondition, postcondition, invariant), array bounds violations, integer overflows, unwrap on `Err`/`None`. Bugs always abort the enclosing task or protected entry; they are not normally caught.

There is no `raises:` clause on function signatures. Recoverable errors are encoded in the return type. Bugs are uniform across the language and propagate the same way regardless of source.

### 8.2 Bug propagation

A `Bug` raised in:
- A regular function: propagates up the stack until caught by `try { ... } catch Bug as b { ... }` or until it terminates the thread.
- An `async` task: propagates to the task's awaiter; if not awaited, the runtime logs and surfaces it via the structured scope.
- A protected entry: aborts the current entry call without committing state changes. The protected type's invariant is verified to still hold (if not, the program terminates — invariant violation in a protected type is unrecoverable).

`catch Exception as e` is a synonym for `catch Bug as e`: both catch every panic, on every target. A caught `Bug` exposes `b.message` and `b.typeName`, both `String`s and never null. When the host exception carries no message (many JDK exceptions, e.g. `java.net.ConnectException`, have a null `getMessage()`), `--target jvm` falls back to the exception's `toString()`, the analogue of .NET's never-null `Exception.Message`.

`try`/`catch` exists for catching `Bug`s when absolutely needed (top-level handlers, test runners, robustness boundaries). Catching `Bug`s in normal application code is a smell; the compiler emits a warning.

In value position, `try { ... } catch ... { ... }` is an expression: every
handler must produce a type compatible with the `try` body's type, or the
program is rejected at compile time (**T0067**). Diverging handlers (a body
of type `Never` — e.g. a re-`throw` or `panic`) are exempt, as are
statement-position `try` blocks whose value is discarded (`Unit`).

A shape that hid behind a type parameter (`func wrap[T](v: in T): T` whose try body yields `v` and whose catch arm yields `Unit`) reached the backends until type parameters became rigid (D331); it is now **T0067** at the generic definition like any other. The MSIL backend keeps **F0025** and the JVM backend **J004** as backstops for a mismatch the checker cannot see: a catch arm that yields `Unit` beside a value-producing try body cannot be routed through the shared result slot, so it is rejected at code generation rather than silently leaving the slot at its zero-initialised default.

### 8.3 Result and panics

```
val result: Result[Account, TransferError] = transfer(from, to, amount)
match result {
  case Ok(account) -> ...
  case Err(InsufficientFunds) -> ...
  case Err(...) -> ...
}

// Or propagate:
val account = transfer(from, to, amount)?

// Or assert (raises Bug on Err):
val account = transfer(from, to, amount).unwrap()
```

`unwrap()` on an `Err` raises a `Bug` (`UnwrapOnError`). Use it only when the call cannot fail by construction.

## 9. Modules and packages

### 9.1 Package declaration

A package corresponds to a directory. All `.l` files in the directory share the same package; the `package` declaration at the top of each file must match.

```
package Account
```

A package of several files is compiled as the union of its files' own parses (docs/19, D180). Each file must parse on its own; its diagnostics name its own path and position. A file whose `package` declaration names another package than its manifest entry is **B0013**, in a package of one file too (a single file built on its own is named by its own declaration); a file with items, file-level annotations or imports but no `package` declaration is **P0020**; a file holding only comments contributes nothing. The package's imports are the union of its files' imports; an alias two files bind to different packages is each file's own (a renamed selective import bound two ways is **T0148**). Its file-level annotations are the union of its files' file-level annotations, an annotation written in several files counting once; a file that writes none takes the package's. Two files that declare different verification levels (§6.4), or the same annotation with different arguments, are **B0014**; `@pure` in one file and `@io` in another is **Y0009** (§9.4). `@contract_source`, `@test_module` and `@bench_module` change how the whole unit is parsed or compiled, so every file of a package carries each of them or none does (**B0014**). A file-level `@cfg` is the exception: it gates its own file only, decided against the build's features and target, and a file it turns off contributes no item or import (its other file-level annotations still describe the package). Comments in a file's header are comments: a `/* ... */` there hides what it holds wherever its delimiters sit, annotation lines included. A name declared in two files of a package is **T0001**, against the later file.

A package name comes from one dependency only. Two dependencies (path, workspace, git or registry), or a dependency and the project itself, that declare a package of the same name are **B0065**, naming both: a package is found by its name, so a consumer could not tell which one it means. A dependency reached twice through the same directory is one dependency and is not counted twice.

A package's interface records, for each restored dependency its package imports, the dependency's version and a hash of its public surface (its exported declarations, their signatures and contracts; not the compiler that built it, its code or its linkage). A build that restores a dependency whose surface differs from the recorded one warns **W0044**, naming the package, the dependency, both versions and what to do. Any change to the surface warns, an added declaration included, since the recorded surface is compared whole. A dependency that ships in the compiler's own library directory is neither recorded nor checked, and an artifact that records nothing is not checked.

A build consumes a restored library only through its package interface, which must be format 22 or later for a `.NET` library (D1696) and format 16 or later for a JVM one. A library with no interface, or one written in an older format, fails the build with **I0014**, naming the format found and the one needed: rebuild and republish the library, then restore it.

Sub-packages live in subdirectories: `account/` is package `Account`, `account/internal/` is package `Account.Internal`. In a project, a sub-package is its own `[project.packages]` entry, and its parent entry's directory leaves the sub-package's directory out; a subdirectory that is no entry of its own holds more files of the parent package.

**Packages of one project may not import each other (B0020, D1460).** When the packages a `lyric.toml` lists form an import cycle (`A` imports `B`, `B` imports `A`, or a longer ring; a package that imports its own package, as a merged `@test_module` does, is not a cycle), the build stops before any package is checked, on every target and for every command that checks a project (`build`, `run`, `test`, `check`, `prove`), with `error[B0020]: circular intra-project package dependency: A, B import each other`, naming every package of the cycle; move what they share into a package both import. A package is checked after the project packages it imports, whatever order the manifest lists them in (D1459); the manifest's order still selects the entry point.

### 9.2 Imports

**Lyric package imports:**
```
import Money                        // whole package
import Money.{Amount, Cents}        // selected names
import Std.Collections as Coll      // alias
```

Wildcard imports (`import Money.*`) are not permitted. A dotted path always names a package: `import Time.Instant` imports the package `Time.Instant`, not the name `Instant` from `Time` (write `import Time.{Instant}` for that). An import of a package that no source, dependency or standard library module provides for the build's target is **T0279**, reported at the import whether or not any name of it is used. `import extern` names a host type and is not checked this way.

**Which names an import makes visible (D141).** A name used bare (unqualified) must be declared in the current package, be in the prelude below, or be made visible by one of the file's imports:

- A whole import (`import Money`) makes every name of `Money` visible bare, and every name of each package `Money` re-exports (`pub use P`, §9.3), transitively. What `Money` merely imports stays `Money`'s (D311, docs/70 §4.3): a name a file could reach only through it is **T0020** (**T0010** in type position), whose hint names the declaring package to import. `Money`'s own selective and aliased imports reach no further than `Money`.
- A selective import (`import Money.{Amount, Cents}`) makes only the listed names visible bare. Listing a union or enum type makes its cases visible too, so `import Shapes.{Shape}` lets a match write `case Square(n) ->`. A listed item can be renamed (`import Money.{Amount as Amt}`, D160): `Amt` is then the bare name for `Money.Amount` everywhere a bare name can appear, in calls, values, constructors, type references and pattern heads, and `Amount` itself is not visible bare. A renamed union or enum's cases are reached through the new name (`Shp.Circle(r = 1)`, `case Shp.Circle(r) ->`), and bare in a pattern matched against a value of the type, as always. A parameter, local or pattern binding named `Amt` hides the rename within its own scope only. The new name must not also be a declaration or union/enum case of the current package, another import's bare name, a public name or case of a package imported whole, a package alias, or the first segment of an imported package's path (**T0148**). A listed name (renamed or not) that the imported package does not declare is **T0210** ("package Geo declares no 'Pointy', so it cannot be imported"), reported at the import item with a did-you-mean hint where one name is close, drawn from the package's own names and those it re-exports: `import Geo.{Pointy}` when `Geo` declares `Point` (#7926). The check is about declaration, not visibility. A name the package re-exports from a package it imports counts as declared. A qualified reference through a package the file imports (`import P`, `import P as A`) that no dependency provides, such as an import left behind by a stale restored dependency, is **T0215** ("package P is imported but no dependency provides it"), reported at the reference; it never falls back to a same-named function of another package (#7989). The check does not apply to `Std.*` packages, which the toolchain supplies whether or not their sources were loaded, so a missing standard-library package is not reported this way. A restored dependency's signature types resolve in the dependency's own scope, which includes the packages its imports import (the kernel re-export idiom, `Std.Uuid` reaching the `Uuid` host type), so a same-named type the consumer declares neither captures nor satisfies them (#7372). The T0210 check is deliberately lenient: a package whose source the checker was not given, such as a host binding, and a package that holds an extern package, a fixture, an error item or a destructuring `val` (whose members the checker cannot enumerate) are never diagnosed.
- An aliased import (`import Std.Collections as Coll`) makes no name visible bare; its names are written `Coll.newList()`.

**Imports are per file (docs/70 §4.1).** In a package of several files (docs/19), each file's own imports decide which names that file may use; the package's declarations are visible in all of its files. A file's aliases and renames (`import P as Q`, `import P.{f as g}`) apply to that file only, and its renames and selective imports are checked against its own imports (**T0148**, **T0210**). A name a file can use only because a sibling file imports it (a bare name, a type, a qualified `P.x` whose package only the sibling imports, an alias or rename only the sibling binds, or an `import extern` name) is **T0219**, reported once per name and file at its first use: `'joinList' is not imported by this file; only `import Std.String as Str` in verifier/vcgen.l makes it visible, and a file's imports are its own: add `import Std.String as Str` to this file`. The error names the sibling file and the import to add; adding it is the whole fix. Two files may therefore give one bare name, rename or alias different meanings: each file's use means what that file imports. A synthesised declaration (one with no source position, such as a derive's output) is checked against the union of the files' imports.

**Spliced template code (D1636).** The advice and contracts of a `from` aspect instance (§14) and the members of an `include`d wire template (§10.6) are part of the consumer's program, but their names resolve by the file that declares the template: the consumer's package, plus that file's imports, aliases and renames included. The consumer's own code sees none of them: a name only the template imports is **T0020** there, as if the template did not exist. Visibility is unchanged, so a template can use only what the consumer's package could import (`pub`), and an error in spliced code is reported in the template's file and line. For a template read from a restored library's interface, which has no source file, it is reported at the `from` or `include` that asked for it, naming the template's package.

A package's qualified names include what it re-exports (#7799): `Coll.newList()` resolves although `newList` is declared by `Std.CollectionsHost`, which `Std.Collections` re-exports with `pub use Std.CollectionsHost`. A name the package declares itself wins over one it re-exports; one it merely imports is not among its qualified names. On `--target native` a path written through a re-exporting package, or through an alias of it (`import Lib as L`, `L.configFromEnv(...)`), names the re-exported function, constructor, type, case or dot-named function through any chain of `pub use` (#9136).

A package's names can always be written qualified by its full path or alias (`Money.Amount`, `Coll.newList()`), whatever the import form. Only a package the file imports itself can be named this way: one an imported package imports, or re-exports, is not (`Std.CollectionsHost.List` needs `import Std.CollectionsHost`). A bare name that exists in some loaded package but is not visible is **T0020** (**T0010** in type position), with a hint naming the declaring package and how to import it, for example `unknown name 'otherY' (declared in PkgY; add import PkgY or import PkgY.{otherY})` or `unknown name 'fromY' (declared in PkgY, imported as Y; write Y.fromY)`. A name hidden this way never takes part in the ambiguity check (**T0123**, §3.1): `import A as QA` plus `import B` lets a bare `X` mean `B.X` even when `A` declares `X` too. A name declared by a package the file imports directly shadows the same name from a package it reaches only transitively; two packages reached only transitively that both declare a bare name used in the file are **T0123**, like two direct imports.

**Implicit prelude.** `Option` and `Result` (both declared in `Std.Core`), with their cases `Some`, `None`, `Ok` and `Err`, are visible in every file without an explicit `import Std.Core`. No other package is implicitly visible. The kernel/host re-export idiom is a `pub use`: `Std.Collections` re-exports `Std.CollectionsHost`, which declares `List` and `newList`, so a file that imports `Std.Collections` whole uses them without naming `Std.CollectionsHost` itself.

**A call resolves to what the type checker resolved it to (D-progress-1024, #7508).** A handful of bare names — `newList`, `newListWithCapacity`, `newMap`, `newSet`, `mapGet`, `tryGetValue`, `dictGetKeys`, `dictGetValues`, `stringToUtf8Bytes`, `charToString`, `catch`, `hostGetCommandLineArgs` — are implemented by a genuine `Std.*` function (most declared in `Std.CollectionsHost`/`Std.Collections`) that each backend ALSO emits as a fast intrinsic instead of a real call, because the two are behaviorally identical. Following the ordinary scope rules above, a package's own declaration (or a bare-imported NON-`Std` package's declaration) of one of these names is what a bare call reaches — never the intrinsic — and a call that genuinely resolves to the `Std` function (bare or qualified) keeps using the fast intrinsic path. A smaller set of names — `println`, `print`, `panic`, `assert`, `toString`, `default`, `expect`, `format1`–`format4`, `hashCode`, `__lyric_protected_wait`, `__lyric_protected_notify` — are true language built-ins with no ordinary Lyric signature at all (`println`'s argument is polymorphic over any type; `panic` returns `Never`); a non-`Std.*` package's `func`/`pub func` declaration under one of these names is rejected outright as **T0140**, rather than silently shadowing or being shadowed by the built-in. A `Std.*` package may still declare one of these reserved names for its own distinctly-typed purpose (`Std.Console.println(s: String)`, reachable only qualified, per the whole-import rule above) — that declaration is a genuinely different function from the polymorphic built-in, and a qualified call to it is never intercepted.

**Unimported type as a call receiver (#7345).** A dotted type-associated-function call (a top-level `func Type.method(...)` declaration, called as `Type.method(...)`) whose receiver names a real type declared by a package outside the file's import closure (and outside the `Std.Core` prelude above) is **T0020**, e.g. `unknown name 'RestClient' (declared in Std.Rest; add import Std.Rest)`, reported at check time rather than deferred to a target-specific runtime failure (MSIL threw "unsupported method" from the receiver's erased dispatch stub; JVM threw `NoClassDefFoundError` naming the type under the CALLING package). The diagnostic fires only when the name is otherwise unresolved from the current scope; a type reachable through the current package, an import, or the prelude above type-checks exactly as before.

**Names that resolve to nothing, or to the wrong package (D280).** An uppercase receiver of a dotted call (`Nothing.frob(1)`) that names no declaration in any loaded package, and no package, import alias or generic parameter either, is **T0020** at check time (it used to pass the checker and fail in each backend's code generation). A qualified type (`Pkg.Widget`) resolves only to a type declared by `Pkg`, or re-exported by it through its own imports; a qualifier naming a different package, or no package at all, is **T0014** even when some other visible package declares a `Widget` (an extern type named under its host namespace, `System.Text.StringBuilder`, is unaffected). A method call on a union or `Option`/`Result` value (`o.isSome()`) binds to a plain function of that name by its first argument only when the file can call that function bare under the rules above; a function declared in a package the file does not import does not make the call valid (**T0113**). A dependency whose own signatures or impls do not resolve is **T0211**, reported once per dependency, instead of leaving its unresolvable types for code generation to meet.

**Package-qualified references (#7495).** Qualifying a name with its package does not bypass the import rule: a package-qualified path (`Std.Rest.RestClient.create(url)`, `Std.Rest.ping()`, `Std.Rest.SomeEnum.Case`) whose qualifier names a package outside the file's import closure (and outside the `Std.Core` prelude) is **T0020**, e.g. `unknown name 'Std.Rest.RestClient' (package Std.Rest is not imported; add import Std.Rest)`. A qualified VALUE or CALL path (an expression) must name a package the file itself imports (#7799): writing a host package that is only reached through an imported package's own imports (`Std.CollectionsHost.newList()` after `import Std.Collections`) is the same T0020, since the backends resolve a qualified callee from the file's own imports; write `Std.Collections.newList()`, `Coll.newList()` or import the host package. Type positions and pattern heads keep the transitive reachability test. The check applies only when the qualifier names a Lyric package the build actually loaded; a host path used through auto-FFI (`System.Console.WriteLine(...)`) and a local whose field chain happens to spell a package name are unaffected.

**The same rule applies to type positions and pattern heads (#7548).** A qualified TYPE reference — `val c: Std.Rest.RestClient`, a parameter/field/return type, or a generic type argument (`List[Std.Rest.RestClient]`) — is subject to the identical T0020 (same message shape, same transitive-reachability test, same `Std.Core` exemption) when its qualifier names a package outside the file's import closure. A qualified PATTERN head (`case Std.Rest.Kind.A -> ...`, matching a union or enum case) gets the same T0020 when the case's actual declaring package is unreachable, even though the qualifier structurally matches the scrutinee's own union/enum (#6287 Phase B's tier A/B check, which validates the qualifier's SHAPE against the scrutinee, not its reachability). In both positions, naming a package-private type (or a private union's case) is **T0097** instead, whether or not the declaring package is imported — identical to the call-receiver rule above. This T0097 fires for a **bare** pattern head too (`case A -> ...`), not only a qualified one (#7591): a bare head is resolved against the scrutinee's own type regardless of import (see §9.2), but a scrutinee typed as another package's private union/enum/record does not make that type's case or head nameable — a `pub` wrapper function can return such a value with no diagnostic at its own call site, so the bare pattern head is often the first point that names it. A bare head never gets the T0020 reachability check: matching the scrutinee's own type already means that type is reachable, whatever the file imports.

**External type imports:**
```
import extern System.Net.Http.{HttpClient, HttpRequestMessage as ReqMsg}
import extern java.lang.{Math as JMath}
import extern System.DateTime
```

`import extern` imports types from external (host runtime) packages. The FQN specifies the host namespace; imported names can optionally be listed within a selector group `{ ... }` or imported directly as a single FQN (e.g. `import extern System.DateTime`). Type binding and resolution are fully supported. External imports are scoped to the importing package and do not re-export by default.

### 9.3 Re-exports

```
pub use Money.{Amount}      // re-exports Amount as part of this package's contract
pub use extern Docker.DotNet.{DockerClient}  // re-exports external type (D116 Q47-004)
```

Re-exports surface a name from a dependency (Lyric or external) as if declared in the current package. Useful for facade packages. External re-exports make the external type part of the public API surface; consumers depend on the host runtime's availability.

`pub use P` re-exports the whole package `P` (D309): it imports `P` as `import P` does, and a file that imports the re-exporting package whole sees `P`'s names bare too, through any chain of re-exports. A selective import of the re-exporting package lists them as well: `import Std.Collections.{newMap}` makes the `newMap` that `Std.CollectionsHost` declares visible. A qualified name through the re-exporting package (`Coll.newList()`) resolves to the re-exported declaration. Re-exports are recorded in the package's interface (`reexports`), so a restored dependency's re-exports carry over. 

`pub use P.{a, b}` re-exports those names of `P` and no others (D1686). A file that imports the re-exporting package whole sees them bare; a selective import of it may list them, and a qualified name through it resolves them. A listed union or enum brings its cases. The names travel through further re-exports, whole or by name, and are recorded in the package's interface. A name `P` does not declare is **T0210**, and a name imported directly shadows the same name seen through a re-export. A dotted path names a package (§9.2), so `pub use P.x` re-exports the package `P.x`, never the name `x` of `P`. A re-export cannot rename: `pub use P.{a as b}` and `pub use P as Q` are **T0278**.

### 9.4 Package classes and layers (`@pure`, `@io`, `[layers]`)

**Package classes (D149).** A package may declare, on its `package` line, whether it performs I/O:

```
@pure
package Money

@io
package Customers.Store
```

`@pure` means the package's functions compute their results from their arguments alone: no I/O, no clock, no randomness, no shared mutable state. A function inside a `@pure` package may be marked `@io` individually (`@io pub func now(): Instant`); that function, and only it, is the package's I/O surface. `@io` on a package means it performs I/O. Every stdlib and first-party library package declares one. The class is recorded in the package's contract metadata (`"purity"`), and a function's `@io` rides in its contract signature, so both survive compilation. A package-level `@pure` or `@io` takes no arguments, a package is not both, and all files of a package agree (**Y0009**). The package-level `@pure` is distinct from the function-level `@pure` of §6.3, which marks a function callable from a contract clause.

**Layers.** A manifest may assign its own packages to layers and say which layers each may import:

```toml
[layers]
preset = "ui"                     # optional

[layers.packages]
"Customers.Domain"    = "domain"
"Customers.*.Logic"   = "logic"   # * matches one dotted segment

[layers.rules]                    # custom layers, or replacements for a preset's
core = { may_import = ["core", "pure", "Acme.Util"], may_not_import = ["Acme.**"], async = false }
```

A rule's `may_import` lists layer names, the classes `pure` and `io`, and package patterns (an entry starting with an upper-case letter); `may_not_import` lists package patterns; `async` (default `true`) says whether the layer may declare `async func`. A rule may also be written as a `[layers.rules.<name>]` sub-table; naming a rule twice is an error, as is any unknown key in a `[layers]` table. In a pattern, `*` matches one dotted segment and a final `**` matches one or more. When several `[layers.packages]` entries match a package, the most specific wins (more literal segments; an exact name beats any pattern); equally specific entries naming different layers, and an entry matching no project package, are **Y0009**. A package may instead declare its layer in source, `@layer("logic")` before `package`; a layer the manifest also assigns must agree (**Y0005**).

The only preset is `ui` (docs/65 §5.2): layers `domain`, `ports`, `logic`, `effects`, `view`, each closed to the `Ui` packages except `Ui.Core`, `Ui.Routing`, `Ui.Grid` and `Ui.PluginWidgets` (logic, effects, view), `Ui.PluginWidgets.Host` (effects) and `Ui.Widgets`/`Ui.Forms` (view); `logic` and `view` may not import `io` or declare `async func`; a view may import another view.

**Rules.** The build checks every project package in a layer, on every target, before code generation:

- Each import must be allowed by the layer's rule (**Y0001**). A package pattern decides first: the more specific of a matching `may_import` and `may_not_import` pattern wins, and a tie denies. Otherwise the imported package counts by its layer if it is a layered project package, else by its class (`pure`/`io`); `import extern` counts as `io`. An imported package with neither is **Y0002**. Packages outside any layer are unrestricted.
- `async func` in a layer whose rule sets `async = false` is **Y0004**. Unknown layer or preset names are **Y0006**.
- A package that may not do I/O (a `@pure` package, or a package in a layer whose rule does not allow `io`) may not call an `@io` function (**Y0003**) or a protected type's `entry` (**Y0008**), and may not hold shared mutable state in a module-level `val`: a value of an extern (host) type, which includes `List`, `Map` and `Set`, or a protected-type instance (**Y0007**). In a `@pure` package, the functions it marks `@io` are exempt from Y0003 and Y0008. Y0003 and Y0008 see direct calls only: a call through a function-typed value (a lambda, or a function passed in as a parameter) is not checked, so a `@pure` package can still reach I/O through a function its caller supplies. Y0007 is likewise shallow: a record held in a module-level `val` is not inspected for host-typed fields.

Layer checks read the manifest, so a single-file build has none; the package-level rules of the last bullet apply to a `@pure` package in any build.

## 10. Wire / Dependency Injection

### 10.1 Wire blocks

```
wire ProductionApp {
  @provided config: AppConfig
  @provided cancellationToken: CancellationToken

  singleton clock: Clock = SystemClock.make()
  singleton db: DatabasePool = DatabasePool.make(config.dbUrl, config.dbPoolSize)
  singleton metrics: MetricsRegistry = PrometheusRegistry.make(config.metricsPort)

  scoped[Request] dbConnection: DatabaseConnection = db.acquire()
  scoped[Request] requestId: RequestId = RequestId.generate()

  bind AccountRepository -> PostgresAccountRepository.make(dbConnection)
  bind IdempotencyStore -> RedisIdempotencyStore.make(config.redisUrl)
  bind Clock -> clock

  singleton transferService: TransferService =
      TransferService.make(AccountRepository, IdempotencyStore, Clock)

  expose transferService
  expose dbConnection
}
```

### 10.2 Resolution semantics

The compiler resolves the wire graph at compile time:

- Every `@provided` is a parameter to the generated bootstrap function.
- Every `singleton` is constructed once per wire instantiation and cached.
- Every `scoped[X]` is constructed once per scope of type `X`.
- Every `bind I -> impl` registers `impl` as the resolution of interface `I` in this wire.
- `expose` declares which values are accessible from outside.

Every member's initialiser is type-checked against the member's type after wire expansion (**T0060**, reported at the member): a `singleton x: Int = "s"`, a `bind` provider that does not implement its interface, and a `contributes[T] each name = expr` whose `expr` is not a `List[T]` are compile errors rather than run-time failures (#8539). Members may read one another in any order. Members that read one another in a cycle (`singleton a = f(b)` and `singleton b = g(a)`) have no order to be built in and are rejected (**T0235**, `wire '<W>' has a dependency cycle: a -> b -> a`, reported at the first binding of the cycle, on every target). A member reading its own name is not a cycle. An `expose` may name a `@provided` member (its accessor `W.cfg()` returns the value given to `bootstrap`) or a `bind` (its accessor is named by the interface, `W.Port()`). Wires are lowered on every target (native: D1469, #10090). On native each member is a zero-initialised global slot that `bootstrap` fills (the new value retained, the previous one released, so a second `bootstrap` replaces the first without a leak) and a lambda reads when it runs; an accessor called before `bootstrap` reads the zero value of the member's type, as the unset static field of dotnet and the JVM. A `scoped[S]` binding is refused on every target (#2972).

The compiler enforces:
- All transitive dependencies are satisfied.
- No cycles (reports the cycle path on error).
- No lifetime violations: a `singleton` cannot depend on a `scoped[X]`. A wider scope cannot depend on a narrower one.
- All `bind` targets satisfy the declared interface.

Output: a generated module exposing `bootstrap(provided values...) -> WireInstance` and resolution functions for each `expose`d value.

`bootstrap` takes one argument per `@provided` member, and its arguments are checked and bound as any other call's: positional in declaration order, or named after the member (`App.bootstrap(who = "there")`) in any order, evaluated as written. An accessor takes no arguments. A missing, unknown, repeated or extra argument is **T0042** and a wrong type **T0043**.

### 10.3 Scope semantics

Built-in scopes: `[Request]`, `[Transaction]`, `[Session]`. User-defined scopes via:

```
scope_kind Tenant
```

Scopes are entered and exited via host integration. The HTTP framework integrates with `[Request]` scope automatically; database integrations with `[Transaction]`. Async-local propagation uses .NET `AsyncLocal<T>` for tracking the active scope across `await` boundaries.

### 10.4 Multiple wires

A program may declare multiple wires (test wires, production wires, integration wires). Each wire is independent; they may share interfaces but not instances.

### 10.5 `contributes[T]` — ordered multi-value bindings (D121)

`bind` / `singleton` model exactly one instance per name. Some extension
points are inherently a collection contributed to from multiple
declaration sites — an HTTP middleware pipeline being the motivating
case:

```
wire ProductionApp {
  contributes[Middleware] logging = Web.loggingMiddleware()
  contributes[Middleware] cors    = Web.corsMiddleware()
  contributes[Middleware] auth    = MyApp.jwtMiddleware(config.jwtSecret)
    inside: logging
    wraps:  cors

  singleton router: Web.Router = Web.create(middlewares: Middleware)
}
```

When a wire graph (after `include` expansion, §10.6) has `contributes[T]`
entries, the bare identifier `T` resolves as an ordered `List[T]`:
declaration order, adjusted by `wraps:` / `inside:` clauses (the same
vocabulary aspects use for composing advice: `wraps: X` — this entry is
outside X; `inside: X` — this entry is inside X), outermost-first.
Constraint cycles are `W0021`; a clause naming an unknown entry is
`W0022`. Mixing a plain `bind T -> impl` / `singleton x: T` with
`contributes[T]` for the same `T` in one graph is `W0020` — ambiguous
whether `T` means the instance or the collection.

Collections are **open by default**: any declaration site in the graph
may add an entry. `sealed contributes[T]` closes the entry's collection
against external add / remove / reorder (`W0023`); replacement of an
`overridable` entry stays possible (it preserves membership and
position). Contributions are singleton-scope only (`scoped[X]`
contributions are out of scope, as is `scoped` generally — #2972).

**Blocks: `contributes[T] each`** (docs/69 §14). An entry written
`contributes[T] each name = expr` takes an `expr` of type `List[T]` and
contributes its elements as one block, in list order:

```
wire EditorApp {
  contributes[Command] builtins = Commands.builtin()
  contributes[Command] each extensions = loadExtensionCommands()
    inside: builtins
  contributes[Command] help = Commands.help()
    inside: extensions

  singleton palette: Palette = Palette.make(Command)
}
```

The block is one entry of the collection: `wraps:` / `inside:` on it
position the whole block, other entries order themselves against it by
its name (`help` above follows the last extension command), and an
including wire's `remove` / `reorder` / replace act on the whole block (a
replacement is again a `List[T]`). `sealed` works as on a single entry.
Inside the graph, `name` is the `List[T]` itself. An empty list
contributes nothing.

**Keyed entries: `contributes[T] key "k"`** (docs/69 §14). An entry
written `contributes[T] key "otlp" name = expr` contributes one value
like a plain entry, so it keeps its place in the ordered `List[T]`, and
is also reachable by its key: when a collection has at least one keyed
entry, the identifier `TByKey` (the collection's name followed by
`ByKey`, here `ExporterByKey`) resolves as a `Map[String, T]` holding the
keyed entries, inserted in collection order. Unkeyed entries are not in
the map. The usual use is selecting among compiled-in implementations
from configuration:

```
wire Telemetry {
  @provided settings: TelemetrySettings

  contributes[Exporter] key "otlp"   otlp   = Otlp.exporter()
  contributes[Exporter] key "stdout" stdout = Stdout.exporter()

  singleton active: Exporter = pickExporter(ExporterByKey, settings.exporter)
}
```

The key is a plain string literal (an interpolated string or any other
expression is `P0348`). A key is unique per contributed type in one graph
(after `include` expansion): a second entry with the same key for the
same `T` is `W0028`. A plain binding named `TByKey` beside keyed entries
of `T` is `W0020`, as for the collection itself. An aliased include
(§10.6) isolates its keyed map together with its collection. `each` and
`key` do not combine on one entry (`P0349`): a key names one value, and a
block has none. Both words are contextual: `contributes[T] each = expr`
is an entry named `each`.

### 10.6 Wire templates: `pub wire` + `include` (D121)

A `pub wire` in a library package is a **template** — a parameterized
recipe from `@provided` inputs to `expose`d outputs, never bootstrapped
as the declaring package's own graph. A consumer splices it into its own
wire with `include`, at compile time; the result is indistinguishable
from hand-writing the same members locally (no runtime container):

```
// library
pub wire ServerModule {
  @provided config: AppConfig

  contributes[Middleware] cors    = Web.corsMiddleware()
  contributes[Middleware] logging = Web.loggingMiddleware()

  singleton router: Web.Router = Web.create(middlewares: Middleware)

  expose router
  overridable cors
}

// consumer
wire ProductionApp {
  @provided config: AppConfig

  include Web.ServerModule {
    cors = MyApp.customCors()      // replace (must be overridable)
  }

  contributes[Middleware] auth = MyApp.jwtMiddleware(config.jwtSecret)
    inside: logging

  expose router
}
```

Rules:

- **`@provided` mapping is name-based.** A template input with the same
  bare name as an includer binding passes through automatically; a
  differently-named input needs an explicit `@provided name: value`
  adjustment in the include body (`W0017` when neither applies; `W0025`
  for a mapping that names no template input).
- **Exposed names propagate into the includer's scope, not its
  surface.** They are referenceable (and re-exposable) inside the
  including wire, but only the consumer's own `expose` list is reachable
  from outside. Contributes-entry names are likewise part of the
  template's surface (consumer ordering clauses may reference them);
  everything else is internal and collision-proofed.
- **Replace and remove are gated** by the template's
  `overridable name, …` allow-list (`W0018`; unknown targets `W0019`);
  `reorder name wraps:/inside: other` is allowed on any non-sealed
  collection.
- **`include … as Alias` isolates the instance**: exposed members are
  reached as `Alias.member`, the instance's collections and entries stay
  internal, and its config instantiations get an `Alias_` prefix.
  Including the same template twice without aliases collides (`W0024`).
- **Templates may include other templates**; cycles are `W0016`, an
  unknown template is `W0015`.
- A `config Local from Pkg.Template { … }` member instantiates a config
  template (see `docs/25-config-blocks.md` §12) scoped to the graph: it
  hoists to an ordinary module-level config block under the local name
  and is usable as a *value* inside the wire's initialisers.

Templates resolve against source-available packages (the compilation's
own packages and path-dependency sources) and the templates a restored
library's interface carries, the same availability rule as cross-package
aspect templates. Names in a template's members resolve by the template
file's imports, not the consumer's (§9.2, "Spliced template code"). Full semantics, the expansion model,
and the `W0010`–`W0027` diagnostic table are specified in D121
(`docs/03-decision-log.md`), backing `docs/58-wire-templates-sketch.md`.
`W0028` (a duplicate contributes key, §10.5) and the parser codes `P0348`
(a contributes key that is not a plain string literal) and `P0349`
(`each` combined with `key`) come with the docs/69 §14 entry forms.

## 11. FFI

### 11.1 Extern packages

```
@axiom
extern package System.Net.Http {
  exposed type HttpClient
  exposed type HttpResponse {
    pub statusCode: Int
    pub body: String
  }

  func makeClient(): HttpClient
  async func get(client: in HttpClient, url: in String): HttpResponse
}
```

`extern` declares types and functions implemented by the host runtime. The `@axiom` annotation is required and signals that contracts on these declarations are trusted, not verified.

A function member of an `extern package` block is a function of the type checker like any other body-less function, with the signature it declares (D223, #7934). A call to one is checked for arity (**T0042**), argument types (**T0043**) and named arguments, and its declared return type flows on, on every target. A member is addressed by the block's own path (`System.Net.Http.get(c, url)`) and, when the enclosing package declares no function of that name and arity itself, through the enclosing package (`Grpc.Kernel.Jvm.netOpenChannel(a)` for a member of a block in package `Grpc.Kernel.Jvm`); a package's own function of the same name and arity is what the enclosing package's name means, and the member stays reachable by the block's path. The block's path is a host binding, not a Lyric package: naming it needs no `import`. The types in a member's signature resolve in the enclosing package's scope.

**No target lowers a call to an `extern package` member** (D281, #8527, #6592). The block's path names no class and its members take Lyric types, so there is no host symbol for a call to bind to: the JVM backend reports J002 and the MSIL backend an unresolved call at code generation, after type checking has accepted it. A binding to a real host library is written with `extern type` / `import extern` and `@externTarget` auto-FFI (§11.3, `docs/47`, `docs/48`), whose signatures are resolved against the library's own metadata. `lyric-grpc`'s `Grpc.Kernel.Net` and `Grpc.Kernel.Jvm` are written that way. Over a closed generic the binding may name an array or another closed generic as a type argument (`extern type ByteMarshaller = "Grpc.Core.Marshaller`1[System.Byte[]]"`), and a generic method whose type arguments the wrapper's declared types pin (a bare parameter declared `slice[Byte]`, an argument of a closed generic the wrapper names) is instantiated at those types instead of `System.Object` (`--target dotnet`).

### 11.2 Cross-boundary marshalling

Lyric → .NET: opaque types pass as opaque handles (a sealed wrapper type with no public surface). Exposed records pass as their generated .NET counterpart. Primitives map directly.

.NET → Lyric: types arriving from .NET enter as exposed records by default. Wrapping into opaque types requires explicit constructors that re-establish invariants.

The standard library ships hand-curated wrappers for common .NET surfaces. Direct `extern` declarations are reserved for cases not covered by the standard library.

### 11.3 `@externTarget` — direct BCL method binding

`@externTarget("CLR.Type.Method")` maps a Lyric function declared inside a
`lyric-stdlib/std/_kernel/` file directly to a specific BCL (or JVM) method, bypassing
the `extern package` wrapper layer.  It is reserved for the standard-library
kernel boundary; user code must not use it.

```
// Maps the Lyric function directly to System.Text.Json.JsonDocument.Parse.
@externTarget("System.Text.Json.JsonDocument.Parse")
pub func jsonParse(s: in String): JsonDocument
```

**Generic BCL methods.**  When the target BCL method is generic (e.g.
`System.Collections.Generic.List`1.Add`), the `@externTarget` string must refer
to a concrete, closed instantiation of the host type.  A Lyric type parameter in
the surrounding function declaration cannot be substituted into the
`@externTarget` string at compile time.  The correct approach is a separate
monomorphised declaration per concrete type:

```
// Correct: one binding per concrete type.
@externTarget("System.Collections.Generic.List`1[System.Int32].Add")
pub func intListAdd(xs: inout IntList, v: in Int): Unit

// Wrong: Lyric type parameter T cannot parameterise the target string.
// @externTarget("System.Collections.Generic.List`1.Add")
// pub func listAdd[T](xs: inout List[T], v: in T): Unit  // Q022-4: not supported
```

If you need a generic list-add wrapper, implement it in Lyric using a kernel-level
monomorphised helper and expose a generic Lyric function that delegates to the
concrete helper.

**Slices at the host boundary (`--target dotnet`).** A `slice[T]` of scalars or strings is always a CLR `T[]`. When an `@externTarget` wrapper declares one over a member that returns another enumerable (`List<T>`, a lazy sequence), or a generic host type writes one through `out`, the elements are copied into a new array. Where the value cannot be copied or there is no point to copy it (a map or a non-enumerable, an `async` result, an `Option[slice[T]]` result, an `out` parameter of a non-generic member), the build is **F0015**.

**Nullable BCL returns → `Option[T]` (D107).**  Many BCL methods return a
nullable reference (e.g. `System.Environment.GetEnvironmentVariable: string?`,
`System.Console.ReadLine: string?`, `System.IO.Path.GetDirectoryName: string?`).
Lyric has no `null` literal or nullable type, so a kernel `@externTarget` that
wraps such a method declares its return as `Option[T]` (with `T` a reference
type).  The emitter binds the underlying MemberRef to the BCL's real `T` and
coerces the result at the call boundary — a null reference becomes `None`, a
non-null reference becomes `Some(value)`:

```
// GetEnvironmentVariable returns string? in the BCL; the kernel exposes Option.
@externTarget("System.Environment.GetEnvironmentVariable")
pub func getEnvVar(key: in String): Option[String]
```

Callers above the kernel boundary match an ordinary `Option` (`case None` /
`case Some(v)`) — no `null` handling is ever required.  The convention applies
only when `T` is a reference type; value-type inners are not coerced.

> **Target status.**  Implemented on both backends: the MSIL backend
> (`--target dotnet`, Phase 1) binds the BCL's real nullable reference return;
> the JVM backend (`--target jvm`, #3932, D-progress-908) binds the JDK
> method's real nullable reference return the same way. Both coerce
> `null -> None` / value `-> Some(value)` at the call boundary.

**Static vs. instance call detection.**  Both backends need to know
whether a `@externTarget` binding is a static or instance call.  The
explicit form is two paired annotations (#370):

```
// Static call — emits `call` / `invokestatic`.
@externTarget("System.Math.Abs")
@externStatic
pub func absInt(n: in Int): Int

// Instance call — emits `callvirt` / `invokevirtual` with the
// receiver as Lyric arg 0.
@externTarget("System.String.Trim")
@externInstance
pub func strTrim(s: in String): String
```

`@externStatic` and `@externInstance` are mutually exclusive; setting
both is a diagnostic (the resolver falls back to `@externStatic` so
the program still builds).  When neither is present, the .NET
self-hosted MSIL emitter defaults to static, which is the safer
choice for stdlib `@externTarget` declarations (most BCL externs are
static methods or constructors).  Instance externs MUST be annotated
explicitly — the resolver cannot disambiguate without the hint.

**JVM backend (legacy convention).**  On the JVM backend the emitter
also accepts a name-based heuristic for legacy stdlib code: if the
Lyric function name begins with a PascalCase prefix followed by an
underscore (e.g. `Integer_parseInt`, `Math_abs`) the emitter emits
`invokestatic`; otherwise `invokevirtual`.  New code on either
backend should use the explicit `@externStatic` / `@externInstance`
annotations — the name-based convention is retained only for
backwards compatibility with externs that pre-date #370:

```
// Static call — PascalCase prefix + underscore (legacy).
@externTarget("java.lang.Integer.parseInt")
pub func Integer_parseInt(s: in String): Int

// Instance call — no PascalCase prefix (first param is the receiver).
@externTarget("java.lang.String.length")
pub func stringLength(s: in String): Int
```

> **Warning — silent miscompile risk.**  The `PascalCase_` heuristic (known
> internally as `isStaticExternByName`) is applied at code-generation time with
> **no diagnostic** when the name does not match the actual dispatch kind.  A
> hand-written extern whose Lyric name starts with a PascalCase segment and
> underscore but targets an *instance* method will silently emit `invokestatic`,
> crashing at JVM link time or producing wrong results at runtime.  Conversely, an
> extern targeting a *static* method whose name does not follow the convention will
> emit `invokevirtual` and fail at runtime.  **Always annotate new externs with
> `@externStatic` or `@externInstance` explicitly** — do not rely on the naming
> convention.  A `kind` field on `@externTarget` is the planned long-term
> replacement for this heuristic; track progress in #370.

**Unresolvable extern types.**  On `--target dotnet` an `@externTarget`
whose CLR type cannot be resolved to a known reference assembly
(anything outside the `System.*` BCL surface and the `Lyric.*` internal
host) fails the build with a clear diagnostic naming the unresolvable
type, rather than silently mis-binding to `System.Runtime` and throwing
`MissingMethodException` at runtime.  Restricting `@externTarget`
targets to types that exist in a reference assembly the emitter can
resolve is the stdlib author's responsibility; the compiler simply
refuses to emit a binding it cannot verify.  On `--target jvm`, when the JDK
jmods directory is found, an unresolvable Java class name is also a compile-time
diagnostic; when the jmods directory is absent (no JDK found), the auto-FFI
falls back to the legacy object-typed binding and a `NoClassDefFoundError` at
class-load time is possible.

**Generic BCL methods.** On `--target dotnet`, an `@externTarget` naming a
method with its own generic parameters (`Enumerable.First<TSource>`,
`Array.Empty<T>`) is called through a MethodSpec that instantiates each
parameter with `System.Object`: Lyric's generic collections store boxed
elements, so `IEnumerable[Int]` is an `IEnumerable<object>` at run time, and
a bare `T` argument or return the wrapper declares as a value type is boxed
or unboxed at the call. A `T[]` position is the exception, because a
`slice[Int]` is a real `int32[]`. When the wrapper declares that position
as `slice[E]`, `T` is instantiated with `E` (`func allocInts(n: in Int,
pinned: in Bool): slice[Int]` over `GC.AllocateArray<T>` builds an
`int32[]`). Every other use of that `T` must then also be declared `E`. A
use that cannot be, such as `T` inside an `IEnumerable[T]` alias beside a
`slice[Int]` return, is a build error (**F0015**). An extern-type alias
argument or receiver, which the wrapper's own signature carries as `object`,
is cast to the type the BCL method declares for it (`System.Array`,
`List<SslApplicationProtocol>`, `IEnumerable<object>`). A value that is not
of that type fails with `InvalidCastException` at the call boundary instead
of inside the method (#7783).

**Function-typed parameters (typed delegate binding, D122).** On
`--target dotnet`, a lambda passed directly to an `@externTarget`
function's own `TFunction`-typed parameter binds to a real closed
`System.Func<T1,...,Tn,TReturn>` / `System.Action<T1,...,Tn>` — including
value-type type arguments (e.g. `CancellationToken`) — instead of the
uniform boxed `Func<object,...,object>` ABI every other function-typed
value still uses. Before D122, this shape either silently mismatched or
crashed at runtime against a real BCL delegate-typed parameter; the fix is
strictly scoped to an `@externTarget` function's own declared
`TFunction`-typed parameters (resolved from the function's own AST, no
type-checker dependency) — it does not change the lambda ABI generally,
and every other native higher-order-function or lambda call site is
unaffected. Verified against `System.Net.Http.SocketsHttpHandler`'s
`ConnectCallback` (`Func<SocketsHttpConnectionContext, CancellationToken,
ValueTask<Stream>>`). See D122 in `docs/03-decision-log.md` and
`docs/50-ffi-delegates-proposal.md`.

The delegate type is read from the BCL member's metadata signature, not
assumed to be `Func`/`Action` (D288):

- A parameter the BCL declares as another delegate type
  (`RemoteCertificateValidationCallback`, `Predicate<T>`, `Comparison<T>`,
  `ThreadStart`) binds to that type: the lambda is built with
  `newobj <Delegate>::.ctor`, the wrapper's own parameter has that type, and
  the Lyric function type must take as many arguments as the delegate's
  `Invoke`. Overloads that differ only in the delegate parameter
  (`Thread(ThreadStart)` / `Thread(ParameterizedThreadStart)`,
  `GetOrAdd(K, V)` / `GetOrAdd(K, Func<K,V>)`) are chosen by that argument
  count. A delegate may also be the receiver of its own `Invoke`.
- A member of a generic BCL type is called through the `<object,...>`-erased
  instantiation, so a delegate position the BCL spells `!N`
  (`List<T>.ForEach(Action<T>)`, `ConcurrentDictionary<K,V>.GetOrAdd(K,
  Func<K,V>)`, `List<T>.Sort(Comparison<T>)`) is built over `object` and the
  lambda unboxes its arguments and boxes its result; a position the BCL fixes
  (the `int` result of `Comparison<T>`) keeps its real type. A receiver or
  constructed value that already carries a real closed instantiation (a
  bracketed target such as `List`1[System.String]`, a `List[E]`) keeps the
  fully typed delegate.

A member with its own generic parameters (`List<T>.ConvertAll<TOutput>`) is
still unsupported. The bridge is `--target dotnet` only; the JVM represents a
function value as a functional-interface instance on every route.

`Std.Http.clientWithUnixSocket` (`lyric-stdlib/std/_kernel/http_host.l`,
D-progress-686) is this mechanism's stdlib consumer, but its
`ConnectCallback` implementation dials the socket synchronously and does
not read the `CancellationToken` parameter — a deliberate, narrower
contract than the general async cancellation semantics `Std.Http`
otherwise supports for requests: a local Unix-socket connect (Docker,
systemd) is treated as effectively instantaneous, so there is no
meaningful in-flight connect attempt to cancel. A caller that cancels the
surrounding HTTP request cannot abort an in-flight Unix-socket connect
call; the connect runs to completion (or OS-level timeout) regardless.

### 11.4 Auto-FFI and import extern

External types can be imported directly using the `import extern` syntax. This is the preferred mechanism for interacting with host runtime APIs (such as the .NET BCL or Java JDK) as it unifies package imports and external imports under one cohesive model.

```lyric
import extern System.{ Math as SystemMath }
import extern System.Text.{ StringBuilder }

func clamp(n: in Int): Int {
  SystemMath.Min(SystemMath.Max(n, 0), 100)   // resolves System.Math.Max/Min(int, int)
}

func makeMessage(name: in String): String {
  val sb = StringBuilder.new(64)              // constructor shorthand (.new)
  sb.Append("Hello, ")
  sb.Append(name)
  return sb.ToString()
}
```

Alternatively, `extern type Name = "CLR.Type"` can be used to bind a Lyric name to a host type within the package, though `import extern` is preferred.

On `--target dotnet` the self-hosted MSIL emitter resolves calls and overloads from real .NET reference-assembly **metadata** at compile time (it parses the reference pack's CLI metadata directly — see `docs/42-extern-metadata-resolution.md`), locating the type's owning assembly from a metadata-derived index and selecting the method whose parameter types match the argument types, then emitting the correctly-typed call and return.

Supported features:
- **Static methods**: primitive, `String`, or `object` parameters and returns. Includes widening numeric coercion (e.g. `Int`/`Long` argument binds a `(long)`/`(double)` overload), and `object` boxing.
- **Instance methods**: resolves and dispatches via `callvirt` (e.g., `Type.GetType("System.Int32").ToString()`).
- **Constructors**: via the `.new(args)` constructor shorthand, which emits `newobj` with the resolved constructor signature (e.g., `StringBuilder.new(64)` → `newobj System.Text.StringBuilder..ctor(int32)`). Value-type constructors work the same way (`newobj` on a value type per ECMA-335 §III.4.21); a zero-arg `.new()` on a struct with no parameterless constructor row yields the zero-initialised default via `initobj` (C# `new Guid()` semantics). On a generic `extern type` (both targets), `.new(args)` takes the type arguments from the type the result is used at (`val t: Tup[Int, String] = Tup.new(1, "b")`). With nothing to take them from where a parameter needs them, or with type arguments written in the expression (`Tup[Int, String].new(..)`), the call is **T0272** (D1683).
- **Value-types and classes**: matched and emitted by their fully-qualified names.
- **Properties**: a getter resolves via plain member access (`Alias.Prop`, `x.Prop`) or the zero-arg call form (`x.Prop()`) — when literal-name method resolution misses, the emitter probes `get_<Prop>` and emits the real getter call with the property's true return type (enum- and value-type-returning getters included). A setter resolves via assignment (`x.Prop = v`, `Alias.Prop = v`), including compound forms (`x.Prop += v`), by probing `set_<Prop>`. A write to a public instance field (`x.Field = v`, `x.Field += v`) stores into the field (`stfld`; `putfield` on `--target jvm`, which has no property assignment). The build fails for a `readonly`/`final`, `const` or static field, and on `--target dotnet` for a field of a value-type receiver, whose copy would absorb the write.
- **Static fields, literal constants, and enum constants**: `Alias.Field` member access emits `ldsfld` with the field's real signature type for genuine static fields, and inlines literal constants from the metadata Constant table (`ldc.i4`/`ldc.i8`/`ldc.r8` — e.g. `Math.PI` inlines the exact R8 bit pattern). Enum constants are typed as their enum value type so they score exactly against enum-typed parameters.

- **Value-type instance receivers**: instance methods and property getters on an extern struct value (`TimeSpan`, `Guid`, `DateTime`, …) dispatch by spilling the receiver to a local and emitting `ldloca` + `call` with the metadata-resolved signature. Extern structs also box correctly into object contexts (equality, interpolation, `toString`, uniform-ABI generic arguments).
- **Async methods**: inside an `async func`, an auto-FFI call resolving a `Task`- or `Task<T>`-returning method unwraps synchronously (`Task<T>` → `get_Result`, `Task` → `Wait()`), matching the `@externTarget` async convention (D085/D091): the kernel convention is that .NET externs unwrap and callers carry concurrency. In a non-`async` body the Task stays opaque and a blocking `await` unwraps it.
- **Array arguments**: `slice[T]` arguments resolve BCL `T[]` parameters (e.g. `Convert.ToBase64String(byte[])`, `String.Join(string, string[])`); an `@externTarget` over a generic method's `T[]` parameter (`Array.Reverse<T>(T[])`) takes any slice and binds `T` from it.
- **Collection interfaces (D1680)**: a `slice[T]` is accepted where a host collection interface is expected: `IEnumerable<T>`, `IReadOnlyCollection<T>`, `IReadOnlyList<T>`, `ICollection<T>`, `IList<T>` and their non-generic forms on .NET, and `java.lang.Iterable`, `java.util.Collection` and `java.util.List` on the JVM. The interface's element type must hold the slice's elements (the same primitive or `String`, the same `extern type`, or the host's root object; on .NET a value-type element does not widen to `object`). On .NET a scalar or `String` slice is the array itself, and a slice of a host class is passed as it is to the non-generic interfaces and to `IEnumerable<object>`-shaped ones; for a generic interface at the class it is copied into a new `T[]`, which is the conversion for that case (it costs nothing once a slice of classes is an array, #2539). On the JVM the host receives a read-only view over the slice's array, with no copy (`Collections.unmodifiableList(Arrays.asList(..))`, and for a scalar slice a list that boxes each element as it is read); a mutating call throws `UnsupportedOperationException`. No host can change a slice through any of these. `--target native` has no host collection interfaces.
- **CLR integers Lyric has no type for**: a method or field whose type is `SByte`, `Int16`, `UInt16`, `UInt32` or `UInt64` binds by its real signature and its value is widened by sign into the nearest Lyric type: `SByte`, `Int16` and `UInt16` to `Int` (sign- or zero-extended, so `SByte.MinValue` is `-128`), `UInt32` to `Long` (zero-extended, so `UInt32.MaxValue` is `4294967295`). `UInt64` keeps its bit pattern as a `Long`, so a value above `Long.MaxValue` reads as negative; there is no unsigned 64-bit type to widen it to. As a parameter, an `Int` or `Long` argument narrows to `SByte`, `Int16`, `UInt16` or `UInt32` with a range check (`conv.ovf.*`): a value outside the parameter's range throws `OverflowException` instead of wrapping. A `Long` passes to a `UInt64` parameter as its bit pattern, and an `Int` sign-extends. These narrowing matches rank below every widening match, so an overload that takes the Lyric type itself is chosen first (#8482).
- **Hint-less `@externTarget` (F0027)**: an `@externTarget` with neither `@externInstance` nor `@externStatic` takes its calling convention from the metadata. When the metadata cannot confirm it, the build fails with **F0027** rather than guess a static call. With no reference pack at all (an SDK-less build, W0007) nothing can be confirmed, so F0027 is reported for a hint-less extern whose first parameter is its own declaring type; one that is not (a plain static such as `Math.Max`) still builds. The compiler finds the reference pack under `DOTNET_ROOT`, `~/.dotnet` and the usual system locations; `LYRIC_REF_PACK_DIR` names the reference directory itself instead, and a value that is not a directory means no reference pack (#7387).

Unresolved calls and narrowing coercions fall back to requiring an explicit `@externTarget` wrapper; property *assignment* on a value-type receiver (a byref-receiver shape) is not yet expressible via auto-FFI. All unresolved auto-FFI calls, member reads, and property assignments on extern receivers produce a compile-time diagnostic — never a silent mis-lowering.

**JVM target.** The self-hosted JVM emitter resolves `import extern` and `extern type` method calls from real JDK **`.jmod` metadata** at compile time (epic #1622, shipped in the `Jvm.AutoFfi` / `Jvm.ClassReader` stack under `lyric-compiler/jvm/`, reading archives through `Std.Zip`). It reads the `.class` entry straight out of `java.base.jmod` (a ZIP behind a 4-byte JMOD magic header) at compile time, parses the constant pool and method table, scores overloads, and emits the correctly-typed bytecode:

- **`invokestatic`** for static methods (e.g. `JMath.abs(-7)` → `invokestatic`).
- **`invokevirtual`** for instance methods on a JDK reference receiver (e.g. calling `.intValue()` on the `Integer` returned by `JInteger.valueOf(42)`).
- **Functional-interface (SAM) bridging** for lambda arguments: a Lyric lambda passed where a JDK method expects a functional interface (`Runnable`, `Comparator<T>`, `java.util.function.*`, …) is wrapped in a synthesized adapter class implementing that interface, with primitive boxing/unboxing and void adaptation. Applies to lambda literals and un-annotated lambda bindings; explicitly function-type-annotated values are not yet bridged.
- **`new` + `invokespecial <init>`** for constructors via the `.new(args)` shorthand (e.g. `JStringBuilder.new("hello")` → `new java/lang/StringBuilder; dup; ldc "hello"; invokespecial java/lang/StringBuilder.<init>(Ljava/lang/String;)V`).

The same overload-scoring rules as dotnet apply (exact match → numeric widening); an unresolved call when the JDK is present is a compile-time error. When `JAVA_HOME` is unset and no JDK is found on the standard search paths, the emitter silently falls back to the legacy object-typed binding (no JDK required at compile time for that mode, but resolution may fail at JVM link time).

**Maven / non-JDK classes.** To resolve methods on third-party library classes, set the `LYRIC_FFI_JARS` environment variable to a colon-separated (Unix) or semicolon-separated (Windows) list of JAR file paths. The emitter scans these JARs after the JDK jmods, using the standard JAR entry path (`"com/example/Foo.class"`, without the `"classes/"` JMOD prefix):

```
export LYRIC_FFI_JARS=$(mvn -q dependency:build-classpath \
  -DincludeTypes=jar -Dmdep.outputFile=/dev/stdout 2>/dev/null)
```

```lyric
import extern com.example.{ Foo as JFoo }

func useExternalClass(): Unit {
  JFoo.someStaticMethod(42)        // resolved from JAR at compile time
  val obj = JFoo.new("hello")      // constructor via .new(args) shorthand
  obj.someInstanceMethod()         // invokevirtual via instance auto-FFI
}
```

**A missing class (T0245).** Using a member of an extern type (a call, a constructor, a field or property read or write) whose class the build cannot find is **T0245** on both `--target jvm` and `--target dotnet`, naming the class and where it was looked for: the JDK and `LYRIC_FFI_JARS` on the JVM (a superclass or interface that cannot be loaded counts), the reference assemblies and NuGet packages of the build on .NET. Declaring the type, passing its values on, and calling `toString()`, `hashCode()` or `equals(x)` on a value of it need no class (#6565).

**A host result with no Lyric type (T0275, `--target dotnet`).** The result of a generic host method is typed from the arguments that fix its type parameters, a parameter that is the type parameter or an array of it (`Task.FromResult(41)` is `Task<Int>` where an `extern type` names `Task`1`); any other generic method, and `Nullable<T>`, have no Lyric type yet, and neither does a generic host type (`ProcessStartInfo.Environment`, an `IDictionary<K, V>`) unless an `extern type` names it: one spelling the instantiation (`extern type EnvMap = "System.Collections.Generic.IDictionary`2[System.String,System.String]"`) or an open one (`extern type Dict[K, V] = "System.Collections.Generic.IDictionary`2"`), in which case the result is that type and has its members, including those of its generic base interfaces. Using a member of such a value is **T0275**, naming the host member whose result it is.

**Interface values.** On both `--target jvm` and `--target dotnet` a value of an extern interface type has the root class's members (`ToString`, `GetHashCode`, ...) and can be passed where `System.Object` / `java.lang.Object` is expected. A member it takes from a non-generic base interface (`IDataReader.FieldCount`) is used like its own (#9068, #9095).

**Implementing external interfaces.** An `impl <ExternInterface> for Record { … }` block (`docs/51-ffi-interfaces-proposal.md`) implements a .NET interface resolved through `extern type` / `import extern`, emitting an `InterfaceImpl` metadata row against the interface's `TypeRef` (or a closed-generic `TypeSpec`, for `IEquatable<T>`-shaped interfaces). On `--target dotnet` the self-hosted MSIL backend validates the impl against the interface's real reference-assembly metadata at build time and reports a mismatch as one of:

| Code | Condition |
|---|---|
| `F0021` | An abstract interface method has no matching impl method. |
| `F0022` | An impl method's parameter count, or its Nth parameter type, does not match the interface's declared signature. |
| `F0023` | An impl method's return type does not match the interface's declared signature. |
| `F0024` | The `extern type` FQN does not resolve to any type in an indexed reference-pack or restored-dependency assembly — typically a typo. Silently skipped, without a diagnostic, when the metadata index itself could not be populated at all (an SDK-less build with no reference pack on disk). |
| `F0034` | The `impl` block's target resolves through `extern type` / `import extern`, but the resolved .NET metadata is not an interface (e.g. `impl Math for Foo` against the class `System.Math`). Numbered `F0034` rather than `F0020` to avoid colliding with §4.5's pre-existing `F0020` (`?` used in a function returning neither `Result` nor `Option`). |

Validation is otherwise skipped, without a diagnostic, when an interface method's signature mentions a shape the structural comparison cannot yet represent (a method-level generic parameter, a pointer, a function pointer, or an array of rank greater than one) — the CLR still catches a genuine mismatch there at first use, as a `TypeLoadException`.

On `--target jvm` an `impl <ExternInterface>` method that spells a narrower type than the interface's erased slot (`Comparator<T>.compare(Object,Object)`, `MethodDescriptor.Marshaller<T>.stream(Object)`) is reachable through the interface: the backend reads the slot's descriptor from the interface's class metadata and emits the synthetic bridge method javac would (cast each narrowed reference parameter, forward to the impl method). An interface not on the reference class path gets no bridge. When the interface has several abstract overloads of the impl method's name and arity and the impl method's own descriptor matches none of them, there is no slot to bridge to and compilation stops with **J013**. A host method's array parameter or result (`byte[]`, `int[]`, `long[]`, `double[]`, `float[]`, `boolean[]`, `char[]`) is written as the `slice[T]` of its element: the member keeps the host's array type, boxes a parameter into the slice on entry and converts a result back on every way out (a copy: a slice is never written in place, so a member cannot fill a host buffer through its parameter). Two shapes cannot be implemented and stop compilation: **J014**, an `out` or `inout` parameter (array or scalar), because a host method has no by-reference parameters, and **J015**, a `short[]` parameter or result, because Lyric has no `Short` element to read or build it with; declare the interface's own types and convert in an ordinary function. A `LYRIC_FFI_JARS` entry that does not exist, is not a file, or is not a readable jar is **J016**, naming the path and the variable; it is reported when the list is read, before any lowering.

#### Extern upcast: `externAsObject` (D212)

An extern type is assignable to another extern type when the host's own hierarchy says so (D352): the compiler reads the actual type's base classes and interfaces from the reference assemblies (`--target dotnet`) or class files (`--target jvm`), and two spellings of one host class are interchangeable. Where the host type cannot be located the assignment is left unchecked and the build reports the warning **T0271**, once per host type (D1671). No extern type is assignable to the host's root object type.

A member of an extern type, called or read through a value or through the type itself, has the type the host declares (D354): `void` is `Unit`, a host `int`, `long`, `bool`, `byte`, `double` or `char` is `Int`, `Long`, `Bool`, `Byte`, `Double` or `Char`, a host `SByte`, `Int16` or `UInt16` is `Int` and a `UInt32` is `Long` (widened as the bullet on CLR integers above says, so an unannotated binding of one has that type), and a result that is the receiver's own type argument is that argument. A host class, `String` (it may be null), the host's root object, arrays, and primitives Lyric has no type for (`UInt64`, `Single`) are not typed: such a value is unchecked and flows wherever the code puts it, a kernel binding a host class at a subtype included. Every overload of the member's arity must agree on the result; otherwise it is unchecked too. A member read or called on a host `String` result is a `String` member (`s.ToString().length`, `.toUpper()`). Where an unchecked `String` or scalar result is used, the host's actual type still has to fit: it takes the conversion the position needs (an `Int` result bound as a `Long`), and a position it cannot convert to is **T0060** (`val x: Int = s.ToString()`, `val t: String = Math.Max(1, 2)`, or `Option[String]`, which a host `String` does not convert to; `String?` is accepted). `.count` on a `slice[T]` is the warning **W0042**, to become an error (a slice's size is `.length`). A kernel that keeps extern values in a `List[JObject]`, or passes one to an `Object`-typed parameter, converts explicitly with the built-in `externAsObject(x)`:

```lyric
extern type JObject = "java.lang.Object"
extern type JClassLoader = "java.lang.ClassLoader"

@unsafe_ffi
func track(loader: in JClassLoader, into: inout List[JObject]): Unit {
  into.add(externAsObject(loader))
}
```

The operand must be an extern type (`T0205` otherwise); the result is the root extern type, whichever `extern type X = "java.lang.Object"` (JVM) or `"System.Object"` (.NET) is declared, and the call is `T0206` when none is declared in the compilation. It is the only upcast: there is no implicit widening between extern types, no upcast to a type other than the root, and no downcast. It is allowed in a file annotated `@unsafe_ffi` at file level and in a function annotated `@unsafe_ffi`; anywhere else it is `N0103`. `externAsObject` is a reserved built-in name (`T0140`). On the JVM the value is unchanged and its static type becomes `java.lang.Object`; on .NET a reference operand needs no code and a value-typed extern operand (`System.TimeSpan`) is boxed. `--target native` has no host object type and reports `T0206`.

The bundled stdlib is type-checked on every target that compiles it from source: `--target jvm` stops the build on a type error in any bundled `Std.*` package (reported as `<package>: error[T....]`), as `--target native` does (#7976).

### 11.5 AOT compatibility

All Lyric code is AOT-compatible. The compiler targets either JIT or Native AOT depending on build configuration. No reflection, no runtime code generation, no `System.Reflection.Emit` usage in compiled output.

### 11.6 Native-target FFI: `extern func` and `NativePtr[T]`

The native backend (`--target native`, D-N-001..014) binds to C symbols
through a dedicated declaration form, parallel to (not reusing) the
BCL-specific `@externTarget` machinery:

```
extern func write(fd: Int, buf: NativePtr[Byte], n: Long): Long = "write"
extern func strlen(s: NativePtr[Byte]): Long = "strlen"
```

- The `= "symbol"` clause is **mandatory** (P0275) and names a bare C
  symbol (P0276 when not a string literal).  The native backend emits an
  LLVM `declare` for the symbol and calls it directly with the C calling
  convention; parameter and return types map per
  `docs/native-plan/03-type-mapping.md` (`Int`→`i32`, `Long`→`i64`,
  `Float`→`double`, `Bool`→`i1`, `Byte`→`i8`, `String`→`%LyricString*`,
  `NativePtr[T]`→`T*`).
- `NativePtr[T]` is a raw, unmanaged pointer: no ARC header, never
  retained or released.  It may appear only in `extern func` signatures,
  inside `lyric-stdlib/std/_kernel_native/` packages (whose safe
  `pub func` wrappers are the supported surface), and inside functions
  annotated `@unsafe_ffi`.  The mode checker enforces this boundary as
  diagnostic `N0100`: outside those contexts any `NativePtr[T]` type,
  `nativeAddrOf(var)` address-of, `nativeNullPtr()`, or
  `nativeLoadByte`/`nativeStoreByte` (§11.7) use is an error;
  within them, `nativeAddrOf` operands must be local `var`s and the
  resulting pointer must not escape the frame (no returns, no heap
  stores).  See `docs/native-plan/05-ffi-design.md`.
- `NativePtr[T]`, `nativeNullPtr()` (a `NativePtr[Byte]`), the byte
  intrinsics `nativeLoadByte`/`nativeStoreByte`, `NativeUserdata` and the
  callback intrinsics `nativeKeepCallback`/`nativeReleaseCallback` (§11.7)
  type on every target, since a C binding (§11.7) passes pointers and
  callbacks on all three.
  The rest are native-only: the type checker knows them only when it
  checks for `--target native`, where `nativeAddrOf(x)` for a local
  `x: T` is a `NativePtr[T]`, `NativeWeak(x)` for an `x: T` is a
  `NativeWeak[T]`, and `w.upgrade()` on a `NativeWeak[T]` is an
  `Option[T]`.  On the managed targets `NativeWeak` is an unknown type
  name (`T0010`) and `nativeAddrOf`/`NativeWeak` unknown names
  (`T0020`), since neither backend can lower them (#7910).
- A call to an `extern func` is type-checked against its declared
  signature exactly like a call to a Lyric function: the argument count
  (`T0042`), each argument's type (`T0043`) and named arguments are
  checked, as is the type of a parameter default, and the call has the
  declared return type (#7921).  A native build applies these checks
  to the bundled `_kernel_native/` kernels as well as to the program
  (#7933).
  Two argument adaptations apply at an `extern func` call and nowhere
  else.  A parameter of function type whose parameters include a
  `NativeUserdata` (a `void*` marking the slot that carries the closure,
  wherever the C API puts it), or, in the older spelling, end in
  `NativePtr[Byte]`, is a C callback: it takes a Lyric closure of the same
  type without the userdata slot, which the native backend wraps in a
  C-ABI trampoline, and a closure of the full C signature is rejected.
  With more than one `NativeUserdata` the first is the slot.  A function-typed
  `extern func` parameter with neither marker nor a trailing
  `NativePtr[Byte]` is **T0181**: C could not hand the closure back.  A closure value is also
  accepted for a `NativePtr[Byte]` or `NativeUserdata` parameter, where it
  passes as the closure pointer itself, so the same closure can be handed
  to a C API as both the callback and its userdata.
  Any other value meets a `NativePtr[Byte]` parameter only if it is one;
  a collection the C side reads is declared with its Lyric type
  (`List[String]` for a `LyricList*`).
- On the managed targets an `extern func` must name its library with
  `@library` (§11.7); one without it is `T0149`.  The callback and
  closure adaptations above apply on every target (D229), with the
  managed-target limits §11.7 lists: a C binding on `--target dotnet` or
  `--target jvm` takes only the scalar and pointer types, and callbacks
  over them.  `_kernel_native/` packages are loaded only by native builds.

**C structs, callbacks and buffers (D155; not yet implemented, docs/67 phase G3).**

- `foreign record` declares a struct with C layout for the target triple. It is allowed only in a file that declares itself part of the FFI boundary, a stdlib `_kernel_native/` package or a file annotated `@unsafe_ffi` at file level (`N0101` elsewhere), and is not generic, its fields are `Plain` types, `NativePtr[T]`, `NativeUserdata`, `array[N, T]`, other foreign records, or a C callback (a function type with a `NativeUserdata` parameter, stored as a function pointer; the construction takes a bound Lyric closure of the type without that parameter, and a closure given for a `void*` field is its own pointer, the userdata C hands back), and it never appears in a library's public API: the kernel's safe wrappers take ordinary Lyric types. It is passed to C by value or by pointer (`nativeAddrOf` on a `var` local) under the platform C ABI. `foreign` is a contextual keyword, recognised only directly before `record`.
- `NativePtr[Byte]` is C's `void *`: it converts to any `NativePtr[T]` (so `nativeNullPtr()` fits every pointer parameter and field; this direction is unchecked, as in C), and a `NativePtr[R]` where `R` is a record converts to `NativePtr[Byte]`. A pointer to a primitive or to another pointer does not convert to `NativePtr[Byte]` (T0043); a chained C descriptor's `nextInChain` is set from the first-member struct's address held as a `NativePtr[Byte]`.
- `NativeUserdata`, written as a parameter type of a callback function type, names the parameter that carries the closure pointer, so a trampoline is synthesised for it when the C API does not put userdata last (SDL3 puts it first). It is a built-in type on every target (D229; it was native-only before); a closure passed in a `NativeUserdata` argument position lowers to the userdata pointer, as for `NativePtr[Byte]`, a `NativePtr[Byte]` (such as one `nativeKeepCallback` returned) passes as itself, and the type is under `N0100` like `NativePtr`.
- `b.withPointer({ p: NativePtr[T] -> ... })` and `b.withMutPointer(...)` lend a buffer's storage to C for the duration of the closure and return its result (D187, `--target native` only: T0175 elsewhere); `withMutPointer` first makes the storage unique and needs a writable place (T0157). The closure writes its parameter's type (T0176), which puts the call under the `N0100` FFI boundary (a lambda parameter written `NativePtr[T]` is allowed only in `@unsafe_ffi` functions and `_kernel_native/` packages), and the pointer may not escape the closure: it may be only a call argument or a member receiver (`N0102`).

Target-specific kernel selection follows the `_kernel_jvm/` precedent:
`_kernel_native/<module>.l` declares the **same** package as
`_kernel/<module>.l` (e.g. `Std.ConsoleHost`) and the native source
loader prefers it by basename, so the public `Std.*` surface is
identical on every target.  `@cfg(target = "dotnet" | "jvm" | "native")`
additionally gates individual items per target; the predicate resolves
against a `target.<name>` pseudo-feature the CLI injects (D-N-013) and
is exempt from the `F0013` declared-features check.  `@cfg(target_os = "linux" | "macos" | "windows" | "wasi")`
gates an item by the operating system of a native build, taken from its target triple (the host's when no
`--triple` is given) as the `target_os.<os>` pseudo-feature (D219); it applies to the program's packages, its
dependencies, each file of a multi-file package and the bundled stdlib.  No operating system is known when
compiling for dotnet or the JVM, so there only the `not(...)` side of a `target_os` predicate holds; the same is
true of a native triple whose operating system is none of the four.  Two items of
one name with exclusive predicates (`@cfg(target_os = "windows")` and `@cfg(not(target_os = "windows"))`) select
one of them per build.  A predicate may also be composed with `any(...)`, `all(...)` and `not(...)`, nested to any depth (`@cfg(any(feature = "dotnet", feature = "native"))`, `docs/24-build-features.md` §4.1).

Where the managed kernels rely on host exceptions, the shared pure
layer instead delegates to exception-free **Result/Option seams** that
both kernel twins implement (issue #4752): `Std.File` text I/O and
directory operations, `Std.Environment` variable get/set and the
current working directory, `Std.Process.runCapture` and
`runCaptureWithInput` (list-argv, no shell; stdin content and the
`timeoutMs` deadline kill both honored at managed parity, D-N-024;
the kill takes the child's whole process group, so descendants die
with it, D-N-025),
`Std.Time` in full — the epoch/monotonic/sleep clocks plus the
calendar surface: `Instant`/`Duration` arithmetic, `addMonths`/
`addYears` with day-of-month clamping, and ISO-8601 formatting and
strict parsing over nanosecond-count records and pure-Lyric civil
math (D-N-027) — and `Std.Uuid` (generation, formatting, and a
four-format parse contract that is identical on every target,
D-N-026) all work on `--target native` today.  File `stat` remains
unavailable on native (tracked in #4752).

`for x in list { ... }` over a `List[T]` diverges from the managed
targets in one respect on `--target native`: the list's length is
snapshot once at loop entry. The managed targets (.NET/JVM) throw on
concurrent modification during `foreach`; native has no such check —
mutating the iterated list from within the loop body does not change
the loop bound, so appended elements past the snapshot length are
never visited, and removal can shift indices such that an element is
skipped or an index is revisited (#4790). Don't mutate a `List` you're
currently iterating over on the native target.

`Map.keys()`/`Map.values()` are O(current length) on every target. On
`--target native` the map's open-addressing table shrinks once its live
entries fall below 1/8 of capacity, so capacity stays proportional to the
current length rather than the map's high-water mark (#4795, #7282).

### 11.7 C bindings on every target: `@library`

An `extern func` annotated `@library("name")` binds a C symbol from the
named shared library on all three targets (D158):

```
@library("webview")
extern func webviewCreate(debug: Int, window: NativePtr[Byte]): NativePtr[Byte] = "webview_create"

@library("c")
extern func labs(x: Long): Long = "labs"
```

- **Library.** The argument is normally the library's base name, with
  no `lib` prefix or file extension; each runtime applies its platform's
  naming (`libwebview.so`, `libwebview.dylib`, `webview.dll`) and search
  path.  `"c"` names the platform C library.  A name containing `.` or
  `/` is a file name or path and is passed to the dynamic loader as
  written (`"libm.so.6"`, `"./native/libwebview.so"`); use it for a
  system library whose unversioned `.so` is only a development-package
  link or linker script, as `libm.so` is on glibc.  On `--target native` a
  file name links as `-l:<name>` and a path as an input file.
- **Lowering.** On `--target dotnet` the declaration is a P/Invoke
  method (a `pinvokeimpl` MethodDef with an `ImplMap` row naming the
  library's `ModuleRef`; `"c"` is written as `libc`, which the runtime
  maps to the real C library).  On `--target jvm` it is a static method
  that calls the symbol through the Foreign Function & Memory API: the
  downcall handle is looked up on the first call and cached, so a missing
  library or symbol fails at that call, not when the package loads.  The
  JVM target therefore needs **JDK 22 or later** at run time for programs
  that use a C binding; the JAR manifest carries
  `Enable-Native-Access: ALL-UNNAMED`.  On `--target native` the symbol is
  declared and called directly, and the library is linked as `-l<name>`
  (`"c"` adds nothing).
- **Types.** On `--target dotnet` and `--target jvm` a parameter is
  `Int` (C `int32_t`), `Long` (`int64_t`),
  `Byte` (`uint8_t`), `Float` (`float`), `Double` (`double`) or
  `NativePtr[T]` (a pointer); the result may also be `Unit` (`void`).  A
  parameter may also be `NativeUserdata` (a `void*`) or a C callback
  (below) whose own parameters and result are these types.
  Any other type is `T0151`, as is a function type as a result or nested in
  a callback's signature.  Strings and
  records do not cross a C binding on the managed targets;
  pass a pointer to C memory instead (below).  On `--target native` a
  `@library` binding keeps the full §11.6 surface, so T0151 is never
  reported there.  A `NativePtr[T]` is a 64-bit address in Lyric code on the JVM
  and a native-sized integer on .NET; it is opaque in Lyric either way.
- **C callbacks (D229).**  A callback parameter (a function type with a
  `NativeUserdata` slot, or ending in `NativePtr[Byte]`, §11.6) takes a
  Lyric closure of the type without the slot on every target, and the same
  closure passed for a `NativePtr[Byte]` or `NativeUserdata` parameter is the
  userdata C hands back to it:

  ```
  @library("cb")
  extern func forEach(f: (Int, NativePtr[Byte]) -> Int, ud: NativePtr[Byte], n: Int): Int = "for_each"

  func sumOfSquares(n: in Int): Int {
    val sq = { i: Int -> i * i }
    forEach(sq, sq, n)
  }
  ```

  C may call the callback any number of times, from any thread.  On
  `--target dotnet` the callback is a static trampoline method marked
  `[UnmanagedCallersOnly]` (so `ldftn` gives an address C calls with the
  platform convention, with no delegate marshalling, which Native AOT also
  supports), and the userdata a `GCHandle` to the closure.  On `--target jvm`
  the callback is an upcall stub (`Linker.upcallStub`, made on first use, one
  per callback parameter, bound to `Arena.global()`) over a static trampoline
  method, and the userdata a key in a process-wide handle table; pointer
  arguments cross the stub as 64-bit integers.  On `--target native` the
  trampoline is a synthesised C function and the userdata is the closure
  pointer itself.  Each trampoline recovers the closure from the userdata and
  calls it.  A panic or exception escaping a callback ends the process on
  every target, since it cannot unwind through C frames.

  **Lifetime.**  A closure passed directly is valid as userdata until the C
  function returns: the managed targets pin it for the call and release it
  afterwards, and native borrows it.  A callback the C library keeps and
  calls later needs a pointer that outlives the call:
  `nativeKeepCallback(f): NativePtr[Byte]` pins `f` (a `GCHandle` on .NET, a
  handle-table entry on the JVM, an ARC retain on native) and returns the
  userdata to pass for it; `nativeReleaseCallback(p)` unpins it once C will
  call it no more.  Both are confined by `N0100` like `nativeNullPtr()`.  The
  callback parameter itself needs no lifetime: a trampoline (and on the JVM
  its upcall stub) lives as long as the program.  The kept pointer must be
  passed beside a callback parameter of the same closure type; C calling a
  userdata after its call returned, or after its release, is undefined on
  .NET and native and an `IllegalStateException` (which ends the process) on
  the JVM, and releasing a pointer twice is undefined on .NET and native and
  an `IllegalStateException` on the JVM.

  ```
  @library("cb")
  extern func setHandler(f: (Int, NativePtr[Byte]) -> Int, ud: NativePtr[Byte]): Unit = "set_handler"

  @unsafe_ffi
  func install(onEvent: in (Int) -> Int): NativePtr[Byte] {
    val ud = nativeKeepCallback(onEvent)
    setHandler(onEvent, ud)
    ud    // release with nativeReleaseCallback(ud) after unregistering
  }
  ```

  On the managed targets a C binding adapts the closure where it is called,
  from its declaration, so a closure reaches a callback or userdata
  parameter only from the package that declares the binding (`T0184`
  otherwise); another package calls a wrapper function the declaring package
  exports, as a kernel's safe wrappers do.
- **Diagnostics.** `T0149`: an `extern func` without `@library` on a
  managed target.  `T0150`: an `@library` whose argument is not one
  non-empty string, or more than one `@library` on a declaration.
  `T0151`: a parameter or result type that cannot cross a C binding.
  `T0181`: a function-typed parameter with no userdata slot (every target).
  `T0184`: a closure passed to another package's C binding on a managed
  target.
- **Safety.** The `N0100` boundary of §11.6 applies unchanged: pointer
  values are confined to `@unsafe_ffi` functions, and the `extern func`
  signature itself is the audited boundary.
- **C memory and strings (D161).**  Two intrinsics read and write one
  byte of C memory on every target:
  `nativeLoadByte(p: NativePtr[Byte], offset: Long): Byte` and
  `nativeStoreByte(p: NativePtr[Byte], offset: Long, value: Byte): Unit`
  address `p + offset` (an `Int` offset widens; a wrong argument count is
  `T0042`, a wrong argument type `T0043`).  They are raw memory access with
  no bounds check, confined by `N0100` like `nativeNullPtr()`.
  `Std.Ffi` builds on them, every function `@unsafe_ffi`:
  `allocate(size: Long): NativePtr[Byte]` and `release(p)` take and return
  C heap memory (`malloc`/`free`; `allocate` panics when the heap is
  exhausted); `toCString(s): NativePtr[Byte]` copies `s` as NUL-terminated
  UTF-8 into a new buffer the caller releases; and
  `tryFromCString(p): Option[String]` copies the NUL-terminated UTF-8
  string at `p`, returning `None` for the null pointer or invalid UTF-8:

  ```
  @library("webview")
  extern func webviewSetTitle(w: NativePtr[Byte], title: NativePtr[Byte]): Int = "webview_set_title"

  @unsafe_ffi
  func setTitle(w: in NativePtr[Byte], title: in String): Int {
    val c = Ffi.toCString(title)
    val rc = webviewSetTitle(w, c)
    Ffi.release(c)
    rc
  }
  ```

## 12. Standard library

The standard library is its own package set, versioned independently of the language. Modules:

- `std.core` — primitives, collections, options, results
- `std.io` — file system, network, console (interface-based for testability)
- `std.time` — `Instant`, `Duration`, `Clock` interface, ISO 8601 parsing
- `std.text` — string manipulation, regex (RE2 syntax), encoding
- `std.collections` — Map, Set, List, Queue, plus immutable/persistent variants
- `std.json` — RFC 8259 conformant, source-generated serializers
- `std.http` — HTTP client and server primitives (interface layer over .NET BCL)
- `std.testing` — test runner, property generators, snapshot testing

API surface and stability guarantees: governed by `@stable(since="1.0")` / `@experimental` annotations on each `pub` item (D040 / Q011). See `docs/10-stdlib-plan.md` §"Stability cut" for the module-by-module cut list.

### 12.1 String method-syntax operations

`String` supports a set of built-in method-syntax (UFCS) operations that lower
directly to host `String` instance methods (`System.String` on .NET,
`java.lang.String` on the JVM). `s.indexOf(x)` / `s.lastIndexOf(x)` are the
one import-sensitive pair: with `import Std.String` in scope of the
compilation unit (the file, or the merged source of a multi-file package) —
**either form**, plain or `import Std.String as X` (#6496: the import form is
never a semantic switch) — the method spelling is UFCS sugar for the
`Option[Int]`-returning `Std.String.indexOf`/`lastIndexOf` free functions on
BOTH targets (#6124 on the JVM, #6348/#6496 on MSIL), and the type checker
types it so. Without a `Std.String` import the method spelling keeps the
host convention (`Int`, `-1` when absent). Callers that want the sentinel-int
form with the import in scope call the explicit
`Std.String.indexOfRaw`/`lastIndexOfRaw` free functions.

| Form | Result | Notes |
|---|---|---|
| `s.length` | `Int` | code-unit count |
| `s[i]` | `Char` | the character at code-unit index `i`; fails if that unit is a surrogate half (see below) |
| `s.codeUnitAt(i)` | `Int` | the raw code unit at index `i`, surrogate halves included (UTF-16 unit on .NET/JVM, UTF-8 byte on native) |
| `s.substring(start)` | `String` | from `start` to end |
| `s.substring(start, count)` | `String` | `count` units from `start` |
| `s.trim()` | `String` | leading/trailing whitespace removed |
| `s.trimStart()` | `String` | leading whitespace removed |
| `s.trimEnd()` | `String` | trailing whitespace removed |
| `s.replace(old, new)` | `String` | all occurrences |
| `s.split(sep)` | `slice[String]` | pieces between occurrences of `sep`; `[s]` when absent |
| `s.indexOf(sub)` | `Option[Int]` with `import Std.String` (either form); else `Int` | first index; `None` / `-1` if absent; ordinal |
| `s.lastIndexOf(sub)` | `Option[Int]` with `import Std.String` (either form); else `Int` | last index; `None` / `-1` if absent; ordinal |
| `s.contains(sub)` | `Bool` | |
| `s.startsWith(prefix)` | `Bool` | ordinal |
| `s.endsWith(suffix)` | `Bool` | ordinal |
| `s.toLower()` | `String` | culture-invariant fold (`String.ToLowerInvariant` on .NET, `toLowerCase(Locale.ROOT)` on the JVM) |
| `s.toUpper()` | `String` | culture-invariant fold (`String.ToUpperInvariant` on .NET, `toUpperCase(Locale.ROOT)` on the JVM) |
| `s.isNormalized()` | `Bool` | Unicode NFC normalization check (dotnet/JVM only — see native coverage note below) |
| `s.normalize()` | `String` | converts to Unicode Normalization Form C (dotnet/JVM only — see native coverage note below) |

A method call on a `String` that names none of these (and no `Std.String` function or extension the imports reach, or a method every value has such as `toString`) is **T0113** (#7204, D299), but what counts as "none of these" depends on the target. `--target dotnet` lowers `String` methods through a closed set, so any other name is rejected at check time (it was a codegen failure). `--target jvm` falls back to the JDK: any public instance method of `java.lang.String` and its supertypes (`s.getBytes()`, `s.chars()`, `s.codePointAt(i)`) is valid, resolved against the JDK's own metadata, and only a name the JDK does not have is T0113. `--target native` and tools that check without a target (the language server) do not report an unknown `String` method.

Search and prefix/suffix tests compare code units exactly (ordinal) on every
target; the process culture never affects them, and case conversion never
applies locale tailoring such as Turkish dotless I (#7260, #7261).

Every row in the table above (`.indexOf`/`.lastIndexOf` included) types as a
real function signature at compile time — argument count and argument types
are checked, and a wrong-typed argument or wrong arity is a `T0042`/`T0043`
error, the same as any other method call (#7335). This closed a gap where
these methods typed as the lenient `TyError` — which unifies with anything —
so a call through one of them (e.g. `s.substring(0, 2).indexOf(":")`) hid
every downstream type error instead of reporting one. This is bounded to the
names this table documents; an unrecognised method name on a `String`
receiver still degrades to `TyError` rather than a hard "unknown method"
error, since the two targets' actual resolvable-method surfaces genuinely
differ (MSIL's is closed to this table; JVM additionally resolves any real
`java.lang.String` method through auto-FFI, e.g. `.getBytes()` — see
D-progress-971).

String `==` / `!=` compare by value (not reference identity). An empty-string
check is the `Std.String.isEmpty(s)` free function (`s.length == 0`), not a
method-syntax form.

**Code units, characters and code points (D-progress-1006).** `s.length` and
every index count code units. A `Char` is a BMP scalar value (§2.1), so a
supplementary-plane character such as an emoji — two UTF-16 code units, a
surrogate pair — has no `Char`, and neither half of the pair is one:

- `s[i]` yields the `Char` at `i`, and fails when the unit there is a
  surrogate half: `IndexOutOfRangeException` on .NET and
  `StringIndexOutOfBoundsException` on the JVM (what an out-of-range `i`
  throws), with the message `string index: the code unit at this index is a
  UTF-16 surrogate, which is not a Char; use s.codeUnitAt(i) or
  Std.String.codePointAt(s, i)`. It never yields a surrogate `Char`.
- `s.codeUnitAt(i)` is the raw accessor, for code that genuinely works in
  code units (encoders, hashing, protocol parsers).
- `Std.String` supplies the decoding and non-failing views:

| Form | Result | Notes |
|---|---|---|
| `codeUnitAt(s, i)` | `Int` | free-function form of `s.codeUnitAt(i)`; `requires: 0 <= i < s.length` |
| `codePointAt(s, i)` | `Int` | the scalar value whose encoding starts at `i`: a surrogate pair decodes to its supplementary-plane value; a lone or trailing surrogate (or, on native, a byte that does not start a well-formed UTF-8 sequence) is U+FFFD |
| `codePoints(s)` | `slice[Int]` | every scalar value in order, ill-formed units becoming U+FFFD — how to walk a string's characters |
| `charAt(s, i)` | `Option[Char]` | `None` out of bounds or where `s[i]` would fail |
| `first(s)` / `last(s)` | `Option[Char]` | `charAt` of the first / last code unit |
| `charAtOrReplacement(s, i)` | `Char` | `charAt`, with U+FFFD for `None` inside the bounds — for scanners that dispatch on ASCII/BMP syntax and copy the text between delimiters with `substring` |

A `String` is not iterable: `for c in s` is a **T0126** error naming these
two views (`for cp in Std.String.codePoints(s)`, or an index loop over
`s.codeUnitAt(i)`). Every `codePointAt`/`codePoints` result is a scalar value
`Std.Encoding.codepointToString` accepts, so decoding and re-encoding a string
round-trips.

**`--target native` coverage note (#6588, #6778, #6755, #6240, #6779,
#6237):** the eleven methods `.trim()`/`.trimStart()`/`.trimEnd()`/
`.replace()`/`.toLower()`/`.toUpper()`/`.indexOf()`/`.lastIndexOf()`/
`.startsWith()`/`.contains()`/`.endsWith()` above are implemented for
`--target native` (`lyric-rt/src/lyric_string.c`), matching the
dotnet/JVM semantics documented here (including `.lastIndexOf()`'s same
import-sensitive `Option[Int]` gate).
`s.toLower()`/`s.toUpper()` on native apply a genuine Unicode *simple* case
fold generated from the full Unicode Character Database's own
`UnicodeData.txt` (`scripts/gen_unicode_case_tables.py`, checked-in
output — no network access needed to build), not the narrower five-script
hand-written table `.toLower()` originally shipped with. This is still
not the complete `SpecialCasing.txt` rule set: no locale-conditional
Turkish/Azeri dotless-I folding of plain ASCII "I", no German ß -> "SS"
expansion, no final-sigma positional form — every mapping is
unconditional and every output is a single scalar value. This matches
`ToLowerInvariant`/`ToUpperInvariant` on dotnet, which also fold one
scalar to one scalar. The JVM target (`toUpperCase(Locale.ROOT)`) is
locale-invariant too but applies the unconditional `SpecialCasing.txt`
expansions, so `"ß".toUpper()` is `"SS"` on the JVM and `"ß"` on dotnet
and native (#7076).
`s.replace(old, new)` on native treats an empty `old` as a no-op —
dotnet's `String.Replace` throws `ArgumentException` on an empty old
value and JVM's `String.replace` instead interleaves `new` between every
character; this runtime has no exception mechanism to surface the
dotnet behavior and neither host quirk is a clearly better default to
copy, so native picks the same input back unchanged. Native's indices are
byte offsets into the UTF-8 representation rather than the UTF-16
code-unit offsets `.length`/`s[i]` use on dotnet/JVM (D-N-006) — a
pre-existing target divergence, unrelated to these methods.

**`s[i]` on `--target native` (#6237, D-progress-1006):** `i` is a byte
offset (matching `.length`/`.substring`'s existing byte-indexed model), and
the character produced is the BMP scalar value decoded via UTF-8 starting at
that offset — never a raw byte. For ASCII text (where byte offset and
codepoint index coincide) this matches dotnet/JVM element-for-element; for
non-ASCII text a caller must iterate by codepoint-start byte offsets, exactly
as `.substring` already requires. An out-of-range offset panics, mirroring
`.substring`'s bounds check, and so does an offset that does not start the
well-formed encoding of a BMP character — a continuation byte, a
supplementary-plane character (which has no `Char`) or an encoded surrogate
— the native counterpart of the managed targets' surrogate-half failure.
`s.codeUnitAt(i)` returns the byte at `i`. `String + Char`
concatenation and `Char.toString()` are also implemented for
`--target native`, converting the `Char` via the same UTF-8 encoder
`s[i]`'s decode inverts (`lyric_string_from_char`); which operands are a
`Char` is the type checker's answer (§2.1, #9089), not a guess from the
operand's shape. Every `String`
scalar operation and `s[i]` documented in this section is now implemented
on `--target native`, **except** `s.isNormalized()`/`s.normalize()`
(#7304): native has no Unicode normalization tables in `lyric-rt` yet, so
both methods fail with an explicit compile-time panic naming the method
rather than silently miscompiling — a real native implementation is a
tracked follow-up.

### 12.2 Building and scanning strings

`a + b` on `String` allocates a new string and copies both operands, so
accumulating a result with `acc = acc + piece` in a loop costs time
quadratic in the result length on every target. `Std.String` provides
linear-time alternatives (#7257, #7258):

| Form | Result | Notes |
|---|---|---|
| `StringBuilder.new()` | `StringBuilder` | empty accumulator |
| `sb.append(s)` | `Unit` | amortised O(1) |
| `sb.appendChar(c)` | `Unit` | amortised O(1) |
| `sb.toString()` | `String` | the accumulated text; the builder stays usable |
| `join(sep, parts)` / `joinList(sep, xs)` | `String` | linear in the total length |
| `indexOfFrom(s, sub, from)` | `Option[Int]` | first match at or after `from` |
| `indexOfFromRaw(s, sub, from)` | `Int` | as above, `-1` when absent |

`StringBuilder` is backed by `System.Text.StringBuilder` on .NET and
`java.lang.StringBuilder` on the JVM; on `--target native` it collects the
appended pieces and `toString()` materialises them with a single allocation
(`lyric_string_concat_list`). `indexOfFrom` compares ordinally on every
target, requires `0 <= from <= s.length` (a `requires:` clause), and an
empty `sub` matches at `from`. Offsets are code units on .NET/JVM and byte
offsets on native, matching `.substring` on each target. A forward scan
that advances `from` past each match is linear in the input; re-slicing
the remainder with `.substring` after each match is not.

## 13. Tooling

### 13.1 Compiler

`lyric build` — compiles a project to a framework-dependent `.dll` (the fast inner loop). After a successful build the compiler prints elapsed time: `built foo.dll in 342ms` for a single-package build, or `built foo.dll (3 package(s), 1204ms)` for a project build. The default output name and artifacts are **target-aware**: `--target dotnet` (the default) writes `<source-stem>.dll` alongside a `<source-stem>.runtimeconfig.json` for `dotnet exec`, while `--target jvm` writes a self-contained runnable `<source-stem>.jar` (run with `java -jar`) and emits **no** `runtimeconfig.json` (a .NET-only artifact). An explicit `-o <output>` is honoured verbatim for either target. `lyric build` exposes two axes that are independent of each other and of `--target` (docs/63):

**Profile** (`--debug` / `--release`, default `--debug`) selects the build's checked-arithmetic, contract and native-optimisation behaviour (see the table below, §13); it is not yet a debug-symbol switch, because no target emits debug information (docs/63 bands B1-B7). **Shape** (`--shape portable|standalone|aot`, default `portable`) selects packaging; `--aot` and `--standalone` are sugar for the corresponding `--shape`. Any profile combines with any shape, so `--release --shape portable` yields an optimized framework-dependent DLL and `--debug --aot` yields a debuggable native binary.

`lyric build --release --aot <source.l>` produces a **self-contained Native AOT binary** (no managed runtime required at the deployment target): the compiler builds the managed DLL, generates a host project that references it plus the stdlib bundle, and drives `ilc` plus the platform linker, surfacing ILC trim/AOT warnings. `--rid <rid>` overrides the host runtime identifier (default: auto-detected). The native binary is written to the source stem (no extension) unless `-o` overrides it.

**What the profile changes today** (D163, D297, D307, D-progress-913; #6263):

| Behaviour | `--debug` (default) | `--release` | Targets |
|---|---|---|---|
| Integer overflow on `+ - *` and unary `-` (`Byte`, `Int`, `Long`, `UInt`, `ULong`) | panics | wraps (two's complement) | dotnet, JVM, native |
| `ensures:` and internal `requires:` | checked | not checked (`--release-contracts` or `@runtime_checked(release_contracts = full)` keeps them) | dotnet, JVM, native |
| clang `-O` level, when neither `--opt` nor `[native] opt_level` is given | `-O0` | `-O2` | native |
| `build_profile` define and `Std.BuildInfo.profile` | `debug` | `release` | all |
| IL or bytecode optimisation | none | none | dotnet, JVM |
| Debug information | none emitted | none emitted | all (docs/63 B1-B7) |

On `--target dotnet` and `--target jvm` the generated IL and bytecode have no optimisation pass in either profile; the CLR and JVM JIT compilers optimise both identically. This is a tracked gap, not a silent no-op (#8946, 2026-11-09). A program whose result differs between the two profiles is therefore differing only through the first two rows.

**`--release` no longer implies AOT.** Before the profile/shape split it selected a packaging mode; it now selects the optimization profile only, and `--aot` (or `[build] shape = "aot"`) is required for a native binary. A `--release` build that resolves to a non-`aot` shape and named no shape on the command line prints a one-line note saying so. Diagnostics: `F0040` (`--debug` and `--release` together), `F0041` (conflicting shape spellings, e.g. `--aot --shape portable`), `F0042` (`[build] kind = "aot"`, removed — use `shape = "aot"`), `F0043` (shape invalid for the target, e.g. `--target native --shape portable`, since a native build is AOT by construction), `F0044` is retired (it reported `standalone` as unimplemented, #6262; the number is not reused). `--watch` is rejected on a packaging shape (`standalone`, `aot`) rather than on `--release`, because the packaging build is too slow to rerun on every edit; `--define` and manifest `[build.define]` reach every shape, since a packaging shape compiles its staging artifact through the ordinary build.

**`--shape standalone`** (D297) writes a *directory* (`-o <dir>`, default `<stem>` beside the source) holding the executable `<dir>/<name>`. On `--target dotnet` it is a self-contained deployment: an apphost patched to start the program, the installed `Microsoft.NETCore.App` runtime and `hostfxr`, the program and every assembly the build staged, and a `runtimeconfig.json` that lists the framework under `includedFrameworks`; the program is still JIT-compiled, so reflection and dynamic loading work. On `--target jvm` it is a `jlink` runtime image (`runtime/`, modules from `jdeps` plus the ones the runtime support classes reach), the program and Maven jars in `lib/`, and a shell launcher. The runtime bundled is the one on the build machine, so only the host `--rid` is accepted and the target is Linux for `--target dotnet`, Linux or macOS for `--target jvm`. A directory that a previous standalone build wrote is replaced; any other non-empty directory is refused.

**Contracts in `--release`** (D297, book chapter 17 section 17.4): `ensures:` clauses and the `requires:` clauses of non-`pub` functions and methods are not checked; the `requires:` of `pub` functions, range subtype checks and type invariants always are. A method of a record, an `impl` block or a protected type follows the same rule: a record or protected-type member takes the visibility of its type, so its `requires:` is kept only when the type is `pub`; an `impl` method is reached through its interface, so its own `requires:` is kept, its `ensures:` is never checked, a protected type's `invariant:` clauses are always checked, and the `requires:` an `impl` method inherits from its interface is kept, since an interface method is callable from outside the package, while its inherited `ensures:` is not (D307). `--release-contracts` (the `release_contracts=full` define) or `@runtime_checked(release_contracts = full)` on a package keeps every check. The standard library and `@proof_required` packages are never elided, the clauses stay in the contract metadata.

**Single-file dependency resolution (`--target dotnet`/`jvm`).** A single source file compiled directly (`lyric build <source.l>`, not via a manifest's `[project.packages]`) can resolve dependencies from a nearby `lyric.toml`: an explicit `--manifest` wins, otherwise the nearest `lyric.toml` is discovered by walking up from **the source file's own directory** (not the invoking shell's working directory — `lyric build sub/dir/foo.l` finds a manifest relative to `foo.l`, matching what a project rooted at `sub/dir/` would see). When that manifest declares workspace/path dependencies, `[nuget]`/`[maven]` assets, or `[features]`, the compiler resolves them exactly as project mode does and synthesizes a one-package project request so the file compiles against them — including colocating the resolved dependency DLLs beside a runnable program's output. There is no new syntax for declaring a dependency inside the `.l` file itself; dependencies only ever come from an actual manifest. This never triggers an implicit `lyric restore` or network access: a dependency the manifest declares but that has not been built yet fails the build with an actionable error rather than silently compiling without it. When no manifest is found (or one is found but declares nothing dependency/feature-relevant — the overwhelmingly common case), compilation is unchanged from before this capability existed.

**A single file's features (D182).** The features a single source file is compiled with are chosen once, by `Lyric.Discovery.singleFileSourceBuild`, for every command that compiles, checks or proves it alone — `lyric build`, `lyric run`, `lyric test`, `lyric check`, `lyric prove` and the language server — on every target, `--target native` included. The file's manifest is the explicit `--manifest`, otherwise the nearest `lyric.toml` with a `[package]` section above the file (the discovery above, walking up from the file's own directory with the path made absolute and its `.` and `..` segments resolved, so `../tools/gen.l` finds what `/abs/tools/gen.l` finds, never a manifest above the working directory); its `[features]` are resolved for the target as a project build resolves them (`default` unless `--no-default-features`, every declared feature under `--all-features`, plus `--features`, then normalized to the target), **whether or not the manifest's `[project.packages]`/`[project.tests]` entries list the file**. So a script next to a project — `tools/gen.l` beside a manifest that lists only `src/` — is compiled, type-checked, tested and proved with the same items by `lyric build`, `lyric run`, `lyric check`, `lyric test` and `lyric prove`. With no manifest the file has no features. An explicit `--manifest` that cannot be read or does not parse is a hard error from every one of these commands (`prove: cannot read manifest <path>: ...`, or the parse error), never a build with no manifest. Features are declared in a manifest's `[features]` table, so with no manifest there is nothing for `--features` to select, and `--features` on such a file is error **`F0049`** from every command that takes it (`build`, `run`, `test`, `prove`), with nothing compiled or run, rejected up front under `--watch` and `--aot` too: `error[F0049]: --features a selects features a manifest's [features] table declares, but dup.l has no manifest (no lyric.toml with a [package] section in its directory or any parent); declare the features in one, or pass --manifest <lyric.toml>`. When the nearest `lyric.toml` is broken, the message names it and its parse error instead. `--no-default-features` and `--all-features` select nothing without a manifest and are accepted. A `--features` name the manifest does not declare is not reported yet.

`lyric build <source.l> --target native [-o <out>] [--triple <llvm-triple>] [--opt 0|1|2|3|s]` — compiles through the **LLVM native backend** (D-N-001..014) to a self-contained executable: the self-hosted front/middle end lowers the user package plus the reachable slice of its stdlib import closure to LLVM textual IR, where a method-style call on a receiver of a type the checker resolved marks only that type's methods and the free functions that accept it (a same-named function over another type is not linked, #8413; the receiver may be a field chain such as `client.retry.decide(n)`, and a field default's calls are followed like a function body's, #9136), then drives `clang` to optimise and link against the `lyric_rt` runtime (ARC intrinsics, strings, collections, platform helpers), `libm`, and `libpthread` (on Windows, the UCRT and the system libraries `bcrypt`, `shell32`, `advapi32`, `ws2_32`, `secur32`, `crypt32` and `ncrypt`). The default output is the source stem with **no extension**, or with `.exe` for a Windows target (`--triple x86_64-pc-windows-msvc`, or no `--triple` on a Windows host); an `-o` path without `.exe` gets one for a Windows target, since Windows starts a program only by its extension. `--triple` cross-compiles (defaults to the host triple per `clang -print-effective-triple`); `--opt` sets the clang optimisation level. Both default from the manifest's `[native]` table (§3.6) when present — `triple` / `opt_level` — with the CLI flags overriding. When neither `--opt` nor `[native] opt_level` supply a value, the level now defaults from the **build profile axis** (docs/63 §3.1, #6263) instead of an unconditional `2`: `-O2` under `--release`/`profile = "release"`, `-O0` under the default `--debug` profile — resolved once, at the CLI layer (`Lyric.Cli.resolveNativeOptDefault`), for `--target native` only. `[native].extra_libs` adds `-l<name>` link flags with no CLI equivalent. Every error diagnostic from the front and middle end — parse, `@cfg` erasure, the type check, the mode check, contract elaboration, `?`-propagation, monomorphization, and weaving — fails the build before codegen, exactly as on `--target dotnet`/`--target jvm`: the command exits non-zero, writes no binary, and `lyric run`/`lyric test` run nothing; warnings (e.g. `W0002`) are printed and do not stop the build (#7910). The `Std.*` packages a native build compiles from source — each package in the program's import closure, its `_kernel_native/` kernels included — are type-checked the same way, each against the packages its own imports reach and with the native intrinsics in scope: an error in one stops the build, reported against the stdlib file's path (`<path>: error[T....] line:col: ...`), and the stdlib's warnings are not printed (#7933). When `clang` is not installed the diagnostic (`N0001`) names the missing tool and leaves the emitted `.ll` next to the requested output so it can be compiled manually; `lyric_rt.a` resolves from `$LYRIC_RT_PATH`, the installed `lib/` layout, or the dev tree's `lyric-rt/build/` (`N0003` when absent). A codegen-time value/type mismatch `Lyric.LlvmCodegen` cannot coerce (`coerceTo`, e.g. a call argument against an extern generic collection method — `List[T].add`/`Map[K, V].add`, … — the type checker admits with no argument validation at all) is contained as `N0007` rather than an unhandled host exception (#7452); a wider `Int`/`Long` argument narrowing to a declared-narrower `Byte`/`Int` slot (matching MSIL's implicit `List<byte>.Add` narrowing and JVM's `i2b`) is not an error at all. Supported surface (Phases N1–N4, D-progress-540 and D-progress-545..552, D-progress-562, D-progress-568, D-progress-713): Linux x86-64/AArch64, macOS AArch64, and Windows x86-64 (`x86_64-pc-windows-msvc`, D205; see the Windows paragraph below); scalars and Strings; records (methods, defaults, mutable fields; a record's methods are named by their record, so two records in a package may share a method name, and a bare call inside a method to a method of the receiver's type is `self.m(...)`, ahead of a same-named free function, as on dotnet and the JVM; a record with no `var` field whose fields are scalars, enums, distinct types or other such records is an LLVM struct value with no heap allocation or ARC (docs/67 §4.2), boxed only inside `List`/`Map`/`Task` slots, and a union whose every payload field is by-value, nullary cases included (`Option[Int]`, `Option[Vec3]`, a user union of scalars), is an inline tagged struct `{ i32 disc, i32 pad, [W x i64] payload }` with the same properties, while records and unions with a reference payload, recursive unions, records with a `var` field and opaque types keep the shared heap form; a by-value record that implements an interface stays a value, and an upcast to the interface copies it into a refcounted box the interface value owns (#8010), and a bound call of a `Self`-taking method through a type parameter (`x.pk(y)` in a function `where T: Pick`) boxes a by-value `Self` argument for the call and unboxes a `Self` result of the implementing type (D1177), an `extern func` taking or returning a by-value record, directly or in a callback type, passes it as C passes the struct on x86-64 (System V), Windows x64 (the Microsoft x64 convention: a record of 1, 2, 4 or 8 bytes in one integer register, any other size by a pointer to a caller-made copy and returned through a hidden result pointer, D205), AArch64 (AAPCS64) and wasm32 (the basic C ABI): coerced into registers, `byval` memory, or an `sret` result, as clang lowers the matching C prototype (#8009), while an inline array or union in an `extern func` signature, or a by-value record on another target, is rejected as **N0010**; an `array[N, T]` of by-value elements is the inline LLVM array `[N x T]`, one of any other element type a reference-counted heap array, and an array type with no native layout is **N0020**, §2.7), **opaque types** (an `OpaqueTypeDecl` reshapes into the equivalent record at codegen time, `@nativeDtor("symbol")` makes the destructor call a C function with the first field (§2.8, D283), so construction, field access, and ARC release lower identically to a record on both the single-file and bundled-stdlib compilation paths — opacity is a front-end visibility rule, not a codegen difference; `@projectable` is refused with `N0101` since native has no `<Name>View` projection-type codegen yet), unions, enums, distinct types (range-checked), tuples, and pattern matching; non-generic **interfaces** — `impl I for Record` synthesises a per-interface vtable and a heap-boxed fat pointer (D-N-016), with implicit upcast at argument/return/binding positions, vtable dispatch on interface-typed receivers (an `out`/`inout` parameter of an interface method passes the argument's place through the vtable as a direct call does, #8183; an `out`/`inout` `Self` parameter takes a place of the interface type, which the call fills from a cell holding the implementing object and re-boxes with the receiver's vtable once the method returns, #8252 (`N0023` at the argument when the place has another type, or the method is `async`); a reference passed `in`, or the receiver, of a call that also passes a place by reference is retained for the call, so `swap(k, k)` cannot free what the callee still reads), and — since #7600 — a call on the CONCRETE record receiver (`sq.area()` where `sq: Square`, not interface-typed) resolves directly to the impl method (`registerImplDirectMethods` indexes each non-generic impl method under `<pkg>.<record>.<method>/<arity>`, package-qualified so same-named records in different packages of one native bundle never alias each other's methods, #7627); a record's own-body method sharing a name with one of its impl methods, or two impls of the same record sharing a method name, is rejected at compile time as **T0139** on every target, so there is no cross-target tie-break to reproduce; generic records/unions/functions via call-site monomorphization, a generic record's methods included, and the methods of an `impl[T] I for R[T]` block (called on an instance, or through the interface, which gets one vtable per instantiation, #8300); a call that leaves out defaulted arguments, named or not, takes each omitted one from the declaration the call resolves through (the free function, the record or `impl` method, the protected `entry`, or the interface member for a call on an interface-typed value), as on dotnet and the JVM (#7985); a default expression, of a parameter or of a record or protected-type field, means the names of the package that declares it (its own declarations and imports), whichever package makes the call or builds the value (#8850, #9136), and an interface or `impl` method may write its receiver as an explicit `self` parameter; closures, which capture by value under ARC, except that a captured variable something assigns (the function, a lambda, or an `out`/`inout` argument) lives in a shared reference-counted cell, so every side sees every write, as on dotnet and the JVM (#10539); `NativeWeak[T]` with `upgrade(): Option[T]`; **protected types**, generic ones included (one layout per instantiation, D176) — `entry`/`func` members both lock a runtime-sized monitor buffer (a reentrant mutex plus the condition `when:` barriers wait on, D175) via a codegen-synthesised lock/unlock wrapper around a desugared inner body (D-N-017), field-args and no-arg (all-defaults) construction; a member's `out`/`inout` parameters are pointers the wrapper forwards to the inner body, an entry called through an interface included (#8184). Memory is ARC-managed per `docs/native-plan/04-arc-design.md` and the emitted protocol is leak-checked under AddressSanitizer in CI. The raw FFI surface is mode-checker-gated (`N0100`): `NativePtr[T]` type expressions, `nativeAddrOf(x)` (address of a `var` local; the pointer must not be returned or stored in a heap type), and `nativeNullPtr()` are admitted only inside functions annotated `@unsafe_ffi` and in `_kernel_native/` package files, with `extern func` parameter/return positions exempt as the audited boundary. An `extern func` parameter may be declared with a function type whose last parameter is `NativePtr[Byte]` (the userdata slot); a Lyric closure passed there is wrapped in a compiler-synthesised C-ABI trampoline, and the same closure value passed in a `NativePtr[Byte]` argument position lowers to the closure pointer itself, so callback-driven C APIs (`pthread_create`-style) work end-to-end. `List[T]`/`Map[K, V]` lower to the lyric-rt kernels (Map keys must be String or a scalar type), with `for` loops over lists, indexing, and the `Std.Collections` accessors (`newList`/`newMap` need their element types from a binding annotation or explicit type arguments; `mapGet` is the Option-returning map read). `slice[T]` shares the RC'd `List[T]` representation (D-N-015), supporting `for`/indexing/`.length`/`toArray()`/`.slice(start, stop)`/`.concat(other)`/`.append(x)` (the latter three added in D-progress-809 as never-mutating combinators — each returns a fresh list, source untouched, with the same half-open `[start, stop)` bounds and panic contract as the MSIL/JVM twins), and unlocks bytes-mode file I/O, directory enumeration, and `Std.Environment.args()`. A non-generator `async func` (D-N-022, §7.1) compiles to a real LLVM coroutine driven by the runtime's cooperative single-threaded scheduler: tasks run hot until their first genuine suspension, direct calls await in place, `spawn` (§7.4) holds the un-awaited task for a later `await`, spawned tasks genuinely interleave, with two async leaves inside async bodies — `Std.Time.sleepMillis` parks only the calling task, and `Std.Process.runCapture` (D-N-023) captures its subprocess through a nonblocking op with `timeoutMs` honored; `scope { }` is a real lexical scope (its ARC releases and `defer` blocks run at scope exit). `defer` (D-N-020, §4.3) is supported for normal-exit paths (fall-off, `return`, `break`, `continue`) via a per-scope deferred-block stack mirroring the ARC scope-exit mechanism; a `defer` registered before a `panic` does not run, since native has no unwinding to trigger it. Not yet lowered (reachable code using them fails the build with a construct-naming diagnostic): generic interface methods, (an interface's default method takes a vtable slot like an abstract one: the `Lyric.ImplDefaults` pre-typecheck synthesis, D-progress-760, copies its body into every impl that omits it, so each impl's vtable points the slot at the impl's own method, #7985), protected-type invariant re-checking, a `config { }` block (`N0025` at the block, #7435: the build stops before codegen), `@projectable opaque type` (`N0101` — the `<Name>View` projection type and `toView()`/`tryInto()` codegen exist on `--target dotnet`/`--target jvm` only; the opaque type itself lowers fine without `@projectable`), `Set[T]`, async generators (`yield` inside `async func`, `N0099`), and the implicit `cancellation` parameter. `lyric build --manifest ... --target native` (N9.7, D-progress-854, #6809) now resolves and compiles a project's own `[project.packages]` multi-file structure — the same table `lyric-web/lyric.toml` uses — reordering the assembled units so the `main`-declaring package always drives C-`main` synthesis regardless of its position in the manifest (the entry is the first package listed in `[project.packages]` that declares a zero-argument `main`, as on dotnet and the JVM; another package's `main`, a library's, keeps a package-qualified symbol and stays an ordinary function other packages can call, D1467, #10026); `--triple`/`--opt` CLI flags (non-empty) thread into a project build the same way they do for single-file builds, overriding the manifest's own `[native]` table (#6815 item 2). A manifest's `path = "..."` and `{ workspace = true }` `[dependencies]` compile from source into the same native build (#7833), like `--target jvm`: native has no restored-binary concept, and a Lyric dependency's source is always local, so the dependency's own DLL is never built. The dependencies of those dependencies are included too, each package compiled once, and each dependency package is `@cfg`-erased with its own manifest's `[features]` (its defaults, plus the target pseudo-feature) rather than the consumer's. A registry dependency links from its published native satellite (§3.6, `lyric restore`), whether the project declares it or a path or workspace dependency does: restore locks and downloads both alike, the project's own declaration of a package choosing its version, and two versions reached only through source dependencies are `B0076`. A registry dependency with no restored satellite, and a git dependency that `lyric restore` has not checked out, fail the build with `build: dependency '<name>' is a registry dependency; --target native compiles Lyric dependencies from source and links a published library only from a satellite `lyric restore --target native` recorded` (or `... is a git dependency ...`). A `[nuget]` or `[maven]` table names .NET or JVM libraries, which a native build does not link; it is reported as a warning, since a manifest that targets several platforms may declare one. A single-file `--target native` build (no `--manifest`) still compiles only its own file, with the features of its manifest (D182: the `@cfg` items a `--target dotnet` or `--target jvm` build of the file erases with the same flags, normalized to `native`). `lyric run --manifest ... --target native` builds and directly executes the produced binary (#6815 item 3a); `lyric test --manifest ... --target native` runs a project's `[project.tests]` (§13.2, D607). `--triple wasm32-wasi` (docs/35 W2, D-progress-1028) targets WebAssembly: the build links with the wasi-sdk's clang (`$WASI_SDK_PATH`; `N0009` when unset or without a `bin/clang`) against the wasm32 runtime archive (`$LYRIC_RT_WASM32_PATH`, the installed `lib/lyric_rt-wasm32-wasi.a`, or the dev tree's `lyric-rt/build-wasm32-wasi/lyric_rt.a`; `N0003` when absent; `$LYRIC_RT_PATH` is the host archive's override and never applies), emits the wasi-libc `__main_argc_argv` entry point, treats any wasm-ld signature-mismatch warning as a link error, and produces a core `.wasm` that runs under a WASI runtime such as wasmtime. The process, TCP, TLS and HTTP-server capabilities WASI lacks resolve to runtime stubs that report the failure a real spawn or connect failure reports (`Std.Process.run` returns `Err`); a program that reaches the TCP, TLS, piped-process or HTTP-server kernels links and fails at runtime with the same typed errors (`Std.HttpServer.startListener` panics on its failed bind, since WASI has no sockets or threads), and `scripts/audit-native-extern-abi.sh` keeps every kernel extern's signature equal to the runtime's wasm32 ABI. (List literals and module-level `val` references now lower — #5977 — so `@build_const` / `Std.BuildInfo` / `--define` work on native single-file AND project builds; see §13.1.) `--triple x86_64-pc-windows-msvc` (docs/67 G9, D205) targets Windows x86-64 with the MSVC C runtime and ABI; it is the one Windows triple, and any other (`x86_64-w64-windows-gnu`, `aarch64-pc-windows-msvc`, ...) is **N0025**. The build links with `lld-link` (`-fuse-ld=lld`) on every host: on Windows clang finds the Visual Studio C runtime and Windows SDK itself, and a Linux host cross-compiles when the `INCLUDE` and `LIB` environment variables name an MSVC CRT and Windows SDK (a sysroot unpacked by `xwin`, say). The runtime archive resolves from `$LYRIC_RT_WINDOWS_PATH`, then on a Windows host `$LYRIC_RT_PATH`, the installed `lib/lyric_rt-x86_64-pc-windows-msvc.lib`, or the dev tree's `lyric-rt/build-x86_64-pc-windows-msvc/lyric_rt.lib` (`make -C lyric-rt windows`; `N0003` when absent). On Windows, paths, environment variables and command-line arguments cross the Win32 boundary as UTF-16 and reach Lyric as UTF-8; standard streams are binary (a `\n` stays `\n`), and output that reaches a console is written as UTF-16 so non-ASCII text shows whatever the console code page; a panic exits with status 3 and no error dialog; `@library("c")` and `@library("m")` name the UCRT every program links and add no link argument. Child processes (`Std.Process`, `Std.ProcessCapture`) behave as on POSIX (D208): a bare program name is looked up on `PATH` only (never in the current directory), with `.exe` appended first unless the name already ends in `.exe` or `.com` (so `python3.12` runs `python3.12.exe`); arguments are quoted so the child's `CommandLineToArgvW` returns them unchanged; a batch file (`.bat`, `.cmd`) is refused as a spawn failure (`ENOEXEC`), since Windows would run it through `cmd.exe` and re-parse its arguments, so run `cmd.exe /c` explicitly to opt in to that; a timeout or kill ends the child's whole process tree (a Job Object) and the child reports status 137 (128 + SIGKILL, as on POSIX); a crash reports its NTSTATUS as a negative exit code. Sockets are Winsock and TLS is Schannel (D271): `Std.Tcp`, `Std.Tls`, `Std.Http` and `Std.HttpServer` behave as on Linux, with these differences. Certificates are verified against the Windows certificate store (system trust), the pinned anchors only (exclusive trust), or either (additive trust), with revocation not checked. A server identity's private key is stored in the user's CNG key store for the life of its context, because Schannel cannot use an in-memory key. Its intermediate certificates are added to the user's Intermediate Certification Authorities store, from which Schannel builds the chain it sends. TLS 1.3 needs Windows 11 or Server 2022, so a TLS 1.3-only context fails on older releases. A listening socket is bound with `SO_EXCLUSIVEADDRUSE`. A TLS server refuses a client whose ALPN offer shares no protocol with its own (RFC 7301's `no_application_protocol`), where Linux and macOS complete the handshake with no protocol. A path of 248 characters or more reaches Win32 in its extended-length `\\?\` form (`\\?\UNC\` for a share), so file and directory operations are not limited to `MAX_PATH` (D213). A native build whose clang flags include `-fsanitize=address` (the AddressSanitizer self-tests use this through `Lyric.LlvmBridge`) links the runtime built against the DLL C runtime (`$LYRIC_RT_WINDOWS_MD_PATH`, the installed `lib/lyric_rt_md-x86_64-pc-windows-msvc.lib`, or the dev tree's `lyric_rt_md.lib`), since AddressSanitizer on Windows works only with that runtime, and copies clang's `clang_rt.asan_dynamic-x86_64.dll` beside the executable; **N0026** when clang has no such DLL or it cannot be copied.

Without `--shape`, a native build produces an executable and so needs a `func main()` with no parameters; one that has none stops with **N0038** before clang runs. A library is published with `lyric publish` (docs/76), and a `--shape` output is loaded by a host.

**Unsigned integers on `--target native` (D308, #8637).** `ULong` and `UInt` are supported, with the semantics of §4.1 and the other targets: they lower to `i64` and `i32`, the same layout, ARC behaviour, C ABI and collection representation as `Long` and `Int` (so `List[ULong]`, `Map[UInt, ULong]`, record fields and extern parameters need no special case), and every operation whose result depends on signedness reads it from the unsigned-operand marker the type checker spells on the operand (`recordUnsignedOperand`, #7812). `<`, `<=`, `>`, `>=` use the unsigned predicates, `/`, `%`, `/=` and `%=` use `udiv`/`urem` with only the zero check (no `MIN / -1` case exists), `.shr` is a logical shift, a range pattern orders its bounds unsigned, `println`, `toString`, interpolation, `String + x` and `format1`-`format4` render the unsigned value (`lyric_string_from_uint`, a `UInt` zero-extends first), and a `u16`/`u32` literal above `Int.MaxValue` is the `i32` bit pattern of the `UInt`. `.toULong()` and `.toUInt()` zero-extend (and `toUInt` of an `i64`-lowered literal keeps the low 32 bits). The checked `ULong.toLong()` and the unsigned `toDouble()`/`toFloat()` (D278) are lowered before the backend runs, so they behave as on the managed targets, including the `ULong value is above Long.MaxValue and does not fit in a Long` panic.

**Prebuilt standard library on `--target native` (docs/76 §12.3).** Release archives carry a set for every supported triple (not the NuGet tool package). When `lib/native-std/<triple>/` (the Linux vendor and macOS version dropped from the triple: `x86_64-unknown-linux-gnu`, `arm64-apple-darwin`) sits beside the `lyric` binary (or under `$LYRIC_NATIVE_STDLIB_DIR`) and `LYRIC_STD_PATH` is unset, a native build for that triple reads `Std.*` from the package interfaces there and links `libLyric.Stdlib.a`; no standard library source is needed. `--shape` builds and triples without a set compile from source as below. A set that is incomplete or was written by another compiler is `B0070`. `Std.Format`, `Std.Regex`, `Std.RegexSafe` and the .NET-only kernels are not part of a prebuilt set, and a function native cannot lower fails a build that refers to it with `N0007`, as it does from source.

**Standard library lookup on `--target native` (#8455).** Without a prebuilt set, a native build compiles the standard library from source, found in `$LYRIC_STD_PATH`, else in `lyric-stdlib/std` beside the `lyric` binary or its parents, else in the current directory or its parents. If none of them holds sources, the build stops before codegen with `N0029`, which names each location searched; an import of a `Std.*` package that the sources found do not declare is `N0030`. Neither falls through to an unrelated `N0007` unresolved-call error in codegen.

**Bundled-stdlib check cache on `--target native` (#7971, D301).** A native build type-checks each bundled `Std.*` package its program reaches. A package whose check is clean is remembered in `$LYRIC_CACHE_DIR/native-stdlib-check/` (default `~/.lyric/cache/native-stdlib-check/`), keyed by the compiler's own files and version, the target OS, and the source text of the package and its import closure; a later build with the same key skips the check. A damaged, foreign or unwritable entry only means the package is checked again, and the generated code is the same either way. `LYRIC_CACHE_DIR=off` disables the cache; `LYRIC_TRACE_STDLIB_CHECK_CACHE=1` prints `hit`, `miss` or `miss-stored` per package on stderr. The directory can be deleted at any time.

**`config { }` blocks on `--target native` (#7435).** A config block (§ config blocks, `docs/25-config-blocks.md`) is supported on native. Each field becomes a module-level value filled in before `main` runs, from the env var `LYRIC_CONFIG_<PKG>_<BLOCK>_<FIELD>`, with the dotnet and JVM behaviour: an unset or empty var takes the default; a required field with none, a value that does not parse (`G0003`), or a value outside a range field's bounds (`G0004`) prints its message to stderr and exits with code 78 before `main`. `Std.ConfigOverride` reports `Unsupported` on native: the program cannot register an override before the fields are read.

**Dependency packages on `--target native` (D218, #8429).** A project's own packages are compiled in full. The packages of its path and workspace dependencies are compiled by reachability, like the bundled standard library: only the code the project's own packages can reach is lowered, so an `extern func` of a dependency that nothing reachable calls does not name its `@library`, the link does not need that library, and the dead code adds nothing to the binary. A record's methods, a protected type and the `impl` of a record are lowered once reachable code calls a method of that name, constructs the type, or (for an `impl`) constructs the record; a field default and an invariant run only when the record is constructed. A dependency's module `val` initializers are always reachable, since every module value is initialised before `main` (§4.4, D1726). A `--shape module` or `--shape component` build exports every `pub` function of every package it links and so lowers dependencies in full. On `--target dotnet` and `--target jvm` a dependency is a compiled library and is unaffected.
`lyric build <source.l> --target native --triple wasm32-wasi --shape module` (docs/35 W3, D-progress-1029) builds the **browser / JS-host module**: the same wasi-sdk link as the plain wasm32 build, as a reactor module (`-mexec-model=reactor`: no `_start`, an `_initialize` the glue calls, a 1 MiB stack) that exports every `pub func` of the program's own packages whose parameters and result are `Int`, `Long`, `Bool`, `Byte`, `Float`, `Double`, `String` or `Unit` (not generic, overloaded or `out`/`inout`; an `async func` over those types is exported too and becomes a Promise-returning JS function), plus `__main_argc_argv` when a `main` exists. The build writes `<name>.wasm` (the default output), `<name>.js` and `<name>.d.ts`: an ES module whose `instantiate(source?, { stdout, stderr, stdin, args, env, imports })` satisfies the module's few `wasi_snapshot_preview1` imports (stdio, clock, random, args, environment; every other call answers `ENOSYS`), returns an object with one typed wrapper per export (`Long` is a `bigint`, a `String` argument is copied into linear memory and released after the call, a returned `String` is copied out and released), `run(args)` for a `main`, and `flush()`. An async export is not blocked on: the glue starts the task, then drives the runtime's cooperative scheduler (`lyric_wasm_poll`) from `setTimeout` until the task completes and resolves the Promise with its decoded result, so `Std.Time.sleepMillis` and concurrent async calls interleave on the host event loop; a synchronous `run()` whose program sleeps blocks through `poll_oneoff` instead (`Atomics.wait` where the host allows it, a spin elsewhere). A `pub func` the glue cannot carry (a record, list or option in its signature, one of the exclusions above, or a name the glue object itself uses: `run`, `memory`, `flush`, `raw`, `then`) is left out with a `W0040` note on stderr; nothing is dropped silently. A panic traps (`WebAssembly.RuntimeError`) with its message already delivered to the `stderr` hook, and the instance must not be reused. A program calls JavaScript through **host imports**: an `extern func` marked `@wasmImport("module")` (the string after `=` is the import name, so `@wasmImport("ui") extern func applyPatch(json: String): Unit = "apply"` imports `ui.apply`) compiles to a wasm import from `module`, with `Int`, `Long`, `Bool`, `Byte`, `Float`, `Double`, `String` and `Unit` parameters and results (`N0014` otherwise, and for a malformed annotation: no argument, a non-string argument, an empty module name, or a name containing a quote or backslash). The glue wraps the function the host passes as `instantiate(source, { imports: { ui: { apply(json) { ... } } } })`: a String argument arrives as a JS string, a `Long` as a `bigint`, a String result is copied into a fresh Lyric String, and instantiation fails with a `missing host imports` error naming each import the host did not supply; the generated `.d.ts` types the `imports` option (`LyricHostImports`), so a TypeScript host cannot omit one. The imported function's LLVM name is namespaced, so an import named `log` never collides with libm's. `@wasmImport` is accepted only with `--shape module` (`N0015`). A synchronous import is the route for a host call that returns at once (rendering a patch, a clock, logging); an operation that completes later (`fetch`) is a **promise import**, `@wasmImport("module", promise)` (D-progress-1048): the extern is declared with the plain result type, the JS function may return a Promise (or the value), and a call from an `async func` suspends the calling task until it settles, like any async call (`spawn` inside a `scope` runs several at once); a rejected promise panics the waiting code with `host import failed: <message>`, and a call from a synchronous function aborts with a message naming the fix, since the host cannot finish the operation until the call returns. `Std.Http` compiles against a `fetch`-backed kernel twin in the module shape (D-progress-1049): requests go through a built-in `std.http.fetch` promise import (replaceable through `imports['std.http']`), and TLS options and Unix sockets fail every request with `ConnectionFailed` instead of being ignored (`tlsConfigSupported()` is `false`). The import's arguments are the method, URL, header lines, content type, body, whether there is a body, whether redirects are followed, and whether the body is base64: a binary body (`withBytesBody`) is passed as base64 with that last argument set, and the built-in import hands `fetch` the decoded bytes. In `--shape component` a promise import is a WIT `async func` import (D184 item 5): the generated wrapper is an `async func` that stores the arguments into a memory image, makes the async-lowered core call (flat arguments up to 4, else the image's address, and a return area for the result), and awaits a host task that the subtask's `RETURNED` event finishes, then reads the result from the return area; the image and area stay allocated until then, so the host may read the arguments and write the result late. Any parameter and result type a component host import allows works. A host-side rejection is not delivered to the Lyric code, since the Component Model carries a failure only as a `result` in the signature: under jco the pending export call rejects with the host's error instead. A subtask the host cancels fails the awaiting code with `host import was cancelled before it returned`. `--shape module` is valid only with `--target native` (`F0043` otherwise) and needs a wasm32 triple (`N0011`); `--shape component` (docs/35 W4, D-progress-1032) builds a **WebAssembly component** instead: the same reactor link, with a WIT document generated from the exports (one interface per exporting Lyric package, one world `<package>-world`, package `lyric:<package>@<version>`; names kebab-cased, `Int`/`Byte`/`Bool` -> `s32`/`u8`/`bool`, `Long` -> `s64`, `Float`/`Double` -> `f32`/`f64`, `String` -> `string`, `Unit` -> no result; also `Option[T]`/`T?` -> `option<T>`, `Result[T, E]` -> `result<T, E>`, a tuple `(A, B)` (two or more elements, none `Unit`) -> `tuple<a, b>`, `List[T]` -> `list<T>`, `Map[K, V]` -> `list<tuple<K, V>>`, a plugin handle (docs/69 §9.3) -> `u64`, and the program's own non-generic records and exposed records, single-payload-field unions and enums -> `record`/`variant`/`enum`, to any nesting, including `pub` types another package of the project declares, reached through any import form and declared again in the exporting package's interface under their simple names, D-progress-1047) and canonical-ABI lift/lower code compiled in: the compiler appends generated Lyric shims to each exporting package (`__cabi_*`, never written by hand) that read the flat core arguments or linear memory, call the function, and write the result (flattened, or through a return area with a `cabi_post_*` that frees what it allocated), over a small generated C file (`<name>.cabi.c`) of memory and slot primitives; a caller-allocated buffer is released after it is read. The core module is then componentized by `wasm-tools component embed` and `component new --adapt wasi_snapshot_preview1=<adapter>`; the build needs `wasm-tools` (`$WASM_TOOLS` or PATH) and the preview1 reactor adapter (`$LYRIC_WASI_ADAPTER`), and fails with `N0016` when either is missing or a tool step fails. The output is `<name>.wasm` (the component) and `<name>.wit`. An `async func` export is a WIT `async func` (D184): the generated wrappers lift it with the Component Model's callback ABI (`[async-lift]` plus a callback the host re-enters per event), run the cooperative scheduler on each turn, and return the result through `task.return`, so the host is never blocked (jco presents it as a Promise-returning function, wasmtime as a concurrent call). A task asleep in `Std.Time.sleepMillis` parks the call on an async-lowered `wasi:clocks/monotonic-clock@0.3.0` `wait-for`, so a component with an async export imports that WASI 0.3 interface (its WIT is written into the generated `.wit`), and a host needs WASIp3 clocks: wasmtime 49 or later, or jco's output on node 24 or later with `@bytecodealliance/preview3-shim`. Calls into one instance may overlap (D184 slice A3): each call keeps its own record, found from its callbacks through `context.get`, its result is kept for it when the scheduler turn that completes its task belongs to another call (or to a synchronous export), and such a call is woken through a private unit `future` it waits on; outstanding subtasks live in one live call's waitable set and move to another's when it ends. A `TASK_CANCELLED` event is acknowledged and the call runs to completion. `W0041` is no longer issued. An export the component ABI cannot carry (a generic, `out`/`inout` or type-alias-typed signature; a type from another package, a generic or multi-field-case type, a `Unit` parameter or element; or a function whose WIT name collides with a type's, since both share one WIT namespace) is left out with a `W0040` note naming the reason. A host import works in the component shape too: an `extern func` marked `@wasmImport("module")` becomes a function of a WIT interface named for the module (`lyric:<package>/<module>@<version>`, imported by the world), with `Int`, `Long`, `Bool`, `Byte`, `Float`, `Double` and `String` parameters and results (a `Bool` is the WIT `bool`, a `Byte` the `u8`; any other type is an error), and the compiler generates the C function the Lyric extern calls, which lowers the arguments to the canonical form and lifts the result. A host import the shim generator cannot lower (an unsupported type, a module or import name that is not a WIT identifier - a letter first, then letters, digits, `.`, `-` and `_` - or more than 16 flat core parameters) is `N0018`, and two externs for one host function with different signatures, or whose module or function names fold to the same WIT name (`ui.log` and `ui-log`), or a module named like an exported package, is `N0019`. Under `jco transpile` the host supplies each interface with `--map lyric:<package>/<module>@<version>=<file>`. `--wit-out <path>` writes the generated WIT there instead of beside the component, and `--js-bindings` also runs `jco transpile` (`$JCO`, else `jco` on `PATH`) into `<stem>-js/`, with a `--map` for every host import: an `npm:<package>` import is mapped to the package, any other module `m` to `../m.js` (a file the caller writes beside the component); both flags apply to `--shape component` only (`N0021`, also for a `;` in the path) and a missing or failing `jco` is `N0022`. The component runs in any component host (`wasmtime`, `jco transpile` for node and browsers); `[build] shape = "module"` selects it from a manifest, and a `[wasm]` table tunes the build: `version` (the component's WIT package version as `major.minor.patch`; default the project's `[package]` version, else `0.1.0`), `world` (the WIT world name; default `<package>-world`) and `stack` (the shadow-stack size in bytes, a multiple of 16 from 65536 to 67108864; default 1 MiB, for both wasm32 shapes), `--watch` is refused with it, and `N0012`/`N0013` report an unknown shape name and an unwritable glue file.

`lyric build <source.l | --manifest lyric.toml> --target native --shape plugin` (D231, docs/69 §10) builds a **trusted plugin library** from a package with a `@plugin` record: a shared library (`lib<stem>.so` by default, `.dylib` for macOS) compiled with `-fPIC` that exports only `lyric_plugin_entry_v1` (a fresh server from the generated `lyricPluginServerV1`) and `lyric_plugin_abi_v1` (the ABI fingerprint), and links no `lyric_rt`: its runtime references bind to the host executable that loads it. A native program that reaches `Std.Plugin.Trusted`'s loader is linked with its whole runtime archive exported for that (`-rdynamic` and `--whole-archive` on Linux, `-force_load` and `-export_dynamic` on macOS) and carries the host side of the fingerprint. `--shape plugin` is valid only with `--target native` (`F0043` otherwise), is **N0027** for a target other than Linux or macOS (a Windows DLL cannot import the runtime from the executable that loads it; wasm32 has no dynamic loading) and **N0028** for a package without a `@plugin` record.

`lyric build <source.l | --manifest lyric.toml> --target native --shape plugin` (D231, docs/69 §10) builds a **trusted plugin library** from a package with a `@plugin` record: a shared library (`lib<stem>.so` by default, `.dylib` for macOS) compiled with `-fPIC` that exports only `lyric_plugin_entry_v1` (a fresh server from the generated `lyricPluginServerV1`) and `lyric_plugin_abi_v1` (the ABI fingerprint), and links no `lyric_rt`: its runtime references bind to the host executable that loads it. A native program that reaches `Std.Plugin.Trusted`'s loader is linked with its whole runtime archive exported for that (`-rdynamic` and `--whole-archive` on Linux, `-force_load` and `-export_dynamic` on macOS) and carries the host side of the fingerprint. `--shape plugin` is valid only with `--target native` (`F0043` otherwise), is **N0027** for a target other than Linux or macOS (a Windows DLL cannot import the runtime from the executable that loads it; wasm32 has no dynamic loading) and **N0028** for a package without a `@plugin` record.

`--shape aot` is supported for both **single-file** and **project-mode** (multi-package `lyric.toml`) programs on the **.NET** and **JVM** targets. In project mode the entry package — the one whose source declares a zero-argument `func main()` — is auto-detected across all `[project.packages]` entries; exactly one package must declare `func main()` (zero or multiple entries are a hard error). Local path dependencies declared in `[dependencies]` are automatically collected as AOT linker references.

`lyric build --release --aot --target jvm` (i.e. `--shape aot` on the JVM target) produces a native binary through GraalVM **`native-image`** instead of `ilc`. The compiler first builds the ordinary bundled JAR (user package + transitive `Std.*` import closure + sibling project packages) into `.lyric-release/`, then runs `native-image` over it; the image entry point comes from the JAR manifest's `Main-Class`, so no wrapper class is generated. Restored `[maven]` dependencies are passed as the image classpath. The build always passes `--no-fallback`: GraalVM otherwise silently emits a "fallback image" that still requires a JVM at runtime, which would make the build exit 0 having produced a non-self-contained artifact. The `native-image` driver is located via `$GRAALVM_HOME/bin`, then `$JAVA_HOME/bin`, then `PATH`; when none has one the build fails with the probed locations and installation instructions. Because `native-image` has no cross-compilation mode, `--rid` may only name the host platform — any other value is rejected up front rather than producing a host binary under a cross-target name. Linux and macOS are supported; Windows (which additionally needs an initialized MSVC environment) is tracked in #1975.

`lyric build --release-from-dll <artifact> [-o <out>] [--rid <rid>] [--target dotnet|jvm] [--extra-refs-dir <dir>]` — links a pre-built managed artifact to a native binary, bypassing all Lyric source compilation. On `--target dotnet` (the default) the artifact is a `.dll` linked via ILC + clang; on `--target jvm` it is a bundled `.jar` compiled by GraalVM `native-image`. The artifact must already exist; a non-existent path is a hard error (exit 1). The output path defaults to the artifact's stem (the 4-character `.dll`/`.jar` suffix stripped) in the same directory, or is overridden by `-o`. `--extra-refs-dir <dir>` passes every file in `<dir>` matching the target's artifact extension — `*.dll` on `dotnet`, `*.jar` on `jvm` — except the primary artifact itself, as an extra reference (an ILC managed reference, or a `native-image` classpath entry), in sorted order for reproducible output; the directory is enumerated non-recursively. `--extra-refs-dir` is only valid alongside `--release-from-dll`; specifying it alone is a hard error (exit 1). `--rid` overrides the target runtime identifier (default: auto-detected from the host). Exit codes: 0 on success; 1 on any error (missing DLL, ILC failure, linker failure, bad flags).

`lyric run [<source.l>] [--manifest <lyric.toml>] [--target dotnet|jvm|native] [--features <a,b>] [--no-default-features] [--all-features] [--watch] [-- <args>...]` — compiles and immediately executes, mirroring `lyric build` then running the produced artifact. `--manifest` and the feature flags reach the build as they reach `lyric build`, for a single file (with `F0049` for `--features` on a file no manifest applies to) and for a project (D182); a flag after `--` is the program's argument, never the command's. `Std.Environment.args()` returns exactly the program's arguments (`lyric run prog.l a b` gives `["a", "b"]`) on every target, with no entry for the program's own path, whether run through `lyric run` or as a built artifact (#9378, D1500). `--target dotnet` (the default) builds the `.dll` and runs it via `dotnet exec`; `--target jvm` builds the self-contained `.jar` and runs it via `java -jar`; `--target native` builds the self-contained POSIX executable and runs it directly (no host runtime staging). On `--target dotnet`, arguments after `--` are forwarded verbatim to the program and the program's exit code becomes `lyric run`'s exit code. On `--target jvm` arguments are forwarded to a `main(args: slice[String])` entry point (the synthesised JVM `main(String[])` wrapper passes the argv array through), and an `Int`-returning `main` becomes the process exit code via `java.lang.System.exit`. With no source file, `lyric run` discovers the nearest `lyric.toml` and runs the project's entry artifact; `--target` applies to the project build, including `--target native` (#6815 item 3a) — a project-mode native run builds the project through the same `[project.packages]` path `lyric build --manifest ... --target native` uses, then executes the resulting extensionless binary directly. For a project whose `[build] kind = "exe"`, `lyric run` executes the native apphost launcher directly rather than via `dotnet exec`; if no launcher is present (no apphost template could be located, or it was removed) it prints a warning and falls back to `dotnet exec` rather than failing. Intermediate artifacts are written under `.lyric-run/`.

**Project-aware defaults.** Running `lyric` with no command builds the current
project: it discovers the nearest `lyric.toml` by walking up from the working
directory and runs `lyric build` against it. All eight dev-loop commands —
`build`, `run`, `fmt`, `lint`, `prove`, `doc`, `test`, and `bench` — do the
same discovery when given no source file or `--manifest`, so they work from
any subdirectory of a project. Each command also accepts `--manifest <lyric.toml>`
to override discovery with an explicit path. Outside a project (no `lyric.toml`
in the directory tree) bare `lyric` prints help and exits non-zero. The upward
walk skips a `lyric.toml` that is merely not a package manifest (a file with
no `[package]` section header at all — e.g. a pure `[workspace]` root) and
keeps climbing; a `lyric.toml` that exists but is genuinely broken — a TOML
parse error, an invalid field, or a manifest that DOES carry a `[package]`
header but is missing a required field (or has a broken other section such
as `[nuget]`) — stops the walk instead of being silently skipped. The
command prints
`warning: ignoring lyric.toml at '<path>': <error> (treating as no manifest found)`
to stderr and then behaves as if no manifest were found, so a typo in the
nearest manifest can never silently route the build to an unrelated ancestor
project.
`lyric --help` (also `-h`, `help`) prints the grouped command list and exits 0;
an unrecognised command prints a "did you mean …?" suggestion when a close
match exists.

**Scaffolding.** `lyric init [<dir>] [--name <Name>] [--lib] [--force]` scaffolds
a new package in `<dir>` (default the current directory, created if absent): a
`lyric.toml` with `[package]`, `[project]`, and an empty `[dependencies]` table;
`src/main.l` (a `func main(): Int` hello-world) or `src/lib.l` with `--lib`; and
a `.gitignore`. The package name is derived from the directory basename — with a
lowercase leading letter capitalised to the `UpperCamelCase` convention — unless
`--name` overrides it; a candidate that is not a valid identifier is rejected
with a message suggesting `--name`. An existing `lyric.toml` is not overwritten
without `--force`; a pre-existing `.gitignore` is left untouched.

**Auto-restore on build.** A project-mode `lyric build` automatically resolves
dependencies (the equivalent of `lyric restore`) when the manifest declares any
`[dependencies]` and `lyric.lock` is missing or out of sync with the declared
set (a dependency absent from the lock, or a registry dependency whose locked
version differs). A clean checkout — or a just-edited dependency set — therefore
builds without a manual `lyric restore`. Pass `--no-restore` to skip this and
build against the lock as-is.

A `.NET` build also restores when `obj/project.assets.json` (the file the
compiler reads NuGet assemblies from) is missing, or does not record every
`[nuget]` entry and registry dependency of the manifest at its declared
version; a range or floating version is matched by name only (D1575). This
applies to every package the build compiles, so a workspace dependency
restores its own NuGet packages exactly as when it is built directly.
Changes to `[maven]` entries are not detected, so run `lyric restore`
explicitly after editing those. `lyric publish` does its packing under
`obj/lyric-pack/` and leaves the library's restore in place.

**`[npm]` and `lyric restore` (docs/35 section 9, D-progress-1036).** `[npm]` declares NPM package dependencies as `"name" = "range"` (or `{ version = "range" }`) rows, with an optional `[npm.options] registry = "https://..."`. A key must be a valid NPM name (`pkg` or `@scope/pkg`: lowercase letters, digits and `-._~`, not starting with `.` or `_`); the range must be non-empty; the registry must be an `http(s)://` URL. Each package maps to a Lyric package identifier by stripping `@`, writing `/` as `.` and PascalCasing each `-`/`_`/`.` segment (`node-fetch` to `NodeFetch`, `@aws-sdk/client-s3` to `AwsSdk.ClientS3`; a segment that starts with a digit gets an `N` prefix); two names that map to the same identifier are a manifest error (Q-JS-004). `lyric restore` writes `target/npm/package.json`, runs `npm install --prefix target/npm --ignore-scripts --no-audit --no-fund` (install hooks never run during a restore), and checks every declared package landed in `target/npm/node_modules/`; a failed or timed-out install, or a missing package, is `B0060`. For each package with no shim it scaffolds `_extern_npm/<name>.l` (`@` dropped, `/` written `__`) holding the `@axiom("from npm <name> <range>")` header and the package declaration; a restore never overwrites a shim. `lyric restore --generate-npm-shims` writes each shim from the installed package's TypeScript declarations (`types`/`typings` of its `package.json`, else its `main` as `.d.ts`, else `index.d.ts`, else `@types/<name>`): a function whose parameters and result are `string`, `number` (a `Double`), `boolean` or `bigint` (a `Long`) becomes a `pub extern func` host import and anything else (objects, generics, overloads, optional or rest parameters, `Promise` results) is listed as skipped; a shim that is neither the scaffold nor an unedited generated file (the generated header records a content hash, so any edit or addition counts) is left alone unless `--force` is also given. An existing shim that lost its `@axiom("from npm <name> ...")` header is `B0063` and fails the restore. `[npm.options] manager` picks the package manager (`npm`, the default, `pnpm` or `yarn`); each is run with install hooks disabled. A `--target native` project build for a `wasm32` triple runs the NPM restore itself when a declared package is not installed or the `[npm]` table no longer matches `target/npm/package.json` (`--no-restore` opts out; the restore also scaffolds a missing shim, so `B0061` fires only then). Any `@wasmImport("npm:<package>")` in the project's packages that names a package `[npm]` does not declare is `B0064`. A shim binds a package function with an ordinary host import whose module is `npm:<package>` and whose import name is the package export: `@wasmImport("npm:node-fetch") extern func fetchText(url: String): String = "default"` (the types a host import carries: `Int`, `Long`, `Bool`, `Byte`, `Float`, `Double`, `String` and `Unit` in both shapes; in the component shape also your own records, enums and unions, `Option`, `Result`, `List` and tuples, nested freely, D-progress-1046). In the `--shape module` glue such an import is satisfied by a literal `import("<package>")` unless the caller passes `options.imports["npm:<package>"]`, which wins (a name Node does not expose on the namespace, as for a CommonJS package that assigns exports at runtime, is looked up on `default`, i.e. `module.exports`); the `.d.ts` makes those modules optional. In the `--shape component` build the module becomes the WIT interface `npm-<package>` (`@` dropped, every run of other characters a single `-`: `npm:@aws-sdk/client-s3` is `npm-aws-sdk-client-s3`), which `jco transpile --map lyric:<package>/npm-<name>@<version>=<package>` satisfies with the package; `npm:` alone is N0018. A `--target native` project build for a `wasm32` triple first checks the `[npm]` table: a package with no `_extern_npm/` shim is `B0061`, and a shim import whose package (loaded under `node` from `target/npm`) does not export the bound name (on the namespace or on `default`) is `B0062`, listing the exports it has.

**Transitive `[maven]` restore.** `lyric restore` restores the `[maven]` entries of the manifest and of every workspace and path dependency it reaches, transitively, into one `target/restore/jvm-classpath.txt` (docs/38 §4, D139). A library declares its Maven boundary once; its consumers do not repeat it. When manifests name different versions of the same `group:artifact`, the nearest declaration wins (the manifest itself, then its direct dependencies, breadth first) and the dropped version is reported. Repositories are the union of every declaration's; `java_version` is the manifest's own. Registry and git dependencies have no local manifest and contribute nothing.

**Dependency features on the JVM target.** A `--target jvm` build or test compiles each workspace and path dependency, transitively, from source into the bundle. Each dependency package is `@cfg`-erased with the dependency's own feature set, resolved exactly as a separately built dependency's is: its `[features].default` (unless `--no-default-features`), plus the root's explicit `--features`, normalized to the target (D139).

**Version override.** `lyric build --package-version <ver>` overrides the `version` field from `lyric.toml` for the version string recorded in the package interfaces inside the built DLL. When absent, the version from `lyric.toml` is used. This flag is intended for automated publish pipelines that must stamp the git release tag version into built artifacts rather than the version stored in `lyric.toml`.

**Build defines — `@build_const` / `--define`.** A module-level `val` annotated `@build_const("KEY")` has its initializer overwritten at compile time with the `String` value of build define `KEY`, or keeps its in-source literal when `KEY` is not supplied (the dev-checkout fallback). Defines are provided with the repeatable `lyric build --define KEY=VALUE` flag. Substitution runs before type-checking, in `pipeParseAndErase` beside `@cfg` erasure, and inserts the value **only as a `String`-literal AST node** — never re-parsed as source, so there is no injection surface. Diagnostics: `F0030` (annotated `val`'s resolved type is not `String`), `F0031` (`@build_const` on a non-`val` item), `F0032` (malformed key argument). The full design — manifest `[build.define]`, auto-injected well-known defines (`version`/`target`/`build_profile`), the `Std.BuildInfo` layer, and cross-package/reproducibility semantics — is specified in `docs/60-build-defines.md`. **v1 scope:** substitution is applied on single-file builds for `--target dotnet`, `--target jvm`, and `--target native`, and on **project** builds (explicit `--manifest` or an auto-discovered `lyric.toml`) for all three targets — native project builds (a project's own `[project.packages]`, N9.7/#6809) gained `--define` support as a side effect of gaining a project build path at all, since `emitNativeProject` threads the same `EmitProjectRequest.defines` the MSIL/JVM project bridges already consumed (`EmitRequest.defines` / `EmitProjectRequest.defines` are threaded to the MSIL, JVM, and native bridges alike; on a project build the manifest's `[package].version` is the well-known `version` fallback that an explicit `--define version=…` overrides, and the active backend name is auto-injected as the well-known `target` define — `dotnet`/`jvm`/`native` — on every build via `pipeParseAndErase`, also overridable by an explicit `--define target=…`; and the well-known `build_profile` define is auto-injected from the **profile axis** — `debug` by default, `release` under `--release` — independent of the packaging shape, so `@build_const("build_profile")` and `Std.BuildInfo.profile` report `release` even on a `--release --shape portable` build). A project's manifest may declare a `[build.define]` table (string values only); those defines are layered beneath CLI `--define`s (a CLI `--define` of the same key wins) on a project build for any of the three targets — and rejected up front, not silently dropped, on a non-`portable` shape. `--define` works on `--target native` single-file builds too (#5977 closed: native lowers `[...]` list literals and inlines a literal-initialized module-level `val` reference at its use site, which is exactly what `@build_const` produces). `--define` with `--watch`, or on any non-`portable` shape (`--aot`/`--standalone`/`[build] shape`), is rejected up front rather than silently dropped (#5852, #6139). The gate keys off the shape axis, not `--release`: `--release --shape portable --define K=V` is accepted (docs/63 §5.3).

**Build metadata — `Std.BuildInfo`.** The curated layer over raw build defines. `import Std.BuildInfo` opts a file in; the compiler synthesizes a `pub func buildInfo(): BuildInfo` accessor into that file (the consumer's own package, never stdlib — so each program reports *its own* build metadata), unless the file already declares its own `buildInfo`. The `BuildInfo` record carries `version` / `target` / `profile` (always-present `String`s), `gitHash` / `buildTimestamp` (`Option[String]`, `None` unless the `git_hash` / `build_timestamp` defines are supplied — the reproducibility seam), and `features` (`List[String]`, the active feature set). Synthesis runs in `pipeParseAndErase` after `@cfg` erasure, so it applies on all three targets from one call site; the values are read from the resolved defines (`version` / `build_profile`, with deterministic `"0.0.0"` / `"debug"` fallbacks) plus the build's own `target` and `features`. On a **project build** (a `lyric.toml`), the manifest's `[package].version` is auto-injected as the well-known `version` define, so `BuildInfo.version` reflects the manifest version with no explicit `--define` (an explicit `--define version=…` still overrides it); single-file builds carry no manifest version and keep the `"0.0.0"` fallback. See `docs/60-build-defines.md` §9.2.

**Watch mode.** `lyric run --watch <source.l>` and `lyric build [--watch]` run the
action once, then watch the relevant source files and re-run on every change
until interrupted (Ctrl-C). `run --watch` watches the source file; project
`build --watch` watches the manifest and every `[project.packages]` source;
single-file `build --watch` watches the source. Change detection fingerprints
each file's contents (no reliance on filesystem timestamps); the poll interval
is fixed. The watch loop runs in the CLI process (always the .NET host).

### 13.2 Test runner

`lyric test [<source.l>]` compiles a `@test_module` file, synthesises a runnable program from its `test "title" { … }` items, and reports results in TAP-shaped form (`1..N`, `ok N - title` / `not ok N - title`, summary counts). Exit codes: `0` (every selected test passed), `1` (at least one failure), `2` (compilation error), `64` (usage error).

**Project mode.** When invoked with no source file, `lyric test` discovers the nearest `lyric.toml` and runs every `[project.tests]` entry in sequence. Pass `--manifest <lyric.toml>` to override discovery. The command exits non-zero if any test entry fails. The `[project.packages]` library is compiled once per run, into `.lyric-test/LyricTestLibrary.dll` (`.jar` on `--target jvm`), and each test entry is compiled on its own and linked against it, the way a restored dependency is linked, so a project with many test entries does not recompile its library for each one (#8648, #8667). On `--target jvm` the library build also carries the path dependencies' packages (a JVM build compiles them from source), and a linked entry runs with the library JAR after its own on the classpath. A JVM library that does not build on its own (generics are erased, so a library generic calling another package's generic may need an instantiation only an entry supplies, `M0004`) is compiled with each entry instead, after a `note:` naming the first error. A library that does not compile fails every entry that links it, with its errors printed once. Linking only changes how long a run takes, not its results: an entry the linked build cannot serve, such as one that reads a `pub val` whose initializer is not a literal (which does not cross an assembly boundary, #6133), is compiled with the library instead, after a `note:` line naming the reason. The linked attempt collects its diagnostics rather than printing them, so the output shows only the build whose result is used. An entry that declares the package of a `[project.packages]` entry still compiles the library together with the test module (it is merged into that package, below).

**Unlisted test modules (W0045).** When `[project.tests]` has entries, `lyric test` warns **W0045** for each `@test_module` file under the project's `tests/` directory that neither `[project.tests]` nor `[project.packages]` names, since that file is never run; the warning gives the line that lists it. A directory under `tests/` with a `lyric.toml` of its own is another project and is not searched. A module under `tests/` that the entries import (a helper) belongs in `[project.packages]`.

**`[project.tests]` fallback.** When the manifest has a `[project]` section but no `[project.tests]` entries, `lyric test` scans all source files listed in `[project.packages]` for the `@test_module` annotation and runs each found file as a standalone single-file test. This allows projects that co-locate test modules with their source packages to run tests without explicit `[project.tests]` entries in `lyric.toml`.

`--filter <substring>` runs only tests whose title contains `<substring>`; non-matching tests are reported as `# skip` lines. A test file (or project-mode test entry) in which the filter selects no test is not compiled at all: it prints `N test(s), none match --filter; not compiled`, exits `0`, and the project-mode summary counts such entries as `not run` instead of passed. `--suite <name>` (project mode only; repeatable) runs only the `[project.tests]` entries with those names, for example to split a project's suites across CI jobs; a name the manifest does not declare is a usage error listing the declared entries, and `--suite` with a test file argument is rejected. `--doctests` still adds the packages' doctests alongside the selected entries. `--list` prints titles only without compiling, and leaves out `test`/`property`/`fixture` items whose `@cfg` is inactive for the chosen features and target, exactly as the runner does (#7540). `--fail-fast` stops after the first test file that has any failing test and prints an early summary; in project mode this means remaining test entries are not run. `fixture name[: T] = expr` declarations are rewritten to module-level `val` declarations in the synthesised source (D-progress-474). A fixture is that `val` in every command, not only under `lyric test`: `lyric build`, `lyric prove` and the language server read it as the module-level `val` too, so an ordinary function of a `@test_module` may read a fixture and the build emits it (#8327; it used to type-check and then fail in codegen with a location-less T0115 / J008). The type checker checks a `test` body itself, as the body of a parameterless `Unit` function in the module's scope (its imports, its declarations, and its fixtures read as the module-level `val`s they become), and a fixture's initialiser as that `val`'s, so `lyric build`, `lyric prove` and the language server report a test body's type errors at their source positions (#8308). `lyric test` reports them too, after its rewrite, at the same line as the source: the rewrite of a `test` item preserves line numbers (#7540; a `property` item's synthesised driver still adds lines). A `@test_module` that declares the package of a `[project.packages]` entry is merged into that package, so its tests reach non-`pub` items (§3.2, D245); in single-file mode the nearest manifest decides. `--doctests` also runs the ` ```lyric ` blocks of `///` doc comments (`//!` too) as tests of their package: a block opts out with ` ```lyric,no_test ` (or `ignore`) or a first line `// no_test`; its leading `import` lines are hoisted and an import of the package itself is dropped; it is a statement list, titled `doctest <path>:<line>`, and sees the package's non-`pub` items by the same merge rule. See `docs/24-test-runner-plan.md` for the design.

**Single-file dependency resolution.** `lyric test <source.l>` (no `--manifest`) resolves dependencies from a nearby `lyric.toml` exactly as `lyric build <source.l>`/`lyric run <source.l>` do (§13.1's "Single-file dependency resolution"): the nearest manifest is discovered by walking up from the source file's own directory, and when it declares workspace/path dependencies, `[nuget]`/`[maven]` assets, or `[features]`, the test file's (already test-synthesised) source compiles against them via the same one-package `EmitProjectRequest` synthesis — including `--features`/`--no-default-features`/`--all-features` selection and colocating resolved dependency DLLs beside the compiled test binary on `--target dotnet`. An unbuilt/undeclared local dependency fails the test run loudly, matching `lyric build`'s fail-loud contract; there is no implicit restore. This does not apply to `--target native`, which compiles the test file alone, though with its manifest's features (D182), or to a `@test_module` compiled by linking the self-hosted compiler's own DLLs (`Lyric.*` imports, #2364 Stage 5), which resolves its dependencies through that separate mechanism instead (D-progress-784, #5341). That separate mechanism fails the test run loudly too: before compiling, it verifies every `Lyric.*` package the test's transitive import closure needs is actually present in whichever compiler-DLL set gets linked (the staged self-hosted `Lyric.Compiler.dll` bundle, the self-hosted per-package set, or the F#-emitted per-package set, tried in that order) and exits with an error naming the missing package(s) and pointing at `make selfhosted-compiler` rather than silently linking an incomplete closure — a bundle staged before a package was added to a test's imports previously produced wrong runtime results instead of a build failure (#6628).

**Property execution — `--properties`.** By default a `property "<title>" forall(<binders>) [where <expr>] { <block> }` declaration still parses but skips at runtime (`# skip` line), as in v1. Passing `lyric test --properties` runs each property alongside ordinary tests instead: when every `forall` binder is one of the auto-derived primitive types (`Int`, `Bool`, `Double`), the runner samples inputs (100 by default, seeded per property for reproducible runs), evaluates the optional `where` guard before each sample (a guard failure is not a counterexample — the sample is skipped, not counted as pass or fail), and on the first failing sample shrinks each binder toward its simplest still-failing value (holding the others fixed) before reporting `not ok` with the shrunk counterexample and the exact seed/trial count used in the failure message (e.g. `property failed: "insert then contains" forall(x = 0, initial = ...) [seed=1000, trials=100]`), so a failure is reproducible by re-running with the same `--seed`/`--property-trials`. A property whose `forall` binders include any other type still reports `# skip`, naming the unsupported type, both with and without `--properties` — v1's "parses but never runs" behaviour is unconditionally preserved for those binder shapes rather than silently attempting (and mis-generating) an unsupported generator. `--properties` is rejected up front on `--target native` (no exception unwinding to isolate a failing sample without aborting the whole binary). See `docs/24-test-runner-plan.md` §5 for the design and its v1.x follow-ups (custom generators, contract-derived properties, opaque-type generators).

**`--property-trials <N>` / `--seed <N>` (v2 slice 1, #6907).** `--property-trials <N>` overrides the per-property sample count (must be `>= 1`; default 100). `--seed <N>` overrides the RNG seed each property in the file starts from (default 1000): the seed used is `<N>` XOR'd with the property's index in declaration order (not added — an addition-based offset can overflow `Int`'s 32-bit range for an extreme `--seed`), where the index counts every declared `property`, including ones later skipped as unsupported or binder-less. The *first* declared property (index 0) starts from `<N>` unchanged only when it actually samples; every other property still gets its own distinct seed, so two properties in one file never sample from the same sequence even under an explicit `--seed`. Both flags require `--properties` — passing either without it is a loud error, not a silent no-op. In project mode, `lyric test --manifest … --properties --property-trials N --seed N` applies the same `N`s to every `[project.tests]` entry that runs properties.

**`@cfg` on test items (#7481).** A `test`, `property`, or `fixture` item may carry `@cfg(feature = "X")` / `@cfg(target = "X")` like any other top-level item (§ on `@cfg`, `docs/24-build-features.md` §4). When its predicate is false for the build — judged against the same active feature set and `target.<name>` pseudo-feature the compile erases with — the item is absent from the run: no TAP line, not counted in the `1..N` plan, not reported as skipped. Its body may reference symbols that exist only under its own feature. A whole `@test_module` file gated out by a file-level `@cfg` prints `0 test(s), module gated by inactive @cfg` and exits `0`.

**Undeclared features (`F0050`).** A `--features` name that the governing manifest's `[features]` table does not declare is error `F0050` from `lyric build`, `run`, `test` and `prove`, in project mode and for a single file; a manifest with no `[features]` table declares none. The message names the undeclared features and lists the declared ones (#8362).

**Unknown options.** Every subcommand rejects an option it does not take (`unknown option '--x'`) instead of treating it as a source path, and a command that takes one source file rejects a second (#8321). This holds for every command that parses its own arguments, including `restore`, `publish`, `init`, `add`, `remove`, `public-api-diff`, `repl`, `lsp` and `version`: an unknown option or surplus argument is reported on stderr (`<command>: unknown option '--x'` or `<command>: unexpected argument 'x'`) and the command exits non-zero without doing any work. `lyric lsp` accepts `--stdio`, which LSP clients conventionally pass, and no other option.

**Build phase timings (#9852).** With the environment variable `LYRIC_TIMINGS=1`, a `--target dotnet` project build writes to stderr one `lyric timing: <phase>: <ms> ms (total <ms> ms)` line as each phase ends: the front end, the check of each package, the typed IR, code generation of each package, lowering to the PE file and the write. It changes nothing else about the build.

**Feature selection (project mode).** `--features <a,b>`, `--no-default-features`, and `--all-features` control the active `[features]` set with the same grammar and precedence as `lyric build` (§13.1 / `docs/24-build-features.md`): `--all-features` activates every declared feature; otherwise the manifest's `default` set applies unless `--no-default-features`, and `--features` adds on top. This is how target-gated kernel packages (`@cfg(feature = "dotnet")` / `@cfg(feature = "jvm")`) are selected when running a manifest suite on the non-default target, e.g. `lyric test --manifest lyric-storage/lyric.toml --target jvm --no-default-features --features jvm`. A single-file `lyric test <source.l>` takes its features from its manifest whether or not the manifest lists it, as `lyric build <source.l>` does (§13.1, "A single file's features"); with no manifest, `--features` is `F0049` and the other two flags select nothing (D182).

**`--target native` (N7.2, D-N-018).** `lyric test <source.l> --target native` compiles the synthesised test program through the LLVM native backend (`Emitter.emitNative`, the same path `lyric build --target native` uses) and runs the resulting self-contained binary directly — no `dotnet exec`/`java -jar` staging. Each test runs inside `try`/`catch Bug` (D1584), as on dotnet and the JVM, so a failing assertion prints `not ok <n> - <title>` with its message and the next test runs. The recovery has D1509's limits: it runs no `defer` on the abandoned frames and leaks what they referenced, and it does not catch a panic in a task the scheduler resumed. When the process does end inside a test (such a panic, a crash, an `exit`), the runner reads the binary's TAP output, prints `not ok <n> - <title>` for that test and a line stating how many later tests did not run, and the exit code is the binary's (nonzero). `Std.Testing.assertPanics` and `assertPanicsWith` are the exception: they build and run on native with the same contract (a body that panics passes, one that returns fails with the same message, the run continues), because native runs their body in a forked child process and reads how it ended (D608, #9141). What differs from dotnet and the JVM: the body's effects on the caller's memory are not visible afterwards (a list it fills stays empty), a body that ends the process some other way (`exitCode`, a crash) fails the assertion instead of counting as a panic, and wasm32-wasi fails the assertion with a message saying so. Windows has no `fork`: there the body runs in the test process under a recovery point (D1693), so its effects on memory stay visible, as on dotnet and the JVM; the references held by the frames a panic abandons are not released and their `defer` blocks do not run; a panic in an `async` task, in a callback from C or inside the runtime is not recovered and ends the test binary, as does a body that calls `exitCode` or crashes.

`lyric test --manifest <lyric.toml> --target native` (or `lyric test --target native` in a project directory) runs a project's `[project.tests]` the way the other targets do (#6815): the same `== <entry> (<path>)` header, TAP report and `== summary: N passed, M failed` line per run, the same `--filter`, `--suite`, `--fail-fast`, `--doctests`, `--features`/`--no-default-features`/`--all-features` handling, the same report for a module gated by an inactive file-level `@cfg`, the same merge of a test module that declares a `[project.packages]` package into it, and `F0054` for a package whose `[package] targets` leaves `native` out. Each entry is compiled with the project's packages and its `path` and `{ workspace = true }` dependencies (transitively, each erased with its own manifest's features) into one executable, as `lyric build --manifest --target native` compiles them, so the command works from a workspace root on a member's manifest; a registry or git dependency has no source to compile and is an error. There is no shared library build on native (a native binary is one whole-program compile), so every entry compiles the library again. The binary is built for the machine running the tests, at the manifest's `[native] opt_level`, linking its `[native] extra_libs` and the `[native.libs]` of the manifest and of its dependencies; `[native] triple` does not apply. An entry counts as failed when its binary exits nonzero, with the `not ok` report above for the test it stopped in; the other entries still run. `--properties` and `--coverage` are not available on native.

**`--coverage` (`--target dotnet` and `--target jvm`, #5294, D246).** `lyric test --coverage` counts the statement lines of the code under test and writes `coverage.info` (lcov: `SF`, `FN`/`FNDA`, `DA`, `LF`/`LH`) and `coverage.xml` (Cobertura) to the `.lyric-test` directory beside the test output, then prints a per-file summary and the total. The compiler rewrites each source file under test so that every statement of every function body starts with a call to `Std.Coverage.hit(<id>)`, written on the statement's own line so no line moves (`Lyric.Coverage`); the test binary's `main` writes the counts to the file named by `LYRIC_COVERAGE_OUT` when it ends, and `lyric test` maps the ids back to lines. The rewrite is shared by both targets, so they report the same lines. In project mode (`--manifest`, `[project.tests]` required) the code under test is every `[project.packages]` source and test files are not counted, with the counts of all test runs summed; for a single test file it is the file's own functions (its `test` items are not counted). Not instrumented: packages of the standard library, `@pure`/`@proof_required`/`@axiom` packages and `@pure`/`@axiom` functions, and files that do not parse. A line's count is the most any statement on it ran. `--min-coverage <percent>` (1 to 100; requires `--coverage`) fails the run when the covered share of lines is under it. A run that instrumented nothing is an error, as is `--coverage` with `--fail-fast`; `--target native` is rejected (docs/63 debug-information bands; #8553).

**`--update-snapshots` (#678).** By default, `Std.Testing.Snapshot.snapshotIn`/`snapshotMatchIn` compare `actual` against a stored `<dir>/<label>.txt` baseline, writing it only the first time (when it doesn't exist yet) and failing on any later mismatch. Passing `lyric test --update-snapshots` sets the `LYRIC_UPDATE_SNAPSHOTS` environment variable before compiling and running the test; every snapshot call the test makes (in project mode, across every `[project.tests]` entry) then unconditionally rewrites its baseline file to match the actual value instead of comparing, exactly as if the baseline never existed. Review and commit the rewritten snapshot files as part of the change that intentionally altered the output.

### 13.3 Verifier

`lyric prove [<source.l>]` runs the SMT-backed verifier on `@proof_required` modules. Reports unverified obligations with counterexamples. A single-file proof holds for a standalone build of the file and for the builds its ancestor manifests define; it does not see a manifest outside the file's tree that lists the file, except through a workspace root above it, where the proof fails closed with a warning (D1502); prove such a package with `--manifest`. Symbolic links are resolved and file names compared in Unicode NFC, so a file reached through a link or an NFD spelling finds its package (D1503). With no source file it proves every file of the discovered (or `--manifest`) project, each against its own `[project.packages]` entry, and warns about an entry file outside the manifest's tree (D174).

**Project mode.** When invoked with no source file, `lyric prove` discovers the nearest `lyric.toml` and proves contracts in every `[project.packages]` source file. Pass `--manifest <lyric.toml>` to override discovery. The flags `--json`, `--explain --goal N` and `--proof-dir` require an explicit source file. `lyric prove` takes at most one source file, and an option it does not take (`--jsn`, `-q`) is an error naming it, not a source path; nothing is proved after either (#8309). `lyric prove --help` (`-h`) prints its options.

**Output.** `--json` writes the document of `docs/15-phase-4-proof-plan.md` Appendix A: one object per obligation, and a `summary` whose `total`, `discharged`, `unknown` and `counterexamples` count the obligations by outcome (#8307); the precondition checks behind `V0035`/`V0036` are not obligations and are in no count. It also has an `assumptions` object (Appendix A.7, D1536): the `@axiom` functions the file's `@proof_required` functions call, its `unsafe` blocks and whether `--allow-unverified` was given, that is, what the proof takes as given without proving it (`docs/15` section 18 states the whole trusted base); without `--json`, a line `taken as given without proof: N @axiom call(s), M unsafe block(s)` follows the `N/M obligations discharged` line when either is non-zero. `--proof-dir <dir>` writes each obligation's SMT-LIB v2.6 query to `<dir>/<n>-<label>.smt2`, `<n>` its goal index and `<label>` its label with every character but ASCII letters, digits, `_`, `-` and `.` replaced by `_`, creating `<dir>` if needed and first removing every `.smt2` file already in it, so the directory holds the last run's queries only (other files are left alone); the query can be run by any SMT-LIB solver, and `--json` gives each goal's path as `smtPath`. An obligation that cannot be translated into the proof logic (`V0033`) has no query and a `null` `smtPath`. Without `--proof-dir` no file is written (#8309). `--verbose` (`-v`) also prints, for each obligation after the diagnostics and before the `N/M obligations discharged` line, a result line `goal <n>: <label> (<kind>) at <line>:<col>: <outcome> [<decided by>]`, its SMT-LIB query, and the solver's raw response (its output, then anything it wrote to stderr), each indented two spaces under a `;;` heading; `<decided by>` is the solver's kind, `z3` or `cvc5` (whatever `LYRIC_Z3`/`LYRIC_CVC5` names the binary), `trivial discharger` (no solver was run) or `no solver` (none is installed), and an obligation that cannot be translated (`V0033`) has no query. After the obligations come the checks behind `V0035`/`V0036`, each as `precondition check: <label> (...) at <line>:<col>: can be met | can never hold (V0035) | undecided (V0036: <reason>) [<decided by>]` with its query and response; they are not obligations and have no goal number. In project mode each file's block is headed by `<file>:`, and goal numbers restart in each file. With `--explain --goal N` it prints that goal's block after the explanation. The `--json` document is the whole of `--json`'s output, so `--verbose` with `--json` is an error; use `--proof-dir` for the queries (#8320).

**Type checking first.** A proof of a program the build rejects means nothing, so `lyric prove` checks the program before it proves anything, the way `lyric build` checks it, through the mode check: parse, `@cfg` erasure, the merge of a package's files, template expansion, the type check, the checked desugarings, the effect and `[layers]` rules, and the mode check. A source file is also checked alone, as `lyric build <file>` checks it, with the features of its own manifest when one is above it, whenever that manifest does not list it — in particular when no manifest lists it (§13.1, "A single file's features", D182). A file that a manifest's `[project.packages]` or `[project.tests]` entry lists is checked with each project that builds it: its own package and every project package it imports, directly or not, against the dependencies of the project; packages it does not reach are not checked. Project mode checks every `[project.packages]` entry. When any of those passes reports an error (a parse error, a package whose files do not merge such as `B0013`, a `T` error, a mode-check error such as `V0006`), the proof stops: the diagnostics are printed as the build prints them (`<file>: error[T0032] 7:13: ...`), followed by `prove: <file> fails the build's checks; no proof obligation was attempted`, and `lyric prove` exits 1. With `--json` the same diagnostics are the document's `diagnostics`, with no goals, and the exit status is 1; each `--json` diagnostic object also names its `file`. A program that cannot be loaded to be checked stops it the same way, with `B0001`: an unreadable manifest or package, a `[layers]` violation, or, when a checked package imports a dependency's package, a dependency that is not restored or built. A proof never restores or builds a dependency, so run `lyric restore` or `lyric build` first. The language server's proofs are gated the same way (#8304): its own check of an open document loads the standard library and the document's workspace packages as a build does, and a document whose parse or check reports an error is not proved; the diagnostics it publishes are the only report for it.

**Build flags.** The check is the one a build with the same flags runs: `--target dotnet|jvm|native` (default `dotnet`, as for `lyric build`; no manifest key sets another) picks the `@cfg(target = ...)` items (a native check also erases by the host's `target_os`), the standard library's kernels and the rewrites the target's build runs before its type check (the native build synthesises no `@stubbable` stubs, so `lyric prove --target native` rejects a program that uses one, as `lyric build --target native` does; #8311), and `--features <a,b>`, `--no-default-features`, `--all-features` and `--define KEY=VALUE` (repeatable) select features and build defines as they do for `lyric build`. A package whose code is gated to the JVM is proved with `lyric prove --target jvm`. The proof is of the items those flags keep: `@cfg` erasure for the target and features runs before anything is proved, so of two declarations of one name gated by exclusive predicates (`@cfg(feature = "a")` and `@cfg(not(feature = "a"))`) only the one the build compiles is proved, and a call reaches its contract. A file a manifest lists is proved with that manifest's features for the flags given (a file two manifests build differently is proved as each builds it, each obligation's label prefixed with its build, `[target=dotnet features=a] f$post`); a file is also proved as `lyric build <file>` compiles it — for the target and the features of its own manifest, the nearest `lyric.toml` above it whether or not it lists the file, or with no features when there is none — whenever that manifest is not one of those that list it: a file no manifest lists, or one inside a listing project's package directory under a nested `[package]` manifest, which the project builds with its features and `lyric build <file>` with the nested manifest's; the type check covers that build too (D182). With `--manifest <lyric.toml>`, a source file is checked and proved under that manifest alone, as `lyric build --manifest <lyric.toml> <file>` builds it: within its project when one of its entries lists the file, otherwise alone with its features. `--features` on a file no manifest applies to is `F0049`. Items of a `@proof_required` file that no such build compiles are listed after the diagnostics: `N item(s) not proved: inactive under this build (@cfg): f, g` for an item no build compiles in any form, and `N inactive @cfg variant(s) not proved; the declaration of the same name this build compiles is: limit` for a twin whose other declaration is proved. With several builds, each goal's diagnostic names its build too (#8325). The language server proves an open `@proof_required` document under the builds `lyric prove <file>` with no flags takes: each build that compiles it — `--target dotnet`, with the default features of each manifest that lists it — reading the same standard-library and project declarations, each goal labelled with its build when there are several, and with each item no build compiles marked by an Information diagnostic at its declaration; its own check of the document sees the same `@cfg` erasure. The build configuration comes from one function both share (`Lyric.Discovery.sourceBuildsForFile`), plus the build `lyric build <file>` makes of it when its nearest manifest does not list it (`Lyric.Discovery.singleFileSourceBuild`, D182), and features from the one `lyric build` uses (`Lyric.Manifest.resolveFeatureSelection`); when which packages build the file cannot be known (an enclosing `lyric.toml` that cannot be read), the server, like `lyric prove`, reports `B0001` and proves nothing (#8342). It differs from `lyric prove` in that it reports an undecided goal as a warning (`--allow-unverified`); its check of the document runs the type checker over the parsed, rewritten document, not the later passes (the effect and `[layers]` rules, the mode check) a build also runs, so a document only those reject is still proved. It reads the manifests and the package's file list when a document is first opened, and again on an edit after an enclosing `lyric.toml` or the set of the package's `.l` files changes on disk, or when the client reports a watched `.l` or `lyric.toml` file changed (it asks a client that supports it to report both). Apart from that erasure the verifier does not depend on the target. The check is the target's own build front end, the passes its bridge runs before codegen with that bridge's middle-end options (#8311): for `--target jvm` the JVM bridge's, which also rejects a `func main` returning `Long` or `Double` (`J001`), and for `--target native` the native bridge's, for the host and an ordinary binary, with the standard library prepared as the native build prepares it (erased by `target_os`, alias-rewritten) and the native build's rejection of a `config { }` block (`N0025`). The standard-library packages a JVM or native build bundles are type-checked by that build but not by `lyric prove`: they are the toolchain's, not the program's.

**Preconditions that can never hold (`V0035`).** A `requires:` clause is assumed at entry, together with its side conditions (a callee's `requires:`, a non-zero divisor), which the caller must meet (a clause like `x == 0 or pos(x) > 0` asks the caller for `x == 0 or x > 0`). A clause that no argument can meet would make every obligation of the function hold vacuously, so for each clause `lyric prove` also checks that some argument meets it, its value and its side conditions together, given the parameters' types and the clauses before it. A clause that none meets is error `V0035`, at the clause: `requires: x > 5u8 and x < 3u8`, `requires: inv(0u8) >= 0u8` with `inv` requiring a non-zero argument, `requires: z == 0u8 and forall (k: Byte) where k == z { inv(k) >= 0u8 }`. When an earlier clause cannot be met, only that clause is reported (#8223). This check guards against vacuity and is not one of the function's own obligations: when the solver cannot decide whether some argument meets a clause (a nonlinear clause such as `x * x * x + y * y * y + z * z * z == 42`), the function's goals keep their outcome and the clause gets warning `V0036`, "could not rule out that this precondition can never hold", with or without `--allow-unverified`; under `--json` it is a `warning` diagnostic, and the exit status is not affected. These checks are not obligations of the function: they are not counted in `N/M obligations discharged` nor listed among the `--json` goals, and `--explain --goal N` numbers only the obligations; their outcome shows only as `V0035` or `V0036`.

**Floating point in proofs:** `Double` is the SMT-LIB `Float64` (IEEE 754 binary64) with round-to-nearest-even arithmetic and IEEE comparisons, so `x == x` and `x + 1.0 > x` are not provable and `x <= x or x != x` is, and `NaN` and the infinities are rendered faithfully. A goal over a `Float` (64-bit on dotnet and native, 32-bit on the JVM) or over `%` on a float has no faithful translation and fails closed with `V0033` (#8141, #7883).

**Index reads in proofs:** `xs[i]` on an array, slice or `String` carries the obligation `0 <= i < length`, the runtime bounds check; `.length` names the same length, and an `array[N, T]` parameter has length `N` when `N` is a literal. An index into a `List`, a `Map` or any other receiver fails closed with `V0033`. An assignment to a variable of a range type carries the range as an obligation (#8157, #8143).

**Contracts on async/generator functions (`V0032`):** The verifier's WP/SP calculus has no model for the suspend/resume control flow of an `async func` or a `yield`-bearing generator — an `await`/`yield` expression has no Term translation and would be coerced to an uninterpreted opaque symbol, so a `requires:`/`ensures:` clause on such a function would be "discharged" against an unmodelled body (unsound). A `@proof_required` async or generator function that carries any contract clause is therefore rejected at VC-generation time with error `V0032` and produces no goals. A non-contract async function is unaffected. Move the contract to a synchronous core, or mark the package `@runtime_checked`. Effect-aware VC generation that models async/generator bodies is future work.

**Signed division in proofs:** On `Int`, `Long` and `Nat` the verifier gives `/` and `%` their runtime meaning on every target: the quotient truncates toward zero and the remainder takes the dividend's sign (`-7 / 2 == -3`, `-7 % 2 == -1`, `7 % -2 == 1`), with `a == b * (a / b) + a % b`. SMT-LIB's own integer `div` and `mod` are Euclidean (the remainder is never negative), so the verifier does not hand them the operator directly (#7870). Division by zero is unconstrained in a proof: nothing is assumed about `a / 0` or `a % 0`, so a property that depends on their value is not discharged.

**Integer overflow in proofs (D415):** `lyric prove` has no build profile; it reasons with the `debug` semantics of §2.1, where an overflowing `+`, `-`, `*` or unary `-` panics (D163). A parameter, protected-type field or callee result of type `SByte`, `Short`, `Int` or `Long` is assumed to lie in its signed bit-width range (`-128 ..= 127` for `SByte`, `-32768 ..= 32767` for `Short`, `-2147483648 ..= 2147483647` for `Int`, and the 64-bit range for `Long`), in every mode. Under `@proof_required` (and its explicit synonym `@proof_required(checked_arithmetic)`), `checked_arithmetic` is enabled by default: each signed `+`, `-`, `*`, unary `-` and compound assignment carries the obligation that its result fits its own type — 8 bits for `SByte`, 16 for `Short`, 32 for `Int`, 64 for `Long` — and each unsigned one (`Byte`, `UShort`, `UInt`, `ULong`) that it does not wrap; such a proof holds in both `debug` and `release` profiles. Under `@proof_required(unbounded_arithmetic)`, the body's signed arithmetic is mathematical and overflow is not an obligation, so the proof covers the executions that do not panic and says nothing about a `release` build's wrapped results. The width is the operand's static type (a declared binding or field type, a callee's result type, an integer literal suffix); an expression of unsuffixed literals is checked as an `Int` unless a literal needs 64 bits. A callee's `requires:` and an overflow obligation are proved wherever their expression occurs, including a `val`/`let`/`var` initializer and an assignment's right-hand side (#7871, D415).

**Calls in proofs:** At a call, the verifier checks the callee's `requires:` and assumes its `ensures:` with each parameter replaced by the argument passed to it: a named argument by the parameter it names, whatever order the call writes it in, positional arguments by the remaining parameters in order, and an omitted parameter by its default value. A record constructor's arguments go to its fields the same way, an omitted field taking its default. A call whose arguments cannot be paired with the callee's parameters is error `V0033` (#7873). What a statement establishes (an `assert`, a callee's `ensures:`, an element read's range, a binding's type) holds for the obligations of the statements after it, an index's bounds and a divisor among them, as it does for the postcondition: with `half` ensuring `result >= 0`, `val h = half(n)` then `10 / (h + 1)` discharges the divisor (#8394). Of functions the package overloads by arity — in the proved file or across its files — a call reaches the proved file's declaration taking exactly its arguments; a call whose declaration of that arity is in another file of the package, or that reaches one only by filling defaults, fails closed with `V0033`, rather than take a contract the call may not bind. A function in another file of the package, public or not, is applied by its contract as an imported function is (§13 below). Of an imported package's overloads a call reaches the one that alone takes its argument count. A call of a function that declares a `requires:` and that the verifier cannot apply never drops the precondition: it is `V0033` (#10383). A sibling-file function's signature may also name a record, opaque type, union, enum or distinct type the package declares (or apply a generic one to such types), other than a type that has or holds a `var` field. An imported package, read from source or known by its interface, may also have one of its records in the signature (a package that re-exports another, `pub use`, excepted when known by its interface): a `pub` record with no `var` field and no value parameter (a generic one is modelled at the type arguments the signature or value gives it), whose invariants (if any) use only its own fields and literals, whose fields are primitive types, its own type parameters or other such records of the package with literal or no defaults and whose methods the proof can each apply by their contracts (a method read from a package interface keeps its `ensures:` under the same rule as a function: a proof-required caller assumes it only of a proven or `@axiom` method), when no other imported package or the proved package declares a type of that name and every import was read. The signature may likewise name a `pub` union without type parameters, whose payloads are primitive types or other such types of the package, or a `pub` enum, under the same naming rule (#10583, D1692). The calls refused this way are those of an imported function naming any other type of its own, of a sibling-file function naming a type the package does not declare, and of any function with a type the verifier does not model. The same holds for a name several packages' functions share, overloads the argument count does not tell apart, a name a selector renames, an omitted argument of an imported function whose default is not a constant, and a `Std.Core` function it does not model (`unwrapOption`, `unwrapResult`). A package that declares a function twice with one arity, or a file that declares a type twice — which the type check rejects (`T0001`) before `lyric prove` proves anything, but the language server proves without that check — is reported with `V0033`: neither such function is proved and a call reaching one fails closed, and a file with a duplicate type proves nothing (#8341).

**Arrays, slices and buffers in proofs (#8394, #8753):** an `array[N, T]`, `slice[T]` or `buffer[T]` is a value with a length and its elements. An element read carries the bounds obligation `0 <= i < length`, and an element is the value's own, a slice's too, since no code writes a slice's elements once it exists (D400). `a[i] = v`, `a[i] op= v` and, on an array of arrays, `a[i][j] = v` replace the element in the variable's value, with a bounds obligation at each level and the element type's range obligation; a copy is a value of its own, so no other binding sees the write. An element write through a field (`r.a[i] = v`) fails closed with `V0026`: only a `var` field is writable, and a record with a `var` field is shared (D157). An element write of a number into an array binding whose element type the verifier does not know, an unannotated binding a call initialises (`var a = mk(s)`, whose element type may be a range type the call does not show), also fails closed with `V0026`; annotate the binding (`var a: array[2, Small] = mk(s)`). A buffer needs no annotation: its elements are `Plain`, which no range subtype is (T0173). `for x in a` over an array, slice or buffer is the loop rule over a hidden index into a snapshot of `a`: each `x` is an element read whose bounds hold, the loop's `invariant:` clauses (checked before `x` is bound) may name the variables around the loop but not the position, and a write to `a` in the body does not change the iteration. A `for` over a range, `List` or `Map`, and `break` or `continue` in a `for` body, fail closed with `V0026`. A call of an imported function, the standard library's included, is applied by its `requires:` and `ensures:` when its parameter and result types are primitives, its type parameters, or arrays, slices and buffers of them, every type parameter is fixed by a parameter, and its clauses name only its parameters, `result` and their own quantifier variables; its body is unfolded only when it is `@pure` and names nothing else either. `Std.Buffer`'s functions state their results' lengths and elements, so `val b = filled(3, 0)` then `b[2]` proves to be `0`. A function over `buffer[T]` is not applied where `buffer` names another type in the proved file's scope.

**Unions and enums in proofs (#10583, D1692):** an enum, and a union (generic ones included) whose payloads are integers, type parameters of the union, `Bool`, `String`, `Double`, other such enums and unions, value records (no `var` field, and fields of these types themselves; generic ones included), `Option`, `Result`, an instantiation of a generic union or record over these, or a slice, array or buffer of these (#10592, D1727, D1732), is a datatype with one constructor per case, so two cases are never equal and a construction `Shape.Circle(1)` equals another exactly when the payloads do (`==` on a union that holds a `Double`, a slice or a buffer is not modelled). A value generic parameter only sizes arrays, so one datatype serves every length, and an array it sizes has a length the proof does not know. A payload bound by a pattern is known to lie in its declared type, its length included. A case is written `Colour.Red` or, where it is the only union or enum case of that name in scope, no function or module-level value has the name and the verifier read every import, bare (`Red`). A clause of a function in another package names a case in that package's scope: a qualified name is a case of that package's own type, a bare one the single case of that name among its own types. A clause the verifier cannot read that way, or whose type the proved file's scope reads as another declaration (a local type shadowing it, two imports declaring the name), is not applied (a name a `match` arm's pattern binds is that binding, not a case), and a call of a function that declares a `requires:` then is `V0033`. A union may hold itself, with its own type parameters in order, when one of its cases does not (`Link(head: T, tail: Chain[T])`). A generic union is one datatype per declaration, its type arguments taken from a value's type or from a construction's payload; a construction that leaves one open (`Opt.Nothing` alone) and `==` on a generic union are not modelled. A case of any other union (with a `Float` payload, a record that has a `var` field or holds one of those, or a union that holds itself through another type or at other type arguments) is not modelled: an obligation that depends on one is not discharged. A case may also be written with its package or import alias before it (`Lib.Colour.Red`), and a `match` over a value of such a datatype models its case patterns (`Red`, `Circle(r)`, `Shape.Circle(2)`), their payload bindings and literals, and counts the arms exhaustive when every case has an irrefutable one (#10592).

**Generic records in proofs (#8340):** a generic record is one parametric datatype, a sort parameter per type parameter, as the standard `Result`/`Option` are. A field read on a `Box[Int]` has the field's sort at `Int`, one on a `Box[T]` inside a generic function or a method of `Box` the type parameter's sort; a value built by the constructor is the instance its field values give it (`Some(value = x)` and `Ok(value = x)` give their payload's type), and one whose type arguments its arguments do not determine (a type parameter no field mentions, or one only a `None` argument stands for) fails closed with `V0033`. A generic record whose fields name the record itself (`next: Option[Node[T]]`) is not modelled: its field reads fail closed, and the rest of the file is proved as before. `==` on generic records stays unmodelled and fails closed. A field of a type-parameter type carries no width or range fact, even at an instance that would give it one.

**Methods in proofs (#8231):** a method declared in a `record` body, an `impl` method and an interface's default method are proved like functions, with `self` a parameter of the receiver's type (`Self` is the record or the `impl` target) and the type's own type parameters in scope; a field named without `self.` is the receiver's field, as in the type checker, and a bare call of a sibling method is the call on `self`, with the sibling's declared result type. An `impl` method's obligations include the `requires:`/`ensures:` of the interface method it implements, matched to its parameters by position (§6.1.1); a bare call in such a clause is a call of the interface's method on `self`. The interface is resolved as the type checker resolves it: in the proved package (its files, never a file of another package in the same directory), then in the packages it imports and the prelude, whose declarations `lyric prove` reads from source — the standard library and the packages of the projects whose manifests list the file. An interface that declares no clauses gives none. The `impl` fails closed with `V0033` when the interface cannot be resolved that way (a dependency restored as a compiled assembly, whose contract metadata the verifier does not read) or is declared more than once in scope, and a method fails closed when its interface declares no method of its name and arity. A method's contract is not yet assumed where the method is called (#8110).

**Match patterns in proofs (`V0027`):** the verifier models a `match` arm whose pattern is `_`, a literal, a binding, `name @ p` with `p` modelled, a parenthesised one, or a case of a union or enum it models as a datatype (#10592, above) with modelled payload patterns. A bare name binds only where the type checker would not read it as a case: it reads one as a case whenever a case of that name is in scope (the file's, its package's, the prelude's `Some`/`None`/`Ok`/`Err`, its imports'), and rejects a case that cannot match the scrutinee (`T0129`) unless the scrutinee is a type parameter. So a bare name binds against a primitive, slice, tuple or `Unit`; against `Option` unless it is `Some` or `None`, and `Result` unless `Ok` or `Err`; against a union, unless it is one of its cases — only when the verifier read every package in scope and the scrutinee's type name resolves, as the type checker resolves it, to exactly that union (the package's own, else the one import that declares it; a same-named union of another package never stands in for it); and against anything else only when no case of that name is in scope and the verifier read every package in scope. Any other pattern (a constructor such as `Some(x)`, a record, tuple, range, type-test, or-, or const pattern, a case of any other union, or a bare name that may be one) is warning `V0027` at the arm; its guard and body are still checked, but the match's value is unknown, and every obligation it reaches is not discharged and is reported as error `V0027` (#8230), once — not again where a `V0033` construct already fails it. A match whose value reaches no obligation is not an error. A `@pure` function whose value comes from such a match is not unfolded at its calls, and an obligation that is not discharged without its body is reported as `V0027` ("may be false", with the model the solver found without the body) rather than refuted.

**Unsigned integers and minimum literals in proofs (`V0033`):** The verifier models `UInt`, `ULong`, `UShort` and `Byte` as bitvectors of their width and `SByte`, `Short`, `Int`, `Long` and `Nat` as mathematical integers. A literal next to an unsigned operand is a constant of that operand's width (a `u64` literal from 2^63 up is its unsigned value), ordering, `/` and `%` on unsigned values are unsigned, a narrower unsigned operand zero-extends along `Byte < UShort < UInt < ULong`, and an unsigned range subtype's bounds are unsigned. Under `@proof_required` (and `@proof_required(checked_arithmetic)`, the default; opt out with `@proof_required(unbounded_arithmetic)`, D415) each unsigned `+`, `-` and `*` also carries the obligation that it does not wrap. A negated literal is one signed constant, so `-9223372036854775808`, `-0x8000_0000_0000_0000` and `-2147483648i32` are their minimum values. An obligation the verifier cannot translate faithfully — an unsigned operand beside a signed variable, a negative or too-wide constant used as an unsigned value, an unsigned negation, a declared result range whose bound is not a fitting literal — is error `V0033`, reported once for the construct, and every obligation it reaches is not discharged (#7874).

### 13.4 Documentation

`lyric doc [<source.l>]` generates Markdown documentation from doc comments and contract clauses in the source. Includes signatures and contracts.

**Project mode.** When invoked with no source file, `lyric doc` discovers the nearest `lyric.toml` and generates documentation for every `[project.packages]` source file, writing one Markdown file per source file into a `docs/` output directory relative to the manifest. Pass `--manifest <lyric.toml>` to override discovery. Pass `-o <dir>` to override the output directory.

### 13.5 Public API diff

`lyric public-api-diff <old.dll> <new.dll>` compares the `pub` surface recorded in the package interfaces (§13.5.1) of two assemblies and reports added, removed and changed declarations, each as `<kind> <name>`. A project-as-DLL bundle (such as `Lyric.Stdlib.dll`) embeds one `Lyric.Interface.<Pkg>` resource per package; the command pairs packages by name, groups changes under a `package <Name>:` line, and reports a package present only in the new assembly as added and one present only in the old as removed (breaking). It exits 0 when nothing breaks, 2 when a declaration that was not `@experimental`, or a whole package, was removed or changed (or a `requires:` clause was added, an `ensures:` clause dropped or `@pure` lost), and 1 on a usage error or an assembly with no interface (an executable, or one built before interfaces). A declaration that was `@experimental` is marked `[experimental]` and its removal or change is not breaking; a stable declaration becoming `@experimental` is breaking. The baseline is an assembly kept from the previous release, not a git ref; how it is cut is in `docs/22-distribution-and-tooling.md` §5.3. A baseline built with an interface format before 16 records no stability: its declarations are all treated as stable, a `@experimental` annotation the new side adds is not reported as a change, and the command prints a `note:` naming the format.

### 13.5.1 Package interfaces

`lyric interface dump <file.lyri|assembly.dll|library.jar>` prints package interfaces (docs/70 §9.6) as text: the package header, the packages it re-exports, the interfaces it was built against, every declaration with its visibility, kind, DefPath, generic parameters, signature, fields or constant value (types named by DefPath), and finally `hash: <sha256>`, the interface hash of the canonical bytes. A `.lyri` file holds one interface; a .NET assembly carries one `Lyric.Interface.<Pkg>` resource per package a JAR one `META-INF/lyric/<Pkg>.lyri` entry per package, and a native project build writes `<Pkg>.lyri` beside its output (read with `dump` directly); `dump` prints each. It exits 0 on success and 1 for a usage error or a file that is unreadable, malformed, of another format version, not in canonical form, or an assembly or JAR with no interface (an executable embeds none). The interface format is versioned and canonical (tagged records, LEB128 integers, one string table); two builds of one package produce the same bytes.

A library build on `--target dotnet` builds the interface from the type-checked source, writes it, reads it back and compares (internal error `I0005` if it differs), and embeds it. An unannotated `pub val` is recorded at the type its package checked. A `pub` or `internal` declaration whose type the interface cannot record is `T0223` and fails the library build; an executable builds and embeds no interface. The interface also carries default values, contracts and the bodies of generic functions; the private declarations they name are exported hidden, and one that cannot be is `T0213`.

### 13.6 LSP

The language server conforms to the Microsoft Language Server Protocol (latest stable). No Lyric-specific LSP protocol extensions in v1 — the server uses only standard LSP message types.

**Diagnostic type (LSP consumers):** The internal `Diagnostic` record exposed via the compiler API carries three optional fields that map directly to LSP diagnostic capabilities. These are compiler API fields, not protocol-level extensions:

| Field | Type | LSP mapping |
|---|---|---|
| `Help` | `string option` | Rendered as a `DiagnosticRelatedInformation` entry with the current file URI and a "help" label |
| `Related` | `(Span × string) list` | Rendered as additional `DiagnosticRelatedInformation` entries pointing to related source positions |
| `Fix` | `TextEdit option` | Surfaced as a `CodeAction` of kind `quickfix` in the code-action response |

`TextEdit` carries a `Span` (the source range to replace) and a `NewText` string (the replacement). Builder combinators `withHelp`, `withRelated`, and `withFix` are available on `Diagnostic` for constructing extended diagnostics.

### 13.7 Formatter

`lyric fmt` formats source code per a fixed style. No configuration; the format is the format. Run on save.

The bootstrap formatter works directly from the parsed AST; it does not require a CST. Consequences:

- **Non-doc comments (`//`) are not preserved** — the lexer discards them (§1.3). Doc comments (`///` and `//!`) survive because they are part of the AST.
- The output is idempotent: formatting a file that is already formatted is a no-op.

**Canonical style rules:**
- 2-space indentation.
- Opening brace `{` is inline when there are no contract or where clauses; on its own line when they are present.
- One blank line between top-level items.
- Contract clauses (`requires:`, `ensures:`, `invariant:`) each on their own line, indented 2 spaces under the function signature.
- A brace lambda with no parameters is written `{ -> e }`; the equivalent `{ () -> e }` and the arrowless `{ e }` are rewritten to it (#8200, #9622). A non-empty parameter list keeps the spelling it was written in, with or without parentheses.
- A `forall`/`exists` body keeps the form it was written in: in braces (`forall (k: Byte) { e }`), bare (`forall (k: Byte) e`), or after `implies`, bare or in braces (`forall (k: Byte) where g implies e`, `forall (k: Byte) where g implies { e }`, #8322). A body too long for the line goes on the lines below the binders, after `implies` for that form (#8305).
- Trailing newline; no trailing whitespace per line.

**Project mode.** `lyric fmt` with no source file discovers the nearest `lyric.toml` and operates over every `[project.packages]` source. Pass `--manifest <lyric.toml>` to override discovery. Behaviour depends on flags: the default is a **dry-run** (lists files that would change without writing them); `--write` applies changes in place; `--check` is the silent CI gate.

**Multi-file mode.** `lyric fmt <file1.l> <file2.l> …` accepts multiple positional source arguments and applies the same formatting logic to each file. Combined with `--write`, this is equivalent to running `lyric fmt --write` on each file individually.

**Stdin mode.** `lyric fmt --stdin` reads the entire source from standard input, formats it, and writes the result to standard output. Intended for editor integrations that pipe the current buffer through the formatter. Combines with `--check` to check without writing.

**Flags:**

| Flag | Scope | Effect |
|------|-------|--------|
| _(default, single/multi-file)_ | File(s) | Print formatted source to stdout |
| _(default, project mode)_ | Project | Dry-run: print which files would change; exit 1 if any; does **not** write |
| `--write` | File(s) or project | Overwrite file(s) in place; print each reformatted path |
| `--check` | File(s) or project | Exit 1 if any file would change; prints the unformatted paths |
| `--diff` | File(s) or project | Print a unified diff of what would change without writing; works in dry-run mode, single-file mode, and combined with `--write` (shows diff then applies changes). Exits 1 if any file would change (same as `--check`), useful as a CI gate that also shows what changed. |
| `--stdin` | — | Read from stdin, write formatted output to stdout (editor integration) |

### 13.8 Linter

`lyric lint [<source.l>]` checks source code for style and quality issues. It works entirely from the parsed AST — no type-checker context is needed — so it is fast and runs on files that do not yet compile.

**Project mode.** When invoked with no source file, `lyric lint` discovers the nearest `lyric.toml` and lints every `[project.packages]` source file, prefixing each diagnostic with its source path. At the end of the run, `lyric lint` prints a summary line: either `"lint: N error(s), M warning(s) in K file(s)"` or `"lint: K file(s) clean"`. Pass `--manifest <lyric.toml>` to override discovery.

**Diagnostic codes:**

| Code | Severity | Rule |
|------|----------|------|
| `L001` | error | Type names (`record`, `union`, `enum`, `interface`, opaque, `protected`, distinct type, type alias) must be `PascalCase`. Constants must be `PascalCase` or `UPPER_SNAKE_CASE`. |
| `L002` | error | Function names (`func` items, `entry` declarations inside `protected` blocks) must be `camelCase`. A UFCS name `func Type.method` is judged on its last segment (`method`). |
| `L003` | warning | `pub` items should have a doc comment (`///`). |
| `L004` | warning | Doc comments must not contain `TODO` or `FIXME`. |
| `L005` | warning | `pub func` with a block body should declare at least one `requires:` or `ensures:` contract. Expression-body stubs are excluded. |
| `L007` | warning | A `pub`/`internal` item's signature (receiver, parameter, return type, `pub`/`internal` field, union case payload, interface method, or `pub val` type) names a package-private type declared in the same package (#7549, #7607). `L006` is retired (§14.6) and not reused. |
| `L008` | warning | A call to `sql(...)` / `Db.sql(...)` whose first argument is not a string literal, a parenthesised literal, or a `+` chain of literals (an interpolation with a `${...}` part counts as non-literal). SQL assembled at run time bypasses the `SqlText` injection guard of `lyric-db`; bind values through `@p<N>` parameters or use `unsafeRawSql` for audited dynamic text (#8520). The callee is matched by name only (the rule is AST-based), so an unrelated function called `sql` is flagged too. |

`L007` is AST-only (per §"Diagnostic codes" above, `lyric lint` works entirely from the parsed AST). `lyric lint <file>` sees only the type declarations of the file it lints; `lyric lint` in project mode (no file argument, or `--manifest`) builds one registry per package from every file of that package, so a package-private type declared in a *sibling* file of a split multi-file package (§3.4) is seen too, while files of different packages never see each other's types. An alias whose right-hand side mentions a package-private type anywhere (generic head or argument) is private too. Cross-package private types are unaffected either way — those already fail T0097 (§3.1) at every use site.

**Flags:**

| Flag | Effect |
|------|--------|
| _(default)_ | Print diagnostics; exit 0 if only warnings |
| `--error-on-warning` | Treat warnings as errors; exit 1 |

**Exit codes:** 0 = clean (or warnings-only without `--error-on-warning`); 1 = at least one error (or warning with the flag).

**Output format:** `<code> <severity> [<line>:<col>]: <message>`, matching the compiler's own diagnostic shape.

### 13.9 Benchmark runner

`lyric bench [<source.l>] [--target dotnet|jvm|native]` compiles a `@bench_module` file, synthesises a timing harness around each `@bench`-annotated function, and reports wall-clock statistics and heap allocation to stdout. `--target dotnet` (default) runs via `dotnet exec`, `--target jvm` via `java -jar` and `--target native` runs the built executable.

**Project mode.** When invoked with no source file, `lyric bench` discovers the nearest `lyric.toml` and runs benchmarks for every `[project.packages]` source file that contains a `@bench_module` annotation. Pass `--manifest <lyric.toml>` to override discovery. `--target` applies to all files in the project.

**Annotations:**

- **`@bench_module`** — file-level; marks the file as a benchmark suite. Required; without it `lyric bench` exits with `B0900`. The harness uses `Std.Time` and `Std.Bench`; either import the file lacks is added.
- **`@bench`** — function-level; marks a `func name(): Unit` function (zero parameters, `Unit` return) as a benchmark entry point. The synthesiser calls it un-timed during warmup and timed during the measurement phase. Any function with this annotation is included regardless of visibility.

**Output format:** one header line followed by one result line per benchmark:

```
benchmark  runs=N  warmup=M

funcName  min=Xms  max=Xms  mean=Xms  alloc=NB/run
```

On `--target native` the manifest's `[native]` table applies as it does to `lyric build` (`triple`, `opt_level`, `extra_libs`), with `--triple`/`--opt` overriding; with neither naming a level a benchmark builds at `-O2`, the release level, since unoptimised code measures the wrong thing. `--triple`/`--opt` with another target, and a `wasm32` triple (the benchmark runs on this machine), are usage errors (exit 64).

`alloc` is the bytes the current thread allocated on the heap per run (on native, what `lyric_alloc` allocated: objects, collections and strings, not the C library buffers the runtime's file, process, socket and TLS code allocates itself), measured over a further `--runs` untimed runs between two `Std.Bench.allocatedBytes()` readings: the CLR's `GC.GetAllocatedBytesForCurrentThread()` on dotnet, HotSpot's `ThreadMXBean.getCurrentThreadAllocatedBytes()` on the JVM and the `lyric_rt` allocator's per-thread total on native. A bench whose values live on the stack (records without `var` fields and `array[N, T]` on native) reports `alloc=0B/run`.

**Flags:**

| Flag | Default | Effect |
|------|---------|--------|
| `--runs N` | `100` | Number of timed iterations per benchmark (at least 1) |
| `--warmup N` | `5` | Un-timed iterations before the timed region (JIT, cache warm-up; at least 0) |
| `--filter s` | *(all)* | Only run benchmarks whose function name contains `s` |
| `--triple t` | host | `--target native` only: the LLVM target triple (the benchmark runs on this machine, so a `wasm32` triple is an error) |
| `--opt l` | `2` | `--target native` only: the clang optimisation level (`0`, `1`, `2`, `3`, `s`) |

**Exit codes:** `0` = benchmark ran and results printed; `1` = a source file or manifest that cannot be read; `2` = compilation error; `64` = usage error (a missing or malformed flag value) or constraint violation.

**Constraint violations (`B`-series):**

| Code | Condition |
|------|-----------|
| `B0900` | File is missing `@bench_module` |
| `B0901` | `@bench_module` file declares `func main()` |
| `B0902` | No `@bench` functions found (or `--filter` matched none) |

A `@bench` function whose signature does not match `func name(): Unit` passes through the synthesiser as-is; the mismatch is reported by the type checker with a standard `T`-series diagnostic.

### 13.10 Type checker (check only)

`lyric check [<source.l>…] [--target dotnet|jvm] [--manifest <lyric.toml>] [--allow-generators]` type-checks source files (or the discovered project) without producing a usable output artifact. A source file is checked as `lyric build <source.l>` builds it: under `--manifest` or its own manifest, with that manifest's dependencies and default features (D123, D182). Output is written to `.lyric-check/` beside the source file (or project manifest). Only diagnostics with `DiagError` severity cause exit 1; the artifact is intentionally discarded.

**Generator sandbox policy (D415).** Because `lyric check` is invoked automatically by IDE on-save hooks and CI pre-checks, external process source generators (`[[generators]]` entries that execute host processes rather than sandboxed WASM components) are skipped by default with a warning (`skipping external process generator '<name>' during 'lyric check'`), and WASM generators run with `preferWasm = true` and `ProjectRead` grants only. Pass `--allow-generators` to permit external process source generators during `lyric check`.

**Use cases:** pre-commit type validation, IDE on-save checks, faster feedback in CI when the output binary is not needed.

**Project mode.** When invoked with no source file, `lyric check` discovers the nearest `lyric.toml` and type-checks all `[project.packages]` entries (calls `buildProject` with output directed to `.lyric-check/`). `--no-restore` is implied in project check mode to avoid slow lock checks on each save; run `lyric restore` explicitly when dependencies change.

**Exit codes:** 0 = no type errors; 1 = type errors or build failure.

### 13.11 Clean

`lyric clean [<dir>] [--manifest <lyric.toml>]` removes the build artifact directories produced by the dev-loop commands from the project root (or the directory specified by the positional argument):

| Directory | Produced by |
|-----------|-------------|
| `bin/` | `lyric build` (project mode) |
| `.lyric-run/` | `lyric run` |
| `.lyric-test/` | `lyric test` |
| `.lyric-bench/` | `lyric bench` |
| `.lyric-check/` | `lyric check` |
| `.lyric-release/` | `lyric build --aot` (`--shape aot`) |

**Exit codes:** 0 = nothing to remove or all directories removed successfully; 1 = at least one removal failed.

### 13.11a Bindgen

`lyric bindgen <header.h> --package <Name> --allow <file> [-o <out.l>] [--library <name>] [-I <dir>]... [--clang-arg <arg>]... [--triple <llvm-triple>] [--long-bits 32|64] [--cfg <predicate>] [--check]` generates a `--target native` kernel binding file from a C header (docs/67 §5.3, D190). It runs `clang -Xclang -ast-dump=json -fsyntax-only` over the header (`clang` must be on `PATH`) and writes `-o <out.l>`, or standard output without `-o`.

The allow-list file selects what is bound: one name or `prefix*` pattern per line (`#` starts a comment), matched against function, record, typedef and enum-constant names, and `userdata <callback> <index>` lines naming a callback typedef's user-pointer parameter. The output has `pub extern func` declarations (each with `@library("<name>")` when `--library` is given, which is what links the library into a native build), `pub foreign record` declarations for the structs those functions use (transitively), and `pub val` constants for the selected enum constants. A callback parameter becomes a function type whose user-pointer parameter is `NativeUserdata`; the pointer is the callback's only `void *` parameter unless a `userdata` line says otherwise.

Mapping: `int`/`unsigned int`/enums to `Int`, `long long` and `size_t` to `Long`, 8-bit integers and `bool` to `Byte`, `float` to `Float`, `double` to `Double`, a pointer to `NativePtr[T]` (`NativePtr[Byte]` for `void *`, `char *` and incomplete or unsupported struct types), an array field to `array[N, T]`. `long` follows the data model: `--triple` parses the header as that target sees it (clang `--target`, so its `_WIN32` branches and `<stdint.h>` are the target's) and sets 32-bit `long` with 64-bit pointers for a Windows triple (LLP64), 32-bit both for `wasm32`/`i686` (ILP32), and 64-bit both otherwise (LP64); `--long-bits` overrides the `long` width (default 64). clang's `__attribute__((...))` parts of a type, such as a Windows header's calling convention (`SDLCALL` is `__cdecl`), are dropped: x86-64 has one convention. A binding whose output differs between data models is generated once per model, each file given `--cfg <predicate>` (written as its file-level `@cfg`, e.g. `--cfg 'target_os = "windows"'` and `--cfg 'not(target_os = "windows")'`), and the files form one package (`[project.packages]` lists both); every such variant also defines `toCLong(x: in Long)` and `fromCLong(x)`, returning and taking `Int` on LLP64 and `Long` otherwise, so code above the binding converts a C `long` the same way against each (D219). Signedness is not tracked: an unsigned value is the signed type of the same width. A C union (a named one, or an unnamed union or struct member, named `<Record>_<member>`) becomes a `foreign record` with one `storage: array[N, T]` field of the union's size and alignment (`T` is `Long`, `Int` or `Byte` for alignment 8, 4 or 1), and its member records are bound beside it; a program writes the member in use at offset 0. A record holding a union is not passed by value (the C ABI classifies a union by its members, which the storage array does not have), so only pointers to it are bound. A function pointer a function returns is bound as `NativePtr[Byte]`, an address to hand on, not a callback (D410). A symbol that cannot be passed faithfully (a 16-bit integer parameter, a bit-field, a union or a record holding one by value, a variadic function, an ambiguous callback) is skipped with a note on standard error; naming a skipped or undeclared symbol exactly, rather than by pattern, is an error.

`--check` regenerates in memory and fails when `-o` differs, so CI can keep generated files in sync with their headers.

**Exit codes:** 0 = generated (or up to date); 1 = bad arguments, clang failure, or an error in the allow-list or selection.

### 13.11b Plugins

`lyric plugin pack`, `lyric plugin check` and `lyric plugin sdk` build, validate and generate SDKs for plugins, and `lyric plugin keygen`, `lyric plugin sign` and `lyric plugin verify` make publisher keys and sign and verify artifacts; see §15.8.

### 13.12 Package manager

`lyric.toml` is the project manifest. Dependencies use SemVer 2.0.0. Registry: NuGet piggyback (D-progress-030); see `docs/21-nuget-linking.md`.

`lyric restore [--manifest <lyric.toml>] [--locked] [--update <name>]...` resolves and locks all dependencies declared in `lyric.toml`, writing `lyric.lock`. `--locked` verifies the existing lock rather than rewriting it (for reproducible CI builds). `--target dotnet|jvm|native` restores only what that target links: the Maven resolver (which needs a Java 21+ runtime) runs for `jvm` only, and the `[nuget]` `dotnet restore` is skipped for `jvm` and `native` unless the project has registry dependencies, whose packages it also downloads to record their SHA-512 in `lyric.lock`. With no `--target`, restore does everything, as before. `lyric build` restores for its own target, so a native-only project restores without a Java runtime (a native build never links Maven artifacts, section 3.6).

A registry or git dependency whose restored package holds `lyric-plugin/<id>-<version>/` (a signed plugin artifact) and `lyric-plugin/signer.pub` is a source generator (D266). Restore verifies the artifact's `plugin.sig` (K0105-K0110) against the key the dependency pins (`Gen = { version = "1.0.0", key = "lyric-ed25519:..." }`, allowed on registry and git dependencies only) or, without a pin, the key in `signer.pub`, and records its key id as `key = "<id>"` in the dependency's `lyric.lock` entry. A later restore that finds a different key fails until `--update <name>` accepts it; `--locked` fails on a changed key and refuses `--update`.

`lyric update [--manifest <lyric.toml>]` re-resolves all dependencies from scratch: deletes the existing `lyric.lock` (workspace-root-aware), then runs a full restore to produce a fresh lock with the latest compatible versions. For git dependencies, this fetches the latest revision of the specified branch/tag. Source generator key ids pinned in the old lock still apply; if one changed, the update fails and the previous `lyric.lock` is put back.

`lyric upgrade [--nuget | --dotnet-tool] [--github] [--version <version>] [--dir <dir>] [--dry-run]` self-upgrades the `lyric` CLI tool itself:
- **Auto-detection**: If no upgrade channel is specified, auto-detects how `lyric` is running. If it runs as a `.NET Global Tool` (path contains `.store`, `dotnet-tools`, or `.dotnet`), it uses the NuGet channel; otherwise, it downloads and executes the zero-dependency installation script from GitHub Releases: the POSIX `install.sh` on Linux and macOS, `install.ps1` (run by Windows PowerShell) on Windows.
- **Forced Channels**: `--nuget` / `--dotnet-tool` forces upgrading via `.NET Global Tool` (`dotnet tool update -g lyric`). `--github` forces upgrading via the raw GitHub Releases installer script.
- **Options**: `--version <version>` upgrades to a specific target semver version. `--dir <dir>` specifies the target installation directory when upgrading via GitHub Releases. `--dry-run` performs a dry-run and prints the commands that would be executed without making any modifications.
- **Platform scope**: `lyric upgrade` is `.NET`-only by design — it manages the `.NET` AOT CLI binary itself; `--target jvm` compiles user programs to JVM bytecode rather than producing a separate CLI binary, so there is no JVM counterpart to upgrade.

`lyric deps [--manifest <lyric.toml>]` prints the resolved dependency list from `lyric.lock` (one line per package: `<name> [<version>]  [<source>]`). Exits 1 if no lock file exists; run `lyric restore` first.


`lyric add <name>[@<version>] [--path <dir>] [--git <url> [--tag|--rev|--branch <ref>]] [--nuget] [--manifest <lyric.toml>] [--no-restore]` adds or updates a dependency in the discovered manifest and then restores (unless `--no-restore`):

- Bare `<name>` or `<name>@<version>` writes a registry entry to `[dependencies]` (`name = "<version>"`; a missing version is written as `"*"`).
- `--path <dir>` writes `name = { path = "<dir>" }`; `--git <url>` with an optional `--tag`/`--rev`/`--branch` writes the git inline-table form; `--nuget` writes to the `[nuget]` table instead.
- The edit is idempotent — re-adding a dependency updates its entry in place rather than duplicating it — and is rejected before write if the result would not parse. The table is created if absent. `--path`, `--git`, and `--nuget`/`@version` are mutually exclusive where they conflict.

`lyric remove <name> [--nuget] [--manifest <lyric.toml>] [--no-restore]` removes a dependency from the discovered manifest and then restores (unless `--no-restore`):

- Without `--nuget`, removes the entry from `[dependencies]`.
- With `--nuget`, removes the entry from `[nuget]` instead.
- The command is rejected if `<name>` is not present in the target table. `lyric remove` is the mirror of `lyric add`.

`lyric publish [--manifest <lyric.toml>] [--registry <url>] [--api-key <key>] [--skip-duplicate] [--package-version <ver>] [--sign-key <file>]` packs the current project as a NuGet package and pushes it to the configured registry:

- For a `kind = "source-generator"` package (D266), the package is the generator's signed plugin artifact instead of a `lib/` assembly: `lyric plugin pack` builds it for dotnet, it is signed with `--sign-key <file>` or `LYRIC_PLUGIN_SIGNING_KEY` (required), and the package holds only `lyric-plugin/<id>-<version>/` and `lyric-plugin/signer.pub`, with no NuGet dependencies (the artifact carries them, so path dependencies are allowed). `--sign-key` is refused for any other package.

- `[package] stability = "stable" | "experimental" | "incomplete"` (D552 item 4; optional) declares how complete the package is: `incomplete` means a headline backend is not implemented. Any other value is a manifest error, `F0051`: `[package] invalid value for 'stability': F0051: "beta" is not a stability level; expected "stable", "experimental" or "incomplete"`. `lyric publish` refuses an `incomplete` package before it looks for a DLL or contacts a registry, exit 1: `error[F0052]: publish: package 'Lyric.Mq' is marked stability = "incomplete" in lyric.toml, so it cannot be published: a headline backend is not implemented. Implement the backend, or remove it from the public API and set stability to "experimental" or "stable" (D552)`. `stable` and `experimental` (and an absent field) publish normally. The field is parsed by `Lyric.Manifest` as `PackageSection.stability: Option[Stability]`.
- For a registry dependency whose package carries `lyric-native/satellites.toml` (a native library, docs/76 §8), `lyric restore` records each published satellite's content hash in `lyric.lock` (lock format 2), and, for `--target native` (or no `--target`, in a project whose `targets` include `native`), downloads and verifies every one of them. A library that publishes no satellite for a triple the build needs (the host, `[native].triple` or `--triple <t>`) is `B0074`, a satellite set the feed serves only part of is `B0085` (naming the missing packages), and an altered satellite is `B0075`; in each case no lock is written. It does the same for the libraries those depend on. `lyric build --target native` of an executable links the satellite of the target triple and checks it against the lock first. A wasm32 `--shape module` or `component` build links them too (D1718, D1719): a library's `@wasmImport` host imports reach the module's glue and `.d.ts` (those the linked module imports; an executable that still imports one is `N0015`), or the component's WIT world, where each is lowered through the canonical ABI as the program's own are (`promise` ones as `async func`), and a library's public types may appear in the program's export signatures. Its `[npm]` rows install with the project's own, which win, two libraries asking for different ranges of an undeclared package being `B0087`. A `--shape plugin` build that depends on a published native library is `B0086`. It takes the published variant whose settings are exactly the build's: the profile, `--release-contracts`, `[contracts]`, and the library's default features (unless `--no-default-features`) plus the `--features` it declares (`--all-features` is the root manifest's own and reaches no dependency) plus the `features` and `define` asked of it on a dependency entry (§3.6). When none is, that is `B0077`, and two versions of a library reached only transitively are `B0076`. `lyric test --target native` links them too, with the `debug` profile. A native library may depend on published ones: `lyric publish` builds its archives against their satellites, and a consumer links them all.
- A package id containing `.lyric-native.` (the name of a native satellite package, docs/76 §8.1), or the id of a library that supports `native` longer than 61 characters, is refused by `lyric publish` with `B0071`.
- `[package] backend_of = ["Lyric.Cache", ...]` (D1514, Q-ECO-002; optional) names the interface packages this package implements a backend of. A non-array, an empty name or a duplicate is a manifest error, `F0058`. `lyric publish` then requires each named package in `[dependencies]` with a bounded version range, lower bound inclusive or exclusive and upper bound exclusive (`"[1.2.0,2.0.0)"`), and refuses a missing dependency, a bare version, `*`, an exact pin or an open or inclusive upper bound, exit 1, before it looks for a DLL or contacts a registry: `error[F0059]: publish: package 'Lyric.Cache.Redis' is a backend of 'Lyric.Cache' but declares version '1.2.0' for it in lyric.toml; a backend must name the interface versions it supports with a bounded range, lower bound inclusive and upper bound exclusive, such as "[1.2.0,2.0.0)" (D1514)`. The field is parsed as `PackageSection.backendOf: List[String]`.
- `[package] targets = ["dotnet", "jvm", "native"]` (issue #9030, D603; optional) lists the `--target` backends the package supports: a non-empty array of distinct names from those three. Absent means every target. `lyric build`, `lyric test` and `lyric run` of a project whose manifest excludes the requested target stop before compiling, exit 1: `error[F0054]: package 'Lib.Quartz' (lyric.toml) supports targets [jvm] and cannot be built for --target dotnet`. The same commands also refuse when a path or workspace dependency, direct or transitive, excludes the target, naming the chain: `error[F0055]: dependency 'Lib.Quartz' supports targets [jvm] and cannot be linked into a --target dotnet build (App -> Lib.Jobs.Quartz)`. An invalid value is a manifest error, `F0053` (`[package] invalid value for 'targets': F0053: "wasm" is not a target; expected one of "dotnet", "jvm", "native"`). The field is parsed by `Lyric.Manifest` as `PackageSection.targets: Option[List[String]]`. Restored registry dependencies are checked from the `lyric-target-<t>` tags `lyric publish` writes into their `.nuspec` (a package with none predates the field and supports every target), restored git dependencies from their `lyric.toml`; `lyric restore --target <t>` applies the same check after restoring (D602), and first reads each registry package's `.nuspec` from nuget.org to stop before downloading (best effort, D1513). The checks are transitive: a registry package's own Lyric dependencies are read from its `.nuspec` `<dependency>` elements, a git checkout's from its `lyric.toml`. `lyric publish` tags the package with every target it supports, and `lyric search <term> --target <t>` filters on those tags (the first 100 results, with a notice on stderr when there are more). A single-file build that finds or is given a manifest applies the F0054 check to it.
- `--registry <url>` overrides the push target URL (default: `https://api.nuget.org/v3/index.json`).
- `--api-key <key>` supplies the NuGet push token or GitHub PAT.
- `--skip-duplicate` silently succeeds if a package with the same name and version already exists on the registry.
- A publish with satellites pushes them first, then downloads each back from the feed into a folder of its own and checks its content hash against the index before pushing the main package (docs/76 §8.2). It waits for the feed to serve them for up to `LYRIC_PUBLISH_VERIFY_TIMEOUT` seconds (default 900), then fails with `B0083`; a different content is `B0075`. Either way the main package is not pushed.
- `--verify` checks a published set and pushes nothing: it downloads the main package of the manifest's name and version (`--package-version` overrides it) from `--registry`, and every satellite its index lists, and checks each. It takes only `--manifest`, `--registry` and `--package-version`.
- `--package-version <ver>` overrides the `version` field from `lyric.toml` for the emitted NuGet `<version>`, the `.nupkg` filename, and all cross-library workspace dependency `<dependency>` versions in the generated `.nuspec`. In automated publish pipelines, use this alongside `lyric build --package-version <ver>` (a separate preceding step) so the package interfaces embedded in the DLL and the NuGet package version both carry the same release tag version.

- `--wasm [--wasm-file <path>] [-o <dir>]` packs a `--target native --triple wasm32-wasi` build (`--shape module` or `component`) as an NPM tarball `<name>-<version>.tgz` instead of a NuGet package: the `.wasm`, its glue and declarations (module) or WIT and `jco` bindings (component), and a `package.json` whose `dependencies` are the `[npm]` rows. It does not push; run `npm publish <tgz>` (D-progress-1045).

  `lyric publish` packs from a hand-authored `.nuspec`: dependencies are emitted as `<dependency>` metadata rather than `<PackageReference>` items, so they are never restored at pack time. This is what lets an interdependent set of packages publish in a single run without a tier-N library failing `NU1102` against a sibling that NuGet.org has not yet indexed.

---

## 14. Aspects

An `aspect` block is a module-scope item that declares cross-cutting behaviour applied to a matched set of functions at compile time. The compiler weaves the advice into the matched functions; no call-site changes are required.

### 14.1 Aspect declaration

```ebnf
aspect <Name> {
  matches: <predicate> [ and <predicate> ]* [ except name in { <name> [, ...] } ]

  [ wraps: <AspectName> [, ...] ]
  [ inside: <AspectName> [, ...] ]

  [ requires: <expr> ]
  [ ensures: <expr> ]

  around(args) -> ret {
    <body>
  }
}
```

An aspect must define at least one of: an `around` advice body, a `requires:` clause, or an `ensures:` clause. An aspect with none of the above is a compile error (A0009).

**`matches:`** selects which functions the aspect applies to. Multiple predicates are joined by `and` (all must hold). The available predicates are:

| Predicate | Selects functions where… |
|-----------|--------------------------|
| `name like "<glob>"` | Short name matches the glob (`*`, `?`, `[abc]`, `[a-z]`) |
| `annotated: @Name` | Carries the named annotation (matched on short name); a name beginning with `__lyric_` is **P0346** |
| `visibility: pub \| priv \| internal` | Has the stated access level |
| `signature: returns "<glob>"` | Return type string matches the glob |

`except name in { fn1, fn2 }` excludes specific short names after all predicates pass.

Matching aspects are package-private: they weave over functions in the same package only. A `pub aspect` without a `matches:` clause is an exportable template (deferred; see §14.7).

### 14.2 The `around` advice body

```lyric
around(args) -> ret {
  // pre-advice
  proceed(args)
  // post-advice
}
```

`args` is a placeholder for the matched function's original arguments, forwarded to `proceed(args)`. `proceed(args)` calls the matched function and returns its return value. `ret` is the binding name for the return value; its type equals the matched target's return type. The body's last expression is the return value (implicit for `Unit`).

`proceed(args)` may be called zero times (skip/replace semantics), once (standard wrapper), or multiple times (retry, loop). It may appear anywhere in the body — top-level, inside `if`/`match`, inside `while`/`for` loops, inside `try` blocks.

### 14.3 Composition order

When multiple aspects match the same function, they are composed: each aspect's `proceed(args)` enters the next aspect's advice, and the innermost advice calls the original function.

Default order is lexical declaration order (first-declared is outermost). Override with:

- **`wraps: OtherAspect`** — this aspect is placed outside `OtherAspect` (runs first).
- **`inside: OtherAspect`** — this aspect is placed inside `OtherAspect` (runs after).

Multiple names may appear in a single `wraps:` or `inside:` clause, comma-separated. The compiler resolves ordering at build time; cycles are a compile error (A0008).

### 14.4 Contract augmentation

Aspects may carry `requires:` and `ensures:` clauses. These are composed additively with the matched function's own contract: all `requires:` clauses (function + every matching aspect) must hold before the call; all `ensures:` clauses must hold after. Aspects cannot weaken or remove a function's own contracts.

An aspect clause may call generic functions (`ensures: isSome(result)`): the call is specialised for the matched function's types after the wrapper is built, as a call in the function's own contract is (#7530).

An aspect clause may reference the matched function's parameters through `args.<field>` (e.g. `requires: args.apiKey != ""`). At weave time each `args.<field>` reference is rewritten to the matched function's same-named parameter; this works in every aspect mode (local, C-mode, and B′-mode) because composed clauses always land on the per-match wrapper, whose parameters are the matched function's own. A referenced field with no matching parameter surfaces as a weave-time diagnostic (A0042 for C-mode; A0047 for row-constrained B′-mode).

In `@runtime_checked` packages, augmented clauses are runtime assertions. In `@proof_required` packages, they are additional SMT obligations.

### 14.5 Per-function opt-out

```lyric
@no_aspect                   // exclude from every matching aspect
@no_aspect("AspectName")     // exclude from one named aspect only
```

The aspect name in `@no_aspect("Name")` is a string literal matching the aspect's declared identifier. Multiple calls with different names exclude from multiple specific aspects.

### 14.6 Compiler errors

| Code | Meaning |
|------|---------|
| A0007 | Two aspects' `matches:` overlap on a target with no explicit ordering constraint |
| A0008 | Cycle in `wraps:`/`inside:` ordering graph |
| A0009 | Aspect defines neither `around` advice nor any contract clause |
| A0013 | `wraps:`/`inside:` references an aspect not declared in the package |
| A0042 | `@inline_template` aspect body references `args.<field>` that does not match any parameter of the matched function |
| A0043 | `call.<field>` references an ambient field the weaver does not recognise (recognised: `shortName`, `qualifiedName`, `modulePath`, `sourceLocation`, `caller`, `annotations`, `aspect`) |
| A0044 | `config.<field>` references an aspect `config { }` field that has no default and a type the environment cannot give (`docs/26 §8`) — add a default or remove the reference |

A0007, A0008, A0009, and A0013 are specified but not yet emitted by the current compiler. Aspects without an `around` body are silently skipped by the weaver; unresolved `wraps:`/`inside:` names are silently ignored. These checks are planned for a follow-up milestone.

A0042 and A0043 are emitted by the self-hosted weaver at weave time
(`lyric-compiler/lyric/weaver/weaver.l`). The L006 lint warning
(`@inline_template has no effect`) was removed when weave-time
`args.<field>` rewriting landed — A0042 supersedes its purpose.
Diagnostic codes A0027 through A0041 are reserved for in-flight
aspect work and not yet emitted; the jump from A0026 to A0042
preserves the allocated A0040 (`call is not in scope inside
requires:`) and A0041 (template-imports diagnostic referenced in
`docs/27-aspect-libraries.md` §6.2.1).

**Aspect configuration (`docs/26 §8`, D1695).** A field of an aspect's `config { }` whose type a `config` block takes (`Bool`, `Int`, `Long`, `Float`, `Double`, `String`, or a range of the numeric ones) and whose default, if any, is a literal, is read from `LYRIC_ASPECT_<NAME>_<FIELD>` once, as a `config` block field is: the default applies when the variable is unset, a field with no default is required, and an unparsable or out-of-range value stops startup with exit 78 (`G0003`, `G0004`). `<NAME>` is the aspect's name, upper-cased. A field of another type keeps the value the aspect writes.

### 14.7 Bootstrap limitations (current milestone)

The following are specified but not yet fully woven:

- The `call` ambient value's
  compile-time-known fields (`shortName`, `qualifiedName`,
  `modulePath`, `sourceLocation`, `annotations`, `aspect`) are
  wired and rewritten by the weaver as `__lyric_call_<name>`
  locals. Concrete shapes: `shortName`, `qualifiedName`,
  `modulePath`, `aspect` are `String`; `sourceLocation` is
  `String` of the form `"<packagePath>:<line>"` (or
  `"<unknown>:<line>"` when the package path is empty);
  `annotations` is `slice[String]` carrying the matched
  function's annotation short-names. The runtime field
  `call.elapsed` (`Option[Int]`, milliseconds) is wired (#1298 /
  D100): the weaver captures `Std.Time.monotonicNanos()` around
  each `proceed(args)` call and auto-injects `import Std.Time`
  (deduplicated) into the woven file; the value is `Some(ms)`
  after `proceed` returns and `None` before / when the body never
  calls `proceed`.
- `call.caller` (`Option[Std.SourceLoc.SourceLoc]`, docs/26 §4.3, D1720) is
  the position of the direct call that entered the function (the file's name
  without its directory, line and column), and `None` when it was reached
  through a function value or an interface, from host code, as an entry point,
  or, for a generic or dot-named function of a compiled library, at all.
- `pub aspect` templates and consumer-side instantiation
  (`aspect X from Pkg.Y`) — parsed by the compiler but the weaver
  does not act on them.

`config {}` blocks and `@inline_template` `args.<field>` rewriting
are now fully woven by the self-hosted weaver (todo/06 #683 / #681).

A `config { }` field, in a module-scope config block or an aspect, may be a
range of `Int`, `Long`, `Float` or `Double` (`port: Int range 1 ..= 65535 =
8080`; also `lo ..< hi`, `lo ..` and `..= hi`) with numeric-literal bounds
(`G0009` otherwise, and for an empty range). A default outside the range is
`G0010`, and so is a `from`-instance aspect value outside the template field's
range. A module-scope block's env value outside the range, including `NaN`,
stops startup with exit code 78 (`G0004`) on dotnet and the JVM
(`docs/25-config-blocks.md` §3, D-progress-995, #7229).

A module-scope block's field may name an alias of one of these types, a range
alias included (`alias Level = Int range 1 ..= 9`), also through another
package's `pub alias`: the field is the aliased type, with the alias's range
(D1679). A field that writes its own range over a range alias is `G0009`.

A `config { }` block is initialised once, on its first access. Its initialiser
reads, per field, the config-override store (`Std.ConfigOverride`:
`AppDomain.GetData` on dotnet, `System.getProperty` on the JVM, keyed by
`LYRIC_CONFIG_<PKG>_<BLOCK>_<FIELD>`) before the environment and before the
default, so a value registered with `setConfigOverride` ahead of the block's
first access reaches the field without entering the process environment; an
empty override is no override, and a value registered after the first access is
not seen (`docs/25-config-blocks.md` §6.0, D230, #7181). `--target native`
reads every config field before `main` runs (#7435), so `Std.ConfigOverride`
reports `Unsupported` there.

---

## 15. Plugins

A plugin is separately built code that an application loads at run time
without reflection (docs/69, D204, D207). The application declares typed
**plugin points** (the host calls the plugin) and **capabilities** (the plugin
calls the host); a plugin is a record that implements points and holds clients
for the capabilities it needs. The compiler pass `Lyric.PluginExpand` turns
the declarations into ordinary Lyric (codecs, clients, servers, the plugin's
`main`) before type checking, on every target, so no backend knows about
plugins. A plugin runs in its own process and talks to the host over JSON-RPC
on its stdin and stdout, or, when the host's grant policy marks it trusted, in
the host's own process with direct calls (§15.7); the runtime on both sides is
`Std.Plugin`.

There are no plugin keywords: every declaration is an existing item with an
annotation.

### 15.1 Declarations

An **API package** declares the points, capabilities and the boundary types
they carry. Host and plugin both depend on it.

```lyric
pub exposed record StoreGrant {
  prefixes: List[String]
}

@capability(grant = StoreGrant)
pub interface Store {
  func load(title: in String): Result[Note, String]
    requires: grantAllows(grant.prefixes, title)
}

@capability
pub interface Log {
  func log(level: in Level, line: in String): Result[Unit, String]
}

pub record NotesContributions {
  commands: List[String]
}

@plugin_point(version = "1.0", contributions = NotesContributions, allows(Store, Log))
pub interface NoteTool {
  func summarize(note: in Note): Result[String, Level]
  func fetch(title: in String): Result[Change, String]
}
```

| Annotation | On | Arguments |
|---|---|---|
| `@capability` | `pub interface C` | `grant = G` (optional): the record the host grants, describing how much of the capability the plugin may use |
| `@plugin_point` | `pub interface P` | `version = "major.minor"` (required), `contributions = K` (optional): static data each plugin declares for the point, `allows(C, ...)`: the capabilities a plugin of this point may request |
| `@protocol_point` | `pub interface L {}` (no members) | `protocol = "<name>/<version>"` (required), `version = "major.minor"` (default `"1.0"`), `contributions`, `allows` |
| `@plugin_handle` | `pub type H = Long` | none: `H` crosses the boundary as a number, an opaque reference into the host |
| `@plugin` | `pub record R` | `id = "<publisher>.<name>"`, `version = "major.minor.patch"` with an optional `-` or `+` suffix, `publisher = "..."`, `implements(P, ...)` |
| `@plugin_contributions(P)` | a function with no parameters | returns `P`'s contributions type |
| `@plugin_request(C)` | a function with no parameters | returns `C`'s grant type: the grant the plugin asks for |

`contributions =` and `grant =` take a bare type name.

**Methods.** Every point and capability method returns `Result[T, E]`, takes
only `in` parameters and is not generic (`K0004`). It may be `async` or not;
the wire is asynchronous either way.

**Grant guards.** A capability method's `requires:` clause that names `grant`
is a guard. It may use `grant`, the method's parameters and function calls
(`K0007`). The pass removes it from the interface and checks it in the
generated host-side server before the host's implementation runs; a failed
guard answers the plugin with `Denied` (`-32040`). A `requires:` clause that
does not name `grant` stays an ordinary contract.

**Protocol points.** A `@protocol_point` has no Lyric methods (`K0011`): the
plugin speaks an existing protocol such as LSP over its stdin and stdout. The
host runs it in a supervised `ProtocolSession` (§15.6) and routes the
protocol's own requests through capabilities with `<C>As`. A protocol plugin
implements its protocol point only; a manifest that pairs it with another
point does not load (`ManifestInvalid`).

### 15.2 Plugins

A plugin is a `pub record` with `@plugin` and an `impl` for each point it
lists in `implements(...)`:

```lyric
@plugin(id = "lyric.test.notes", version = "1.2.0", publisher = "lyric", implements(NoteTool))
pub record NotesPlugin {
  store: StoreClient            // requests Store
  log: Option[LogClient]        // requests Log optionally
  var calls: Int = 0            // plugin state: needs a default
}

impl NoteTool for NotesPlugin {
  func summarize(note: in Note): Result[String, Level] { ... }
  func fetch(title: in String): Result[Change, String] {
    match store.load(title) {
      case Ok(n) -> Ok(value = Change.Added(note = n))
      case Err(CallError.App(e)) -> Err(error = "app: " + e)
      case Err(CallError.Boundary(b)) -> Err(error = "boundary: " + boundaryErrorMessage(b))
    }
  }
}

@plugin_contributions(NoteTool)
func notesContributions(): NotesContributions { ... }

@plugin_request(Store)
func storeRequest(): StoreGrant { ... }
```

- A field of type `<C>Client` requests capability `C`; a field of type
  `Option[<C>Client]` requests it optionally (`None` when the host does not
  grant it). Every other field needs a default (`K0010`).
- Each requested capability must be allowed by one of the plugin's points
  (`K0003`).
- A point that declares contributions needs exactly one
  `@plugin_contributions(P)` function, and a requested capability with a
  grant type needs exactly one `@plugin_request(C)` function (`K0009`).
- The package must not declare `main`, and declares at most one `@plugin`
  record (`K0012`): the plugin's entry point is generated.
- Placeholders such as `"${workspace}"` in a requested grant are not
  interpreted by the compiler; the host's grant policy gives them meaning.

### 15.3 Boundary types

A value crosses the boundary as JSON (D207 Decision 4):

| Lyric | JSON |
|---|---|
| `Bool` | `true` / `false` |
| `Byte`, `Int`, `Long`, `UInt`, `ULong` | number |
| `Float`, `Double` | number |
| `Char` | one-character string |
| `String` | string |
| `Unit` | `null` |
| `Option[T]` | `null` or the `T` encoding |
| `Result[T, E]` | `{"ok": T}` or `{"err": E}` |
| `List[T]`, `slice[T]` (`T` not `Byte`) | array |
| `List[Byte]`, `slice[Byte]` | base64 string |
| `Map[String, T]` | object |
| tuple | array |
| record, exposed record | object keyed by field name |
| union | `{"case": "<Case>", "<field>": ...}` |
| enum | the case name |
| `@plugin_handle` type | number |
| `Std.JsonValue.JsonValue` | itself |

Decoders reject a missing required member (an absent `Option` member decodes
as `None`), an unknown union case or enum name, and a wrong JSON kind; they
ignore unknown members, so a minor version may add optional fields.

Anything else is `K0001`: `Option[Option[T]]`, `Option[Unit]` and
`Option[JsonValue]` (`None` and `Some` would be indistinguishable), a `Map`
with non-`String` keys, other generic types, generic records, unions and
aliases, a union case with positional fields, a distinct type without
`@plugin_handle`, range types, fixed-size arrays, functions, interfaces,
opaque and protected types, `out`/`inout` parameters, and `Std` types other
than `JsonValue`. A boundary type must be declared in a package compiled
through this pass: the generated encoder for a type from another package calls
that package's `pluginEncode<T>`, so the type must be used at a boundary in
its own package.

### 15.4 Generated items

In an API package, for each record, exposed record, union, enum and handle a
boundary declaration reaches:

- `pub func pluginEncode<T>(v: in T): JsonValue` and
  `pub func pluginDecode<T>(j: in JsonValue): Result[T, String]`.

For each `@capability C` (`<c>` is the name with its first letter
lower-cased):

| Item | Side |
|---|---|
| `pub record <C>Client { conn: PluginConnection }`, one method per `C` method returning `Result[T, CallError[E]]` | plugin |
| `pub record <C>Server { target: C }` with `impl CapabilityProvider` (decodes the grant, checks the guards, calls `target`) | host |
| `pub func <c>Provider(target: in C): CapabilityProvider` | host |
| `pub func <c>CapabilityInfo(): CapabilityInfo` | both |
| `pub record <C>As { host: PluginHost, pluginId: String }`, one method per `C` method returning `Result[T, CallError[E]]`: the capability called on behalf of plugin `pluginId`, with its grant, revocations and guards (through `callCapabilityAs`) | host |

For each `@plugin_point P` (and `@protocol_point P` for the info and
contributions items):

| Item | Side |
|---|---|
| `pub record <P>Remote { conn: PluginConnection }`, one method per `P` method returning `Result[T, CallError[E]]` | host |
| `pub func <p>Remotes(host: in PluginHost): List[<P>Remote]`: one per catalogued plugin implementing `P`, started on its first call | host |
| `pub record <P>Contribution { pluginId: String, value: K }`, `pub func <p>Contributions(host: in PluginHost): List[<P>Contribution]` and `pub func <p>ContributionIssues(host: in PluginHost): List[PluginLoadIssue]` (K0101; when `P` declares contributions) | host |
| `pub func <p>PointInfo(): PluginPointInfo` | host |
| `pub func open<P>Session(host: in PluginHost, pluginId: in String): Result[ProtocolSession, BoundaryError]` (protocol points only) | host |
| `pub func pluginDispatch<P>(target: in P, method: in String, params: in Option[JsonValue]): Result[JsonValue, RpcError]` | plugin |

In a package with a `@plugin` record `R`: a `record <R>Server` with
`impl PluginServer` (builds the manifest, constructs `R` with a client per
granted capability, routes calls to `pluginDispatch<P>`),
`func main(): Int = runPlugin(<R>Server())`, and the trusted-mode entry points
(§15.7) `pub func lyricPluginServerV1(): PluginServer` (a fresh `<R>Server`)
and `pub func lyricPluginEntryV1(): Unit` (hands one to the host loading the
plugin in process, through `Std.PluginTrustedHost.offerTrustedPluginServer`,
which the pass imports too).

**In a component build** (`--target native --triple wasm32-wasi --shape
component`, docs/69 §9.3) the pass generates for the plugin side instead, and
the native bridge runs it before the component shims. A package with a
`@plugin` record `R` gets, in place of `<R>Server` and `main`, the exports
`pub func pluginDescribe(): String` (the manifest without payloads),
`pub func pluginAttach(grants: in String): Result[Unit, String]` (the
`plugin/hello` grant array; constructs `R` with its clients, `Err` for a
missing required capability or malformed grants; a point method called first
traps), `pub func pluginMethods(): List[String]`, and one
`pub func <pt><M>(params): Result[T, E]` per implemented method `m` of each
point `Pt` (`noteToolSummarize`), which calls `m` on the attached `R`. Each
method `n` of each capability `C` of package `A` the record requests becomes
`@wasmImport("<A>.<C>") extern func __pluginImport_<C>_<n>(params):
Result[T, <C>CallErrorWire] = "<n>"`, an import from the WIT interface
`lyric:<p>/<a>-<c>`; `<C>CallErrorWire` is the generated union `App(error: E)`
(`App` when `E` is `Unit`), `Denied(reason)`, `NotGranted(capability)`,
`Revoked(capability)`, `Unsupported(method)`, `ContractViolated(detail)`,
`Timeout(timeoutMs: Int)`, `Crashed(detail)`, `Protocol(detail)`, `Stale`, in
that order (a method whose error type differs from the first method's gets
`<C><N>CallErrorWire`). The API package's `<C>Client` holds an
`__<C>Calls` interface that the plugin package implements over the imports,
mapping the union to `CallError[E]`, so plugin source is the same in both
modes. The API package's generated functions are `internal` rather than `pub`
(the component shape exports every `pub func`), and the host-side items are
not generated. A `@plugin_handle` type crosses as the WIT `u64` and
`Map[String, T]` as `list<tuple<string, t>>`; a name that does not survive the
WIT round trip is `K0013`, a type a component cannot carry `K0014` (§15.10).

The pass adds `import Std.Core`, `Std.Collections`, `Std.JsonValue`,
`Std.JsonRpc` and `Std.Plugin` (deduplicated) to a file it generates code
for. A plugin method that matches on `CallError` or calls
`boundaryErrorMessage` must import `Std.Plugin` itself.

`CallError[E]` is `App(error: E)`, the method's own error, or
`Boundary(error: BoundaryError)`, a failure of the boundary itself:
`Denied(reason)`, `NotGranted(capability)`, `Stale`, `Unsupported(method)`,
`Revoked(capability)`, `ContractViolated(detail)`, `Timeout(timeoutMs)`,
`Crashed(detail)` or `Protocol(detail)`.

### 15.5 Wire protocol

Version 1, JSON-RPC 2.0 with one message per line on the plugin's stdin and
stdout; stderr is the plugin's log.

- **Manifest probe.** Run with the single argument `--lyric-plugin-manifest`,
  a plugin prints its manifest as one JSON document and exits 0.
  `lyric plugin pack` uses this; a host reads `plugin.json` instead.
- **Handshake.** The host's first request is `plugin/hello` with
  `{"protocol": 1, "points": {"<Pkg>.<P>": "<major>.<minor>"}, "grants":
  [{"capability": "<Pkg>.<C>", "grant": <grant or null>}]}`. The plugin
  answers with its id and, per point, its version and the methods it
  implements; a call to a method it does not list is `Unsupported`. A plugin
  missing a required grant answers `NotGranted`.
- **Calls.** Point calls are `<Pkg>.<P>/<method>` (host to plugin);
  capability calls are `cap/<Pkg>.<C>/<method>` (plugin to host, served while
  the host waits for the point call). Params are an object keyed by parameter
  name; the result is `{"ok": ...}` or `{"err": ...}`.
- **Boundary errors** are JSON-RPC errors:

| Code | `BoundaryError` |
|---|---|
| `-32001` | `Timeout` (the call timeout passed) |
| `-32040` | `Denied` (a guard failed, or the capability is not granted) |
| `-32041` | `NotGranted` |
| `-32042` | `Stale` (a stale handle) |
| `-32043` | `Unsupported` (the method is not implemented) |
| `-32044` | `Revoked` |
| `-32045` | `ContractViolated` |
| `-32046` | `Protocol` (malformed params or result) |

- **Cancellation** is `$/cancelRequest` with `{"id": <request id>}`;
  **shutdown** is the notification `plugin/shutdown`, after which the host
  closes stdin and kills the process once the grace period passes.

### 15.6 Hosting: `Std.Plugin`

A host builds a `PluginHost` from the points it offers, a `CapabilityProvider`
for each capability it serves, a `GrantPolicy` and the publisher keys it
trusts, then loads plugin directories:

```lyric
val host = newPluginHost(
  PluginHostConfig(
    points = [noteToolPointInfo()],
    providers = providers,          // storeProvider(store), logProvider(log)
    policy = NotesPolicy(),         // or GrantAllRequested()
    trust = Some(value = trustKeys(keys))   // TrustedKey(publisher, publicKey) list, Std.PluginSign
  )
)
val issues = discoverPlugins(host, ["plugins"])
for r in noteToolRemotes(host) {
  match r.summarize(note) { ... }
}
stopAllPlugins(host)
```

`discoverPlugins` verifies each directory's `plugin.sig` before reading its
manifest (D248, §15.8 `sign`): the key it names must be one of
`TrustPolicy.keys` and not in `revokedKeyIds`, the signature must verify,
the files must match the signed listing, and `plugin.json`'s id, version and
publisher must match the signature and the publisher the key is trusted for
(one key may be listed for several publishers). A failure is a
`PluginLoadIssue` with load code `K0105` (unsigned, or `plugin.sig`
unreadable), `K0106` (untrusted key), `K0107` (bad signature), `K0108`
(changed, added or removed files), `K0109` (id, version or publisher) or
`K0110` (revoked key). A host without `trust` trusts no keys and so loads no
discovered plugin. `trustKeysAllowingUnsigned(keys)` (or `allowUnsigned =
true`) also loads a directory with no `plugin.sig` at all, for development:
such a plugin has no signer and never runs in the host's process, and a
damaged signature is still refused. A verified plugin's
`PluginManifest.signer` holds its publisher and key id for the
`GrantPolicy`; it is never read from `plugin.json`. `registerPlugin` does not
look for a signature: its caller vouches for the plugin.

`Std.PluginCatalogue` follows per-application catalogues (D248, D265):
`updateCatalogue(CatalogueSource(location, pinnedKey), stateDir)` fetches and
verifies one (`K0120`-`K0122`, `CatalogueError`), `loadFollowedCatalogue`
returns the last verified copy offline with `stale` set once it has expired,
`catalogueTrust(pinned, followed, allowUnsigned)` builds the `TrustPolicy`,
and `installPlugin(followed, id, version, dir)` downloads, checks (`K0123`),
extracts and verifies a plugin. `Std.Zip` is the zip and DEFLATE layer it uses.

`PluginHostConfig` also takes `callTimeoutMs` (60000), `startTimeoutMs`
(10000), `maxRestarts` (3), `restartBackoffMs` (250), `maxRestartBackoffMs`
(10000), `shutdownGraceMs` (2000), `preferWasm` (true),
`wasmMaxMemoryBytes` (256 MiB), `trustedLoader` (`None`; see §15.7) and
`componentRuntime` (`None`), the in-process runtime for component payloads
(§15.7). `Std.PluginWasm` provides it: `inProcessWasmRuntime()` embeds wasmtime, `hasInProcessWasm()` reports
whether the embedding can run in this process, and
`inProcessWasmUnavailableReason()` says why not. `Std.Plugin` does not import
`Std.PluginWasm`, so a host opts in:

```lyric
import Std.PluginWasm

val host = newPluginHost(
  PluginHostConfig(
    points = [noteToolPointInfo()],
    providers = providers,
    policy = NotesPolicy(),
    componentRuntime = Some(value = inProcessWasmRuntime())
  )
)
```

Loading reads each `<dir>/<id>-<version>/plugin.json`, matches the plugin's
points (a different major version is `K0103`, and the same version with another interface hash `K0104`), asks the policy for grants,
and checks each grant against the request: a list-valued grant field must be a
subset of the requested list and any other field must equal the request (a
wider grant is `K0102`). A plugin that cannot be loaded is a
`PluginLoadIssue`; `pluginLoadIssueMessage` renders it. Nothing starts until
the first call: the host then spawns the chosen payload and sends
`plugin/hello`. A crashed plugin is restarted on the next call after an
exponential backoff, up to `maxRestarts` times; after that every call is
`Crashed`. `stopPlugin`, `stopAllPlugins` and `revokeCapability` control
running plugins.

A protocol plugin runs in a `ProtocolSession`, opened with
`openProtocolSession(host, pointId, pluginId)` (or the generated
`open<P>Session`). `protocolProcess(session)` returns the running
`PipedProcess`; when the process has exited it counts a crash and starts a new
one after the same backoff, up to `maxRestarts`, and increments
`session.generation`, so a client that sees the generation change repeats its
protocol's handshake. `closeProtocolSession` stops the process (close stdin,
wait `shutdownGraceMs`, kill) without counting a crash, as `stopPlugin` does.
There is no `plugin/hello` on a protocol channel; the grants decided at
registration apply to requests the host routes with
`callCapabilityAs(host, pluginId, "<Pkg>.<C>/<method>", params)` or the typed
`<C>As`, with the same grant, revocation and guard checks as a plugin's own
`cap/...` call. A second session on a running plugin, or `callPlugin` on a
protocol point, is `Protocol`. `openProtocolPlugin` remains as the
unsupervised form: it returns a process the caller owns, which nothing
restarts.

The lower-level API (`connectionsFor`, `contributionsFor`, `callPlugin`,
`registerPlugin`, `parsePluginManifest`, `readPluginManifest`,
`pluginManifestToJson`, `addPluginPayload`, `selectPluginPayload`,
`pluginLaunchCommand`, `findWasmtime`) is what the generated code and the
compiler's own generator host use. A `PluginHost` is synchronous and not safe
to use from several threads at once. On the plugin side, `runPlugin` and
`callHost` are what the generated `main` and clients call. `Std.Plugin` is
`@experimental`.

### 15.7 Hosting modes and artifacts

A plugin artifact is a directory, `<id>-<version>/`, holding `plugin.json`
(`"schema": 1`, `id`, `version`, `publisher`, `points`, `capabilities`,
`payloads`) and the payload files. A payload is one of:

| Payload | Runs as |
|---|---|
| `{"mode": "process", "runtime": "dotnet", ...}` | `dotnet exec <dll>` |
| `{"mode": "process", "runtime": "jvm", ...}` | `java -jar <jar>` (`$JAVA_HOME/bin/java` when set) |
| `{"mode": "process", "os": ..., "arch": ..., ...}` | the native executable, on a matching host |
| `{"mode": "wasm", "module": "<file>.wasm"}` | `wasmtime run -W max-memory-size=<bytes> <module>` |
| `{"mode": "component", "component": "<file>.wasm"}` | a WIT-typed component (`--shape component`), instantiated in the host's process by its `componentRuntime`; `pluginLaunchCommand` refuses it |

**Process mode** runs every target's payload, and a host on any target runs a
plugin built for any other. **Wasm mode** runs a plugin built with
`--target native --triple wasm32-wasi` under `wasmtime` (found at
`$LYRIC_WASMTIME`, else on `PATH`) with no directories, environment or
network, so its only way to reach anything is a capability call; it speaks the
same protocol. A host with `preferWasm` chooses a wasm payload whenever the
plugin has one and `wasmtime` is available. Process mode applies no operating
system restrictions: a process payload is arbitrary code running with the
host's user and privileges, and the grant policy and guards limit only what it
does through capability calls, not what it does directly. Wasm mode is the
isolation for untrusted code; it caps memory, and a call's CPU time is bounded
only by the call timeout (a plugin that ignores the cancellation keeps running
until the host stops it, #8465). Signing and a plugin registry are not part of
v1 (D207).

**Trusted mode** (docs/69 §10, D231) loads a plugin into the host's own
process. It needs both a host that holds a loader,
`PluginHostConfig(..., trustedLoader = Some(value = trustedPluginLoader()))`
with `import Std.Plugin.Trusted`, and a grant policy that answers
`GrantDecision(..., trusted = true)` for the plugin; it is never chosen
otherwise. The plugin must ship a trusted payload for the host:

| Payload | Loaded by |
|---|---|
| `{"mode": "trusted", "runtime": "dotnet", "library": "<file>.dll"}` | a dotnet host, into its own non-collectible `AssemblyLoadContext` |
| `{"mode": "trusted", "runtime": "jvm", "library": "<file>.jar"}` | a JVM host, with a `URLClassLoader` whose parent is the host's |
| `{"mode": "trusted", "os": ..., "arch": ..., "library": "<lib>.so"}` | a native host on that os and arch (`.dylib` on macOS) |

The dotnet and JVM trusted payloads are the process payloads' own files. A
native one is built with `lyric build --target native --shape plugin`, a
shared library without its own runtime: its `lyric_rt` references bind to the
host executable, which a native build that reaches the loader links with its
whole runtime exported. The library exports `lyric_plugin_entry_v1` and
`lyric_plugin_abi_v1`, a fingerprint of the Lyric release and of the
`Std.Core`, `Std.JsonValue`, `Std.JsonRpc` and `Std.Plugin` sources, which
must equal the host's. `--shape plugin` is `N0027` for a target other than
Linux or macOS and `N0028` for a package without a `@plugin` record. The
plugin keeps its generated server, clients, grants and the host's guards:
a point call is a direct call of its dispatcher with the same params and
`{"ok"}`/`{"err"}` objects process mode sends, and its capability calls reach
the host's grant checks, revocations, guards and providers through
`HostLink`. A plugin the policy does not trust, a host without a loader, a
host whose loader cannot load code (`unavailableReason()`: Native AOT, a
GraalVM native image, Windows or wasm32 native) and a protocol plugin all run
the plugin from its process or wasm payload in the usual order; a plugin with
only a trusted payload is then `NoUsablePayload`. A chosen trusted payload
that cannot be loaded is the load issue `TrustedLoadFailed`. A trusted plugin
has no isolation: a crash, a hang or (on native, which has no unwinding) any
panic stops the host; on dotnet and the JVM a panic inside a call fails it
with `ContractViolated`. There are no restarts and no call timeout.
`stopPlugin` drops the plugin's server, and the next call attaches a fresh
one; nothing is ever unloaded. A trusted JVM plugin's own packages must not
share names with the host's (the class loader delegates to the host first,
so such a plugin is refused at load).

**Component mode** runs a component payload inside the host's process on
dotnet, JVM and native hosts, when the host's `componentRuntime` is available
(`hasInProcessWasm()`); a host without one skips component payloads and
chooses among the others as above, and with one it chooses a component payload
just ahead of a wasm payload in both places a wasm payload can be chosen
(first when `preferWasm`, last otherwise). The runtime (`lyric-rt/src/lyric_wasmhost.c` over the
wasmtime 49 C API) gives each plugin its own store and a WASI p2 context with
no directories, environment, arguments or network, inheriting only stderr. A
plugin's first call instantiates it, passes its grants to its
`plugin-attach` export (a refusal is final, `Protocol`) and reads its methods
from `plugin-methods`; a point call `<Pkg>.<P>/<m>` calls the export
`<p>-<m>` (the WIT name of `<pLower><M>`) with the arguments taken from the
params object by parameter name. Its capability imports are served exactly as
a process plugin's `cap/...` requests: the plugin's grants, revocations and
`requires:` guards apply, and the answer is the import's
`result<T, call-error-wire>`. Values cross in the JSON encoding of §15.5,
converted to and from component values by the runtime; the generated
`plugin-type-hints` export supplies what the WIT types do not carry (a union
case's field name, and which `list<tuple<string, T>>` is a `Map`). Map key
order does not cross the boundary. A trap is `Crashed`
and the next call re-instantiates the plugin, with process mode's backoff and
`maxRestarts`; a call that runs past `callTimeoutMs` is stopped where it is by
epoch interruption and returns `Timeout`, and the next call re-instantiates
without counting a crash, so a component plugin's CPU is bounded by the
call timeout even when it never yields (#8465 remains for process and wasm
mode); linear memory is capped at `wasmMaxMemoryBytes`. On dotnet and the JVM
the runtime is the shared library `liblyric_wasmhost` (`make -C lyric-rt
wasmhost`), loaded from `$LYRIC_WASMHOST_LIB` or found by the runtime's own
search (next to the program or `Lyric.Stdlib.dll` on .NET, the loader path on
both); a native host links it from `lyric_rt.a`. Either way it loads
libwasmtime at run time from `$LYRIC_WASMTIME_LIB`, next to itself, or the
loader path, so a host links no wasmtime and `hasInProcessWasm()` is false
where it is missing. The runtime is not available on Windows hosts yet (#8542).

### 15.8 `lyric plugin`

```
lyric plugin pack   [--manifest <lyric.toml>] [--targets dotnet,jvm,native,wasm,component] [--trusted]
                    [--sign-key <secret-key-file>] [--zip] [-o <dir>]
lyric plugin check  <dir> [--api <dir|file.l|lyric.toml>]
lyric plugin sdk    --api <dir|file.l|lyric.toml> --lang csharp|java|typescript -o <dir>
lyric plugin keygen -o <base>
lyric plugin sign   <dir> [--key <secret-key-file>]
lyric plugin verify <dir|zip> --key <public-key-file>... [--publisher <name>]
lyric plugin verify <dir|zip> --catalogue <dir|url> --catalogue-key <public-key-file>
lyric plugin catalogue init|publisher|remove-key|revoke-key|add|yank|sign <dir> ...
lyric plugin install <id>[@<version>] --catalogue <dir|url> --catalogue-key <public-key-file> --into <dir> [--state <dir>]
```

- **`pack`** builds the plugin project (the nearest `lyric.toml`, or
  `--manifest`) for each target in `--targets` (default `dotnet`), runs every
  payload with `--lyric-plugin-manifest`, requires the manifests to agree, and
  writes `<dir>/<id>-<version>/` with `plugin.json` and the payloads. `<dir>`
  defaults to `bin/plugin` beside the manifest. Each target needs its
  toolchain: the .NET SDK, a JDK 21 or later (any distribution, with or without `jmods/`; Java 25 LTS is the one CI runs, D1013, D1021), `clang` for native, and the
  wasi-sdk (`WASI_SDK_PATH`) plus `wasmtime` for wasm and component (which
  also needs `wasm-tools` and the preview1 reactor adapter, §13.1 `--shape
  component`). A `component`
  payload is built with `--shape component` into `component/<name>.wasm` (its
  `.wit` beside it), and its manifest is read by calling its `plugin-describe`
  export with `wasmtime run --invoke`, its imports (WASI and the capabilities)
  linked as traps, so its contributions and request functions must not do I/O.
  A project with `[maven]`
  dependencies cannot be packed for `jvm`, since a `java -jar` payload cannot
  load them. `--trusted` also lists trusted payloads (§15.7): the dotnet and
  jvm payloads themselves, and for `native` a `--shape plugin` library built
  as `native/lib<name>.so` (`.dylib` on macOS; Linux and macOS only).
  `--sign-key` signs the written artifact as `sign` does; the key is read
  before anything is built. `--zip` also writes `<dir>/<id>-<version>.zip`,
  the transfer form catalogues serve (D248 Decision 9): every listed file
  and `plugin.sig` under `<id>-<version>/`, the native payload marked
  executable, written deterministically.
- **`check`** validates an artifact directory (schema, required fields,
  version spellings, payload forms including the trusted ones and their file
  suffixes, payload files present) and, when the directory has a
  `plugin.sig`, its structure, the listing rules and that the signed listing
  matches the files (no key is needed), and prints each
  problem as `<path>: <location>: <message>`.
- **`keygen`** writes an Ed25519 publisher key (D248): `<base>.key` holds
  `lyric-ed25519-secret:<base64 of the 32-byte seed>` and is made readable by
  its owner only (mode 0600), and `<base>.pub` holds
  `lyric-ed25519:<base64 of the 32-byte public key>`. It refuses to overwrite
  either file and prints the key id (the lowercase hex of the first 16 bytes
  of the SHA-256 of the public key).
- **`sign`** runs every `check` rule on the directory, then writes
  `plugin.sig`: the signature type, key id, the manifest's id and version, a
  SHA-256 of every regular file except `plugin.sig` itself, and an Ed25519
  signature over them. Listing paths are `/`-separated printable ASCII other
  than `\`, with no empty, `.` or `..` segment (D263); a symbolic link, any
  entry that is not a regular file or directory, or two paths differing only
  in case fail signing. Without `--key` the secret key's text is read from
  `LYRIC_PLUGIN_SIGNING_KEY`.
- **`verify`** checks `plugin.sig` as a host does at load: the key it names
  must be one of the `--key` public keys, the signature must verify, the files
  must match the signed listing, and `plugin.json`'s id and version must equal
  the signed ones. The keys are trusted for the manifest's publisher, or with
  `--publisher` only for that publisher, which the manifest must then name.
  A failure is printed with its load code: `K0105` (no or malformed
  `plugin.sig`), `K0106` (untrusted key), `K0107` (bad signature), `K0108`
  (files differ from the listing), `K0109` (id, version or publisher
  differs), `K0110` (revoked key). A `.zip` is extracted under the install
  rules first. With `--catalogue` and `--catalogue-key` the trusted keys are
  the catalogue's publishers, after the catalogue itself verifies, and its
  revocations apply.
- **`catalogue`** maintains a signed catalogue in a directory (D248, D265):
  `init <dir> --name <n> --key <secret>` creates and signs an empty one whose
  catalogue key is `--key`'s; `publisher <dir> <name> --key <public>` trusts a
  key for a publisher; `remove-key <dir> <key-id>` drops one; `revoke-key
  <dir> <key-id>` revokes one, so hosts refuse what it signed; `add <dir> <zip>
  [--url <url>]` verifies an artifact zip against the catalogue's publishers
  and lists it (copying it to `<dir>/artifacts/` unless `--url` is given);
  `yank <dir> <id> <version>` stops that version being installed; `sign <dir>
  --key <secret> [--rotate-to <secret>] [--expires-in <days>]` increments the
  serial, sets the expiry (default 90 days) and writes `catalogue.sig`, with
  `--rotate-to` making that key the catalogue key, signed by both. The editing
  commands remove `catalogue.sig` until `sign` runs.
- **`install`** follows the catalogue at `--catalogue` (a directory or an
  `http(s)` URL) with `--catalogue-key` pinned, keeping its state in
  `--state` (default `<into>/.lyric-catalogues`), then installs the plugin: the
  given version or the newest that is not yanked. Refusals carry their code:
  `K0120` (no signature by the current catalogue key, or a rotation not signed
  by the new key), `K0121` (expired), `K0122` (an older serial, or the same
  serial with other contents), `K0123` (the zip, its `plugin.sig` or its
  identity differs from the entry), or `K0105`-`K0110` for the artifact's own
  signature. The plugin lands in `<into>/<id>-<version>`, replacing other
  installed versions of it.
- **`sdk`** generates a plugin SDK in C#, Java or TypeScript from an API
  package: the boundary types and codecs, a process-mode server, capability
  clients, a manifest builder and a JSON Schema of the boundary. The
  TypeScript runtime parses integers exactly.

**Exit codes:** 0 = success (or a valid artifact, or a verified signature);
1 = bad arguments, a failed build or probe, a problem found, or a signature
that does not verify.

### 15.9 Source generators

Source generators (§2, `@generate(Pkg.Name)`; docs/40) are the first plugin
point. `Lyric.GeneratorSdk` is its API package: the point
`SourceGenerator` (version 3.0) with one method,
`generate(req: in GeneratorRequest): Result[GeneratorResponse, GeneratorError]`,
and the capability `ProjectRead` (`readText(path)`), granted as
`ProjectReadGrant { roots }` and guarded by `projectPathWithin`; the compiler
also resolves symbolic links and refuses a path that resolves outside a granted
root (`Denied`, -32040). A generator is
a `kind = "source-generator"` package with a `@plugin` record implementing
`SourceGenerator`:

```lyric
@plugin(id = "acme.describe", version = "0.1.0", publisher = "acme", implements(SourceGenerator))
pub record DescribePlugin {}

impl SourceGenerator for DescribePlugin {
  func generate(req: in GeneratorRequest): Result[GeneratorResponse, GeneratorError] {
    Ok(value = generateSource(req))
  }
}
```

The compiler is the host: it builds the generator for dotnet, probes its
manifest, runs it as a dotnet process payload and grants exactly the
capabilities it requests. One generator process serves every annotated type of
a build. `GeneratorError` refuses a request outright; problems with the
annotated type are diagnostics in the response (X0005).

### 15.10 Diagnostics

Compile-time, reported by `Lyric.PluginExpand`:

| Code | Meaning |
|---|---|
| `K0000` | Internal error: the pass generated code that does not parse (please report it) |
| `K0001` | A point, capability, grant, contributions or handle type mentions a type that cannot cross a boundary (§15.3), or a method has an `out`/`inout` parameter |
| `K0002` | `allows(...)` names an interface that is not a `@capability` |
| `K0003` | A plugin requests a capability that none of its points allows |
| `K0004` | A point or capability method does not return `Result[T, E]`, is generic, or the interface declares an associated type |
| `K0005` | A plugin annotation on the wrong item: `@plugin_point`/`@capability`/`@protocol_point` not on a `pub interface` (or more than one of them), `@plugin_handle` not on a `pub type H = Long` without a range, `@plugin` not on a non-generic `pub record` |
| `K0006` | A malformed annotation: a missing or badly formed `version` or `id`, an empty `protocol`, an unknown argument, an argument of the wrong form, or an annotation repeated on one item |
| `K0007` | A capability guard names something other than `grant`, the method's parameters and function calls, or names `grant` on a capability without a grant type |
| `K0008` | `implements(...)` names something that is not a plugin point, the record has no `impl` for a listed point, or it implements a point it does not list |
| `K0009` | A missing, duplicated or wrongly typed `@plugin_contributions` / `@plugin_request` function, or one in a package with no `@plugin` record |
| `K0010` | A plugin record field without a default that is not a capability client |
| `K0011` | A `@protocol_point` interface with members |
| `K0012` | A package with a `@plugin` record declares `main`, or declares two `@plugin` records |
| `K0013` | Component builds only: a name that crosses the component boundary (a record, field, union or enum case, parameter, method, point, capability or generated export) does not survive the WIT round trip, `camel(witName(n)) == n` (Pascal case for types and cases), as `customer_id`, `getURL` and `HTTPError` do not; or two names become one WIT name in one interface |
| `K0014` | Component builds only: a boundary type or plugin a component cannot carry: `UInt`, `ULong`, `Char`, `slice[T]`, `JsonValue`, a union case with more than one field, a record without fields, a recursive type or one nested more than 8 deep, a `Unit` parameter, field or tuple element, a point or capability whose source is not in the build, or a protocol point |

Load-time `PluginLoadIssue`s carry `K0102` (a grant wider than the request),
`K0103` (a point major-version mismatch), `K0104` (the same version, another interface hash), and `TrustedLoadFailed` (no
code) reports a trusted payload that could not be loaded in process; the generated
`<p>ContributionIssues(host)` returns one carrying `K0101` for each loaded
plugin whose contributions do not decode as the point's contributions type.

### 15.11 Limits

- A `ULong` above 2^63 crosses the boundary as a JSON floating-point number,
  so values that a `Double` cannot represent exactly lose precision.
- The SDK runtimes (C#, Java, TypeScript) accept `$/cancelRequest` but do not
  interrupt a call already running.
- `--target native` has no unwinding: a panic in a native plugin's method ends
  the plugin process (the host sees `Crashed` and may restart it), and a panic
  in a native host's capability provider ends the host, as does any panic in
  a trusted native plugin.
- Trusted mode offers no unloading (docs/69 Q-PLG-009) and loads only Lyric
  plugins; the C#, Java and TypeScript SDKs implement process mode.

---

## Index of TBD items

This document originally marked twelve points as requiring Phase 0
work. Their resolution status is now:

| # | Topic | §  | Status |
|---|---|----|--------|
| 1 | Record-vs-class lowering heuristic | 2.4 | Resolved — `09-msil-emission.md` §5 |
| 2 | Opaque type metadata sealing | 2.8 | Resolved — `09-msil-emission.md` §7.2 |
| 3 | Projection cycle handling syntax | 2.9 | Resolved — `03-decision-log.md` D026 |
| 4 | Exhaustive list of generic constraint markers | 2.11 | Resolved — `03-decision-log.md` D034 |
| 5 | Async + `out`/`inout` parameter interaction | 5.2 | Resolved — `09-msil-emission.md` §11.4 |
| 6 | `?` in non-error-returning functions | 4.5 | Resolved — `03-decision-log.md` D027 |
| 7 | `var` capture across async boundaries | 5.4 | Resolved — `09-msil-emission.md` §11.5 |
| 8 | `func` exclusivity in protected types | 7.4 | Resolved — `09-msil-emission.md` §17.4 |
| 9 | Protected type lowering | 7.4 | Resolved — `09-msil-emission.md` §17.1–17.3 |
| 10 | Task vs ValueTask selection | 7.1 | Resolved — `09-msil-emission.md` §14.2 |
| 11 | Standard library API surface | 12 | Partially resolved — Std.Time / Json / Http / Math / Random / Testing / Iter / Collections shipped (D-progress-027..072); v1.0-frozen surface is future work |
| 12 | Package registry | 13.8 | Resolved — NuGet piggyback (D-progress-030) + embedded package interface (D-progress-031, format replaced by docs/70) + `lyric.toml` + `lyric publish` / `lyric restore` (D-progress-077) |

No Phase 0 design questions remain open.  Q012 resolved during
the Tier-3 package-ecosystem work; Q011 ships incrementally and
freezes when the v1.0 surface is declared.
