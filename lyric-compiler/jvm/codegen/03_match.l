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

// Record a function/method PARAMETER's own generic-instantiation type
// annotation against its bound name (#5956), so a `match <param> { … }`
// directly on the parameter — not just a `let`/`var` re-binding — recovers
// its payload type via `scrutineeGenericArgs`'s bare-`EPath` arm.  Before
// this, a parameter typed `r: in Result[Age, String]` left `case Ok(a) -> …`
// bound `a` to erased `java.lang.Object` (no producer ever registered
// `varGenericArgs` for a bare parameter — only `let`/`var` bindings did via
// `recordVarGenericArgs`), so a genuinely user-typed method call on it
// (`a.toInt()`) failed JVM auto-FFI resolution (`no matching instance or
// inherited method for 'java.lang.Object.toInt()'`) even once the callee
// itself (`Age.tryFrom`) carried the right `retGenericArgs`.
//
// Unlike `recordVarGenericArgs`'s bare-annotation fallback (safe there only
// because a record/union-case CONSTRUCTOR the fallback covers is always
// resolvable via `ctorClassFor` at the bind site), a parameter's args are
// PRE-RESOLVED here via `eagerlyResolveGenericArgs` — exactly like a
// function's own `retGenericArgs` — because `resolveConcreteTypeExpr`'s bare-
// name path resolves a distinct/range-subtype name (`Age`) through
// `ctorClassFor`, which only knows record/union/protected/opaque types, not
// distinct types (#5956); pre-resolving to the slash-qualified "already
// resolved" marker (`owner/Age`) sidesteps that lookup entirely.
// Only a `TGenericApp` annotation (`Result[Age, String]`) contributes
// anything — a bare-non-generic or `TSlice`/`List[Elem]` annotation yields an
// empty list here (`annotationGenericArgs` only matches `TGenericApp`/
// `TParen`), and MUST NOT clear an existing entry in that case: this runs
// immediately after `recordDeclaredElemType` in the same param loop, which
// already populated `varGenericArgs[name]` for a `slice[Elem]`/`List[Elem]`
// parameter — unconditionally removing here wiped that entry back out even
// when this function had nothing of its own to contribute, silently
// re-erasing every slice/List-typed parameter's element type (caught by a
// `Std.Core.maxInt`-shaped regression: `slice[Int]` `xs[i] > best` started
// comparing erased `java.lang.Object`s instead of `Int`s).
//
// `typeParams` is the CURRENT function/method's own generic-parameter names
// (`decl.generics` for a free function, the impl's `typeParams` for a method
// — the same list `recordDeclaredElemType`, its sibling in the same param
// loop, is already guarded against via `typeParamIndexOf`).  A parameter
// typed `Result[T, String]` on a still-generic `func foo[T](...)` has an
// arg (`T`) that names one of THIS function's own type params, not a
// concrete class — `eagerlyResolveGenericArg`'s bare-`TRef` arm has no way
// to distinguish an unresolved type-parameter name from a genuine
// same-package type name, so it falls through to its `case None` arm and
// guesses a PHANTOM class `<pkgName>/T`.  That bogus class then gets
// `checkcast`-ed against at the match site (#6660) — a NoClassDefFoundError
// / VerifyError at runtime, not a compile-time diagnostic.  `c27e023`
// patched the one manifestation that was crashing CI (the literal marker
// string `"Object"`, reserved into `isPrimitiveTypeKeyword`) but every
// other real type-parameter name (`T`, `U`, `K`, `V`, …) still hit the same
// phantom-class path.  Bail out before resolving (registering nothing, same
// as `recordDeclaredElemType`'s early `return`) the moment ANY arg — at any
// nesting depth (#6742) — names one of `typeParams`; a partially-phantom arg
// list is exactly as unsafe as a fully phantom one, since a match arm can
// select any case's field position.
func recordParamGenericArgs(ctx: in FuncCtx, name: in String, ty: in TypeExpr, typeParams: in List[String]): Unit {
  val rawArgs = annotationGenericArgs(ty)
  // `typeParamIndexOf` alone only catches a bare top-level arg (`Result[T,
  // String]`'s `T`); it does not recurse, so a type param NESTED inside
  // another generic instantiation (`Result[Option[T], String]`'s `T`, buried
  // inside the `Option[T]` arg) slipped past it straight into
  // `eagerlyResolveGenericArgs` below, which DOES recurse (into `TGenericApp`
  // args/`TSlice` elem/`TParen` inner) and guesses a phantom same-package
  // class for the nested unresolved `T` it finds — that phantom class name
  // then gets threaded into `Option[T]`'s own recorded args and used as a
  // `checkcast` target the moment a later `match` destructures the `Option`
  // payload itself, throwing `NoClassDefFoundError`/`ClassCastException` at
  // runtime (#6742). `containsTypeParam` (01_types.l) is the full recursive
  // walk `returnTypeGenericArgsFiltered` already uses for the same class of
  // bug on a function's RETURN type — reuse it here so a nested occurrence
  // bails the whole arg list exactly as a top-level one does.
  var ti = 0
  while ti < rawArgs.count {
    if containsTypeParam(rawArgs[ti], typeParams) {
      return
    }
    ti = ti + 1
  }
  val args = eagerlyResolveGenericArgs(rawArgs, ctx.pkgName, ctx.externTypes)
  if args.count > 0 {
    // #6759: capture the prior entry BEFORE the mutation, so `exitBlockScope`
    // can restore an enclosing binding this rebind shadows.
    recordVarGenericArgsScopeUndo(ctx, name)
    if ctx.varGenericArgs.containsKey(name) {
      ctx.varGenericArgs.remove(name)
    }
    ctx.varGenericArgs.add(name, args)
  }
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
