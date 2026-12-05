//! jvm/codegen/04_calls.l — Jvm.Codegen: call lowering.
//!
//! Part of the Jvm.Codegen package (split from codegen.l; see docs/44 J0).
//! Std.Jvm.catch intrinsic, @externTarget call-site lowering, builtin/general/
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
// §5h. Std.Jvm.catch intrinsic.
// ─────────────────────────────────────────────────────────────────────────────
// Macroexpand `Std.Jvm.catch({ -> body })` to an inline try-catch.
// The lambda body is lowered as a block expression; on success the result is
// wrapped in Result$Ok; on java.lang.Exception the caught reference (which IS
// the JvmException value — no wrapper needed) is placed in Result$Err.
//
// Limitation: the lambda body must not contain an explicit `return` statement.
// Such a return would exit the enclosing method rather than the try block,
// breaking the try-catch semantics.  Typical usage is a single call expression
// and is always safe.
func lowerCatchIntrinsic(ctx: in FuncCtx, insns: in List[LInsn], lambdaBody: in Block): JvmType {
  val tryStartL = freshLabel(ctx)
  val tryEndL = freshLabel(ctx)
  val catchStartL = freshLabel(ctx)
  val afterL = freshLabel(ctx)

  val resultSlot = allocSlot(ctx, "__catch_result_" + freshLabel(ctx), JRef(className = "java/lang/Object"))
  val exSlot = allocSlot(ctx, "__catch_ex_" + freshLabel(ctx), JRef(className = "java/lang/Object"))

  // Class names for Result cases as compiled from Std.Core
  // (pkgName="Std/Core", union="Result", cases "Ok" and "Err").
  val okClass = "Std/Core/Result$Ok"
  val errClass = "Std/Core/Result$Err"

  // ── try body ────────────────────────────────────────────────────────────────
  insns.add(LLabel(name = tryStartL))
  val bodyTy = lowerBlockExpr(ctx, insns, lambdaBody)
  match bodyTy {
    case JVoid -> insns.add(LAconstNull)  // Unit result: represent as null
    case _ -> boxIfNeeded(insns, bodyTy)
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

  // ── catch handler ────────────────────────────────────────────────────────────
  // java/lang/Exception is on the stack; JvmException is a direct alias so the
  // caught reference is the JvmException value — no wrapping needed.
  insns.add(LLabel(name = catchStartL))
  insns.add(LAstore(slot = exSlot))
  insns.add(LNew(className = errClass))
  insns.add(LDup)
  insns.add(LAload(slot = exSlot))
  val errPs: List[JvmType] = newList()
  errPs.add(JRef(className = "java/lang/Object"))
  insns.add(LInvokespecial(owner = errClass, name = "<init>", params = errPs, ret = JVoid))
  insns.add(LGoto(label = afterL))

  // ── exception table entry ────────────────────────────────────────────────────
  insns.add(
    LTryCatch(
      startLabel = tryStartL,
      endLabel = tryEndL,
      handlerLabel = catchStartL,
      catchClass = "java/lang/Exception"
    )
  )

  insns.add(LLabel(name = afterL))

  JRef(className = "java/lang/Object")
}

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
        // `Lyric.Mono` generic-inference gap, unrelated to this fix's own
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

// ─────────────────────────────────────────────────────────────────────────────
// §5j. Builtin and general call lowering.
// ─────────────────────────────────────────────────────────────────────────────
func lowerCall(ctx: in FuncCtx, insns: in List[LInsn], fn: in Expr, args: in List[CallArg]): JvmType {
  // A bare call of a function-typed field the middle end spelled
  // `self.<field>(args)` (#8264) lowers as the bare call always has.
  match fn.kind {
    case EMember(recv, name) -> match implicitSelfFieldTypeJvm(ctx, recv, name) {
      case Some(_) -> return lowerSelfFieldLambdaInvoke(ctx, insns, name, args)
      case None -> ()
    }
    case _ -> ()
  }
  // Resolve the function name from the callee expression.
  match fn.kind {
    case EPath(path) -> {
      val funcName = lastSegment(path)
      // Structured concurrency (D119 S4 / D120): the compiler-synthesized close
      // intrinsic emitted by `scope { }` lowering.  Its single argument is the
      // executor local; emit `ExecutorService.close()` on it (blocks until every
      // submitted task terminates).  Intercepted before name resolution because
      // no real function of this reserved `__lyric_`-prefixed name exists.
      if path.segments.count == 1 and funcName == jvmCloseExecutorIntrinsic() {
        lowerCloseExecutorIntrinsic(ctx, insns, args)
      } else if path.segments.count == 1 and isLambdaLocal(ctx, funcName) {
        lowerLambdaInvoke(ctx, insns, funcName, args)
      } else if path.segments.count == 1 and isLambdaSelfField(ctx, funcName, args.count) {
        lowerSelfFieldLambdaInvoke(ctx, insns, funcName, args)
      } else {
        lowerBuiltinOrStaticCall(ctx, insns, funcName, path, args)
      }
    }
    case ETypeApp(innerFn, targs) -> {
      val intrinsic = match innerFn.kind {
        case EPath(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }
        case _ -> ""
      }
      match primitiveArrayTypeArg(ctx, targs) {
        case Some(elem) -> if intrinsic == arrayFillIntrinsic() and args.count == 1 {
          lowerPrimitiveArrayFill(ctx, insns, elem, targs, args[0])
        } else if intrinsic == arrayCopyIntrinsic() and args.count == 1 {
          lowerPrimitiveArrayCopy(ctx, insns, elem, args[0])
        } else if intrinsic == arrayOfIntrinsic() {
          lowerPrimitiveArrayOf(ctx, insns, elem, args)
        } else {
          lowerCall(ctx, insns, innerFn, args)
        }
        case None -> lowerCall(ctx, insns, innerFn, args)
      }
    }
    case EMember(recv, memberName) -> {
      lowerMethodCall(ctx, insns, recv, memberName, args, methodCallSiteKey(fn))
    }
    case EParen(inner) -> {
      lowerCall(ctx, insns, inner, args)
    }
    case _ -> {
      // Chained call: the callee is itself an arbitrary expression (most
      // commonly another `ECall`, e.g. `makeGreeter()()`) that evaluates to
      // a function value at runtime rather than a bare name naming a local
      // slot. Lower it exactly like `lowerLambdaInvoke` invokes a named
      // lambda local — push the callee value, checkcast to the shared
      // functional interface, pack the (boxed) args into an `Object[]`, and
      // `invokeinterface invoke(...)` — except the callee value comes from
      // evaluating `fn` in place instead of loading a local slot (#6392).
      // Without this, the callee was never lowered at all — the entire
      // sub-expression's bytecode was dropped, producing a `VerifyError`
      // (operand stack underflow).
      lowerCallOnExprResult(ctx, insns, fn, args)
    }
  }
}

// Shared invoke tail (#6396): ASSUMES a lambda/closure value implementing the
// package's shared functional interface has already been pushed onto the
// operand stack (a named local's `LAload`, or an arbitrary expression's
// `lowerExpr` — the only difference between `lowerLambdaInvoke` and
// `lowerCallOnExprResult` below). Checkcasts to the iface, packs the (boxed)
// args into an `Object[]`, and `invokeinterface`s `invoke([Ljava/lang/Object;)
// Ljava/lang/Object;`, which always leaves a raw `Object` on the stack
// (#5563 item 2).
//
// `retType` is the closure's real STATIC return type when the caller could
// recover one (`closureInvokeRetType`, #6398) — e.g. `Int` for a call chain
// rooted at `func makeAdder(x: Int): (Int) -> Int`. When `Some`, the invoke
// result is coerced to it here (mirroring `coerceArgTo`'s existing unboxing
// idiom) so the RETURNED JvmType is the real primitive/reference type, not
// `Object` — every downstream consumer (arithmetic, comparison, further
// calls) then sees a properly-typed value instead of two indistinguishable
// erased `Object`s, which previously mis-dispatched `+` on two such chained
// invokes to string concatenation (#6398). `None` preserves the pre-existing
// behaviour: return raw `Object` and let the surrounding expression narrow it
// (still correct whenever at least one OTHER operand anchors the numeric
// type, e.g. `makeAdder(5)(10) + 1`).
func lowerLambdaInvokeTail(
  ctx: in FuncCtx, insns: in List[LInsn], args: in List[CallArg], retType: in Option[JvmType]
): JvmType {
  val ifaceName = lambdaIfaceName()
  insns.add(LCheckcast(className = ifaceName))
  insns.add(LIconst(v = args.count))
  insns.add(LAnewarray(className = "java/lang/Object"))
  var i = 0
  while i < args.count {
    insns.add(LDup)
    insns.add(LIconst(v = i))
    val aTy = lowerCallArg(ctx, insns, args[i])
    boxIfNeeded(insns, aTy)
    insns.add(LAastore)
    i = i + 1
  }
  val invPs: List[JvmType] = newList()
  invPs.add(JArray(elem = JRef(className = "java/lang/Object")))
  // invokeinterface arg-count = receiver(1) + the Object[](1) = 2.
  insns.add(
    LInvokeinterface(
      owner = ifaceName,
      name = lambdaIfaceMethod(),
      params = invPs,
      ret = JRef(className = "java/lang/Object"),
      argCount = 2
    )
  )
  match retType {
    case Some(rt) -> {
      match rt {
        // A Unit-returning closure still pushes SOME boxed placeholder Object
        // per the uniform invoke ABI; `coerceArgTo` has no JVoid target arm
        // (it is a no-op there), so an explicit pop is needed to keep the
        // caller's declared-Unit expectation stack-balanced.
        case JVoid -> {
          insns.add(LPop)
          JVoid
        }
        case _ -> {
          coerceArgTo(insns, JRef(className = "java/lang/Object"), rt)
          rt
        }
      }
    }
    case None -> JRef(className = "java/lang/Object")
  }
}

// Invoke a function value produced by evaluating `fn` (an arbitrary
// expression, not a named local slot) — the chained-call counterpart of
// `lowerLambdaInvoke` below (#6392). Same functional-interface `invoke`
// sequence (`lowerLambdaInvokeTail`); the callee is pushed by lowering `fn`
// instead of `LAload`ing a tracked slot. `closureInvokeRetType` (#6398)
// recovers the real return type when `fn` is a call chain rooted at a
// known same-package top-level function, so the invoke result is unboxed
// here rather than left ambiguous for the consuming expression to guess at.
func lowerCallOnExprResult(ctx: in FuncCtx, insns: in List[LInsn], fn: in Expr, args: in List[CallArg]): JvmType {
  lowerExpr(ctx, insns, fn)
  lowerLambdaInvokeTail(ctx, insns, args, closureInvokeRetType(ctx, fn))
}

// Recover the real STATIC return type of invoking the function value that
// `fn` evaluates to (#6398), when `fn` is itself a call to a known top-level
// function whose OWN declared return type is function-shaped
// (`func makeAdder(x: Int): (Int) -> Int`) — the shape a chained call
// (`makeAdder(1)(2)`) produces as the outer call's callee.  The callee binds
// like any call (`resolveGeneralFuncSig`).  Returns `None` for any other callee
// shape (an index expression, a member-returning-a-function, a multi-segment
// path, a callee that isn't a known function, or a return type that isn't
// function-shaped) — callers fall back to the pre-existing raw-`Object`
// behaviour.
func closureInvokeRetType(ctx: in FuncCtx, fn: in Expr): Option[JvmType] {
  match fn.kind {
    case EParen(inner) -> closureInvokeRetType(ctx, inner)
    case ECall(callee, callArgs) -> {
      match callee.kind {
        case EPath(p) -> {
          if p.segments.count == 1 {
            match resolveGeneralFuncSig(ctx, p.segments[0], p, callArgs.count) {
              case Some(sig) -> sig.closureRetTy
              case None -> None
            }
          } else {
            None
          }
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

// Emit `<execLocal>.close()` for the `scope { }` close intrinsic (D119 S4 /
// D120).  The single positional argument is an `EPath` naming the executor
// local; load it and `invokeinterface ExecutorService.close()` (default method,
// JDK 19+), which performs an orderly shutdown and blocks until every submitted
// task terminates.  Returns `JVoid` (the `defer` body discards it).
func lowerCloseExecutorIntrinsic(ctx: in FuncCtx, insns: in List[LInsn], args: in List[CallArg]): JvmType {
  val execTy = JRef(className = "java/util/concurrent/ExecutorService")
  if args.count == 1 {
    val argExpr = match args[0] { case CAPositional(e) -> e; case CANamed(_, e, _) -> e }
    match argExpr.kind {
      case EPath(p) -> {
        val nm = lastSegment(p)
        match lookupSlot(ctx, nm) {
          case Some(s) -> {
            emitLoad(insns, s, execTy)
            insns.add(
              LInvokeinterface(
                owner = "java/util/concurrent/ExecutorService",
                name = "close",
                params = newList(),
                ret = JVoid,
                argCount = 1
              )
            )
          }
          case None -> panic(
            "Jvm.Codegen: scope close intrinsic references unknown executor local '" + nm + "' (unreachable)"
          )
        }
      }
      case _ -> panic("Jvm.Codegen: scope close intrinsic argument is not an executor local path (unreachable)")
    }
  }
  JVoid
}

// True when `name` is a local/param slot holding a lambda (closure) value: a
// slot typed as the package's shared `Lyric$Lambda` interface (a `val f =
// (x) -> …` binding) or as the erased `Object` (a higher-order-function
// parameter declared `(…) -> R`, which `typeExprToJvm` maps to `Object`).  A
// matching local shadows any static function of the same name, so a call on it
// must dispatch through the functional interface rather than `invokestatic`.
func isLambdaLocal(ctx: in FuncCtx, name: in String): Bool {
  match lookupSlot(ctx, name) {
    case Some(_) -> {
      val ifaceName = lambdaIfaceName()
      match lookupType(ctx, name) {
        case Some(t) -> match t { case JRef(cls) -> cls == ifaceName or cls == "java/lang/Object"; case _ -> false }
        case None -> false
      }
    }
    case None -> false
  }
}

// A bare call to a function-typed field of the enclosing instance (a
// protected type's `var pick: (Int) -> Option[T]` called as `pick(n)`), when
// no local and no sibling method has that name.  The type checker rewrites
// such a call through a typed local when the field's type has a source
// spelling; inside a generic type it names a type parameter and is left as
// written, so the backend loads the field from `this` itself.
func isLambdaSelfField(ctx: in FuncCtx, name: in String, written: in Int): Bool {
  // A field beats a same-named top-level function: a bare name in a member
  // body resolves against the enclosing type's fields unless it is a local
  // or parameter (§2.4, #6173), as the type checker resolves it.
  match lookupSlot(ctx, name) {
    case Some(_) -> return false
    case None -> ()
  }
  match ctx.selfClass {
    case Some(cls) -> {
      // A sibling METHOD of this name that takes the written arguments
      // wins; one of another arity is not the callee (#8078).
      match mapGet(ctx.funcSigs, cls + "#" + name + "/" + toString(written)) {
        case Some(_) -> return false
        case None -> ()
      }
      match mapGet(ctx.funcSigs, cls + "#" + name) {
        case Some(sig) -> {
          if methodSigTakesArgCount(sig, written) {
            return false
          }
        }
        case None -> ()
      }
    }
    case None -> return false
  }
  // The type checker has already established that the callee is a function
  // value, so a field of the receiver named in call position is one; its
  // erased JVM type need not name the lambda interface (a field whose type
  // mentions a type parameter erases to `Object`), and
  // `lowerLambdaInvokeTail` checkcasts to it.
  match selfFieldType(ctx, name) {
    case Some(_) -> true
    case None -> false
  }
}

func lowerSelfFieldLambdaInvoke(
  ctx: in FuncCtx, insns: in List[LInsn], name: in String, args: in List[CallArg]
): JvmType {
  val owner = match ctx.selfClass {
    case Some(cls) -> cls
    case None -> panic("lowerSelfFieldLambdaInvoke: no enclosing instance for '" + name + "'")
  }
  val fty = match recordFieldType(ctx, owner, name) {
    case Some(t) -> t
    case None -> panic("lowerSelfFieldLambdaInvoke: '" + name + "' is not a field of " + owner)
  }
  insns.add(LAload(slot = 0))
  insns.add(LGetfield(owner = owner, name = name, t = fty))
  val noRet: Option[JvmType] = None
  lowerLambdaInvokeTail(ctx, insns, args, noRet)
}

// JVM operand slots occupied by a parameter list: long/double take two,
// everything else one.  Feeds `invokeinterface`'s count operand (JVMS §6.5:
// receiver slot + argument slots).
func jvmArgSlotCount(params: in List[JvmType]): Int {
  var n = 0
  var i = 0
  while i < params.count {
    val w = match params[i] { case JLong -> 2; case JDouble -> 2; case _ -> 1 }
    n = n + w
    i = i + 1
  }
  n
}

// Invoke a lambda value held in local `name`: load the closure, then the
// shared `lowerLambdaInvokeTail` (#6396) checkcasts to the functional
// interface, packs the (boxed) args into an `Object[]`, and
// `invokeinterface invoke([Ljava/lang/Object;)Ljava/lang/Object;`.  The
// result is `Object`; the caller context narrows / unboxes it via the usual
// paths.
func lowerLambdaInvoke(ctx: in FuncCtx, insns: in List[LInsn], name: in String, args: in List[CallArg]): JvmType {
  val slot = match lookupSlot(ctx, name) {
    case Some(s) -> s
    case None -> panic("lowerLambdaInvoke: unresolved lambda slot for '" + name + "'")
  }
  // Load the closure reference; `lowerLambdaInvokeTail` ensures its static
  // type is the iface via `checkcast`.  `ctx.funcValRetTypes` (populated at
  // the binding site by `recordFuncValRetType`, #6398) recovers the real
  // return type for a NAMED local bound from a closure-returning call (`val
  // f = makeAdder(1)`), mirroring `closureInvokeRetType`'s direct-chained-
  // call case — without it, two such named-local invokes summed together
  // reached `BAdd`/`reconcileCmpOperands` with no anchor and either
  // mis-dispatched to string concatenation or, after the #6398 fail-loud
  // guard, panicked instead of computing the correct value.
  val slotTy = match lookupType(ctx, name) { case Some(t) -> t; case None -> JRef(className = "java/lang/Object") }
  emitLoadLocalReadThrough(ctx, insns, slot, slotTy)
  lowerLambdaInvokeTail(ctx, insns, args, mapGet(ctx.funcValRetTypes, name))
}

// The signature of `cls`'s method `name` a call binds to: the overload with
// as many parameters as the type checker resolved the call to (the
// `~arity~` seed entry under the call's `methodCallSiteKey`, `siteKey`,
// when the call leaves out a defaulted argument, else the `written`
// argument count), then the first-registered overload of that name (#7828).
func methodSigJvm(
  ctx: in FuncCtx, cls: in String, name: in String, siteKey: in String, written: in Int
): Option[JvmFuncSig] {
  if callResolvedToDotNamedJvm(ctx, siteKey) {
    return None
  }
  val arity = match mapGet(ctx.externTypes, "~arity~" + siteKey) { case Some(n) -> n; case None -> toString(written) }
  match mapGet(ctx.funcSigs, cls + "#" + name + "/" + arity) {
    case Some(sig) -> Some(value = sig)
    case None -> {
      // The first-registered overload only stands in when it can take the
      // written argument count; a same-named method of another arity is not
      // the callee (#8007).
      match mapGet(ctx.funcSigs, cls + "#" + name) {
        case Some(sig) -> {
          if methodSigTakesArgCount(sig, written) {
            Some(value = sig)
          } else {
            None
          }
        }
        case None -> None
      }
    }
  }
}

// Whether `sig` can be called with `written` arguments: at most one per
// parameter and at least one per parameter without a default.
func methodSigTakesArgCount(sig: in JvmFuncSig, written: in Int): Bool {
  if written > sig.params.count {
    return false
  }
  // A signature whose default list is not aligned with its parameters (a
  // synthesised sig) cannot be checked for a required count; accept it, so the
  // lookup stays as lenient as before for those.
  if sig.paramDefaults.count != sig.params.count {
    return true
  }
  var required = 0
  var i = 0
  while i < sig.paramDefaults.count {
    match sig.paramDefaults[i] {
      case None -> {
        required = required + 1
      }
      case Some(_) -> ()
    }
    i = i + 1
  }
  written >= required
}

// True when the type checker resolved the method call at `siteKey` to a
// dot-named function `func T.m(self, ...)` rather than a method of the
// receiver's type (`Lyric.Parser.methodCallTargetCode` records it as a
// negative count, #8098): its type's same-named methods are not candidates.
func callResolvedToDotNamedJvm(ctx: in FuncCtx, siteKey: in String): Bool {
  match mapGet(ctx.externTypes, "~arity~" + siteKey) {
    case Some(n) -> n.startsWith("-")
    case None -> false
  }
}

// Lower a single call argument.
func lowerCallArg(ctx: in FuncCtx, insns: in List[LInsn], arg: in CallArg): JvmType {
  match arg {
    case CAPositional(e) -> lowerValueExpr(ctx, insns, e)
    case CANamed(_, e, _) -> lowerValueExpr(ctx, insns, e)
  }
}

// A call's arguments in `sig`'s parameter order with its omitted defaulted
// parameters filled (#1503, #7820): `Lyric.Parser.argsWithDefaults` over the
// registered parameter names and defaults.  `args` unchanged when `sig`
// registers no parameter names.
func reorderAndFillJvmArgs(sig: in JvmFuncSig, args: in List[CallArg]): List[CallArg] {
  jvmArgsWithDefaults(sig, 0, args)
}

// As `reorderAndFillJvmArgs`, skipping `skip` leading parameters: the
// receiver of a method-style call to a free function whose first parameter
// is `self` (`r.m(args)` resolved to `func T.m(self, ...)`).
func jvmArgsWithDefaults(sig: in JvmFuncSig, skip: in Int, args: in List[CallArg]): List[CallArg] {
  if sig.paramNames.count == 0 {
    return args
  }
  argsWithDefaults(sig.owner + "." + sig.jvmMethodName, sig.paramNames, sig.paramDefaults, skip, args)
}

// The reserved language built-ins (T0140: not redeclarable outside
// `Std.*`) that have no ordinary Lyric signature at all, mirroring
// `isReservedIntrinsicNameMsil` (`msil/codegen.l`) minus the names with no
// JVM intrinsic dispatch of their own (`__lyric_protected_*` is handled
// unconditionally above `hasFuncOverrideJvm`'s only call site).  A `Std.*`
// package's own same-named function (`Std.Console.println`, String-only)
// is always a genuinely different function from the intrinsic, never a
// redundant reimplementation of it — see `hasFuncOverrideJvm` below.
func isReservedIntrinsicNameJvm(name: in String): Bool {
  name == "println" or name == "print" or name == "panic" or name == "assert" or name == "toString" or name == "default" or
    name == "format1" or
    name == "format2" or
    name == "format3" or
    name == "format4" or
    name == "hashCode"
}

// Whether `funcName`/`path` names a genuine registered user function that
// must win over the compiler's own same-named intrinsic (#7508).  Mirrors
// `hasFuncOverrideMsil` (`msil/codegen.l`): resolves through the SAME
// registry (`resolveGeneralFuncSig`) a normal (non-intrinsic) call would
// use.  For a RESERVED name (`isReservedIntrinsicNameJvm`), a qualified
// (2+-segment) path always overrides — any match is a genuinely different
// function, never the intrinsic itself (mirrors MSIL's #5084
// `Std.Http.Url.toString` fix).  For every OTHER name — bare OR qualified —
// only a resolution to a NON-`Std`-owned declaration overrides:
// `Std.CollectionsHost.newMap()` qualified is the exact same construction
// the intrinsic emits (D-progress-1004's audit: "the intercept implements
// the same-named stdlib kernel function with the same semantics"), and
// routing it through the general call registry instead resolves against
// the erased-generic kernel extern's real (non-intrinsic-shaped) signature,
// which does not link (`NoSuchMethodError`) — the fast intrinsic path is
// both correct and required for it.
func hasFuncOverrideJvm(ctx: in FuncCtx, funcName: in String, path: in ModulePath, argc: in Int): Bool {
  match resolveGeneralFuncSigExact(ctx, funcName, path, argc) {
    case Some(sig) -> {
      if path.segments.count >= 2 and isReservedIntrinsicNameJvm(funcName) {
        true
      } else {
        not (sig.owner == "Std" or sig.owner.startsWith("Std/"))
      }
    }
    case None -> false
  }
}

// The shared class holding the C callback handle table (D229); see
// `callbacksRuntimeItems` in 06_items.l.
pub func callbacksClassJvm(): String = "Lyric/Lyric$Callbacks"

// The static method of a package class returning the upcall stub address of
// C callback trampoline `trampoline` (D229).
pub func cbStubGetterName(trampoline: in String): String = "__cbstub$" + trampoline + "$addr"

// `__lyric_cb_fnptr`, `__lyric_cb_ud`, `__lyric_cb_call` (the C callback call
// site `Lyric.Pipeline.pipeCBindingsToFuncs` writes, D229) and the
// `nativeKeepCallback` / `nativeReleaseCallback` intrinsics.  No branch is
// emitted, so no stack map frame ever sees the call's other arguments on the
// operand stack: the run-time decisions live in `Lyric$Callbacks`.
func lowerCallbackIntrinsicJvm(
  ctx: in FuncCtx, insns: in List[LInsn], funcName: in String, args: in List[CallArg]
): JvmType {
  val cls = callbacksClassJvm()
  val objTy = JRef(className = "java/lang/Object")
  val longPs: List[JvmType] = newList()
  longPs.add(JLong)
  val objPs: List[JvmType] = newList()
  objPs.add(objTy)
  markRuntimeHelper(ctx, cls)
  if funcName == "__lyric_cb_fnptr" and args.count == 2 {
    // The closure argument only fixes the trampoline; C receives its stub.
    val argTy = lowerCallArg(ctx, insns, args[0])
    match argTy {
      case JVoid -> ()
      case JLong -> insns.add(LPop2)
      case JDouble -> insns.add(LPop2)
      case _ -> insns.add(LPop)
    }
    val none: List[JvmType] = newList()
    insns.add(
      LInvokestatic(owner = ctx.pkgName, name = cbStubGetterName(cbIntrinsicNameArg(args[1])), params = none, ret = JLong)
    )
    return JLong
  }
  if funcName == "__lyric_cb_ud" and args.count == 2 {
    val argTy = lowerCallArg(ctx, insns, args[0])
    match argTy {
      case JRef(_) -> ()
      case _ -> return argTy
    }
    // A closure is kept for the duration of the call under the key in the
    // named local (0 when the value was a boxed pointer, not a closure).
    val name = cbIntrinsicNameArg(args[1])
    val oSlot = allocSlot(ctx, name + "$value", objTy)
    insns.add(LAstore(slot = oSlot))
    insns.add(LAload(slot = oSlot))
    insns.add(LInvokestatic(owner = cls, name = "keepIfClosure", params = objPs, ret = JLong))
    val hSlot = allocSlot(ctx, name, JLong)
    insns.add(LLstore(slot = hSlot))
    insns.add(LAload(slot = oSlot))
    insns.add(LLload(slot = hSlot))
    val udPs: List[JvmType] = newList()
    udPs.add(objTy)
    udPs.add(JLong)
    insns.add(LInvokestatic(owner = cls, name = "userdata", params = udPs, ret = JLong))
    return JLong
  }
  if funcName == "__lyric_cb_call" and args.count >= 1 {
    val resTy = lowerCallArg(ctx, insns, args[0])
    var i = 1
    while i < args.count {
      match mapGet(ctx.slots, cbIntrinsicNameArg(args[i])) {
        case Some(hSlot) -> {
          insns.add(LLload(slot = hSlot))
          insns.add(LInvokestatic(owner = cls, name = "releaseIfKept", params = longPs, ret = JVoid))
        }
        case None -> ()
      }
      i = i + 1
    }
    return resTy
  }
  if funcName == "nativeKeepCallback" and args.count == 1 {
    val _ = lowerCallArg(ctx, insns, args[0])
    insns.add(LInvokestatic(owner = cls, name = "keep", params = objPs, ret = JLong))
    return JLong
  }
  if funcName == "nativeReleaseCallback" and args.count == 1 {
    val _ = lowerCallArg(ctx, insns, args[0])
    insns.add(LInvokestatic(owner = cls, name = "release", params = longPs, ret = JVoid))
    return JVoid
  }
  panic("Jvm.Codegen: internal — malformed C callback intrinsic call " + funcName)
}

// The text of a string-literal argument the call-site rewrite wrote.
func cbIntrinsicNameArg(a: in CallArg): String {
  match callArgExpr(a).kind {
    case ELiteral(lit) -> match lit { case LString(t) -> t; case _ -> "" }
    case _ -> ""
  }
}

// Lower a builtin or static function call.
// The one-byte `MemorySegment` at `p + offset` for `nativeLoadByte` /
// `nativeStoreByte` (D161).  The pointer and offset are evaluated into
// locals first, so a branchy argument never leaves values on the operand
// stack; the segment goes to the returned local, not the stack.
func nativeByteSegmentJvm(ctx: in FuncCtx, insns: in List[LInsn], args: in List[CallArg]): Int {
  val pTy = lowerCallArg(ctx, insns, args[0])
  val pSlot = allocSlot(ctx, "__native_p_" + freshLabel(ctx), pTy)
  emitStore(insns, pSlot, pTy)
  val offTy = lowerCallArg(ctx, insns, args[1])
  match offTy {
    case JLong -> ()
    case _ -> insns.add(LI2l)
  }
  val offSlot = allocSlot(ctx, "__native_off_" + freshLabel(ctx), JLong)
  emitStore(insns, offSlot, JLong)
  emitLoad(insns, pSlot, JLong)
  emitLoad(insns, offSlot, JLong)
  insns.add(LLadd)
  val addrPs: List[JvmType] = newList()
  addrPs.add(JLong)
  val segTy = JRef(className = "java/lang/foreign/MemorySegment")
  insns.add(
    LInvokestaticIface(owner = "java/lang/foreign/MemorySegment", name = "ofAddress", params = addrPs, ret = segTy)
  )
  insns.add(LLconst(v = 1i64))
  insns.add(
    LInvokeinterface(
      owner = "java/lang/foreign/MemorySegment",
      name = "reinterpret",
      params = addrPs,
      ret = segTy,
      argCount = 3
    )
  )
  val segSlot = allocSlot(ctx, "__native_seg_" + freshLabel(ctx), segTy)
  emitStore(insns, segSlot, segTy)
  segSlot
}

func pushJavaByteLayout(insns: in List[LInsn]): Unit {
  insns.add(
    LGetstatic(
      owner = "java/lang/foreign/ValueLayout",
      name = "JAVA_BYTE",
      t = JRef(className = "java/lang/foreign/ValueLayout$OfByte")
    )
  )
}

func lowerBuiltinOrStaticCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  funcName: in String,
  path: in ModulePath,
  args: in List[CallArg],
): JvmType {
  val hasOverride = hasFuncOverrideJvm(ctx, funcName, path, args.count)
  if (not hasOverride) and funcName == "println" {
    // Lower the argument BEFORE pushing the PrintStream receiver: a branchy
    // sub-expression (a comparison, an if-expression) inside the argument
    // lands branch targets, and the StackMapTable declares an empty operand
    // stack at every branch target — with the receiver already on the stack
    // the frames disagree and the class fails verification.  Stash the
    // lowered argument to a temp, then push the receiver and reload.
    if args.count > 0 {
      val rawTy = normalizeDistinctPrintArg(
        ctx,
        insns,
        lowerCallArg(ctx, insns, args[0]),
        spellsUnsigned(callArgExpr(args[0]))
      )
      // #6754 (finding 1.1): a `UInt`/`ULong` argument, stringified via
      // `Integer`/`Long.toUnsignedString` BEFORE the double-normalization
      // below — `PrintStream.println(int)`/`(long)` always renders the
      // SIGNED decimal, same class of bug `coerceToStringForConcat`'s
      // `isUnsigned` parameter fixes for interpolation/`+`/`.toString()`
      // (this builtin never routed through that helper at all).
      val unsignedTy = normalizeByteAndRefPrintArg(
        ctx,
        insns,
        normalizeUnsignedPrintArg(insns, rawTy, spellsUnsigned(callArgExpr(args[0])))
      )
      // #4688: PrintStream.println(double) would hand off to Java's
      // Double.toString directly ("1500.0" for a whole value) — normalize
      // to a String first so println matches the interpolation/toString()
      // rendering ("1500", matching .NET's Double.ToString()).
      val argTy = normalizeDoublePrintArg(ctx, insns, unsignedTy)
      val aSlot = allocSlot(ctx, "__println_a_" + freshLabel(ctx), argTy)
      emitStore(insns, aSlot, argTy)
      insns.add(LGetstatic(owner = "java/lang/System", name = "out", t = JRef(className = "java/io/PrintStream")))
      emitLoad(insns, aSlot, argTy)
      val printPs: List[JvmType] = newList()
      printPs.add(printArgType(argTy))
      insns.add(LInvokevirtual(owner = "java/io/PrintStream", name = "println", params = printPs, ret = JVoid))
    } else {
      insns.add(LGetstatic(owner = "java/lang/System", name = "out", t = JRef(className = "java/io/PrintStream")))
      val emptyPs: List[JvmType] = newList()
      insns.add(LInvokevirtual(owner = "java/io/PrintStream", name = "println", params = emptyPs, ret = JVoid))
    }
    JVoid
  } else if (not hasOverride) and funcName == "print" {
    // Same receiver-after-argument discipline as println above.
    if args.count > 0 {
      val rawTy = normalizeDistinctPrintArg(
        ctx,
        insns,
        lowerCallArg(ctx, insns, args[0]),
        spellsUnsigned(callArgExpr(args[0]))
      )
      // #6754 (finding 1.1): same unsigned normalization as println above.
      val unsignedTy = normalizeByteAndRefPrintArg(
        ctx,
        insns,
        normalizeUnsignedPrintArg(insns, rawTy, spellsUnsigned(callArgExpr(args[0])))
      )
      // #4688: same Double normalization as println above.
      val argTy = normalizeDoublePrintArg(ctx, insns, unsignedTy)
      val aSlot = allocSlot(ctx, "__print_a_" + freshLabel(ctx), argTy)
      emitStore(insns, aSlot, argTy)
      insns.add(LGetstatic(owner = "java/lang/System", name = "out", t = JRef(className = "java/io/PrintStream")))
      emitLoad(insns, aSlot, argTy)
      val printPs: List[JvmType] = newList()
      printPs.add(printArgType(argTy))
      insns.add(LInvokevirtual(owner = "java/io/PrintStream", name = "print", params = printPs, ret = JVoid))
    } else {
      insns.add(LGetstatic(owner = "java/lang/System", name = "out", t = JRef(className = "java/io/PrintStream")))
      val emptyPs2: List[JvmType] = newList()
      insns.add(LInvokevirtual(owner = "java/io/PrintStream", name = "print", params = emptyPs2, ret = JVoid))
    }
    JVoid
  } else if (not hasOverride) and funcName == "externAsObject" and args.count == 1 {
    // D212: every JVM extern type is a reference type, so the upcast to the
    // root object is the operand itself.  An operand the checker leaves
    // unchecked (a host call returning a primitive the language has no type
    // for, `Float.parseFloat`) may be a primitive on the stack: it is boxed so
    // the value reported as an object is one (D359).
    val operandTy = lowerCallArg(ctx, insns, args[0])
    boxIfNeeded(insns, operandTy)
    JRef(className = "java/lang/Object")
  } else if (not hasOverride) and funcName == "nativeNullPtr" and args.count == 0 {
    // A `NativePtr[T]` is a `long` address on the JVM (D158).
    insns.add(LLconst(v = 0i64))
    JLong
  } else if (not hasOverride) and (funcName.startsWith("__lyric_cb_") or funcName == "nativeKeepCallback" or funcName == "nativeReleaseCallback") {
    // C callbacks (D229).
    lowerCallbackIntrinsicJvm(ctx, insns, funcName, args)
  } else if (not hasOverride) and funcName == "nativeLoadByte" and args.count == 2 {
    // C memory access (D161): a one-byte `MemorySegment` at `p + offset`.
    val segSlot = nativeByteSegmentJvm(ctx, insns, args)
    emitLoad(insns, segSlot, JRef(className = "java/lang/foreign/MemorySegment"))
    pushJavaByteLayout(insns)
    insns.add(LLconst(v = 0i64))
    val getPs: List[JvmType] = newList()
    getPs.add(JRef(className = "java/lang/foreign/ValueLayout$OfByte"))
    getPs.add(JLong)
    insns.add(
      LInvokeinterface(owner = "java/lang/foreign/MemorySegment", name = "get", params = getPs, ret = JByte, argCount = 4)
    )
    JByte
  } else if (not hasOverride) and funcName == "nativeStoreByte" and args.count == 3 {
    val segSlot = nativeByteSegmentJvm(ctx, insns, args)
    val vTy = lowerCallArg(ctx, insns, args[2])
    val vSlot = allocSlot(ctx, "__native_store_v_" + freshLabel(ctx), vTy)
    emitStore(insns, vSlot, vTy)
    emitLoad(insns, segSlot, JRef(className = "java/lang/foreign/MemorySegment"))
    pushJavaByteLayout(insns)
    insns.add(LLconst(v = 0i64))
    emitLoad(insns, vSlot, vTy)
    val setPs: List[JvmType] = newList()
    setPs.add(JRef(className = "java/lang/foreign/ValueLayout$OfByte"))
    setPs.add(JLong)
    setPs.add(JByte)
    insns.add(
      LInvokeinterface(owner = "java/lang/foreign/MemorySegment", name = "set", params = setPs, ret = JVoid, argCount = 5)
    )
    JVoid
  } else if (not hasOverride) and funcName == "panic" {
    if args.count > 0 {
      lowerCallArg(ctx, insns, args[0])
    } else {
      insns.add(LPushString(s = "panic"))
      JVoid
    }
    emitPanicFromStack(ctx, insns)
    JVoid
  } else if (not hasOverride) and funcName == "toString" {
    if args.count > 0 {
      val argTy = lowerCallArg(ctx, insns, args[0])
      // #6748: a `UInt`/`ULong` argument. Boxing + `Object.toString()` (the
      // path below) would dispatch to `Integer`/`Long`'s own SIGNED
      // `toString()` — go straight to the unsigned static method on the
      // still-unboxed primitive instead.
      val isUnsignedArg = spellsUnsigned(callArgExpr(args[0])) and
        (match argTy { case JInt -> true; case JLong -> true; case _ -> false })
      if isUnsignedArg {
        val uPs: List[JvmType] = newList()
        uPs.add(argTy)
        val uOwner = match argTy { case JLong -> "java/lang/Long"; case _ -> "java/lang/Integer" }
        insns.add(
          LInvokestatic(owner = uOwner, name = "toUnsignedString", params = uPs, ret = JRef(className = "java/lang/String"))
        )
      } else {
        match argTy {
          case JRef(_) -> coerceToStringForConcat(ctx, insns, argTy, false)
          // A `Byte` renders unsigned (0..255): boxing reconstructs the signed
          // `java.lang.Byte` (`LBoxByte`'s `i2b`), whose `toString()` printed
          // 128..255 as negatives (#7852).  `coerceToStringForConcat` re-masks
          // and uses `String.valueOf(int)`.
          case JByte -> coerceToStringForConcat(ctx, insns, argTy, false)
          case _ -> {
            boxIfNeeded(insns, argTy)
            val tsPs2: List[JvmType] = newList()
            insns.add(
              LInvokevirtual(
                owner = "java/lang/Object",
                name = "toString",
                params = tsPs2,
                ret = JRef(className = "java/lang/String")
              )
            )
            // #4688: the free-function `toString(x)` form boxes and dispatches
            // to Double.toString the same way the member `x.toString()` form
            // does — normalize identically.
            match argTy {
              case JDouble -> emitNormalizeDoubleString(ctx, insns)
              case JFloat -> emitNormalizeFloatString(ctx, insns)
              case _ -> ()
            }
          }
        }
      }
    } else {
      insns.add(LPushString(s = ""))
    }
    JRef(className = "java/lang/String")
  } else if (not hasOverride) and funcName == "hashCode" {
    // Free-function `hashCode(x)` form, synthesized by `Lyric.Derives`'
    // `hashBodyForFields` for every `@derive(Hash)` field — mirrors MSIL's
    // `funcName == "hashCode"` arm (`msil/codegen.l`): box a primitive, then
    // dispatch `Object.hashCode()` virtually so it resolves to the real
    // type's own override (`Integer.hashCode()`, the derived record's own
    // `hashCode()`, etc.) either way. Was previously unhandled here — this
    // builtin call fell through to the general call resolver, which used to
    // silently guess a best-effort signature; #5621/#5516's loud-failure
    // fix turned that into a hard compile-time panic instead of masking the
    // gap, surfacing it via `map_key_self_test.l --target jvm` (#6096-
    // adjacent audit gap: this self-test wasn't part of the ecosystem sweep
    // that fix's own audit ran).
    if args.count > 0 {
      val argTy = lowerCallArg(ctx, insns, args[0])
      boxIfNeeded(insns, argTy)
      val hcPs: List[JvmType] = newList()
      insns.add(LInvokevirtual(owner = "java/lang/Object", name = "hashCode", params = hcPs, ret = JInt))
    } else {
      insns.add(LIconst(v = 0))
    }
    JInt
  } else if (not hasOverride) and funcName == "assert" {
    if args.count > 0 {
      val afterAssertL = freshLabel(ctx)
      lowerCallArg(ctx, insns, args[0])
      insns.add(LIfne(label = afterAssertL))
      // Assertion failed.
      if args.count > 1 {
        lowerCallArg(ctx, insns, args[1])
      } else {
        insns.add(LPushString(s = "assertion failed"))
        JVoid
      }
      emitPanicFromStack(ctx, insns)
      insns.add(LLabel(name = afterAssertL))
    }
    JVoid
  } else if (not hasOverride) and funcName == "newList" {
    insns.add(LNew(className = "java/util/ArrayList"))
    insns.add(LDup)
    val nlPs: List[JvmType] = newList()
    insns.add(LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = nlPs, ret = JVoid))
    JRef(className = "java/util/ArrayList")
  } else if (not hasOverride) and funcName == "newMap" {
    insns.add(LNew(className = "java/util/HashMap"))
    insns.add(LDup)
    val nmPs: List[JvmType] = newList()
    insns.add(LInvokespecial(owner = "java/util/HashMap", name = "<init>", params = nmPs, ret = JVoid))
    JRef(className = "java/util/HashMap")
  } else if (not hasOverride) and funcName == "newSet" {
    // `Std.CollectionsHost.newSet[T]()` (`Set[T]` = `java.util.HashSet`) is
    // a generic `@externTarget` constructor like `newList`/`newMap`, so it
    // has no emitted method either; without this intrinsic the call linked
    // against a nonexistent `Std/CollectionsHost.newSet()` and every
    // `Set[T]` failed with `NoSuchMethodError` at runtime (#7782).
    insns.add(LNew(className = "java/util/HashSet"))
    insns.add(LDup)
    val nsPs: List[JvmType] = newList()
    insns.add(LInvokespecial(owner = "java/util/HashSet", name = "<init>", params = nsPs, ret = JVoid))
    JRef(className = "java/util/HashSet")
  } else if (not hasOverride) and funcName == "newListWithCapacity" {
    // Generic `@externTarget` kernel funcs are not emitted as methods (they
    // are excluded from monomorphization and have no non-generic body), so
    // like `newList`/`newMap` this is an intrinsic: ArrayList(int).
    if args.count > 0 {
      // Arg lowers to a temp BEFORE `new; dup` (branch-target discipline).
      val cTy = lowerCallArg(ctx, insns, args[0])
      coerceArgTo(insns, cTy, JInt)
      val capSlot = allocSlot(ctx, "__nlc_" + freshLabel(ctx), JInt)
      emitStore(insns, capSlot, JInt)
      insns.add(LNew(className = "java/util/ArrayList"))
      insns.add(LDup)
      emitLoad(insns, capSlot, JInt)
      val ncPs: List[JvmType] = newList()
      ncPs.add(JInt)
      insns.add(LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = ncPs, ret = JVoid))
    } else {
      insns.add(LNew(className = "java/util/ArrayList"))
      insns.add(LDup)
      val ncPs0: List[JvmType] = newList()
      insns.add(LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = ncPs0, ret = JVoid))
    }
    JRef(className = "java/util/ArrayList")
  } else if (not hasOverride) and funcName == "mapGet" {
    // mapGet(map, key) → Option[V]: a containsKey-gated Some/None construction
    // (#3229 / #3676).  The previous lowering returned the raw `HashMap.get`
    // value — never an Option, so every `case Some(...)` match on a mapGet
    // result silently failed — and boxed the key as if it were always an Int
    // (`Integer.valueOf(I)` on a String key fails verification).  The map and
    // the boxed key are stashed to locals, and the constructed Option routes
    // through a result local, so the operand stack is empty at every branch
    // target (the StackMapTable declares an empty stack there).
    if args.count >= 2 {
      val mTy = lowerCallArg(ctx, insns, args[0])
      coerceArgTo(insns, mTy, JRef(className = "java/util/HashMap"))
      val mSlot = allocSlot(ctx, "__mapget_m_" + freshLabel(ctx), JRef(className = "java/util/HashMap"))
      insns.add(LAstoreAs(slot = mSlot, className = "java/util/HashMap"))
      val kTy = lowerCallArg(ctx, insns, args[1])
      boxForErasedSlot(insns, kTy, erasedSlotJvmType(ctx, callArgExpr(args[0]), 2, 0))
      val kSlot = allocSlot(ctx, "__mapget_k_" + freshLabel(ctx), JRef(className = "java/lang/Object"))
      insns.add(LAstore(slot = kSlot))
      val rSlot = allocSlot(ctx, "__mapget_r_" + freshLabel(ctx), JRef(className = "Std/Core/Option"))
      val noneL = freshLabel(ctx)
      val afterMgL = freshLabel(ctx)
      insns.add(LAload(slot = mSlot))
      insns.add(LAload(slot = kSlot))
      val ckPs: List[JvmType] = newList()
      ckPs.add(JRef(className = "java/lang/Object"))
      insns.add(LInvokevirtual(owner = "java/util/HashMap", name = "containsKey", params = ckPs, ret = JBoolean))
      insns.add(LIfeq(label = noneL))
      insns.add(LNew(className = "Std/Core/Option$Some"))
      insns.add(LDup)
      insns.add(LAload(slot = mSlot))
      insns.add(LAload(slot = kSlot))
      val mgPs: List[JvmType] = newList()
      mgPs.add(JRef(className = "java/lang/Object"))
      insns.add(
        LInvokevirtual(owner = "java/util/HashMap", name = "get", params = mgPs, ret = JRef(className = "java/lang/Object"))
      )
      val someCtorPs: List[JvmType] = newList()
      someCtorPs.add(JRef(className = "java/lang/Object"))
      insns.add(LInvokespecial(owner = "Std/Core/Option$Some", name = "<init>", params = someCtorPs, ret = JVoid))
      insns.add(LAstoreAs(slot = rSlot, className = "Std/Core/Option"))
      insns.add(LGoto(label = afterMgL))
      insns.add(LLabel(name = noneL))
      insns.add(LNew(className = "Std/Core/Option$None"))
      insns.add(LDup)
      val noneCtorPs: List[JvmType] = newList()
      insns.add(LInvokespecial(owner = "Std/Core/Option$None", name = "<init>", params = noneCtorPs, ret = JVoid))
      insns.add(LAstoreAs(slot = rSlot, className = "Std/Core/Option"))
      insns.add(LLabel(name = afterMgL))
      insns.add(LAload(slot = rSlot))
      JRef(className = "Std/Core/Option")
    } else {
      insns.add(LAconstNull)
      JRef(className = "java/lang/Object")
    }
  } else if (not hasOverride) and funcName == "hostGetCommandLineArgs" {
    // #5377: `Std.EnvironmentHost.hostGetCommandLineArgs`'s real Lyric body
    // (`_kernel_jvm/environment_host.l`) panics — it is never actually
    // invoked at runtime because every call site is intercepted here and
    // lowered directly to a `getstatic` read of the argv holder class the
    // entry-point wrapper populates (`Jvm.Codegen`'s `hasMain` synthesis in
    // `06_items.l`, `LPRuntimeArgsHolder` in `Jvm.Lowering`).  Mirrors the
    // `stringToUtf8Bytes` bare-name compiler-intrinsic
    // convention already used in this dispatcher.
    //
    // #6587: the field is only populated once the entry-point wrapper's
    // `putstatic` actually runs — a module-level `val` initializer that
    // calls `Std.Environment.args()` during some OTHER class's `<clinit>`
    // (which the JVM can run ahead of `main()`) would read the field's
    // zero-init default (`null`) and NPE downstream with no indication of
    // the real cause. Guard the read with an explicit null check, so that
    // scenario fails loudly with a diagnostic naming the actual ordering
    // hazard instead of an opaque `NullPointerException`. The array is
    // stashed to a local (rather than left mid-stack across the branch) so
    // the StackMapTable generator sees an empty operand stack at both the
    // fall-through and the branch target, matching the discipline used
    // elsewhere in this codegen (e.g. `lowerPatternTest`'s null-case test).
    val argvTy = JArray(elem = JRef(className = "java/lang/String"))
    insns.add(LGetstatic(owner = "__LyricJvmRuntime", name = "commandLineArgs", t = argvTy))
    val argvSlot = allocSlot(ctx, "__hostargv_" + freshLabel(ctx), argvTy)
    emitStore(insns, argvSlot, argvTy)
    emitLoad(insns, argvSlot, argvTy)
    val argvOkLabel = freshLabel(ctx)
    insns.add(LIfnonnull(label = argvOkLabel))
    insns.add(
      LPushString(
        s = "Std.Environment.args() was called before the JVM entry-point wrapper populated its argv holder (__LyricJvmRuntime.commandLineArgs is still null). This happens when a module-level `val` initializer calls Std.Environment.args() during class-loading of some OTHER class, which the JVM can run ahead of main() ever executing. Move the call into a function invoked explicitly from main() (or later), rather than a module-level initializer."
      )
    )
    emitPanicFromStack(ctx, insns)
    insns.add(LLabel(name = argvOkLabel))
    emitLoad(insns, argvSlot, argvTy)
    argvTy
  } else if funcName == "__lyric_protected_wait" or funcName == "__lyric_protected_notify" {
    // `when:` barrier intrinsics (#7363), inside a synchronized protected
    // member: `this.wait()` releases the monitor until notified, and
    // `this.notifyAll()` wakes every waiter to re-test its barrier.
    val noPs: List[JvmType] = newList()
    insns.add(LAload(slot = 0))
    val target = if funcName == "__lyric_protected_wait" { "wait" } else { "notifyAll" }
    insns.add(LInvokevirtual(owner = "java/lang/Object", name = target, params = noPs, ret = JVoid))
    JVoid
  } else if (not hasOverride) and funcName == "default" {
    insns.add(LAconstNull)
    JRef(className = "java/lang/Object")
  } else if (not hasOverride) and funcName == "charToString" {
    if args.count > 0 {
      lowerCallArg(ctx, insns, args[0])
    }
    // Wrap in a char array and call new String(char[]) — or box and toString.
    insns.add(LBoxChar)
    val csPs: List[JvmType] = newList()
    insns.add(
      LInvokevirtual(
        owner = "java/lang/Character",
        name = "toString",
        params = csPs,
        ret = JRef(className = "java/lang/String")
      )
    )
    JRef(className = "java/lang/String")
  } else if (not hasOverride) and funcName == "stringToUtf8Bytes" {
    if args.count > 0 {
      lowerCallArg(ctx, insns, args[0])
    }
    insns.add(
      LGetstatic(
        owner = "java/nio/charset/StandardCharsets",
        name = "UTF_8",
        t = JRef(className = "java/nio/charset/Charset")
      )
    )
    val subPs: List[JvmType] = newList()
    subPs.add(JRef(className = "java/nio/charset/Charset"))
    insns.add(LInvokevirtual(owner = "java/lang/String", name = "getBytes", params = subPs, ret = JArray(elem = JByte)))
    JArray(elem = JByte)
  } else if (not hasOverride) and funcName == "catch" {
    // Std.Jvm.catch intrinsic: macroexpand to inline try-catch when the
    // argument is a zero-parameter lambda literal.  See lowerCatchIntrinsic.
    if args.count > 0 {
      val argExpr: Expr = match args[0] { case CAPositional(e) -> e; case CANamed(_, e, _) -> e }
      match argExpr.kind {
        case ELambda(_, lambdaBody) -> {
          lowerCatchIntrinsic(ctx, insns, lambdaBody)
        }
        case _ -> {
          // Non-literal lambda: fall through to general call which will fail
          // at JVM load time — same behaviour as the removed @externTarget.
          lowerGeneralStaticCall(ctx, insns, funcName, path, args)
        }
      }
    } else {
      lowerGeneralStaticCall(ctx, insns, funcName, path, args)
    }
  } else {
    // General static call: resolve against the current package/class.
    lowerGeneralStaticCall(ctx, insns, funcName, path, args)
  }
}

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

// The JVM element type of the single `array[N, T]` type argument of an array
// intrinsic call when `T` is primitive, so the array is a typed Java array
// (`int[]`, `float[]`, ...) on this target (#8041).
func primitiveArrayTypeArg(ctx: in FuncCtx, targs: in List[TypeArg]): Option[JvmType] {
  if targs.count != 1 {
    return None
  }
  match targs[0] {
    case TAType(te) -> match typeExprToJvm(te, ctx.pkgName) {
      case JArray(elem) -> if isJvmPrimitiveElemType(elem) { Some(value = elem) } else { None }
      case _ -> None
    }
    case TAValue(_) -> None
  }
}

// The length `N` of an `array[N, T]` type argument after monomorphisation.
func primitiveArrayLength(targs: in List[TypeArg]): Int {
  match targs[0] {
    case TAType(te) -> arrayLengthOfType(te)
    case TAValue(_) -> panic("Jvm.Codegen: array intrinsic with a value type argument")
  }
}

func arrayLengthOfType(te: in TypeExpr): Int {
  match te.kind {
    case TParen(inner) -> arrayLengthOfType(inner)
    case TArray(size, _) -> match size {
      case TAValue(ve) -> match ve.kind {
        case ELiteral(lit) -> match lit {
          case LInt(v, _, _) -> v.toInt()
          case _ -> panic(
            "Jvm.Codegen: array length is not an integer literal"
          )
        }
        case _ -> panic(
          "Jvm.Codegen: array length is not resolved to a literal"
        )
      }
      case TAType(_) -> panic("Jvm.Codegen: array length is a type")
    }
    case _ -> panic("Jvm.Codegen: array intrinsic type argument is not an array type")
  }
}

// `__lyric_array_fill[array[N, T]](z)`: `newarray` zero-fills, so `z` is only
// stored when it is not the element's literal zero.
func lowerPrimitiveArrayFill(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  elem: in JvmType,
  targs: in List[TypeArg],
  zArg: in CallArg,
): JvmType {
  val arrTy = JArray(elem = elem)
  insns.add(LIconst(v = primitiveArrayLength(targs)))
  emitNewarray(insns, elem)
  val z = callArgExpr(zArg)
  if not isZeroLiteral(z) {
    insns.add(LDup)
    val zTy = lowerExpr(ctx, insns, z)
    coerceArgTo(insns, zTy, elem)
    val ps: List[JvmType] = newList()
    ps.add(arrTy)
    ps.add(elem)
    insns.add(LInvokestatic(owner = "java/util/Arrays", name = "fill", params = ps, ret = JVoid))
  }
  arrTy
}

// `__lyric_array_copy[array[N, T]](a)`: a primitive element has no identity,
// so a shallow `Arrays.copyOf` is the whole value copy.
func lowerPrimitiveArrayCopy(ctx: in FuncCtx, insns: in List[LInsn], elem: in JvmType, aArg: in CallArg): JvmType {
  val arrTy = JArray(elem = elem)
  val aTy = lowerExpr(ctx, insns, callArgExpr(aArg))
  // A generic record's `array[N, T]` field is an `ArrayList` (see
  // `makeArrToListHelperFunc`); converting it already makes a fresh array.
  if isArrayListJvm(aTy) {
    emitListToPrimArrayJvm(ctx, insns, elem)
    return arrTy
  }
  checkcastToPrimitiveArray(insns, aTy, arrTy)
  insns.add(LDup)
  insns.add(LArraylength)
  val ps: List[JvmType] = newList()
  ps.add(arrTy)
  ps.add(JInt)
  insns.add(LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = ps, ret = arrTy))
  arrTy
}

// `__lyric_array_of[array[N, T]](e0, ..)`: an array literal built in place.
func lowerPrimitiveArrayOf(ctx: in FuncCtx, insns: in List[LInsn], elem: in JvmType, args: in List[CallArg]): JvmType {
  insns.add(LIconst(v = args.count))
  emitNewarray(insns, elem)
  var i = 0
  while i < args.count {
    insns.add(LDup)
    insns.add(LIconst(v = i))
    val vTy = lowerExpr(ctx, insns, callArgExpr(args[i]))
    coerceArgTo(insns, vTy, elem)
    emitArrayStore(insns, elem)
    i = i + 1
  }
  JArray(elem = elem)
}

// A value of an erased static type (`Object`, from a generic slot) that is
// really a primitive array is cast to the array's descriptor before use.
pub func checkcastToPrimitiveArray(insns: in List[LInsn], fromTy: in JvmType, arrTy: in JvmType): Unit {
  val isArray = match fromTy { case JArray(_) -> true; case _ -> false }
  if not isArray {
    insns.add(LCheckcast(className = typeDescriptor(arrTy)))
  }
}

func isZeroLiteral(e: in Expr): Bool {
  match e.kind {
    case EParen(inner) -> isZeroLiteral(inner)
    case ELiteral(lit) -> match lit { case LInt(v, _, _) -> v == 0; case LBool(b) -> not b; case _ -> false }
    case _ -> false
  }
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

// The boxed wrapper class binary name for a primitive array element type
// (used to `LAnewarray` an `Object[]`-compatible array of boxed instances —
// distinct from `primitiveNewarrayCode`, which allocates the primitive
// array itself via `LNewarray`).
func wrapperClassNameFor(elemTy: in JvmType): String {
  match elemTy {
    case JInt -> "java/lang/Integer"
    case JLong -> "java/lang/Long"
    case JFloat -> "java/lang/Float"
    case JDouble -> "java/lang/Double"
    case JBoolean -> "java/lang/Boolean"
    case JByte -> "java/lang/Byte"
    case JChar -> "java/lang/Character"
    case JShort -> "java/lang/Short"
    case _ -> panic("wrapperClassNameFor: not a JVM primitive array element type")
  }
}

// The `Txaload` instruction for reading one element out of a primitive array
// of element type `elemTy`.  `boolean[]` shares `baload` with `byte[]`.
func primitiveArrayLoadInsn(elemTy: in JvmType): LInsn {
  match elemTy {
    case JInt -> LIaload
    case JLong -> LLaload
    case JFloat -> LFaload
    case JDouble -> LDaload
    case JBoolean -> LBaload
    case JByte -> LBaload
    case JChar -> LCaload
    case JShort -> LSaload
    case _ -> panic("primitiveArrayLoadInsn: not a JVM primitive array element type")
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

// Lower a static auto-FFI call where `javaFqn` is the dotted Java class name
// and `methodName` is the Java method.  Resolves the best-matching overload
// from JDK metadata and emits invokestatic / invokevirtual with the real
// descriptor.  Falls back to an Object-typed guess when the JDK is unavailable.
// The overload-SCORING descriptor for auto-FFI argument `arg`, preferring the
// argument's TRUE declared Lyric element type over its erased runtime
// descriptor when they disagree (#5526 root cause): every `slice[T]` erases
// uniformly to `[Ljava/lang/Object;` on the JVM, so an overload set with both
// a primitive-array member (`int[] copyOf(int[], int)`) and a generic
// reference-array member (`<T> T[] copyOf(T[], int)`, itself erased to
// `[Ljava/lang/Object;`) always scores the erased descriptor as an EXACT
// match against the generic member — `Arrays.copyOf(someSliceIntValue, n)`
// silently dispatched to the generic overload, returning a boxed `Object[]`
// that grows with `null`-padded new slots instead of the primitive `0` a
// real `int[]` grows with, regardless of tail-expression vs. explicit
// `return` position (`emitFfiCoerce`'s existing `[Ljava/lang/Object; ->
// primitive[]` per-argument conversion was designed to feed exactly the
// primitive overload, but never got the chance). `indexedElemTypeOverride`
// (the same bare-name/field declared-type registry `EIndex` narrowing
// already consults) supplies the true element type when the argument
// resolves to a tracked local/param/field; this changes ONLY the descriptor
// fed into overload scoring — the real erased descriptor (`argDescs`, used
// for the actual per-argument coercion once an overload is picked) is
// untouched.  Shared by all three auto-FFI call shapes — static
// (`lowerAutoFfiStaticCall`), instance (`lowerAutoFfiInstanceCall`), and
// constructor (`lowerAutoFfiConstructorCall`) — since the identical
// erased-array scoring ambiguity is reachable through any of them (#6662:
// the original #5526 fix wired this into the static path only).
func ffiScoreDescFor(ctx: in FuncCtx, arg: in Expr, erasedDesc: in String): String {
  if erasedDesc == "[Ljava/lang/Object;" {
    // `arg` is already known to be array/slice-erased here (the `erasedDesc`
    // gate above), never a genuine `Map[K, V]` receiver — `allowMapValueArg
    // = false` mirrors `SFor`'s same conservative default (#5451).
    val elemTy = indexedElemTypeOverride(ctx, arg, false)
    if isJvmPrimitiveElemType(elemTy) {
      return "[" + typeDescriptor(elemTy)
    }
    // A slice of one extern class scores as that class's array, so it binds
    // a JDK `URL[]`-typed parameter; `emitNarrowObjectArray` copies it.
    match elemTy {
      case JRef(cls) -> if cls != "java/lang/Object" and cls != "java/lang/String" and isExternClassElem(ctx, cls) {
        return "[L" + cls + ";"
      }
      case _ -> ()
    }
  }
  erasedDesc
}

// True when `cls` (a JVM binary name) is the class of an `extern type` in
// scope, as opposed to a Lyric record or union class: only an extern class's
// array is a JDK parameter type a slice can be narrowed to.
func isExternClassElem(ctx: in FuncCtx, cls: in String): Bool {
  val dotted = cls.replace("/", ".")
  for name in mapKeys(ctx.externTypes) {
    match mapGet(ctx.externTypes, name) {
      case Some(fqn) -> if fqn == dotted { return true }
      case None -> ()
    }
  }
  false
}

func lowerAutoFfiStaticCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  javaFqn: in String,
  methodName: in String,
  args: in List[CallArg],
  callSpan: in Span,
): JvmType {
  // Buffer each arg's lowering so coercions can be inserted per-overload.
  val argBufs: List[List[LInsn]] = newList()
  val argDescs: List[String] = newList()
  val scoreDescs: List[String] = newList()
  // `narrowedFlags[i]` (#6745) is true exactly when `ffiScoreDescFor` narrowed
  // this argument's score-only descriptor away from its real erased one — the
  // ONLY case `scoreParamMatch`'s reverse-compatibility arm may fire for; see
  // that function's doc comment.
  val narrowedFlags: List[Bool] = newList()
  var i = 0
  while i < args.count {
    val buf: List[LInsn] = newList()
    val aTy = lowerCallArg(ctx, buf, args[i])
    argBufs.add(buf)
    val erasedDesc = jvmTypeToDescStr(aTy)
    argDescs.add(erasedDesc)
    val scoreDesc = ffiScoreDescFor(ctx, callArgExpr(args[i]), erasedDesc)
    scoreDescs.add(scoreDesc)
    narrowedFlags.add(scoreDesc != erasedDesc)
    i = i + 1
  }

  val binaryName = javaFqn.replace(".", "/")

  match loadClass(ctx.autoFfi, javaFqn) {
    case None -> {
      if ctx.autoFfi.jmodsDir.length > 0 or ctx.autoFfi.jarPaths.count > 0 {
        // Metadata was available but the class wasn't found — hard compile error.
        panic("JVM auto-FFI: class '" + javaFqn + "' not found in JDK jmods or LYRIC_FFI_JARS")
      }
      // No JDK / JARs found.  Fall back to the legacy object-typed binding;
      // resolution may fail at JVM link time.
      // For constructors, LNew + LDup must appear before args on the operand stack.
      val paramTys: List[JvmType] = newList()
      if methodName == "new" {
        insns.add(LNew(className = binaryName))
        insns.add(LDup)
      }
      var j = 0
      while j < argBufs.count {
        val buf = argBufs[j]
        var k = 0
        while k < buf.count {
          insns.add(buf[k])
          k = k + 1
        }
        paramTys.add(JRef(className = "java/lang/Object"))
        j = j + 1
      }
      if methodName == "new" {
        // No-metadata constructor fallback: Object-typed invokespecial <init>.
        insns.add(LInvokespecial(owner = binaryName, name = "<init>", params = paramTys, ret = JVoid))
        JRef(className = binaryName)
      } else {
        insns.add(
          LInvokestatic(owner = binaryName, name = methodName, params = paramTys, ret = JRef(className = "java/lang/Object"))
        )
        JRef(className = "java/lang/Object")
      }
    }
    case Some(ci) -> {
      // Intercept "new" pseudo-method: T.new(args) → new + dup + invokespecial <init>.
      if methodName == "new" {
        return lowerAutoFfiConstructorCall(ctx, insns, ci, args, callSpan)
      }
      match findBestMethod(ctx.autoFfi, ci, methodName, scoreDescs, true, narrowedFlags) {
        case None -> {
          // No static overload matches — compile-time diagnostic.
          var argStr = ""
          var ai = 0
          while ai < argDescs.count {
            if ai > 0 {
              argStr = argStr + ", "
            }
            argStr = argStr + argDescs[ai]
            ai = ai + 1
          }
          panic(
            "JVM auto-FFI: no matching static overload for '" + javaFqn + "." + methodName + "(" + argStr +
              ")' — check the method name, argument types, and that it is a static method"
          )
        }
        case Some(method) -> {
          if not method.isStatic {
            panic(
              "JVM auto-FFI: '" + javaFqn + "." + methodName +
                "' is an instance method, not static; call it on an instance value, not on the type name"
            )
          }
          val paramDescs = parseDescriptorParams(method.descriptor)
          val retDesc = returnDescFromMethodDesc(method.descriptor)
          val retJvm = descStrToJvmType(retDesc)
          val paramJvms: List[JvmType] = newList()
          var j = 0
          while j < argBufs.count {
            val buf = argBufs[j]
            var k = 0
            while k < buf.count {
              insns.add(buf[k])
              k = k + 1
            }
            val paramDesc = if j < paramDescs.count { paramDescs[j] } else { argDescs[j] }
            emitFfiCoerce(ctx, insns, argDescs[j], paramDesc)
            paramJvms.add(descStrToJvmType(paramDesc))
            j = j + 1
          }
          if ci.isInterface {
            insns.add(LInvokestaticIface(owner = ci.binaryName, name = methodName, params = paramJvms, ret = retJvm))
          } else {
            insns.add(LInvokestatic(owner = ci.binaryName, name = methodName, params = paramJvms, ret = retJvm))
          }
          // A byte-returning JDK method yields the signed byte; mask to the
          // canonical unsigned form (see maskByteUnsigned).
          match retJvm {
            case JByte -> maskByteUnsigned(insns)
            case JChar -> guardAutoFfiCharResultJvm(ctx, insns)
            case _ -> ()
          }
          retJvm
        }
      }
    }
  }
}

// Instance method call on a JDK class through auto-FFI.  The receiver is
// already on the operand stack when this is called; this function lowers
// `args`, resolves the overload from metadata, and emits `invokevirtual`.
func lowerAutoFfiInstanceCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  ci: in ClassInfo,
  methodName: in String,
  args: in List[CallArg],
  slotTys: in List[JvmType],
): JvmType {
  val argBufs: List[List[LInsn]] = newList()
  val argDescs: List[String] = newList()
  val scoreDescs: List[String] = newList()
  // See `lowerAutoFfiStaticCall`'s identical `narrowedFlags` comment (#6745).
  val narrowedFlags: List[Bool] = newList()
  var i = 0
  while i < args.count {
    val buf: List[LInsn] = newList()
    val rawTy = lowerCallArg(ctx, buf, args[i])
    // An argument bound for an erased element/key/value slot of a primitive
    // declared type (`slotTys`, see `erasedCollectionArgSlotTys`) is converted
    // to that type here, so `emitFfiCoerce` boxes it as the slot's wrapper
    // (#7782).
    val slotTy = if i < slotTys.count { slotTys[i] } else { JVoid }
    val aTy = if isJvmPrimitiveElemType(rawTy) and isJvmPrimitiveElemType(slotTy) and canWidenPrimitiveJvm(rawTy, slotTy) {
      coerceArgTo(buf, rawTy, slotTy)
      slotTy
    } else {
      rawTy
    }
    argBufs.add(buf)
    val erasedDesc = jvmTypeToDescStr(aTy)
    argDescs.add(erasedDesc)
    val scoreDesc = ffiScoreDescFor(ctx, callArgExpr(args[i]), erasedDesc)
    scoreDescs.add(scoreDesc)
    narrowedFlags.add(scoreDesc != erasedDesc)
    i = i + 1
  }
  match findBestInstanceMethod(ctx.autoFfi, ci, methodName, scoreDescs, narrowedFlags) {
    case None -> {
      var argStr = ""
      var ai = 0
      while ai < argDescs.count {
        if ai > 0 {
          argStr = argStr + ", "
        }
        argStr = argStr + argDescs[ai]
        ai = ai + 1
      }
      val fqn = ci.binaryName.replace("/", ".")
      panic("JVM auto-FFI: no matching instance or inherited method for '" + fqn + "." + methodName + "(" + argStr + ")'")
    }
    case Some(method) -> {
      val paramDescs = parseDescriptorParams(method.descriptor)
      val retDesc = returnDescFromMethodDesc(method.descriptor)
      val retJvm = descStrToJvmType(retDesc)
      // A `[Ljava/lang/Object; -> [B` arg coercion (see `emitFfiCoerce`)
      // emits a back-branch loop, and the StackMapTable generator assumes an
      // empty operand stack at every branch target.  The receiver is already
      // on the stack here, so stash it to a temp first, run the (now
      // empty-stack) arg lowering + coercions, then reload it before the
      // invoke.  Only done when such a coercion is actually present, to leave
      // the common path's bytecode shape unchanged.
      var needsRecvStash = false
      var nj = 0
      while nj < paramDescs.count {
        if nj < argDescs.count and argDescs[nj] == "[Ljava/lang/Object;" and paramDescs[nj] == "[B" {
          needsRecvStash = true
        }
        nj = nj + 1
      }
      val recvSlot = if needsRecvStash {
        val rs = allocSlot(ctx, "__ffi_recv_" + freshLabel(ctx), JRef(className = ci.binaryName))
        insns.add(LAstoreAs(slot = rs, className = ci.binaryName))
        rs
      } else {
        -1
      }
      val paramJvms: List[JvmType] = newList()
      // When the receiver was stashed, accumulate each coerced arg into a temp
      // slot too, so we can reload `receiver, arg0, arg1, …` in order after all
      // the (empty-stack-safe) coercion loops have run.
      val argSlots: List[Int] = newList()
      var j = 0
      while j < argBufs.count {
        val buf = argBufs[j]
        var k = 0
        while k < buf.count {
          insns.add(buf[k])
          k = k + 1
        }
        val paramDesc = if j < paramDescs.count { paramDescs[j] } else { argDescs[j] }
        emitFfiCoerce(ctx, insns, argDescs[j], paramDesc)
        val pj = descStrToJvmType(paramDesc)
        paramJvms.add(pj)
        if needsRecvStash {
          val aslot = allocSlot(ctx, "__ffi_arg_" + freshLabel(ctx), pj)
          emitStore(insns, aslot, pj)
          argSlots.add(aslot)
        }
        j = j + 1
      }
      if needsRecvStash {
        insns.add(LAload(slot = recvSlot))
        var aj = 0
        while aj < argSlots.count {
          emitLoad(insns, argSlots[aj], paramJvms[aj])
          aj = aj + 1
        }
      }
      if ci.isInterface {
        // The receiver's static type is a JDK INTERFACE (`java.util.List`,
        // `java.lang.CharSequence`, …): dispatch via `invokeinterface` with
        // its count operand — `invokevirtual` against an interface owner
        // fails at class load (IncompatibleClassChangeError / VerifyError).
        // `ClassInfo.isInterface` was parsed for exactly this but never
        // consulted here (docs/59 §4).
        insns.add(
          LInvokeinterface(
            owner = ci.binaryName,
            name = methodName,
            params = paramJvms,
            ret = retJvm,
            argCount = 1 + jvmArgSlotCount(paramJvms)
          )
        )
      } else {
        insns.add(LInvokevirtual(owner = ci.binaryName, name = methodName, params = paramJvms, ret = retJvm))
      }
      // A byte-returning JDK method yields the signed byte; mask to the
      // canonical unsigned form (see maskByteUnsigned).
      match retJvm {
        case JByte -> maskByteUnsigned(insns)
        case JChar -> guardAutoFfiCharResultJvm(ctx, insns)
        case _ -> ()
      }
      retJvm
    }
  }
}

// A `Char` is a Unicode scalar value, never a surrogate half (docs/01 §2.1,
// #8225), so a `char` a JDK call or static field yields is checked at the
// boundary by the lazily-emitted `__lyricFfiChar` helper.
func guardAutoFfiCharResultJvm(ctx: in FuncCtx, insns: in List[LInsn]): Unit {
  val ps: List[JvmType] = newList()
  ps.add(JChar)
  insns.add(LInvokestatic(owner = ctx.pkgName, name = "__lyricFfiChar", params = ps, ret = JChar))
  markRuntimeHelper(ctx, "__lyricFfiChar")
}

// Per-argument erased-slot types (`boxForErasedSlot`'s `slotTy`) for an
// instance call on the JDK class backing a Lyric collection (#7782): each
// argument that is an element, key, or value of `recv` maps to the JVM type
// of the matching generic argument of `recv`'s recorded instantiation
// (`erasedSlotJvmType`); every other position is `JVoid`.  An empty list
// means no argument is an element slot, or `recv`'s instantiation is not
// known.  `List[T]`'s `add(x)`/`add(i, x)`/`set(i, x)`/`contains`/`indexOf`/
// `lastIndexOf`/`remove(x)`, `Set[T]`'s `add`/`contains`/`remove`, and
// `Map[K, V]`'s `put`/`get`/`containsKey`/`containsValue`/`getOrDefault`/
// `putIfAbsent` (the `Map` spellings the `HashMap` intrinsics in
// `lowerMethodCall` do not already cover).
func erasedCollectionArgSlotTys(
  ctx: in FuncCtx, recv: in Expr, cls: in String, memberName: in String, argc: in Int
): List[JvmType] {
  val slotTys: List[JvmType] = newList()
  val isList = cls == "java/util/ArrayList" or cls == "java/util/List"
  val isSet = cls == "java/util/HashSet" or cls == "java/util/Set"
  val isMap = cls == "java/util/HashMap" or cls == "java/util/Map"
  if isList or isSet {
    val elemAtArg = if argc == 1 and (memberName == "add" or memberName == "contains" or memberName == "remove") {
      0
    } else if isList and argc == 1 and (memberName == "indexOf" or memberName == "lastIndexOf") {
      0
    } else if isList and argc == 2 and (memberName == "add" or memberName == "set") {
      1
    } else {
      -1
    }
    if elemAtArg < 0 {
      return slotTys
    }
    val elemTy = erasedSlotJvmType(ctx, recv, 1, 0)
    var i = 0
    while i < argc {
      if i == elemAtArg {
        slotTys.add(elemTy)
      } else {
        slotTys.add(JVoid)
      }
      i = i + 1
    }
  } else if isMap {
    val keyTy = erasedSlotJvmType(ctx, recv, 2, 0)
    val valTy = erasedSlotJvmType(ctx, recv, 2, 1)
    if argc == 1 and (memberName == "get" or memberName == "containsKey" or memberName == "remove") {
      slotTys.add(keyTy)
    } else if argc == 1 and memberName == "containsValue" {
      slotTys.add(valTy)
    } else if argc == 2 and (memberName == "put" or memberName == "getOrDefault" or memberName == "putIfAbsent") {
      slotTys.add(keyTy)
      slotTys.add(valTy)
    }
  }
  slotTys
}

// Constructor call on a JDK class through auto-FFI.  `T.new(args)` maps to
// `new <class>; dup; <args>; invokespecial <init>`.  Receiver reference is
// produced by the `new` opcode and duplicated so the initialised reference
// remains on the stack after `invokespecial` consumes the bottom copy.
// Abstract classes are rejected at compile time under `error[J005]`: emitting
// `new` for an abstract class would otherwise produce bytecode that throws
// `InstantiationError` at runtime instead of a clear diagnostic (#2215).
func lowerAutoFfiConstructorCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  ci: in ClassInfo,
  args: in List[CallArg],
  callSpan: in Span,
): JvmType {
  if ci.isAbstract {
    val fqn = ci.binaryName.replace("/", ".")
    val pos = callSpan.startPos
    panic(
      "error[J005]: " + pos.line.toString() + ":" + pos.column.toString() +
        ": JVM auto-FFI: cannot construct abstract class '" +
        fqn +
        "' — declare a concrete subclass and instantiate that instead"
    )
  }
  val argBufs: List[List[LInsn]] = newList()
  val argDescs: List[String] = newList()
  val scoreDescs: List[String] = newList()
  // See `lowerAutoFfiStaticCall`'s identical `narrowedFlags` comment (#6745).
  val narrowedFlags: List[Bool] = newList()
  var i = 0
  while i < args.count {
    val buf: List[LInsn] = newList()
    val aTy = lowerCallArg(ctx, buf, args[i])
    argBufs.add(buf)
    val erasedDesc = jvmTypeToDescStr(aTy)
    argDescs.add(erasedDesc)
    val scoreDesc = ffiScoreDescFor(ctx, callArgExpr(args[i]), erasedDesc)
    scoreDescs.add(scoreDesc)
    narrowedFlags.add(scoreDesc != erasedDesc)
    i = i + 1
  }
  match findBestConstructor(ctx.autoFfi, ci, scoreDescs, narrowedFlags) {
    case None -> {
      var argStr = ""
      var ai = 0
      while ai < argDescs.count {
        if ai > 0 {
          argStr = argStr + ", "
        }
        argStr = argStr + argDescs[ai]
        ai = ai + 1
      }
      val fqn = ci.binaryName.replace("/", ".")
      panic("JVM auto-FFI: no matching constructor for 'new " + fqn + "(" + argStr + ")' — check argument types")
    }
    case Some(ctor) -> {
      // Lower and coerce every argument into a temp slot BEFORE emitting
      // `new; dup`: an arg coercion may branch (the `[Ljava/lang/Object;` →
      // `[B` conversion loop), and the StackMapTable declares an empty
      // operand stack at every branch target — running it with the
      // uninitialised receiver refs on the stack fails verification (hit by
      // `String(byte[], "UTF-8")` in the Std.FileHost kernel).
      val paramDescs = parseDescriptorParams(ctor.descriptor)
      val paramJvms: List[JvmType] = newList()
      val argSlots: List[Int] = newList()
      var j = 0
      while j < argBufs.count {
        val buf = argBufs[j]
        var k = 0
        while k < buf.count {
          insns.add(buf[k])
          k = k + 1
        }
        val paramDesc = if j < paramDescs.count { paramDescs[j] } else { argDescs[j] }
        emitFfiCoerce(ctx, insns, argDescs[j], paramDesc)
        val pj = descStrToJvmType(paramDesc)
        paramJvms.add(pj)
        val aslot = allocSlot(ctx, "__ctor_arg_" + freshLabel(ctx), pj)
        emitStore(insns, aslot, pj)
        argSlots.add(aslot)
        j = j + 1
      }
      insns.add(LNew(className = ci.binaryName))
      insns.add(LDup)
      var lj = 0
      while lj < argSlots.count {
        emitLoad(insns, argSlots[lj], paramJvms[lj])
        lj = lj + 1
      }
      insns.add(LInvokespecial(owner = ci.binaryName, name = "<init>", params = paramJvms, ret = JVoid))
      JRef(className = ci.binaryName)
    }
  }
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

// Replace an erased Lyric slice (`[Ljava/lang/Object;`, top of stack) with a
// freshly built `elemCls[]`, `checkcast`ing each element — the reference-typed
// counterpart of `emitUnboxObjectArray`. Safe whenever every element genuinely
// is (or is null): the elements of an `Object[]` backing a `slice[ExternType]`
// are never further boxed/wrapped, so a per-element `checkcast` is a real type
// narrowing, not a representation change. Needed for #6977's parameter-side
// half: an ordinary Lyric caller's `slice[ExternType]` LOCAL/PARAMETER value
// is `Object[]`-typed under the erased ABI (a fresh literal is `ArrayList`-
// typed instead, `coerceArgToCtx`'s other branch), so passing it into an
// extern-interface impl's narrowed reference-array parameter needs this same
// copy-and-narrow treatment `coerceArgTo`'s `JRef(ArrayList)` branch already
// applies to a fresh literal.
func emitNarrowObjectArrayRef(ctx: in FuncCtx, insns: in List[LInsn], elemCls: in String): Unit {
  val elemTy = JRef(className = elemCls)
  val srcSlot = allocSlot(
    ctx,
    "__narrow_arr_src_" + freshLabel(ctx),
    JArray(elem = JRef(className = "java/lang/Object"))
  )
  val dstSlot = allocSlot(ctx, "__narrow_arr_dst_" + freshLabel(ctx), JArray(elem = elemTy))
  val idxSlot = allocSlot(ctx, "__narrow_arr_idx_" + freshLabel(ctx), JInt)
  val lenSlot = allocSlot(ctx, "__narrow_arr_len_" + freshLabel(ctx), JInt)
  val loopL = freshLabel(ctx)
  val endL = freshLabel(ctx)
  insns.add(LAstoreAs(slot = srcSlot, className = "[Ljava/lang/Object;"))
  insns.add(LAload(slot = srcSlot))
  insns.add(LArraylength)
  insns.add(LAnewarray(className = elemCls))
  insns.add(LAstoreAs(slot = dstSlot, className = jvmTypeToDescStr(JArray(elem = elemTy))))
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
  insns.add(LCheckcast(className = elemCls))
  insns.add(LAastore)
  insns.add(LIinc(slot = idxSlot, delta = 1))
  insns.add(LGoto(label = loopL))
  insns.add(LLabel(name = endL))
  insns.add(LAload(slot = dstSlot))
}

// `coerceArgTo` with the additions it cannot make itself (no `FuncCtx` to
// allocate loop-temp slots, see `emitArrayToArrayListJvm`'s comment on the
// same constraint): narrowing an erased slice value into a JVM array whose
// element type is narrower than `Object`, needed when a `slice[Elem]`
// return/argument narrows for an extern-interface `impl`
// (`implTypeExprToJvm`'s own doc comment: "a primitive slice element needs
// the real primitive array too" — #6977 review follow-up on #5931/#6970).
// Two source shapes carry the SAME erased slice value under Lyric's ABI and
// both need narrowing:
//   - `JRef("java/util/ArrayList")` — a freshly constructed slice value
//     (a literal, or any List-typed expression) — narrowed via
//     `ArrayList.toArray()` + a copy loop.
//   - `JArray(elem = Object)` — an ALREADY-erased `Object[]`, the shape a
//     `slice[Elem]`-typed LOCAL or PARAMETER carries once stored in a slot
//     (the ordinary erased ABI, #6977's parameter-side gap: forwarding such
//     a value into a narrowed impl parameter/return hit this untouched) —
//     narrowed via the same copy loop directly, no `toArray()` needed since
//     it is already an array.
// Delegates to `coerceArgTo` for every other shape.
func coerceArgToCtx(ctx: in FuncCtx, insns: in List[LInsn], fromTy: in JvmType, toTy: in JvmType): Unit {
  // An erased value reaching a slice slot may be the `Object[]` a slice is,
  // or the `ArrayList` a bracket literal built where no slice was expected
  // of it (a tuple element, #8147); the package's helper converts either.
  if isErasedObject(fromTy) and isObjectSliceJvm(toTy) {
    emitErasedToSliceJvm(ctx, insns)
    return
  }
  match fromTy {
    case JRef(fromCls) -> {
      if fromCls == "java/util/ArrayList" {
        match toTy {
          case JArray(elemTy) -> {
            if isJvmPrimitiveElemType(elemTy) {
              val taPs: List[JvmType] = newList()
              insns.add(
                LInvokevirtual(
                  owner = "java/util/ArrayList",
                  name = "toArray",
                  params = taPs,
                  ret = JArray(elem = JRef(className = "java/lang/Object"))
                )
              )
              emitUnboxObjectArray(ctx, insns, elemTy)
            } else {
              match elemTy {
                case JRef(elemCls) -> {
                  if elemCls == "java/lang/Object" {
                    coerceArgTo(insns, fromTy, toTy)
                  } else {
                    val taPs2: List[JvmType] = newList()
                    insns.add(
                      LInvokevirtual(
                        owner = "java/util/ArrayList",
                        name = "toArray",
                        params = taPs2,
                        ret = JArray(elem = JRef(className = "java/lang/Object"))
                      )
                    )
                    emitNarrowObjectArrayRef(ctx, insns, elemCls)
                  }
                }
                case _ -> coerceArgTo(insns, fromTy, toTy)
              }
            }
          }
          case _ -> coerceArgTo(insns, fromTy, toTy)
        }
      } else {
        coerceArgTo(insns, fromTy, toTy)
      }
    }
    case JArray(fromElemTy) -> {
      match fromElemTy {
        case JRef(fromElemCls) -> {
          if fromElemCls == "java/lang/Object" {
            match toTy {
              case JArray(toElemTy) -> {
                if isJvmPrimitiveElemType(toElemTy) {
                  emitUnboxObjectArray(ctx, insns, toElemTy)
                } else {
                  match toElemTy {
                    case JRef(toElemCls) -> {
                      if toElemCls == "java/lang/Object" {
                        coerceArgTo(insns, fromTy, toTy)
                      } else {
                        emitNarrowObjectArrayRef(ctx, insns, toElemCls)
                      }
                    }
                    case _ -> coerceArgTo(insns, fromTy, toTy)
                  }
                }
              }
              case _ -> coerceArgTo(insns, fromTy, toTy)
            }
          } else {
            coerceArgTo(insns, fromTy, toTy)
          }
        }
        case _ -> if isJvmPrimitiveElemType(fromElemTy) and isArrayListJvm(toTy) {
          emitPrimArrayToListJvm(ctx, insns, fromElemTy)
        } else {
          coerceArgTo(insns, fromTy, toTy)
        }
      }
    }
    case _ -> coerceArgTo(insns, fromTy, toTy)
  }
}

func isObjectSliceJvm(t: in JvmType): Bool {
  match t {
    case JArray(e) -> match e { case JRef(c) -> c == "java/lang/Object"; case _ -> false }
    case _ -> false
  }
}

func emitErasedToSliceJvm(ctx: in FuncCtx, insns: in List[LInsn]): Unit {
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/Object"))
  insns.add(
    LInvokestatic(
      owner = ctx.pkgName,
      name = erasedToSliceHelperName(),
      params = ps,
      ret = JArray(elem = JRef(className = "java/lang/Object"))
    )
  )
  markRuntimeHelper(ctx, erasedToSliceHelperName())
}

func isArrayListJvm(t: in JvmType): Bool {
  match t {
    case JRef(c) -> c == "java/util/ArrayList"
    case _ -> false
  }
}

// A primitive array (top of stack) as a fresh `ArrayList` of its boxed
// elements, through the package's static helper (#8041).
func emitPrimArrayToListJvm(ctx: in FuncCtx, insns: in List[LInsn], elem: in JvmType): Unit {
  val name = arrToListHelperName(elem)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = elem))
  insns.add(LInvokestatic(owner = ctx.pkgName, name = name, params = ps, ret = JRef(className = "java/util/ArrayList")))
  markRuntimeHelper(ctx, name)
}

// An `ArrayList` (top of stack) as a fresh primitive array of its unboxed
// elements, through the package's static helper (#8041).
func emitListToPrimArrayJvm(ctx: in FuncCtx, insns: in List[LInsn], elem: in JvmType): Unit {
  val name = listToArrHelperName(elem)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/util/ArrayList"))
  insns.add(LInvokestatic(owner = ctx.pkgName, name = name, params = ps, ret = JArray(elem = elem)))
  markRuntimeHelper(ctx, name)
}

// Push a benign default value of `ty` (only reached if a construction call is
// missing an argument — the type-checker normally guarantees arity).
func pushDefaultValue(insns: in List[LInsn], ty: in JvmType): Unit {
  match ty {
    case JLong -> insns.add(LLconst(v = 0i64))
    case JDouble -> insns.add(LDconst(v = 0.0))
    case JRef(_) -> insns.add(LAconstNull)
    case JArray(_) -> insns.add(LAconstNull)
    case JVoid -> insns.add(LNop)
    case _ -> insns.add(LIconst(v = 0))
  }
}

// Reorder construction arguments to the constructor's field-declaration order.
// A `<init>` consumes fields positionally; named-argument call sites (`Point(y
// = 2, x = 1)`) must be permuted to match.  All-positional calls are returned
// unchanged (already in declaration order).
// One entry per FIELD (length always == fields.count): `Some(arg)` when the
// call site supplied that field — paired as the type checker pairs them, a
// named argument by name and a positional one into the next free field — and
// `None` when it was omitted (the field's declared default is
// used at the construction site).  Padding omitted slots per-field, rather
// than compacting to only the supplied args, is what keeps `fields[i]` aligned
// with its own value when a NON-trailing defaulted field is omitted while a
// later field is supplied (`R(a = 1, c = 9)` on `record R { a, b = 2, c = 3 }`
// — the compacting form put `c`'s value into `b` and defaulted `c`, #6146).
func orderCtorArgsPadded(fields: in List[JvmCaseField], args: in List[CallArg]): List[Option[CallArg]] {
  var anyNamed = false
  var i = 0
  while i < args.count {
    match args[i] {
      case CANamed(_, _, _) -> {
        anyNamed = true
      }
      case _ -> ()
    }
    i = i + 1
  }
  val result: List[Option[CallArg]] = newList()
  if not anyNamed {
    // Positional: field f takes args[f] when supplied, else None.  A positional
    // call can only omit TRAILING fields (the front-end enforces this), so
    // position is a faithful field index.
    var p = 0
    while p < fields.count {
      if p < args.count {
        result.add(Some(value = args[p]))
      } else {
        result.add(None)
      }
      p = p + 1
    }
    return result
  }
  // Each named argument takes the field it names, then the positional ones
  // fill the free fields left to right (`Lyric.Parser.pairCallArgs`, as the
  // type checker pairs them).
  val names: List[String] = newList()
  for fld in fields {
    names.add(fld.name)
  }
  match pairCallArgs(names, 0, args) {
    case Ok(slots) -> {
      for ai in slots {
        result.add(if ai >= 0 { Some(value = args[ai]) } else { None })
      }
    }
    case Err(_) -> {
      // Not a pairing the type checker accepts: fill each field by name only.
      val byName: Map[String, CallArg] = newMap()
      var j = 0
      while j < args.count {
        match args[j] {
          case CANamed(nm, _, _) -> {
            if not byName.containsKey(nm) {
              byName.add(nm, args[j])
            }
          }
          case _ -> ()
        }
        j = j + 1
      }
      var f = 0
      while f < fields.count {
        result.add(mapGet(byName, fields[f].name))
        f = f + 1
      }
    }
  }
  result
}

// A `Task[X]` return head resolves the bare ctor key to `Std.Task`'s
// non-generic kernel record, which a built-in handle is never.
func dropKernelTaskRecordForHead(head: in List[String], cls: in Option[String]): Option[String] {
  if head.count == 1 and head[0] == "Task" {
    return dropKernelTaskRecordClass(cls)
  }
  cls
}

// A free-function call's invoke descriptor must use `sig.ret` verbatim (it
// has to match the callee's actually emitted method descriptor for JVM
// linking, docs/44 J4 M-1 — `sig.ret` for a generic-record return is the
// erased `java/lang/Object`, same as the emitted method). `sig.recordRetClass`
// (#6399) is a separate side-channel: when set, the CALL RESULT'S value is
// narrowed with a `checkcast` right after the invoke (a no-op at runtime —
// the value already IS that class — but it re-anchors the JVM verifier's
// tracked type for the pushed value, and the tracked JvmType this function
// returns, from `Object` to the real record class). Mirrors the established
// "narrow at the call/bind site" idiom used for `closureRetTy` (D-progress-
// 745) and generic match-bind unboxing (#4877) rather than leaving every
// downstream consumer — here, a direct field read — to fall through the
// erased-Object fallback's bundle-wide `field:<name>` lookup, which can
// silently collide with an unrelated type's same-named field.
func narrowStaticCallResult(ctx: in FuncCtx, insns: in List[LInsn], sig: in JvmFuncSig): JvmType {
  match sig.recordRetClass {
    case Some(cls) -> {
      insns.add(LCheckcast(className = cls))
      JRef(className = cls)
    }
    case None -> {
      if sig.recordRetHead.count == 0 {
        return sig.ret
      }
      val cls = if sig.recordRetHead.count == 1 {
        ctorClassFor(ctx, sig.recordRetHead[0])
      } else {
        mapGet(ctx.ctors, joinSegsDotted(sig.recordRetHead))
      }
      // A `Task[X]` return head resolves the bare ctor key to `Std.Task`'s
      // non-generic kernel record, which a built-in handle is never.
      match dropKernelTaskRecordForHead(sig.recordRetHead, cls) {
        case Some(c) -> {
          insns.add(LCheckcast(className = c))
          JRef(className = c)
        }
        case None -> sig.ret
      }
    }
  }
}

// A `Self`-declared return substituted against the CALL SITE's own known
// concrete receiver class (#6431, the JVM analog of MSIL's D-progress-753/755
// non-receiver-`Self`-param fix, applied to the RETURN position instead).
// `sig.ret` stays the erased `java/lang/Object` (matching the interface
// slot's own descriptor, required for the `invokevirtual`/`invokeinterface`
// to link); when `sig.retIsSelf` is set, the call result is narrowed with a
// `checkcast <cls>` right after the invoke — a no-op at runtime (the value
// already IS that class) that re-anchors the JVM verifier's tracked type, and
// the tracked JvmType this function returns, from `Object` to the receiver's
// own concrete class. Sound because `checkImplConformance` guarantees an
// impl/record method declared to return `Self` returns exactly its own
// target type, so the checkcast can never throw for a checker-accepted
// program. Mirrors `narrowStaticCallResult` (#6399) above, but keyed to the
// CALL SITE's receiver class (`cls`) rather than a class name fixed at
// signature-registration time — the concrete class a `Self` return actually
// yields is whichever class the receiver itself is, not something knowable
// when the sig was registered.
//
// For an interface dispatch (`sig.isIface`, `LInvokeinterface`), `cls` is the
// interface's own class name — exactly the type the checker assigns a
// `Self`-returning call through an interface receiver (T0113) — and
// `checkcast` against an interface type is legal JVM bytecode (JVMS §6.5
// places no restriction on the target being a class vs. an interface), so
// narrowing here is exactly as sound as the non-interface case. This used to
// early-out on `sig.isIface` and leave the tracked type at the erased
// `sig.ret` (`java/lang/Object`), reasoning the interface-typed T0113 result
// was unreachable in practice for a narrowing that mattered (#6436 review
// disposition) — but an UNANNOTATED local bound from such a call
// (`val x = m.fresh()`) tracks as raw `Object` codegen-internally regardless
// of what the type checker itself infers, so a later method call on it fell
// to the erased auto-FFI guess instead of dispatching via `invokeinterface`
// (#7586). Callers pass the dispatch/receiver class name as `cls` whether the
// call site emitted `invokevirtual` or `invokeinterface`; this function
// narrows either way when `sig.retIsSelf`.
func narrowSelfCallResult(insns: in List[LInsn], sig: in JvmFuncSig, cls: in String): JvmType {
  if sig.retIsSelf {
    insns.add(LCheckcast(className = cls))
    JRef(className = cls)
  } else {
    sig.ret
  }
}

// Lower a record / union-case construction to `new`/`invokespecial`.  Arguments
// are reordered to field-declaration order and coerced to each field's declared
// type.  A record yields its own class type; a union case yields the union's
// sealed-interface type (so the value flows into interface-typed slots and
// `match` re-narrows via checkcast).
func lowerConstruction(ctx: in FuncCtx, insns: in List[LInsn], className: in String, args: in List[CallArg]): JvmType {
  val fieldsOpt: Option[List[JvmCaseField]] = mapGet(ctx.caseFields, className)
  match fieldsOpt {
    case Some(fields) -> {
      // Evaluate every provided argument into a fresh local BEFORE `new; dup`
      // (#5003).  An argument expression can itself contain internal
      // branches/labels whose StackMapTable assumes the operand stack is
      // empty at entry — the `mapGet` intrinsic's containsKey-gated
      // Some/None construction is the common case (`Ok(mapGet(m, k))`).  If
      // `new; dup` ran first, those two uninitialized-object stack slots
      // would sit underneath the argument's own branch labels, desyncing the
      // verifier's declared frame from the actual runtime stack shape
      // ("Inconsistent stackmap frames").  Storing each argument to a local
      // first guarantees the stack is empty when any such branching argument
      // lowers, regardless of the enclosing constructor call.
      // Per-field, padded (length == fields.count): `Some` = supplied by the
      // call site, `None` = omitted (use the field's declared default).  Every
      // field resolves against ITS OWN slot, so an omitted non-trailing
      // defaulted field can't shift a later supplied field's value into it
      // (#6146).
      val ordered = orderCtorArgsPadded(fields, args)
      // A primitive value for a bare type-parameter field (`b: T`, erased to
      // `Object`) is stored UNBOXED here (`rawTys[i]` is its type, `JVoid`
      // for every other field) and boxed only when reloaded below, once every
      // argument bound to the same type parameter has been lowered: each is
      // then widened to the widest of their ACTUAL types and boxed as it
      // (#7782), so `Two(a = aLong, b = 4)` and `Two(a = longCall(), b = 4)`
      // both store two `java.lang.Long`s — the checker instantiates `T` at
      // that widest type.  Deciding from the arguments' lowered types rather
      // than a pre-lowering peek means an argument the peek cannot see
      // through (a call, a binary operation) can never be narrowed (#7790).
      // Boxing after `new; dup` is safe: widening and `valueOf` are
      // straight-line.
      val rawTys: List[JvmType] = newList()
      val argSlots: List[Int] = newList()
      var i = 0
      while i < fields.count {
        val fty = fields[i].ty
        val valueExpr: Option[Expr] = match ordered[i] {
          case Some(arg) -> Some(value = callArgExpr(arg))
          // Field omitted at the call site: use its declared default-value
          // expression (#5908).  The JVM-zero-value fallback
          // (`pushDefaultValue` below) is only correct for a field with no
          // source-level default, which the type checker should never let
          // through as omitted.  Evaluate the default expression exactly like
          // a supplied argument (same reason as above: it can itself branch,
          // so it must land in a local before `new`/`dup` put uninitialized-
          // object slots on the stack).
          case None -> fields[i].dflt
        }
        match valueExpr {
          case Some(ve) -> {
            val aTy = lowerValueExpr(ctx, insns, ve)
            if fields[i].paramIdx >= 0 and isRefJvm(fty) and isJvmPrimitiveElemType(aTy) {
              val rawSlot = allocSlot(ctx, "__ctor_raw_" + freshLabel(ctx), aTy)
              emitStore(insns, rawSlot, aTy)
              argSlots.add(rawSlot)
              rawTys.add(aTy)
            } else {
              // `coerceValueTo` (not bare `coerceArgTo`) so a raw JDK
              // primitive array flowing into a declared `slice[T]` field
              // boxes into the erased `[Ljava/lang/Object;` representation
              // the field descriptor (and this arg slot's StackMapTable
              // entry) declares (#5572).
              coerceValueTo(ctx, insns, aTy, fty)
              val slot = allocSlot(ctx, "__ctor_arg_" + freshLabel(ctx), fty)
              emitStore(insns, slot, fty)
              argSlots.add(slot)
              rawTys.add(JVoid)
            }
          }
          case None -> {
            argSlots.add(-1)
            rawTys.add(JVoid)
          }
        }
        i = i + 1
      }
      val paramPrims = ctorParamWidestLowered(fields, argSlots, rawTys)
      insns.add(LNew(className = className))
      insns.add(LDup)
      val paramTys: List[JvmType] = newList()
      var j = 0
      while j < fields.count {
        val fty = fields[j].ty
        paramTys.add(fty)
        if argSlots[j] < 0 {
          pushDefaultValue(insns, fty)
        } else if isJvmPrimitiveElemType(rawTys[j]) {
          emitLoad(insns, argSlots[j], rawTys[j])
          val widest = match mapGet(paramPrims, fields[j].paramIdx) { case Some(t) -> t; case None -> JVoid }
          boxForErasedSlot(insns, rawTys[j], widest)
        } else {
          emitLoad(insns, argSlots[j], fty)
        }
        j = j + 1
      }
      insns.add(LInvokespecial(owner = className, name = "<init>", params = paramTys, ret = JVoid))
      if jvmClassIsUnionCase(className) {
        JRef(className = jvmUnionBaseClass(className))
      } else {
        JRef(className = className)
      }
    }
    case None -> {
      // Unknown constructor class (should not occur — every registered ctor has
      // a field entry).  Emit null to keep the stack balanced.
      insns.add(LAconstNull)
      JRef(className = className)
    }
  }
}

// For `lowerConstruction`: the widest of the lowered primitive types of the
// values bound to each type parameter (keyed by `JvmCaseField.paramIdx`),
// from `rawTys` (a value's lowered type when it was stored unboxed, `JVoid`
// otherwise).  A parameter one of whose values was NOT stored as a primitive
// (an already-boxed, erased value — its box type is unknown) maps to `JVoid`,
// so each of its primitive values keeps its own box type rather than
// guessing (#7790).
func ctorParamWidestLowered(
  fields: in List[JvmCaseField], argSlots: in List[Int], rawTys: in List[JvmType]
): Map[Int, JvmType] {
  val widest: Map[Int, JvmType] = newMap()
  val unknown: Map[Int, Bool] = newMap()
  var i = 0
  while i < fields.count {
    val pIdx = fields[i].paramIdx
    if pIdx >= 0 and argSlots[i] >= 0 {
      if isJvmPrimitiveElemType(rawTys[i]) {
        val prev = match mapGet(widest, pIdx) { case Some(t) -> t; case None -> JVoid }
        widest[pIdx] = widerPrimitiveJvm(prev, rawTys[i])
      } else {
        unknown[pIdx] = true
      }
    }
    i = i + 1
  }
  for k in mapKeys(unknown) {
    widest[k] = JVoid
  }
  widest
}

// The argument expression of a CallArg (positional or named).
func callArgExpr(arg: in CallArg): Expr {
  match arg {
    case CAPositional(e) -> e
    case CANamed(_, e, _) -> e
  }
}

// The name a path-shaped expression resolves to, or "" if the expression is not
// a bare/qualified path.  An `out`/`inout` argument must be an assignable
// variable (the mode checker guarantees V0001–V0006); this recovers its name.
func pathExprName(e: in Expr): String {
  match e.kind {
    case EPath(p) -> {
      val n = p.segments.count
      if n == 0 {
        ""
      } else {
        p.segments[n - 1]
      }
    }
    case _ -> ""
  }
}

// True when `modes` declares at least one `out`/`inout` parameter.
func anyHolderMode(modes: in List[ParamMode]): Bool {
  var i = 0
  while i < modes.count {
    if isHolderMode(modes[i]) {
      return true
    }
    i = i + 1
  }
  false
}

// Emit a static call whose callee has one or more `out`/`inout` parameters
// (#1763, D183).  Each such argument is passed as a reference to its place
// (`Lyric$Ref$<K>`, see the place-reference section of 01_types.l): the
// callee reads and writes the place itself while the call runs, so a write
// the callee makes to the place through any other path (a field of an object
// it was also given, a closure it calls, a second argument naming the same
// place) is seen through the parameter, and nothing is copied back after the
// call.  Inside a protected member the writes therefore happen while the
// member holds its lock.
//
// Evaluation order (D171, #8171): the arguments are evaluated once each, in
// order, a place's object path included — `prepareHolderPlace` lowers a
// field-access argument's receiver (`cells[at(0)]` in `cells[at(0)].v`) into
// a temp slot at the argument's own turn, and every by-value argument is
// lowered into a temp slot at its turn.  Only then are the references built
// (`buildPlaceRefs`); building one reads nothing, since the callee reads the
// place when it uses the parameter.  The push loop then reloads the temps in
// declaration order.  `callArgs` is already reordered/defaulted to match
// `sig.params`.
//
// Record one by-reference argument's place in the parallel bookkeeping lists.
// A local needs nothing evaluated; a field access `obj.field` (#3628, JVM
// analog of MSIL #3547) lowers its receiver into its own temp slot and
// records the slot + class, which the field reference is built over.
// `hRecvSlot` is -1 (and `hRecvCls` "") for the local case.
func prepareHolderPlace(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  calleeLabel: in String,
  bi: in Int,
  argExpr: in Expr,
  elemTy: in JvmType,
  hArgIdx: in List[Int],
  hElemTy: in List[JvmType],
  hBackName: in List[String],
  hRecvSlot: in List[Int],
  hRecvCls: in List[String],
): Unit {
  val name = pathExprName(argExpr)
  if name != "" {
    match lookupSlot(ctx, name) {
      case Some(_) -> {
        hArgIdx.add(bi)
        hElemTy.add(elemTy)
        hBackName.add(name)
        hRecvSlot.add(0 - 1)
        hRecvCls.add("")
      }
      case None -> {
        // A bare field of the receiver inside an instance method (a
        // protected-type member passing its own field on, #8184) is the
        // place `this.<name>`, referred to through `this` like `self.<name>`.
        val fieldCls = match ctx.selfClass {
          case Some(cls) -> match selfFieldType(ctx, name) { case Some(_) -> cls; case None -> "" }
          case None -> ""
        }
        if fieldCls.length == 0 {
          panic(
            "Jvm.Codegen: out/inout argument '" + name + "' to '" + calleeLabel +
              "' is not a local, parameter or field of the receiver (the mode checker should have rejected this)"
          )
        }
        val rSlot = allocSlot(ctx, "__holderrecv$" + calleeLabel + "$" + toString(bi), JRef(className = fieldCls))
        insns.add(LAload(slot = 0))
        insns.add(LAstoreAs(slot = rSlot, className = fieldCls))
        hArgIdx.add(bi)
        hElemTy.add(elemTy)
        hBackName.add(name)
        hRecvSlot.add(rSlot)
        hRecvCls.add(fieldCls)
      }
    }
    return
  }
  match argExpr.kind {
    case EMember(recv, fieldName) -> {
      val recvTy = narrowErasedReceiverJvm(ctx, insns, recv, lowerExpr(ctx, insns, recv))
      match recvTy {
        case JRef(cls) -> {
          val rSlot = allocSlot(ctx, "__holderrecv$" + calleeLabel + "$" + toString(bi), JRef(className = cls))
          insns.add(LAstoreAs(slot = rSlot, className = cls))
          hArgIdx.add(bi)
          hElemTy.add(elemTy)
          hBackName.add(fieldName)
          hRecvSlot.add(rSlot)
          hRecvCls.add(cls)
        }
        case _ -> panic(
          "Jvm.Codegen: out/inout argument " + toString(bi) + " to '" + calleeLabel +
            "' is a field access on a non-reference receiver (the mode checker should have rejected this)"
        )
      }
    }
    case _ -> panic(
      "Jvm.Codegen: out/inout argument " + toString(bi) + " to '" + calleeLabel +
        "' is not an assignable variable or field (the mode checker should have rejected this)"
    )
  }
}

// Build each recorded place's reference into a temp slot appended to
// `hTempSlot`.
func buildPlaceRefs(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  calleeLabel: in String,
  hArgIdx: in List[Int],
  hElemTy: in List[JvmType],
  hBackName: in List[String],
  hRecvSlot: in List[Int],
  hRecvCls: in List[String],
  hTempSlot: in List[Int],
): Unit {
  var k = 0
  while k < hArgIdx.count {
    val elemTy = hElemTy[k]
    emitPlaceRef(ctx, insns, calleeLabel, elemTy, hBackName[k], hRecvSlot[k], hRecvCls[k])
    val iface = refIfaceName(elemTy)
    val tmpSlot = allocSlot(ctx, "__placeref$" + calleeLabel + "$" + toString(hArgIdx[k]), JRef(className = iface))
    insns.add(LAstoreAs(slot = tmpSlot, className = iface))
    hTempSlot.add(tmpSlot)
    k = k + 1
  }
}

// Push the reference to one place, for a parameter whose place has type
// `elemTy` (the callee's view of it):
//  - a field `recv.name` (`recvSlot >= 0`): a reference reading and writing
//    the field of the object in `recvSlot`;
//  - an `out`/`inout` parameter of the current function: its own reference,
//    passed on as it is when the callee sees the place as the same JVM type,
//    or wrapped in a reference that converts between the two views;
//  - a local: a reference to the heap cell the local lives in.  Every local
//    passed by reference is hoisted to a cell (`noteByRefLocals`),
//    so its value has one location the callee, the caller and any closure all
//    reach, for as long as the local lives.
func emitPlaceRef(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  calleeLabel: in String,
  elemTy: in JvmType,
  name: in String,
  recvSlot: in Int,
  recvCls: in String,
): Unit {
  if recvSlot >= 0 {
    val fty = match recordFieldType(ctx, recvCls, name) {
      case Some(t) -> t
      case None -> JRef(className = "java/lang/Object")
    }
    emitLoad(insns, recvSlot, JRef(className = recvCls))
    emitRefObject(ctx, insns, 0, JRef(className = recvCls), recvCls, name, fty, elemTy)
    return
  }
  match mapGet(ctx.hoistedCellSlot, name) {
    case Some(cellSlot) -> {
      val cellElemTy = match mapGet(ctx.hoistedCellType, name) { case Some(t) -> t; case None -> elemTy }
      val cellType = JArray(elem = cellElemTy)
      emitLoad(insns, cellSlot, cellType)
      emitRefObject(ctx, insns, 1, cellType, "", "", cellElemTy, elemTy)
      return
    }
    case None -> ()
  }
  match lookupSlot(ctx, name) {
    case Some(slot) -> {
      match mapGet(ctx.refParamSlot, slot) {
        case Some(refSlot) -> {
          val placeTy = match mapGet(ctx.refParamElemType, slot) { case Some(t) -> t; case None -> elemTy }
          val inner = JRef(className = refIfaceName(placeTy))
          emitLoad(insns, refSlot, inner)
          if not refViewsAgree(placeTy, elemTy) {
            emitRefObject(ctx, insns, 2, inner, "", "", placeTy, elemTy)
          }
        }
        // Every `var` a block passes by reference is hoisted when the block
        // is entered (`noteByRefLocals`), and the type checker accepts no
        // other local as an `out`/`inout` argument (T0085), so a plain slot
        // here is a compiler defect; it is reported, never compiled by copy.
        case None -> panic(
          "Jvm.Codegen: '" + name + "' is passed to an out/inout parameter of '" + calleeLabel +
            "' but is neither a `var` hoisted to a heap cell nor an out/inout parameter, so it cannot be passed by reference (a compiler defect: please report it with this program)"
        )
      }
    }
    case None -> panic("Jvm.Codegen: out/inout argument '" + name + "' to '" + calleeLabel + "' lost its local")
  }
}

// True when a reference to a place of type `placeTy` can be handed, as it is,
// to a callee that sees the place as type `elemTy`: the same type, or two
// reference types the callee only narrows with a `checkcast` when it reads
// (`emitRefGet`).  An array, or a primitive seen as a boxed type-parameter
// value, needs a converting reference instead.
func refViewsAgree(placeTy: in JvmType, elemTy: in JvmType): Bool {
  if placeTy == elemTy {
    return true
  }
  match elemTy {
    case JRef(toCls) -> match placeTy {
      case JRef(_) -> true
      case JArray(_) -> toCls == "java/lang/Object"
      case _ -> false
    }
    case _ -> false
  }
}

// Wrap the object on the stack in a place reference for a parameter that
// sees the place as `elemTy`, and push the reference.  `accessKind` says what
// the object (of type `oType`) is and how the place of type `placeTy` is
// reached from it: 0, a field `fieldName` of class `fieldOwner`; 1, element 0
// of a local's heap cell; 2, another place reference.  The reference class is
// synthesised once per package per shape (`placeRefClass`).
func emitRefObject(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  accessKind: in Int,
  oType: in JvmType,
  fieldOwner: in String,
  fieldName: in String,
  placeTy: in JvmType,
  elemTy: in JvmType,
): Unit {
  val cls = placeRefClass(ctx, accessKind, oType, fieldOwner, fieldName, placeTy, elemTy)
  val oSlot = allocSlot(ctx, "__placeref_o_" + freshLabel(ctx), oType)
  emitStore(insns, oSlot, oType)
  insns.add(LNew(className = cls))
  insns.add(LDup)
  emitLoad(insns, oSlot, oType)
  val ctorPs: List[JvmType] = newList()
  ctorPs.add(oType)
  insns.add(LInvokespecial(owner = cls, name = "<init>", params = ctorPs, ret = JVoid))
}

// The package's place-reference class for one shape (see `emitRefObject`),
// synthesised on first use into `ctx.closureAcc` as `<pkg>$Ref$<n>`: a class
// implementing `Lyric$Ref$<K>` over one field `$o`, whose `get` reads the
// place and converts it to the callee's view, and whose `set` converts the
// callee's value back and writes the place.  The conversions are the ones a
// by-value argument and an assignment make (`coerceArgToCtx`,
// `coerceHolderWriteBack`).
func placeRefClass(
  ctx: in FuncCtx,
  accessKind: in Int,
  oType: in JvmType,
  fieldOwner: in String,
  fieldName: in String,
  placeTy: in JvmType,
  elemTy: in JvmType,
): String {
  val iface = refIfaceName(elemTy)
  markRefIface(ctx, elemTy)
  // The name spells the shape, so a second use of the shape finds the class.
  val shape = toString(accessKind) + "|" + typeDescriptor(oType) + "|" + fieldOwner + "|" + fieldName + "|" +
    typeDescriptor(placeTy) +
    "|" +
    typeDescriptor(elemTy)
  val cls = ctx.pkgName + "$Ref$" + mangleRefShape(shape)
  var i = 0
  while i < ctx.closureAcc.count {
    if ctx.closureAcc[i].closureClass == cls {
      return cls
    }
    i = i + 1
  }
  val valTy = refValueType(elemTy)
  // `get()`: slot 0 is `this`.
  val gctx = placeRefBodyCtx(ctx, cls, valTy)
  allocSlot(gctx, "__ref_this", JRef(className = cls))
  val g: List[LInsn] = newList()
  g.add(LAload(slot = 0))
  g.add(LGetfield(owner = cls, name = "$o", t = oType))
  emitPlaceRead(gctx, g, accessKind, fieldOwner, fieldName, placeTy)
  coerceArgToCtx(gctx, g, placeTy, elemTy)
  emitReturn(g, valTy)
  // `set(v)`: slot 0 is `this`, slot 1 the value.  The value is converted
  // into a temp before `$o` is pushed, so a conversion that branches runs on
  // an empty operand stack.
  val sctx = placeRefBodyCtx(ctx, cls, JVoid)
  allocSlot(sctx, "__ref_this", JRef(className = cls))
  val vSlot = allocSlot(sctx, "__ref_v", valTy)
  val st: List[LInsn] = newList()
  emitLoad(st, vSlot, valTy)
  match elemTy {
    case JRef(ecls) -> {
      if ecls != "java/lang/Object" {
        st.add(LCheckcast(className = ecls))
      }
    }
    case JArray(_) -> st.add(LCheckcast(className = typeDescriptor(elemTy)))
    case _ -> ()
  }
  coerceHolderWriteBack(sctx, st, elemTy, placeTy, "ref")
  val tSlot = allocSlot(sctx, "__ref_t", placeTy)
  emitStore(st, tSlot, placeTy)
  st.add(LAload(slot = 0))
  st.add(LGetfield(owner = cls, name = "$o", t = oType))
  if accessKind == 1 {
    st.add(LIconst(v = 0))
  }
  emitLoad(st, tSlot, placeTy)
  emitPlaceWrite(sctx, st, accessKind, fieldOwner, fieldName, placeTy)
  st.add(LReturn)
  val setPs: List[JvmType] = newList()
  setPs.add(valTy)
  val setFn = LFunc(
    flags = ACC_PUBLIC,
    name = "set",
    params = setPs,
    ret = JVoid,
    insns = st,
    maxStack = 16,
    maxLocals = sctx.slotTicker.count
  )
  val extra: List[LFunc] = newList()
  extra.add(setFn)
  val caps: List[LClosureCapture] = newList()
  caps.add(LClosureCapture(captureName = "$o", captureType = oType))
  val noPs: List[JvmType] = newList()
  ctx.closureAcc.add(
    LClosure(
      closureClass = cls,
      ifaceClass = iface,
      ifaceMethod = "get",
      captures = caps,
      methodParams = noPs,
      methodRet = valTy,
      bodyInsns = g,
      bodyMaxLocals = gctx.slotTicker.count,
      extraMethods = extra
    )
  )
  cls
}

// `shape` spelled with only the characters a JVM class name may contain,
// injectively: `_` escapes itself and each character a name may not hold.
func mangleRefShape(shape: in String): String {
  var acc = ""
  var i = 0
  while i < shape.length {
    val c = shape[i]
    acc = acc +
      (
        if c == '_' {
          "__"
        } else if c == '/' {
          "_s"
        } else if c == ';' {
          "_e"
        } else if c == '[' {
          "_a"
        } else if c == '.' {
          "_d"
        } else if c == '|' {
          "_p"
        } else if c == '<' {
          "_l"
        } else if c == '>' {
          "_g"
        } else {
          shape.substring(i, 1)
        }
      )
    i = i + 1
  }
  acc
}

// A fresh `FuncCtx` for a method body of the place-reference class `cls`.
func placeRefBodyCtx(ctx: in FuncCtx, cls: in String, retTy: in JvmType): FuncCtx {
  makeFuncCtx(
    ctx.pkgName,
    cls,
    ctx.funcSigs,
    ctx.caseFields,
    ctx.ctors,
    ctx.externTypes,
    ctx.autoFfi,
    retTy,
    ctx.moduleVals,
    ctx.configFieldTypes,
    ctx.opaqueTypes,
    ctx.closureAcc,
    ctx.usedRuntimeHelpers,
    ctx.importsStdString,
    ctx.aliasTargets
  )
}

// Read the place from the object on the stack (see `emitRefObject` for
// `accessKind`), leaving its value of type `placeTy`.
func emitPlaceRead(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  accessKind: in Int,
  fieldOwner: in String,
  fieldName: in String,
  placeTy: in JvmType,
): Unit {
  if accessKind == 0 {
    emitFieldLoadOpaqueAware(ctx, insns, fieldOwner, fieldName, placeTy)
  } else if accessKind == 1 {
    insns.add(LIconst(v = 0))
    emitArrayLoad(insns, placeTy)
  } else {
    emitRefGet(ctx, insns, placeTy)
  }
}

// Write the place: the stack holds the object (and, for a cell, the index 0)
// and the value of type `placeTy`.
func emitPlaceWrite(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  accessKind: in Int,
  fieldOwner: in String,
  fieldName: in String,
  placeTy: in JvmType,
): Unit {
  if accessKind == 0 {
    emitFieldStoreOpaqueAware(ctx, insns, fieldOwner, fieldName, placeTy)
  } else if accessKind == 1 {
    emitArrayStore(insns, placeTy)
  } else {
    emitRefSet(ctx, insns, placeTy)
  }
}

// Lower the by-value argument `arg` for parameter `pi` into a fresh temp slot
// and record it in `bvIdx`/`bvSlots`.  `boxPrimArrays` applies the byte-array
// boxing coercion, which branches; branch targets require an empty operand
// stack (see the slice-shaped-param stash in `lowerGeneralStaticCall`), so
// only the static form, which has nothing stacked, asks for it.
func stashByValueArg(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  sig: in JvmFuncSig,
  pi: in Int,
  arg: in CallArg,
  boxPrimArrays: Bool,
  bvIdx: in List[Int],
  bvSlots: in List[Int],
): Unit {
  val aTy = lowerCallArg(ctx, insns, arg)
  var slotTy = aTy
  if pi < sig.params.count {
    if boxPrimArrays and isPrimitiveArrayToObjectArray(aTy, sig.params[pi]) {
      match aTy {
        case JArray(fe) -> emitBoxPrimitiveArray(ctx, insns, fe)
        case _ -> ()
      }
    } else {
      coerceArgToCtx(ctx, insns, aTy, sig.params[pi])
    }
    slotTy = sig.params[pi]
  }
  val s = allocSlot(ctx, "__hbv_" + freshLabel(ctx), slotTy)
  emitStore(insns, s, slotTy)
  bvSlots.add(s)
  bvIdx.add(pi)
}

// Evaluate every argument of a by-reference call in order (places and
// by-value temps), then build the place references.  `boxPrimArrays` is
// `stashByValueArg`'s.
func lowerHolderCallArgs(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  calleeLabel: in String,
  sig: in JvmFuncSig,
  callArgs: in List[CallArg],
  boxPrimArrays: Bool,
  hArgIdx: in List[Int],
  hTempSlot: in List[Int],
  hElemTy: in List[JvmType],
  hBackName: in List[String],
  hRecvSlot: in List[Int],
  hRecvCls: in List[String],
  bvIdx: in List[Int],
  bvSlots: in List[Int],
): Unit {
  var bi = 0
  while bi < callArgs.count {
    val isHolder = if bi < sig.paramModes.count { isHolderMode(sig.paramModes[bi]) } else { false }
    if isHolder {
      val elemTy = if bi < sig.refElems.count { sig.refElems[bi] } else { sig.params[bi] }
      prepareHolderPlace(
        ctx,
        insns,
        calleeLabel,
        bi,
        callArgExpr(callArgs[bi]),
        elemTy,
        hArgIdx,
        hElemTy,
        hBackName,
        hRecvSlot,
        hRecvCls
      )
    } else {
      stashByValueArg(ctx, insns, sig, bi, callArgs[bi], boxPrimArrays, bvIdx, bvSlots)
    }
    bi = bi + 1
  }
  buildPlaceRefs(ctx, insns, calleeLabel, hArgIdx, hElemTy, hBackName, hRecvSlot, hRecvCls, hTempSlot)
}

// Push a by-reference call's prepared arguments in declaration order.
func pushHolderCallArgs(
  insns: in List[LInsn],
  sig: in JvmFuncSig,
  argCount: in Int,
  hArgIdx: in List[Int],
  hTempSlot: in List[Int],
  bvIdx: in List[Int],
  bvSlots: in List[Int],
): Unit {
  var ai = 0
  while ai < argCount {
    val isHolder = if ai < sig.paramModes.count { isHolderMode(sig.paramModes[ai]) } else { false }
    if isHolder {
      insns.add(LAload(slot = holderTempSlotFor(hArgIdx, hTempSlot, ai)))
    } else {
      val bs = holderTempSlotFor(bvIdx, bvSlots, ai)
      val lTy = if ai < sig.params.count { sig.params[ai] } else { JRef(className = "java/lang/Object") }
      emitLoad(insns, bs, lTy)
    }
    ai = ai + 1
  }
}

// Convert a genuine reference array (top of stack, e.g. the `Object[]` a
// `slice[T]` value is passed as at a call boundary) into a fresh `ArrayList`
// wrapping its elements, via `new ArrayList(Arrays.asList(arr))`.  Needs a
// temp slot to reorder the stack for the `invokespecial <init>` call, so it
// lives here (where `ctx` is available) rather than in `coerceArgTo` (which
// has no `FuncCtx` to allocate one).  #5842 JVM parity: a callee writes an
// `out`/`inout` `slice[T]` place as the `Object[]` its parameter type is,
// but a `slice[T]` local can be `ArrayList`-backed at the value level
// (`TSlice` only erases to `JArray` at the FFI/signature boundary, #4700) —
// storing the raw array into an `ArrayList`-typed place faulted at
// class-verification time (`VerifyError` on the later `ArrayList.get(...)`
// call).
func emitArrayToArrayListJvm(ctx: in FuncCtx, insns: in List[LInsn], label: in String): Unit {
  val asListPs: List[JvmType] = newList()
  asListPs.add(JArray(elem = JRef(className = "java/lang/Object")))
  insns.add(
    LInvokestatic(
      owner = "java/util/Arrays",
      name = "asList",
      params = asListPs,
      ret = JRef(className = "java/util/List")
    )
  )
  val listSlot = allocSlot(ctx, "__ref_list$" + label, JRef(className = "java/util/List"))
  insns.add(LAstoreAs(slot = listSlot, className = "java/util/List"))
  insns.add(LNew(className = "java/util/ArrayList"))
  insns.add(LDup)
  insns.add(LAload(slot = listSlot))
  val alInitPs: List[JvmType] = newList()
  alInitPs.add(JRef(className = "java/util/Collection"))
  insns.add(LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = alInitPs, ret = JVoid))
}

// Coerce a value a callee writes through a place reference (typed `fromTy`,
// the callee's view of the place) into the place's own type `toTy`, routing
// an array-shaped value flowing into an `ArrayList`-typed target
// through `emitArrayToArrayListJvm` (the direction `coerceArgTo` does not
// handle, #5842) and falling back to `coerceArgTo` for every other shape.
func coerceHolderWriteBack(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  fromTy: in JvmType,
  toTy: in JvmType,
  label: in String,
): Unit {
  match fromTy {
    case JArray(_) -> {
      match toTy {
        case JRef(toCls) -> {
          if toCls == "java/util/ArrayList" {
            emitArrayToArrayListJvm(ctx, insns, label)
          } else {
            coerceArgTo(insns, fromTy, toTy)
          }
        }
        case _ -> coerceArgTo(insns, fromTy, toTy)
      }
    }
    case _ -> coerceArgTo(insns, fromTy, toTy)
  }
}

// The classfile name a static call to `funcName` invokes.  A dot-named
// function's name, its specialisations' included (`Box.get__Int`, #8173), is
// the `TypeName$member` its registration recorded (#7501): JVMS §4.2.2
// forbids a `.` in a method name.
func staticCallJvmName(sig: in JvmFuncSig, funcName: in String): String {
  if funcName.contains(".") and sig.jvmMethodName.length > 0 {
    sig.jvmMethodName
  } else {
    funcName
  }
}

func lowerStaticCallWithHolders(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  funcName: in String,
  sig: in JvmFuncSig,
  callArgs: in List[CallArg],
): JvmType {
  // Parallel lists (index into callArgs, temp slot, element type, write-back
  // local name or field name + receiver slot/class) rather than a
  // record-valued map, matching the bootstrap-safe style used elsewhere in
  // this file.
  val hArgIdx: List[Int] = newList()
  val hTempSlot: List[Int] = newList()
  val hElemTy: List[JvmType] = newList()
  val hBackName: List[String] = newList()
  val hRecvSlot: List[Int] = newList()
  val hRecvCls: List[String] = newList()
  val bvSlots: List[Int] = newList()
  val bvIdx: List[Int] = newList()
  lowerHolderCallArgs(
    ctx,
    insns,
    funcName,
    sig,
    callArgs,
    true,
    hArgIdx,
    hTempSlot,
    hElemTy,
    hBackName,
    hRecvSlot,
    hRecvCls,
    bvIdx,
    bvSlots
  )
  pushHolderCallArgs(insns, sig, callArgs.count, hArgIdx, hTempSlot, bvIdx, bvSlots)
  insns.add(
    LInvokestatic(owner = sig.owner, name = staticCallJvmName(sig, funcName), params = sig.params, ret = sig.ret)
  )
  narrowStaticCallResult(ctx, insns, sig)
}

// True when any declared parameter is a reference array — the erased Lyric
// slice shape whose argument may need the branching byte-array boxing
// conversion, forcing the stash-all-args-first call form.
func anyRefArrayParam(params: in List[JvmType]): Bool {
  var i = 0
  while i < params.count {
    match params[i] {
      case JArray(e) -> {
        match e {
          case JRef(_) -> {
            return true
          }
          case _ -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

// Linear lookup of the temp slot prepared for the by-reference (or by-value)
// argument at call-arg index `argIdx` (the parallel-list companion to
// `lowerStaticCallWithHolders`).
func holderTempSlotFor(hArgIdx: in List[Int], hTempSlot: in List[Int], argIdx: in Int): Int {
  var i = 0
  while i < hArgIdx.count {
    if hArgIdx[i] == argIdx {
      return hTempSlot[i]
    }
    i = i + 1
  }
  panic("Jvm.Codegen: argument temp slot not found for argument index " + toString(argIdx))
}

// Emit a virtual (or interface) method call whose callee has one or more
// `out`/`inout` parameters (#1763).  Mirrors `lowerStaticCallWithHolders` but
// emits `invokevirtual`/`invokeinterface` instead of `invokestatic`.  The
// receiver must already be on the operand stack when this is called (pushed by
// the caller via `lowerExpr` or `LAload(0)` for sibling calls).  `args` are the
// user-level arguments (not including `this`); `sig.params` are the declared
// JVM param types (also not including `this`).
//
// `sig.isIface` selects the opcode exactly as the non-holder call path already
// does (see the `lowerMethodCall` `sig.isIface` branch): when the receiver's
// static type is an interface, `sig` was registered by `registerIfaceSig`
// under `<ifaceClass>#<method>`, and `invokevirtual` against an interface
// owner is illegal per the JVM spec — it either fails class-load verification
// or, in the milder case, throws `IncompatibleClassChangeError` at the call
// site (#3604).  This function used to hard-code `invokevirtual`
// unconditionally, so ANY `out`/`inout`-parameter interface method dispatched
// through an interface-typed binding or parameter (abstract, `impl`-overridden
// or a default `IMFunc` body alike) crashed at runtime — the by-reference path
// is reached before the by-value path's `isIface` check ever runs.
func lowerVirtualCallWithHolders(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  owner: in String,
  methodName: in String,
  sig: in JvmFuncSig,
  args: in List[CallArg],
): JvmType {
  val hArgIdx: List[Int] = newList()
  val hTempSlot: List[Int] = newList()
  val hElemTy: List[JvmType] = newList()
  val hBackName: List[String] = newList()
  val hRecvSlot: List[Int] = newList()
  val hRecvCls: List[String] = newList()
  val bvSlots: List[Int] = newList()
  val bvIdx: List[Int] = newList()
  lowerHolderCallArgs(
    ctx,
    insns,
    owner + "." + methodName,
    sig,
    args,
    false,
    hArgIdx,
    hTempSlot,
    hElemTy,
    hBackName,
    hRecvSlot,
    hRecvCls,
    bvIdx,
    bvSlots
  )
  pushHolderCallArgs(insns, sig, args.count, hArgIdx, hTempSlot, bvIdx, bvSlots)
  // A `Self` return narrows against the dispatch class exactly as the
  // by-value path does (#6431/#6437), right after the invoke.
  if sig.isIface {
    insns.add(
      LInvokeinterface(
        owner = owner,
        name = methodName,
        params = sig.params,
        ret = sig.ret,
        argCount = 1 + jvmArgSlotCount(sig.params)
      )
    )
    narrowSelfCallResult(insns, sig, owner)
  } else {
    insns.add(LInvokevirtual(owner = owner, name = methodName, params = sig.params, ret = sig.ret))
    narrowSelfCallResult(insns, sig, owner)
  }
}

// Resolve a general (non-construction, non-self) call's `JvmFuncSig` from the
// cross-package function registry, by keys that identify one declaration
// (D336): the function the type checker resolved the call to (its site), the
// calling package's own package-scoped key (a package-private function
// included, #7147), or the `Pkg/name` key of the package a qualified path
// names (an aliased import is already expanded to its real package by
// `Lyric.AliasRewriter`).  Exact-arity keys (`...@<argc>`) are tried before
// the name keys so same-name overloads pick the descriptor matching this
// call's argument count; a call that relies on parameter defaults misses the
// arity key and takes the name key.
//
// A default expression is lowered in whichever package calls the function or
// builds the record, but means the names of the package that declares it, so
// `Lyric.Pipeline.pipeCheckedDefaults` writes each of its bare calls as the
// declaring package's qualified path before the default is registered
// (#8850); the qualified key answers it here.
//
// Shared by `lowerGeneralStaticCall` (the actual call site) and
// `scrutineeGenericArgs` (03_match.l's generic-instantiation recovery for a
// `match callee(...) { … }` scrutinee) so both agree on which package's
// signature a qualified call resolves to (#5976 follow-up).
pub func resolveGeneralFuncSig(
  ctx: in FuncCtx, funcName: in String, path: in ModulePath, argc: in Int
): Option[JvmFuncSig] {
  resolveGeneralFuncSigExact(ctx, funcName, path, argc)
}

// The signature of the function the checker resolved the call at `path` to
// (`~callee~<site key>`, a rendered `Pkg::name(P1,P2)`), when it is the
// function `funcName` being lowered, or the specialisation Mono renamed it to
// (`f__Int`), which lives in the declaring package or in the calling one
// (D336).  Dot-named functions are keyed by their class and are not looked up
// here.
func siteFuncSigJvm(ctx: in FuncCtx, funcName: in String, path: in ModulePath, argc: in Int): Option[JvmFuncSig] {
  val dp = match mapGet(ctx.externTypes, "~callee~" + recordCopySiteKey(path.span)) {
    case Some(d) -> d
    case None -> return None
  }
  val sep = match dp.indexOf("::") { case Some(i) -> i; case None -> return None }
  val pkg = dp.substring(0, sep)
  val rest = dp.substring(sep + 2, dp.length - sep - 2)
  val name = match rest.indexOf("(") { case Some(j) -> rest.substring(0, j); case None -> rest }
  if name.length == 0 or name.contains(".") {
    return None
  }
  val owners: List[String] = newList()
  if name == funcName {
    owners.add(pkg.replace(".", "/"))
  } else if funcName.startsWith(name + "__") {
    owners.add(pkg.replace(".", "/"))
    owners.add(ctx.pkgName)
  } else {
    return None
  }
  val argcText = match mapGet(ctx.externTypes, "~arity~" + methodCallPathKey(path)) {
    case Some(n) -> if n.startsWith("-") { toString(argc) } else { n }
    case None -> toString(argc)
  }
  for owner in owners {
    val keys: List[String] = newList()
    if owner == ctx.pkgName {
      keys.add(ctx.pkgName + "::" + funcName)
    }
    keys.add(owner + "/" + funcName)
    for k in keys {
      match mapGet(ctx.funcSigs, k + "@" + argcText) {
        case Some(sig) -> return Some(value = sig)
        case None -> ()
      }
      match mapGet(ctx.funcSigs, k) {
        case Some(sig) -> return Some(value = sig)
        case None -> ()
      }
    }
  }
  None
}

// The signature registered for the dot-named function `dotName` of the package
// `owner` (a `/`-separated path): its qualified key, then its package-scoped
// one, each with the exact parameter count before without.
func dotNamedSigOfOwnerJvm(ctx: in FuncCtx, owner: in String, dotName: in String, argc: in Int): Option[JvmFuncSig] {
  val argcSuffix = "@" + toString(argc)
  val keys: List[String] = newList()
  keys.add(owner + "/" + dotName)
  keys.add(owner + "::" + dotName)
  for k in keys {
    match mapGet(ctx.funcSigs, k + argcSuffix) {
      case Some(sig) -> return Some(value = sig)
      case None -> ()
    }
    match mapGet(ctx.funcSigs, k) {
      case Some(sig) -> return Some(value = sig)
      case None -> ()
    }
  }
  None
}

// The signature of the dot-named function (`Type.member`) the checker resolved
// the call at `siteKey` to (`~callee~<site key>`, a rendered
// `Pkg::Type.member(P1,P2)`), found under the declaring package's qualified
// key (D336).  `argc` is the parameter count the call binds.
func siteDotNamedSigJvm(ctx: in FuncCtx, siteKey: in String, dotName: in String, argc: in Int): Option[JvmFuncSig] {
  val dp = match mapGet(ctx.externTypes, "~callee~" + siteKey) { case Some(d) -> d; case None -> return None }
  val sep = match dp.indexOf("::") { case Some(i) -> i; case None -> return None }
  val pkg = dp.substring(0, sep)
  val rest = dp.substring(sep + 2, dp.length - sep - 2)
  val name = match rest.indexOf("(") { case Some(j) -> rest.substring(0, j); case None -> rest }
  if name != dotName {
    return None
  }
  val owner = pkg.replace(".", "/")
  // The declaration the checker picked has its own parameter count, which two
  // overloads that both take the call's arguments (one defaulting more) do not
  // share (#8880).
  dotNamedSigOfOwnerJvm(ctx, owner, dotName, if defPathParamCount(rest) >= 0 { defPathParamCount(rest) } else { argc })
}

// The signature of the dot-named function (`Type.member`) the checker resolved
// a call lowered as the static call `funcName` through `path` to, found by the
// declaration's own parameter count (#8880); `None` for any other call.  The
// checker records the call under its callee's span, with the member name when
// the callee was a member expression.
func siteDotNamedPathSigJvm(ctx: in FuncCtx, funcName: in String, path: in ModulePath): Option[JvmFuncSig] {
  val dotted = if funcName.contains(".") {
    funcName
  } else if path.segments.count == 2 {
    path.segments[0] + "." + path.segments[1]
  } else {
    return None
  }
  val cut = lastIndexOfRaw(dotted, ".")
  val member = if cut >= 0 { dotted.substring(cut + 1, dotted.length - cut - 1) } else { dotted }
  match siteDotNamedSigJvm(ctx, recordCopySiteKey(path.span), dotted, 0) {
    case Some(sig) -> Some(value = sig)
    case None -> siteDotNamedSigJvm(ctx, recordCopySiteKey(path.span) + ":" + member, dotted, 0)
  }
}

// The dot-named function `Type.member` of the package that declares `Type`, as
// the file's import-scoped type map names it (`externTypes[Type]` is the
// dotted `Pkg.Type` of a type the file's own package or an import brings into
// scope).  Used where the checker recorded no site (a dependency package
// compiled without one), so a bare type name still binds to the package the
// file sees it from, never to another package's same-named type.
func typeOwnerDotNamedSigJvm(
  ctx: in FuncCtx, typeName: in String, memberName: in String, argc: in Int
): Option[JvmFuncSig] {
  val fqn = match mapGet(ctx.externTypes, typeName) { case Some(f) -> f; case None -> return None }
  val cut = lastIndexOfRaw(fqn, ".")
  if cut <= 0 or fqn.substring(cut + 1, fqn.length - cut - 1) != typeName {
    return None
  }
  val owner = fqn.substring(0, cut).replace(".", "/")
  val dotName = typeName + "." + memberName
  dotNamedSigOfOwnerJvm(ctx, owner, dotName, argc)
}

// The parameter count a call binds: the overload the type checker resolved it
// to (its parameter count, the `~arity~` seed entry under the callee's site
// key) when the call leaves out defaulted arguments (#8355), else the number
// of arguments written.
func callArityText(ctx: in FuncCtx, path: in ModulePath, argc: in Int): String {
  match mapGet(ctx.externTypes, "~arity~" + methodCallPathKey(path)) {
    case Some(n) -> if n.startsWith("-") { toString(argc) } else { n }
    case None -> toString(argc)
  }
}

// The function a call names by keys that identify one declaration: the
// checker's site (`resolveGeneralFuncSig`), the calling package's own
// package-scoped key (a package-private function included, #7147), or the
// `Pkg/name` key of the package a qualified path names.  Never a bare name.
func resolveGeneralFuncSigExact(
  ctx: in FuncCtx, funcName: in String, path: in ModulePath, argc: in Int
): Option[JvmFuncSig] {
  match siteFuncSigJvm(ctx, funcName, path, argc) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  match siteDotNamedPathSigJvm(ctx, funcName, path) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  val argcSuffix = "@" + callArityText(ctx, path, argc)
  val scopedKey = ctx.pkgName + "::" + funcName
  if path.segments.count > 1 {
    val ownerSegs: List[String] = newList()
    var si = 0
    while si < path.segments.count - 1 {
      ownerSegs.add(path.segments[si])
      si = si + 1
    }
    val ownerKey = joinSegments(ownerSegs, "/")
    // A call qualified with the current package's own name reaches the same
    // function as the bare call, including a package-private one, which only
    // the package-scoped key registers (#8634).
    if ownerKey == ctx.pkgName {
      match mapGet(ctx.funcSigs, scopedKey + argcSuffix) {
        case Some(sig) -> return Some(value = sig)
        case None -> ()
      }
      match mapGet(ctx.funcSigs, scopedKey) {
        case Some(sig) -> return Some(value = sig)
        case None -> ()
      }
    }
    val qkey = ownerKey + "/" + funcName
    match mapGet(ctx.funcSigs, qkey + argcSuffix) {
      case Some(sig) -> return Some(value = sig)
      case None -> ()
    }
    return mapGet(ctx.funcSigs, qkey)
  }
  // Package-scoped keys (`owner::name[@arity]`, `06_items.l`) are registered
  // unconditionally regardless of visibility, since same-package access to
  // a package-private function is always legal.
  match mapGet(ctx.funcSigs, scopedKey + argcSuffix) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  match mapGet(ctx.funcSigs, scopedKey) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  importedFuncSigJvm(ctx, funcName, argcSuffix)
}

// The function a bare name means through the file's imports, for a call the
// checker recorded no site for (a contract clause an `impl` inherits from an
// interface of another package, whose spans belong to that package's file):
// a selectively imported name, then a package imported whole, then one those
// reach, as the checker ranks them (docs/01 §9.2).  The first package that
// declares it wins; a name no import declares stays unresolved.
func importedFuncSigJvm(ctx: in FuncCtx, funcName: in String, argcSuffix: in String): Option[JvmFuncSig] {
  match mapGet(ctx.externTypes, "~ctor-import~" + funcName) {
    case Some(scopedName) -> {
      val cut = scopedName.indexOf("::")
      match cut {
        case Some(c) -> {
          val key = scopedName.substring(0, c) + "/" + scopedName.substring(c + 2, scopedName.length - c - 2)
          match mapGet(ctx.funcSigs, key + argcSuffix) {
            case Some(sig) -> return Some(value = sig)
            case None -> ()
          }
          match mapGet(ctx.funcSigs, key) {
            case Some(sig) -> return Some(value = sig)
            case None -> ()
          }
        }
        case None -> ()
      }
    }
    case None -> ()
  }
  val scopeKeys: List[String] = newList()
  scopeKeys.add("~ctor-pkgs~")
  scopeKeys.add("~ctor-tpkgs~")
  for scopeKey in scopeKeys {
    val pkgs = match mapGet(ctx.externTypes, scopeKey) { case Some(v) -> v; case None -> "" }
    if pkgs.length > 0 {
      for p in split(pkgs, ",") {
        match mapGet(ctx.funcSigs, p + "/" + funcName + argcSuffix) {
          case Some(sig) -> return Some(value = sig)
          case None -> ()
        }
        match mapGet(ctx.funcSigs, p + "/" + funcName) {
          case Some(sig) -> return Some(value = sig)
          case None -> ()
        }
      }
    }
  }
  None
}

// A call to a generic function the monomorphizer left generic, with at
// least one argument bound to a bare type parameter (`genericCallBareParamNames`,
// e.g. `setAdd(s, 5)`'s `item: in T`).  Such an argument is boxed into an
// erased `Object` parameter, and the callee reads it back as `T`'s
// instantiation — which the checker takes as the widest type among the
// arguments bound to `T` and any container argument's element type
// (`s: Set[Long]`).  Every argument is lowered into a temp first, a
// primitive one for a bare `T` unboxed, so each parameter's widest type is
// taken from the arguments' ACTUAL lowered types (never a narrower guess,
// #7790); each primitive is then widened to it and boxed as it on reload
// (#7782).  A parameter with an argument that lowered to a reference (an
// already-boxed value of unknown box type) and no container solution keeps
// each primitive boxed as its own type.  Stashing first also keeps any
// branching argument conversion (`emitBoxPrimitiveArray`) on an empty
// operand stack, like `lowerGeneralStaticCall`'s slice-parameter path.
func lowerGenericStaticCallBoxingByType(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  funcName: in String,
  sig: in JvmFuncSig,
  callArgs: in List[CallArg],
  bareTps: in List[String],
): JvmType {
  val argSlots: List[Int] = newList()
  val slotTys: List[JvmType] = newList()
  val rawTys: List[JvmType] = newList()
  var si = 0
  while si < callArgs.count {
    if si < sig.params.count {
      pushCtorExpect(ctx, sig.params[si])
    }
    val aTy = lowerCallArg(ctx, insns, callArgs[si])
    var stTy = aTy
    var rawTy = JVoid
    if si < sig.params.count {
      popCtorExpect(ctx)
      val tp = if si < bareTps.count { bareTps[si] } else { "" }
      if tp != "" and isRefJvm(sig.params[si]) and isJvmPrimitiveElemType(aTy) {
        rawTy = aTy
      } else if isPrimitiveArrayToObjectArray(aTy, sig.params[si]) {
        match aTy {
          case JArray(fe) -> emitBoxPrimitiveArray(ctx, insns, fe)
          case _ -> ()
        }
        stTy = sig.params[si]
      } else {
        coerceArgToCtx(ctx, insns, aTy, sig.params[si])
        stTy = sig.params[si]
      }
    }
    val slot = allocSlot(ctx, "__garg_" + freshLabel(ctx), stTy)
    emitStore(insns, slot, stTy)
    argSlots.add(slot)
    slotTys.add(stTy)
    rawTys.add(rawTy)
    si = si + 1
  }
  val widest = genericCallContainerPrimitives(ctx, sig, callArgs)
  val containerSolved: Map[String, Bool] = newMap()
  for tpC in mapKeys(widest) {
    containerSolved[tpC] = true
  }
  val unknown: Map[String, Bool] = newMap()
  var wi = 0
  while wi < callArgs.count and wi < bareTps.count {
    val tp = bareTps[wi]
    if tp != "" {
      if isJvmPrimitiveElemType(rawTys[wi]) {
        val prev = match mapGet(widest, tp) { case Some(t) -> t; case None -> JVoid }
        widest[tp] = widerPrimitiveJvm(prev, rawTys[wi])
      } else if not containerSolved.containsKey(tp) {
        unknown[tp] = true
      }
    }
    wi = wi + 1
  }
  for tpU in mapKeys(unknown) {
    widest[tpU] = JVoid
  }
  var li = 0
  while li < argSlots.count {
    if isJvmPrimitiveElemType(rawTys[li]) {
      emitLoad(insns, argSlots[li], rawTys[li])
      val target = match mapGet(widest, bareTps[li]) { case Some(t) -> t; case None -> JVoid }
      boxForErasedSlot(insns, rawTys[li], target)
    } else {
      emitLoad(insns, argSlots[li], slotTys[li])
    }
    li = li + 1
  }
  insns.add(
    LInvokestatic(owner = sig.owner, name = staticCallJvmName(sig, funcName), params = sig.params, ret = sig.ret)
  )
  narrowStaticCallResult(ctx, insns, sig)
}

func lowerGeneralStaticCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  funcName: in String,
  path: in ModulePath,
  args: in List[CallArg],
): JvmType {
  // Construction: a call whose head names a record or union case lowers to a
  // real `new`/`invokespecial` rather than a (non-existent) static method.
  // A package-qualified construction (`IfacePkg.Text(value = ...)`, parsed
  // as a flat multi-segment EPath) must resolve through the FULL dotted
  // path first: the bare-name `ctorClassFor` lookup below is bundle-global
  // first-wins and silently picks an unrelated same-named case from
  // whichever OTHER package happened to register that bare name earlier
  // (#5455) — e.g. a cross-package `impl` method's own package-qualified
  // construction of its interface's payload type resolving to some
  // unrelated stdlib case sharing the same bare name.
  if path.segments.count >= 2 {
    match mapGet(ctx.ctors, joinSegments(path.segments, ".")) {
      case Some(qcls) -> return lowerConstruction(ctx, insns, qcls, args)
      case None -> ()
    }
  }
  // A call the checker resolved to a function is never a construction, and a
  // constructor only the bundle-wide name table knows (a package this file
  // does not see) does not capture a function the file's own package or
  // imports declare (#9130).
  val callIsFunction = match siteFuncSigJvm(ctx, funcName, path, args.count) {
    case Some(_) -> true
    case None -> false
  }
  if not callIsFunction {
    match ctorClassForExpectingScoped(ctx, funcName) {
      case Some(cls) -> return lowerConstruction(ctx, insns, cls, args)
      case None -> ()
    }
    val functionInScope = path.segments.count == 1 and
      match mapGet(ctx.funcSigs, ctx.pkgName + "::" + funcName) {
        case Some(_) -> true
        case None -> false
      }
    if not functionInScope {
      match bundleCtorFallback(ctx, funcName) {
        case Some(cls) -> return lowerConstruction(ctx, insns, cls, args)
        case None -> ()
      }
    }
  }

  // Bare sibling call inside an impl / record / protected-type method body
  // (#1722): when `ctx.selfClass` is set (the enclosing method is an instance
  // method) and `selfClass#funcName` is registered, lower `m(args)` as
  // `aload_0; invokevirtual selfClass.m` rather than a static call.  This
  // covers both the explicit `self.m()` form (which goes through `lowerMethodCall`
  // and already finds `<cls>#m`) and the bare `m()` form here.  Must come after
  // the ctor check above (constructors are never dispatched as instance calls)
  // and before the general funcSigs lookup (to override any static function of
  // the same bare name visible at the call site).  A qualified call
  // (`Kernel.send(h, json)` inside a method that is itself named `send`)
  // names another package's function, never the sibling, exactly as MSIL's
  // `bareSiblingHit` gate decides (#6489); before this gate it was lowered
  // as `aload_0; invokevirtual selfCls.send` with the other function's
  // arguments, bytecode that fails verification (#7846).
  val siblingCls: Option[String] = if path.segments.count <= 1 { ctx.selfClass } else { None }
  // A bare call the checker resolved to a dot-named function `func T.m(self,
  // ...)` rather than the sibling method is `self.m(args)`, which the
  // member dispatch lowers (#8098).
  match siblingCls {
    case Some(_) -> if callResolvedToDotNamedJvm(ctx, methodCallPathKey(path)) {
      val selfRecv = Expr(kind = ESelf, span = path.span)
      val dotCallee = Expr(kind = EMember(receiver = selfRecv, memberName = funcName), span = path.span)
      return lowerCall(ctx, insns, dotCallee, args)
    }
    case None -> ()
  }
  match siblingCls {
    case Some(selfCls) -> {
      match methodSigJvm(ctx, selfCls, funcName, methodCallPathKey(path), args.count) {
        case Some(sig) -> {
          insns.add(LAload(slot = 0))
          val callArgs = reorderAndFillJvmArgs(sig, args)
          if anyHolderMode(sig.paramModes) {
            return lowerVirtualCallWithHolders(ctx, insns, selfCls, funcName, sig, callArgs)
          }
          var ai = 0
          while ai < callArgs.count {
            val aTy = lowerCallArg(ctx, insns, callArgs[ai])
            if ai < sig.params.count {
              coerceArgToCtx(ctx, insns, aTy, sig.params[ai])
            }
            ai = ai + 1
          }
          // A bare sibling call from inside an interface default method
          // (`lowerImplMethod` sets `selfClass = Some(ifClassName)` for an
          // `IMFunc` body, #3604) to another interface member — abstract or
          // default — is registered under `<ifClassName>#<method>` with
          // `isIface = true`; `invokevirtual` against an interface owner
          // throws `IncompatibleClassChangeError`, mirroring the holder-arg
          // fix in `lowerVirtualCallWithHolders` just above.
          if sig.isIface {
            insns.add(
              LInvokeinterface(
                owner = selfCls,
                name = funcName,
                params = sig.params,
                ret = sig.ret,
                argCount = 1 + jvmArgSlotCount(sig.params)
              )
            )
            // A bare sibling call to a `Self`-returning interface default
            // method narrows against `selfCls` too — here that IS the
            // interface itself (T0113), and `narrowSelfCallResult` narrows
            // (checkcast) soundly against an interface class (#7586).
            return narrowSelfCallResult(insns, sig, selfCls)
          }
          insns.add(LInvokevirtual(owner = selfCls, name = funcName, params = sig.params, ret = sig.ret))
          // A bare sibling call to a `Self`-returning method narrows against
          // the enclosing method's own class (#6431/#6437) — for a
          // non-interface `selfCls` this IS the concrete receiver.
          return narrowSelfCallResult(insns, sig, selfCls)
        }
        case None -> ()
      }
    }
    case None -> ()
  }

  // Preferred path: resolve against the cross-package function registry, which
  // carries the callee's declaring host class and its exact JVM descriptor
  // (declared param + return types).  Args are lowered against the resolved
  // signature and coerced to each declared parameter type, so an erased
  // `Object` value (e.g. a tuple element) satisfies a primitive / reference
  // parameter.  This is what makes an imported call (`assertEqualInt` from
  // `Std.Testing`) and a void-returning call link correctly.
  val sigOpt = resolveGeneralFuncSig(ctx, funcName, path, args.count)
  match sigOpt {
    case Some(sig) -> {
      // Std.Core's generic Option/Result predicates lower to `instanceof`
      // against the runtime case class.  They are GENERIC functions — never
      // emitted as JVM methods (excluded from method emission, and the
      // call-site monomorphizer cannot infer type args from an unannotated
      // call-result binding) — so the registered erased call
      // (`Std/Core.isErr(Object)Z`) linked against nothing
      // (NoSuchMethodError; hit across the lyric-storage suite).
      if sig.owner == "Std/Core" and args.count == 1 {
        if funcName == "isErr" {
          lowerCallArg(ctx, insns, args[0])
          insns.add(LInstanceof(className = "Std/Core/Result$Err"))
          return JBoolean
        }
        if funcName == "isOk" {
          lowerCallArg(ctx, insns, args[0])
          insns.add(LInstanceof(className = "Std/Core/Result$Ok"))
          return JBoolean
        }
        if funcName == "isSome" {
          lowerCallArg(ctx, insns, args[0])
          insns.add(LInstanceof(className = "Std/Core/Option$Some"))
          return JBoolean
        }
        if funcName == "isNone" {
          lowerCallArg(ctx, insns, args[0])
          insns.add(LInstanceof(className = "Std/Core/Option$None"))
          return JBoolean
        }
      }
      if sig.owner == "Std/Core" and args.count == 2 {
        if funcName == "unwrapOr" {
          // Generic Option unwrap via the synthesised `__lyricUnwrapOr`
          // helper (see codegen 06's emission note) — the erased-call
          // descriptor otherwise references the phantom `Std/Core/T`.
          val uoT0 = lowerCallArg(ctx, insns, args[0])
          boxIfNeeded(insns, uoT0)
          val uoT1 = lowerCallArg(ctx, insns, args[1])
          boxIfNeeded(insns, uoT1)
          val uoPs: List[JvmType] = newList()
          uoPs.add(JRef(className = "java/lang/Object"))
          uoPs.add(JRef(className = "java/lang/Object"))
          insns.add(
            LInvokestatic(
              owner = ctx.pkgName,
              name = "__lyricUnwrapOr",
              params = uoPs,
              ret = JRef(className = "java/lang/Object")
            )
          )
          return JRef(className = "java/lang/Object")
        }
      }
      val callArgs = reorderAndFillJvmArgs(sig, args)
      // `out`/`inout` parameters pass their places by reference (#1763, D183).
      if anyHolderMode(sig.paramModes) {
        return lowerStaticCallWithHolders(ctx, insns, funcName, sig, callArgs)
      }
      val bareTps = genericCallBareParamNames(sig, callArgs)
      if listContainsNonEmptyStr(bareTps) {
        return lowerGenericStaticCallBoxingByType(ctx, insns, funcName, sig, callArgs, bareTps)
      }
      // A primitive array (e.g. a JDK `getBytes()` / `digest()` `byte[]`, or
      // any other primitive array) passed where a Lyric `slice[T]`
      // (`[Ljava/lang/Object;`) is declared is boxed element-by-element by
      // `emitBoxPrimitiveArray` — a BRANCHING conversion, and the
      // StackMapTable declares an empty operand stack at every branch
      // target, so it must never run with earlier arguments already
      // stacked.  When any parameter is slice-shaped (a reference array),
      // lower and coerce EVERY argument into a temp slot first (the
      // constructor-path pattern), then reload in order (hit by
      // `hostWriteAllBytes(path, stringToUtf8Bytes(s))` in Std.FileHost).
      if anyRefArrayParam(sig.params) {
        val argSlots: List[Int] = newList()
        var si = 0
        while si < callArgs.count {
          val aTy = lowerCallArg(ctx, insns, callArgs[si])
          var slotTy = aTy
          if si < sig.params.count {
            if isPrimitiveArrayToObjectArray(aTy, sig.params[si]) {
              match aTy {
                case JArray(fe) -> emitBoxPrimitiveArray(ctx, insns, fe)
                case _ -> ()
              }
            } else {
              coerceArgToCtx(ctx, insns, aTy, sig.params[si])
            }
            slotTy = sig.params[si]
          }
          val s = allocSlot(ctx, "__arg_stash_" + freshLabel(ctx), slotTy)
          emitStore(insns, s, slotTy)
          argSlots.add(s)
          si = si + 1
        }
        var li = 0
        while li < argSlots.count {
          val lTy = if li < sig.params.count { sig.params[li] } else { JRef(className = "java/lang/Object") }
          emitLoad(insns, argSlots[li], lTy)
          li = li + 1
        }
        insns.add(
          LInvokestatic(owner = sig.owner, name = staticCallJvmName(sig, funcName), params = sig.params, ret = sig.ret)
        )
        return narrowStaticCallResult(ctx, insns, sig)
      }
      var ai = 0
      while ai < callArgs.count {
        // Push the resolved parameter type's owning package as an
        // expected-constructor hint (#5976) so a bare ambiguous case/record
        // construction nested directly in this argument (`errorMessage(
        // TimedOut(...))`) resolves against the SAME package `errorMessage`'s
        // own (declared) parameter type names, not the bundle-global
        // first-registered same-named case.
        if ai < sig.params.count {
          pushCtorExpect(ctx, sig.params[ai])
        }
        val aTy = lowerCallArg(ctx, insns, callArgs[ai])
        if ai < sig.params.count {
          popCtorExpect(ctx)
          coerceArgToCtx(ctx, insns, aTy, sig.params[ai])
        }
        ai = ai + 1
      }
      insns.add(
        LInvokestatic(owner = sig.owner, name = staticCallJvmName(sig, funcName), params = sig.params, ret = sig.ret)
      )
      return narrowStaticCallResult(ctx, insns, sig)
    }
    case None -> ()
  }

  // Fallback (unregistered name): previously guessed an owner from a
  // qualified path (or the current package) and emitted a best-effort
  // `invokestatic` against it with an all-Object signature — reached
  // whenever the typechecker's symbol table and this function's own
  // registered-signature lookup disagree about whether the callee resolves
  // (a mono/cfg-erasure gap, the same #5621/#5516 silent-drop class fixed
  // on MSIL in D-progress-807, mirroring the already-loud
  // non-`JRef`-receiver method-call panic below, docs/59 §4.4). The guessed
  // call is never actually correct — a real callee it matched would have
  // been found by the lookup above — so it only ever failed later at JVM
  // link/class-load time (`NoSuchMethodError`/`NoClassDefFoundError`), far
  // from the cause and after already having lowered every argument's own
  // side effects onto the stack. Fail loud at compile time instead.
  var i = 0
  while i < args.count {
    val _ = lowerCallArg(ctx, insns, args[i])
    i = i + 1
  }
  val posGsc = path.span.startPos
  // A specialised copy of another package's generic is generated against that package's scope
  // (`originScopedExternTypes` records it as `~ctor-own~`): only its `pub` functions can be
  // called from the calling package's class, the rule `--target dotnet` reports as T0123.
  val originOwn = match mapGet(ctx.externTypes, "~ctor-own~") { case Some(o) -> o; case None -> "" }
  if originOwn.length > 0 and originOwn != ctx.className.replace(".", "/") {
    panic(
      "error[T0123] " + toString(posGsc.line) + ":" + toString(posGsc.column) + ": unresolved call to '" + funcName +
        "' inside a generic function declared in package '" +
        originOwn.replace("/", ".") +
        "', specialised into package '" +
        ctx.className +
        "'. A generic function's body is compiled into each package that calls it, so every function it calls must resolve in the declaring package's scope: '" +
        funcName +
        "' has to be declared in '" +
        originOwn.replace("/", ".") +
        "' or in a package '" +
        originOwn.replace("/", ".") +
        "' imports, and `pub` there. If it is already `pub`, the name did not resolve in that scope (packages searched: '" +
        originOwn.replace("/", ".") +
        "' and its imports). A private helper is copied into the calling package only when it is self-contained: " +
        "no module-level value or constant, no private type, no contract clause or default argument."
    )
  }
  panic(
    "Jvm.Codegen: " + toString(posGsc.line) + ":" + toString(posGsc.column) + ": unresolved call to '" + funcName +
      "' (arity " +
      toString(args.count) +
      ") imported as '" +
      modulePathJoin(path.segments) +
      "' in package '" +
      ctx.className +
      "' — no registered static signature could be resolved for this callee. This means the callee legitimately " +
      "type-checked but codegen's own resolver disagrees; check for a generic call mono failed to specialize, or " +
      "a definition dropped by @cfg erasure."
  )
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

// Normalise a numeric value already on the stack to an `int` (JVM `I`).  Char /
// short / int already occupy an int slot (no-op); long / float / double narrow
// with the matching conversion opcode; a Byte source zero-extends (`& 0xFF`).
func emitToIntJvm(insns: in List[LInsn], srcTy: in JvmType): Unit {
  match srcTy {
    case JLong -> insns.add(LL2i)
    case JFloat -> insns.add(LF2i)
    case JDouble -> insns.add(LD2i)
    case JByte -> maskByteUnsigned(insns)
    case _ -> {
    }
  }   // JChar / JShort / JInt are int-on-stack
}

func emitToLongJvm(insns: in List[LInsn], srcTy: in JvmType): Unit {
  match srcTy {
    case JLong -> {
    }            // already long
    case JFloat -> insns.add(LF2l)
    case JDouble -> insns.add(LD2l)
    case JByte -> {
      maskByteUnsigned(insns)
      insns.add(LI2l)
    }
    case _ -> insns.add(LI2l)
  }   // int-like → long
}

// `toFloat` (D155): `d2f`/`l2f`/`i2f` round to nearest even.
func emitToFloatJvm(insns: in List[LInsn], srcTy: in JvmType): Unit {
  match srcTy {
    case JFloat -> {
    }            // already float
    case JDouble -> insns.add(LD2f)
    case JLong -> insns.add(LL2f)
    case JByte -> {
      maskByteUnsigned(insns)
      insns.add(LI2f)
    }
    case _ -> insns.add(LI2f)
  }   // int-like → float
}

func emitToDoubleJvm(insns: in List[LInsn], srcTy: in JvmType): Unit {
  match srcTy {
    case JDouble -> {
    }            // already double
    case JLong -> insns.add(LL2d)
    case JFloat -> insns.add(LF2d)
    case JByte -> {
      maskByteUnsigned(insns)
      insns.add(LI2d)
    }
    case _ -> insns.add(LI2d)
  }   // int-like → double
}

// ── slice[T] non-mutating ops: .append/.concat/.slice (#5244) ──────────────
// `slice[T]` (`JArray(elemTy)`) is always a genuine fixed-size JVM array —
// unlike the MSIL backend, there is no second (List-backed) runtime
// representation to reconcile — so building a new slice is just a fresh
// `newarray`/`anewarray` plus `System.arraycopy` bulk copies; no per-element
// read loop is needed.
// Store an `Int` constant into a fresh local slot, returning the slot.
func storeIntConstSlotJvm(ctx: in FuncCtx, insns: in List[LInsn], v: in Int): Int {
  val slot = allocSlot(ctx, "__sliceconst_" + toString(ctx.slotTicker.count), JInt)
  insns.add(LIconst(v = v))
  emitStore(insns, slot, JInt)
  slot
}

// `System.arraycopy(src, srcPos, dest, destPos, length): void`.
func emitArraycopyJvm(
  insns: in List[LInsn],
  srcSlot: in Int,
  srcTy: in JvmType,
  srcPosSlot: in Int,
  dstSlot: in Int,
  dstTy: in JvmType,
  dstPosSlot: in Int,
  lenSlot: in Int,
): Unit {
  val objTy = JRef(className = "java/lang/Object")
  emitLoad(insns, srcSlot, srcTy)
  emitLoad(insns, srcPosSlot, JInt)
  emitLoad(insns, dstSlot, dstTy)
  emitLoad(insns, dstPosSlot, JInt)
  emitLoad(insns, lenSlot, JInt)
  val acPs: List[JvmType] = newList()
  acPs.add(objTy)
  acPs.add(JInt)
  acPs.add(objTy)
  acPs.add(JInt)
  acPs.add(JInt)
  insns.add(LInvokestatic(owner = "java/lang/System", name = "arraycopy", params = acPs, ret = JVoid))
}

// The element type of a slice receiver, defaulting to `Object` for a non-
// `JArray` receiver (never reached in practice — `.append`/`.concat`/`.slice`
// are exclusively slice ops, dispatched by name in `lowerMethodCall` below).
func sliceElemTypeJvm(recvTy: in JvmType): JvmType {
  match recvTy {
    case JArray(e) -> e
    case _ -> JRef(className = "java/lang/Object")
  }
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

// `xs.append(x)`: a new slice one element longer than `xs`, `x` at the end.
func lowerSliceAppendJvm(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  recv: in Expr,
  recvTy: in JvmType,
  args: in List[CallArg],
): JvmType {
  val e = sliceElemTypeJvm(recvTy)
  // The receiver's TRUE declared element type when resolvable (a nested-slice
  // override, or "no override", both fall back to the erased `e` — see
  // `coerceScalarToSliceElem`'s doc comment). `recv` is a `slice[T]` receiver
  // here (`.append` is slice-only), never `Map[K, V]` — `allowMapValueArg =
  // false` (#5451).
  val declaredElemTy = indexedElemTypeOverride(ctx, recv, false)
  val recvSlot = allocSlot(ctx, "__sliceapp_recv_" + toString(ctx.slotTicker.count), recvTy)
  emitStore(insns, recvSlot, recvTy)
  emitLoad(insns, recvSlot, recvTy)
  insns.add(LArraylength)
  val cntSlot = allocSlot(ctx, "__sliceapp_cnt_" + toString(ctx.slotTicker.count), JInt)
  emitStore(insns, cntSlot, JInt)
  // `append`'s builtinMember TyFunction signature (typechecker_exprs.l) hard-
  // requires exactly 1 arg (T0042 otherwise); the `else` below is an
  // unreachable defensive default, matching the MSIL lowering's comment.
  val argTy = if args.count > 0 {
    lowerCallArg(ctx, insns, args[0])
  } else {
    insns.add(LAconstNull)
    JRef(className = "java/lang/Object")
  }
  coerceScalarToSliceElem(insns, argTy, declaredElemTy, e)
  val argSlot = allocSlot(ctx, "__sliceapp_arg_" + toString(ctx.slotTicker.count), e)
  emitStore(insns, argSlot, e)
  val zeroSlot = storeIntConstSlotJvm(ctx, insns, 0)
  emitLoad(insns, cntSlot, JInt)
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  emitNewarray(insns, e)
  val newSlot = allocSlot(ctx, "__sliceapp_new_" + toString(ctx.slotTicker.count), JArray(elem = e))
  emitStore(insns, newSlot, JArray(elem = e))
  emitArraycopyJvm(insns, recvSlot, recvTy, zeroSlot, newSlot, JArray(elem = e), zeroSlot, cntSlot)
  emitLoad(insns, newSlot, JArray(elem = e))
  emitLoad(insns, cntSlot, JInt)
  emitLoad(insns, argSlot, e)
  emitArrayStore(insns, e)
  emitLoad(insns, newSlot, JArray(elem = e))
  JArray(elem = e)
}

// `xs.concat(ys)`: a new slice holding every element of `xs` then every
// element of `ys`.
func lowerSliceConcatJvm(ctx: in FuncCtx, insns: in List[LInsn], recvTy: in JvmType, args: in List[CallArg]): JvmType {
  val e = sliceElemTypeJvm(recvTy)
  val recvSlot = allocSlot(ctx, "__sliceccat_recv_" + toString(ctx.slotTicker.count), recvTy)
  emitStore(insns, recvSlot, recvTy)
  emitLoad(insns, recvSlot, recvTy)
  insns.add(LArraylength)
  val cntSlot = allocSlot(ctx, "__sliceccat_cnt_" + toString(ctx.slotTicker.count), JInt)
  emitStore(insns, cntSlot, JInt)
  // See the matching comment in `lowerSliceAppendJvm`: `concat`'s signature
  // hard-requires exactly 1 arg, so this `else` is unreachable.
  val otherTyRaw = if args.count > 0 {
    lowerCallArg(ctx, insns, args[0])
  } else {
    insns.add(LAconstNull)
    JArray(elem = e)
  }
  // Unlike a normal function call, this dispatch bypasses the usual call-arg
  // `coerceArgTo` against a declared param type — so an inline `slice[T]`
  // literal argument (still a `java/util/ArrayList` at this point, per the
  // `EList` lowering) must be explicitly converted to a genuine array here,
  // or `arraylength`/`arraycopy` below fault on a non-array reference.  The
  // argument must also take the receiver's representation: a `slice[Byte]`
  // is a `byte[]` or a boxed `Object[]` depending on where it came from
  // (a match-bound payload is unboxed, a parameter is not), and `arraycopy`
  // between the two throws `ArrayStoreException` (#7806).
  coerceValueTo(ctx, insns, otherTyRaw, JArray(elem = e))
  val otherTy = JArray(elem = e)
  val otherSlot = allocSlot(ctx, "__sliceccat_other_" + toString(ctx.slotTicker.count), otherTy)
  emitStore(insns, otherSlot, otherTy)
  emitLoad(insns, otherSlot, otherTy)
  insns.add(LArraylength)
  val otherCntSlot = allocSlot(ctx, "__sliceccat_ocnt_" + toString(ctx.slotTicker.count), JInt)
  emitStore(insns, otherCntSlot, JInt)
  val zeroSlot = storeIntConstSlotJvm(ctx, insns, 0)
  emitLoad(insns, cntSlot, JInt)
  emitLoad(insns, otherCntSlot, JInt)
  insns.add(LIadd)
  emitNewarray(insns, e)
  val newSlot = allocSlot(ctx, "__sliceccat_new_" + toString(ctx.slotTicker.count), JArray(elem = e))
  emitStore(insns, newSlot, JArray(elem = e))
  emitArraycopyJvm(insns, recvSlot, recvTy, zeroSlot, newSlot, JArray(elem = e), zeroSlot, cntSlot)
  emitArraycopyJvm(insns, otherSlot, otherTy, zeroSlot, newSlot, JArray(elem = e), cntSlot, otherCntSlot)
  emitLoad(insns, newSlot, JArray(elem = e))
  JArray(elem = e)
}

// `xs.slice(start, end)`: a new slice holding the half-open sub-range
// `[start, end)`.  `start < 0`, `end < start`, or `end > xs.length` all throw
// explicitly with the same panic convention (#5252) — otherwise an
// out-of-range `start`/`end` would fall through to `System.arraycopy` and
// surface as a raw `ArrayIndexOutOfBoundsException` instead of the project's
// user-panic convention, and disagree with what MSIL's `IList`-backed path
// would fault on first.
func lowerSliceSliceJvm(ctx: in FuncCtx, insns: in List[LInsn], recvTy: in JvmType, args: in List[CallArg]): JvmType {
  val e = sliceElemTypeJvm(recvTy)
  val recvSlot = allocSlot(ctx, "__slicesub_recv_" + toString(ctx.slotTicker.count), recvTy)
  emitStore(insns, recvSlot, recvTy)
  if args.count > 0 {
    val _ = lowerCallArg(ctx, insns, args[0])
  } else {
    insns.add(LIconst(v = 0))
  }
  val startSlot = allocSlot(ctx, "__slicesub_start_" + toString(ctx.slotTicker.count), JInt)
  emitStore(insns, startSlot, JInt)
  if args.count > 1 {
    val _ = lowerCallArg(ctx, insns, args[1])
  } else {
    insns.add(LIconst(v = 0))
  }
  val endSlot = allocSlot(ctx, "__slicesub_end_" + toString(ctx.slotTicker.count), JInt)
  emitStore(insns, endSlot, JInt)
  val lengthSlot = allocSlot(ctx, "__slicesub_len_" + toString(ctx.slotTicker.count), JInt)
  emitLoad(insns, recvSlot, recvTy)
  insns.add(LArraylength)
  emitStore(insns, lengthSlot, JInt)
  emitLoad(insns, endSlot, JInt)
  emitLoad(insns, startSlot, JInt)
  insns.add(LIsub)
  val cntSlot = allocSlot(ctx, "__slicesub_cnt_" + toString(ctx.slotTicker.count), JInt)
  emitStore(insns, cntSlot, JInt)
  val badL = freshLabel(ctx)
  val okL = freshLabel(ctx)
  emitLoad(insns, startSlot, JInt)
  insns.add(LIflt(label = badL))
  emitLoad(insns, endSlot, JInt)
  emitLoad(insns, startSlot, JInt)
  insns.add(LIfIcmplt(label = badL))
  emitLoad(insns, endSlot, JInt)
  emitLoad(insns, lengthSlot, JInt)
  insns.add(LIfIcmpgt(label = badL))
  insns.add(LGoto(label = okL))
  insns.add(LLabel(name = badL))
  insns.add(LPushString(s = "slice(start, end) requires 0 <= start <= end <= length"))
  emitPanicFromStack(ctx, insns)
  insns.add(LLabel(name = okL))
  val zeroSlot = storeIntConstSlotJvm(ctx, insns, 0)
  emitLoad(insns, cntSlot, JInt)
  emitNewarray(insns, e)
  val newSlot = allocSlot(ctx, "__slicesub_new_" + toString(ctx.slotTicker.count), JArray(elem = e))
  emitStore(insns, newSlot, JArray(elem = e))
  emitArraycopyJvm(insns, recvSlot, recvTy, startSlot, newSlot, JArray(elem = e), zeroSlot, cntSlot)
  emitLoad(insns, newSlot, JArray(elem = e))
  JArray(elem = e)
}

// The dot-named function (`func Url.tryFrom(...)`, or the `from`/`tryFrom`
// synthesized for a distinct or range-subtype type) a package-qualified
// `<pkg segments>.<Type>.<member>` receiver names, looked up under the
// declaring package's own keys: `<pkg>/<Type>.<member>[@argc]` for a
// hand-written function, `<pkg>::<Type>.<member>` for a synthesized one
// (06_items.l).  `None` unless the receiver has at least a package segment
// and a type segment, or when its first segment is a local (a value chain).
// The signature of `P.f` when `recv` spells the current package `P` (any
// number of segments) and `f` is one of its functions, as the bare call `f`
// resolves it (#8634).
func ownPackageFuncSigJvm(ctx: in FuncCtx, recv: in Expr, memberName: in String, argc: in Int): Option[JvmFuncSig] {
  val segs = flattenPathExprSegsJvm(recv)
  if segs.count == 0 or joinSegments(segs, "/") != ctx.pkgName {
    return None
  }
  match lookupSlot(ctx, segs[0]) {
    case Some(_) -> return None
    case None -> ()
  }
  val full: List[String] = newList()
  for sg in segs {
    full.add(sg)
  }
  full.add(memberName)
  resolveGeneralFuncSig(ctx, memberName, ModulePath(segments = full, span = recv.span), argc)
}

func qualifiedDotNamedSigJvm(ctx: in FuncCtx, recv: in Expr, memberName: in String, argc: in Int): Option[JvmFuncSig] {
  val segs = flattenPathExprSegsJvm(recv)
  if segs.count < 2 {
    return None
  }
  match lookupSlot(ctx, segs[0]) {
    case Some(_) -> return None
    case None -> ()
  }
  val pkgSegs: List[String] = newList()
  var i = 0
  while i < segs.count - 1 {
    pkgSegs.add(segs[i])
    i = i + 1
  }
  val owner = joinSegments(pkgSegs, "/")
  val dotName = segs[segs.count - 1] + "." + memberName
  val argcSuffix = "@" + toString(argc)
  val qkey = owner + "/" + dotName
  match mapGet(ctx.funcSigs, qkey + argcSuffix) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  match mapGet(ctx.funcSigs, qkey) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  val scopedKey = owner + "::" + dotName
  match mapGet(ctx.funcSigs, scopedKey + argcSuffix) {
    case Some(sig) -> return Some(value = sig)
    case None -> ()
  }
  mapGet(ctx.funcSigs, scopedKey)
}

// A static call to a dot-named function: arguments coerced to the declared
// parameters, then `invokestatic` of `jvmName` — the exact classfile method
// name each caller resolved (either the bare member name, for a synthesised
// per-type static on its own dedicated class, or the `Type$member` mangle,
// for a dot-named function sharing its package's host class; see the two
// call sites' own doc comments, #7501).
func lowerDotNamedStaticCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  sig: in JvmFuncSig,
  jvmName: in String,
  args: in List[CallArg],
): JvmType {
  val callArgs = reorderAndFillJvmArgs(sig, args)
  var wi = 0
  while wi < callArgs.count {
    val aTy = lowerCallArg(ctx, insns, callArgs[wi])
    if wi < sig.params.count {
      coerceArgToCtx(ctx, insns, aTy, sig.params[wi])
    }
    wi = wi + 1
  }
  insns.add(LInvokestatic(owner = sig.owner, name = jvmName, params = sig.params, ret = sig.ret))
  sig.ret
}

// The parameter count of the declaration a call at `siteKey` binds: the one
// the type checker resolved it to (the `~arity~` seed entry), else the
// `written` argument count.  A dot-named function resolved as such (a
// negative entry) is not a count.
func resolvedArityJvm(ctx: in FuncCtx, siteKey: in String, written: in Int): Int {
  match mapGet(ctx.externTypes, "~arity~" + siteKey) {
    case Some(text) -> {
      if text.startsWith("-") {
        return written
      }
      var n = 0
      while n < 256 {
        if toString(n) == text {
          return n
        }
        n = n + 1
      }
      written
    }
    case None -> written
  }
}

// The receiver-less parameter count of the dot-named function a method-style
// call at `siteKey` resolved to (`Lyric.Parser.methodCallTargetCode` records a
// dot-named callee as `-1 - count`), else the `written` argument count.
func dotNamedArityJvm(ctx: in FuncCtx, siteKey: in String, written: in Int): Int {
  match mapGet(ctx.externTypes, "~arity~" + siteKey) {
    case Some(text) -> {
      if not text.startsWith("-") {
        return written
      }
      var n = 1
      while n < 258 {
        if "-" + toString(n) == text {
          return n - 1
        }
        n = n + 1
      }
      written
    }
    case None -> written
  }
}

func lowerMethodCall(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  recv: in Expr,
  memberName: in String,
  args: in List[CallArg],
  siteKey: in String,
): JvmType {
  // A package-qualified type-associated call (`Std.Http.Url.tryFrom(s)`,
  // `Lyric.Docker.ContainerId.tryFrom(s)`) resolves through the declaring
  // package's own dot-named registration, before anything below can
  // evaluate the package prefix as a value (#7478).
  match qualifiedDotNamedSigJvm(ctx, recv, memberName, resolvedArityJvm(ctx, siteKey, args.count)) {
    // `qsig.jvmMethodName` is the exact classfile name set at REGISTRATION
    // time (`JvmFuncSig.jvmMethodName`'s own doc comment) — `TypeName$member`
    // for a dot-named function sharing its package's host class (#7501), or
    // the plain member name for a synthesised per-type static (`Type.from`/
    // `Type.tryFrom`, a wire factory's accessor) that already lives on its
    // own dedicated, collision-free class. Never recomputed or guessed here.
    case Some(qsig) -> return lowerDotNamedStaticCall(ctx, insns, qsig, qsig.jvmMethodName, args)
    case None -> ()
  }
  // Auto-FFI: a call whose receiver is an extern-type name (e.g. `JMath` for
  // `extern type JMath = "java.lang.Math"`) is a static method on the Java
  // class, not an instance dispatch.  `A.b(args)` parses as
  // `EMember(EPath{A}, b)`, so the static auto-FFI fast path must live here —
  // resolve the overload from JDK metadata and emit a typed invokestatic
  // rather than lowering the type name as a value (which yields a bogus
  // `java/lang/Object.b` guess).  Mirrors `lowerMethodCallMsil`.
  match recv.kind {
    case EPath(path) -> {
      // The Lyric dot-named registration is checked FIRST: the imported-type
      // seed (docs/44 m-58) put every bundled package's declared types into
      // `externTypes`, so `ParseError.message(e)` — a dot-named FUNCTION on
      // Std.Errors' union — otherwise resolved as a static JDK call on
      // "Std.Errors.ParseError" and panicked in metadata resolution
      // (#4799; Std.Parse was J003-skipped by exactly this).  A genuine
      // extern JDK type never has a dot-named funcSigs registration, so the
      // FFI fast path below is unaffected for real externs.
      // J3 M-3: this same key also serves `AppWire.bootstrap()` /
      // `AppWire.<exposed>()` — a static call on the wire factory class.
      //
      // #6664: the calling package's OWN scoped registration
      // (`<ctx.pkgName>::<TypeName>.<member>`) is tried FIRST, before the
      // bundle-global bare key — mirrors `ctorClassFor`'s scoped-key-wins
      // precedence (#5976).  Distinct/range-subtype `from`/`tryFrom` are the
      // only registrants that populate the scoped key today (06_items.l), so
      // for every OTHER dot-named registrant (AppWire, a union's dot-named
      // function) this lookup simply misses and falls through to the
      // existing bare-key behaviour, unchanged.  Without this, two packages
      // each declaring their own same-simple-name distinct/range-subtype
      // (e.g. both named `Age`) collided on the bare `"Age.from"` /
      // `"Age.tryFrom"` key: whichever package's file the pre-scan visited
      // first won the bundle-wide registration, and the OTHER package's own
      // `Age.tryFrom(...)` call site silently validated against the wrong
      // package's range bounds.
      val distinctDotKey = lastSegment(path) + "." + memberName
      // The overload the type checker resolved the call to, by its parameter
      // count (#8355), before the first registered of its name.
      val dotCount = toString(resolvedArityJvm(ctx, siteKey, args.count))
      val scopedDotSig = match siteDotNamedSigJvm(ctx, siteKey, distinctDotKey, resolvedArityJvm(ctx, siteKey, args.count)) {
        case Some(sg) -> Some(value = sg)
        case None -> match mapGet(ctx.funcSigs, ctx.pkgName + "::" + distinctDotKey + "@" + dotCount) {
          case Some(sg) -> Some(value = sg)
          case None -> mapGet(ctx.funcSigs, ctx.pkgName + "::" + distinctDotKey)
        }
      }
      val dotSig = match scopedDotSig {
        case Some(_) -> scopedDotSig
        case None -> match typeOwnerDotNamedSigJvm(ctx, lastSegment(path), memberName, resolvedArityJvm(ctx, siteKey, args.count)) {
          case Some(sg) -> Some(value = sg)
          case None -> match mapGet(ctx.funcSigs, distinctDotKey + "@" + dotCount) {
            case Some(sg) -> Some(value = sg)
            case None -> mapGet(ctx.funcSigs, distinctDotKey)
          }
        }
      }
      match dotSig {
        // Same disambiguation as `qualifiedDotNamedSigJvm`'s caller above
        // (#7501): `sig.jvmMethodName` is the exact classfile name the
        // REGISTRATION site set — never recomputed or guessed here.
        case Some(sig) -> return lowerDotNamedStaticCall(ctx, insns, sig, sig.jvmMethodName, args)
        case None -> ()
      }
      // A Lyric union-case construction qualified by an IMPORTED union
      // (`Lambda.LambdaError.TimeoutError(remainingMs = ms)`, including the
      // body of a library aspect woven into a consumer) must not reach the
      // extern fast path below: the imported-type seed (docs/44 m-58) puts
      // the union's name into `externTypes`, so the call was looked up as a
      // static JDK method and panicked (J008).  A real extern type never
      // registers a `<Type>$<member>` case constructor.
      match unionQualifiedCaseClassJvm(ctx, path.segments, memberName) {
        case Some(cls) -> return lowerConstruction(ctx, insns, cls, args)
        case None -> ()
      }
      // A multi-segment `path` (the flattened form `Lyric.AliasRewriter`
      // produces for `import X as Y` + `Y.Type`) resolves through its
      // package-qualified key FIRST — same #6338 rationale as
      // `typeExprToJvmExtern`: the bare short-name key may be shadowed by a
      // same-short-name LOCAL type declared in the caller's own package.
      match qualifiedExternKey(path) {
        case Some(qk) -> {
          match mapGet(ctx.externTypes, qk) {
            case Some(javaFqn) -> return lowerAutoFfiStaticCall(ctx, insns, javaFqn, memberName, args, recv.span)
            case None -> ()
          }
        }
        case None -> ()
      }
      match mapGet(ctx.externTypes, lastSegment(path)) {
        case Some(javaFqn) -> return lowerAutoFfiStaticCall(ctx, insns, javaFqn, memberName, args, recv.span)
        case None -> ()
      }
    }
    case _ -> ()
  }
  // Fully-qualified free-function call whose multi-segment package prefix the
  // parser left as nested `EMember`s (`Std.Http.request(...)` parses as
  // `EMember(EMember(EPath["Std"], "Http"), "request")`, never a flat EPath —
  // the `EPath` arm above only covers a single-segment receiver). Mirrors
  // MSIL's `flattenPathExprSegs` fix (`lowerMethodCallMsil`, #3332) and this
  // package's own `flattenPathExprSegsJvm`/`tryQualifiedEnumClassJvm` value-
  // reference fix (#5769): flatten the receiver into its segment list and, if
  // `<prefix>/<member>` names a registered free function, route to the
  // static-call lowering below instead of falling through to `lowerExpr`
  // (which tries to evaluate the package prefix as a VALUE and panics —
  // #5845). A receiver whose first segment names a local is a real value
  // member-access chain, not a package-qualified reference, and is left to
  // the normal value-receiver path (same guard `tryQualifiedEnumClassJvm`
  // uses).
  val qualSegs = flattenPathExprSegsJvm(recv)
  val qualHeadIsLocal = qualSegs.count > 0 and
    match lookupSlot(ctx, qualSegs[0]) { case Some(_) -> true; case None -> false }
  // A primitive-typed local shadowing only the first of two or more segments is
  // no value chain, it has no members (the same reasoning as the record
  // construction below, #6838): the checker reads such a call as the package's
  // (D359), so it lowers as one.  A local of a reference type keeps the chain.
  val qualHeadIsPrimitiveLocal = qualHeadIsLocal and
    match lookupType(ctx, qualSegs[0]) {
      case Some(JInt) -> true
      case Some(JLong) -> true
      case Some(JDouble) -> true
      case Some(JFloat) -> true
      case Some(JBoolean) -> true
      case Some(JByte) -> true
      case Some(JChar) -> true
      case Some(JShort) -> true
      // A `Unit` local is stored as `JVoid` and has no members either.
      case Some(JVoid) -> true
      case _ -> false
    }
  if qualSegs.count > 0 and (not qualHeadIsLocal or (qualSegs.count >= 2 and qualHeadIsPrimitiveLocal)) {
    val qualKey = joinSegments(qualSegs, "/") + "/" + memberName
    val qualArgcKey = qualKey + "@" + toString(args.count)
    val qualSigOpt = match mapGet(ctx.funcSigs, qualArgcKey) {
      case Some(sig) -> Some(value = sig)
      case None -> mapGet(ctx.funcSigs, qualKey)
    }
    match qualSigOpt {
      case Some(_) -> {
        val qualFqnSegs: List[String] = newList()
        var qi = 0
        while qi < qualSegs.count {
          qualFqnSegs.add(qualSegs[qi])
          qi = qi + 1
        }
        qualFqnSegs.add(memberName)
        val qualPath = ModulePath(segments = qualFqnSegs, span = recv.span)
        return lowerBuiltinOrStaticCall(ctx, insns, memberName, qualPath, args)
      }
      case None -> {
        // Qualified union-case CONSTRUCTION (#5943): `Std.Errors.ParseError.
        // InvalidFormat(input = ..., expected = ...)` (package-qualified) and
        // the same-package `StoreError.UserNotFound(id = 7)` (type-qualified,
        // MSIL's #3840 shape) both flatten to a receiver whose LAST segment
        // names the parent union, with `memberName` the case. Neither is a
        // registered free function (the `qualSigOpt` probe above just missed),
        // so without this the receiver falls through to `lowerExpr` and
        // panics evaluating the package/union-type prefix as a value. The
        // `collectFileCtors` `IUnion` branch already registers every case
        // under the union-name-qualified key `<Union>$<Case>` (#4802) —
        // reuse that single registry lookup instead of adding a new one.
        match unionQualifiedCaseClassJvm(ctx, qualSegs, memberName) {
          case Some(cls) -> return lowerConstruction(ctx, insns, cls, args)
          case None -> ()
        }
      }
    }
  }
  // Qualified RECORD construction (MSIL parity, #6838/PR #6840): this
  // `EMember` chain's own package-qualified receiver never collapsed to a
  // flat `EPath` — `Lyric.AliasRewriter` is shared between the MSIL and JVM
  // pipelines, and its shadow-defeat gap (a local/param merely matching the
  // alias key's FIRST dotted segment drops the WHOLE multi-segment alias,
  // however many segments the call site actually wrote) applies identically
  // here. Deliberately OUTSIDE the `qualHeadIsLocal` gate just above (which
  // the union-case fallback there sits inside): that gate disqualifies the
  // WHOLE block whenever `qualSegs[0]` names a local, at ANY segment count —
  // sound for a single-segment receiver (the receiver literally IS that
  // local), but for 2+ segments the local can't possibly BE the whole
  // flattened chain, so a genuine local named the same as the package's
  // first segment must not block this. Mirrors `lowerMethodCallMsil`'s
  // `recvIsLocalQual` guard scope exactly (single-segment-only) — reusing
  // `qualHeadIsLocal` (computed once above) rather than a second
  // `lookupSlot` call. `ctx.ctors` registers a record's ctor under its
  // exact dotted FQN (the same key `lowerGeneralStaticCall`'s flat-`EPath`
  // tier above probes, `joinSegments(path.segments, ".")`, line ~3152) —
  // try that exact key before falling through to `lowerExpr`, which would
  // otherwise evaluate the package prefix as a bogus value.
  val recvIsLocalQualRecordJvm = qualSegs.count == 1 and qualHeadIsLocal
  if qualSegs.count > 0 and not recvIsLocalQualRecordJvm {
    val qualRecordFqn = joinSegments(qualSegs, ".") + "." + memberName
    match mapGet(ctx.ctors, qualRecordFqn) {
      case Some(cls) -> return lowerConstruction(ctx, insns, cls, args)
      case None -> ()
    }
  }
  // An erased receiver narrows to the type checker's class for it, so the
  // method, extension and function-field resolution below sees the real
  // record instead of `Object` (#7378).
  val recvTy = narrowErasedReceiverJvm(ctx, insns, recv, lowerExpr(ctx, insns, recv))
  // `o.isNone()` is `isNone(o)`, a generic Std.Core function with no JVM
  // method of its own: lower it to the same `instanceof` as the function
  // form and the field form `o.isNone`, never an instance call on the
  // `Option`/`Result` interface.
  if args.count == 0 and (memberName == "isSome" or memberName == "isNone" or memberName == "isOk" or memberName == "isErr") {
    match recvTy {
      case JRef(cls) -> match lowerBuiltinMonadAccessorJvm(ctx, insns, cls, memberName) {
        case Some(t) -> return t
        case None -> ()
      }
      case _ -> ()
    }
  }
  // `shr` is arithmetic (ISHR/LSHR — sign-replicating) for the signed types;
  // a `UInt`/`ULong` receiver shifts logically (IUSHR/LUSHR, docs/01 section
  // 5).  The type checker spells that receiver as an unsigned operand
  // (`recordUnsignedOperand`), which `spellsUnsigned` reads back here
  // (#8708).  Byte uses the int opcodes (JVM byte arithmetic is int-width).  Long shifts take an
  // int shift count per the JVM spec, matching `.shl(n: Int)` / `.shr(n: Int)`.
  if (memberName == "and" or memberName == "or" or memberName == "xor" or memberName == "shl" or memberName == "shr") and args.count == 1 {
    lowerCallArg(ctx, insns, args[0])
    val isLong = match recvTy {
      case JLong -> true
      case JInt -> false
      // Byte uses int-width opcodes on JVM (byte arithmetic is int-width per JVMS §2.11.1).
      case JByte -> false
      case _ -> panic("Jvm.Codegen: bitwise op on non-integer JVM type (expected JInt, JByte, or JLong)")
      // Defense-in-depth: the type checker should reject bitwise ops on non-integer
      // types before reaching codegen, but emit a clear panic rather than silently
      // mis-emitting int opcodes for a float/ref receiver (#1615).
    }
    if memberName == "and" {
      insns.add(if isLong { LLand } else { LIand })
    } else if memberName == "or" {
      insns.add(if isLong { LLor } else { LIor })
    } else if memberName == "xor" {
      insns.add(if isLong { LLxor } else { LIxor })
    } else if memberName == "shl" {
      insns.add(if isLong { LLshl } else { LIshl })
    } else if spellsUnsigned(recv) {
      insns.add(if isLong { LLushr } else { LIushr })
    } else {
      insns.add(if isLong { LLshr } else { LIshr })
    }
    return recvTy
  }
  // Numeric / character primitive conversion intrinsics (#1901): `x.toInt()`,
  // `b.toLong()`, etc.  Mirrors the MSIL `conv.*` path.  On the JVM, byte / char
  // / short all occupy an int operand slot, so the int-target conversions are a
  // no-op from an int-like source; `toByte` / `toChar` first normalise to int,
  // then narrow.  `toFloat` is intentionally absent (parity with the type
  // checker, which does not offer it).
  // The zero-extending widening of the unsigned chain (#7805): the type
  // checker offers `.toULong()` only on a `Byte`/`UInt`/`ULong` receiver and
  // inserts it wherever such a value widens to `ULong` implicitly.  A `UInt`
  // shares the JVM `int` with `Int`, so `i2l` would sign-extend it.
  // An erased receiver (a generic payload, a boxed element, a function
  // value's result) is the boxed `Byte`, `UInt` (`Integer`) or `ULong`
  // (`Long`) the checker typed it as.
  if (memberName == "toULong" or memberName == "toUInt") and args.count == 0 and isErasedNumberRecvJvm(recvTy) {
    return emitErasedUnsignedJvm(ctx, insns, memberName == "toULong")
  }
  if memberName == "toULong" and args.count == 0 and isNumericJvm(recvTy) {
    match recvTy {
      case JLong -> ()
      case JByte -> {
        maskByteUnsigned(insns)
        insns.add(LI2l)
      }
      case _ -> {
        val zxPs: List[JvmType] = newList()
        zxPs.add(JInt)
        insns.add(LInvokestatic(owner = "java/lang/Integer", name = "toUnsignedLong", params = zxPs, ret = JLong))
      }
    }
    return JLong
  }
  // The unsigned chain's `Byte < UInt` widening (#7812), and the identity the
  // type checker spells out on a `UInt` operand whose lowering depends on
  // signedness.  A `long`-lowered receiver is an unsuffixed literal that
  // adopted `UInt`, whose low 32 bits are the value.
  if memberName == "toUInt" and args.count == 0 and isNumericJvm(recvTy) {
    match recvTy {
      case JLong -> insns.add(LL2i)
      case JByte -> maskByteUnsigned(insns)
      case _ -> ()
    }
    return JInt
  }
  if memberName == "toNat" and args.count == 0 and isNumericJvm(recvTy) {
    // Checked widen-to-`Nat` (#7661), mirroring `emitCheckedToNatMsil`:
    // `Byte`/`Char` are non-negative by construction; the rest are checked.
    match recvTy {
      case JByte -> {
        maskByteUnsigned(insns)
        insns.add(LI2l)
      }
      case JChar -> insns.add(LI2l)
      case JDouble | JFloat -> {
        match recvTy {
          case JFloat -> insns.add(LF2d)
          case _ -> ()
        }
        val tndPs: List[JvmType] = newList()
        tndPs.add(JDouble)
        insns.add(LInvokestatic(owner = ctx.pkgName, name = "__lyricToNatD", params = tndPs, ret = JLong))
        markRuntimeHelper(ctx, "__lyricToNatD")
      }
      case _ -> {
        match recvTy {
          case JLong -> ()
          case _ -> insns.add(LI2l)
        }
        val tnPs: List[JvmType] = newList()
        tnPs.add(JLong)
        insns.add(LInvokestatic(owner = ctx.pkgName, name = "__lyricToNat", params = tnPs, ret = JLong))
        markRuntimeHelper(ctx, "__lyricToNat")
      }
    }
    return JLong
  }
  if (memberName == "toInt" or memberName == "toLong" or memberName == "toByte" or memberName == "toChar" or memberName == "toDouble" or memberName == "toFloat") and args.count == 0 and isNumericJvm(recvTy) {
    if memberName == "toFloat" {
      emitToFloatJvm(insns, recvTy)
      return JFloat
    }
    if memberName == "toLong" {
      emitToLongJvm(insns, recvTy)
      return JLong
    } else if memberName == "toDouble" {
      emitToDoubleJvm(insns, recvTy)
      return JDouble
    } else if memberName == "toByte" {
      // Lyric `Byte` is UNSIGNED (the MSIL backend uses `conv.u1` / U1, range
      // 0..255).  The JVM `i2b` opcode produces a *signed* byte (-128..127) and
      // sign-extends on reload, which would diverge from MSIL for values 128..255
      // (e.g. `300.toByte()` is 44 on both, but `200.toByte()` must stay 200, not
      // -56).  Mask to the low 8 bits to reproduce the unsigned result.
      emitToIntJvm(insns, recvTy)
      insns.add(LIconst(v = 255))
      insns.add(LIand)
      return JByte
    } else if memberName == "toChar" {
      // Checked narrowing (D-progress-1006): an `Int`/`Long`/`Double` must be
      // a BMP scalar value; a `Byte`/`Char` always is.
      // A `Float` is range-checked as the `Double` it widens to exactly.
      match recvTy {
        case JFloat -> insns.add(LF2d)
        case _ -> ()
      }
      match recvTy {
        case JDouble | JFloat -> {
          val tcdPs: List[JvmType] = newList()
          tcdPs.add(JDouble)
          insns.add(LInvokestatic(owner = ctx.pkgName, name = "__lyricToCharD", params = tcdPs, ret = JChar))
          markRuntimeHelper(ctx, "__lyricToCharD")
        }
        case JLong -> {
          val tclPs: List[JvmType] = newList()
          tclPs.add(JLong)
          insns.add(LInvokestatic(owner = ctx.pkgName, name = "__lyricToChar", params = tclPs, ret = JChar))
          markRuntimeHelper(ctx, "__lyricToChar")
        }
        case JInt -> {
          insns.add(LI2l)
          val tciPs: List[JvmType] = newList()
          tciPs.add(JLong)
          insns.add(LInvokestatic(owner = ctx.pkgName, name = "__lyricToChar", params = tciPs, ret = JChar))
          markRuntimeHelper(ctx, "__lyricToChar")
        }
        case _ -> {
          emitToIntJvm(insns, recvTy)
          insns.add(LI2c)
        }
      }
      return JChar
    } else {
      emitToIntJvm(insns, recvTy)
      return JInt
    }
  }
  // `x.toString()` on a primitive receiver: box and call Object.toString.
  // Without this the value reaches the generic fallback (or a string-concat
  // append(String)) still unboxed and fails JVM verification ("Bad type on
  // operand stack").  Reference receivers fall through to the instance
  // auto-FFI / registry paths below, which resolve the real toString.
  val recvIsBoxablePrim = isNumericJvm(recvTy) or (match recvTy { case JBoolean -> true; case _ -> false })
  if memberName == "toString" and args.count == 0 and recvIsBoxablePrim {
    // #6748: a `UInt`/`ULong` receiver — `String.valueOf(int/long)` below
    // would render a sign-bit-set value as negative; go through
    // `Integer`/`Long.toUnsignedString` instead.
    val isUnsignedRecv = spellsUnsigned(recv) and
      (match recvTy { case JInt -> true; case JLong -> true; case _ -> false })
    if isUnsignedRecv {
      val uPs: List[JvmType] = newList()
      uPs.add(recvTy)
      val uOwner = match recvTy { case JLong -> "java/lang/Long"; case _ -> "java/lang/Integer" }
      insns.add(
        LInvokestatic(owner = uOwner, name = "toUnsignedString", params = uPs, ret = JRef(className = "java/lang/String"))
      )
      return JRef(className = "java/lang/String")
    }
    // A `Byte` receiver renders unsigned: re-mask a non-canonical signed byte
    // before the int `valueOf` overload (#7852; see maskByteUnsigned).
    match recvTy {
      case JByte -> maskByteUnsigned(insns)
      case _ -> ()
    }
    // String.valueOf(<primitive>) — no boxing, unlike Object.toString on a
    // boxed wrapper (keeps the closure zero-overhead boxing gate flat).
    val prTsPs: List[JvmType] = newList()
    prTsPs.add(stringValueOfParam(recvTy))
    insns.add(
      LInvokestatic(
        owner = "java/lang/String",
        name = "valueOf",
        params = prTsPs,
        ret = JRef(className = "java/lang/String")
      )
    )
    // #4688: normalize a whole-valued Double's rendering onto .NET's
    // established "1500" (no trailing ".0") instead of Java's "1500.0".
    match recvTy {
      case JDouble -> emitNormalizeDoubleString(ctx, insns)
      case JFloat -> emitNormalizeFloatString(ctx, insns)
      case _ -> ()
    }
    return JRef(className = "java/lang/String")
  }
  // A distinct or range-subtype receiver renders as its underlying value
  // (D-progress-968); the wrapper class inherits `Object.toString()`.
  if memberName == "toString" and args.count == 0 {
    match recvTy {
      case JRef(dc) -> {
        val isDistinct = match mapGet(ctx.funcSigs, dc + "#$value") { case Some(_) -> true; case None -> false }
        val hasOwnToString = match mapGet(ctx.funcSigs, dc + "#toString") { case Some(_) -> true; case None -> false }
        if isDistinct and not hasOwnToString {
          coerceToStringForConcat(ctx, insns, recvTy, false)
          return JRef(className = "java/lang/String")
        }
        // An erased receiver may be a boxed `Byte`, which renders unsigned
        // (#7852; see makeErasedToStringHelperFunc in 06_items.l).
        if dc == "java/lang/Object" {
          emitErasedToStringJvm(ctx, insns)
          return JRef(className = "java/lang/String")
        }
      }
      case _ -> ()
    }
  }
  // String predicate methods return `boolean` (Z), not Object.  Emitting them
  // through the generic path below (ret = Object) makes a following `ifeq`/`ifne`
  // pop an Object and fail verification ("Bad type on operand stack").  Pin the
  // precise descriptor here.  `contains` takes a CharSequence (a String arg is
  // assignable); `startsWith`/`endsWith` take a String.
  val isStringRecv = match recvTy { case JRef(c) -> c == "java/lang/String"; case _ -> false }
  // `s.codeUnitAt(i)`: the raw UTF-16 unit as an `Int`, surrogates included
  // (D-progress-1006) — `charAt` without the `s[i]` surrogate check.
  if isStringRecv and args.count == 1 and memberName == "codeUnitAt" {
    val cuTy = lowerCallArg(ctx, insns, args[0])
    coerceArgTo(insns, cuTy, JInt)
    val cuPs: List[JvmType] = newList()
    cuPs.add(JInt)
    insns.add(LInvokevirtual(owner = "java/lang/String", name = "charAt", params = cuPs, ret = JChar))
    return JInt
  }
  if isStringRecv and args.count == 1 and (memberName == "contains" or memberName == "startsWith" or memberName == "endsWith") {
    lowerCallArg(ctx, insns, args[0])
    val ps: List[JvmType] = newList()
    if memberName == "contains" {
      ps.add(JRef(className = "java/lang/CharSequence"))
    } else {
      ps.add(JRef(className = "java/lang/String"))
    }
    insns.add(LInvokevirtual(owner = "java/lang/String", name = memberName, params = ps, ret = JBoolean))
    return JBoolean
  }

  // String instance methods with non-Object returns (#1585).  The generic
  // fallback below emits ret=Object, which fails JVM verification whenever the
  // value is used as a typed operand (e.g. an `indexOf` result compared to 0
  // via `iflt`/`ifge`, or `trim` passed to a String parameter).  Pin the exact
  // JVM descriptor here.  Java spellings:
  //   trim → strip()  (Unicode-aware; Java 11+, JDK 21 baseline)
  //   trimStart → stripLeading()  (Java 11+)
  //   trimEnd  → stripTrailing()  (Java 11+)
  //   toUpper  → toUpperCase(Locale.ROOT)
  //   toLower  → toLowerCase(Locale.ROOT)
  //   length   → length()  (returns int)
  //   indexOf / lastIndexOf(String) → indexOf / lastIndexOf(String) → int
  //   replace(old, new) → replace(CharSequence, CharSequence) → String
  if isStringRecv and args.count == 0 and (memberName == "trim" or memberName == "trimStart" or memberName == "trimEnd" or memberName == "toUpper" or memberName == "toLower" or memberName == "length") {
    val noPs: List[JvmType] = newList()
    val javaName = if memberName == "trim" {
      "strip"
    } else if memberName == "trimStart" {
      "stripLeading"
    } else if memberName == "trimEnd" {
      "stripTrailing"
    } else if memberName == "toUpper" {
      "toUpperCase"
    } else if memberName == "toLower" {
      "toLowerCase"
    } else {
      "length"
    }
    val retT: JvmType = if memberName == "length" { JInt } else { JRef(className = "java/lang/String") }
    if memberName == "toUpper" or memberName == "toLower" {
      // The no-argument overloads use the JVM default locale, so under tr-TR
      // "I".toLowerCase() is dotless "ı". Pass Locale.ROOT to match MSIL's
      // ToUpperInvariant/ToLowerInvariant (#7261).
      val localeT = JRef(className = "java/util/Locale")
      insns.add(LGetstatic(owner = "java/util/Locale", name = "ROOT", t = localeT))
      val localePs: List[JvmType] = newList()
      localePs.add(localeT)
      insns.add(LInvokevirtual(owner = "java/lang/String", name = javaName, params = localePs, ret = retT))
      return retT
    }
    insns.add(LInvokevirtual(owner = "java/lang/String", name = javaName, params = noPs, ret = retT))
    return retT
  }
  // #7099: `isNormalized`/`normalize` have no `java.lang.String` instance
  // method counterpart at all — Java's Unicode normalization lives on
  // `java.text.Normalizer` as STATIC methods taking a `CharSequence` plus a
  // `Normalizer.Form` enum constant (`isNormalized(CharSequence, Form): bool`,
  // `normalize(CharSequence, Form): String`), unlike every other intrinsic in
  // this block which is a zero-arg instance method. Lyric's `.isNormalized()`/
  // `.normalize()` (mirroring the MSIL backend's `String.IsNormalized()`/
  // `.Normalize()`, both NFC by default) push the receiver (already on the
  // stack per this function's calling convention), then the
  // `Normalizer.Form.NFC` static field, then invoke the 2-arg static method.
  if isStringRecv and args.count == 0 and (memberName == "isNormalized" or memberName == "normalize") {
    val formTy: JvmType = JRef(className = "java/text/Normalizer$Form")
    insns.add(LGetstatic(owner = "java/text/Normalizer$Form", name = "NFC", t = formTy))
    val ps: List[JvmType] = newList()
    ps.add(JRef(className = "java/lang/CharSequence"))
    ps.add(formTy)
    if memberName == "isNormalized" {
      insns.add(LInvokestatic(owner = "java/text/Normalizer", name = "isNormalized", params = ps, ret = JBoolean))
      return JBoolean
    } else {
      val retT: JvmType = JRef(className = "java/lang/String")
      insns.add(LInvokestatic(owner = "java/text/Normalizer", name = "normalize", params = ps, ret = retT))
      return retT
    }
  }
  if isStringRecv and args.count == 1 and (memberName == "indexOf" or memberName == "lastIndexOf") {
    // Lyric's `s.indexOf(needle)` / `s.lastIndexOf(needle)` is intended as
    // UFCS sugar for `Std.String.indexOf(s, needle): Option[Int]` when the
    // FILE making the call has `import Std.String` in scope — but this is a
    // CODEGEN-side design decision, not something the type checker enforces
    // or even distinguishes: a `String` receiver is `TyPrim`, and
    // `typechecker_exprs.l`'s method-call resolution
    // (`resolveMethodCallPick`, `methodCandidatesFor`, `dotNamedCandidatesFor`)
    // only ever considers a `TyUser` receiver, while `builtinMember`'s
    // `TyPrim(PtString)` arm knows only `"length"`/`"isEmpty"` — so
    // `s.indexOf(x)` types as lenient `TyError` on EITHER side of the
    // import, and `match s.indexOf(x) { case Some(i) -> ... }` only
    // type-checks at all because `TyError` participates leniently in
    // pattern-exhaustiveness/binop checking. There is no checker invariant
    // to "diverge from" here; codegen alone decides what `.indexOf` means.
    //
    // Without SOME per-file gate, routing every `.indexOf` unconditionally
    // through `Std.String`'s registered signature broke `match s.indexOf(x)
    // { case Some(i) -> ... }`: the raw JDK `String.indexOf(String)I`
    // intrinsic below emitted `instanceof` on a plain int and failed
    // bytecode verification the moment the class loaded (hit by
    // `Web.parseQueryPair` once #5610/#5444 let lyric-web reach class-load
    // on the JVM). Fixing that by routing through the registered free
    // function whenever `Std/String/indexOf@2` was present ANYWHERE in the
    // bundle-wide `ctx.funcSigs` over-corrected: any package anywhere in the
    // compile that imports `Std.String` seeds that registry for every OTHER
    // file's `FuncCtx` too, so a file that never imports `Std.String` still
    // had its `.indexOf` call silently rerouted through the Option[Int] form
    // whenever some UNRELATED file in the same bundle happened to import
    // `Std.String`, corrupting the local's runtime value (#6124:
    // `ClassCastException: Option$Some cannot be cast to Integer`).
    // `ctx.importsStdString` (`FuncCtx`, computed once per file from its own
    // `import` list) is the additional, file-scoped gate that fixes this —
    // it implements the intended per-file import-scoped semantics that the
    // checker's leniency leaves entirely up to codegen to decide.
    //
    // The JDK intrinsic stays as the fallback for a file that does not
    // import `Std.String`.
    // The MSIL backend adopted the same routing for UNALIASED
    // `import Std.String` files in #6348 (the #5625 mis-binding); the
    // remaining cross-target divergence is aliased imports only — this
    // backend routes them, MSIL keeps the BCL intrinsic — tracked in #6496.
    // ...except inside `Std.String` itself: its wrapper body
    // (`val i = s.indexOf(substring); if i < 0 ...`) is the one legitimate
    // raw-JDK call site — routing it through its own registered sig would be
    // infinite recursion (StackOverflowError).
    if ctx.pkgName != "Std/String" and ctx.importsStdString {
      match mapGet(ctx.funcSigs, "Std/String/" + memberName + "@2") {
        case Some(ufcsSig) -> {
          val needleTy = lowerCallArg(ctx, insns, args[0])
          coerceArgTo(insns, needleTy, ufcsSig.params[1])
          insns.add(LInvokestatic(owner = ufcsSig.owner, name = memberName, params = ufcsSig.params, ret = ufcsSig.ret))
          if ctx.callSiteRetGenericArgs.containsKey(siteKey) {
            ctx.callSiteRetGenericArgs.remove(siteKey)
          }
          ctx.callSiteRetGenericArgs.add(siteKey, ufcsSig.retGenericArgs)
          return ufcsSig.ret
        }
        case None -> ()
      }
    }
    lowerCallArg(ctx, insns, args[0])
    val ps1: List[JvmType] = newList()
    ps1.add(JRef(className = "java/lang/String"))
    insns.add(LInvokevirtual(owner = "java/lang/String", name = memberName, params = ps1, ret = JInt))
    return JInt
  }
  // `s.split(sep)` splits on the LITERAL separator (docs/01 §12.1,
  // `Std.String.split`): `[s]` for an empty separator, and empty parts kept
  // at both ends and between adjacent separators.  `java.lang.String.split`
  // takes a regular expression and drops trailing empty parts, so the
  // auto-FFI pass-through split `"Std.Json"` on `.` into no parts at all.
  // Lowered as `sep.isEmpty() ? new String[] { s } :
  // s.split(Pattern.quote(sep), -1)`, which is exactly that contract.
  if isStringRecv and args.count == 1 and memberName == "split" {
    val strTy = JRef(className = "java/lang/String")
    val resTy = JArray(elem = strTy)
    val splitSrcSlot = allocSlot(ctx, "__split_src_" + freshLabel(ctx), strTy)
    emitStore(insns, splitSrcSlot, strTy)
    val sepTy = lowerCallArg(ctx, insns, args[0])
    coerceArgTo(insns, sepTy, strTy)
    val splitSepSlot = allocSlot(ctx, "__split_sep_" + freshLabel(ctx), strTy)
    emitStore(insns, splitSepSlot, strTy)
    val splitResSlot = allocSlot(ctx, "__split_res_" + freshLabel(ctx), resTy)
    val splitRegexL = "__split_regex_" + freshLabel(ctx)
    val splitEndL = "__split_end_" + freshLabel(ctx)
    val noPs: List[JvmType] = newList()
    emitLoad(insns, splitSepSlot, strTy)
    insns.add(LInvokevirtual(owner = "java/lang/String", name = "isEmpty", params = noPs, ret = JBoolean))
    insns.add(LIfeq(label = splitRegexL))
    insns.add(LIconst(v = 1))
    insns.add(LAnewarray(className = "java/lang/String"))
    insns.add(LDup)
    insns.add(LIconst(v = 0))
    emitLoad(insns, splitSrcSlot, strTy)
    insns.add(LAastore)
    emitStore(insns, splitResSlot, resTy)
    insns.add(LGoto(label = splitEndL))
    insns.add(LLabel(name = splitRegexL))
    emitLoad(insns, splitSrcSlot, strTy)
    emitLoad(insns, splitSepSlot, strTy)
    val quotePs: List[JvmType] = newList()
    quotePs.add(strTy)
    insns.add(LInvokestatic(owner = "java/util/regex/Pattern", name = "quote", params = quotePs, ret = strTy))
    insns.add(LIconst(v = -1))
    val splitPs: List[JvmType] = newList()
    splitPs.add(strTy)
    splitPs.add(JInt)
    insns.add(LInvokevirtual(owner = "java/lang/String", name = "split", params = splitPs, ret = resTy))
    emitStore(insns, splitResSlot, resTy)
    insns.add(LLabel(name = splitEndL))
    emitLoad(insns, splitResSlot, resTy)
    return resTy
  }
  if isStringRecv and args.count == 2 and memberName == "replace" {
    lowerCallArg(ctx, insns, args[0])
    lowerCallArg(ctx, insns, args[1])
    val ps2: List[JvmType] = newList()
    ps2.add(JRef(className = "java/lang/CharSequence"))
    ps2.add(JRef(className = "java/lang/CharSequence"))
    insns.add(
      LInvokevirtual(
        owner = "java/lang/String",
        name = "replace",
        params = ps2,
        ret = JRef(className = "java/lang/String")
      )
    )
    return JRef(className = "java/lang/String")
  }
  // Lyric's two-arg `s.substring(start, count)` takes a LENGTH (matching .NET
  // `String.Substring(start, length)` and `Std.String.substring`), but Java's
  // `substring(int, int)` takes an END INDEX.  Letting it fall to the auto-FFI
  // pass-through silently reinterprets the count as an end index (wrong result
  // or StringIndexOutOfBoundsException — this broke the kernel's
  // `parseArgString`).  Translate: begin, begin + count.  The one-arg form has
  // identical semantics on both platforms and passes through auto-FFI.
  if isStringRecv and args.count == 2 and memberName == "substring" {
    val startTy = lowerCallArg(ctx, insns, args[0])
    coerceArgTo(insns, startTy, JInt)
    val subStartSlot = allocSlot(ctx, "__substr_start_" + freshLabel(ctx), JInt)
    emitStore(insns, subStartSlot, JInt)
    emitLoad(insns, subStartSlot, JInt)
    val countTy = lowerCallArg(ctx, insns, args[1])
    coerceArgTo(insns, countTy, JInt)
    emitLoad(insns, subStartSlot, JInt)
    insns.add(LIadd)
    val subPs: List[JvmType] = newList()
    subPs.add(JInt)
    subPs.add(JInt)
    insns.add(
      LInvokevirtual(
        owner = "java/lang/String",
        name = "substring",
        params = subPs,
        ret = JRef(className = "java/lang/String")
      )
    )
    return JRef(className = "java/lang/String")
  }

  // HashMap intrinsics: Lyric Map[K,V] maps to java/util/HashMap on JVM.
  // BCL Dictionary[K,V] uses `Add(K,V)` / `Remove(K)` / `ContainsKey(K)` /
  // `Count`, but HashMap spells them `put(K,V)` / `remove(K)` / `containsKey(K)`
  // / `size()`.  Emit the correct invokevirtual before falling through to the
  // generic auto-FFI path, which would panic on a missing `add` method.
  val isHashMapRecv = match recvTy { case JRef(c) -> c == "java/util/HashMap"; case _ -> false }
  if isHashMapRecv {
    val objTy = JRef(className = "java/lang/Object")
    if memberName == "add" and args.count == 2 {
      val kPs: List[JvmType] = newList()
      kPs.add(objTy)
      kPs.add(objTy)
      // Box primitive keys/values: put(Object, Object) with a raw int on the
      // stack fails verification ("Type integer ... not assignable to
      // 'java/lang/Object'").
      val kTy = lowerCallArg(ctx, insns, args[0])
      boxForErasedSlot(insns, kTy, erasedSlotJvmType(ctx, recv, 2, 0))
      val vTy = lowerCallArg(ctx, insns, args[1])
      boxForErasedSlot(insns, vTy, erasedSlotJvmType(ctx, recv, 2, 1))
      insns.add(LInvokevirtual(owner = "java/util/HashMap", name = "put", params = kPs, ret = objTy))
      insns.add(LPop)
      return JVoid
    } else if memberName == "remove" and args.count == 1 {
      // `Map[K, V].remove(key): Bool` is true iff the key was present (the
      // checker's type, and MSIL's `Dictionary.Remove`).  `HashMap.remove`
      // returns the previous VALUE, which cannot tell a present key mapped
      // to null from an absent one; the key view's `Set.remove` answers
      // exactly "was it present" and removes the entry in one lookup.  A
      // statement-position call pops the boolean like any other value.
      val ksPs: List[JvmType] = newList()
      insns.add(
        LInvokevirtual(owner = "java/util/HashMap", name = "keySet", params = ksPs, ret = JRef(className = "java/util/Set"))
      )
      val rkTy = lowerCallArg(ctx, insns, args[0])
      boxForErasedSlot(insns, rkTy, erasedSlotJvmType(ctx, recv, 2, 0))
      val rPs: List[JvmType] = newList()
      rPs.add(objTy)
      insns.add(LInvokeinterface(owner = "java/util/Set", name = "remove", params = rPs, ret = JBoolean, argCount = 2))
      return JBoolean
    } else if memberName == "containsKey" and args.count == 1 {
      val ckPs: List[JvmType] = newList()
      ckPs.add(objTy)
      val ckTy = lowerCallArg(ctx, insns, args[0])
      boxForErasedSlot(insns, ckTy, erasedSlotJvmType(ctx, recv, 2, 0))
      insns.add(LInvokevirtual(owner = "java/util/HashMap", name = "containsKey", params = ckPs, ret = JBoolean))
      return JBoolean
    }
  }

  // `xs.add(row)` on a `List[slice[Elem]]` receiver (#6546): a bare slice
  // literal argument (`xs.add([1, 2, 3])`) always lowers via `EList`'s
  // codegen (02_exprs.l) to a `java/util/ArrayList` — a bracket literal is
  // unconditionally built as an `ArrayList` first, and only a call site with
  // a KNOWN DECLARED Lyric parameter type (`coerceArgTo`'s `JArray` arm)
  // later converts it into a real array.  `List[T].add(value: T)` has no
  // such declared param type of its own to consult here: it falls through to
  // the generic JDK auto-FFI path below, whose only known signature is the
  // REAL `java.util.ArrayList.add(Ljava/lang/Object;)Z` — genuinely opaque
  // to Lyric's `slice[T]` vs `List[T]` distinction — so `emitFfiCoerce` sees
  // an `ArrayList`-typed argument headed for an `Object` parameter and
  // (correctly, for every OTHER `T`) leaves it untouched: an `ArrayList`
  // IS-A `Object`, no coercion needed. The stored element is then a genuine
  // `ArrayList`, not the real array every other `slice[T]` value in the
  // codebase is, and a later `for v in row` crashes (`ClassCastException:
  // ArrayList cannot be cast to [Ljava.lang.Object;`).
  //
  // Intercept `.add` here, before the generic auto-FFI dispatch, when the
  // RECEIVER's own recorded generic instantiation (`scrutineeGenericArgs`,
  // the same registry `indexedElemTypeOverride` itself consults) names a
  // `slice[Elem]` element type (`sliceElemTypeExpr` on the single recorded
  // type argument). `indexedElemTypeOverride` itself can't be reused
  // directly here: for exactly this "element type is itself array-shaped"
  // resolution it deliberately returns the safe `JVoid` "no override"
  // sentinel instead of a `JArray` (see its own `case JArray(_) -> return
  // JVoid` comment) — a defensive bail-out for its OTHER callers (plain
  // element-type narrowing on read), not applicable to this write-side
  // coercion decision. Convert the argument via the same `coerceArgTo`
  // `JArray` arm a normal `slice[Elem]`-parameter call site would use, so a
  // bare list-literal argument becomes a real array before it is boxed as
  // the JDK `Object` parameter — and a genuine array argument (e.g.
  // `intRow([1, 2, 3])`'s `slice[Int]` return) passes through unchanged
  // (`coerceArgTo`'s `JArray`-to-`JArray` arm is a no-op). A `List[T]`
  // whose `T` is not itself a slice keeps falling through to the auto-FFI
  // path unchanged — that path already resolves plain-value `.add()`
  // correctly (Bug 2 of #6546 fixed the one shape it didn't).
  if memberName == "add" and args.count == 1 {
    val isListRecvAdd = match recvTy {
      case JRef(c) -> c == "java/lang/Object" or c == "java/util/ArrayList" or c == "java/util/List"
      case _ -> false
    }
    if isListRecvAdd {
      val recvGenArgs = scrutineeGenericArgs(ctx, recv)
      val elemIsSlice = if recvGenArgs.count == 1 {
        match sliceElemTypeExpr(recvGenArgs[0]) {
          case Some(_) -> true
          case None -> false
        }
      } else {
        false
      }
      if elemIsSlice {
        insns.add(LCheckcast(className = "java/util/ArrayList"))
        val argTy = lowerCallArg(ctx, insns, args[0])
        coerceArgTo(insns, argTy, JArray(elem = JRef(className = "java/lang/Object")))
        val addPs: List[JvmType] = newList()
        addPs.add(JRef(className = "java/lang/Object"))
        insns.add(LInvokevirtual(owner = "java/util/ArrayList", name = "add", params = addPs, ret = JBoolean))
        insns.add(LPop)
        return JVoid
      }
    }
  }

  // `xs.removeAt(i)` on a List receiver — including one erased to `Object`
  // (same erased-receiver leniency as `.toArray()` above).  Lyric's
  // `List[T].removeAt(index: Int): Unit` (MSIL: `List<object>.RemoveAt(int32)`)
  // has no same-named JDK counterpart: `java.util.ArrayList` spells
  // index-based removal `remove(int)` — and critically, `ArrayList` also
  // overloads `remove(Object)` (value-based removal), so the arg must reach
  // the call site as a raw (unboxed) `int` to select the index-based overload
  // rather than autoboxing into the `Object` one.  Emitted before the generic
  // auto-FFI path, which panics on a missing `removeAt` method (first hit by
  // `Jobs.InProcessJobScheduler.cancel`'s `self.queue.removeAt(i)`, #5382
  // follow-up — every other List mutator name happens to already match its
  // JDK method 1:1 except this one).
  if memberName == "removeAt" and args.count == 1 {
    val isListRecv = match recvTy {
      case JRef(c) -> c == "java/lang/Object" or c == "java/util/ArrayList" or c == "java/util/List"
      case _ -> false
    }
    if isListRecv {
      insns.add(LCheckcast(className = "java/util/ArrayList"))
      val idxTy = lowerCallArg(ctx, insns, args[0])
      coerceArgTo(insns, idxTy, JInt)
      val raPs: List[JvmType] = newList()
      raPs.add(JInt)
      insns.add(
        LInvokevirtual(
          owner = "java/util/ArrayList",
          name = "remove",
          params = raPs,
          ret = JRef(className = "java/lang/Object")
        )
      )
      insns.add(LPop)
      return JVoid
    }
  }

  // `[a, b].toList()`: a bracket literal is built as an `ArrayList` here
  // whichever type the call is expected to give, and it is fresh, so it already
  // is the `List` the call converts a slice to (#7908).
  if memberName == "toList" and args.count == 0 {
    val recvIsLiteral = match stripExprParens(recv).kind { case EList(_) -> true; case _ -> false }
    val recvIsArrayList = match recvTy { case JRef(c) -> c == "java/util/ArrayList"; case _ -> false }
    if recvIsLiteral and recvIsArrayList {
      return recvTy
    }
  }

  // `xs.toList()` on a `List` receiver is a shallow copy: a fresh `ArrayList` of its elements
  // (a slice receiver, a `JArray`, is copied below, #9541).
  if memberName == "toList" and args.count == 0 {
    val isListCopyRecv = match recvTy {
      case JRef(c) -> c == "java/lang/Object" or c == "java/util/ArrayList" or c == "java/util/List"
      case _ -> false
    }
    val recvIsLit = match stripExprParens(recv).kind { case EList(_) -> true; case _ -> false }
    if isListCopyRecv and not recvIsLit {
      insns.add(LCheckcast(className = "java/util/Collection"))
      val srcSlot = allocSlot(ctx, "__tolist_src_" + freshLabel(ctx), JRef(className = "java/util/Collection"))
      insns.add(LAstore(slot = srcSlot))
      insns.add(LNew(className = "java/util/ArrayList"))
      insns.add(LDup)
      insns.add(LAload(slot = srcSlot))
      val cps: List[JvmType] = newList()
      cps.add(JRef(className = "java/util/Collection"))
      insns.add(LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = cps, ret = JVoid))
      return JRef(className = "java/util/ArrayList")
    }
  }

  // `xs.toArray()` on a List receiver — including one erased to `Object`
  // (a generic `in List[T]` parameter): the Lyric runtime List is always
  // `java/util/ArrayList`, so checkcast + `toArray()[Ljava/lang/Object;`
  // is exact.  Same erased-receiver intrinsic precedent as `.count` →
  // `size()`.  Without this, an Object-typed receiver reached instance
  // auto-FFI resolution, which panics (`Object` has no `toArray`) — hit by
  // `Std.File.writeBytes`' `bytes.toArray()`.
  if memberName == "toArray" and args.count == 0 {
    val isListRecv = match recvTy {
      case JRef(c) -> c == "java/lang/Object" or c == "java/util/ArrayList" or c == "java/util/List"
      case _ -> false
    }
    if isListRecv {
      insns.add(LCheckcast(className = "java/util/ArrayList"))
      val taPs: List[JvmType] = newList()
      insns.add(
        LInvokevirtual(
          owner = "java/util/ArrayList",
          name = "toArray",
          params = taPs,
          ret = JArray(elem = JRef(className = "java/lang/Object"))
        )
      )
      return JArray(elem = JRef(className = "java/lang/Object"))
    }
  }

  // `.append`/`.concat`/`.slice` (#5244): exclusively slice ops, so dispatch
  // by name against a genuine `JArray` receiver before any auto-FFI /
  // record-field fallback gets a chance to mis-resolve them.
  match recvTy {
    case JArray(_) -> {
      if memberName == "append" and args.count == 1 {
        return lowerSliceAppendJvm(ctx, insns, recv, recvTy, args)
      } else if memberName == "concat" and args.count == 1 {
        return lowerSliceConcatJvm(ctx, insns, recvTy, args)
      } else if memberName == "slice" and args.count == 2 {
        return lowerSliceSliceJvm(ctx, insns, recvTy, args)
      } else if memberName == "toArray" and args.count == 0 {
        // A slice is already an array: `.toArray()` yields the receiver
        // itself, as MSIL's `toArray` does for an `MArray` receiver (#7480).
        return recvTy
      } else if memberName == "toList" and args.count == 0 {
        // `slice[T].toList()` (#8323, #7662): copy the array into a fresh
        // `ArrayList`.  A primitive-element array is boxed to `Object[]` first.
        match recvTy {
          case JArray(fe) -> if isJvmPrimitiveElemType(fe) { emitBoxPrimitiveArray(ctx, insns, fe) }
          case _ -> ()
        }
        emitArrayToArrayListJvm(ctx, insns, "tolist_" + freshLabel(ctx))
        return JRef(className = "java/util/ArrayList")
      }
    }
    case _ -> ()
  }

  // Instance auto-FFI: when the receiver is a JRef to a JDK class (returned
  // by a prior static auto-FFI call, e.g. JInteger.valueOf(42).toString()),
  // resolve the instance method from JDK metadata and emit a correctly-typed
  // invokevirtual.  Receiver is already on the stack from lowerExpr above.
  match recvTy {
    case JRef(cls) -> {
      val fqn = cls.replace("/", ".")
      match loadClass(ctx.autoFfi, fqn) {
        case Some(ci) -> return lowerAutoFfiInstanceCall(
          ctx,
          insns,
          ci,
          memberName,
          args,
          erasedCollectionArgSlotTys(ctx, recv, cls, memberName, args.count)
        )
        case None -> ()
      }
    }
    case _ -> ()
  }

  // Instance methods of in-package record / protected types / impls: when the
  // receiver class and method are registered under `<class>#<method>` (J3 M-3),
  // emit a precisely-typed `invokevirtual` (args coerced to declared params,
  // real return type) rather than the `()Object` guess — which would mis-resolve
  // a `void` entry like `c.increment()` to a non-existent `()Object` method.
  // When the sig has out/inout params, route through `lowerVirtualCallWithHolders`
  // so the call site passes each such argument's place by reference (#1763,
  // D183).
  match recvTy {
    case JRef(cls) -> {
      match methodSigJvm(ctx, cls, memberName, siteKey, args.count) {
        case Some(sig) -> {
          val margs = reorderAndFillJvmArgs(sig, args)
          if anyHolderMode(sig.paramModes) {
            return lowerVirtualCallWithHolders(ctx, insns, cls, memberName, sig, margs)
          }
          var ai = 0
          while ai < margs.count {
            val aTy = lowerCallArg(ctx, insns, margs[ai])
            if ai < sig.params.count {
              coerceArgToCtx(ctx, insns, aTy, sig.params[ai])
            }
            ai = ai + 1
          }
          if sig.isIface {
            // An interface-typed receiver dispatches via `invokeinterface`;
            // `invokevirtual` against an interface owner fails class-load
            // verification (#3687). A `Self` return narrows against `cls` —
            // here that IS the interface itself, exactly the type the
            // checker assigns a `Self`-returning call through an interface
            // receiver (T0113); see `narrowSelfCallResult`'s doc comment for
            // why the checkcast against an interface class is sound. Without
            // this, an unannotated local bound from the call tracked as raw
            // `Object` codegen-internally and a later method call on it fell
            // to the erased auto-FFI guess (#7586).
            insns.add(
              LInvokeinterface(
                owner = cls,
                name = memberName,
                params = sig.params,
                ret = sig.ret,
                argCount = 1 + jvmArgSlotCount(sig.params)
              )
            )
            return narrowSelfCallResult(insns, sig, cls)
          } else {
            insns.add(LInvokevirtual(owner = cls, name = memberName, params = sig.params, ret = sig.ret))
            return narrowSelfCallResult(insns, sig, cls)
          }
        }
        case None -> ()
      }
      // Synthesized free functions callable as instance methods (#1507):
      // @derive(Equals/Hash/Show/Ord) appends free functions TypeName.method(self, args...)
      // registered in funcSigs as `cls + "." + memberName` (matching the qkey in
      // collectFileSigs: owner + "/" + decl.name — `cls` IS `owner + "/" +
      // TypeName`, so this key format can only ever match that registration,
      // never a synthesised per-type static's bare/scoped key, #7501).  The
      // receiver is already on the stack as arg 0 (self); the remaining args
      // correspond to sig.params[1..].  `sig.jvmMethodName` is the exact
      // classfile name the REGISTRATION site set (`TypeName$member` — JVMS
      // §4.2.2 forbids dots in unqualified names, and the bare member name
      // alone would collide with another type's same-named derived method on
      // the same package host class) — never recomputed or guessed here.
      // The dot-named function the type checker resolved the call to, by its
      // parameter count (the receiver counted), before the first registered
      // of its name (#8355).
      val dotArityKey = cls + "." + memberName + "@" + toString(dotNamedArityJvm(ctx, siteKey, args.count) + 1)
      val dotSigOpt = match mapGet(ctx.funcSigs, dotArityKey) {
        case Some(sig) -> Some(value = sig)
        case None -> mapGet(ctx.funcSigs, cls + "." + memberName)
      }
      match dotSigOpt {
        case Some(sig) -> {
          val dargs = jvmArgsWithDefaults(sig, 1, args)
          var ai = 0
          while ai < dargs.count {
            val aTy = lowerCallArg(ctx, insns, dargs[ai])
            if (ai + 1) < sig.params.count {
              coerceArgToCtx(ctx, insns, aTy, sig.params[ai + 1])
            }
            ai = ai + 1
          }
          insns.add(LInvokestatic(owner = sig.owner, name = sig.jvmMethodName, params = sig.params, ret = sig.ret))
          return sig.ret
        }
        case None -> ()
      }
    }
    case _ -> ()
  }

  // `r.f(args)` where `f` is a FIELD of `r`'s record, not a method: every
  // method, extension and FFI resolution above has missed and the type
  // checker accepted the call, so the field holds a function.  Read it and
  // invoke it through the lambda interface (D-progress-952) instead of the
  // `invokevirtual r.f` guess below, which has no such method at run time.
  match recvTy {
    case JRef(fcls) -> match recordFieldType(ctx, fcls, memberName) {
      case Some(fty) -> if not ctx.opaqueTypes.containsKey(fcls) {
        insns.add(LCheckcast(className = fcls))
        insns.add(LGetfield(owner = fcls, name = memberName, t = fty))
        match mapGet(ctx.funcSigs, "fnfield:" + fcls + "." + memberName) {
          case Some(fsig) -> {
            val invoked = lowerLambdaInvokeTail(ctx, insns, args, Some(value = fsig.ret))
            return match invoked {
              case JRef(cn) -> if cn == "java/lang/Object" { narrowStaticCallResult(ctx, insns, fsig) } else { invoked }
              case _ -> invoked
            }
          }
          case None -> return lowerLambdaInvokeTail(ctx, insns, args, None)
        }
      }
      case None -> ()
    }
    case _ -> ()
  }
  val paramTys: List[JvmType] = newList()
  var i = 0
  while i < args.count {
    val aTy = lowerCallArg(ctx, insns, args[i])
    paramTys.add(aTy)
    i = i + 1
  }
  match recvTy {
    case JRef(cls) -> {
      // Every reference type declares `toString()`/`hashCode()`/`equals(Object)`
      // via `java.lang.Object`, with a signature fixed by the JVM spec no
      // matter what the receiver's OWN class is — so when this generic
      // fallback is reached (no metadata for `cls` was resolvable; the more
      // specific auto-FFI / in-package paths above all missed, typically an
      // ecosystem/Maven-sourced extern type whose JAR isn't on the auto-FFI
      // classpath, e.g. `lyric-resolver.jar` not configured), pin the known
      // descriptor for these three instead of guessing `()Object` for
      // everything. Without this, a chained Lyric stdlib String extension
      // call off an untyped `.toString()` result (`name.toString().toLower()`,
      // `Web.Kernel.Runtime.buildRequestHeaders`'s shape, #6565) fails
      // auto-FFI resolution against `java.lang.Object` instead of `String` —
      // every OTHER unknown method still degrades to the `()Object` guess,
      // unchanged.
      val objParams: List[JvmType] = newList()
      objParams.add(JRef(className = "java/lang/Object"))
      val isObjectEquals = memberName == "equals" and args.count == 1
      val fallbackParams = if isObjectEquals { objParams } else { paramTys }
      val fallbackRet = if memberName == "toString" and args.count == 0 {
        JRef(className = "java/lang/String")
      } else if memberName == "hashCode" and args.count == 0 {
        JInt
      } else if isObjectEquals {
        JBoolean
      } else {
        JRef(className = "java/lang/Object")
      }
      if isObjectEquals {
        // The pinned `(Ljava/lang/Object;)Z` descriptor requires a reference
        // on the stack at the call site, but `lowerCallArg` above left a raw
        // primitive there when the argument's own static type is a JVM
        // primitive (e.g. `x.equals(5)`'s literal `5` is `LIconst` + `JInt`,
        // never auto-boxed). Pinning `Object` without boxing produces a
        // stack-type/descriptor mismatch the verifier rejects at class-load
        // time (`VerifyError`), not compile time (#6718). `coerceArgTo`
        // already owns every primitive-to-Object boxing case (mirrors its
        // `JRef(toCls)` arm used for every other reference-slot coercion in
        // this function) and no-ops when the argument is already a
        // reference, so this is safe to call unconditionally.
        coerceArgTo(insns, paramTys[0], JRef(className = "java/lang/Object"))
      }
      insns.add(LInvokevirtual(owner = cls, name = memberName, params = fallbackParams, ret = fallbackRet))
      fallbackRet
    }
    case _ -> {
      // The old fallback emitted NO instruction while reporting an Object
      // result — receiver and args were already lowered onto the stack, so
      // the enclosing expression was silently corrupted (docs/59 §4.4).
      // Fail loud at compile time.
      val posMc = recv.span.startPos
      val recvKind = match recvTy { case JArray(_) -> "a slice"; case _ -> "a primitive-typed" }
      panic(
        "Jvm.Codegen: " + toString(posMc.line) + ":" + toString(posMc.column) + ": method '" + memberName +
          "' cannot be called on " +
          recvKind +
          " receiver"
      )
    }
  }
}

// #6754 (finding 1.1): `println`/`print`'s already-lowered argument, on the
// stack as `rawTy`, stringified via `Integer`/`Long.toUnsignedString` when
// `isUnsigned` is true and `rawTy` is `JInt`/`JLong` — mirrors
// `coerceToStringForConcat`'s `isUnsignedIntOrLong` branch (02_exprs.l),
// which `println`/`print` never routed through: `PrintStream.println(int)`/
// `(long)` always renders the SIGNED decimal
// (`println(3_000_000_000u32)` -> "-1294967296"), the exact miscompile this
// ticket describes. Runs BEFORE `normalizeDoublePrintArg` below — a
// `UInt`/`ULong` value is never `JDouble`, so at most one of the two
// normalizations ever fires. Non-unsigned/non-Int/Long args pass through
// unchanged. Shared by both `println` and `print` in
// `lowerBuiltinOrStaticCall` above.
// `println`/`print`'s already-lowered argument, on the stack as `rawTy`. A
// distinct or range-subtype value is stringified through its underlying value
// (`coerceToStringForConcat` unwraps `$value`), exactly as interpolation
// renders it; `PrintStream.println(Object)` would print the wrapper instead
// (D-progress-968). Any other argument passes through unchanged.
func normalizeDistinctPrintArg(ctx: in FuncCtx, insns: in List[LInsn], rawTy: in JvmType, isUnsigned: in Bool): JvmType {
  match rawTy {
    case JRef(c) -> match mapGet(ctx.funcSigs, c + "#$value") {
      case Some(_) -> {
        coerceToStringForConcat(ctx, insns, rawTy, isUnsigned)
        JRef(className = "java/lang/String")
      }
      case None -> rawTy
    }
    case _ -> rawTy
  }
}

func normalizeUnsignedPrintArg(insns: in List[LInsn], rawTy: in JvmType, isUnsigned: in Bool): JvmType {
  val isUnsignedIntOrLong = isUnsigned and (match rawTy { case JInt -> true; case JLong -> true; case _ -> false })
  if isUnsignedIntOrLong {
    val uPs: List[JvmType] = newList()
    uPs.add(rawTy)
    val uOwner = match rawTy { case JLong -> "java/lang/Long"; case _ -> "java/lang/Integer" }
    insns.add(
      LInvokestatic(owner = uOwner, name = "toUnsignedString", params = uPs, ret = JRef(className = "java/lang/String"))
    )
    JRef(className = "java/lang/String")
  } else {
    rawTy
  }
}

// `println`/`print`'s already-lowered argument, on the stack as `rawTy`. A
// `Byte` prints unsigned through `PrintStream.println(int)`: re-mask a
// non-canonical signed byte first so 128..255 never print negative (#7852;
// see maskByteUnsigned). Every reference other than a `String` (an erased
// `Object` that may be a boxed `Byte`, a record, a list, an array, an extern
// object such as `java.time.Duration`) is stringified exactly as
// `toString(x)` does it, so printing a value and printing its `toString`
// agree; passing it to `println(String)` unconverted failed verification
// (#7858). Any other argument passes through unchanged.
func normalizeByteAndRefPrintArg(ctx: in FuncCtx, insns: in List[LInsn], rawTy: in JvmType): JvmType {
  match rawTy {
    case JByte -> {
      maskByteUnsigned(insns)
      JInt
    }
    case JRef(c) -> if c == "java/lang/String" {
      rawTy
    } else {
      coerceToStringForConcat(ctx, insns, rawTy, false)
      JRef(className = "java/lang/String")
    }
    case JArray(_) -> {
      coerceToStringForConcat(ctx, insns, rawTy, false)
      JRef(className = "java/lang/String")
    }
    case _ -> rawTy
  }
}

// #4688: `println`/`print`'s already-lowered argument, on the stack as
// `rawTy`. `PrintStream.println(double)`/`.print(double)` would hand off to
// Java's `Double.toString` directly ("1500.0" for a whole value); stringify
// via `String.valueOf(double)` and strip the trailing ".0" so println/print
// match the interpolation/toString() rendering ("1500", matching .NET's
// `Double.ToString()`). Non-Double args pass through unchanged. Shared by
// both `println` and `print` in `lowerBuiltinOrStaticCall` above.
func normalizeDoublePrintArg(ctx: in FuncCtx, insns: in List[LInsn], rawTy: in JvmType): JvmType {
  match rawTy {
    case JDouble -> {
      val voPs: List[JvmType] = newList()
      voPs.add(JDouble)
      insns.add(
        LInvokestatic(
          owner = "java/lang/String",
          name = "valueOf",
          params = voPs,
          ret = JRef(className = "java/lang/String")
        )
      )
      emitNormalizeDoubleString(ctx, insns)
      JRef(className = "java/lang/String")
    }
    case JFloat -> {
      val vfPs: List[JvmType] = newList()
      vfPs.add(JFloat)
      insns.add(
        LInvokestatic(
          owner = "java/lang/String",
          name = "valueOf",
          params = vfPs,
          ret = JRef(className = "java/lang/String")
        )
      )
      emitNormalizeFloatString(ctx, insns)
      JRef(className = "java/lang/String")
    }
    case _ -> rawTy
  }
}

// Return the appropriate descriptor type for a println/print argument.
// PrintStream has overloads for int, long, double, boolean, char, String, Object.
func printArgType(ty: in JvmType): JvmType {
  match ty {
    case JInt -> JInt
    case JLong -> JLong
    case JDouble -> JDouble
    case JBoolean -> JBoolean
    case JChar -> JChar
    // #6764: PrintStream has no println/print overload narrower than
    // `int` — Byte/Short values are already `istore`/`iload`'d as ints
    // (`emitStore`/`emitLoad`, 01_types.l), so the descriptor must widen
    // to match what's really on the operand stack, mirroring
    // `stringValueOfParam`'s widening (02_exprs.l:2866-2875). `Float` DOES
    // have a real `println(float)` overload and must keep its own type,
    // not fall through to the String catch-all below.
    case JByte -> JInt
    case JShort -> JInt
    case JFloat -> JFloat
    case JVoid -> JRef(className = "java/lang/String")
    case _ -> JRef(className = "java/lang/String")
  }
}

// True for a boxed receiver that a `.toUInt()`/`.toULong()` unboxes: `Object`
// or one of the boxes `Byte`/`Integer`/`Long` erase to.
func isErasedNumberRecvJvm(t: in JvmType): Bool {
  match t {
    case JRef(c) -> c == "java/lang/Object" or c == "java/lang/Number" or c == "java/lang/Integer" or
      c == "java/lang/Long" or
      c == "java/lang/Byte"
    case _ -> false
  }
}

// Unbox the boxed unsigned value on the stack as a `ULong` (`toULong`) or a
// `UInt`, zero-extending: a `java/lang/Long` is taken as is, a
// `java/lang/Byte` is masked to 0..255, anything else is an `Integer`.
func emitErasedUnsignedJvm(ctx: in FuncCtx, insns: in List[LInsn], toULong: in Bool): JvmType {
  val lbl = freshLabel(ctx)
  val resTy = if toULong { JLong } else { JInt }
  val objSlot = allocSlot(ctx, "__uns_obj_" + lbl, JRef(className = "java/lang/Object"))
  val resSlot = allocSlot(ctx, "__uns_res_" + lbl, resTy)
  emitStore(insns, objSlot, JRef(className = "java/lang/Object"))
  val notLongL = freshLabel(ctx)
  val notByteL = freshLabel(ctx)
  val doneL = freshLabel(ctx)
  emitLoad(insns, objSlot, JRef(className = "java/lang/Object"))
  insns.add(LInstanceof(className = "java/lang/Long"))
  insns.add(LIfeq(label = notLongL))
  emitLoad(insns, objSlot, JRef(className = "java/lang/Object"))
  insns.add(LCheckcast(className = "java/lang/Long"))
  insns.add(LInvokevirtual(owner = "java/lang/Long", name = "longValue", params = newList(), ret = JLong))
  if not toULong {
    insns.add(LL2i)
  }
  emitStore(insns, resSlot, resTy)
  insns.add(LGoto(label = doneL))
  insns.add(LLabel(name = notLongL))
  emitLoad(insns, objSlot, JRef(className = "java/lang/Object"))
  insns.add(LInstanceof(className = "java/lang/Byte"))
  insns.add(LIfeq(label = notByteL))
  emitLoad(insns, objSlot, JRef(className = "java/lang/Object"))
  insns.add(LCheckcast(className = "java/lang/Byte"))
  insns.add(LInvokevirtual(owner = "java/lang/Byte", name = "byteValue", params = newList(), ret = JByte))
  maskByteUnsigned(insns)
  if toULong {
    insns.add(LI2l)
  }
  emitStore(insns, resSlot, resTy)
  insns.add(LGoto(label = doneL))
  insns.add(LLabel(name = notByteL))
  emitLoad(insns, objSlot, JRef(className = "java/lang/Object"))
  insns.add(LCheckcast(className = "java/lang/Integer"))
  insns.add(LInvokevirtual(owner = "java/lang/Integer", name = "intValue", params = newList(), ret = JInt))
  if toULong {
    val zxPs: List[JvmType] = newList()
    zxPs.add(JInt)
    insns.add(LInvokestatic(owner = "java/lang/Integer", name = "toUnsignedLong", params = zxPs, ret = JLong))
  }
  emitStore(insns, resSlot, resTy)
  insns.add(LLabel(name = doneL))
  emitLoad(insns, resSlot, resTy)
  resTy
}
