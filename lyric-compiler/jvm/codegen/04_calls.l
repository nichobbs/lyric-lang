//! jvm/codegen/04_calls.l — Jvm.Codegen: call lowering.
//!
//! Part of the Jvm.Codegen package (split from codegen.l; see docs/44 J0).
//! @externTarget call-site lowering, builtin/general/
//! method/construction calls, and auto-FFI resolution.
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Lyric.Parser
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi
import Jvm.ClassReader.{ClassInfo, ClassMethod}
import Lyric.Lexer.{Span}

// ─────────────────────────────────────────────────────────────────────────────
// §5i. @externTarget call-site lowering (Q-J013).
// ─────────────────────────────────────────────────────────────────────────────
// Extract the target string from `@externTarget("java.Class.method")`.
func findExternTarget(decl: in FunctionDecl): Option[String] {
  var i = 0
  while i < decl.annotations.count {
    val ann = decl.annotations[i]
    val n = ann.name.segments.count
    if n > 0 {
      val seg = ann.name.segments[n - 1]
      if seg == "externTarget" and ann.args.count > 0 {
        match ann.args[0] {
          case ALiteral(av, _) -> {
            match av {
              case AVString(s, _) -> return Some(value = s)
              case _ -> {
              }
            }
          }
          case _ -> {
          }
        }
      }
    }
    i = i + 1
  }
  None
}

// True when the declared return type is `Result[T, JvmException]` for any T.
func isResultJvmException(ret: in Option[TypeExpr]): Bool {
  match ret {
    case None -> false
    case Some(te) -> {
      match te.kind {
        case TGenericApp(head, args) -> {
          val headSeg = lastSegment(head)
          if headSeg == "Result" and args.count >= 2 {
            match args[1] {
              case TAType(inner) -> {
                match inner.kind {
                  case TRef(path) -> lastSegment(path) == "JvmException"
                  case _ -> false
                }
              }
              case _ -> false
            }
          } else {
            false
          }
        }
        case _ -> false
      }
    }
  }
}

// Extract the first type argument T from `Result[T, JvmException]`.
func extractResultValueType(te: in TypeExpr, pkgName: in String): JvmType {
  match te.kind {
    case TGenericApp(_, args) -> {
      if args.count >= 1 {
        match args[0] {
          case TAType(inner) -> typeExprToJvm(inner, pkgName)
          case _ -> JRef(className = "java/lang/Object")
        }
      } else {
        JRef(className = "java/lang/Object")
      }
    }
    case _ -> JRef(className = "java/lang/Object")
  }
}

// D107 Phase 2 (#3932): when an `@externTarget` (non-ctor, non-async)
// function declares `Option[T]` with `T` a reference type, the underlying
// Java method actually returns a nullable reference `T` (e.g.
// `System.getenv(String): String`). Mirrors the MSIL
// `externOptionCoerceInner`/`externOptionCoerces` convention
// (`msil/codegen.l`, docs/03 D107): the invoke descriptor binds to the real
// `T`, and the possibly-null result is coerced to `Option[T]` at the call
// boundary — `null -> None`, value -> `Some(value)`. Returns the coercion
// inner JVM type when the convention applies; `None` for a non-`Option`
// return, an `Option[T]` over a JVM primitive `T` (never null, no coercion
// needed), or an async extern (Task/Future unwrap is a separate, not yet
// supported concern on this backend — ctors never reach this function at
// all, they return before `javaRet` is computed).
func externOptionCoerceInnerJvm(
  decl: in FunctionDecl, pkgName: in String, externTypes: in Map[String, String]
): Option[JvmType] {
  if decl.isAsync {
    return None
  }
  match decl.ret {
    case None -> None
    case Some(te) -> {
      match te.kind {
        case TGenericApp(head, args) -> {
          if lastSegment(head) == "Option" and args.count == 1 {
            match args[0] {
              case TAType(inner) -> {
                val innerJvm = typeExprToJvmExtern(inner, pkgName, externTypes)
                if isJvmPrimitiveElemType(innerJvm) {
                  None
                } else {
                  Some(value = innerJvm)
                }
              }
              case _ -> None
            }
          } else {
            None
          }
        }
        case _ -> None
      }
    }
  }
}

// Maven-generated static externs follow the `TypeName_methodName` convention
// (PascalCase prefix before the first underscore).  Returns true for those.
func isStaticExternByName(name: in String): Bool {
  match indexOf(name, "_") {
    case None -> false
    case Some(i) -> {
      if i > 0 {
        val firstChar = substring(name, 0, 1)
        firstChar >= "A" and firstChar <= "Z"
      } else {
        false
      }
    }
  }
}

// Resolved-overload parameter descriptors for `lowerExternTargetBody`'s
// F0015-J emission (#6745): `findBestMethod`/`findBestConstructor`'s scoring
// is widening-tolerant, so a declared @externTarget signature that VALIDATES
// need not equal the resolved overload's descriptor bit for bit — emitting
// the call against the DECLARED descriptor in that case encodes a MethodRef
// the JDK class doesn't actually have.  Falls back to `declared` unchanged
// when the class wasn't found in metadata (nothing resolved to defer to).
func resolvedParamDescsOr(resolution: in ExternTargetResolution, declared: in List[String]): List[String] {
  match resolution.method {
    case Some(m) -> parseDescriptorParams(m.descriptor)
    case None -> declared
  }
}

func panicMissingExternTargetClass(fnName: in String, target: in String, className: in String): Unit {
  // A `..ctor` target splits at its second dot, leaving one on the class name.
  val shown = if endsWith(className, ".") { substring(className, 0, length(className) - 1) } else { className }
  panic(
    "error[T0245]: cannot find the class '" + shown + "' named by @externTarget '" + target + "' on '" + fnName +
      "' in the JDK or in any jar on LYRIC_FFI_JARS"
  )
}

// Emit the body of a body-less function that has `@externTarget("java.Class.method")`.
// Loads all params, emits invokestatic or invokevirtual, and wraps the result in
// Result$Ok / Result$Err when the declared return type is Result[T, JvmException].
func lowerExternTargetBody(decl: in FunctionDecl, ctx: in FuncCtx, insns: in List[LInsn], target: in String): JvmType {
  match lastIndexOf(target, ".") {
    case None -> {
      emitReturn(insns, JVoid)
      JVoid
    }
    case Some(dotIdx) -> {
      val javaClass = replace(substring(target, 0, dotIdx), ".", "/")
      val methodName = substring(target, dotIdx + 1, length(target) - dotIdx - 1)

      // Staticness comes from JDK metadata, not the legacy name heuristic
      // (which mis-classified e.g. `currentTimeMillis` — no underscore — as
      // an instance call and emitted `invokevirtual` against an empty stack).
      // If the target class resolves and a static overload matches the full
      // declared parameter list, emit `invokestatic`; if the class resolves
      // but no static overload matches, treat the first parameter as the
      // receiver.  Classes absent from the metadata index keep the name
      // heuristic.
      // Extern-alias-resolving on every declared param (#5610 family): a
      // parameter typed with an `extern type` alias (`handler: in
      // JHttpHandler`) must contribute the real host class to the emitted
      // call descriptor and the staticness/overload scoring — the plain
      // `typeExprToJvm` guess baked `L<pkg>/<Alias>;` into the invoke and
      // failed class resolution at runtime.  The return type (below) was
      // already extern-resolving.
      val allParamDescs: List[String] = newList()
      var apdI = 0
      while apdI < decl.params.count {
        allParamDescs.add(jvmTypeToDescStr(typeExprToJvmExtern(decl.params[apdI].ty, ctx.pkgName, ctx.externTypes)))
        apdI = apdI + 1
      }
      val targetFqnDot = replace(javaClass, "/", ".")
      // A backtick is a .NET generic arity, which no JVM class name has (#10581).
      if contains(targetFqnDot, "`") {
        panicMissingExternTargetClass(decl.name, target, targetFqnDot)
      }
      // A constructor target (`@externTarget("java.util.ArrayList.<init>")`)
      // is `new; dup; <args>; invokespecial <init>; areturn` — neither the
      // static nor the instance method shapes fit it (treating the first
      // parameter as a receiver consumed a real argument; hit by
      // `Std.CollectionsHost.newListWithCapacity`).
      if methodName == "<init>" {
        val ctorParamTys: List[JvmType] = newList()
        var cpI = 0
        while cpI < decl.params.count {
          ctorParamTys.add(typeExprToJvmExtern(decl.params[cpI].ty, ctx.pkgName, ctx.externTypes))
          cpI = cpI + 1
        }
        // F0015-J (ctor form, #3432): verify the declared parameter list
        // against a real `<init>` overload in JDK class metadata.  The
        // wrapper's declared RETURN type (the constructed type, e.g.
        // `List[T]`) is never compared against `<init>`'s own `void`
        // descriptor — it is reconciled by construction, since the emitted
        // shape below always returns the freshly `new`'d instance rather
        // than whatever `<init>` returns.  `resolveExternTargetJvm` reports
        // "not found" silently when the class is absent from the metadata
        // index (mirrors the static/instance F0015-J check below), so a
        // non-JDK/non-Maven ctor target is unaffected.
        val ctorResolution = resolveExternTargetJvm(ctx.autoFfi, targetFqnDot, "new", allParamDescs, true)
        // Inline `match` rather than `Std.Core.isNone` (#6745): calling the
        // generic `isNone[T]` here on `Option[ClassMethod]` — a cross-package
        // record type — monomorphizes to a specialization (`isNone__Object`)
        // whose body panics "match not exhaustive" at RUNTIME (a genuine
        // the former AST monomorphiser generic-inference gap, unrelated to this fix's own
        // logic); a plain inline match avoids the generic instantiation
        // entirely.
        val ctorMethodMissing = ctorResolution.classFound and
          match ctorResolution.method { case Some(_) -> false; case None -> true }
        if ctorMethodMissing {
          var ctorSigStr = "("
          var csi = 0
          while csi < ctorParamTys.count {
            if csi > 0 {
              ctorSigStr = ctorSigStr + ", "
            }
            ctorSigStr = ctorSigStr + jvmTypeToDescStr(ctorParamTys[csi])
            csi = csi + 1
          }
          ctorSigStr = ctorSigStr + ") -> " + javaClass
          panic(
            "F0015-J: @externTarget '" + target + "' on '" + decl.name + "': " + "declared constructor signature " + ctorSigStr +
              " does not match any constructor of '" +
              targetFqnDot +
              "' in JDK class metadata. " +
              "Verify the Lyric parameter types match a real Java constructor overload."
          )
        }
        // Emit against the RESOLVED overload's real descriptor, not the
        // declared one (#6745): `findBestConstructor`'s scoring above is
        // widening-tolerant (numeric widening, primitive->Object boxing,
        // verified reference IS-A), so a declared parameter list that
        // VALIDATES need not equal the actual `<init>` descriptor bit for
        // bit — emitting the raw declared descriptor in that case encodes a
        // MethodRef the JDK class doesn't actually have.  Falls back to the
        // declared descriptors unchanged when the class wasn't found in
        // metadata at all (nothing resolved to defer to).
        val ctorResolvedParamDescs = resolvedParamDescsOr(ctorResolution, allParamDescs)
        // Load + coerce each declared param into a temp slot BEFORE `new;
        // dup`: a coercion may branch (the `[Ljava/lang/Object; ->
        // primitive[]` unbox loop), and the StackMapTable declares an empty
        // operand stack at every branch target — running it with the
        // uninitialised receiver ref already on the stack fails verification
        // (mirrors `lowerAutoFfiConstructorCall`'s identical guard).
        val ctorParamJvms: List[JvmType] = newList()
        val ctorArgSlots: List[Int] = newList()
        var cpSlot = 0
        var cpJ = 0
        while cpJ < decl.params.count {
          emitLoad(insns, cpSlot, ctorParamTys[cpJ])
          val w = match ctorParamTys[cpJ] { case JLong -> 2; case JDouble -> 2; case _ -> 1 }
          val resolvedDesc = if cpJ < ctorResolvedParamDescs.count { ctorResolvedParamDescs[cpJ] } else { allParamDescs[cpJ] }
          emitFfiCoerce(ctx, insns, allParamDescs[cpJ], resolvedDesc)
          val pj = descStrToJvmType(resolvedDesc)
          ctorParamJvms.add(pj)
          val aslot = allocSlot(ctx, "__ext_ctor_arg_" + freshLabel(ctx), pj)
          emitStore(insns, aslot, pj)
          ctorArgSlots.add(aslot)
          cpSlot = cpSlot + w
          cpJ = cpJ + 1
        }
        insns.add(LNew(className = javaClass))
        insns.add(LDup)
        var caj = 0
        while caj < ctorArgSlots.count {
          emitLoad(insns, ctorArgSlots[caj], ctorParamJvms[caj])
          caj = caj + 1
        }
        insns.add(LInvokespecial(owner = javaClass, name = "<init>", params = ctorParamJvms, ret = JVoid))
        val ctorRet = JRef(className = javaClass)
        emitReturn(insns, ctorRet)
        return ctorRet
      }
      // A zero-parameter @externTarget whose member resolves to a public
      // STATIC FIELD (e.g. `java.time.Duration.ZERO`, `java.lang.System.in`)
      // is a constant read: emit `getstatic` with the field's descriptor and
      // return.  Checked before method resolution so a field target never
      // falls into the instance-call guess.
      if decl.params.count == 0 {
        match loadClass(ctx.autoFfi, targetFqnDot) {
          case Some(fci) -> {
            match findStaticField(ctx.autoFfi, fci, methodName) {
              case Some(fld) -> {
                val fldTy = descStrToJvmType(fld.descriptor)
                insns.add(LGetstatic(owner = javaClass, name = methodName, t = fldTy))
                emitReturn(insns, fldTy)
                return fldTy
              }
              case None -> ()
            }
          }
          case None -> ()
        }
      }
      val isStatic = match loadClass(ctx.autoFfi, targetFqnDot) {
        case Some(ci) -> {
          match findBestMethod(ctx.autoFfi, ci, methodName, allParamDescs, true, newList()) {
            case Some(_) -> true
            case None -> false
          }
        }
        case None -> isStaticExternByName(decl.name)
      }
      val wrapResult = isResultJvmException(decl.ret)
      // D107 Phase 2 (#3932): `Option[T]` (T a reference type) return convention.
      // Mutually exclusive with `wrapResult` by construction (`Result[...]` vs
      // `Option[...]` heads).
      val optCoerceInner = externOptionCoerceInnerJvm(decl, ctx.pkgName, ctx.externTypes)
      val optCoerces = match optCoerceInner { case Some(_) -> true; case None -> false }
      val startParam = if isStatic { 0 } else { 1 }

      // Java arg types: for instance calls, skip the first param (receiver).
      val javaArgTypes: List[JvmType] = newList()
      var ai = startParam
      while ai < decl.params.count {
        javaArgTypes.add(typeExprToJvmExtern(decl.params[ai].ty, ctx.pkgName, ctx.externTypes))
        ai = ai + 1
      }

      // Actual Java return type (unwrapped from Result/Option for the invoke
      // descriptor — under the Option[T] convention the invoke must bind to
      // the real (nullable) reference T, not the erased Std/Core/Option).
      val javaRet = match decl.ret {
        case None -> JVoid
        case Some(te) -> if wrapResult {
          extractResultValueType(te, ctx.pkgName)
        } else {
          match optCoerceInner {
            case Some(inner) -> inner
            case None -> typeExprToJvmExtern(te, ctx.pkgName, ctx.externTypes)
          }
        }
      }

      // F0015-J: verify the declared @externTarget signature against JDK class
      // metadata.  Returns true when the class is not found (non-JDK types
      // like Lyric.Jvm.Hosts.* pass through with no false positive) or when a
      // matching overload exists.  Fires a build-time panic only when the class
      // IS found in the metadata index but no overload matches the declared
      // descriptor — catching typos and signature drift before codegen.
      val f5ArgDescs: List[String] = newList()
      var f5ai = 0
      while f5ai < javaArgTypes.count {
        f5ArgDescs.add(jvmTypeToDescStr(javaArgTypes[f5ai]))
        f5ai = f5ai + 1
      }
      val javaFqnDot = replace(javaClass, "/", ".")
      val f5Resolution = resolveExternTargetJvm(ctx.autoFfi, javaFqnDot, methodName, f5ArgDescs, isStatic)
      // Inline `match`, not `isNone` — see the ctor-form comment above (#6745).
      // A class the build cannot find leaves staticness to the name: an instance call with no receiver cannot be
      // emitted at all (`System.Linq.Enumerable.Empty` on the JVM, #10581).
      if not f5Resolution.classFound and not isStatic and decl.params.count == 0 {
        panicMissingExternTargetClass(decl.name, target, javaFqnDot)
      }
      val f5MethodMissing = f5Resolution.classFound and
        match f5Resolution.method { case Some(_) -> false; case None -> true }
      if f5MethodMissing {
        var f5SigStr = "("
        var f5si = 0
        while f5si < javaArgTypes.count {
          if f5si > 0 {
            f5SigStr = f5SigStr + ", "
          }
          f5SigStr = f5SigStr + jvmTypeToDescStr(javaArgTypes[f5si])
          f5si = f5si + 1
        }
        f5SigStr = f5SigStr + ") -> " + jvmTypeToDescStr(javaRet)
        panic(
          "F0015-J: @externTarget '" + target + "' on '" + decl.name + "': " + "declared signature " + f5SigStr +
            " does not match any overload of '" +
            javaFqnDot +
            "." +
            methodName +
            "' in JDK class metadata. " +
            "Verify the Lyric parameter/return types match the Java method."
        )
      }
      // Resolved param descriptors + JVM types for the actual invoke (#6745):
      // `findBestMethod`'s scoring above is widening-tolerant, so a declared
      // signature that VALIDATES need not equal the resolved overload's real
      // descriptor — see `resolvedParamDescsOr`.
      val f5ResolvedDescs = resolvedParamDescsOr(f5Resolution, f5ArgDescs)
      val extArgTypes: List[JvmType] = newList()
      var eatI = 0
      while eatI < f5ResolvedDescs.count {
        extArgTypes.add(descStrToJvmType(f5ResolvedDescs[eatI]))
        eatI = eatI + 1
      }

      // Load all params in order: receiver first for instance calls, stashed
      // in a temp slot so each following argument's coercion (#6745) runs
      // with an empty operand stack — a coercion may branch (the
      // `[Ljava/lang/Object; -> primitive[]` unbox loop), and the
      // StackMapTable declares an empty stack at every branch target
      // (mirrors `lowerAutoFfiInstanceCall`'s identical `needsRecvStash`
      // guard).  Every param is routed through this temp-slot buffering
      // uniformly — for the overwhelmingly common case (declared descriptor
      // already equals the resolved one) `emitFfiCoerce` is a pure no-op, so
      // this adds no bytecode beyond the store/reload pair.
      var li = 0
      var extRecvSlot = -1
      var extRecvTy = JVoid
      if not isStatic and decl.params.count > 0 {
        extRecvTy = typeExprToJvm(decl.params[0].ty, ctx.pkgName)
        match lookupSlot(ctx, decl.params[0].name) {
          case Some(s) -> emitLoadLocalReadThrough(ctx, insns, s, extRecvTy)
          case None -> insns.add(LAconstNull)
        }
        extRecvSlot = allocSlot(ctx, "__ext_recv_" + freshLabel(ctx), extRecvTy)
        emitStore(insns, extRecvSlot, extRecvTy)
        li = 1
      }
      val extArgSlots: List[Int] = newList()
      var argJ = 0
      while li < decl.params.count {
        val p = decl.params[li]
        val paramTy = typeExprToJvm(p.ty, ctx.pkgName)
        match lookupSlot(ctx, p.name) {
          case Some(s) -> emitLoadLocalReadThrough(ctx, insns, s, paramTy)
          case None -> insns.add(LAconstNull)
        }
        val declDesc = if argJ < f5ArgDescs.count { f5ArgDescs[argJ] } else { jvmTypeToDescStr(paramTy) }
        val resolvedDesc = if argJ < f5ResolvedDescs.count { f5ResolvedDescs[argJ] } else { declDesc }
        emitFfiCoerce(ctx, insns, declDesc, resolvedDesc)
        val rj = if argJ < extArgTypes.count { extArgTypes[argJ] } else { paramTy }
        val aslot = allocSlot(ctx, "__ext_arg_" + freshLabel(ctx), rj)
        emitStore(insns, aslot, rj)
        extArgSlots.add(aslot)
        li = li + 1
        argJ = argJ + 1
      }
      if extRecvSlot >= 0 {
        emitLoad(insns, extRecvSlot, extRecvTy)
      }
      var eaj = 0
      while eaj < extArgSlots.count {
        emitLoad(insns, extArgSlots[eaj], extArgTypes[eaj])
        eaj = eaj + 1
      }

      if wrapResult {
        val okClass = "Std/Core/Result$Ok"
        val errClass = "Std/Core/Result$Err"
        val tryStartL = freshLabel(ctx)
        val tryEndL = freshLabel(ctx)
        val catchStartL = freshLabel(ctx)
        val afterL = freshLabel(ctx)
        val resultSlot = allocSlot(ctx, "__ext_result", JRef(className = "java/lang/Object"))
        val exSlot = allocSlot(ctx, "__ext_ex", JRef(className = "java/lang/Object"))

        insns.add(LLabel(name = tryStartL))
        if isStatic {
          insns.add(LInvokestatic(owner = javaClass, name = methodName, params = extArgTypes, ret = javaRet))
        } else {
          insns.add(LInvokevirtual(owner = javaClass, name = methodName, params = extArgTypes, ret = javaRet))
        }
        match javaRet {
          case JVoid -> insns.add(LAconstNull)
          case _ -> boxIfNeeded(insns, javaRet)
        }
        insns.add(LAstore(slot = resultSlot))
        insns.add(LNew(className = okClass))
        insns.add(LDup)
        insns.add(LAload(slot = resultSlot))
        val okPs: List[JvmType] = newList()
        okPs.add(JRef(className = "java/lang/Object"))
        insns.add(LInvokespecial(owner = okClass, name = "<init>", params = okPs, ret = JVoid))
        insns.add(LGoto(label = afterL))
        insns.add(LLabel(name = tryEndL))

        insns.add(LLabel(name = catchStartL))
        insns.add(LAstore(slot = exSlot))
        insns.add(LNew(className = errClass))
        insns.add(LDup)
        insns.add(LAload(slot = exSlot))
        val errPs: List[JvmType] = newList()
        errPs.add(JRef(className = "java/lang/Object"))
        insns.add(LInvokespecial(owner = errClass, name = "<init>", params = errPs, ret = JVoid))
        insns.add(LGoto(label = afterL))

        insns.add(
          LTryCatch(
            startLabel = tryStartL,
            endLabel = tryEndL,
            handlerLabel = catchStartL,
            catchClass = "java/lang/Exception"
          )
        )
        insns.add(LLabel(name = afterL))

        emitReturn(insns, JRef(className = "java/lang/Object"))
        JRef(className = "java/lang/Object")
      } else if optCoerces {
        // D107 Phase 2 (#3932): the invoke left a (possibly null) `inner`
        // reference on the stack; wrap it into `Option[inner]` — null ->
        // `None`, else `Some(value)`. Stashed to a local first (mirrors
        // `mapGet`'s identical discipline above): `ifnull` pops its operand,
        // so the value is needed twice — once for the null test, once for
        // the `Some` constructor arg — and the StackMapTable declares an
        // empty operand stack at every branch target.
        val inner = match optCoerceInner { case Some(t) -> t; case None -> JRef(className = "java/lang/Object") }
        if isStatic {
          insns.add(LInvokestatic(owner = javaClass, name = methodName, params = extArgTypes, ret = javaRet))
        } else {
          insns.add(LInvokevirtual(owner = javaClass, name = methodName, params = extArgTypes, ret = javaRet))
        }
        val valSlot = allocSlot(ctx, "__ext_opt_v_" + freshLabel(ctx), inner)
        emitStore(insns, valSlot, inner)
        val resultSlot = allocSlot(ctx, "__ext_opt_r_" + freshLabel(ctx), JRef(className = "Std/Core/Option"))
        val noneL = freshLabel(ctx)
        val afterOptL = freshLabel(ctx)
        emitLoad(insns, valSlot, inner)
        insns.add(LIfnull(label = noneL))
        insns.add(LNew(className = "Std/Core/Option$Some"))
        insns.add(LDup)
        emitLoad(insns, valSlot, inner)
        val someCtorPs: List[JvmType] = newList()
        someCtorPs.add(JRef(className = "java/lang/Object"))
        insns.add(LInvokespecial(owner = "Std/Core/Option$Some", name = "<init>", params = someCtorPs, ret = JVoid))
        insns.add(LAstoreAs(slot = resultSlot, className = "Std/Core/Option"))
        insns.add(LGoto(label = afterOptL))
        insns.add(LLabel(name = noneL))
        insns.add(LNew(className = "Std/Core/Option$None"))
        insns.add(LDup)
        val noneCtorPs: List[JvmType] = newList()
        insns.add(LInvokespecial(owner = "Std/Core/Option$None", name = "<init>", params = noneCtorPs, ret = JVoid))
        insns.add(LAstoreAs(slot = resultSlot, className = "Std/Core/Option"))
        insns.add(LLabel(name = afterOptL))
        insns.add(LAload(slot = resultSlot))
        emitReturn(insns, JRef(className = "Std/Core/Option"))
        JRef(className = "Std/Core/Option")
      } else {
        if isStatic {
          insns.add(LInvokestatic(owner = javaClass, name = methodName, params = extArgTypes, ret = javaRet))
        } else {
          insns.add(LInvokevirtual(owner = javaClass, name = methodName, params = extArgTypes, ret = javaRet))
        }
        emitReturn(insns, javaRet)
        javaRet
      }
    }
  }
}

// The shared class holding the C callback handle table (D229); see
// `callbacksRuntimeItems` in 06_items.l.
pub func callbacksClassJvm(): String = "Lyric/Lyric$Callbacks"

// The static method of a package class returning the upcall stub address of
// C callback trampoline `trampoline` (D229).
pub func cbStubGetterName(trampoline: in String): String = "__cbstub$" + trampoline + "$addr"

// ── Auto-FFI helpers ──────────────────────────────────────────────────────────
// Convert a JvmType to a JVM descriptor string, e.g. JInt → "I".
func jvmTypeToDescStr(ty: JvmType): String {
  match ty {
    case JInt -> "I"
    case JLong -> "J"
    case JDouble -> "D"
    case JFloat -> "F"
    case JBoolean -> "Z"
    case JByte -> "B"
    case JChar -> "C"
    case JShort -> "S"
    case JVoid -> "V"
    case JRef(cn) -> "L" + cn + ";"
    case JArray(elem) -> "[" + jvmTypeToDescStr(elem)
  }
}

// Convert a single JVM descriptor string to a JvmType.
func descStrToJvmType(desc: String): JvmType {
  if desc == "I" {
    JInt
  } else if desc == "J" {
    JLong
  } else if desc == "D" {
    JDouble
  } else if desc == "F" {
    JFloat
  } else if desc == "Z" {
    JBoolean
  } else if desc == "B" {
    JByte
  } else if desc == "C" {
    JChar
  } else if desc == "S" {
    JShort
  } else if desc == "V" {
    JVoid
  } else if desc.startsWith("[") {
    JArray(elem = descStrToJvmType(desc.substring(1, desc.length - 1)))
  } else if desc.length > 1 and desc.startsWith("L") {
    JRef(className = desc.substring(1, desc.length - 2))
  } else {
    JRef(className = "java/lang/Object")
  }
}

// Extract the return-type descriptor from a JVM method descriptor "(params)ret".
func returnDescFromMethodDesc(descriptor: String): String {
  val len = descriptor.length
  var i = 0
  while i < len {
    if charAtOrReplacement(descriptor, i) == ')' {
      if i + 1 < len {
        return descriptor.substring(i + 1, len - i - 1)
      }
      return "V"
    }
    i = i + 1
  }
  "V"
}

// True when `elemTy` is one of the 8 JVM primitive types — a valid
// primitive array element type (`boolean[]`/`char[]`/`float[]`/`double[]`/
// `byte[]`/`short[]`/`int[]`/`long[]`).
func isJvmPrimitiveElemType(elemTy: in JvmType): Bool {
  match elemTy {
    case JInt -> true
    case JLong -> true
    case JDouble -> true
    case JFloat -> true
    case JBoolean -> true
    case JByte -> true
    case JChar -> true
    case JShort -> true
    case _ -> false
  }
}

// The `newarray` type code (JVM spec §6.5.newarray) for a primitive array
// element type.
func primitiveNewarrayCode(elemTy: in JvmType): Int {
  match elemTy {
    case JBoolean -> 4
    case JChar -> 5
    case JFloat -> 6
    case JDouble -> 7
    case JByte -> 8
    case JShort -> 9
    case JInt -> 10
    case JLong -> 11
    case _ -> panic("primitiveNewarrayCode: not a JVM primitive array element type")
  }
}

// The `Txastore` instruction for writing one element into a primitive array
// of element type `elemTy`.  `boolean[]` shares `bastore` with `byte[]`.
func primitiveArrayStoreInsn(elemTy: in JvmType): LInsn {
  match elemTy {
    case JInt -> LIastore
    case JLong -> LLastore
    case JFloat -> LFastore
    case JDouble -> LDastore
    case JBoolean -> LBastore
    case JByte -> LBastore
    case JChar -> LCastore
    case JShort -> LSastore
    case _ -> panic("primitiveArrayStoreInsn: not a JVM primitive array element type")
  }
}

// Unbox one boxed-wrapper reference already loaded on the operand stack down
// to the primitive `elemTy`.  Byte and Short tolerate a wider boxed numeric
// type (an int literal added to a `List[Byte]`/`List[Short]` boxes as
// `Integer`, not `Byte`/`Short`): unbox through `Number.intValue` + a
// narrowing conversion, mirroring the pre-existing byte-only tolerance this
// generalizes.
func unboxArrayElement(insns: in List[LInsn], elemTy: in JvmType): Unit {
  match elemTy {
    case JInt -> {
      insns.add(LCheckcast(className = "java/lang/Integer"))
      insns.add(LUnboxInt)
    }
    case JLong -> {
      insns.add(LCheckcast(className = "java/lang/Long"))
      insns.add(LUnboxLong)
    }
    case JFloat -> {
      insns.add(LCheckcast(className = "java/lang/Float"))
      insns.add(LUnboxFloat)
    }
    case JDouble -> {
      insns.add(LCheckcast(className = "java/lang/Double"))
      insns.add(LUnboxDouble)
    }
    case JBoolean -> {
      insns.add(LCheckcast(className = "java/lang/Boolean"))
      insns.add(LUnboxBool)
    }
    case JChar -> {
      insns.add(LCheckcast(className = "java/lang/Character"))
      insns.add(LUnboxChar)
    }
    case JByte -> {
      insns.add(LCheckcast(className = "java/lang/Number"))
      val ps: List[JvmType] = newList()
      insns.add(LInvokevirtual(owner = "java/lang/Number", name = "intValue", params = ps, ret = JInt))
      insns.add(LI2b)
    }
    case JShort -> {
      insns.add(LCheckcast(className = "java/lang/Number"))
      val ps: List[JvmType] = newList()
      insns.add(LInvokevirtual(owner = "java/lang/Number", name = "intValue", params = ps, ret = JInt))
      insns.add(LI2s)
    }
    case _ -> panic("unboxArrayElement: not a JVM primitive array element type")
  }
}

// Replace a Lyric slice (`[Ljava/lang/Object;`) on top of the operand stack
// with a freshly built primitive array of element type `elemTy`, unboxing
// each element.  Generalizes the byte-only loop this replaced (see
// `emitBoxPrimitiveArray` in `06_items.l` for the inverse direction).
func emitUnboxObjectArray(ctx: in FuncCtx, insns: in List[LInsn], elemTy: in JvmType): Unit {
  val srcSlot = allocSlot(ctx, "__ffi_arr_src_" + freshLabel(ctx), JArray(elem = JRef(className = "java/lang/Object")))
  val dstSlot = allocSlot(ctx, "__ffi_arr_dst_" + freshLabel(ctx), JArray(elem = elemTy))
  val idxSlot = allocSlot(ctx, "__ffi_arr_idx_" + freshLabel(ctx), JInt)
  val lenSlot = allocSlot(ctx, "__ffi_arr_len_" + freshLabel(ctx), JInt)
  val loopL = freshLabel(ctx)
  val endL = freshLabel(ctx)
  // `LAstoreAs` carries the array descriptor so the StackMapTable types the
  // slots precisely (`[Ljava/lang/Object;` / the primitive array descriptor);
  // a plain-Object slot type makes `aaload` / a primitive `Txastore` a
  // VerifyError.
  insns.add(LAstoreAs(slot = srcSlot, className = "[Ljava/lang/Object;"))
  insns.add(LAload(slot = srcSlot))
  insns.add(LArraylength)
  insns.add(LNewarray(typeCode = primitiveNewarrayCode(elemTy)))
  insns.add(LAstoreAs(slot = dstSlot, className = jvmTypeToDescStr(JArray(elem = elemTy))))
  // Hoist arraylength out of the loop condition — avoids re-fetching the
  // array header on every iteration (#2752).
  insns.add(LAload(slot = srcSlot))
  insns.add(LArraylength)
  insns.add(LIstore(slot = lenSlot))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = idxSlot))
  insns.add(LLabel(name = loopL))
  insns.add(LIload(slot = idxSlot))
  insns.add(LIload(slot = lenSlot))
  insns.add(LIfIcmpge(label = endL))
  insns.add(LAload(slot = dstSlot))
  insns.add(LIload(slot = idxSlot))
  insns.add(LAload(slot = srcSlot))
  insns.add(LIload(slot = idxSlot))
  insns.add(LAaload)
  unboxArrayElement(insns, elemTy)
  insns.add(primitiveArrayStoreInsn(elemTy))
  insns.add(LIinc(slot = idxSlot, delta = 1))
  insns.add(LGoto(label = loopL))
  insns.add(LLabel(name = endL))
  insns.add(LAload(slot = dstSlot))
}

// Emit a widening numeric coercion instruction from `fromDesc` to `toDesc`.
// No-op when the types are identical or the widening is handled at the JVM
// reference level (reference → Object).  Also bridges a Lyric slice
// (`[Ljava/lang/Object;`, of boxed wrapper values) to any JDK primitive
// array by materialising a fresh primitive array and unboxing each element —
// see `scoreParamMatch`'s `[Ljava/lang/Object; -> primitive[]` arm.
// ── Lambda → functional-interface (SAM) bridging ──────────────────────────────
// A Lyric lambda's closure class implements only the package's shared
// `Lyric$Lambda` interface (`invoke(Object[])Object`), so passing one to a JDK
// method whose parameter is a nominal functional interface (`Runnable`,
// `Comparator`, `Function`, …) needs an adapter: a synthesized per-interface
// class implementing the target interface whose SAM method boxes its typed
// parameters into an `Object[]`, invokes the wrapped `Lyric$Lambda`, and
// adapts the boxed result back to the SAM's return type (unbox / checkcast /
// discard-for-void).  One adapter class is synthesized per (package, target
// interface) pair and reused across call sites.
// Deterministic adapter class name for a target interface within a package:
// `<pkg>$Sam$<mangled iface>` (e.g. `Pkg$Sam$java_lang_Runnable`).  `$Sam$`
// cannot collide with user types (`$` is not a Lyric identifier character) or
// with the `$Lambda$<n>` closure names.
func samAdapterClassName(pkgName: in String, ifaceBin: in String): String {
  pkgName + "$Sam$" + ifaceBin.replace("/", "_").replace("$", "_")
}

// Append the return-adaptation instructions for a SAM adapter body: the boxed
// `Object` result of `Lyric$Lambda.invoke` is on the stack; convert it to the
// SAM method's declared return type and return it.  Numeric primitives unbox
// through `java.lang.Number` (a Lyric lambda may box any numeric width — e.g.
// an `Int`-producing body yields `Integer` even where the SAM declares long).
func emitSamAdapterReturn(body: in List[LInsn], retTy: in JvmType): Unit {
  match retTy {
    case JVoid -> {
      body.add(LPop)
      body.add(LReturn)
    }
    case JBoolean -> {
      body.add(LCheckcast(className = "java/lang/Boolean"))
      body.add(LUnboxBool)
      body.add(LIreturn)
    }
    case JChar -> {
      body.add(LCheckcast(className = "java/lang/Character"))
      body.add(LUnboxChar)
      body.add(LIreturn)
    }
    case JInt -> emitSamNumberReturn(body, "intValue", JInt)
    case JLong -> emitSamNumberReturn(body, "longValue", JLong)
    case JFloat -> emitSamNumberReturn(body, "floatValue", JFloat)
    case JDouble -> emitSamNumberReturn(body, "doubleValue", JDouble)
    case JByte -> emitSamNumberReturn(body, "byteValue", JByte)
    case JShort -> emitSamNumberReturn(body, "shortValue", JShort)
    case JRef(cls) -> {
      if cls != "java/lang/Object" {
        body.add(LCheckcast(className = cls))
      }
      body.add(LAreturn)
    }
    case JArray(_) -> {
      // CONSTANT_Class entries for array types carry the descriptor form.
      body.add(LCheckcast(className = jvmTypeToDescStr(retTy)))
      body.add(LAreturn)
    }
  }
}

func emitSamNumberReturn(body: in List[LInsn], accessor: in String, retPrim: in JvmType): Unit {
  body.add(LCheckcast(className = "java/lang/Number"))
  val ps: List[JvmType] = newList()
  body.add(LInvokevirtual(owner = "java/lang/Number", name = accessor, params = ps, ret = retPrim))
  emitReturn(body, retPrim)
}

// Ensure the adapter class bridging `Lyric$Lambda` to `ifaceBin`'s SAM method
// exists in the package's closure accumulator (the same synthesis channel
// lambda closures use — `lowerClosure` is shape-agnostic), and return its
// class name.  The adapter holds the wrapped `Lyric$Lambda` in a ctor-bound
// capture field; its SAM method body is straight-line (no branch targets, so
// the uniform StackMapTable generation is trivially satisfied).
func ensureSamAdapterClass(ctx: in FuncCtx, ifaceBin: in String, sam: in ClassMethod): String {
  val adapterClass = samAdapterClassName(ctx.pkgName, ifaceBin)
  var ei = 0
  while ei < ctx.closureAcc.count {
    if ctx.closureAcc[ei].closureClass == adapterClass {
      return adapterClass
    }
    ei = ei + 1
  }
  ctx.closureAcc.add(buildSamAdapterClosure(ctx.pkgName, ifaceBin, sam))
  adapterClass
}

// The adapter class bridging `Lyric$Lambda` to `ifaceBin`'s SAM method, named for the package: its SAM method boxes the
// typed parameters into an `Object[]`, invokes the wrapped lambda held in a capture field, and adapts the boxed result.
func buildSamAdapterClosure(pkgName: in String, ifaceBin: in String, sam: in ClassMethod): LClosure {
  val adapterClass = samAdapterClassName(pkgName, ifaceBin)
  val lambdaIface = lambdaIfaceName()
  val paramDescs = parseDescriptorParams(sam.descriptor)
  val retTy = descStrToJvmType(returnDescFromMethodDesc(sam.descriptor))
  val paramTys: List[JvmType] = newList()
  var pi = 0
  while pi < paramDescs.count {
    paramTys.add(descStrToJvmType(paramDescs[pi]))
    pi = pi + 1
  }
  val captures: List[LClosureCapture] = newList()
  captures.add(LClosureCapture(captureName = "__lyric_sam_target", captureType = JRef(className = lambdaIface)))

  val body: List[LInsn] = newList()
  body.add(LAload(slot = 0))
  body.add(LGetfield(owner = adapterClass, name = "__lyric_sam_target", t = JRef(className = lambdaIface)))
  body.add(LIconst(v = paramTys.count))
  body.add(LAnewarray(className = "java/lang/Object"))
  // Slot 0 is `this`; SAM params follow (long/double occupy two slots).
  var slot = 1
  var bi = 0
  while bi < paramTys.count {
    val pty = paramTys[bi]
    body.add(LDup)
    body.add(LIconst(v = bi))
    emitLoad(body, slot, pty)
    boxIfNeeded(body, pty)
    body.add(LAastore)
    val pw = match pty { case JLong -> 2; case JDouble -> 2; case _ -> 1 }
    slot = slot + pw
    bi = bi + 1
  }
  val invPs: List[JvmType] = newList()
  invPs.add(JArray(elem = JRef(className = "java/lang/Object")))
  body.add(
    LInvokeinterface(
      owner = lambdaIface,
      name = lambdaIfaceMethod(),
      params = invPs,
      ret = JRef(className = "java/lang/Object"),
      argCount = 2
    )
  )
  emitSamAdapterReturn(body, retTy)

  LClosure(
    closureClass = adapterClass,
    ifaceClass = ifaceBin,
    ifaceMethod = sam.name,
    captures = captures,
    methodParams = paramTys,
    methodRet = retTy,
    bodyInsns = body,
    bodyMaxLocals = 0,
    extraMethods = newList()
  )
}

// Wrap the `Lyric$Lambda` value on top of the stack in the adapter class for
// `ifaceBin`, leaving an instance of the target functional interface.  The
// lambda is stashed to a temp slot so the `new; dup; aload; invokespecial`
// construction sequence runs on a clean stack top.
func emitSamAdapterWrap(ctx: in FuncCtx, insns: in List[LInsn], ifaceBin: in String, sam: in ClassMethod): Unit {
  val lambdaIface = lambdaIfaceName()
  val adapterClass = ensureSamAdapterClass(ctx, ifaceBin, sam)
  val tmp = allocSlot(ctx, "__sam_tmp_" + freshLabel(ctx), JRef(className = lambdaIface))
  insns.add(LAstoreAs(slot = tmp, className = lambdaIface))
  insns.add(LNew(className = adapterClass))
  insns.add(LDup)
  insns.add(LAload(slot = tmp))
  val ctorPs: List[JvmType] = newList()
  ctorPs.add(JRef(className = lambdaIface))
  insns.add(LInvokespecial(owner = adapterClass, name = "<init>", params = ctorPs, ret = JVoid))
}

func emitFfiCoerce(ctx: in FuncCtx, insns: in List[LInsn], fromDesc: in String, toDesc: in String): Unit {
  if fromDesc == toDesc {
    return ()
  }
  // Lyric lambda → JDK functional-interface parameter: wrap in the synthesized
  // SAM adapter (the score-8 arm in `scoreParam`).  A target whose metadata is
  // unavailable (or that is not a functional interface — only reachable through
  // the permissive no-metadata score) is left untouched, preserving the legacy
  // behavior for that configuration.
  if toDesc.startsWith("L") and toDesc != "Ljava/lang/Object;" and fromDesc == "L" + lambdaIfaceName() + ";" {
    val ifaceBin = refDescToBinary(toDesc)
    match findSamMethod(ctx.autoFfi, ifaceBin) {
      case Some(sam) -> emitSamAdapterWrap(ctx, insns, ifaceBin, sam)
      case None -> ()
    }
    return ()
  }
  // Primitive → Object parameter: box (the score-2 arm in scoreParamMatch).
  if toDesc == "Ljava/lang/Object;" {
    val fromTy = descStrToJvmType(fromDesc)
    match fromTy {
      case JRef(_) -> ()
      case JArray(_) -> ()
      case _ -> {
        boxIfNeeded(insns, fromTy)
        return ()
      }
    }
  }
  if fromDesc == "I" {
    if toDesc == "J" {
      insns.add(LI2l)
      return ()
    }
    if toDesc == "D" {
      insns.add(LI2d)
      return ()
    }
    if toDesc == "F" {
      insns.add(LI2f)
      return ()
    }
  }
  if fromDesc == "J" {
    if toDesc == "D" {
      insns.add(LL2d)
      return ()
    }
    if toDesc == "F" {
      insns.add(LL2f)
      return ()
    }
  }
  if fromDesc == "F" {
    if toDesc == "D" {
      insns.add(LF2d)
      return ()
    }
  }
  // byte/short/char widening (#6769): the value is already on the operand
  // stack as a full `int` (the JVM has no narrower integral stack slot — see
  // `scoreParamMatch`'s widening-arm comment), so widening to `short`/`int`
  // itself needs no bytecode at all (falls through, matching the `fromDesc ==
  // toDesc` early-return's no-op shape); only widening past `int` to
  // `long`/`float`/`double` needs the same `i2l`/`i2d`/`i2f` conversion
  // bytecode the `fromDesc == "I"` arm above emits.
  if fromDesc == "B" or fromDesc == "S" or fromDesc == "C" {
    if toDesc == "J" {
      insns.add(LI2l)
      return ()
    }
    if toDesc == "D" {
      insns.add(LI2d)
      return ()
    }
    if toDesc == "F" {
      insns.add(LI2f)
      return ()
    }
  }
  // Lyric slice (`[Ljava/lang/Object;`) → any JDK primitive array.  The
  // source array reference is on the operand stack; `emitUnboxObjectArray`
  // replaces it with a freshly-built primitive array copy (element-copy
  // loop with per-element unboxing, generalized from the byte-only loop this
  // replaced to all 8 JVM primitive array element types).
  if fromDesc == "[Ljava/lang/Object;" {
    match descStrToJvmType(toDesc) {
      case JArray(elemTy) -> {
        if isJvmPrimitiveElemType(elemTy) {
          emitUnboxObjectArray(ctx, insns, elemTy)
          return ()
        }
        match elemTy {
          case JRef(cls) -> if cls != "java/lang/Object" { emitNarrowObjectArray(ctx, insns, cls); return () }
          case _ -> ()
        }
      }
      case _ -> ()
    }
  }
}

// Replace the Lyric slice (`[Ljava/lang/Object;`) on the operand stack with a
// copy typed `cls[]`, for a JDK parameter of that array type (`URL[]` of
// `new URLClassLoader(URL[], ClassLoader)`).  `ffiScoreDescFor` scores such a
// call only when the slice's declared element type is `cls` itself, so each
// element `checkcast` holds by construction.
func emitNarrowObjectArray(ctx: in FuncCtx, insns: in List[LInsn], cls: in String): Unit {
  val srcSlot = allocSlot(ctx, "__ffi_arr_src_" + freshLabel(ctx), JArray(elem = JRef(className = "java/lang/Object")))
  val dstSlot = allocSlot(ctx, "__ffi_arr_dst_" + freshLabel(ctx), JArray(elem = JRef(className = cls)))
  val idxSlot = allocSlot(ctx, "__ffi_arr_idx_" + freshLabel(ctx), JInt)
  val lenSlot = allocSlot(ctx, "__ffi_arr_len_" + freshLabel(ctx), JInt)
  val loopL = freshLabel(ctx)
  val endL = freshLabel(ctx)
  insns.add(LAstoreAs(slot = srcSlot, className = "[Ljava/lang/Object;"))
  insns.add(LAload(slot = srcSlot))
  insns.add(LArraylength)
  insns.add(LAnewarray(className = cls))
  insns.add(LAstoreAs(slot = dstSlot, className = "[L" + cls + ";"))
  insns.add(LAload(slot = srcSlot))
  insns.add(LArraylength)
  insns.add(LIstore(slot = lenSlot))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = idxSlot))
  insns.add(LLabel(name = loopL))
  insns.add(LIload(slot = idxSlot))
  insns.add(LIload(slot = lenSlot))
  insns.add(LIfIcmpge(label = endL))
  insns.add(LAload(slot = dstSlot))
  insns.add(LIload(slot = idxSlot))
  insns.add(LAload(slot = srcSlot))
  insns.add(LIload(slot = idxSlot))
  insns.add(LAaload)
  insns.add(LCheckcast(className = cls))
  insns.add(LAastore)
  insns.add(LIinc(slot = idxSlot, delta = 1))
  insns.add(LGoto(label = loopL))
  insns.add(LLabel(name = endL))
  insns.add(LAload(slot = dstSlot))
}

// Coerce the value on top of the stack (statically `fromTy`) to `toTy`.  Used
// at call/construction argument boundaries where a value of erased static type
// (`Object`, e.g. a tuple element bound by `PTuple`) must satisfy a declared
// primitive or reference parameter type: a boxed primitive is checkcast to its
// wrapper and unboxed; a reference is narrowed with checkcast.  A no-op when the
// value already has the target representation.
func coerceArgTo(insns: in List[LInsn], fromTy: in JvmType, toTy: in JvmType): Unit {
  val fromRef = isRefJvm(fromTy)
  match toTy {
    case JInt -> {
      if fromRef {
        insns.add(LCheckcast(className = "java/lang/Integer"))
        insns.add(LUnboxInt)
      } else {
        // A Byte source widening into an Int slot re-masks so a non-canonical
        // signed byte never leaks into int arithmetic (see maskByteUnsigned).
        match fromTy {
          case JByte -> maskByteUnsigned(insns)
          case _ -> ()
        }
      }
    }
    case JLong -> {
      if fromRef {
        insns.add(LCheckcast(className = "java/lang/Long"))
        insns.add(LUnboxLong)
      } else {
        // Primitive widening into a Long slot (mirrors the JDouble arm):
        // an int-like value widens with i2l.  Without it `value = 0` on an
        // `out Long` parameter left a one-slot int for a two-slot lstore —
        // operand-stack underflow at verification.
        match fromTy {
          case JInt -> insns.add(LI2l)
          case JByte -> {
            maskByteUnsigned(insns)
            insns.add(LI2l)
          }
          case JChar -> insns.add(LI2l)
          case JShort -> insns.add(LI2l)
          case _ -> ()
        }
      }
    }
    case JDouble -> {
      if fromRef {
        insns.add(LCheckcast(className = "java/lang/Double"))
        insns.add(LUnboxDouble)
      } else {
        // Primitive widening into a Double slot: a Float value widens with f2d;
        // int-like values widen with i2f then f2d (the JVM has no direct i2d on
        // the int subset other than i2d, so use it directly); long with l2d.
        match fromTy {
          case JFloat -> insns.add(LF2d)
          case JInt -> insns.add(LI2d)
          case JByte -> {
            maskByteUnsigned(insns)
            insns.add(LI2d)
          }
          case JChar -> insns.add(LI2d)
          case JShort -> insns.add(LI2d)
          case JLong -> insns.add(LL2d)
          case _ -> ()
        }
      }
    }
    case JFloat -> {
      if fromRef {
        insns.add(LCheckcast(className = "java/lang/Float"))
        insns.add(LUnboxFloat)
      } else {
        // Primitive coercion into a Float slot: a Double narrows with d2f;
        // int-like / long values convert with i2f / l2f.
        match fromTy {
          case JDouble -> insns.add(LD2f)
          case JInt -> insns.add(LI2f)
          case JByte -> {
            maskByteUnsigned(insns)
            insns.add(LI2f)
          }
          case JChar -> insns.add(LI2f)
          case JShort -> insns.add(LI2f)
          case JLong -> insns.add(LL2f)
          case _ -> ()
        }
      }
    }
    case JBoolean -> {
      if fromRef {
        insns.add(LCheckcast(className = "java/lang/Boolean"))
        insns.add(LUnboxBool)
      }
    }
    case JByte -> {
      if fromRef {
        // The boxed value may be Byte OR Integer (an int literal stored into
        // a Byte-typed position boxes as Integer): unbox through
        // Number.intValue, then mask to the canonical unsigned form — `i2b`
        // here produced the SIGNED byte, one of the two clashing in-slot
        // representations docs/59 §4.3 flags (see maskByteUnsigned).
        insns.add(LCheckcast(className = "java/lang/Number"))
        val nbcPs: List[JvmType] = newList()
        insns.add(LInvokevirtual(owner = "java/lang/Number", name = "intValue", params = nbcPs, ret = JInt))
        maskByteUnsigned(insns)
      } else {
        // An int-like value narrowing into a Byte slot wraps to 0..255 (the
        // unsigned-wrap semantics MSIL's `conv.u1` applies).
        match fromTy {
          case JInt -> maskByteUnsigned(insns)
          case JChar -> maskByteUnsigned(insns)
          case JShort -> maskByteUnsigned(insns)
          case _ -> ()
        }
      }
    }
    case JChar -> {
      if fromRef {
        insns.add(LCheckcast(className = "java/lang/Character"))
        insns.add(LUnboxChar)
      }
    }
    case JRef(toCls) -> {
      match fromTy {
        // Lyric Unit (`()`) lowers to JVoid: nothing on the stack.  A
        // Unit-typed argument flowing into a reference slot must push `null`
        // so the JVM sees a value for the parameter (#1722 / Ok(()) pattern).
        case JVoid -> insns.add(LAconstNull)
        case JRef(fromCls) -> {
          if not (fromCls == toCls) and not (toCls == "java/lang/Object") {
            insns.add(LCheckcast(className = toCls))
          }
        }
        case JArray(_) -> ()
        // A primitive value flowing into a reference slot (e.g. an `Int` payload
        // of a generic case field erased to `Object`) must be boxed so the
        // verifier accepts the `Ljava/lang/Object;` store.  Match-extraction
        // later checkcasts + unboxes back to the binding's concrete type.
        case _ -> boxIfNeeded(insns, fromTy)
      }
    }
    case JArray(elemTy) -> {
      // A list value (an `EList` literal or any List-typed expression) flowing
      // into an erased `slice[T]` parameter (`[Ljava/lang/Object;`) must be
      // converted: an ArrayList is not assignable to an array and fails
      // verification at class load (#4700).  `ArrayList.toArray()` yields the
      // `Object[]` the slice ABI expects.  A value already of array type
      // needs no conversion (JVM ref-array covariance).
      //
      // When `toTy`'s element type is narrower than `Object` (an extern-
      // interface impl's slice[ExternType] return, #6970 review follow-up on
      // #5931), the no-arg `toArray()` overload is not enough: its erased
      // return type is always `Object[]`, which the JVM verifier will not
      // accept where the narrower array type is required by the method
      // descriptor. `Collection.toArray(T[])`'s erased descriptor is also
      // `([Ljava/lang/Object;)[Ljava/lang/Object;`, but passing a real
      // zero-length `T[]` makes the RUNTIME result actually be a `T[]`
      // (the JDK allocates a fresh correctly-typed array whenever the
      // supplied one is too small); a `checkcast` after the call narrows the
      // verifier's STATIC tracked type to match what's truly on the heap.
      match fromTy {
        case JRef(fromCls) -> {
          if fromCls == "java/util/ArrayList" {
            match elemTy {
              case JRef(elemCls) -> {
                if elemCls == "java/lang/Object" {
                  val taPs: List[JvmType] = newList()
                  insns.add(
                    LInvokevirtual(
                      owner = "java/util/ArrayList",
                      name = "toArray",
                      params = taPs,
                      ret = JArray(elem = JRef(className = "java/lang/Object"))
                    )
                  )
                } else {
                  insns.add(LIconst(v = 0))
                  insns.add(LAnewarray(className = elemCls))
                  val taPs2: List[JvmType] = newList()
                  taPs2.add(JArray(elem = JRef(className = "java/lang/Object")))
                  insns.add(
                    LInvokevirtual(
                      owner = "java/util/ArrayList",
                      name = "toArray",
                      params = taPs2,
                      ret = JArray(elem = JRef(className = "java/lang/Object"))
                    )
                  )
                  insns.add(LCheckcast(className = "[L" + elemCls + ";"))
                }
              }
              case _ -> {
                val taPs3: List[JvmType] = newList()
                insns.add(
                  LInvokevirtual(
                    owner = "java/util/ArrayList",
                    name = "toArray",
                    params = taPs3,
                    ret = JArray(elem = JRef(className = "java/lang/Object"))
                  )
                )
              }
            }
          } else if isJvmPrimitiveElemType(elemTy) {
            // An erased value (a generic slot, a tuple element, a `List`
            // element) that is really a primitive `array[N, T]` (#8041).
            insns.add(LCheckcast(className = typeDescriptor(toTy)))
          }
        }
        case _ -> ()
      }
    }
    case _ -> ()
  }
}

// Lower a method call on a receiver: recv.memberName(args...).
// Numeric / character primitives accepted by the conversion intrinsics
// (`.toInt()` etc., #1901).  `JBoolean` is excluded — not a numeric type.
func isNumericJvm(ty: in JvmType): Bool {
  match ty {
    case JByte -> true
    case JChar -> true
    case JShort -> true
    case JInt -> true
    case JLong -> true
    case JFloat -> true
    case JDouble -> true
    case _ -> false
  }
}

// Zero-extend a JVM `byte` to its unsigned Lyric value (`& 0xFF`).
//
// CANONICAL `JByte` FORM (docs/59 §4.3): a `JByte`-typed stack value or local
// slot always holds the MASKED-UNSIGNED int 0..255 — matching MSIL's `conv.u1`
// semantics and the language's unsigned Byte.  Every producer whose raw JVM
// result is the SIGNED byte (unboxing, `baload`, `getfield`/`getstatic` of a
// byte field, an FFI call returning `B`) re-masks with this helper at the
// boundary; `.toByte()` masks its narrowing directly.  The one place a signed
// byte is deliberately reconstructed is boxing (`LBoxByte` narrows with `i2b`
// before `Byte.valueOf` — the wrapper's invariant, not ours); the matching
// unbox paths mask straight back to canonical.  Consumers (comparisons via
// `reconcileCmpOperands`, widenings, stringification) also re-mask
// defensively, so a producer missed by canonicalization degrades to a
// redundant `& 0xFF`, never to a sign-flipped value.
func maskByteUnsigned(insns: in List[LInsn]): Unit {
  insns.add(LIconst(v = 255))
  insns.add(LIand)
}

// Box a `.append`/slice-mutation scalar argument into the array's erased
// `Object[]` element slot, widening it to the receiver's TRUE declared
// numeric element type first when known (#5257): every `slice[T]` erases
// uniformly to `JArray(Object)` on the JVM, so boxing the argument against
// `erasedElemTy` alone boxes it as whatever its OWN natural type is (`Integer`
// for a plain `Int` literal) regardless of the receiver's real element type —
// a `slice[Long]` ends up holding a mix of `Long`- and `Integer`-boxed
// elements once M6 numeric widening lets an `Int` argument satisfy a `Long`
// parameter. `declaredElemTy` (from `indexedElemTypeOverride`, the same
// bare-name/field declared-type registry `EIndex` narrowing already
// consults) supplies the true target when the receiver resolves to a
// tracked local/param/field; a reference-typed argument (already erased —
// e.g. relayed from another `Object`-typed slot) or an unresolved declared
// type falls back to the prior erased-target boxing unchanged.
func coerceScalarToSliceElem(
  insns: in List[LInsn],
  argTy: in JvmType,
  declaredElemTy: in JvmType,
  erasedElemTy: in JvmType,
): Unit {
  // Only a genuine widening (`canWidenPrimitiveJvm`) converts: `coerceArgTo`
  // has no narrowing arms, so a value wider than `declaredElemTy` (which an
  // inferred slot type can undershoot, #7790) is boxed as its own type
  // rather than left unconverted under the narrower box.
  if (not isRefJvm(argTy)) and isNumericJvm(declaredElemTy) and canWidenPrimitiveJvm(argTy, declaredElemTy) {
    coerceArgTo(insns, argTy, declaredElemTy)
    boxIfNeeded(insns, declaredElemTy)
  } else {
    coerceArgTo(insns, argTy, erasedElemTy)
  }
}

// Whether a value of primitive type `from` converts losslessly to `to` by a
// conversion `coerceArgTo` emits (or needs none): identity, `Byte`/`Char`/
// `Short` into `Int`, any integral type into `Long`, and any integral or
// `Float` value into `Float`/`Double` (#7790).  Every other pair — a
// narrowing, or a cross-kind pair `coerceArgTo` does not convert — is false.
func canWidenPrimitiveJvm(from: in JvmType, to: in JvmType): Bool {
  val intLike = match from {
    case JByte -> true
    case JChar -> true
    case JShort -> true
    case JInt -> true
    case _ -> false
  }
  match to {
    case JInt -> intLike or isJvmIntTy(from)
    case JLong -> intLike or isJvmLongTy(from)
    case JFloat -> intLike or isJvmLongTy(from) or isJvmFloatTy(from)
    case JDouble -> intLike or isJvmLongTy(from) or isJvmFloatTy(from) or isJvmDoubleTy(from)
    case _ -> jvmSimpleTypeEq(from, to)
  }
}

func isJvmIntTy(t: in JvmType): Bool {
  match t {
    case JInt -> true
    case _ -> false
  }
}

func isJvmLongTy(t: in JvmType): Bool {
  match t {
    case JLong -> true
    case _ -> false
  }
}

func isJvmFloatTy(t: in JvmType): Bool {
  match t {
    case JFloat -> true
    case _ -> false
  }
}

func isJvmDoubleTy(t: in JvmType): Bool {
  match t {
    case JDouble -> true
    case _ -> false
  }
}
