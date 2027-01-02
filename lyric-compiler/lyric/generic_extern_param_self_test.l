//! generic_extern_param_self_test.l — regression test for a bracket-suffixed
//! extern-type-alias used as a PARAMETER or RETURN type of an unrelated
//! (non-generic-declaring) `@externTarget` member (#6029 Gap A/C).
//!
//! `Msil.Codegen.typeExprToMsilCtx`'s `TRef` branch erases any bracket-
//! suffixed extern-type alias (a closed generic instantiation such as
//! `List`1[SomeValueType]`) to `MObject`.  That erasure is correct when the
//! alias is the RECEIVER of its own generic-declaring-type member call:
//! `emitGenericExternMember` (see `generic_extern_self_test.l`) routes around
//! it entirely, re-deriving the real TypeSpec from the `@externTarget` target
//! string itself.  It is wrong when the SAME alias is a PARAMETER or RETURN
//! type of an unrelated method's own signature — `emitGenericExternMember`
//! never runs for that call at all, so the erased `MObject` flowed straight
//! into the MemberRef signature and the call could never bind.  Confirmed
//! against a real BCL API (#6029): `SslServerAuthenticationOptions.
//! set_ApplicationProtocols(List<SslApplicationProtocol>)` compiled clean but
//! threw `MissingMethodException` at run time, because the setter's own
//! parameter degraded to `System.Object`.
//!
//! `bracketGenericInstOfFqnMsil` (`Msil.Codegen`) recovers the real
//! closed `MGenericInst`/`MValueTypeGenericInst` for exactly this shape,
//! scoped to `@externTarget` parameter/return positions so the general
//! erasure convention every other caller relies on is untouched.  As a side
//! effect this also closes #6029 Gap C (a ctor's own `@externTarget` string
//! carrying no bracket suffix): `emitGenericExternMember`'s existing
//! `r.isCtor` branch already infers the real type arguments from the Lyric-
//! declared return type when it resolves to a matching `MGenericInst` — it
//! just never received one before this fix, since the return type was always
//! the `MObject` erasure.  `argFqnToMsil` is also fixed here to tag a
//! non-primitive VALUE-TYPE argument (`SslApplicationProtocol`, a struct) as
//! `MValueTypeRef` rather than unconditionally `MClassRef`: a GENERICINST
//! type argument's own CLASS/VALUETYPE tag must match its real CLR kind
//! (ECMA-335 §II.23.2.12), and this bug pre-dates and is independent of the
//! erasure fix above (it affects any bracket-suffixed extern-type alias whose
//! own type argument is a struct, in any position).
//!
//! A second case below covers a real regression found while validating this
//! fix against `lyric-aws-secrets`: `parseBracketArgFqns` (reused by
//! `bracketGenericInstOfFqnMsil` to read an alias's own bracket
//! suffix) had a latent bug for the .NET reflection "double-bracket"
//! assembly-qualified generic-argument form (`Type`2[[Arg1],[Arg2]]`, as
//! opposed to the plain `Type`2[Arg1,Arg2]` form) — every existing caller
//! had only ever fed it the plain form, so parsing `[System.String]` kept
//! the literal brackets in the extracted FQN, interning a bogus TypeRef
//! that faulted with `TypeLoadException: Could not load type
//! '[System.String]'`. `normalizeGenericArgToken` strips the extra wrapping
//! (and an optional inner assembly-qualification suffix after a comma).
//!
//! A third group of cases below covers a regression the same helper
//! introduced (#7610): it recognised a bracket-suffixed alias by a bare
//! "contains `[`" test, so an ARRAY alias (`System.String[]`) was also
//! re-encoded as a closed instantiation — a zero-argument `System.String<>`
//! GENERICINST — in every `@externTarget` parameter and return position.
//! Instance calls on such a receiver happened to survive once `argTyToSig`
//! learned to describe generic instantiations (the receiver is dropped
//! before overload scoring), but any scored array-alias argument (the static
//! `Array.Copy` below) failed with F0015, and v0.7.0 failed every call with
//! `MissingMethodException`. `isClosedGenericInstFqn` now requires a
//! backtick-arity head, at least one type argument, and no trailing array
//! rank specifier. The `Array.Copy` case is declared `@externStatic`, which
//! also pins the F0015 pre-check: it must accept the erased `object`
//! argument for `System.Array` the same way call emission does.
//!
//! Run by native `lyric test` (compiles in-process through the self-hosted
//! Msil.Bridge and asserts every runtime value).  Imports only `Std.*`.
//!
//!   lyric test lyric-compiler/lyric/generic_extern_param_self_test.l
@test_module
package Lyric.GenericExternParamSelfTest

import Std.Core
import Std.Testing

extern type Opts = "System.Net.Security.SslServerAuthenticationOptions"

extern type ProtoList = "System.Collections.Generic.List`1[System.Net.Security.SslApplicationProtocol]"

@externTarget("System.Net.Security.SslServerAuthenticationOptions..ctor")
func newOpts(): Opts = ()

// No bracket suffix on the ctor target string itself (the exact shape #6029
// reported): the real `List<SslApplicationProtocol>` type argument must be
// inferred from the declared return type `ProtoList` (Gap C).
@externTarget("System.Collections.Generic.List`1..ctor")
func newProtoList(): ProtoList = ()

@externInstance
@externTarget("System.Net.Security.SslServerAuthenticationOptions.set_ApplicationProtocols")
func setProtos(o: in Opts, l: in ProtoList): Unit = ()

@externInstance
@externTarget("System.Net.Security.SslServerAuthenticationOptions.get_ApplicationProtocols")
func getProtos(o: in Opts): ProtoList = ()

@externTarget("System.Collections.Generic.List`1[System.Net.Security.SslApplicationProtocol].get_Count")
func protoListCount(l: in ProtoList): Int = ()

test "generic-collection-of-extern-value-type parameter binds on a non-generic-declaring-type setter (#6029)" {
  val o = newOpts()
  val l = newProtoList()
  setProtos(o, l)
  val back = getProtos(o)
  assertEqualInt(protoListCount(back), 0, "round-tripped ApplicationProtocols starts empty")
}

// The .NET reflection "double-bracket" generic-argument form
// (`Type`2[[Arg1],[Arg2]]`), as opposed to the plain `Type`2[Arg1,Arg2]`
// form every other case in this file uses. Core BCL reference types only
// (both args are `String`), so this doesn't need a NuGet-restored assembly
// to exercise the parsing bug.
extern type StrStrMap = "System.Collections.Generic.Dictionary`2[[System.String],[System.String]]"

@externTarget("System.Collections.Generic.Dictionary`2..ctor")
func newStrStrMap(): StrStrMap = ()

@externInstance
@externTarget("System.Collections.Generic.Dictionary`2.set_Item")
func strStrMapSet(m: in StrStrMap, key: in String, value: in String): Unit = ()

@externTarget("System.Collections.Generic.Dictionary`2[[System.String],[System.String]].get_Count")
func strStrMapCount(m: in StrStrMap): Int = ()

test "double-bracket generic-argument form parses to a real type, not a literal '[Arg]' TypeRef" {
  val m = newStrStrMap()
  strStrMapSet(m, "a", "1")
  strStrMapSet(m, "b", "2")
  assertEqualInt(strStrMapCount(m), 2, "both entries land in a real Dictionary<string, string>")
}

// An ARRAY extern-type alias also contains `[`, but is not a generic
// instantiation (#7610). It must keep the plain `object` erasure so
// metadata-direct resolution binds `System.Array`'s real `Object`/`Array`
// parameters, as a receiver (SetValue/GetValue), a scored static argument
// (Copy), and a return (CreateInstance).
extern type ClrType = "System.Type"

extern type StrArr = "System.String[]"

@externTarget("System.Type.GetType")
func clrTypeNamed(name: in String): ClrType = ()

@externTarget("System.Array.CreateInstance")
func newStrArr(elementType: in ClrType, length: in Int): StrArr = ()

@externInstance
@externTarget("System.Array.SetValue")
func strArrSet(arr: in StrArr, value: in String, index: in Int): Unit = ()

@externInstance
@externTarget("System.Array.GetValue")
func strArrGet(arr: in StrArr, index: in Int): String = ()

@externInstance
@externTarget("System.Array.get_Length")
func strArrLength(arr: in StrArr): Int = ()

@externStatic
@externTarget("System.Array.Copy")
func strArrCopy(src: in StrArr, srcIndex: in Int, dst: in StrArr, dstIndex: in Int, length: in Int): Unit = ()

test "array extern alias binds as an instance receiver and a return, not as a generic instantiation (#7610)" {
  val a = newStrArr(clrTypeNamed("System.String"), 3)
  strArrSet(a, "x", 0)
  strArrSet(a, "y", 2)
  assertEqualInt(strArrLength(a), 3, "CreateInstance returns a real String[] of the requested length")
  assertEqual(strArrGet(a, 0), "x", "SetValue/GetValue round-trip index 0")
  assertEqual(strArrGet(a, 2), "y", "SetValue/GetValue round-trip index 2")
}

test "array extern alias binds as a scored static argument (#7610)" {
  val src = newStrArr(clrTypeNamed("System.String"), 2)
  strArrSet(src, "first", 0)
  strArrSet(src, "second", 1)
  val dst = newStrArr(clrTypeNamed("System.String"), 2)
  strArrCopy(src, 0, dst, 0, 2)
  assertEqual(strArrGet(dst, 0), "first", "Array.Copy copied index 0")
  assertEqual(strArrGet(dst, 1), "second", "Array.Copy copied index 1")
}

// `.new()` on a generic extern alias names the open host type; the closed type is the call's result type (#10046).
extern type HostList[T] = "System.Collections.Generic.List`1"

extern type HostMap[K, V] = "System.Collections.Generic.Dictionary`2"

func hostListOf[T](xs: in slice[T]): HostList[T] {
  val l: HostList[T] = HostList.new()
  for x in xs {
    l.Add(x)
  }
  l
}

test ".new() on a generic extern alias constructs the closed host type (#10046)" {
  val l = hostListOf([1, 2, 3])
  assertEqualInt(l.Count, 3, "every element was added")
  val sized: HostList[String] = HostList.new(8)
  sized.Add("a")
  assertEqualInt(sized.Count, 1, "a constructor with a capacity")
  val m: HostMap[String, Int] = HostMap.new()
  m.Add("k", 2)
  assertEqualInt(m.Count, 1, "a dictionary alias")
}

extern type ByteArray = "System.Byte[]"

extern type MemStream = "System.IO.MemoryStream"

@externInstance
@externTarget("System.IO.Stream.Read")
func streamReadInto(s: in MemStream, buffer: in ByteArray, offset: in Int, count: in Int): Int = ()

@externInstance
@externTarget("System.IO.MemoryStream.ToArray")
func streamToArray(s: in MemStream): ByteArray = ()

@externStatic
@externTarget("System.Buffer.ByteLength")
func byteArrayLength(a: in ByteArray): Int = ()

@externStatic
@externTarget("System.Buffer.GetByte")
func byteArrayAt(a: in ByteArray, i: in Int): Byte = ()

@externStatic
@externTarget("System.Array.Reverse")
func byteArrayReverse(a: in ByteArray): Unit = ()

test "a single-dimensional array alias keeps its array type in an @externTarget signature (#8815)" {
  val s = MemStream.new()
  s.WriteByte(7.toByte())
  s.WriteByte(9.toByte())
  val bytes = streamToArray(s)
  byteArrayReverse(bytes)
  assertEqualInt(byteArrayLength(bytes), 2, "Buffer.ByteLength takes a System.Array")
  assertEqualInt(byteArrayAt(bytes, 0).toInt(), 9, "Buffer.GetByte takes a System.Array")
  s.Position = 0i64
  assertEqualInt(streamReadInto(s, bytes, 0, 1), 1, "Stream.Read takes the byte[]")
  assertEqualInt(byteArrayAt(bytes, 0).toInt(), 7, "the read wrote into the array")
}

extern type IoPath = "System.IO.Path"

@externTarget("System.Linq.Enumerable.ToList")
func listAsSlice(xs: in slice[String]): slice[String] = ()

@externStatic
@externTarget("System.Linq.Enumerable.Distinct")
func distinctStrings(xs: in slice[String]): slice[String] = ()

@externStatic
@externTarget("System.IO.Path.Combine")
func combineParts(parts: in slice[String]): String = ""

test "a slice wrapper over a member returning List<T> returns a real array (#9272)" {
  assertEqual(combineParts(listAsSlice(["a", "b", "c"])), "a/b/c", "passed to a string[] parameter")
  val bound = listAsSlice(["d", "e"])
  assertEqual(IoPath.Combine(bound), "d/e", "passed to a host call after binding")
  val viaClosure = { -> listAsSlice(["f", "g"]) }
  assertEqual(combineParts(viaClosure()), "f/g", "returned by a closure")
}

test "a slice wrapper over a lazy host enumerable returns a real array (#9272)" {
  val r = distinctStrings(["a", "b", "a"])
  assertEqualInt(r.length, 2, "length")
  assertEqual(r[0] + r[1], "ab", "elements")
}

extern type StringList = "System.Collections.Generic.List`1[System.String]"

extern type StringQueue[T] = "System.Collections.Concurrent.ConcurrentQueue`1"

extern type PsiT = "System.Diagnostics.ProcessStartInfo"

@externStatic
@externTarget("System.Linq.Enumerable.ToList")
func stringListOf(xs: in slice[String]): StringList = ()

@externInstance
@externTarget("System.Collections.Concurrent.ConcurrentQueue`1.TryDequeue")
func queuePop(q: in StringQueue[StringList], v: out slice[String]): Bool = ()

@externInstance
@externTarget("System.Diagnostics.ProcessStartInfo.get_ArgumentList")
func argumentList(p: in PsiT): slice[String] = ()

test "an out slice over a host List is a real array (#9272)" {
  val q: StringQueue[StringList] = StringQueue.new()
  q.Enqueue(stringListOf(["p", "q"]))
  var v: slice[String] = []
  assert(queuePop(q, v), "dequeued")
  assertEqual(combineParts(v), "p/q", "passed to a string[] parameter")
}

test "a property returning a host collection is a real array (#9272)" {
  val args = argumentList(PsiT.new())
  assertEqualInt(args.length, 0, "an empty Collection<string> is an empty array")
  assertEqual(combineParts(args), "", "passed to a string[] parameter")
}
