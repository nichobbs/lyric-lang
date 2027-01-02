//! auto_ffi_self_test.l — executable regression test for self-hosted
//! metadata-based auto-FFI resolution (epic #1622, Phase 3c).
//!
//! `extern type T = "Foo.Bar"` makes `T.method(args)` resolve to a real
//! BCL static method.  The self-hosted MSIL emitter resolves the overload
//! from .NET reference-assembly metadata (Msil.MetadataReader) and emits the
//! real MemberRef — replacing the legacy `(object...) : void` guess.  This
//! file is run by the native `lyric test` (issue #1611), which compiles the
//! synthesised program in-process through the self-hosted Msil.Bridge and
//! asserts every runtime value, so it exercises the metadata-resolution
//! codegen path end-to-end with no new F#.
//!
//!   lyric test lyric-compiler/lyric/auto_ffi_self_test.l
//!
//! Coverage is the exact-match static primitive case (the first cut of
//! Phase 3c): System.Math overloads on Int arguments.  Argument types whose
//! owning assembly is mis-hinted by `clrAssemblyForType`, numeric coercion,
//! and instance methods still fall back to `@externTarget` and are not
//! exercised here.
@test_module
package Lyric.AutoFfiSelfTest

import Std.Core
import Std.String as Str
import Std.Testing

extern type Math = "System.Math"

extern type Path = "System.IO.Path"

extern type Ts = "System.TimeSpan"

extern type SysDateTime = "System.DateTime"

extern type Typ = "System.Type"

extern type Obj = "System.Object"

extern type SByteT = "System.SByte"

extern type Int16T = "System.Int16"

extern type UInt16T = "System.UInt16"

extern type UInt32T = "System.UInt32"

extern type ByteT = "System.Byte"

extern type Conv = "System.Convert"

extern type NetCharT = "System.Char"

extern type Enc = "System.Text.Encoding"

extern type Layout = "System.Runtime.InteropServices.StructLayoutAttribute"

extern type LayoutKind = "System.Runtime.InteropServices.LayoutKind"

// Unquoted dotted path declarations
extern type UnquotedMath = System.Math

extern type UnquotedPath = System.IO.Path

extern type UnquotedObjectEnumerator = System.Text.Json.JsonElement.ObjectEnumerator

test "UnquotedMath and UnquotedPath resolve and compile correctly" {
  assertEqualInt(UnquotedMath.Max(20, 50), 50, "UnquotedMath.Max(20,50)")
  assertEqual(UnquotedPath.GetFileName("/tmp/unquoted.txt"), "unquoted.txt", "UnquotedPath.GetFileName")
}

test "Math.Max binds the int overload" {
  assertEqualInt(Math.Max(2, 5), 5, "Max(2,5)")
  assertEqualInt(Math.Max(10, 3), 10, "Max(10,3)")
}

test "Math.Min binds the int overload" {
  assertEqualInt(Math.Min(10, 3), 3, "Min(10,3)")
  assertEqualInt(Math.Min(2, 5), 2, "Min(2,5)")
}

test "Math.Abs binds the int overload" {
  assertEqualInt(Math.Abs(-7), 7, "Abs(-7)")
  assertEqualInt(Math.Abs(42), 42, "Abs(42)")
}

// Calling both the int and the long overload of the same method in one module
// pins that each gets its own MemberRef: the signature-blob intern key encodes
// the parameter/return element types, so Max(long, long) is not aliased to the
// earlier Max(int, int) blob (regression guard for the overload-key fix).
test "Math.Max int and long overloads get distinct MemberRefs" {
  assertEqualInt(Math.Max(2, 5), 5, "Max(int) = 5")
  assertTrue(Math.Max(2i64, 7i64) == 7i64, "Max(long) = 7")
  assertTrue(Math.Max(100i64, 9i64) == 100i64, "Max(long) = 100")
}

// Phase 3c step 2: `System.IO.Path` is mis-hinted by the legacy
// `clrAssemblyForType` table (→ `System.IO.FileSystem`), but the metadata
// type→assembly index finds its real facade assembly.  Use platform-neutral
// methods to avoid Unix-specific path-separator assumptions in `Path.Combine`
// (backslash on Windows vs. slash on Unix; #1712).
test "System.IO.Path resolves via the metadata type index" {
  assertEqual(Path.GetFileName("/tmp/x.txt"), "x.txt", "GetFileName")
  assertEqual(Path.GetExtension("file.txt"), ".txt", "GetExtension")
}

// Phase 3c step 2b: `System.Math.Sqrt` has only a `(double)` overload, so an
// `Int`/`Long` argument is widened with `conv.r8` before the call (numeric
// coercion).  Sqrt of a perfect square is exact in IEEE 754.
test "auto-FFI widens Int/Long args to a Double parameter" {
  assertTrue(Math.Sqrt(4) == 2.0, "Sqrt(int 4) = 2.0")
  assertTrue(Math.Sqrt(9i64) == 3.0, "Sqrt(long 9) = 3.0")
}

// Phase 3c step 3: value-type parameters and returns.  `TimeSpan.FromMinutes`
// returns a `TimeSpan` value type (resolved to MValueTypeRef from metadata),
// which feeds `TimeSpan.Compare(TimeSpan, TimeSpan): int` — a value-type-in,
// primitive-out round trip resolved entirely from metadata.
test "auto-FFI resolves value-type parameters and returns" {
  assertEqualInt(Ts.Compare(Ts.FromMinutes(5.0), Ts.FromMinutes(3.0)), 1, "Compare(5m, 3m) = 1")
  assertEqualInt(Ts.Compare(Ts.FromMinutes(2.0), Ts.FromMinutes(8.0)), -1, "Compare(2m, 8m) = -1")
  assertEqualInt(Ts.Compare(Ts.FromMinutes(4.0), Ts.FromMinutes(4.0)), 0, "Compare(4m, 4m) = 0")
}

// Phase 3c step 4a: class (reference-type) returns.  `Type.GetType(string): Type`
// returns a reference type — the resolved MemberRef must encode a CLASS return
// (CLASS + TypeRef), not `object`, or it would fail to bind to the real method
// at run time (MissingMethodException).  The returned `Type` flows into
// `Object.ReferenceEquals(object, object): bool`; the runtime unifies `Type`
// instances per type, so a passing assertion proves the class return is a real,
// usable reference.
test "auto-FFI resolves class (reference) returns" {
  assertTrue(
    Obj.ReferenceEquals(Typ.GetType("System.Int32"), Typ.GetType("System.Int32")),
    "GetType yields a usable class reference (same type unified)"
  )
  assertTrue(
    not Obj.ReferenceEquals(Typ.GetType("System.Int32"), Typ.GetType("System.String")),
    "distinct types are distinct references"
  )
}

// Phase 3c step 4b: instance-method dispatch.  `Type.GetType(string): Type`
// returns a class reference; `.ToString()` is an instance method resolved from
// metadata and dispatched via `callvirt` against the real CLR method.  The
// marquee end-to-end path: a class-returning static feeds a receiver-based
// instance call, both resolved entirely from .NET metadata.
test "auto-FFI dispatches instance methods via callvirt" {
  assertEqual(
    Typ.GetType("System.Int32").ToString(),
    "System.Int32",
    "GetType(...).ToString() returns the full type name"
  )
  assertEqual(Typ.GetType("System.String").ToString(), "System.String", "instance dispatch on a different receiver")
}

// Int → object: forces `box int32` before the call.
test "auto-FFI boxes value-type args to object parameters" {
  assertTrue(Obj.Equals(42, 42), "Equals(boxed 42, boxed 42) = true")
  assertTrue(not Obj.Equals(42, 43), "Equals(boxed 42, boxed 43) = false")
  // Long → object: same boxing path with a wider value type (`box int64`).
  assertTrue(Obj.Equals(42i64, 42i64), "Equals(boxed 42L, boxed 42L) = true")
  assertTrue(not Obj.Equals(42i64, 43i64), "Equals(boxed 42L, boxed 43L) = false")
}

// Closes the Phase 3c param/return matrix for instance dispatch: an instance
// method that itself returns a class ref (chaining), and one that takes a
// class-ref parameter.
test "auto-FFI instance dispatch chains class returns and takes class params" {
  // (a) instance method returning a class ref: Type.MakeArrayType(): Type.  The
  //     returned array Type chains into another instance call (ToString()).
  assertEqual(
    Typ.GetType("System.Int32").MakeArrayType().ToString(),
    "System.Int32[]",
    "MakeArrayType() returns a class ref that chains to ToString()"
  )
  // (b) instance method taking a class-ref parameter: Type.IsAssignableFrom(Type): bool.
  assertTrue(
    Typ.GetType("System.Object").IsAssignableFrom(Typ.GetType("System.String")),
    "Object.IsAssignableFrom(String) is true"
  )
  assertTrue(
    not Typ.GetType("System.String").IsAssignableFrom(Typ.GetType("System.Object")),
    "String.IsAssignableFrom(Object) is false"
  )
}

// Phase 4: @externTarget with metadata-verified signature.
// These wrappers declare correct BCL signatures; if F0015 incorrectly fires
// for a valid declaration the test would fail to build.
@externTarget("System.Math.Abs")
@externStatic
func externAbsInt(x: in Int): Int = ()

@externTarget("System.String.Concat")
@externStatic
func externStrConcat(a: in String, b: in String): String = ()

@externTarget("System.Math.Max")
@externStatic
func externMaxLong(a: in Long, b: in Long): Long = ()

// Phase 3c static-class-return path (#1568): an @externStatic wrapper that
// takes a String and returns a class-typed String via the static-method branch
// of buildFfiMethodSigCtx (hasThis = false, class return).  `String.Intern`
// is a deterministic, side-effect-free static that returns its argument when
// the interned form is identical.
@externTarget("System.String.Intern")
@externStatic
func externStrIntern(s: in String): String = ()

test "@externTarget with verified signatures compile and run correctly" {
  assertEqualInt(externAbsInt(-12), 12, "externAbsInt(-12)")
  assertEqualInt(externAbsInt(7), 7, "externAbsInt(7)")
  assertEqual(externStrConcat("hello", " world"), "hello world", "externStrConcat")
  assertTrue(externMaxLong(3i64, 9i64) == 9i64, "externMaxLong(3, 9)")
  assertTrue(externMaxLong(100i64, 2i64) == 100i64, "externMaxLong(100, 2)")
}

// @externStatic + class-typed return: `String.Intern` returns the interned
// String instance.  Exercises the static-method + class-return branch of
// buildFfiMethodSigCtx (r.isStatic and not r.isCtor, class return) end-to-end
// via @externTarget declaration (#1568).
test "@externStatic static method with class-typed return" {
  val interned = externStrIntern("hello-intern")
  assertEqual(interned, "hello-intern", "Intern returns interned value")
}

// Regression for a `resolvedSigToMsil` gap: it had no case for `STSzArray`
// (array-shaped signatures), so a BCL instance method returning an array —
// `Encoding.GetBytes(string): byte[]` — could never be metadata-resolved.
// Two symptoms of the same gap:
//  (a) raw auto-FFI instance-method-call syntax on an extern-typed receiver
//      (`enc.GetBytes(s)`, no `@externTarget` wrapper) fell back to the
//      "no matching instance method found" runtime throw stub;
//  (b) an `@externTarget` wrapper with no explicit `@externInstance`/
//      `@externStatic` hint never got its `emitIsStatic` corrected by the
//      metadata-scored resolution (the return-type conversion silently
//      failed), so it was emitted as a static call with the receiver as an
//      extra parameter — a real `System.MissingMethodException` at runtime
//      (`Encoding.GetBytes(Encoding, String)` instead of the true instance
//      `Encoding.GetBytes(String)`).
@externTarget("System.Text.Encoding.get_UTF8")
func externUtf8Encoding(): Enc = ()

// Deliberately no `@externInstance` hint — this is exactly the shape that
// used to mis-resolve to a static call.
@externTarget("System.Text.Encoding.GetBytes")
func externEncodingGetBytes(e: in Enc, s: in String): slice[Byte] = ()

// #3714: `readNestedClass` and the nested-type `+`-separator path in
// `findTypeDefByFqn` (lyric-compiler/msil/metadata_reader.l) have no test
// coverage. `System.Environment+SpecialFolder` is a nested enum: an AOT-safe,
// dependency-free BCL type that exercises the NestedClass table lookup end to
// end — the enum member field access below (`ApplicationData`) and the
// static method call taking it both require the metadata reader to locate
// the nested TypeDef, not merely parse the declaration string.
extern type SpecialFolder = "System.Environment+SpecialFolder"

@externTarget("System.Environment+SpecialFolder.ApplicationData")
func specialFolderApplicationData(): SpecialFolder = ()

@externTarget("System.Environment.GetFolderPath")
@externStatic
func externGetFolderPath(folder: in SpecialFolder): String = ()

test "auto-FFI resolves a nested BCL type via the `+` separator (#3714)" {
  val path = externGetFolderPath(specialFolderApplicationData())
  assertTrue(path.length >= 0, "GetFolderPath(SpecialFolder.ApplicationData) resolves through the nested TypeDef")
}

test "auto-FFI resolves an instance method with an array-typed return" {
  // (a) raw auto-FFI: call GetBytes directly on the extern-typed receiver.
  val direct = externUtf8Encoding().GetBytes("hi")
  assertEqualInt(direct.count, 2, "GetBytes(\"hi\") via raw auto-FFI returns 2 bytes")
  // (b) @externTarget wrapper with no explicit instance/static hint.
  val viaWrapper = externEncodingGetBytes(externUtf8Encoding(), "hi")
  assertEqualInt(viaWrapper.length, 2, "GetBytes(\"hi\") via unhinted @externTarget wrapper returns 2 bytes")
}

// #5562: instance members INHERITED from a base type resolve through the
// metadata reader's TypeDef Extends-chain walk — `StringWriter` declares
// none of the members below; they live on `System.IO.TextWriter`, one
// assembly-crossing step up the chain (System.Runtime).  Before the walk,
// each of these calls failed the build with "does not match any instance
// method" (and, before #5562's compile-time enforcement, compiled into a
// deferred runtime throw).  `Dispose()` is the exact shape that kept
// `Std.ProcessHost.hostDisposeProc` on an `@externTarget` wrapper
// (`Process.Dispose()` inherited from `System.ComponentModel.Component`).
extern type StringWriter = "System.IO.StringWriter"

extern type MemoryStream = "System.IO.MemoryStream"

// #5605: overloads whose TRAILING params are all defaulted are admitted when
// no exact-arity overload matches, and the emitter synthesizes each unfilled
// default (null for `= null` reference defaults, a zeroed struct for
// `= default`, the Constant-table value for numeric / enum constants).
extern type JsonText = "System.Text.Json.JsonEncodedText"

extern type JsonDoc = "System.Text.Json.JsonDocument"

extern type FileK = "System.IO.File"

extern type StreamReader = "System.IO.StreamReader"

test "auto-FFI fills a trailing optional reference param with null (#5605)" {
  // JsonEncodedText.Encode has NO 1-arg overload — only
  // Encode(String, JavaScriptEncoder = null).  Before #5605 this call failed
  // the build ("does not match any ... method"), which is exactly why
  // Std.Json's hostJsonEscape stayed on an @externTarget wrapper.
  val encoded = JsonText.Encode("hi")
  assertEqual(encoded.ToString(), "hi", "Encode(string) resolves the 2-param overload and passes encoder = null")
}

test "auto-FFI fills a trailing optional struct param with a zeroed default (#5605)" {
  // JsonDocument.Parse(String, JsonDocumentOptions = default): the unfilled
  // options struct is synthesized as its zero bit pattern (ldloca + initobj).
  val doc = JsonDoc.Parse("{\"a\":42}")
  val root = doc.RootElement
  assertEqual(root.GetRawText(), "{\"a\":42}", "Parse(string) resolves with options = default and round-trips")
  doc.Dispose()
}

test "auto-FFI fills trailing optional enum and long constants (#5605)" {
  // File.OpenHandle(String, FileMode = Open, FileAccess = Read,
  // FileShare = Read, FileOptions = None, Long preallocationSize = 0):
  // five unfilled defaults, two of them NON-ZERO enum constants decoded from
  // the Constant table (FileMode.Open = 3, FileAccess.Read = 1) plus an I8
  // constant — the shapes a bare type-default guess would get wrong.
  val tmp = Path.GetTempFileName()
  val handle = FileK.OpenHandle(tmp)
  assertTrue(not handle.IsInvalid, "OpenHandle(path) fills five trailing defaults and opens the file")
  handle.Dispose()
  FileK.Delete(tmp)
}

test "auto-FFI passes a subtype argument where the base class is declared (#5605)" {
  // Stream.CopyTo(Stream): the receiver resolves through the Extends walk
  // (declared on Stream, not MemoryStream) AND the MemoryStream-typed
  // argument upcasts to the Stream-typed parameter via its Extends chain —
  // before #5605 the argument's FQN had to match the parameter exactly.
  val bytes = externUtf8Encoding().GetBytes("hi")
  val src = MemoryStream.new(bytes)
  val dst = MemoryStream.new()
  src.CopyTo(dst)
  val copied = dst.ToArray()
  assertEqualInt(copied.count, 2, "CopyTo copied both bytes through the Stream-typed parameter")
  assertEqualInt(copied[0].toInt(), 104, "first copied byte is 'h'")
  assertEqualInt(copied[1].toInt(), 105, "second copied byte is 'i'")
}

test "exact-arity overload still outranks a trailing-default candidate (#5605)" {
  // StreamReader declares BOTH .ctor(Stream) and the defaulted
  // .ctor(Stream, Encoding = null, Boolean = true, Int32 = -1, Boolean = false):
  // the exact-arity candidate must win (its bonus outranks any prefix match),
  // with the MemoryStream argument upcast to the Stream parameter.  The
  // resolution-level pin that the 1-param ctor was chosen lives in
  // metadata_reader_self_test.l; this asserts the woven end-to-end behaviour.
  val bytes2 = externUtf8Encoding().GetBytes("ok")
  val src2 = MemoryStream.new(bytes2)
  val reader = StreamReader.new(src2)
  assertEqual(reader.ReadToEnd(), "ok", "StreamReader over an upcast MemoryStream reads the content")
  reader.Dispose()
}

test "auto-FFI resolves inherited instance members through the Extends chain" {
  val w = StringWriter.new()
  // Overridden member (declared on StringWriter itself): resolves without
  // the walk — pins that the walk does not disturb the direct case.
  w.Write("probe")
  // Inherited, argument-bearing: TextWriter.WriteLine(string) is not
  // overridden by StringWriter, so resolution must walk to the base
  // TypeDef.  It appends the platform newline, hence startsWith + length.
  w.WriteLine("-line")
  // Inherited, zero-arg void: TextWriter.Flush().
  w.Flush()
  val text = w.ToString()
  assertTrue(Str.startsWith(text, "probe-line"), "Write + inherited WriteLine both reached the writer")
  assertTrue(text.length > 10, "WriteLine appended a newline")
  // Inherited, zero-arg void through IDisposable: TextWriter.Dispose() —
  // the `Process.Dispose()` shape from #5562.
  w.Dispose()
  // Inherited instance PROPERTY getter: Stream.CanTimeout is not overridden
  // by MemoryStream, so the member-read path walks the chain too.
  val ms = MemoryStream.new()
  assertTrue(not ms.CanTimeout, "inherited Stream.CanTimeout getter resolves and reads false")
}

// #5613: an `@externTarget` naming a property INHERITED from a base type —
// `StringWriter.NewLine` is declared on `System.IO.TextWriter`, so the
// getter probe resolves `get_NewLine` through the Extends walk and the
// emitted MemberRef parents on the resolved declaring type (TextWriter)
// rather than the declared target type.
@externTarget("System.IO.StringWriter.NewLine")
@externInstance
func externWriterNewLine(w: in StringWriter): String = ()

test "@externTarget resolves an inherited property through the Extends chain (#5613)" {
  val w = StringWriter.new()
  val nl = externWriterNewLine(w)
  assertTrue(nl.length >= 1, "inherited TextWriter.NewLine getter returns a non-empty line separator")
  w.Dispose()
}

// #7889: constant fields of the narrow and unsigned integer types decode with
// the width and sign of their CLI element type.  SByte read as an unsigned
// byte gave 128; a UInt32 pattern read as Int gave -1 (it now widens to Long).
test "extern integer constants keep their width and sign (#7889)" {
  assertEqualInt(SByteT.MinValue, -128, "SByte.MinValue")
  assertEqualInt(SByteT.MaxValue, 127, "SByte.MaxValue")
  assertEqualInt(Int16T.MinValue, -32768, "Int16.MinValue")
  assertEqualInt(UInt16T.MaxValue, 65535, "UInt16.MaxValue")
  assertEqualInt(ByteT.MaxValue, 255, "Byte.MaxValue")
  assertTrue(UInt32T.MaxValue == 4294967295i64, "UInt32.MaxValue widens to Long, zero-extended")
}

// #7890: a BCL method whose result is a CLR primitive Lyric has no type for
// resolves, and the result is widened by its sign: Int16 to Int, UInt32 to
// Long (a value above Int.MaxValue stays positive).
test "auto-FFI resolves methods returning Int16 and UInt32 (#7890)" {
  assertEqualInt(Int16T.Parse("-12"), -12, "Int16.Parse widens to Int, sign preserved")
  assertTrue(UInt32T.Parse("4000000000") == 4000000000i64, "UInt32.Parse widens to Long, zero-extended")
  assertEqualInt(Conv.ToInt16("7"), 7, "Convert.ToInt16(String) among ~18 overloads")
  assertEqualInt(Conv.ToInt16("-7"), -7, "Convert.ToInt16 sign")
}

// #8225: a `Char` is a Unicode scalar value (docs/01 §2.1), never a lone
// surrogate, so a `char` an auto-FFI call returns is checked at the boundary.
test "auto-FFI rejects a surrogate Char result (#8225)" {
  val hi = 55296
  val lo = 57343
  assertPanicsWith("Convert.ToChar(0xD800)", "surrogate", { -> val _ = Conv.ToChar(hi) })
  assertPanicsWith("Convert.ToChar(0xDFFF)", "surrogate", { -> val _ = Conv.ToChar(lo) })
}

test "auto-FFI passes a scalar Char result through (#8225)" {
  assertEqualInt(Conv.ToChar(65).toInt(), 65, "Convert.ToChar(65)")
  assertEqualInt(Conv.ToChar(55295).toInt(), 55295, "Convert.ToChar(0xD7FF)")
  assertEqualInt(Conv.ToChar(57344).toInt(), 57344, "Convert.ToChar(0xE000)")
  assertEqualInt(Conv.ToChar(65535).toInt(), 65535, "Convert.ToChar(0xFFFF)")
}

test "auto-FFI passes scalar Char constants through the boundary check (#8225)" {
  assertEqualInt(NetCharT.MaxValue.toInt(), 65535, "Char.MaxValue")
  assertEqualInt(NetCharT.MinValue.toInt(), 0, "Char.MinValue")
}

extern type UInt64T = "System.UInt64"

extern type ArrayT = "System.Array"

extern type ValueTupleT = "System.ValueTuple"

// #7807, #7890: a generic static BCL method resolves through auto-FFI, its type
// arguments taken from the argument types (`Array.IndexOf<int>(int[], int)`),
// and a generic result is the closed type (`ValueTuple<int, int>`).
test "auto-FFI resolves generic static BCL methods from the argument types (#7807)" {
  val a = [10, 20, 30]
  assertEqualInt(ArrayT.IndexOf(a, 20), 1, "Array.IndexOf<int>")
  val words = ["x", "y", "z"]
  assertEqualInt(ArrayT.IndexOf(words, "z"), 2, "Array.IndexOf<string>")
  val b = [1, 2, 3]
  ArrayT.Reverse(b)
  assertEqualInt(b[0], 3, "Array.Reverse<int> reversed in place")
  assertEqualInt(b[2], 1, "Array.Reverse<int> reversed in place, last")
}

test "auto-FFI resolves ValueTuple.Create and types the closed result (#7890)" {
  val t = ValueTupleT.Create(1, 2)
  assertEqual(toString(t), "(1, 2)", "ValueTuple.Create<int, int>(1, 2)")
  val u = ValueTupleT.Create("a", 7, true)
  assertEqual(toString(u), "(a, 7, True)", "ValueTuple.Create<string, int, bool>")
}

// #8482: a CLR integer Lyric has no type for is also accepted as a parameter.
// An `Int` or `Long` narrows with a range check (`conv.ovf.*`) to SByte, Int16,
// UInt16 and UInt32, and a `Long` is the bit pattern of a UInt64.
test "auto-FFI accepts narrow and unsigned integer parameters (#8482)" {
  assertTrue(SByteT.IsNegative(-1), "SByte.IsNegative(Int)")
  assertTrue(not SByteT.IsNegative(127), "SByte.IsNegative(127)")
  assertTrue(Int16T.IsNegative(-5), "Int16.IsNegative(Int)")
  assertTrue(UInt16T.IsEvenInteger(4), "UInt16.IsEvenInteger(Int)")
  assertTrue(not UInt16T.IsEvenInteger(65535), "UInt16.IsEvenInteger(65535)")
  assertTrue(UInt32T.IsPow2(8), "UInt32.IsPow2(Int)")
  assertTrue(UInt32T.IsPow2(2147483648i64), "UInt32.IsPow2(Long above Int.MaxValue)")
  assertTrue(not UInt32T.IsPow2(5), "UInt32.IsPow2(5)")
  assertTrue(UInt64T.IsPow2(1024i64), "UInt64.IsPow2(Long bit pattern)")
}

test "auto-FFI passes a negative Long to a UInt64 parameter as its bit pattern (#8482)" {
  val minLong = -9223372036854775807i64 - 1i64
  assertTrue(not UInt64T.IsPow2(-1i64), "UInt64.IsPow2(0xFFFF_FFFF_FFFF_FFFF) is false, with no overflow")
  assertTrue(UInt64T.IsPow2(minLong), "Long.MinValue is the bit pattern 2^63")
  assertTrue(not UInt64T.IsPow2(-1), "a negative Int sign-extends, with no overflow")
}

test "auto-FFI range-checks a narrowed integer argument (#8482)" {
  val tooBig = 40000
  val negative = -1
  val tooLong = 4294967296i64
  assertPanics("Int16.IsNegative(40000)", { -> val _ = Int16T.IsNegative(tooBig) })
  assertPanics("SByte.IsNegative(200)", { -> val _ = SByteT.IsNegative(200) })
  assertPanics("UInt16.IsEvenInteger(-1)", { -> val _ = UInt16T.IsEvenInteger(negative) })
  assertPanics("UInt32.IsPow2(-1)", { -> val _ = UInt32T.IsPow2(negative) })
  assertPanics("UInt32.IsPow2(2^32)", { -> val _ = UInt32T.IsPow2(tooLong) })
}

// #9164: a write to a public instance field of a host class (`stfld`), on a
// plain class and on a generic one.
test "auto-FFI writes public instance fields (#9164)" {
  val a = Layout.new(LayoutKind.Sequential)
  a.Pack = 4
  a.Size = 24
  assertEqualInt(a.Pack, 4, "StructLayoutAttribute.Pack")
  assertEqualInt(a.Size, 24, "StructLayoutAttribute.Size")
  a.Pack += 4
  assertEqualInt(a.Pack, 8, "compound write of StructLayoutAttribute.Pack")
}

extern type DisposableT = "System.IDisposable"

extern type MemStream = "System.IO.MemoryStream"

func describeObject(o: in Obj): String = o.ToString()

// #9068: an interface value is a `System.Object`, so it has `Object`'s members and can be passed as one.
test "auto-FFI treats an extern interface value as a System.Object (#9068)" {
  val d: DisposableT = MemStream.new()
  assertEqual(d.GetType().ToString(), "System.IO.MemoryStream", "Object.GetType on an interface value")
  assertEqual(describeObject(d), "System.IO.MemoryStream", "an interface value passed as System.Object")
  d.Dispose()
}

extern type DataTableT = "System.Data.DataTable"

extern type IDataReaderT = "System.Data.IDataReader"

// #9095: a member an interface takes from a base interface.
test "auto-FFI finds a member an interface inherits (#9095)" {
  val r: IDataReaderT = DataTableT.new().CreateDataReader()
  assertEqualInt(r.FieldCount, 0, "IDataRecord.FieldCount on an IDataReader")
  r.Dispose()
}

extern type StringsT = "System.Collections.Generic.IEnumerable`1[System.String]"

extern type VersionsT = "System.Collections.Generic.IReadOnlyCollection`1[System.Version]"

extern type VersionT = "System.Version"

extern type Linq = "System.Linq.Enumerable"

// D1680 (#10542): a slice is accepted where a host collection interface is wanted.
test "a slice passes as a host collection interface (#10542)" {
  val words: slice[String] = ["a", "b"]
  val es: StringsT = words
  assertEqual(Conv.ToString(es), "System.String[]", "slice[String] bound as IEnumerable<String> is the array")
  val numbers: slice[Int] = [1, 2, 3]
  assertEqualInt(Linq.Sum(numbers), 6, "slice[Int] passed to Sum(IEnumerable<Int32>)")
  // A slice of host class values is copied into a `T[]` where the interface names the class (#2539).
  val versions: slice[VersionT] = [VersionT.new(1, 2), VersionT.new(3, 4)]
  val vs: VersionsT = versions
  assertEqual(Conv.ToString(vs), "System.Version[]", "a genuine array of the element class")
}

extern type StrB = "System.Text.StringBuilder"

// #10584: a member read off a host `String` result is a `String` member.
test "auto-FFI: a member of a host String result is a String member (#10584)" {
  val s = StrB.new("ab")
  assertEqualInt(s.ToString().length, 2, "length")
  assertEqual(s.ToString().toUpper(), "AB", "toUpper")
  val t = s.ToString()
  assertEqualInt(t.length, 2, "length through a val")
  val n: String? = s.ToString()
  assertEqual(n ?? "null", "ab", "String? annotation")
  assertEqual(s.ToString() + "x", "abx", "concatenation")
  assert(s.ToString() == "ab", "comparison")
}

// #10584: a host result takes the conversion its position needs.
test "auto-FFI: a host scalar result widens where its position asks (#10584)" {
  val x: Long = Math.Max(1, 2)
  assert(x == 2i64)
}

extern type ProcessStartInfoT = "System.Diagnostics.ProcessStartInfo"

extern type EnvMapT = "System.Collections.Generic.IDictionary`2[System.String,System.String]"

extern type IDictT[K, V] = "System.Collections.Generic.IDictionary`2"

func hasEnv(m: in EnvMapT, key: in String): Bool = m.ContainsKey(key)

// #10541: a generic host instantiation is the declared `extern type` at those arguments.
test "auto-FFI: a generic instantiation result is the extern type declared for it (#10541)" {
  val p = ProcessStartInfoT.new()
  val env = p.Environment
  env.Add("LYRIC_10541", "1")
  assert(hasEnv(env, "LYRIC_10541"), "bracketed alias parameter")
  assert(env.Count > 0, "Count declared on ICollection<KeyValuePair<K, V>>")
}

test "auto-FFI: an open generic extern interface takes a generic base interface's members (#10541)" {
  val d: IDictT[String, String] = ProcessStartInfoT.new().Environment
  assert(d.Count > 0, "Count through the open alias")
}

extern type TaskOfT[T] = "System.Threading.Tasks.Task`1"

extern type TaskT = "System.Threading.Tasks.Task"

// #10541: a generic host method's result is typed from the arguments that fix its type parameters.
test "auto-FFI: a generic method result is typed from its arguments (#10541)" {
  val t = TaskT.FromResult(41)
  t.Wait()
  assert(t.IsCompleted, "a member of the non-generic base")
  assertEqualInt(t.Result, 41, "Result")
  assertEqual(TaskT.FromResult("hi").Result, "hi", "a String argument")
}

// #10646: a generic host struct's constructor takes its type arguments from the
// type its result is used at, and the value it builds is held boxed (D1465).
extern type NullableT[T] = "System.Nullable`1"

extern type PairT[K, V] = "System.Collections.Generic.KeyValuePair`2"

func nullableSeven(): NullableT[Int] {
  NullableT.new(7)
}

test "a generic host struct is constructed and read (#10646)" {
  val n: NullableT[Int] = nullableSeven()
  assertTrue(n.HasValue, "HasValue")
  assertEqualInt(n.GetValueOrDefault(), 7, "GetValueOrDefault")
  val wide: NullableT[Long] = NullableT.new(5i64)
  assertTrue(wide.Value == 5i64, "a Long argument")
  val p: PairT[Int, String] = PairT.new(1, "a")
  assertEqualInt(p.Key, 1, "Key")
  assertEqual(p.Value, "a", "Value")
}

test "toString of a System.DateTime extern value is the round-trip format" {
  assertEqual(toString(SysDateTime.UnixEpoch), "1970-01-01T00:00:00.0000000Z", "DateTime ToString(\"o\")")
}
