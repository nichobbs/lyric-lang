//! jvm/codegen/03_match.l — Jvm.Codegen: match-expression lowering.
//!
//! Part of the Jvm.Codegen package (split from codegen.l; see docs/44 J0).
//! Match lowering plus pattern test/bind helpers.
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Lyric.Parser
import Lyric.Lexer as Lex
import Lyric.Lexer.{FloatSuffix}
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi

// The (possibly parenthesised) type arguments of an explicit `TGenericApp`
// annotation (`Box[Coord]` -> `[Coord]`); empty for every other shape.
func annotationGenericArgs(te: in TypeExpr): List[TypeExpr] {
  match te.kind {
    case TGenericApp(_, args) -> typeArgsToTypeExprs(args)
    case TParen(inner) -> annotationGenericArgs(inner)
    case _ -> newList()
  }
}

// Record the generic instantiation args of a `let`/`var` binding against the
// bound name, so a later `match <name>` recovers them (#4938).  An explicit
// `Box[Coord]`-shaped type ANNOTATION is preferred over inferring from the
// initialiser expression: `scrutineeGenericArgs`'s `ECall` arm resolves a
// call's instantiation via the callee's registered `JvmFuncSig` (a real
// `func`), which a record/union-case CONSTRUCTOR call never is — leaving
// `val b: Box[Coord] = Box(value = ...)` with no recovered args despite the
// annotation spelling them out directly (#5045).  Falls back to the
// initialiser-derived args when there is no annotation (or it isn't a
// `TGenericApp`) — e.g. `val b = Box(value = ...)` with no annotation, or a
// union case value the annotation doesn't cover.  Remove-then-add keeps a
// shadowing inner binding from inheriting an outer binding's stale args;
// only non-empty arg lists are stored.
// #7695: as `returnTypeGenericArgsFiltered`'s bail guard — an annotation
// naming the enclosing generic record/union method's OWN type parameter
// (`val xs: List[T] = ...` inside `Box[T]`) has nothing concrete to narrow
// to: recording it verbatim (as the pre-fix `annotationGenericArgs` callers
// below did, unconditionally) lets a later indexed/match read resolve `T` as
// a bogus in-package class and crash with `NoClassDefFoundError` the first
// time it runs. Bails to `newList()` (leaving the payload erased-`Object`,
// the safe fallback) when ANY recovered arg mentions one of `typeParams`.
func annotationGenericArgsFiltered(te: in TypeExpr, typeParams: in List[String]): List[TypeExpr] {
  withoutTypeParams(annotationGenericArgs(te), typeParams)
}

// `raw`, or none when one of them names an enclosing type parameter, whose
// instantiation is not known here.
func withoutTypeParams(raw: in List[TypeExpr], typeParams: in List[String]): List[TypeExpr] {
  if typeParams.count == 0 {
    return raw
  }
  var i = 0
  while i < raw.count {
    if containsTypeParam(raw[i], typeParams) {
      return newList()
    }
    i = i + 1
  }
  raw
}

// True when `ty` is a (possibly boxed) reference rather than a stack primitive.
func isRefJvm(ty: in JvmType): Bool {
  match ty {
    case JRef(_) -> true
    case JArray(_) -> true
    case _ -> false
  }
}

// A boxed `Object` is on the stack; if `target` is a primitive whose boxed
// wrapper we recognise, emit `checkcast <Wrapper>` + the unbox call and return
// the primitive type. If `target` is a reference type (a record, union, or
// interface a generic parameter was instantiated to), emit `checkcast
// <target>` and return that type — this narrows the erased `Object` payload
// so a later `s.method()` call on the bound local resolves as a real
// `invokevirtual`/`invokeinterface` instead of panicking against
// `java.lang.Object` (#3613). Otherwise (target is itself the unresolved
// `Object` erasure) emit nothing and return `JRef(Object)` — the value stays
// boxed, the caller keeps the current erased behaviour. Used to recover a
// generic payload's concrete type at a match-bind site (#4877, #3613).
func emitUnboxObjectTo(insns: in List[LInsn], target: in JvmType): JvmType {
  match target {
    case JInt -> {
      insns.add(LCheckcast(className = "java/lang/Integer"))
      insns.add(LInvokevirtual(owner = "java/lang/Integer", name = "intValue", params = newList(), ret = JInt))
      JInt
    }
    case JLong -> {
      insns.add(LCheckcast(className = "java/lang/Long"))
      insns.add(LInvokevirtual(owner = "java/lang/Long", name = "longValue", params = newList(), ret = JLong))
      JLong
    }
    case JDouble -> {
      insns.add(LCheckcast(className = "java/lang/Double"))
      insns.add(LInvokevirtual(owner = "java/lang/Double", name = "doubleValue", params = newList(), ret = JDouble))
      JDouble
    }
    case JFloat -> {
      insns.add(LCheckcast(className = "java/lang/Float"))
      insns.add(LInvokevirtual(owner = "java/lang/Float", name = "floatValue", params = newList(), ret = JFloat))
      JFloat
    }
    case JBoolean -> {
      insns.add(LCheckcast(className = "java/lang/Boolean"))
      insns.add(LInvokevirtual(owner = "java/lang/Boolean", name = "booleanValue", params = newList(), ret = JBoolean))
      JBoolean
    }
    case JChar -> {
      insns.add(LCheckcast(className = "java/lang/Character"))
      insns.add(LInvokevirtual(owner = "java/lang/Character", name = "charValue", params = newList(), ret = JChar))
      JChar
    }
    case JByte -> {
      // `byteValue()` yields the SIGNED byte; mask to the canonical
      // masked-unsigned in-slot form (docs/59 §4.3 — see `maskByteUnsigned`
      // in 04_calls.l).  The earlier signed-in-slot convention (D-progress-566)
      // clashed with `.toByte()`'s masked result: `xs[0] == b` compared
      // -56 == 200 and `b1 < b2` compared signed where MSIL is unsigned.
      // The double `& 0xFF` a canonical value then hits at `.toInt()` is a
      // no-op, not a divergence.
      insns.add(LCheckcast(className = "java/lang/Byte"))
      insns.add(LInvokevirtual(owner = "java/lang/Byte", name = "byteValue", params = newList(), ret = JByte))
      maskByteUnsigned(insns)
      JByte
    }
    case JRef(cls) -> {
      // A generic parameter instantiated to a record/union/interface type
      // (`Result[Shape, String]`'s `Shape`): narrow the erased `Object` field
      // read to the real class so instance-method dispatch resolves against
      // it instead of `java.lang.Object` (#3613). `java/lang/Object` itself
      // means the scrutinee's instantiation wasn't resolved — skip the
      // (meaningless) self-cast and stay at the current erased behaviour.
      if cls == "java/lang/Object" {
        JRef(className = "java/lang/Object")
      } else {
        insns.add(LCheckcast(className = cls))
        JRef(className = cls)
      }
    }
    case _ -> JRef(className = "java/lang/Object")
  }
}

// Unwrap `TAType` args of a `TGenericApp` into their inner `TypeExpr`s
// (skipping any `TAValue` const-generic arg, which has no JVM type shape).
// Used to recover a nested generic instantiation (e.g. `Option[Shape]`'s own
// `Shape` arg) so a bound name carries its OWN args forward for a later
// match on it (#3613 nested-match follow-up).
func typeArgsToTypeExprs(args: in List[TypeArg]): List[TypeExpr] {
  val result: List[TypeExpr] = newList()
  var i = 0
  while i < args.count {
    match args[i] {
      case TAType(te) -> result.add(te)
      case TAValue(_) -> ()
    }
    i = i + 1
  }
  result
}
