//! jvm/codegen/06_items.l — Jvm.Codegen: function/record/union lowering and package entry.
//!
//! Part of the Jvm.Codegen package (split from codegen.l; see docs/44 J0).
//! lowerFunc/lowerRecord/lowerUnion, makeFuncCtx helpers, async-generator
//! synthesis, IImpl pre-pass helpers, and the codegenPackage entry point.
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Lyric.Parser
import Lyric.BareFuncRef as BareFuncRef
import Lyric.ModeChecker
import Lyric.Pipeline
import Lyric.Lexer as Lex
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi
import Jvm.TirLower as TirLower
import Jvm.ClassReader.{ClassMethod}

// A module-level `val NAME = init` lowered once, up front (#2853).  The init is
// lowered with the shared `<clinit>` ctx so the field's JVM type is the *exact*
// type the value carries (`lowered`, then coerced to `field`).  Both the
// `getstatic` descriptor (`moduleVals`) and the emitted field (`LStaticVal`)
// read from the same `field` type here, so they can never disagree.
record LoweredModuleVal {
  name: String
  field: JvmType
  insns: List[LInsn]
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. Function lowering.
// ─────────────────────────────────────────────────────────────────────────────
// Create a fresh FuncCtx for the given function.
func makeFuncCtx(
  pkgName: in String,
  className: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  retTy: in JvmType,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  // #6393: see `FuncCtx.aliasTargets`.
  aliasTargets: in Map[String, TypeExpr],
): FuncCtx {
  val slots: Map[String, Int] = newMap()
  val types: Map[String, JvmType] = newMap()
  val slotTicker: List[Int] = newList()
  val labelTicker: List[Int] = newList()
  val loopBreak: List[String] = newList()
  val loopCont: List[String] = newList()
  val deferStack: List[DeferEntryJvm] = newList()
  val loopDeferDepth: List[Int] = newList()
  val deferRanSlots: List[Int] = newList()
  FuncCtx(
    pkgName = pkgName,
    className = className,
    slots = slots,
    types = types,
    slotTicker = slotTicker,
    labelTicker = labelTicker,
    loopBreak = loopBreak,
    loopCont = loopCont,
    genClass = None,
    genElemTy = JVoid,
    funcSigs = funcSigs,
    caseFields = caseFields,
    ctors = ctors,
    externTypes = externTypes,
    autoFfi = autoFfi,
    retTy = retTy,
    deferStack = deferStack,
    loopDeferDepth = loopDeferDepth,
    loopLabelIndex = newMap(),
    deferRanSlots = deferRanSlots,
    selfClass = None,
    bareSelfFields = true,
    bindingPattern = false,
    moduleVals = moduleVals,
    configFieldTypes = configFieldTypes,
    opaqueTypes = opaqueTypes,
    closureAcc = closureAcc,
    usedRuntimeHelpers = usedRuntimeHelpers,
    importsStdString = importsStdString,
    refParamSlot = newMap(),
    refParamElemType = newMap(),
    hoistedVarNames = newList(),
    hoistedCellSlot = newMap(),
    hoistedCellType = newMap(),
    varGenericArgs = newMap(),
    funcValRetTypes = newMap(),
    callSiteRetGenericArgs = newMap(),
    wireClassName = "",
    wireBindingTypes = newMap(),
    scopeExecSlots = newList(),
    spawnResultTypes = newMap(),
    scopeBase = 0,
    scopeUndo = newList(),
    ctorExpectStack = newList(),
    ctorExpectClassStack = newList(),
    aliasTargets = aliasTargets,
    varGenericArgsUndo = newList(),
    typeParams = newList()
  )
}

// A closure body (a lambda's `invoke`, a spawned expression's `call`) is a
// fresh `FuncCtx`, but a type annotation inside it still names the ENCLOSING
// method's type parameters (`val z: T = …` in a lambda inside a `Box[T]`
// method), which erase to `Object` there too (#7705).  Carry them over.
func inheritTypeParams(bodyCtx: in FuncCtx, enclosing: in FuncCtx): Unit {
  var i = 0
  while i < enclosing.typeParams.count {
    bodyCtx.typeParams.add(enclosing.typeParams[i])
    i = i + 1
  }
}

// Derive a wire-binding-init `FuncCtx` from a freshly-made one (#5013): every
// field is carried through unchanged except `wireClassName`/`wireBindingTypes`,
// so a bare-name reference anywhere inside the binding's init expression tree
// (not just as the whole top-level init) can resolve to `getstatic` on the
// wire class instead of falling through to the module-val / null fallback.
func withWireBinding(ctx: in FuncCtx, wireClassName: in String, wireBindingTypes: in Map[String, JvmType]): FuncCtx {
  FuncCtx(
    pkgName = ctx.pkgName,
    className = ctx.className,
    slots = ctx.slots,
    types = ctx.types,
    slotTicker = ctx.slotTicker,
    labelTicker = ctx.labelTicker,
    loopBreak = ctx.loopBreak,
    loopCont = ctx.loopCont,
    genClass = ctx.genClass,
    genElemTy = ctx.genElemTy,
    funcSigs = ctx.funcSigs,
    caseFields = ctx.caseFields,
    ctors = ctx.ctors,
    externTypes = ctx.externTypes,
    autoFfi = ctx.autoFfi,
    retTy = ctx.retTy,
    deferStack = ctx.deferStack,
    loopDeferDepth = ctx.loopDeferDepth,
    loopLabelIndex = ctx.loopLabelIndex,
    deferRanSlots = ctx.deferRanSlots,
    selfClass = ctx.selfClass,
    bareSelfFields = ctx.bareSelfFields,
    bindingPattern = false,
    moduleVals = ctx.moduleVals,
    configFieldTypes = ctx.configFieldTypes,
    opaqueTypes = ctx.opaqueTypes,
    closureAcc = ctx.closureAcc,
    usedRuntimeHelpers = ctx.usedRuntimeHelpers,
    importsStdString = ctx.importsStdString,
    refParamSlot = ctx.refParamSlot,
    refParamElemType = ctx.refParamElemType,
    hoistedVarNames = ctx.hoistedVarNames,
    hoistedCellSlot = ctx.hoistedCellSlot,
    hoistedCellType = ctx.hoistedCellType,
    varGenericArgs = ctx.varGenericArgs,
    funcValRetTypes = ctx.funcValRetTypes,
    callSiteRetGenericArgs = ctx.callSiteRetGenericArgs,
    wireClassName = wireClassName,
    wireBindingTypes = wireBindingTypes,
    scopeExecSlots = ctx.scopeExecSlots,
    spawnResultTypes = ctx.spawnResultTypes,
    scopeBase = ctx.scopeBase,
    scopeUndo = ctx.scopeUndo,
    ctorExpectStack = ctx.ctorExpectStack,
    ctorExpectClassStack = ctx.ctorExpectClassStack,
    aliasTargets = ctx.aliasTargets,
    varGenericArgsUndo = ctx.varGenericArgsUndo,
    typeParams = ctx.typeParams
  )
}

// Create a FuncCtx for lowering a generator body (runBody instance method).
// Slot 0 = `this` (reserved); params start at slot 1.
func makeFuncCtxForGenerator(
  pkgName: in String,
  genClass: in String,
  genElemTy: in JvmType,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
): FuncCtx {
  val slots: Map[String, Int] = newMap()
  val types: Map[String, JvmType] = newMap()
  val slotTicker: List[Int] = newList()
  slotTicker.add(0)  // reserve slot 0 for `this`
  val labelTicker: List[Int] = newList()
  val loopBreak: List[String] = newList()
  val loopCont: List[String] = newList()
  val deferStack: List[DeferEntryJvm] = newList()
  val loopDeferDepth: List[Int] = newList()
  val deferRanSlots: List[Int] = newList()
  FuncCtx(
    pkgName = pkgName,
    className = genClass,
    slots = slots,
    types = types,
    slotTicker = slotTicker,
    labelTicker = labelTicker,
    loopBreak = loopBreak,
    loopCont = loopCont,
    genClass = Some(value = genClass),
    genElemTy = genElemTy,
    funcSigs = funcSigs,
    caseFields = caseFields,
    ctors = ctors,
    externTypes = externTypes,
    autoFfi = autoFfi,
    retTy = JVoid,
    deferStack = deferStack,
    loopDeferDepth = loopDeferDepth,
    loopLabelIndex = newMap(),
    deferRanSlots = deferRanSlots,
    selfClass = None,
    bareSelfFields = true,
    bindingPattern = false,
    moduleVals = moduleVals,
    configFieldTypes = configFieldTypes,
    opaqueTypes = opaqueTypes,
    closureAcc = closureAcc,
    usedRuntimeHelpers = usedRuntimeHelpers,
    importsStdString = importsStdString,
    refParamSlot = newMap(),
    refParamElemType = newMap(),
    hoistedVarNames = newList(),
    hoistedCellSlot = newMap(),
    hoistedCellType = newMap(),
    varGenericArgs = newMap(),
    funcValRetTypes = newMap(),
    callSiteRetGenericArgs = newMap(),
    wireClassName = "",
    wireBindingTypes = newMap(),
    scopeExecSlots = newList(),
    spawnResultTypes = newMap(),
    scopeBase = 0,
    scopeUndo = newList(),
    ctorExpectStack = newList(),
    ctorExpectClassStack = newList(),
    // #6393: a generator body has no reachable file-scoped alias table at
    // this call site — out of scope for now (see `FuncCtx.aliasTargets`).
    aliasTargets = newMap(),
    varGenericArgsUndo = newList(),
    typeParams = newList()
  )
}

// Create a FuncCtx for a protected-type entry / helper instance method.
// Slot 0 is reserved for `this`; `selfClass = Some(className)` so bare field
// references resolve to `getfield`/`putfield` on the receiver.
func makeFuncCtxInstance(
  pkgName: in String,
  className: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  retTy: in JvmType,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  // #7695: the enclosing generic type's own type-parameter names, threaded
  // through to `FuncCtx.typeParams` — see that field's doc comment. Empty
  // (`newList()`) for a non-generic-method call site.
  typeParams: in List[String],
): FuncCtx {
  val slots: Map[String, Int] = newMap()
  val types: Map[String, JvmType] = newMap()
  val slotTicker: List[Int] = newList()
  slotTicker.add(0)  // reserve slot 0 for `this`
  val labelTicker: List[Int] = newList()
  val loopBreak: List[String] = newList()
  val loopCont: List[String] = newList()
  val deferStack: List[DeferEntryJvm] = newList()
  val loopDeferDepth: List[Int] = newList()
  val deferRanSlots: List[Int] = newList()
  FuncCtx(
    pkgName = pkgName,
    className = className,
    slots = slots,
    types = types,
    slotTicker = slotTicker,
    labelTicker = labelTicker,
    loopBreak = loopBreak,
    loopCont = loopCont,
    genClass = None,
    genElemTy = JVoid,
    funcSigs = funcSigs,
    caseFields = caseFields,
    ctors = ctors,
    externTypes = externTypes,
    autoFfi = autoFfi,
    retTy = retTy,
    deferStack = deferStack,
    loopDeferDepth = loopDeferDepth,
    loopLabelIndex = newMap(),
    deferRanSlots = deferRanSlots,
    selfClass = Some(value = className),
    bareSelfFields = true,
    bindingPattern = false,
    moduleVals = moduleVals,
    configFieldTypes = configFieldTypes,
    opaqueTypes = opaqueTypes,
    closureAcc = closureAcc,
    usedRuntimeHelpers = usedRuntimeHelpers,
    importsStdString = importsStdString,
    refParamSlot = newMap(),
    refParamElemType = newMap(),
    hoistedVarNames = newList(),
    hoistedCellSlot = newMap(),
    hoistedCellType = newMap(),
    varGenericArgs = newMap(),
    funcValRetTypes = newMap(),
    callSiteRetGenericArgs = newMap(),
    wireClassName = "",
    wireBindingTypes = newMap(),
    scopeExecSlots = newList(),
    spawnResultTypes = newMap(),
    scopeBase = 0,
    scopeUndo = newList(),
    ctorExpectStack = newList(),
    ctorExpectClassStack = newList(),
    // #6393: an instance-method body (protected-type entry / record method /
    // impl method) has no reachable file-scoped alias table at this call
    // site — out of scope for now (see `FuncCtx.aliasTargets`).
    aliasTargets = newMap(),
    varGenericArgsUndo = newList(),
    typeParams = typeParams
  )
}

// Emit a return, boxing a primitive array (`JArray(primitiveElem)`) into a
// `java.lang.Object[]` of the matching boxed wrapper type when the declared
// return type is the erased Lyric slice representation (`JArray(JRef
// Object)`).  This is the return-side counterpart of `emitFfiCoerce`'s
// generalized `[Ljava/lang/Object; -> primitive[]` arg coercion: it lets a
// `_kernel_jvm` host declare `slice[T]` while internally producing a raw JDK
// primitive array (e.g. a `MessageDigest.digest` `byte[]`, or an `int[]` /
// `double[]` / etc. from any other JDK API), so the value crossing the
// function boundary actually matches the method's `[Ljava/lang/Object;`
// descriptor.
func emitReturnArrayCoerced(ctx: in FuncCtx, insns: in List[LInsn], tailTy: in JvmType, retTy: in JvmType): Unit {
  // A `Unit` function whose tail still produced the unit value (`func f():
  // Unit = x` for a `Unit` parameter): nothing observes it, so drop it before
  // the void return.
  if retTy == JVoid and tailTy != JVoid {
    discardValue(insns, tailTy)
    emitReturn(insns, retTy)
    return ()
  }
  coerceValueTo(ctx, insns, tailTy, retTy)
  emitReturn(insns, retTy)
}

// Ctx-aware value coercion for binding sites: the coercion half of
// `emitReturnArrayCoerced`, split out so the explicit `return` statement path
// (`SReturn` in `05_stmts.l`) applies the same primitive-array boxing this
// function does for an implicit tail-expression return, instead of skipping
// it: only the tail-position path applied this coercion, so `return
// someIntArray` on a `slice[Int]` function crashed at runtime while an
// equivalent tail expression worked.  Constructor arguments and annotated
// local bindings route through here too (#5572): a raw JDK primitive array
// (`s.getBytes()` → `[B`) flowing into a declared `slice[T]` field or local
// (`[Ljava/lang/Object;`) previously kept its primitive representation while
// the slot/field descriptor claimed the erased shape — a VerifyError at class
// load (plain form: "Bad type on operand stack" at the ctor invokespecial;
// inside a try/catch: "Stack map does not match the one at exception
// handler").  NOTE: `emitBoxPrimitiveArray` emits a back-branching loop, and
// the StackMapTable generator assumes an empty operand stack at branch
// targets — call this only where the value being coerced is the only thing
// on the operand stack (statement-position bindings, or the
// args-stashed-to-locals constructor/call patterns).
func coerceValueTo(ctx: in FuncCtx, insns: in List[LInsn], tailTy: in JvmType, retTy: in JvmType): Unit {
  if isPrimitiveArrayToObjectArray(tailTy, retTy) {
    match tailTy {
      case JArray(elemTy) -> emitBoxPrimitiveArray(ctx, insns, elemTy)
      case _ -> ()
    }
  } else {
    // Numeric / reference coercion so the tail value matches the declared
    // return descriptor (e.g. a plain `1.5` Double tail in a `: Float`
    // function narrows with d2f before `freturn`).  Ctx-aware so an
    // extern-interface impl's narrowed slice[ExternType] return/binding
    // (#7004) gets the same ArrayList/Object[] -> real-array narrowing the
    // tail-position path in `lowerInstanceMethodBody` already applies via
    // `coerceArgToCtx` directly — an explicit `return` (routed here via
    // `SReturn`) previously fell through to the ctx-less `coerceArgTo` and
    // reproduced the same VerifyError this file's D-progress-886/887/888
    // fixed for the implicit-tail case.
    coerceArgToCtx(ctx, insns, tailTy, retTy)
  }
}

// As `coerceValueTo`, but for `putfield` shapes where a receiver is already
// on the operand stack beneath the value.  `emitBoxPrimitiveArray`
// back-branches and the StackMapTable generator types every branch-target
// frame with an EMPTY operand stack, so the stacked receiver must be
// spilled to a local around the boxing loop and restored after (#5609
// item 2 — a `[B` assigned into a `slice[Byte]`-typed field either kept
// its primitive representation (putfield VerifyError "Bad type on operand
// stack") or, boxed in place, tripped the empty-stack frame invariant).
// The single-instruction coercions keep the direct `coerceArgTo` path.
func coerceValueToUnderReceiver(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  recvTy: in JvmType,
  vTy: in JvmType,
  fty: in JvmType,
): Unit {
  if isPrimitiveArrayToObjectArray(vTy, fty) {
    val vSlot = allocSlot(ctx, "__pfv_" + freshLabel(ctx), vTy)
    emitStore(insns, vSlot, vTy)
    val rSlot = allocSlot(ctx, "__pfr_" + freshLabel(ctx), recvTy)
    emitStore(insns, rSlot, recvTy)
    emitLoad(insns, vSlot, vTy)
    coerceValueTo(ctx, insns, vTy, fty)
    val bSlot = allocSlot(ctx, "__pfb_" + freshLabel(ctx), fty)
    emitStore(insns, bSlot, fty)
    emitLoad(insns, rSlot, recvTy)
    emitLoad(insns, bSlot, fty)
  } else {
    coerceArgTo(insns, vTy, fty)
  }
}

// True when `fromTy` is a JVM primitive array (`boolean[]`/`char[]`/
// `float[]`/`double[]`/`byte[]`/`short[]`/`int[]`/`long[]`) and `toTy` is the
// erased Lyric slice representation `java.lang.Object[]` (`JArray(JRef
// ...)`).
func isPrimitiveArrayToObjectArray(fromTy: in JvmType, toTy: in JvmType): Bool {
  match fromTy {
    case JArray(fe) -> {
      if isJvmPrimitiveElemType(fe) {
        match toTy {
          case JArray(te) -> {
            match te {
              case JRef(_) -> true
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

// Replace a primitive array on top of the operand stack with a freshly built
// `java.lang.Object[]` of the boxed wrapper type matching `elemTy` (the
// erased Lyric `slice[T]` representation).  The inverse of `emitFfiCoerce`'s
// generalized `[Ljava/lang/Object; -> primitive[]` arg coercion.  Generated
// bytecode mirrors the element-copy loop documented there.
func emitBoxPrimitiveArray(ctx: in FuncCtx, insns: in List[LInsn], elemTy: in JvmType): Unit {
  val srcSlot = allocSlot(ctx, "__box_arr_src_" + freshLabel(ctx), JArray(elem = elemTy))
  val dstSlot = allocSlot(ctx, "__box_arr_dst_" + freshLabel(ctx), JArray(elem = JRef(className = "java/lang/Object")))
  val idxSlot = allocSlot(ctx, "__box_arr_idx_" + freshLabel(ctx), JInt)
  val lenSlot = allocSlot(ctx, "__box_arr_len_" + freshLabel(ctx), JInt)
  val loopL = freshLabel(ctx)
  val endL = freshLabel(ctx)
  // `LAstoreAs` carries the array descriptor so the StackMapTable types the
  // slot as the primitive array / `[Ljava/lang/Object;` rather than the
  // plain-Object default — a primitive `Txaload` / `aastore` on an
  // Object-typed local is a VerifyError.
  insns.add(LAstoreAs(slot = srcSlot, className = jvmTypeToDescStr(JArray(elem = elemTy))))
  insns.add(LAload(slot = srcSlot))
  insns.add(LArraylength)
  // The destination is `Object[]` populated with boxed wrapper instances —
  // `new <Wrapper>[len]`, NOT `newarray <primitive>` (that would allocate
  // another primitive array, the wrong direction for this function).
  insns.add(LAnewarray(className = wrapperClassNameFor(elemTy)))
  insns.add(LAstoreAs(slot = dstSlot, className = "[Ljava/lang/Object;"))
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
  insns.add(primitiveArrayLoadInsn(elemTy))
  boxIfNeeded(insns, elemTy)
  insns.add(LAastore)
  insns.add(LIinc(slot = idxSlot, delta = 1))
  insns.add(LGoto(label = loopL))
  insns.add(LLabel(name = endL))
  insns.add(LAload(slot = dstSlot))
}

// ─────────────────────────────────────────────────────────────────────────────
// §6b. `out` / `inout` parameter prologue + descriptor (#1763).
// ─────────────────────────────────────────────────────────────────────────────
// True when any of `params` declares an `out`/`inout` mode.
func anyHolderParam(params: in List[Param]): Bool {
  var i = 0
  while i < params.count {
    if isHolderMode(params[i].mode) {
      return true
    }
    i = i + 1
  }
  false
}

// Build the JVM descriptor parameter types for a function/method, honouring
// `out`/`inout` modes: such a parameter, whose place has type T, is declared
// as the place reference `Lyric$Ref$<K>` (`holderParamType`, D183), while
// `in` parameters keep their value type.  `erase` selects the erasing type
// mapper.  Index-aligned with `params`.
pub func holderAwareParamTypes(
  params: in List[Param],
  pkgName: in String,
  erase: in Bool,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): List[JvmType] {
  val acc: List[JvmType] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    // Resolve through `externTypes` on both arms (an earlier fix covered the
    // return-type side of this gap but left params on the `erase` arm calling
    // the plain `typeExprToJvmErased`, silently ignoring the `externTypes`
    // argument this function already takes — an extern-typed impl-method
    // param resolved to the in-package `<pkg>/<Name>` guess instead of the
    // real JVM class).
    val elemTy = unitStorageType(
      if erase {
        typeExprToJvmErasedExtern(p.ty, pkgName, typeParams, externTypes)
      } else {
        typeExprToJvmExtern(p.ty, pkgName, externTypes)
      }
    )
    if isHolderMode(p.mode) {
      acc.add(holderParamType(elemTy))
    } else {
      acc.add(elemTy)
    }
    i = i + 1
  }
  acc
}

// The `JvmFuncSig.refElems` of a function/method: for each `out`/`inout`
// parameter the JVM type of its place, `JVoid` for an `in` parameter.
// Index-aligned with `params` and with `holderAwareParamTypes`.
pub func holderAwareRefElems(
  params: in List[Param],
  pkgName: in String,
  erase: in Bool,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): List[JvmType] {
  val acc: List[JvmType] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    if isHolderMode(p.mode) {
      if erase {
        acc.add(typeExprToJvmErasedExtern(p.ty, pkgName, typeParams, externTypes))
      } else {
        acc.add(typeExprToJvmExtern(p.ty, pkgName, externTypes))
      }
    } else {
      acc.add(JVoid)
    }
    i = i + 1
  }
  acc
}

// #6393: rebuild `params` with each param's declared type resolved through a
// function-type alias (`h: in Handler` -> `h: in (Int) -> Int`) — see
// `Lyric.BareFuncRef.resolveFuncTypeAliasOrSelf`.  A no-op copy for every
// param whose type is not (through an alias chain) function-shaped.
func resolveParamsFuncAlias(aliasTargets: in Map[String, TypeExpr], params: in List[Param]): List[Param] {
  val resolved: List[Param] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    resolved.add(
      Param(
        mode = p.mode,
        modeExplicit = p.modeExplicit,
        name = p.name,
        ty = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, p.ty),
        dflt = p.dflt,
        annotations = p.annotations,
        span = p.span
      )
    )
    i = i + 1
  }
  resolved
}

// A by-reference parameter typed as a constructible generic record (`c: inout Cell[String]`) is read from its place
// as the erased `Object`, so a field access through it named `java/lang/Object` (#9466).  Narrow the value to the
// record's class and rebind the name to a fresh slot of it, carrying the reference bookkeeping, as
// `emitSelfParamChecksJvm` does for `Self` and pass 3 does for an `in` parameter (#6691).
func narrowHolderRecordParam(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  p: in Param,
  valueSlot: in Int,
  refSlot: in Int,
  elemTy: in JvmType,
): Unit {
  match recordParamClassOf(p.ty, ctx) {
    case Some(cls) -> {
      val narrowedTy = JRef(className = cls)
      insns.add(LAload(slot = valueSlot))
      insns.add(LCheckcast(className = cls))
      val narrowed = allocSlot(ctx, p.name, narrowedTy)
      emitStore(insns, narrowed, narrowedTy)
      ctx.refParamSlot.add(narrowed, refSlot)
      ctx.refParamElemType.add(narrowed, elemTy)
    }
    case None -> ()
  }
}

// Allocate JVM local slots for a static (free) function's parameters, set up
// `out`/`inout` parameter bindings, and emit the entry-prologue read of each
// (#1763, D183).  Parameter slots are allocated first, in declaration order,
// so they line up with the JVM calling convention; then a fresh value slot is
// allocated for each `out`/`inout` parameter and the place its reference
// refers to is read into it.  The parameter name resolves to the value slot;
// `emitLoadLocalReadThrough` re-reads the place at each use and
// `emitStoreLocalWriteThrough` writes it.
pub func setupStaticParamSlotsAndHolders(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  params: in List[Param],
  pkgName: in String,
  externTypes: in Map[String, String],
): Unit {
  // Pass 1: allocate the ABI slot for every parameter, in order.  An
  // `out`/`inout` parameter's ABI slot holds the incoming place reference; it
  // is bound under a hidden name so the visible parameter name can later map
  // to the value slot.  `rawSlots`/`rawTypes`/`narrowCls` (#6691) are index-aligned with
  // `params`, carrying enough for pass 3 (below) to run strictly AFTER every
  // parameter's real ABI slot is allocated — slots 0..paramCount-1 must stay
  // contiguous and gap-free, matching the JVM calling convention, so nothing
  // may allocate a slot in between two params' own ABI slots.
  val holderIdx: List[Int] = newList()
  val holderSlots: List[Int] = newList()
  val holderElems: List[JvmType] = newList()
  val rawSlots: List[Int] = newList()
  val rawTypes: List[JvmType] = newList()
  val narrowCls: List[Option[String]] = newList()
  var pi = 0
  while pi < params.count {
    val p = params[pi]
    val elemTy = unitStorageType(typeExprToJvmExtern(p.ty, pkgName, externTypes))
    if isHolderMode(p.mode) {
      val hs = allocSlot(ctx, "__ref$" + p.name, holderParamType(elemTy))
      holderIdx.add(pi)
      holderSlots.add(hs)
      holderElems.add(elemTy)
      rawSlots.add(-1)
      rawTypes.add(elemTy)
      narrowCls.add(None)
    } else {
      val slot = allocSlot(ctx, p.name, elemTy)
      rawSlots.add(slot)
      rawTypes.add(elemTy)
      narrowCls.add(recordParamClassOf(p.ty, ctx))
      recordAnnotatedFuncValRetType(ctx, p.name, Some(value = p.ty))
    }
    pi = pi + 1
  }
  // Pass 2: read each referenced place into a fresh value slot bound to the
  // parameter name, and record the reference binding so reads and writes go
  // through it.  The instructions are appended to `insns` (the body list,
  // still empty at this point) so they run first.
  var hi = 0
  while hi < holderIdx.count {
    val name = params[holderIdx[hi]].name
    val elemTy = holderElems[hi]
    val hs = holderSlots[hi]
    val valueSlot = allocSlot(ctx, name, elemTy)
    ctx.refParamSlot.add(valueSlot, hs)
    ctx.refParamElemType.add(valueSlot, elemTy)
    insns.add(LAload(slot = hs))
    emitRefGet(ctx, insns, elemTy)
    emitStore(insns, valueSlot, elemTy)
    narrowHolderRecordParam(ctx, insns, params[holderIdx[hi]], valueSlot, hs, elemTy)
    hi = hi + 1
  }
  // Pass 3 (#6691): for every plain `in`-mode parameter whose declared type
  // names a constructible generic record (`recordParamClassOf`, backed by
  // `ctx.ctors` — `b: in Box[Int]`), rebind its name to a FRESH local slot
  // holding the value narrowed via `checkcast` — mirrors the "narrow at
  // the bind site" idiom
  // `narrowStaticCallResult` (#6399) already uses for a return value bound
  // to a local, extended here to a parameter's own entry binding.  Emitted
  // strictly after passes 1/2 so the fresh slot's index is >= every ABI
  // param/holder slot: its class is then tracked via the ordinary
  // `LAstoreAs`-driven `storeTypes` path (`Jvm.Lowering.lowerFuncImpl`)
  // rather than the method's real (still-erased, ABI-matching) parameter
  // descriptor — robust across branches, unlike narrowing the SAME ABI slot
  // in place would be (the descriptor's own frame type wins at every
  // StackMapTable branch-target frame, since `frameLocals` for a param slot
  // index always comes from `f.params`, never from a store instruction).
  var npi = 0
  while npi < params.count {
    match narrowCls[npi] {
      case Some(cls) -> {
        emitLoad(insns, rawSlots[npi], rawTypes[npi])
        insns.add(LCheckcast(className = cls))
        val freshSlot = allocSlot(ctx, params[npi].name, JRef(className = cls))
        emitStore(insns, freshSlot, JRef(className = cls))
      }
      case None -> ()
    }
    npi = npi + 1
  }
}

// Allocate JVM local slots for an instance method's parameters (slot 0 = `this`
// is already reserved), set up `out`/`inout` parameter bindings, and emit the
// entry-prologue read of each (#1763, D183).  Identical in structure
// to `setupStaticParamSlotsAndHolders` but uses `typeExprToJvmErasedExtern` with
// the caller-supplied `typeParams` list so generic record methods erase type
// variables to `Object`, matching the descriptor emitted for the method.  For
// non-generic methods pass `newList()` for `typeParams`.  Resolves through
// `externTypes` so a parameter typed with an imported extern type OR another
// package's record/interface (seeded as a dotted FQN by
// `collectFileDeclaredTypeFqns`) registers its slot under the real JVM class —
// the plain `typeExprToJvmErased` this used before fell to the declaring file's
// in-package `<pkg>/<Name>` guess, so `req.body` on a `Web.Request`-typed impl
// param panicked with "receiver of type 'Web/JvmServerSmoke/Request' has no
// known field or member" in a bundled multi-package compile (#5610); the slot
// type and the `holderAwareParamTypes` descriptor now stay in lockstep.
pub func setupInstanceParamSlotsAndHolders(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  params: in List[Param],
  pkgName: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): Unit {
  val holderIdx: List[Int] = newList()
  val holderSlots: List[Int] = newList()
  val holderElems: List[JvmType] = newList()
  // #6691: see `setupStaticParamSlotsAndHolders`'s matching pass 3 — same
  // index-aligned bookkeeping so the narrow-and-rebind prologue runs strictly
  // after every parameter's real ABI slot is allocated.
  val rawSlots: List[Int] = newList()
  val rawTypes: List[JvmType] = newList()
  val narrowCls: List[Option[String]] = newList()
  var pi = 0
  while pi < params.count {
    val p = params[pi]
    val elemTy = unitStorageType(typeExprToJvmErasedExtern(p.ty, pkgName, typeParams, externTypes))
    if isHolderMode(p.mode) {
      val hs = allocSlot(ctx, "__ref$" + p.name, holderParamType(elemTy))
      holderIdx.add(pi)
      holderSlots.add(hs)
      holderElems.add(elemTy)
      rawSlots.add(-1)
      rawTypes.add(elemTy)
      narrowCls.add(None)
    } else {
      val slot = allocSlot(ctx, p.name, elemTy)
      rawSlots.add(slot)
      rawTypes.add(elemTy)
      narrowCls.add(recordParamClassOf(p.ty, ctx))
      recordAnnotatedFuncValRetType(ctx, p.name, Some(value = p.ty))
    }
    pi = pi + 1
  }
  var hi = 0
  while hi < holderIdx.count {
    val name = params[holderIdx[hi]].name
    val elemTy = holderElems[hi]
    val hs = holderSlots[hi]
    val valueSlot = allocSlot(ctx, name, elemTy)
    ctx.refParamSlot.add(valueSlot, hs)
    ctx.refParamElemType.add(valueSlot, elemTy)
    insns.add(LAload(slot = hs))
    emitRefGet(ctx, insns, elemTy)
    emitStore(insns, valueSlot, elemTy)
    narrowHolderRecordParam(ctx, insns, params[holderIdx[hi]], valueSlot, hs, elemTy)
    hi = hi + 1
  }
  // #6691: see `setupStaticParamSlotsAndHolders`'s matching pass 3 — a
  // generic-record-typed `in` parameter on an instance method/impl gets the
  // identical narrow-and-rebind treatment as a free function's.
  var npi = 0
  while npi < params.count {
    match narrowCls[npi] {
      case Some(cls) -> {
        emitLoad(insns, rawSlots[npi], rawTypes[npi])
        insns.add(LCheckcast(className = cls))
        val freshSlot = allocSlot(ctx, params[npi].name, JRef(className = cls))
        emitStore(insns, freshSlot, JRef(className = cls))
      }
      case None -> ()
    }
    npi = npi + 1
  }
  // Record each parameter's declared slice/List element type so an indexed
  // element read narrows to its concrete class (docs/59 §4.3 #5439 class);
  // the receiver type's own generic params are filtered — they erase to Object.
  var rdi = 0
  while rdi < params.count {
    recordDeclaredElemType(ctx, params[rdi].name, params[rdi].ty, typeParams)
    // #5956: see `lowerFunc`'s matching call — an instance method's own
    // generic-instantiation-typed parameter needs the same registration.
    // #6660: `typeParams` (this method's own generic-parameter names) is
    // threaded through so `recordParamGenericArgs` can bail on an arg that
    // names an unresolved type parameter instead of guessing a phantom class.
    recordParamGenericArgs(ctx, params[rdi].name, params[rdi].ty, typeParams)
    rdi = rdi + 1
  }
}

// Shared by-reference closure capture pre-pass entry point (#7690) — the JVM
// analog of MSIL's `runClosureCapturePrePassMsil`.  Every codegen path that
// builds a `FuncCtx` for a body containing statements must run this before
// lowering the body: it walks `body` for every name referenced inside a
// nested lambda and adds it to `ctx.hoistedVarNames`, which affects only a
// `var` declaration — so the mutable locals a closure in this body actually
// captures are hoisted to a heap cell (`emitCellLoadJvm`
// / `emitCellAssignJvm`) rather than a plain local slot so the closure and
// the enclosing scope share one mutable location.  Before this was
// centralised, `lowerFuncScoped` (top-level functions and lifted lambdas)
// ran an inline copy of this pre-pass while `lowerRecordMethod`,
// `lowerImplMethod`, and `lowerProtectedMethod` (all built via
// `makeFuncCtxInstance`, whose `hoistedVarNames` starts and stayed empty)
// never did — a closure in a record/impl method or a protected-type entry
// that mutated a captured `var` silently wrote to the method's own local
// slot instead of the shared cell, a wrong-value miscompile with no
// diagnostic (unlike MSIL, which panics on the same gap via its
// `hoistedVarNames`-miss invariant check).
func runClosureCapturePrePassJvm(ctx: in FuncCtx, body: in Option[FunctionBody]): Unit {
  val inLambdaNames: List[String] = newList()
  match body {
    case Some(b) -> match b {
      case FBBlock(blk) -> collectInLambdaNamesBlock(blk, inLambdaNames)
      case FBExpr(e) -> collectInLambdaNamesExpr(e, inLambdaNames)
    }
    case None -> ()
  }
  var i = 0
  while i < inLambdaNames.count {
    val nm = inLambdaNames[i]
    if not nameInList(ctx.hoistedVarNames, nm) {
      ctx.hoistedVarNames.add(nm)
    }
    i = i + 1
  }
}

// Index every function and method with an `out`/`inout` parameter under
// `~byref~<name>` in `funcSigs`, by its bare name (the part of the registry
// key after any package, type or `#` qualifier, and without an `@<arity>`
// suffix) and, for a dot-named function, by its member name too.  Run once
// per package before any function is lowered; `collectByRefArgNamesExpr`
// consults it.  `~`-prefixed keys are the registry's meta entries, never a
// callable name.
func indexByRefCallees(funcSigs: in Map[String, JvmFuncSig]): Unit {
  val keys = mapKeys(funcSigs)
  var ki = 0
  while ki < keys.count {
    val k = keys[ki]
    if not k.startsWith("~") {
      match mapGet(funcSigs, k) {
        case Some(sig) -> {
          if anyHolderMode(sig.paramModes) {
            val bare = bareCalleeName(k)
            addByRefCallee(funcSigs, bare, sig)
            var dot = 0 - 1
            var di = 0
            while di < bare.length {
              if bare[di] == '.' {
                dot = di
              }
              di = di + 1
            }
            if dot >= 0 {
              addByRefCallee(funcSigs, bare.substring(dot + 1, bare.length - dot - 1), sig)
            }
          }
        }
        case None -> ()
      }
    }
    ki = ki + 1
  }
}

func addByRefCallee(funcSigs: in Map[String, JvmFuncSig], name: in String, sig: in JvmFuncSig): Unit {
  val key = "~byref~" + name
  if not funcSigs.containsKey(key) {
    funcSigs.add(key, sig)
  }
}

// The name a registry key registers a callable under, without the key's
// package/type qualifier (`a/b/f`, `Cls#m`, `pkg::f`) or arity (`f@2`).
func bareCalleeName(key: in String): String {
  var stop = key.length
  var start = 0
  var i = 0
  while i < stop {
    val c = key[i]
    if c == '@' {
      stop = i
    } else if c == '/' or c == '#' or c == ':' {
      start = i + 1
    }
    i = i + 1
  }
  key.substring(start, stop - start)
}

// True when some registered function or method named `name` has an
// `out`/`inout` parameter (`indexByRefCallees`).
func isByRefCalleeName(ctx: in FuncCtx, name: in String): Bool {
  ctx.funcSigs.containsKey("~byref~" + name)
}

// The bare name an argument expression names, when it is a single-segment
// path.
func bareArgName(e: in Expr): String {
  match e.kind {
    case EPath(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }
    case EParen(inner) -> bareArgName(inner)
    case _ -> ""
  }
}

func addBareArgName(acc: in List[String], e: in Expr): Unit {
  val nm = bareArgName(e)
  if nm.length > 0 {
    addNameOnceJvm(acc, nm)
  }
}

// D183: a `var` passed to an `out`/`inout` parameter is hoisted to a heap
// cell, so the callee's place reference (`emitPlaceRef`) refers to the
// local's one location — the place the caller, the callee and any closure
// read and write while the call runs.  Every block, in every context that
// lowers one (a function or lambda body, a module `val` initialiser, a field
// default or default argument lowered at its use, a wire binding), runs this
// on entry over its own statements, before any of them is lowered, so each
// `var` it declares is known to be passed by reference before its slot is
// chosen; a block nested inside runs it again for its own.  Which calls pass
// by reference is decided by callee name alone (`~byref~<name>`,
// `indexByRefCallees`), before any call is resolved, so a local passed to a
// same-named by-value function is hoisted too; that costs only the cell.
// `hoistedVarNames` only ever affects a `var` declaration.
pub func noteByRefLocals(ctx: in FuncCtx, stmts: in List[Statement], start: in Int): Unit {
  val names: List[String] = newList()
  var i = start
  while i < stmts.count {
    collectByRefArgNamesStmt(ctx, stmts[i], names)
    i = i + 1
  }
  var ni = 0
  while ni < names.count {
    if not nameInList(ctx.hoistedVarNames, names[ni]) {
      ctx.hoistedVarNames.add(names[ni])
    }
    ni = ni + 1
  }
}

// Collect into `acc` every bare name that a call to a by-reference callee
// (`isByRefCalleeName`) passes as an argument or as its receiver, in `e`.
// Every expression kind is listed, so a new one cannot be skipped silently.
// A lambda body is not entered: a local of the enclosing function it names
// is captured, and so already hoisted, and its own blocks run
// `noteByRefLocals` when they are lowered.
func collectByRefArgNamesExpr(ctx: in FuncCtx, e: in Expr, acc: in List[String]): Unit {
  match e.kind {
    case ECall(fn, args) -> {
      val calleeName = byRefCalleeNameOf(fn)
      val byRef = calleeName.length > 0 and isByRefCalleeName(ctx, calleeName)
      if byRef {
        match fn.kind {
          case EMember(recv, _) -> addBareArgName(acc, recv)
          case _ -> ()
        }
      }
      collectByRefArgNamesExpr(ctx, fn, acc)
      var ai = 0
      while ai < args.count {
        val ae = match args[ai] { case CAPositional(ex) -> ex; case CANamed(_, ex, _) -> ex }
        if byRef {
          addBareArgName(acc, ae)
        }
        collectByRefArgNamesExpr(ctx, ae, acc)
        ai = ai + 1
      }
    }
    case EIf(cond, thenBranch, elseBranch, _) -> {
      collectByRefArgNamesExpr(ctx, cond, acc)
      collectByRefArgNamesEob(ctx, thenBranch, acc)
      match elseBranch {
        case Some(eb) -> collectByRefArgNamesEob(ctx, eb, acc)
        case None -> ()
      }
    }
    case EMatch(scr, arms) -> {
      collectByRefArgNamesExpr(ctx, scr, acc)
      var ai = 0
      while ai < arms.count {
        match arms[ai].guard {
          case Some(g) -> collectByRefArgNamesExpr(ctx, g, acc)
          case None -> ()
        }
        collectByRefArgNamesEob(ctx, arms[ai].body, acc)
        ai = ai + 1
      }
    }
    case EBlock(blk) -> collectByRefArgNamesBlock(ctx, blk, acc)
    case EUnsafe(blk) -> collectByRefArgNamesBlock(ctx, blk, acc)
    case EBinop(_, lhs, rhs) -> {
      collectByRefArgNamesExpr(ctx, lhs, acc)
      collectByRefArgNamesExpr(ctx, rhs, acc)
    }
    case EPrefix(_, operand) -> collectByRefArgNamesExpr(ctx, operand, acc)
    case EParen(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case EMember(recv, _) -> collectByRefArgNamesExpr(ctx, recv, acc)
    case EList(exprs) -> collectByRefArgNamesList(ctx, exprs, acc)
    case ETuple(exprs) -> collectByRefArgNamesList(ctx, exprs, acc)
    case EIndex(recv, indices) -> {
      collectByRefArgNamesExpr(ctx, recv, acc)
      collectByRefArgNamesList(ctx, indices, acc)
    }
    case EAwait(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case EYield(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case ESpawn(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case ETry(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case EOld(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case EPropagate(inner) -> collectByRefArgNamesExpr(ctx, inner, acc)
    case EForall(_, whereExpr, body, _) -> {
      match whereExpr {
        case Some(w) -> collectByRefArgNamesExpr(ctx, w, acc)
        case None -> ()
      }
      collectByRefArgNamesExpr(ctx, body, acc)
    }
    case EExists(_, whereExpr, body, _) -> {
      match whereExpr {
        case Some(w) -> collectByRefArgNamesExpr(ctx, w, acc)
        case None -> ()
      }
      collectByRefArgNamesExpr(ctx, body, acc)
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          collectByRefArgNamesExpr(ctx, lo, acc)
          collectByRefArgNamesExpr(ctx, hi, acc)
        }
        case RBHalfOpen(lo, hi, _) -> {
          collectByRefArgNamesExpr(ctx, lo, acc)
          collectByRefArgNamesExpr(ctx, hi, acc)
        }
        case RBLowerOpen(hi) -> collectByRefArgNamesExpr(ctx, hi, acc)
        case RBUpperOpen(lo) -> collectByRefArgNamesExpr(ctx, lo, acc)
      }
    }
    case EAssign(target, _, v) -> {
      collectByRefArgNamesExpr(ctx, target, acc)
      collectByRefArgNamesExpr(ctx, v, acc)
    }
    case EInterpolated(segs) -> {
      var si = 0
      while si < segs.count {
        match segs[si] {
          case ISExpr(ex) -> collectByRefArgNamesExpr(ctx, ex, acc)
          case ISText(_, _) -> ()
        }
        si = si + 1
      }
    }
    case ETypeApp(fn, _) -> collectByRefArgNamesExpr(ctx, fn, acc)
    case ELambda(_, _) -> ()
    case ELiteral(_) -> ()
    case EPath(_) -> ()
    case ESelf -> ()
    case EResult -> ()
    case EError -> ()
  }
}

// The name a call's callee expression calls, as `indexByRefCallees` indexes
// it: a path's last segment, a method's name, or either under a type
// application; "" for anything else, which cannot name a declared function.
func byRefCalleeNameOf(fn: in Expr): String {
  match fn.kind {
    case EPath(p) -> if p.segments.count > 0 { p.segments[p.segments.count - 1] } else { "" }
    case EMember(_, m) -> m
    case ETypeApp(inner, _) -> byRefCalleeNameOf(inner)
    case EParen(inner) -> byRefCalleeNameOf(inner)
    case _ -> ""
  }
}

func collectByRefArgNamesList(ctx: in FuncCtx, es: in List[Expr], acc: in List[String]): Unit {
  var i = 0
  while i < es.count {
    collectByRefArgNamesExpr(ctx, es[i], acc)
    i = i + 1
  }
}

func collectByRefArgNamesEob(ctx: in FuncCtx, eob: in ExprOrBlock, acc: in List[String]): Unit {
  match eob {
    case EOBExpr(ex) -> collectByRefArgNamesExpr(ctx, ex, acc)
    case EOBBlock(blk) -> collectByRefArgNamesBlock(ctx, blk, acc)
  }
}

func collectByRefArgNamesBlock(ctx: in FuncCtx, b: in Block, acc: in List[String]): Unit {
  var i = 0
  while i < b.statements.count {
    collectByRefArgNamesStmt(ctx, b.statements[i], acc)
    i = i + 1
  }
}

// Every statement kind is listed, as in `collectByRefArgNamesExpr`.  A nested
// item declares its own functions, lowered with their own blocks.
func collectByRefArgNamesStmt(ctx: in FuncCtx, st: in Statement, acc: in List[String]): Unit {
  match st.kind {
    case SLocal(binding) -> {
      match binding {
        case LBVar(_, _, initOpt) -> {
          match initOpt {
            case Some(init) -> collectByRefArgNamesExpr(ctx, init, acc)
            case None -> ()
          }
        }
        case LBVal(_, _, init) -> collectByRefArgNamesExpr(ctx, init, acc)
        case LBLet(_, _, init) -> collectByRefArgNamesExpr(ctx, init, acc)
      }
    }
    case SAssign(target, _, value) -> {
      collectByRefArgNamesExpr(ctx, target, acc)
      collectByRefArgNamesExpr(ctx, value, acc)
    }
    case SReturn(valueOpt) -> {
      match valueOpt {
        case Some(v) -> collectByRefArgNamesExpr(ctx, v, acc)
        case None -> ()
      }
    }
    case SThrow(e) -> collectByRefArgNamesExpr(ctx, e, acc)
    case SExpr(e) -> collectByRefArgNamesExpr(ctx, e, acc)
    case SInvariant(e) -> collectByRefArgNamesExpr(ctx, e, acc)
    case SRule(lhs, rhs) -> {
      collectByRefArgNamesExpr(ctx, lhs, acc)
      collectByRefArgNamesExpr(ctx, rhs, acc)
    }
    case SWhile(_, cond, body) -> {
      collectByRefArgNamesExpr(ctx, cond, acc)
      collectByRefArgNamesBlock(ctx, body, acc)
    }
    case SLoop(_, body) -> collectByRefArgNamesBlock(ctx, body, acc)
    case SFor(_, _, iter, body) -> {
      collectByRefArgNamesExpr(ctx, iter, acc)
      collectByRefArgNamesBlock(ctx, body, acc)
    }
    case STry(body, catches, finally_) -> {
      collectByRefArgNamesBlock(ctx, body, acc)
      var ci = 0
      while ci < catches.count {
        collectByRefArgNamesBlock(ctx, catches[ci].body, acc)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> collectByRefArgNamesBlock(ctx, fb, acc)
        case None -> ()
      }
    }
    case SDefer(body) -> collectByRefArgNamesBlock(ctx, body, acc)
    case SScope(_, body) -> collectByRefArgNamesBlock(ctx, body, acc)
    case SBreak(_) -> ()
    case SContinue(_) -> ()
    case SItem(_) -> ()
  }
}

/// An absent host member, built where its type is known: a `None` written in the arm of a `match` over another `Option` is the
/// scrutinee's own value to the stage-0 emitter, which then fails the cast to this `Option` at run time (#9621).  The emitter
/// is fixed (D951), but this compiler is built in stage 1 by the last released compiler, so the workaround goes once a release
/// carrying D951 is the stage-0 seed (#9630).
func noHostMember(): Option[TirLower.TirHostMember] {
  None
}

/// A public field of the host class `fqn` as the JDK metadata gives it, looked up on the class and its superclasses.
func tirHostField(autoFfi: in AutoFfiCtx, fqn: in String, name: in String): Option[TirLower.TirHostField] {
  match loadClass(autoFfi, fqn) {
    case None -> None
    case Some(ci) -> match findHostField(autoFfi, ci, name) {
      case None -> None
      case Some(f) -> Some(
        value = TirLower.TirHostField(
          owner = ci.binaryName,
          ty = descStrToJvmType(f.descriptor),
          isStatic = f.isStatic
        )
      )
    }
  }
}

/// The TIR lowering's view of the package's callable functions (docs/70 phase 4b, D930): each function the package's
/// TIR declares, found in the code generator's signature registry under `<owner>/<name>`.
func tirEnvOfPackage(
  tir: in List[TirLower.TirUnitInput],
  pkgPath: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  opaqueTypes: in Map[String, Bool],
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  enumClasses: in Map[String, Bool],
  ifaceClasses: in Map[String, Bool],
  autoFfi: in AutoFfiCtx,
): TirLower.TirLowerEnv {
  if tir.count == 0 {
    return TirLower.emptyTirLowerEnv()
  }
  val lookups = TirLower.TirLookups(
    callee = { key: String ->
      match mapGet(funcSigs, key) {
        case Some(sig) -> Some(
          value = TirLower.TirCallee(
            owner = sig.owner,
            name = if sig.jvmMethodName != "" {
              sig.jvmMethodName
            } else {
              jvmDotMethodNameFromDeclName(lastSegOfRegistryKey(key))
            },
            params = sig.params,
            ret = sig.ret
          )
        )
        case None -> None
      }
    },
    method = { key: String ->
      match mapGet(funcSigs, key) {
        case Some(sig) -> Some(
          value = TirLower.TirCallee(
            owner = sig.owner,
            name = sig.jvmMethodName,
            params = sig.params,
            ret = sig.ret,
            isInstance = true,
            isInterface = sig.isIface
          )
        )
        case None -> None
      }
    },
    layout = { cls: String ->
      match mapGet(caseFields, cls) {
        case Some(fields) -> {
          val res: List[TirLower.TirField] = newList()
          for f in fields {
            res.add(TirLower.TirField(name = f.name, ty = f.ty))
          }
          Some(value = res)
        }
        case None -> None
      }
    },
    isOpaque = { cls: String -> opaqueTypes.containsKey(cls) },
    global = { name: String -> mapGet(moduleVals, name) },
    importedVal = { key: String ->
      match mapGet(funcSigs, key) {
        case Some(vsig) -> Some(value = TirLower.TirImportedVal(owner = vsig.owner, ty = vsig.ret))
        case None -> None
      }
    },
    enumCaseOwner = { key: String ->
      match mapGet(funcSigs, key) {
        case Some(sig) -> Some(value = sig.owner)
        case None -> None
      }
    },
    isEnum = { cls: String -> enumClasses.containsKey(cls) },
    isInterface = { cls: String -> ifaceClasses.containsKey(cls) },
    hostMember = { fqn: String, name: String, kind: Int, argTys: List[JvmType] ->
      match loadClass(autoFfi, fqn) {
        case None -> noHostMember()
        case Some(ci) -> {
          val descs: List[String] = newList()
          for t in argTys {
            descs.add(jvmTypeToDescStr(t))
          }
          val noFlags: List[Bool] = newList()
          val found = if kind == 2 {
            findBestConstructor(autoFfi, ci, descs, noFlags)
          } else if kind == 0 {
            findBestMethod(autoFfi, ci, name, descs, true, noFlags)
          } else {
            findBestInstanceMethod(autoFfi, ci, name, descs, noFlags)
          }
          match found {
            case None -> noHostMember()
            case Some(mm) -> {
              val ps: List[JvmType] = newList()
              for d in parseDescriptorParams(mm.descriptor) {
                ps.add(descStrToJvmType(d))
              }
              Some(
                value = TirLower.TirHostMember(
                  owner = ci.binaryName,
                  name = name,
                  params = ps,
                  ret = descStrToJvmType(returnDescFromMethodDesc(mm.descriptor)),
                  isStatic = mm.isStatic,
                  isInterface = ci.isInterface
                )
              )
            }
          }
        }
      }
    },
    wireMember = { key: String, argc: Int ->
      val found = match mapGet(funcSigs, pkgPath + "::" + key + "@" + toString(argc)) {
        case Some(sg) -> Some(value = sg)
        case None -> match mapGet(funcSigs, pkgPath + "::" + key) {
          case Some(sg) -> Some(value = sg)
          case None -> match mapGet(funcSigs, key + "@" + toString(argc)) {
            case Some(sg) -> Some(value = sg)
            case None -> mapGet(funcSigs, key)
          }
        }
      }
      match found {
        case Some(sig) -> Some(
          value = TirLower.TirCallee(
            owner = sig.owner,
            name = if sig.jvmMethodName != "" {
              sig.jvmMethodName
            } else {
              jvmDotMethodNameFromDeclName(key)
            },
            params = sig.params,
            ret = sig.ret
          )
        )
        case None -> None
      }
    },
    configField = { key: String -> mapGet(configFieldTypes, key) },
    hostField = { fqn: String, name: String -> tirHostField(autoFfi, fqn, name) },
    hostSamAdapter = { ifaceBin: String ->
      match findSamMethod(autoFfi, ifaceBin) {
        case Some(sam) -> Some(value = buildSamAdapterClosure(pkgPath, ifaceBin, sam))
        case None -> None
      }
    }
  )
  TirLower.buildTirLowerEnv(tir[0], pkgPath, lookups)
}

/// Takes the classes and helpers the TIR lowering synthesised for the function it just lowered: the place references of
/// its by-reference arguments join the package's closure classes, once per class name.
func drainTirEmitted(
  env: in TirLower.TirLowerEnv, closureAcc: in List[LClosure], usedRuntimeHelpers: in List[String]
): Unit {
  val pending = env.emitted
  for cl in pending.closures.toArray() {
    var have = false
    for known in closureAcc.toArray() {
      if known.closureClass == cl.closureClass {
        have = true
      }
    }
    if not have {
      closureAcc.add(cl)
    }
  }
  while pending.closures.count > 0 {
    pending.closures.removeAt(pending.closures.count - 1)
  }
  for h in pending.helpers.toArray() {
    if not runtimeHelperUsed(usedRuntimeHelpers, h) {
      usedRuntimeHelpers.add(h)
    }
  }
  while pending.helpers.count > 0 {
    pending.helpers.removeAt(pending.helpers.count - 1)
  }
}

/// The instance method `fn` of the record `recordName` lowered from the typed IR, tried BEFORE the AST lowering (docs/70 phase 4b part 21,
/// D1125): the descriptor is `lowerRecordMethod`'s own derivation, made without lowering the body, so a body the typed IR takes is never lowered
/// from the AST (whose generic calls have no specialised copy once the AST monomorphiser is skipped).  None when the AST lowering is to run.
func tirFirstRecordMethod(
  tir: in List[TirLower.TirUnitInput],
  env: in TirLower.TirLowerEnv,
  recordName: in String,
  fn: in FunctionDecl,
  pkgName: in String,
  recordTypeParams: in List[String],
  externTypes: in Map[String, String],
): Option[LFunc] {
  if tir.count == 0 {
    return None
  }
  val typeParams = withOwnGenericsJvm(recordTypeParams, fn.generics)
  val retTy = match fn.ret {
    case Some(te) -> typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
    case None -> JVoid
  }
  val paramTypes = holderAwareParamTypes(stripLeadingSelfParam(fn.params), pkgName, true, typeParams, externTypes)
  TirLower.tirTryMethod(tir[0], env, recordName, fn.name, fn.name, paramTypes, retTy, false)
}

/// The `impl` member `fn` of the target class `targetClass` lowered from the typed IR, tried BEFORE the AST lowering (D1125) when the target is a
/// type of this package and the typed IR covers it with the AST lowering's descriptor (which, for an `impl` of an extern interface, comes from the
/// class metadata).  None when the AST lowering is to run.  A member of an extern interface that takes or returns a primitive array
/// (`Checksum.update(byte[], ..)`) declares the host's array and converts it from or to the boxed slice the typed IR holds (D1433, D1435).
func tirFirstImplMethod(
  tir: in List[TirLower.TirUnitInput],
  env: in TirLower.TirLowerEnv,
  pkgName: in String,
  targetClass: in String,
  fn: in FunctionDecl,
  isExternIface: in Bool,
  implTypeParams: in List[String],
  externTypes: in Map[String, String],
): Option[LFunc] {
  if tir.count == 0 or not startsWith(targetClass, pkgName + "/") {
    return None
  }
  val typeParams = withOwnGenericsJvm(implTypeParams, fn.generics)
  val retTy = match fn.ret {
    case Some(te) -> if isExternIface {
      implTypeExprToJvm(te, pkgName, externTypes)
    } else {
      typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
    }
    case None -> JVoid
  }
  val realParams = stripLeadingSelfParam(fn.params)
  val paramTypes = if isExternIface {
    implParamTypesToJvm(realParams, pkgName, externTypes)
  } else {
    holderAwareParamTypes(realParams, pkgName, true, typeParams, externTypes)
  }
  val owner = substring(targetClass, pkgName.length + 1)
  if isExternIface {
    TirLower.tirTryExternImplMethod(tir[0], env, owner, fn.name, paramTypes, retTy)
  } else {
    TirLower.tirTryMethod(tir[0], env, owner, fn.name, fn.name, paramTypes, retTy, true)
  }
}

/// The default method `fn` of the (generic or not) interface `ifaceName`, lowered from the typed IR as the interface's own
/// instance method (docs/70 phase 4b part 22, D1419): the descriptor is the AST lowering's (the interface's type parameters erase to
/// `Object`), and the receiver is the interface.  None when the AST lowering is to run.
func tirFirstInterfaceDefault(
  tir: in List[TirLower.TirUnitInput],
  env: in TirLower.TirLowerEnv,
  pkgName: in String,
  ifaceName: in String,
  fn: in FunctionDecl,
  ifaceTypeParams: in List[String],
  externTypes: in Map[String, String],
): Option[LFunc] {
  if tir.count == 0 {
    return None
  }
  val typeParams = withOwnGenericsJvm(ifaceTypeParams, fn.generics)
  val retTy = match fn.ret {
    case Some(te) -> typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
    case None -> JVoid
  }
  val paramTypes = holderAwareParamTypes(stripLeadingSelfParam(fn.params), pkgName, true, typeParams, externTypes)
  TirLower.tirTryMethod(tir[0], env, ifaceName, fn.name, fn.name, paramTypes, retTy, false)
}

/// An `out` or `inout` parameter of an `impl` member of a host interface (docs/70 phase 4b part 23, D1436): a host method has no by-reference
/// parameters, so there is no slot to implement (J014).  Raised before the member is lowered, so neither lowering reaches a class that throws
/// at run time.  The `short[]` slot is J015, raised where the slot is read (`externIfaceSlotJvm`).
func validateExternImplMemberJvm(targetClass: in String, fn: in FunctionDecl): Unit {
  val realParams = stripLeadingSelfParam(fn.params)
  for p in realParams {
    match p.mode {
      case PMIn -> ()
      case _ -> panic(
        "error[J014]: `impl` member '" + fn.name + "' of " + targetClass + " has an out or inout parameter '" + p.name +
          "': a host interface method has no by-reference parameters, so it cannot be implemented with one; pass the value in and return the result"
      )
    }
  }
}

func isShortArrayJvm(t: in JvmType): Bool {
  match t {
    case JArray(el) -> match el {
      case JShort -> true
      case _ -> false
    }
    case _ -> false
  }
}

func lastSegOfRegistryKey(key: in String): String {
  var lastSlash = -1
  var i = 0
  while i < key.length {
    if key[i] == '/' {
      lastSlash = i
    }
    i = i + 1
  }
  if lastSlash < 0 {
    key
  } else {
    key.substring(lastSlash + 1, key.length - lastSlash - 1)
  }
}

/// The JVM classes of the interfaces the file declares.
func ownInterfaceClasses(file: in SourceFile, pkgName: in String): Map[String, Bool] {
  val res: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IInterface(decl) -> res.add(pkgName + "/" + decl.name, true)
      case _ -> ()
    }
  }
  res
}

/// The JVM classes of the enums the file declares.
func ownEnumClasses(file: in SourceFile, pkgName: in String): Map[String, Bool] {
  val res: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IEnum(decl) -> res.add(pkgName + "/" + decl.name, true)
      case _ -> ()
    }
  }
  res
}

/// A top-level function without `pub` is a hidden export (docs/70 section 9.4, D1222): it stays `public static` so a consumer's
/// specialisation of a carried generic body can call it by its normal name, and carries `ACC_SYNTHETIC` (0x1000) so Java source never
/// binds to it (javac refuses a synthetic member).  The entry point, the synthesised helpers (`__`), and an annotated function (one
/// the runtime or a host may look up by name) keep their flags.
func markHiddenExport(decl: in FunctionDecl, lf: in LFunc): LFunc {
  val isPub = match decl.visibility { case Some(_) -> true; case None -> false }
  if isPub or isMainFunc(decl) or decl.name.startsWith("__") or decl.annotations.count > 0 or (lf.flags / 4096) % 2 == 1 {
    return lf
  }
  LFunc(
    flags = lf.flags + 4096,
    name = lf.name,
    params = lf.params,
    ret = lf.ret,
    insns = lf.insns,
    maxStack = lf.maxStack,
    maxLocals = lf.maxLocals
  )
}

/// The name, parameter and result descriptor `lowerFuncScoped` gives `decl`, without lowering its body: the part of the AST lowering the
/// typed IR's own lowering must agree with (`TirLower.tirTryFunction`).  Everything here repeats `lowerFuncScoped`'s own derivation.
func astFuncDescriptor(
  decl: in FunctionDecl,
  pkgName: in String,
  externTypes: in Map[String, String],
  aliasTargets: in Map[String, TypeExpr],
): LFunc {
  val resolvedRet = match decl.ret {
    case Some(te) -> Some(value = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, te))
    case None -> None
  }
  val retTy = match resolvedRet { case Some(te) -> typeExprToJvmExtern(te, pkgName, externTypes); case None -> JVoid }
  val resolvedParams = resolveParamsFuncAlias(aliasTargets, decl.params)
  val noTypeParams: List[String] = newList()
  val paramTypes = holderAwareParamTypes(resolvedParams, pkgName, false, noTypeParams, externTypes)
  LFunc(
    flags = 0x0009,
    name = jvmDotMethodNameFromDeclName(decl.name),
    params = paramTypes,
    ret = retTy,
    insns = newList(),
    maxStack = 0,
    maxLocals = 0
  )
}

/// The function `decl` lowered from the typed IR when that lowering covers it and agrees with the AST lowering's descriptor, tried BEFORE
/// the AST lowering so a body the typed IR takes is never lowered from the AST (docs/70 phase 4b part 20, D1395): the AST body of a
/// function whose generics are not specialised (`skipAstMono`) would otherwise fail to lower for nothing.  None when the AST lowering is
/// to run; the function is counted in the unit's census either way.
func tirFirstFunc(
  tir: in List[TirLower.TirUnitInput],
  env: in TirLower.TirLowerEnv,
  decl: in FunctionDecl,
  pkgName: in String,
  externTypes: in Map[String, String],
  aliasTargets: in Map[String, TypeExpr],
): Option[LFunc] {
  if tir.count == 0 {
    return None
  }
  // An `@externTarget` wrapper names a host member and has no expression to lower, whatever stub body it is written with.
  match findExternTarget(decl) {
    case Some(_) -> {
      TirLower.tirNoteExtern(tir[0], decl.name)
      return None
    }
    case None -> ()
  }
  val d = astFuncDescriptor(decl, pkgName, originScopedExternTypes(decl, pkgName, externTypes), aliasTargets)
  TirLower.tirTryFunction(tir[0], env, decl.name, decl.params.count, d.name, d.params, d.ret)
}

pub func lowerFunc(
  decl: in FunctionDecl,
  pkgName: in String,
  className: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  // #6393: same-file `alias X = ...` table — see `Lyric.BareFuncRef`'s
  // module doc §2 and `codegenPackageWithSigsSeeded`'s `aliasTargets`.
  // #6413 audit: kept for the stdlib-bundled-file gap, D-progress-752.
  aliasTargets: in Map[String, TypeExpr],
): LFunc {
  lowerFuncScoped(
    decl,
    pkgName,
    className,
    funcSigs,
    caseFields,
    ctors,
    originScopedExternTypes(decl, pkgName, externTypes),
    autoFfi,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    aliasTargets
  )
}

func lowerFuncScoped(
  decl: in FunctionDecl,
  pkgName: in String,
  className: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  aliasTargets: in Map[String, TypeExpr],
): LFunc {
  val resolvedRet = match decl.ret {
    case Some(te) -> Some(value = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, te))
    case None -> None
  }
  val retTy = match resolvedRet { case Some(te) -> typeExprToJvmExtern(te, pkgName, externTypes); case None -> JVoid }
  val resolvedParams = resolveParamsFuncAlias(aliasTargets, decl.params)

  val ctx = makeFuncCtx(
    pkgName,
    className,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    retTy,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    aliasTargets
  )

  // Hoisting pre-pass: detect `var` bindings referenced inside lambdas.
  // These must be hoisted to heap cells for by-ref capture (epic #1877 Stage
  // 2 / #7690) — see `runClosureCapturePrePassJvm`.
  runClosureCapturePrePassJvm(ctx, decl.body)
  val insns: List[LInsn] = newList()

  // Allocate slots for parameters and set up any `out`/`inout` parameter
  // bindings; their prologue reads (if any) are emitted into `insns` first
  // (#1763, D183).
  // `resolvedParams` (not `decl.params`) so a function-type alias param
  // (`h: in Handler`) allocates its slot as `Object`, exactly like the
  // literal `(Int) -> Int` annotation already does (#6393).
  setupStaticParamSlotsAndHolders(ctx, insns, resolvedParams, pkgName, externTypes)
  // Record each parameter's declared slice/List element type so an indexed
  // element read narrows to its concrete class (docs/59 §4.3 #5439 class);
  // the function's own type parameters are filtered — they erase to Object.
  val fnElemTps = genericParamNames(decl.generics)
  var rdi = 0
  while rdi < resolvedParams.count {
    recordDeclaredElemType(ctx, resolvedParams[rdi].name, resolvedParams[rdi].ty, fnElemTps)
    // #5956: a `Result[Age, String]`-typed (or any other generic-instantiation-
    // typed) parameter's own annotation seeds `varGenericArgs` so `match
    // <param> { … }` on it unboxes the payload — see `recordParamGenericArgs`.
    // #6660: `fnElemTps` (this function's own generic-parameter names,
    // already computed above for `recordDeclaredElemType`) is threaded
    // through so an arg naming an unresolved type param (e.g. `Result[T,
    // String]` on `func foo[T](...)`) bails instead of registering a
    // phantom `<pkgName>/T` class.
    recordParamGenericArgs(ctx, resolvedParams[rdi].name, resolvedParams[rdi].ty, fnElemTps)
    rdi = rdi + 1
  }

  // Lower the body. @externTarget annotation takes priority over any syntactic
  // body form — a conventional `= ()` stub on an extern declaration must route
  // to lowerExternTargetBody, not the unit-literal path (which leaves the
  // operand stack empty and causes a VerifyError on the typed return).
  // Mirrors the MSIL hasExternTargetMsil guard in the MSIL emitter.
  match findExternTarget(decl) {
    case Some(target) -> {
      lowerExternTargetBody(decl, ctx, insns, target);
      ()
    }
    case None -> {
      match decl.body {
        case Some(body) -> {
          match body {
            case FBBlock(block) -> {
              match retTy {
                case JVoid -> {
                  // Void function: every statement (including a trailing
                  // expression) is lowered in statement position and its value
                  // discarded; a bare `return` closes the method.
                  lowerBlock(ctx, insns, block)
                }
                case _ -> {
                  // Non-void function: the block's trailing expression IS the
                  // return value, so lower it in expression position (leaving its
                  // value on the stack) rather than popping it.  Using statement-
                  // mode `lowerBlock` here popped the tail, leaving the stack empty
                  // for the synthesised `ireturn` (VerifyError: operand stack
                  // underflow).
                  // #6735: seed the enum-hint expect-stack from this
                  // function's own declared return type before lowering
                  // the implicit tail-return expression, exactly like
                  // `SReturn` already does (05_stmts.l) — an implicit
                  // bare-case tail return (`func mk(): T.Level { Debug }`)
                  // is otherwise resolved with no expectation hint at all,
                  // falling through to the current-package/bare tiers and
                  // risking the same wrong-same-name-case resolution the
                  // #6728 CrossHintA/CrossHintB fix closed for the
                  // call-argument and pattern-match positions.
                  pushCtorExpect(ctx, retTy)
                  val tailTy = lowerBlockExpr(ctx, insns, block)
                  popCtorExpect(ctx)
                  // `try { … } finally { … }` in tail position now correctly
                  // propagates the try/catch result through the finally block
                  // via `lowerTryCatchFinallyExpr` (#2043; previously fell back
                  // to statement-mode lowering and silently discarded the
                  // value, returning `retTy`'s zero/default instead of the
                  // real result — a genuine miscompile, not just an unhandled
                  // shape).  A bare tail-position call to a `: Never`-declared
                  // function still reports `JVoid`, since `Never` erases to
                  // `JVoid` just like `Unit` (#5378): nothing is left on the
                  // operand stack there, so `emitNeverTailReturn` pushes
                  // `retTy`'s zero/default value before returning instead of
                  // emitting a value-less `return` that fails class-load
                  // verification ("Method expects a return value") against
                  // this non-void method's descriptor.
                  //
                  // `blockTerminates(block)` covers the case where the tail is an
                  // `if`/`else` (or `match`) whose arms all `return`: the lowering
                  // leaves the unreachable join label as the last instruction, so
                  // `endsWithReturn` cannot see the termination and would otherwise
                  // append a stray void `return` (#2870).
                  if not endsWithReturn(insns) and not blockTerminates(block) {
                    match tailTy {
                      case JVoid -> emitNeverTailReturn(insns, retTy)
                      case _ -> emitReturnArrayCoerced(ctx, insns, tailTy, retTy)
                    }
                  }
                }
              }
              // For the void path the inner `lowerBlock` did not leave a value on
              // the stack; close the method with `return` if it didn't already end
              // in one.  The non-void path returned above.
              if retTy == JVoid and not endsWithReturn(insns) and not blockTerminates(block) {
                emitReturn(insns, retTy)
              }
            }
            case FBExpr(e) -> {
              // #6735: same enum-hint seeding as the FBBlock tail-return
              // path above, for the `func f(): T = <expr>` body form.
              pushCtorExpect(ctx, retTy)
              val ty = lowerExpr(ctx, insns, e)
              popCtorExpect(ctx)
              // A `func f(): T = <Never-typed call>` body reports `JVoid`
              // (`Never` erases to `JVoid` same as `Unit`, #5378/#5651) with
              // nothing left on the operand stack; `emitReturnArrayCoerced`
              // has no `JVoid`->primitive-`toTy` coercion and would emit a
              // value-less `return` against this non-void method's real
              // descriptor otherwise ("Operand stack underflow").
              match ty {
                case JVoid -> emitNeverTailReturn(insns, retTy)
                case _ -> emitReturnArrayCoerced(ctx, insns, ty, retTy)
              }
            }
          }
        }
        case None -> emitReturn(insns, retTy)
      }
    }
  }

  // Determine param types for the LFunc descriptor.  An `out`/`inout`
  // parameter is declared as its place reference `Lyric$Ref$<K>` (D183).
  // `resolvedParams` so the emitted descriptor matches the registered
  // `JvmFuncSig.params` in `collectFileSigsSeeded` exactly (#6393).
  val noTypeParams: List[String] = newList()
  val paramTypes = holderAwareParamTypes(resolvedParams, pkgName, false, noTypeParams, externTypes)

  // A dot-named function ("Point.equals", "Point.fromJson" — hand-written or
  // synthesised by `@derive`/`@generate`) carries a "TypeName." prefix that
  // JVMS §4.2.2 forbids in an unqualified method name, AND every dot-named
  // function in a package shares that package's single host class as its
  // `owner` — two different types' same-named members would collide on one
  // bare method name and descriptor if the prefix were simply stripped
  // (`ClassFormatError: Duplicate method name`, #7501). Mangle it into
  // `TypeName$member` via `jvmDotMethodName` instead — every call site that
  // resolves a dot-named function computes the exact same name from the same
  // (typeName, memberName) pair, so the two sides always agree.
  LFunc(
    flags = 0x0009,
    name = jvmDotMethodNameFromDeclName(decl.name),
    params = paramTypes,
    ret = retTy,
    insns = insns,
    maxStack = 16,
    maxLocals = ctx.slotTicker.count
  )
}

// Check whether the last meaningful instruction in a list is a return.
func endsWithReturn(insns: in List[LInsn]): Bool {
  var i = insns.count - 1
  while i >= 0 {
    match insns[i] {
      case LReturn -> {
        return true
      }
      case LIreturn -> {
        return true
      }
      case LLreturn -> {
        return true
      }
      case LFreturn -> {
        return true
      }
      case LDreturn -> {
        return true
      }
      case LAreturn -> {
        return true
      }
      case LAthrow -> {
        return true
      }
      case LNop -> {
        i = i - 1
      }
      // `LTryCatch` is a zero-width meta-instruction (an exception-table entry)
      // emitted after a defer/try region's rethrowing handler; skip past it to
      // find the real terminal instruction (the handler's `athrow`).
      case LTryCatch(_, _, _, _) -> {
        i = i - 1
      }
      // A label may be a branch target from code above (e.g. the after-label
      // of a match expression), so we cannot treat instructions before it as
      // the effective end of the method.  Stop scanning and report "no terminal".
      case LLabel(_) -> {
        return false
      }
      case _ -> {
        return false
      }
    }
  }
  false
}

// AST-level terminator analysis (mirrors the MSIL backend's intent: a body that
// unconditionally transfers control on every path must NOT have an implicit
// trailing `return` appended after it).  `endsWithReturn` inspects the emitted
// instruction stream and stops at a label, so it cannot see that an `if`/`else`
// (or `match`) whose arms all `return` is terminating — the lowering leaves the
// (unreachable) join label as the last instruction.  Appending a void `return`
// there produces a stray, wrong-typed return that fails JVM verification (#2870).
// These predicates close that gap by reasoning over the source AST instead.
// True when executing `block` always transfers control away (every path ends in
// `return` / `throw`), so the fall-off point after it is unreachable.
pub func blockTerminates(block: in Block): Bool {
  val n = block.statements.count
  if n == 0 {
    return false
  }
  stmtTerminates(block.statements[n - 1])
}

// True when executing `stmt` always transfers control away on every path.
func stmtTerminates(stmt: in Statement): Bool {
  match stmt.kind {
    case SReturn(_) -> true
    case SThrow(_) -> true
    case SBreak(_) -> true
    case SContinue(_) -> true
    case SExpr(e) -> exprTerminates(e)
    // A `scope { body }` transfers control away exactly when its body does — e.g.
    // a `scope` whose only exit is a `return` inside it (the `loadParallel`
    // shape).  Without this, a trailing `scope { … return … }` in a non-void
    // function looks non-terminating and the epilogue appends a stray void
    // `return`, which fails verification in a value-returning method.
    case SScope(_, body) -> blockTerminates(body)
    case _ -> false
  }
}

// True when evaluating `e` always transfers control away on every path.  Covers
// the `if`/`else` and `match` expression forms whose every arm terminates; an
// `if` with no `else` is NOT terminating (the false path falls through).
func exprTerminates(e: in Expr): Bool {
  match e.kind {
    case EBlock(block) -> blockTerminates(block)
    case EIf(_, thenBranch, elseBranchOpt, _) -> {
      match elseBranchOpt {
        case None -> false
        case Some(elseBranch) -> exprOrBlockTerminates(thenBranch) and exprOrBlockTerminates(elseBranch)
      }
    }
    case EMatch(_, arms) -> {
      if arms.count == 0 {
        return false
      }
      var i = 0
      while i < arms.count {
        if not exprOrBlockTerminates(arms[i].body) {
          return false
        }
        i = i + 1
      }
      true
    }
    case _ -> false
  }
}

// True when the `then`/`else`/match-arm body always transfers control away.
func exprOrBlockTerminates(eob: in ExprOrBlock): Bool {
  match eob {
    case EOBExpr(e) -> exprTerminates(e)
    case EOBBlock(block) -> blockTerminates(block)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. Record lowering.
// ─────────────────────────────────────────────────────────────────────────────
// True when `anns` carries `@derive(<marker>)` (e.g. `@derive(Equals)`).
// Mirrors `Msil.Codegen.hasDeriveMarkerMsil` — kept as a separate JVM copy
// per the established per-backend-helper convention (no cross-package
// `Msil.Codegen` import from `Jvm.Codegen`).
func hasDeriveMarkerJvm(anns: in List[Annotation], marker: in String): Bool {
  var i = 0
  while i < anns.count {
    val a = anns[i]
    if a.name.segments.count == 1 and a.name.segments[0] == "derive" and a.args.count > 0 {
      val nm = match a.args[0] {
        case ABare(n, _) -> n
        case ALiteral(v, _) -> match v { case AVIdent(n, _) -> n; case _ -> "" }
        case AAName(_, _, _) -> ""
        case AACall(_, _, _) -> ""
      }
      if nm == marker {
        return true
      }
    }
    i = i + 1
  }
  false
}

// Append the `equals(Object)` / `hashCode()` overrides of a record (#1480,
// D172).  A record that compares field by field (it derives `Equals`, or none
// of its fields is `var`) gets both, comparing and hashing its fields under
// structural equality (`Jvm.Lowering.buildStructuralEqualsFunc`), so
// `HashMap`/`HashSet` keys, `List.contains` and union payloads agree with
// `==`.  A mutable record keeps identity; with `@derive(Hash)` it gets the
// structural hash, which identity equality is consistent with.
func appendDeriveOverridesJvm(
  methods: in List[LFunc],
  className: in String,
  fields: in List[LField],
  decl: in RecordDecl,
  anns: in List[Annotation],
  usedRuntimeHelpers: in List[String],
): Unit {
  if recordComparesByFieldsJvm(decl, anns) {
    methods.add(buildDeriveEqualsFunc(className, fields))
    methods.add(buildDeriveHashCodeFunc(className, fields))
    markKeyEqHelpers(usedRuntimeHelpers)
  } else if hasDeriveMarkerJvm(anns, "Hash") {
    methods.add(buildDeriveHashCodeFunc(className, fields))
    markKeyEqHelpers(usedRuntimeHelpers)
  }
}

func recordComparesByFieldsJvm(decl: in RecordDecl, anns: in List[Annotation]): Bool {
  if hasDeriveMarkerJvm(anns, "Equals") {
    return true
  }
  if decl.isRef {
    return false
  }
  for m in decl.members {
    match m {
      case RMField(fd) -> if fd.isMutable { return false }
      case _ -> ()
    }
  }
  true
}

pub func lowerRecord(
  decl: in RecordDecl,
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  // #6393: same-file `alias X = ...` table — see `Lyric.BareFuncRef`'s
  // module doc §2.  A function-type-aliased field (`record Holder { h:
  // Handler }`) must erase its FIELD DESCRIPTOR to `Object` exactly like a
  // literal `(Int) -> Int` field already does, not to the nonexistent
  // in-package class `<pkgName>/Handler` (`NoClassDefFoundError` at link
  // time).
  aliasTargets: in Map[String, TypeExpr],
  // #6596: field NAMES the whole-build write-safety audit found written
  // through a shape V0015 doesn't resolve — see `Msil.Codegen.lowerRecordMsil`'s
  // matching comment and `Lyric.ModeChecker.computeFieldLockSafetyForBuild`'s
  // doc comment for the full rationale.  Empty when the caller never ran the
  // audit, so an un-audited caller locks every non-`var` field exactly as
  // before this fix.
  unsafeFieldLockNames: in Map[String, Bool],
  // #4870: same-file generic record/union names (`collectFileLocalGenericTypeNames`)
  // so a field typed as ANOTHER same-file generic instantiation (`Box[T]`) is
  // emitted with its raw erased class instead of the universal `Object`
  // erasure — must match `collectFileCasesExtern`'s registry exactly, or the
  // registered field type and the real field descriptor disagree
  // (`NoSuchFieldError` at the getfield the registry drives).
  localTypeNames: in Map[String, Bool],
  // The unit's typed IR and its lowering environment (zero or one of each): a method the typed IR takes is not lowered from the AST (D1125).
  tir: in List[TirLower.TirUnitInput] = newList(),
  tirEnvs: in List[TirLower.TirLowerEnv] = newList(),
): LRecord {
  val className = pkgName + "/" + decl.name
  // Generic type params erase to `Object` (docs/44 M-1 / Q-J001) so a `T`-typed
  // field on a generic record (e.g. `Box[T] { value: T }`) is declared `Object`.
  val tps = genericParamNames(decl.generics)

  val fields: List[LField] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case RMField(f) -> {
        // A non-`var` field (`FieldDecl.isMutable == false`) additionally gets
        // ACC_FINAL (0x0010, issue #1815 part 2a): the JVM verifier then
        // rejects any `putfield` outside this class's own `<init>`,
        // backstopping the mode checker's V0015 diagnostic at the bytecode
        // level.  See the MSIL twin (`Msil.Codegen.lowerRecordMsil`'s
        // `RMField` arm) for the full safety rationale (D-progress-706
        // part 2b widened V0015 + added `var` to every genuinely-mutated
        // `inout`-threaded field first).  #6596: a field the whole-build
        // write-safety audit could not vouch for (a write shape V0015 can't
        // resolve) is also left unlocked, rather than risk emitting a
        // `putfield` the JVM verifier rejects with `IllegalAccessError`.
        val skipLock = f.isMutable or unsafeFieldLockNames.containsKey(f.name)
        val recordFieldFlags = if skipLock { 0x0001 } else { 0x0001 + 0x0010 }
        // public [+ final]
        fields.add(
          LField(
            flags = recordFieldFlags,
            name = f.name,
            fieldType = typeExprToJvmErasedExternL(
              BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, f.ty),
              pkgName,
              tps,
              externTypes,
              localTypeNames
            )
          )
        )
      }
      case RMInvariant(_) -> {
      }
      case RMFunc(_) -> {
      }
    }
    i = i + 1
  }

  // The record's `<init>(field…)V` constructor is synthesised from the field
  // list by `Jvm.Lowering.lowerRecord` (LRecord → ClassFile); it is NOT added
  // here, otherwise the class would carry two identical `<init>` methods
  // (ClassFormatError "Duplicate method <init>" at load).
  val methods: List[LFunc] = newList()

  // Lower any RMFunc members as true non-static instance methods (slot 0 =
  // `this`, flags 0x0001).  A record method call `rec.m(args)` lowers to
  // `invokevirtual <recordClass>.m` at the call site (J3 `<class>#<method>`
  // registry), so emitting them static (as a top-level `func`) makes the JVM
  // reject the call ("Expecting non-static method") (#2865).  `lowerRecordMethod`
  // sets `selfClass` so bare field references resolve through `this`, and erases
  // the record's generic type params to `Object` in the descriptor (docs/44 J4).
  // A body-less RMFunc signature is skipped (records carry no abstract methods).
  // Lambdas inside a record method still register their synthesised closure
  // inner class into the package-shared accumulator (#2864) via the threaded
  // `closureAcc`.
  var mi = 0
  while mi < decl.members.count {
    match decl.members[mi] {
      case RMFunc(fn) -> {
        match fn.body {
          case Some(b) -> {
            val taken = if tirEnvs.count > 0 {
              tirFirstRecordMethod(tir, tirEnvs[0], decl.name, fn, pkgName, tps, externTypes)
            } else {
              None
            }
            match taken {
              case Some(f) -> methods.add(f)
              case None -> methods.add(
                lowerRecordMethod(
                  className,
                  fn,
                  b,
                  pkgName,
                  tps,
                  funcSigs,
                  caseFields,
                  ctors,
                  externTypes,
                  autoFfi,
                  moduleVals,
                  configFieldTypes,
                  opaqueTypes,
                  closureAcc,
                  usedRuntimeHelpers,
                  importsStdString
                )
              )
            }
          }
          case None -> ()
        }
      }
      case _ -> {
      }
    }
    mi = mi + 1
  }

  LRecord(className = className, fields = fields, methods = methods, implementsIfaces = newList())
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. Union lowering.
// ─────────────────────────────────────────────────────────────────────────────
pub func lowerUnion(
  decl: in UnionDecl,
  pkgName: in String,
  externTypes: in Map[String, String],
  aliasTargets: in Map[String, TypeExpr],
  // #4870: same-file generic record/union names — see `lowerRecord`'s matching
  // parameter doc comment.  Must agree with `collectFileCasesExtern`'s
  // registry exactly.
  localTypeNames: in Map[String, Bool],
): LSealedUnion {
  val baseName = pkgName + "/" + decl.name
  // Generic type params erase to `Object` (no reified generics on the JVM —
  // docs/44 M-1 / Q-J001), so a `T`-typed payload field is declared `Object`.
  val tps = genericParamNames(decl.generics)

  val cases: List[LSealedCase] = newList()
  var i = 0
  while i < decl.cases.count {
    val c = decl.cases[i]
    val caseFields: List[LField] = newList()
    var fi = 0
    while fi < c.fields.count {
      // Alias-typed function fields must resolve to the underlying
      // TFunction before erasure, exactly like record fields (#6406) —
      // otherwise the descriptor embeds the nonexistent alias class.
      match c.fields[fi] {
        case UFNamed(name, ty, _) -> {
          caseFields.add(
            LField(
              flags = 0x0001,
              name = name,
              fieldType = typeExprToJvmErasedExternL(
                BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, ty),
                pkgName,
                tps,
                externTypes,
                localTypeNames
              )
            )
          )
        }
        case UFPos(ty, _) -> {
          caseFields.add(
            LField(
              flags = 0x0001,
              name = "field" + toString(fi),
              fieldType = typeExprToJvmErasedExternL(
                BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, ty),
                pkgName,
                tps,
                externTypes,
                localTypeNames
              )
            )
          )
        }
      }
      fi = fi + 1
    }
    cases.add(LSealedCase(caseName = c.name, fields = caseFields))
    i = i + 1
  }

  LSealedUnion(baseName = baseName, cases = cases)
}

// ─────────────────────────────────────────────────────────────────────────────
// §10b. Protected-type and wire-block lowering (J3 M-3).
// ─────────────────────────────────────────────────────────────────────────────
// Build an instance method (slot 0 = `this`) for a protected-type entry/helper.
// `selfClass` is set so bare field references resolve to `getfield`/`putfield`
// on the receiver.  Parameters start at slot 1; the body is lowered with normal
// return semantics (an entry's early `return e` emits the typed return opcode).
// Shared body-lowering tail for non-static instance methods (protected-type
// entries and record `RMFunc` methods).  Emits `body` into `insns` given the
// already-configured `ctx` and `retTy`, appending a trailing `return` only
// when the block does not already terminate via `endsWithReturn` /
// `blockTerminates` (#2870, #2874).  Extracted to prevent the two call-sites
// (`lowerProtectedMethod`, `lowerRecordMethod`) from drifting.
func lowerInstanceMethodBody(ctx: in FuncCtx, insns: in List[LInsn], body: in FunctionBody, retTy: in JvmType): Unit {
  match body {
    case FBBlock(block) -> {
      match retTy {
        case JVoid -> {
          lowerBlock(ctx, insns, block)
          if not endsWithReturn(insns) and not blockTerminates(block) {
            emitReturn(insns, JVoid)
          }
        }
        case _ -> {
          val tailTy = lowerBlockExpr(ctx, insns, block)
          // Same `Never`-tail gap as `lowerFunc` (#5378): a bare tail-position
          // call to a `: Never`-declared method/function reports `JVoid`
          // (Never erases to JVoid, same as Unit), leaving nothing on the
          // operand stack.  `emitNeverTailReturn` pushes `retTy`'s
          // zero/default value before returning instead of a value-less
          // `return` that fails class-load verification.
          if not endsWithReturn(insns) and not blockTerminates(block) {
            match tailTy {
              case JVoid -> emitNeverTailReturn(insns, retTy)
              case _ -> {
                coerceArgToCtx(ctx, insns, tailTy, retTy)
                emitReturn(insns, retTy)
              }
            }
          }
        }
      }
    }
    case FBExpr(e) -> {
      val ty = lowerExpr(ctx, insns, e)
      // Same `Never`-tail gap as `lowerFunc`'s `FBExpr` arm (#5378/#5651):
      // `coerceArgTo` has no `JVoid`->primitive-`toTy` handling, so a bare
      // `: Never`-declared call here (erased to `JVoid`, nothing left on the
      // operand stack) would fail class-load verification.
      match ty {
        case JVoid -> emitNeverTailReturn(insns, retTy)
        case _ -> {
          coerceArgToCtx(ctx, insns, ty, retTy)
          emitReturn(insns, retTy)
        }
      }
    }
  }
}

func lowerProtectedMethod(
  className: in String,
  flags: in Int,
  name: in String,
  params: in List[Param],
  retOpt: in Option[TypeExpr],
  body: in FunctionBody,
  anns: in List[Annotation],
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  typeParams: in List[String],
): LFunc {
  // A generic protected type's parameters erase to `Object` in descriptors,
  // as a generic record's do (`lowerRecordMethod`, #7830).
  val retTy = match retOpt {
    case Some(te) -> typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
    case None -> JVoid
  }
  // Lambdas inside a protected-type entry/helper register their synthesised
  // closure inner class into the package-shared accumulator (#2864), so an
  // `ELambda` here emits `<pkg>$Lambda$<n>` into the package output and works
  // end-to-end — exactly as in a top-level `func` body.
  val ctxSelf = makeFuncCtxInstance(
    pkgName,
    className,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    retTy,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    typeParams
  )
  ctxSelf.bareSelfFields = bareSelfFieldsJvm(anns)
  val insns: List[LInsn] = newList()
  // An explicit `self: in <ProtectedType>` receiver param (D037 spelling)
  // maps to the implicit `this` at slot 0 — it must not consume a real JVM
  // parameter slot or appear in the method descriptor, mirroring
  // `lowerRecordMethod` / `lowerImplMethod` above.  Without this strip, the
  // registered call-site descriptor (`registerInstanceSigErased`, which
  // already strips) diverges from the emitted method's descriptor, and the
  // JVM rejects the call with `NoSuchMethodError` (#6407).
  val realParams = stripLeadingSelfParam(params)
  val paramTypes = holderAwareParamTypes(realParams, pkgName, true, typeParams, externTypes)
  setupInstanceParamSlotsAndHolders(ctxSelf, insns, realParams, pkgName, typeParams, externTypes)
  // #7550: a non-receiver `other: in Self` parameter of a moved impl method
  // (now one of `className`'s own entries) refers to `className` itself —
  // narrow it with a real `checkcast` so field/method access through it
  // resolves, mirroring `lowerRecordMethod`/`lowerImplMethod` (#6426). The
  // JVM verifier is a mandatory load-time gate (unlike MSIL's bookkeeping-
  // only fix), so this real bytecode is required, not optional.
  emitSelfParamChecksJvm(ctxSelf, insns, realParams, className)
  // #7690: see `runClosureCapturePrePassJvm` — `makeFuncCtxInstance` never
  // populates `hoistedVarNames`, so a closure here that mutates a captured
  // `var` must have this pre-pass run explicitly before body lowering.
  runClosureCapturePrePassJvm(ctxSelf, Some(value = body))
  lowerInstanceMethodBody(ctxSelf, insns, body, retTy)
  LFunc(flags = flags, name = name, params = paramTypes, ret = retTy, insns = insns, maxStack = 0, maxLocals = 0)
}

func stripLeadingSelfParam(params: in List[Param]): List[Param] {
  val res: List[Param] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    val isSelf = i == 0 and p.name == "self"
    if not isSelf {
      res.add(p)
    }
    i = i + 1
  }
  res
}

// Build a record instance method (`RMFunc`) as a true non-static instance method
// (slot 0 = `this`, flags 0x0001).  A record method call `rec.m(args)` lowers to
// `invokevirtual <recordClass>.m` at the call site (`lowerMethodCall`, J3
// `<class>#<method>` registry), so the method must be an instance method or the
// JVM rejects the call ("Expecting non-static method") (#2865).  `selfClass` is
// set (via `makeFuncCtxInstance`) so bare field references inside the body
// resolve through `this` (`getfield`/`putfield`), mirroring protected-type
// entries and `impl` methods.  Generic type params (`typeParams`) erase to
// `Object` in param/return descriptors so the emitted method byte-matches the
// registered `<class>#<method>` sig, applying the J4 erased-generics
// boxing/checkcast that `coerceArgTo` already performs on the tail value.
// A member's type parameters for erasure: its type's (`typeParams`) and
// its own (`func map[U]`), which a JVM method erases to `Object` as it does
// the type's.
func withOwnGenericsJvm(typeParams: in List[String], own: in Option[GenericParams]): List[String] {
  val all: List[String] = newList()
  for t in typeParams {
    all.add(t)
  }
  for g in genericParamNames(own) {
    if not all.contains(g) {
      all.add(g)
    }
  }
  all
}

func lowerRecordMethod(
  className: in String,
  fn: in FunctionDecl,
  body: in FunctionBody,
  pkgName: in String,
  recordTypeParams: in List[String],
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
): LFunc {
  // The method's own type parameters (`func map[U]`) erase to `Object` like
  // the record's (`withOwnGenericsJvm`).
  val typeParams = withOwnGenericsJvm(recordTypeParams, fn.generics)
  // Extern/import-resolving on ret + params (#5610): the registered
  // `<class>#<method>` sig (`registerInstanceSigErased`, #5051) resolves
  // through the declaring file's `externTypes`, so the EMITTED descriptor must
  // too or an extern-typed / imported-record-typed param diverges from the
  // registration and the call site's `invokevirtual` targets a descriptor the
  // class never carries.
  val retTy = match fn.ret {
    case Some(te) -> typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
    case None -> JVoid
  }
  val ctxSelf = makeFuncCtxInstance(
    pkgName,
    className,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    retTy,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    typeParams
  )
  ctxSelf.bareSelfFields = bareSelfFieldsJvm(fn.annotations)
  val insns: List[LInsn] = newList()
  val filteredParams = stripLeadingSelfParam(fn.params)
  val paramTypes = holderAwareParamTypes(filteredParams, pkgName, true, typeParams, externTypes)
  setupInstanceParamSlotsAndHolders(ctxSelf, insns, filteredParams, pkgName, typeParams, externTypes)
  // #6426: a non-receiver `Self`-typed parameter (`other: in Self`) refers to
  // THIS record's own type — narrow it with a real `checkcast` so field/method
  // access through it resolves instead of hitting the erased-`Object`
  // fallback.
  emitSelfParamChecksJvm(ctxSelf, insns, filteredParams, className)
  // #7690: see `runClosureCapturePrePassJvm` — `makeFuncCtxInstance` never
  // populates `hoistedVarNames`, so a closure here that mutates a captured
  // `var` must have this pre-pass run explicitly before body lowering.
  runClosureCapturePrePassJvm(ctxSelf, Some(value = body))
  lowerInstanceMethodBody(ctxSelf, insns, body, retTy)
  LFunc(flags = 0x0001, name = fn.name, params = paramTypes, ret = retTy, insns = insns, maxStack = 0, maxLocals = 0)
}

// Unwrap parens to see whether a param's declared type is (or wraps) the
// bare `Self` type expression — mirrors MSIL's `isSelfTypeExprMsil`
// (`msil/codegen.l`).  Used by `emitSelfParamChecksJvm` to find every
// non-receiver `Self`-typed parameter of an impl/record method.
func isSelfTypeExprJvm(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TParen(inner) -> isSelfTypeExprJvm(inner)
    case _ -> false
  }
}

// JVM analog of MSIL's `registerParamsMsil` Self-narrowing (D-progress-753,
// #6421) — but where MSIL's fix is bookkeeping-only (the CLR JIT never
// verifies CIL type-safety at load time, so recording a concrete
// `MClass(selfTypeName)` as a parameter's internal static type is sound with
// no bytecode change), the JVM's classfile verifier IS a mandatory load-time
// gate: a `getfield`/`invokevirtual`/`putfield` against a local whose REAL
// slot descriptor is `Ljava/lang/Object;` (the signature stays erased to
// match the interface slot) fails `VerifyError` unless the local is narrowed
// by a real `checkcast` first (#6426).
//
// For each parameter in `params` whose declared type is (or paren-wraps)
// bare `Self`, this emits ONE entry-prologue `aload <slot>; checkcast
// <selfTypeName>; astore <local>` (via `emitStore`, which emits `LAstoreAs`
// for a `JRef` — the SAME instruction the if/match/try result-local and
// pattern-bind cast sites already use so the StackMapTable frames the slot
// with its real class rather than `Object`, #3307).  A by-value parameter
// is stored into a FRESH local the name is rebound to (the builder frames a
// parameter's own slot from the descriptor); an `inout`-mode param's value
// already lives in a non-parameter local, and the fresh local it is rebound
// to inherits that local's reference bookkeeping (`ctx.refParamSlot`/
// `ctx.refParamElemType`, keyed by slot number).  Either way `ctx.types[p.name]` becomes
// the concrete `JRef(selfTypeName)` so every later read of the parameter (field access,
// method-call receiver, byref reassignment) resolves through the existing
// type-directed lookups instead of ever falling into the erased-`Object`
// fallback (`02_exprs.l`'s `error[J007]` refusal).  Must run AFTER
// `setupInstanceParamSlotsAndHolders` has already allocated the parameter's
// slot (and, for an `out`/`inout` param, already appended its prologue read
// of the place to `insns` — the cast instructions appended here run
// immediately after, narrowing the value that read produced).
//
// Sound because `checkImplConformance` (D-progress-751/#6417) only accepts a
// `Self`-typed argument at this parameter position when it resolves to
// EXACTLY this impl/record's own target type, so the `checkcast` can never
// throw for a checker-accepted program. The emitted METHOD DESCRIPTOR is
// untouched — still erased `Ljava/lang/Object;`, still matching the
// interface slot; only the slot's post-prologue verifier type (and this
// function's own `ctx.types` bookkeeping) changes, mirroring MSIL's
// "signature untouched, internal bookkeeping only" property even though the
// JVM side additionally needs real bytecode. `selfTypeName` is the enclosing
// impl/record method's own concrete target class (`<pkg>/<Name>`, matching
// `ctx.caseFields`'/`ctx.ctors`' key format) — always non-empty at all three
// call sites (`lowerProtectedMethod`, `lowerRecordMethod`, `lowerImplMethod`;
// #7550 added the first).
func emitSelfParamChecksJvm(
  ctx: in FuncCtx, insns: in List[LInsn], params: in List[Param], selfTypeName: in String
): Unit {
  var pi = 0
  while pi < params.count {
    val p = params[pi]
    if isSelfTypeExprJvm(p.ty) {
      match lookupSlot(ctx, p.name) {
        case Some(slot) -> {
          val selfTy = JRef(className = selfTypeName)
          insns.add(LAload(slot = slot))
          insns.add(LCheckcast(className = selfTypeName))
          if isHolderMode(p.mode) {
            // The StackMapTable builder types a slot by its FIRST store (the
            // prologue's erased `Object` read of the place), so narrowing
            // that slot in place is invisible at every later branch-target
            // frame (an overflow-checked `other.n = other.n + self.n` joins
            // after the check's `if`).  Rebind the name to a fresh slot of the
            // concrete class and carry the reference bookkeeping to it.
            val narrowedHolder = allocSlot(ctx, p.name, selfTy)
            emitStore(insns, narrowedHolder, selfTy)
            match mapGet(ctx.refParamSlot, slot) {
              case Some(refSlot) -> {
                ctx.refParamSlot.add(narrowedHolder, refSlot)
                match mapGet(ctx.refParamElemType, slot) {
                  case Some(et) -> ctx.refParamElemType.add(narrowedHolder, et)
                  case None -> ()
                }
              }
              case None -> ()
            }
            ctx.types.remove(p.name)
            ctx.types.add(p.name, selfTy)
          } else {
            // A by-value parameter's own slot is framed from the method
            // descriptor (`Object`) by the StackMapTable builder, which honours
            // an `LAstoreAs` only for a non-parameter local — so a store back
            // into it left every later branch-target frame typing the value
            // `Object`, and a field read after an `if` failed verification
            // (#7755's `Self` regression case).  Bind the name to a fresh local
            // of the concrete class instead, as MSIL's `narrowSelfParamsMsil`
            // does.
            val narrowed = allocSlot(ctx, p.name, selfTy)
            emitStore(insns, narrowed, selfTy)
          }
        }
        case None -> {
        }
      }
    }
    pi = pi + 1
  }
}

// Build an `impl T for X` interface method as a true non-static instance method
// (slot 0 = `this`, flags 0x0001) so the JVM class for X actually implements T.
// Call sites that dispatch through the registered `<targetClass>#<method>` sig
// emit `invokevirtual targetClass.method`; bare sibling calls inside the body
// (`m()` or `self.m()`) both reach here via `selfClass = Some(targetClass)`.
// #5931: `impl <ExternInterface> for X` must match the extern interface's
// REAL JVM method descriptor bind-for-bind (JVMS binary compatibility — an
// override is recognized only when the descriptor matches exactly, or the
// JVM's OWN dispatch through the interface throws `AbstractMethodError`
// even though two Lyric-side call sites can silently agree with each
// other). Unlike an ordinary Lyric function signature — which keeps the
// uniform, erased `Object[]` `slice[T]` ABI ON PURPOSE, since every
// Lyric-to-Lyric slice call site agrees on it regardless of element type —
// a slice-shaped extern-impl parameter/return must resolve to the REAL
// array type the FOREIGN, JVM-verified interface declares, whatever its
// element type (a primitive slice element needs the real primitive array
// too, not just an extern one). Used by both the method BODY
// (`lowerImplMethod`) and its signature REGISTRATION (the `IImpl` arm's
// `registerInstanceSigErased` call) so the two stay in lockstep — letting
// them diverge breaks in-package Lyric callers even once the JVM-dispatch
// side is fixed. Never applied to a plain (non-extern) Lyric interface impl,
// whose OWN interface method descriptor is registered via the ordinary,
// uniform-erasure path (`registerIfaceSig`) — diverging only the impl body
// from that would make the concrete method fail to override the interface's
// abstract one at all.
func implTypeExprToJvm(te: in TypeExpr, pkgName: in String, externTypes: in Map[String, String]): JvmType {
  match te.kind {
    case TSlice(elem) -> JArray(elem = implTypeExprToJvm(elem, pkgName, externTypes))
    case TParen(inner) -> implTypeExprToJvm(inner, pkgName, externTypes)
    case _ -> typeExprToJvmExtern(te, pkgName, externTypes)
  }
}

func implParamTypesToJvm(params: in List[Param], pkgName: in String, externTypes: in Map[String, String]): List[JvmType] {
  val acc: List[JvmType] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    val elemTy = implTypeExprToJvm(p.ty, pkgName, externTypes)
    if isHolderMode(p.mode) {
      acc.add(holderParamType(elemTy))
    } else {
      acc.add(elemTy)
    }
    i = i + 1
  }
  acc
}

// `holderAwareRefElems` for an extern-interface impl method, whose parameter
// types `implTypeExprToJvm` resolves.
func implParamRefElems(params: in List[Param], pkgName: in String, externTypes: in Map[String, String]): List[JvmType] {
  val acc: List[JvmType] = newList()
  var i = 0
  while i < params.count {
    val p = params[i]
    if isHolderMode(p.mode) {
      acc.add(implTypeExprToJvm(p.ty, pkgName, externTypes))
    } else {
      acc.add(JVoid)
    }
    i = i + 1
  }
  acc
}

func lowerImplMethod(
  targetClass: in String,
  fn: in FunctionDecl,
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  isExternIface: in Bool,
  // The impl's own type parameters for a generic target (`impl[T] I for
  // Box[T]`, #7704): they erase to `Object` in the descriptor and in body
  // annotations (`FuncCtx.typeParams`) exactly as in `lowerRecordMethod`.
  // Empty for a non-generic target; an interface default method passes its interface's parameters.
  implTypeParams: in List[String],
): LFunc {
  // The method's own type parameters erase too (`withOwnGenericsJvm`).
  val typeParams = withOwnGenericsJvm(implTypeParams, fn.generics)
  val body = match fn.body {
    case Some(b) -> b
    case None -> panic(
      "lowerImplMethod: impl method has no body — interface-only declaration reached codegen"
    )
  }
  // extern-resolving: an `impl <ExternInterface> for X` method returning an
  // extern-typed value (e.g. `Bool` from a JDK interface method, or another
  // extern type) must match the real JVM descriptor, not the in-package
  // `<pkg>/<Name>` guess plain `typeExprToJvm` would produce.  For an EXTERN
  // interface, `implTypeExprToJvm` additionally resolves a `slice[Elem]`
  // return to the real array type (#5931) — see its doc comment.
  val retTy = match fn.ret {
    case Some(te) -> {
      if isExternIface {
        implTypeExprToJvm(te, pkgName, externTypes)
      } else {
        typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
      }
    }
    case None -> JVoid
  }
  val ctxSelf = makeFuncCtxInstance(
    pkgName,
    targetClass,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    retTy,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    typeParams
  )
  ctxSelf.bareSelfFields = bareSelfFieldsJvm(fn.annotations)
  val insns: List[LInsn] = newList()
  // An explicit `self: in <Target>` receiver (D037) must not become a real
  // JVM parameter: slot 0 is already `this` (the body's `self` lowers via
  // `ESelf` → aload_0), and the registration side
  // (`registerInstanceSigErased`) strips it — an unstripped emission here
  // disagreed with every registered descriptor (#5607).
  val implRealParams = stripLeadingSelfParam(fn.params)
  val paramTypes = if isExternIface {
    implParamTypesToJvm(implRealParams, pkgName, externTypes)
  } else {
    holderAwareParamTypes(implRealParams, pkgName, true, typeParams, externTypes)
  }
  setupInstanceParamSlotsAndHolders(ctxSelf, insns, implRealParams, pkgName, typeParams, externTypes)
  // #6426: a non-receiver `Self`-typed parameter (`other: in Self`) is
  // guaranteed by the type checker (D-progress-751/#6417) to be exactly
  // `targetClass` — narrow it with a real `checkcast` so field/method access
  // through it resolves instead of hitting the erased-`Object` fallback
  // (`error[J007]`).
  emitSelfParamChecksJvm(ctxSelf, insns, implRealParams, targetClass)
  // #7690: see `runClosureCapturePrePassJvm` — `makeFuncCtxInstance` never
  // populates `hoistedVarNames`, so a closure here that mutates a captured
  // `var` must have this pre-pass run explicitly before body lowering.
  runClosureCapturePrePassJvm(ctxSelf, Some(value = body))
  lowerInstanceMethodBody(ctxSelf, insns, body, retTy)
  LFunc(flags = 0x0001, name = fn.name, params = paramTypes, ret = retTy, insns = insns, maxStack = 0, maxLocals = 0)
}

// The load opcode for a parameter of JVM type `t` read from local `slot`.
func bridgeLoadInsnJvm(t: in JvmType, slot: in Int): LInsn {
  match t {
    case JLong -> LLload(slot = slot)
    case JDouble -> LDload(slot = slot)
    case JFloat -> LFload(slot = slot)
    case JRef(_) -> LAload(slot = slot)
    case JArray(_) -> LAload(slot = slot)
    case _ -> LIload(slot = slot)
  }
}

func bridgeSlotWidthJvm(t: in JvmType): Int {
  match t {
    case JLong -> 2
    case JDouble -> 2
    case _ -> 1
  }
}

func bridgeReturnInsnJvm(t: in JvmType): LInsn {
  match t {
    case JVoid -> LReturn
    case JLong -> LLreturn
    case JDouble -> LDreturn
    case JFloat -> LFreturn
    case JRef(_) -> LAreturn
    case JArray(_) -> LAreturn
    case _ -> LIreturn
  }
}

func bridgeCastTargetJvm(t: in JvmType): Option[String] {
  match t {
    case JRef(c) -> if c == "java/lang/Object" { None } else { Some(value = c) }
    case JArray(_) -> Some(value = typeDescriptor(t))
    case _ -> None
  }
}

func isPrimitiveJvm(t: in JvmType): Bool {
  match t {
    case JInt -> true
    case JLong -> true
    case JDouble -> true
    case JFloat -> true
    case JBoolean -> true
    case JChar -> true
    case JByte -> true
    case JShort -> true
    case _ -> false
  }
}

func isReferenceJvm(t: in JvmType): Bool {
  match t {
    case JRef(_) -> true
    case JArray(_) -> true
    case _ -> false
  }
}

// An impl method whose own descriptor is narrower than the interface slot it
// implements has no implementation for the slot: the interface erases `Self`
// (and an erased generic parameter) to `Object`, while the impl method spells
// the target type, so an interface-typed call fails with `AbstractMethodError`
// (#8426).  Emit the synthetic bridge javac emits for a covariant override: a
// method with the slot's descriptor that casts each narrowed parameter and
// forwards to the real method.  None when the descriptors already agree, or
// differ in a way a cast cannot reconcile.
func implBridgeJvm(
  targetClass: in String, ifaceClass: in String, target: in LFunc, funcSigs: in Map[String, JvmFuncSig]
): Option[LFunc] {
  val slot = match mapGet(funcSigs, ifaceClass + "#" + target.name + "/" + toString(target.params.count)) {
    case Some(s) -> Some(value = s)
    case None -> mapGet(funcSigs, ifaceClass + "#" + target.name)
  }
  match slot {
    case None -> None
    case Some(sig) -> {
      if not sig.isIface {
        return None
      }
      implBridgeFromSlotJvm(targetClass, target, sig.params, sig.ret)
    }
  }
}

// The descriptor of the abstract method `name` (with `arity` parameters) of the
// extern interface `javaFqn`, read from its class metadata: the slot an
// `impl <ExternInterface>` method must be reachable through. A generic
// interface (`MethodDescriptor.Marshaller<T>`) erases `T` to `Object` there,
// so the impl method (which spells the concrete type) needs a bridge. None
// when the class is not on the reference path or the name is overloaded at
// that arity.
record ExternSlotJvm {
  params: List[JvmType]
  ret: JvmType
}

func externIfaceSlotJvm(autoFfi: in AutoFfiCtx, javaFqn: in String, target: in LFunc): Option[ExternSlotJvm] {
  match loadClass(autoFfi, javaFqn) {
    case None -> None
    case Some(ci) -> {
      val arity = target.params.count
      val ownDescriptor = buildDescriptor(target.params, target.ret)
      val candidates: List[ClassMethod] = newList()
      for m in ci.methods {
        if m.name == target.name and m.isAbstract and not m.isStatic and parseDescriptorParams(m.descriptor).count == arity {
          candidates.add(m)
        }
      }
      for m in candidates {
        if m.descriptor == ownDescriptor {
          return None
        }
      }
      if candidates.count == 0 {
        return None
      }
      if candidates.count > 1 {
        // Dispatch through the interface reaches one of several overloads and
        // none has the impl method's own descriptor: a bridge to a guessed one
        // would be an AbstractMethodError or a wrong call at run time.
        panic(
          "error[J013]: cannot bridge `impl " + javaFqn + "` method '" + target.name + "': " + candidates.count.toString() +
            " abstract overloads of that name take " +
            arity.toString() +
            " parameters and the impl method's descriptor " +
            ownDescriptor +
            " matches none of them; spell the parameter and return types of one overload exactly"
        )
      }
      val m = candidates[0]
      val params: List[JvmType] = newList()
      for pd in parseDescriptorParams(m.descriptor) {
        params.add(descStrToJvmType(pd))
      }
      val slotRet = descStrToJvmType(returnDescFromMethodDesc(m.descriptor))
      var hasShortArray = isShortArrayJvm(slotRet)
      for sp in params {
        if isShortArrayJvm(sp) {
          hasShortArray = true
        }
      }
      if hasShortArray {
        // Lyric has no `Short` element, so the member cannot read or build the host's `short[]`; the bridge to the slot would cast an `int[]`
        // to a `short[]` and fail at run time (D1436).
        panic(
          "error[J015]: `impl " + javaFqn + "` method '" + target.name + "' takes or returns a `short[]` (slot descriptor " + m.descriptor +
            "), which Lyric has no element type for; declare the interface's own types and convert in an ordinary function"
        )
      }
      Some(value = ExternSlotJvm(params = params, ret = slotRet))
    }
  }
}

func implBridgeFromSlotJvm(
  targetClass: in String, target: in LFunc, slotParams: in List[JvmType], slotRet: in JvmType
): Option[LFunc] {
  if slotParams.count != target.params.count {
    return None
  }
  var differs = typeDescriptor(slotRet) != typeDescriptor(target.ret)
  var castable = true
  var i = 0
  while i < target.params.count {
    if typeDescriptor(slotParams[i]) != typeDescriptor(target.params[i]) {
      differs = true
      // A reference slot (an erased generic parameter) reached by a primitive-typed impl
      // parameter is unboxed; any other difference must be a reference-to-reference cast.
      if not (isReferenceJvm(slotParams[i]) and (isReferenceJvm(target.params[i]) or isPrimitiveJvm(target.params[i]))) {
        castable = false
      }
    }
    i = i + 1
  }
  if typeDescriptor(slotRet) != typeDescriptor(target.ret) and not (isReferenceJvm(slotRet) and (isReferenceJvm(target.ret) or isPrimitiveJvm(target.ret))) {
    castable = false
  }
  if not differs or not castable {
    return None
  }
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  var local = 1
  var pi = 0
  while pi < target.params.count {
    insns.add(bridgeLoadInsnJvm(slotParams[pi], local))
    if typeDescriptor(slotParams[pi]) != typeDescriptor(target.params[pi]) {
      if isPrimitiveJvm(target.params[pi]) {
        val _ = emitUnboxObjectTo(insns, target.params[pi])
      } else {
        match bridgeCastTargetJvm(target.params[pi]) {
          case Some(c) -> insns.add(LCheckcast(className = c))
          case None -> ()
        }
      }
    }
    local = local + bridgeSlotWidthJvm(slotParams[pi])
    pi = pi + 1
  }
  insns.add(LInvokevirtual(owner = targetClass, name = target.name, params = target.params, ret = target.ret))
  if isPrimitiveJvm(target.ret) and isReferenceJvm(slotRet) {
    // The impl method returns a primitive where the erased slot returns `Object`: box it as
    // its own type, as every read of an erased generic slot unboxes it.
    boxForErasedSlot(insns, target.ret, JVoid)
  }
  insns.add(bridgeReturnInsnJvm(slotRet))
  Some(
    value = LFunc(
      flags = 0x1041,
      name = target.name,
      params = slotParams,
      ret = slotRet,
      insns = insns,
      maxStack = 0,
      maxLocals = 0
    )
  )
}

/// The type and the value a per-value class names (`Ring__V3`: `Ring` over 3); the value is -1 for any other name and for a class over
/// more than one value, which the AST lowering keeps.
record PerValueClass {
  base: String
  value: Int
}

func perValueClass(owner: in String): PerValueClass {
  val none = PerValueClass(base = owner, value = -1)
  match owner.indexOf("__V") {
    case None -> none
    case Some(cut) -> {
      val digits = owner.substring(cut + 3, owner.length - cut - 3)
      if cut == 0 or digits.length == 0 or contains(digits, "__V") {
        return none
      }
      var i = 0
      var n = 0
      while i < digits.length {
        val ch = digits[i]
        if ch < '0' or ch > '9' {
          return none
        }
        n = n * 10 + (ch.toInt() - '0'.toInt())
        i = i + 1
      }
      PerValueClass(base = owner.substring(0, cut), value = n)
    }
  }
}

/// The member `name` of the protected type `owner` lowered from the typed IR, tried before the AST lowering (docs/70 phase 4b part 21,
/// D1125): the descriptor is the AST lowering's, derived without the body (`lowerProtectedMethod`'s own derivation), and the member
/// holds the instance monitor (`ACC_SYNCHRONIZED`, #7363) as the AST path's does.  None when the AST lowering is to run.
func tirFirstProtectedMember(
  tir: in List[TirLower.TirUnitInput],
  env: in TirLower.TirLowerEnv,
  owner: in String,
  name: in String,
  params: in List[Param],
  retOpt: in Option[TypeExpr],
  pkgName: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): Option[LFunc] {
  // A protected type over a value is a class per value (`Ring__V3`), whose members the AST lowering emits; the typed IR has the one generic
  // member (`Ring.push`), which the calls of a class per value are linked to (`TirLower`, D1262).
  if tir.count == 0 {
    return None
  }
  val perValue = perValueClass(owner)
  if perValue.value < 0 and contains(owner, "__V") {
    return None
  }
  val retTy = match retOpt {
    case Some(te) -> typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
    case None -> JVoid
  }
  val realParams = stripLeadingSelfParam(params)
  val paramTypes = holderAwareParamTypes(realParams, pkgName, true, typeParams, externTypes)
  val lowered = if perValue.value >= 0 {
    TirLower.tirTryProtectedMemberAt(tir[0], env, perValue.base, name, paramTypes, retTy, perValue.value)
  } else {
    TirLower.tirTryProtectedMember(tir[0], env, owner, name, paramTypes, retTy)
  }
  match lowered {
    case Some(f) -> Some(
      value = LFunc(
        flags = 0x0021,
        name = f.name,
        params = f.params,
        ret = f.ret,
        insns = f.insns,
        maxStack = f.maxStack,
        maxLocals = f.maxLocals
      )
    )
    case None -> None
  }
}

// Build a protected-type class as a record-shaped `LPRecord`: data fields plus
// the entry / helper methods as instance methods.  This mirrors the MSIL
// backend (`lowerProtectedMsil`), which also emits protected types as records.
// Every member is `synchronized` on the instance (see the PMEntry arm), which
// is the mutual exclusion §7.5 requires (#7363).  The
// record shape is required so the field-args constructor matches how protected
// types are constructed (`TokenBucket(field = …, …)`), unlike the no-arg
// `lowerProtected` Path-A constructor.
func buildProtected(
  decl: in ProtectedTypeDecl,
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  implementsIfaces: in List[String],
  tir: in List[TirLower.TirUnitInput],
  tirEnv: in TirLower.TirLowerEnv,
): LPackageItem {
  val className = pkgName + "/" + decl.name
  val typeParams = genericParamNames(decl.generics)
  val fields: List[LField] = newList()
  val methods: List[LFunc] = newList()
  var mi = 0
  while mi < decl.members.count {
    match decl.members[mi] {
      case PMField(pf) -> {
        match pf {
          case PFVar(name, ty, _, _, _, _) -> fields.add(
            LField(
              flags = 0x0001,
              name = name,
              fieldType = unitStorageType(
                typeExprToJvmErasedExtern(
                  ty,
                  pkgName,
                  typeParams,
                  externTypes
                )
              )
            )
          )
          case PFLet(name, ty, _, _, _, _) -> fields.add(
            LField(
              flags = 0x0001,
              name = name,
              fieldType = unitStorageType(
                typeExprToJvmErasedExtern(
                  ty,
                  pkgName,
                  typeParams,
                  externTypes
                )
              )
            )
          )
          case PFImmutable(f) -> fields.add(
            LField(
              flags = 0x0001,
              name = f.name,
              fieldType = unitStorageType(
                typeExprToJvmErasedExtern(f.ty, pkgName, typeParams, externTypes)
              )
            )
          )
        }
      }
      case PMEntry(ed) -> {
        // ACC_PUBLIC | ACC_SYNCHRONIZED: every `entry` and `func` holds the
        // instance monitor for its whole body (reentrant, released on an
        // exception), the JVM counterpart of MSIL's Monitor.Enter/Exit
        // wrapper.  Without it concurrent entries lost updates (#7363).
        match tirFirstProtectedMember(tir, tirEnv, decl.name, ed.name, ed.params, ed.ret, pkgName, typeParams, externTypes) {
          case Some(f) -> methods.add(f)
          case None -> methods.add(
            lowerProtectedMethod(
              className,
              0x0021,
              ed.name,
              ed.params,
              ed.ret,
              ed.body,
              ed.annotations,
              pkgName,
              funcSigs,
              caseFields,
              ctors,
              externTypes,
              autoFfi,
              moduleVals,
              configFieldTypes,
              opaqueTypes,
              closureAcc,
              usedRuntimeHelpers,
              importsStdString,
              typeParams
            )
          )
        }
      }
      case PMFunc(fn) -> {
        match fn.body {
          case Some(b) -> {
            match tirFirstProtectedMember(tir, tirEnv, decl.name, fn.name, fn.params, fn.ret, pkgName, typeParams, externTypes) {
              case Some(f) -> methods.add(f)
              case None -> methods.add(
                lowerProtectedMethod(
                  className,
                  0x0021,
                  fn.name,
                  fn.params,
                  fn.ret,
                  b,
                  fn.annotations,
                  pkgName,
                  funcSigs,
                  caseFields,
                  ctors,
                  externTypes,
                  autoFfi,
                  moduleVals,
                  configFieldTypes,
                  opaqueTypes,
                  closureAcc,
                  usedRuntimeHelpers,
                  importsStdString,
                  typeParams
                )
              )
            }
          }
          case None -> ()
        }
      }
      case PMInvariant(_) -> ()
    }
    mi = mi + 1
  }
  LPRecord(
    rec = LRecord(className = className, fields = fields, methods = methods, implementsIfaces = implementsIfaces)
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §10c. Wire topological sort (JVM) — mirrors MSIL `wireTopoSortMsil`.
// ─────────────────────────────────────────────────────────────────────────────
// Result of wire topological sort.
union WireTopoResult {
  case WTRSorted(members: List[WireMember])
  case WTRCycle(path: List[String])
}

// Extract the set of wire member names that an expression directly references.
func wireExprDepsJvm(e: in Expr, knownNames: in Map[String, Bool], acc: in List[String]): Unit {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        val name = path.segments[0]
        if knownNames.containsKey(name) {
          acc.add(name)
        }
      }
    }
    case ECall(fn, args) -> {
      // A call head that names a List-typed wire member (knownNames value
      // false) is really the element TYPE's constructor — the common
      // `contributes[Route] home = Route(path = "/")` shape, where the
      // synthesised collection shares the type's name.  Counting it as a
      // dependency manufactures a false entry→collection→entry cycle
      // (spurious W0001).  Mirrors wireExprDepsMsil.
      val skipFn = match fn.kind {
        case EPath(p) -> {
          if p.segments.count == 1 {
            match mapGet(knownNames, p.segments[0]) {
              case Some(callable) -> not callable
              case None -> false
            }
          } else {
            false
          }
        }
        case _ -> false
      }
      if not skipFn {
        wireExprDepsJvm(fn, knownNames, acc)
      }
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case CAPositional(expr) -> wireExprDepsJvm(expr, knownNames, acc)
          case CANamed(_, value, _) -> wireExprDepsJvm(value, knownNames, acc)
        }
        ai = ai + 1
      }
    }
    case EMember(receiver, _) -> wireExprDepsJvm(receiver, knownNames, acc)
    case EList(exprs) -> {
      var li = 0
      while li < exprs.count {
        wireExprDepsJvm(exprs[li], knownNames, acc)
        li = li + 1
      }
    }
    case ETuple(exprs) -> {
      var ti = 0
      while ti < exprs.count {
        wireExprDepsJvm(exprs[ti], knownNames, acc)
        ti = ti + 1
      }
    }
    case EBlock(block) -> wireBlockDepsJvm(block, knownNames, acc)
    case EIf(cond, thenBranch, elseBranch, _) -> {
      wireExprDepsJvm(cond, knownNames, acc)
      wireExprOrBlockDepsJvm(thenBranch, knownNames, acc)
      match elseBranch {
        case Some(eb) -> wireExprOrBlockDepsJvm(eb, knownNames, acc)
        case None -> ()
      }
    }
    case EParen(inner) -> wireExprDepsJvm(inner, knownNames, acc)
    case EBinop(_, lhs, rhs) -> {
      wireExprDepsJvm(lhs, knownNames, acc)
      wireExprDepsJvm(rhs, knownNames, acc)
    }
    case EPrefix(_, operand) -> wireExprDepsJvm(operand, knownNames, acc)
    case _ -> ()
  }
}

func wireExprOrBlockDepsJvm(eob: in ExprOrBlock, knownNames: in Map[String, Bool], acc: in List[String]): Unit {
  match eob {
    case EOBExpr(expr) -> wireExprDepsJvm(expr, knownNames, acc)
    case EOBBlock(block) -> wireBlockDepsJvm(block, knownNames, acc)
  }
}

func wireBlockDepsJvm(block: in Block, knownNames: in Map[String, Bool], acc: in List[String]): Unit {
  var si = 0
  while si < block.statements.count {
    wireStmtDepsJvm(block.statements[si], knownNames, acc)
    si = si + 1
  }
}

func wireStmtDepsJvm(s: in Statement, knownNames: in Map[String, Bool], acc: in List[String]): Unit {
  match s.kind {
    case SExpr(expr) -> wireExprDepsJvm(expr, knownNames, acc)
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> wireExprDepsJvm(init, knownNames, acc)
        case LBLet(_, _, init) -> wireExprDepsJvm(init, knownNames, acc)
        case LBVar(_, _, initOpt) -> match initOpt {
          case Some(init) -> wireExprDepsJvm(init, knownNames, acc)
          case None -> ()
        }
      }
    }
    case SAssign(target, _, value) -> {
      wireExprDepsJvm(target, knownNames, acc)
      wireExprDepsJvm(value, knownNames, acc)
    }
    case SReturn(valOpt) -> match valOpt { case Some(e) -> wireExprDepsJvm(e, knownNames, acc); case None -> () }
    case _ -> ()
  }
}

// Extract the init expression from a WireMember (None for members with no init).
func wireMemberInitJvm(m: in WireMember): Option[Expr] {
  match m {
    case WMSingleton(_, _, init, _) -> Some(value = init)
    case WMLocal(_, _, init, _) -> Some(value = init)
    case WMScoped(_, _, _, init, _) -> Some(value = init)
    case WMBind(_, provider, _) -> Some(value = provider)
    case WMProvided(_, _, _) -> None
    case WMExpose(_, _) -> None
    // docs/58 (D121) members are rewritten away by Lyric.WireExpand before
    // codegen; they carry no init at this stage.
    case _ -> None
  }
}

// True when the member's declared type is List[…] — i.e. it can hold a
// synthesised contributes collection and can never be a call head.
// Mirrors wireMemberIsListTypedMsil.
func wireMemberIsListTypedJvm(m: in WireMember): Bool {
  val tyOpt: Option[TypeExpr] = match m {
    case WMSingleton(_, ty, _, _) -> Some(value = ty)
    case WMLocal(_, ty, _, _) -> ty
    case WMScoped(_, _, ty, _, _) -> Some(value = ty)
    case _ -> None
  }
  match tyOpt {
    case Some(t) -> match t.kind { case TGenericApp(head, _) -> lastSegment(head) == "List"; case _ -> false }
    case None -> false
  }
}

// Name of a WireMember, or "" for unnamed members.
func wireMemberNameJvm(m: in WireMember): String {
  match m {
    case WMSingleton(name, _, _, _) -> name
    case WMLocal(name, _, _, _) -> name
    case WMScoped(_, name, _, _, _) -> name
    case WMBind(iface, _, _) -> match iface.kind { case TRef(path) -> lastSegment(path); case _ -> "__bind" }
    case WMProvided(name, _, _) -> name
    case WMExpose(name, _) -> name
    case WMContributes(_, name, _, _, _, _, _) -> name
    case _ -> ""
  }
}

// Topologically sort wire members using Kahn's BFS algorithm.  Returns
// WTRSorted with members in dependency order, or WTRCycle when a cycle exists.
// WMExpose members share names with the WMSingleton/WMLocal they expose and
// have no init expression, so they are excluded from the graph and appended
// after sorting to avoid duplicate-key crashes and false cycle detection.
func wireTopoSortJvm(members: in List[WireMember]): WireTopoResult {
  val sortable: List[WireMember] = newList()
  val exposeMembers: List[WireMember] = newList()
  var sep = 0
  while sep < members.count {
    match members[sep] {
      case WMExpose(_, _) -> exposeMembers.add(members[sep])
      case _ -> sortable.add(members[sep])
    }
    sep = sep + 1
  }

  // knownNames value is false for List-typed members (synthesised
  // contributes collections): wireExprDepsJvm uses it to skip call-head
  // "references" to them (the element type's constructor).
  val nameToIdx: Map[String, Int] = newMap()
  val knownNames: Map[String, Bool] = newMap()
  var i = 0
  while i < sortable.count {
    val n = wireMemberNameJvm(sortable[i])
    if n.length > 0 and not nameToIdx.containsKey(n) {
      nameToIdx.add(n, i)
      knownNames.add(n, not wireMemberIsListTypedJvm(sortable[i]))
    }
    i = i + 1
  }

  val depsOf: Map[String, List[String]] = newMap()
  var j = 0
  while j < sortable.count {
    val n = wireMemberNameJvm(sortable[j])
    val initDeps: List[String] = newList()
    match wireMemberInitJvm(sortable[j]) {
      case Some(e) -> {
        val raw: List[String] = newList()
        wireExprDepsJvm(e, knownNames, raw)
        var di = 0
        while di < raw.count {
          if raw[di] != n {
            initDeps.add(raw[di])
          }
          di = di + 1
        }
      }
      case None -> ()
    }
    if not depsOf.containsKey(n) {
      depsOf.add(n, initDeps)
    }
    j = j + 1
  }

  val inDegree: Map[String, Int] = newMap()
  var k = 0
  while k < sortable.count {
    val n = wireMemberNameJvm(sortable[k])
    if not inDegree.containsKey(n) {
      inDegree.add(n, 0)
    }
    k = k + 1
  }
  var m2 = 0
  while m2 < sortable.count {
    match wireMemberInitJvm(sortable[m2]) {
      case None -> ()
      case Some(_) -> {
        val n = wireMemberNameJvm(sortable[m2])
        match mapGet(depsOf, n) {
          case Some(dList) -> {
            val seen: Map[String, Bool] = newMap()
            var di = 0
            while di < dList.count {
              val dep = dList[di]
              if not seen.containsKey(dep) {
                seen.add(dep, true)
                match mapGet(inDegree, n) {
                  case Some(cur) -> {
                    inDegree.remove(n)
                    inDegree.add(n, cur + 1)
                  }
                  case None -> inDegree.add(n, 1)
                }
              }
              di = di + 1
            }
          }
          case None -> ()
        }
      }
    }
    m2 = m2 + 1
  }

  val queue: List[String] = newList()
  var qi = 0
  while qi < sortable.count {
    val n = wireMemberNameJvm(sortable[qi])
    match mapGet(inDegree, n) {
      case Some(deg) -> {
        if deg == 0 {
          queue.add(n)
        }
      }
      case None -> queue.add(n)
    }
    qi = qi + 1
  }

  val sortedNames: List[String] = newList()
  var head = 0
  while head < queue.count {
    val current = queue[head]
    sortedNames.add(current)
    var ri = 0
    while ri < sortable.count {
      val rn = wireMemberNameJvm(sortable[ri])
      match mapGet(depsOf, rn) {
        case Some(dList) -> {
          var found = false
          var dj = 0
          while dj < dList.count {
            if dList[dj] == current {
              found = true
            }
            dj = dj + 1
          }
          if found {
            match mapGet(inDegree, rn) {
              case Some(deg) -> {
                val newDeg = deg - 1
                inDegree.remove(rn)
                inDegree.add(rn, newDeg)
                if newDeg == 0 {
                  queue.add(rn)
                }
              }
              case None -> ()
            }
          }
        }
        case None -> ()
      }
      ri = ri + 1
    }
    head = head + 1
  }

  if sortedNames.count < sortable.count {
    val sortedSet: Map[String, Bool] = newMap()
    var si = 0
    while si < sortedNames.count {
      sortedSet.add(sortedNames[si], true)
      si = si + 1
    }
    val cyclePath: List[String] = newList()
    var ci = 0
    while ci < sortable.count {
      val cn = wireMemberNameJvm(sortable[ci])
      if not sortedSet.containsKey(cn) {
        cyclePath.add(cn)
      }
      ci = ci + 1
    }
    return WTRCycle(path = cyclePath)
  }

  val sorted: List[WireMember] = newList()
  var sni = 0
  while sni < sortedNames.count {
    val sn = sortedNames[sni]
    match mapGet(nameToIdx, sn) {
      case Some(idx) -> sorted.add(sortable[idx])
      case None -> ()
    }
    sni = sni + 1
  }
  var ei = 0
  while ei < exposeMembers.count {
    sorted.add(exposeMembers[ei])
    ei = ei + 1
  }
  WTRSorted(members = sorted)
}

// The wire `decl` as `LWire` from its typed-IR initialisers (`tirWireInits`, which has already agreed the field types with the AST's).
func wireFromTir(
  decl: in WireDecl, className: in String, tw: in TirLower.TirWireInits, unit: in TirLower.TirUnitInput
): LWire {
  val exposes: List[String] = newList()
  for m in decl.members {
    match m {
      case WMExpose(n, _) -> exposes.add(n)
      case _ -> ()
    }
  }
  val providedParams: List[LWireParam] = newList()
  for p in tw.provided {
    providedParams.add(LWireParam(name = p.name, valType = p.valTy))
  }
  val bindings: List[LWireBinding] = newList()
  for b in tw.bindings {
    bindings.add(LWireBinding(name = b.name, valType = b.valTy, insns = newList(), tempSlots = 0, lowered = Some(value = b.fn)))
  }
  unit.census.wiresLowered.add(decl.name)
  LWire(className = className, providedParams = providedParams, bindings = bindings, exposes = exposes)
}

// The JVM type of each member of `decl` the AST gives a declared type, by the member's name (a `bind` by its interface's simple name): the
// types the registered accessor signatures and the call sites use, which the typed IR's field types must agree with (`tirWireInits`).  A member
// the AST gives no declared type (an unannotated `val`) has no entry: its field is private to the wire class and nothing outside it reads it.
func wireAstTypes(decl: in WireDecl, pkgName: in String): Map[String, JvmType] {
  val astTys: Map[String, JvmType] = newMap()
  for m in decl.members {
    match m {
      case WMProvided(n, te, _) -> astTys.add(n, typeExprToJvm(te, pkgName))
      case WMSingleton(n, te, _, _) -> astTys.add(n, typeExprToJvm(te, pkgName))
      case WMLocal(n, Some(te), _, _) -> astTys.add(n, typeExprToJvm(te, pkgName))
      case WMBind(iface, _, _) -> {
        val bindName = match iface.kind { case TRef(path) -> lastSegment(path); case _ -> "__bind" }
        astTys.add(bindName, typeExprToJvm(iface, pkgName))
      }
      case _ -> ()
    }
  }
  astTys
}

// Build a wire-block DI factory class.  Each `singleton` / `local` binding's
// initialiser is lowered to instructions that push the constructed value (no
// return); `lowerWire` emits a private static field per binding, a `bootstrap()`
// that runs every binding initialiser then `putstatic`s it, and a public static
// accessor for each `expose`d binding.  A binding initialiser may reference an
// earlier binding by name — the shared `wireCtx` resolves such a reference to a
// `getstatic` on the wire class so the dependency graph wires up in order.
// Also handles WMProvided (@provided params become bootstrap() arguments stored
// to private static fields) and WMBind (registers interface → provider mapping).
func buildWire(
  decl: in WireDecl,
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  tir: in List[TirLower.TirUnitInput],
  tirEnv: in TirLower.TirLowerEnv,
): LWire {
  val className = pkgName + "/" + decl.name
  // The typed IR's initialisers first (D1444): when every member lowers from it, and the field types it gives are the ones the call sites'
  // registered signatures use, the whole wire is emitted from it and no initialiser is lowered from the AST.
  val tirWire = if tir.count > 0 { TirLower.tirWireInits(tir[0], tirEnv, decl.name, wireAstTypes(decl, pkgName)) } else { None }
  match tirWire {
    case Some(tw) -> return wireFromTir(decl, className, tw, tir[0])
    case None -> ()
  }
  val bindings: List[LWireBinding] = newList()
  val exposes: List[String] = newList()
  val providedParams: List[LWireParam] = newList()
  // Track binding name → static-field type so a later binding referencing an
  // earlier one resolves to `getstatic <wire>.<name>`.
  val bindingTypes: Map[String, JvmType] = newMap()

  // Topologically sort members so init-expression dependencies always refer to
  // fields that have already been stored (mirrors `wireTopoSortMsil` in the MSIL
  // backend).  A cycle produces W0001.
  val sortedMembers: List[WireMember] = match wireTopoSortJvm(decl.members) {
    case WTRSorted(sm) -> sm
    case WTRCycle(path) -> {
      val cycleStr = if path.count > 0 { path[0] } else { "<unknown>" }
      panic("internal error: wire '" + decl.name + "' has a dependency cycle involving " + cycleStr + "; the type checker reports it as T0235 before codegen")
    }
  }

  // Pre-pass: collect @provided members so their types are in bindingTypes before
  // the main loop processes bindings that may reference them.
  // Iterate `decl.members` (declaration order), not the topo-sorted list: the
  // bootstrap-descriptor registration elsewhere scans declaration order, so
  // both passes share one source of truth for the param order (#5287).
  var ppi = 0
  while ppi < decl.members.count {
    match decl.members[ppi] {
      case WMProvided(pname, pty, _) -> {
        val bty = typeExprToJvm(pty, pkgName)
        providedParams.add(LWireParam(name = pname, valType = bty))
        // Register in bindingTypes so later init expressions that reference `pname`
        // resolve to `getstatic <wire>.<pname>` (the field that bootstrap() stores to).
        if not bindingTypes.containsKey(pname) {
          bindingTypes.add(pname, bty)
        }
      }
      case _ -> ()
    }
    ppi = ppi + 1
  }

  var mi = 0
  while mi < sortedMembers.count {
    match sortedMembers[mi] {
      case WMProvided(_, _, _) -> {
        // Already captured into providedParams in the pre-pass.  No binding insns
        // needed — lowerWire stores the bootstrap param to the field directly.
      }
      case WMSingleton(name, ty, init, _) -> {
        val bty = typeExprToJvm(ty, pkgName)
        val initInsns: List[LInsn] = newList()
        val tempSlots = lowerWireBindingInit(
          className,
          bindingTypes,
          pkgName,
          funcSigs,
          caseFields,
          ctors,
          externTypes,
          autoFfi,
          moduleVals,
          configFieldTypes,
          opaqueTypes,
          closureAcc,
          usedRuntimeHelpers,
          importsStdString,
          initInsns,
          init,
          bty
        )
        bindings.add(LWireBinding(name = name, valType = bty, insns = initInsns, tempSlots = tempSlots))
        if not bindingTypes.containsKey(name) {
          bindingTypes.add(name, bty)
        }
      }
      case WMLocal(name, tyOpt, init, _) -> {
        val bty = match tyOpt { case Some(t) -> typeExprToJvm(t, pkgName); case None -> JRef(className = "java/lang/Object") }
        val initInsns: List[LInsn] = newList()
        val tempSlots = lowerWireBindingInit(
          className,
          bindingTypes,
          pkgName,
          funcSigs,
          caseFields,
          ctors,
          externTypes,
          autoFfi,
          moduleVals,
          configFieldTypes,
          opaqueTypes,
          closureAcc,
          usedRuntimeHelpers,
          importsStdString,
          initInsns,
          init,
          bty
        )
        bindings.add(LWireBinding(name = name, valType = bty, insns = initInsns, tempSlots = tempSlots))
        if not bindingTypes.containsKey(name) {
          bindingTypes.add(name, bty)
        }
      }
      case WMBind(iface, provider, _) -> {
        // WMBind registers the provider expression as the resolution of the interface.
        // The binding is stored under the interface's simple name as a static field.
        val ifaceName = match iface.kind { case TRef(path) -> lastSegment(path); case _ -> "__bind" }
        val bty = typeExprToJvm(iface, pkgName)
        val initInsns: List[LInsn] = newList()
        val tempSlots = lowerWireBindingInit(
          className,
          bindingTypes,
          pkgName,
          funcSigs,
          caseFields,
          ctors,
          externTypes,
          autoFfi,
          moduleVals,
          configFieldTypes,
          opaqueTypes,
          closureAcc,
          usedRuntimeHelpers,
          importsStdString,
          initInsns,
          provider,
          bty
        )
        bindings.add(LWireBinding(name = ifaceName, valType = bty, insns = initInsns, tempSlots = tempSlots))
        if not bindingTypes.containsKey(ifaceName) {
          bindingTypes.add(ifaceName, bty)
        }
      }
      case WMExpose(name, _) -> exposes.add(name)
      case WMScoped(_, _, _, _, _) -> {
        // ThreadLocal-backed scoping deferred to #2972; not lowered until then.
      }
      case _ -> {
        // WMContributes / WMInclude / WMOverridable / WMConfigInst (docs/58,
        // D121) are rewritten into plain members by Lyric.WireExpand before
        // codegen.  Seeing one here means the expander did not run.
        panic(
          "Jvm.Codegen: wire '" + decl.name + "' still contains a docs/58 template member at codegen time; " +
            "Lyric.WireExpand.expandFile must run before lowering."
        )
      }
    }
    mi = mi + 1
  }
  LWire(className = className, providedParams = providedParams, bindings = bindings, exposes = exposes)
}

// Lower a wire-binding initialiser so it pushes the constructed value (no return
// instruction).  Binding cross-references resolve to `getstatic` on the wire
// class via `bindingTypes`; everything else lowers through the normal expression
// path.
func lowerWireBindingInit(
  className: in String,
  bindingTypes: in Map[String, JvmType],
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  insns: in List[LInsn],
  init: in Expr,
  expectedTy: in JvmType,
): Int {
  // A bare reference to an already-declared binding resolves to a `getstatic`
  // on the wire class; everything else lowers through the normal expression
  // path.
  var refName = ""
  match init.kind {
    case EPath(path) -> {
      refName = lastSegment(path)
    }
    case _ -> ()
  }
  if refName != "" and bindingTypes.containsKey(refName) {
    val fty = match mapGet(bindingTypes, refName) { case Some(t) -> t; case None -> JRef(className = "java/lang/Object") }
    insns.add(LGetstatic(owner = className, name = refName, t = fty))
    0
  } else {
    // A lambda in a wire-binding initialiser registers its synthesised closure
    // inner class into the package-shared accumulator (#2864), so it emits
    // `<pkg>$Lambda$<n>` into the package output and works end-to-end.
    // #6393: a wire-binding init has no reachable file-scoped alias table at
    // this call site — out of scope for now (see `FuncCtx.aliasTargets`).
    val noAliasTargets: Map[String, TypeExpr] = newMap()
    val ctx0 = makeFuncCtx(
      pkgName,
      className,
      funcSigs,
      caseFields,
      ctors,
      externTypes,
      autoFfi,
      expectedTy,
      moduleVals,
      configFieldTypes,
      opaqueTypes,
      closureAcc,
      usedRuntimeHelpers,
      importsStdString,
      noAliasTargets
    )
    // #5013: an earlier binding referenced from a *nested* expression position
    // (e.g. `contents = widget` as a named constructor argument, not the bare
    // top-level init handled above) must also resolve to `getstatic` on the
    // wire class — otherwise it falls through to the module-val / null
    // fallback in `lowerExpr`'s `EPath` handling.
    val ctx = withWireBinding(ctx0, className, bindingTypes)
    val ty = lowerExpr(ctx, insns, init)
    coerceArgTo(insns, ty, expectedTy)
    ctx.slotTicker.count
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §11. Package codegen — main entry point.
// ─────────────────────────────────────────────────────────────────────────────
// Join path segments with "/" to form the JVM binary name.
func segmentsToJvmPath(segs: in List[String]): String {
  joinSegments(segs, "/")
}

// Determine whether a function is the JVM entry point:
// name="main" with no parameters, or with a single `slice[String]`
// argv parameter (both Lyric entry-point conventions, #3303).
func isMainFunc(decl: in FunctionDecl): Bool {
  if decl.name != "main" {
    return false
  }
  if decl.params.count == 0 {
    return true
  }
  decl.params.count == 1 and mainParamIsStringSlice(decl.params[0].ty)
}

// True when a `main` parameter is `slice[String]` (the argv shape).
func mainParamIsStringSlice(te: in TypeExpr): Bool {
  match te.kind {
    case TSlice(elem) -> {
      match elem.kind {
        case TRef(path) -> path.segments.count == 1 and path.segments[0] == "String"
        case _ -> false
      }
    }
    case TParen(inner) -> mainParamIsStringSlice(inner)
    case _ -> false
  }
}

// Emit `System.setOut(new PrintStream(new FileOutputStream(FileDescriptor.<fd>), true, StandardCharsets.UTF_8))`
// (or `setErr`) — see `emitConsoleUtf8Setup`'s doc for why this lives in the
// JVM-main wrapper rather than `Std.ConsoleHost`.
func emitSetUtf8Stream(insns: in List[LInsn], fdField: in String, setter: in String): Unit {
  val psPs: List[JvmType] = newList()
  psPs.add(JRef(className = "java/io/OutputStream"))
  psPs.add(JBoolean)
  psPs.add(JRef(className = "java/nio/charset/Charset"))
  val fosPs: List[JvmType] = newList()
  fosPs.add(JRef(className = "java/io/FileDescriptor"))
  val setterPs: List[JvmType] = newList()
  setterPs.add(JRef(className = "java/io/PrintStream"))
  insns.add(LNew(className = "java/io/PrintStream"))
  insns.add(LDup)
  insns.add(LNew(className = "java/io/FileOutputStream"))
  insns.add(LDup)
  insns.add(
    LGetstatic(owner = "java/io/FileDescriptor", name = fdField, t = JRef(className = "java/io/FileDescriptor"))
  )
  insns.add(LInvokespecial(owner = "java/io/FileOutputStream", name = "<init>", params = fosPs, ret = JVoid))
  insns.add(LIconst(v = 1))
  insns.add(
    LGetstatic(
      owner = "java/nio/charset/StandardCharsets",
      name = "UTF_8",
      t = JRef(className = "java/nio/charset/Charset")
    )
  )
  insns.add(LInvokespecial(owner = "java/io/PrintStream", name = "<init>", params = psPs, ret = JVoid))
  insns.add(LInvokestatic(owner = "java/lang/System", name = setter, params = setterPs, ret = JVoid))
}

// Replace `System.out`/`System.err` with `PrintStream`s hard-wired to UTF-8
// (#7513): the JDK's default `System.out`/`err` encode through the platform
// default charset, which is ASCII under a C/POSIX locale (common in
// containers/CI), turning every non-ASCII `println`/`print`/`Std.Console
// .error` byte into `?`. `--target dotnet` never has this problem (.NET's
// console writers are UTF-8 regardless of locale), so this is JVM-only.
//
// Emitted once, as the very first instructions of the synthesized JVM
// `public static void main(String[])` wrapper below — the sole entry point
// per runnable JVM bundle (`hasMain`'s own doc comment) — rather than as a
// per-call encoding fix in `println`/`print` codegen (`04_calls.l`) or in
// `Std.ConsoleHost` (`console_host.l`). `println`/`print`'s builtin
// lowering and `hostConsoleWrite{,Line}`/`hostConsoleErrorWriteLine`/
// `hostConsoleWriteBytes` all read the `System.out`/`err` STATIC FIELD at
// the point they run, so replacing the field once, before any of those
// call sites can execute, fixes every text-output path with no change to
// their own codegen — and keeps `hostConsoleWriteBytes`'s raw byte writes
// on the exact same `PrintStream` instance as the text writers, so
// interleaved text and byte output stay in wire order (the two already
// share one field; this only changes what the field points at).
func emitConsoleUtf8Setup(insns: in List[LInsn]): Unit {
  emitSetUtf8Stream(insns, "out", "setOut")
  emitSetUtf8Stream(insns, "err", "setErr")
}

// ── Async generator detection ─────────────────────────────────────────────────
func exprContainsYield(e: in Expr): Bool {
  match e.kind {
    case EYield(_) -> true
    case EAwait(inner) -> exprContainsYield(inner)
    case ESpawn(inner) -> exprContainsYield(inner)
    case EParen(inner) -> exprContainsYield(inner)
    case ETry(inner) -> exprContainsYield(inner)
    case EPropagate(inner) -> exprContainsYield(inner)
    case EOld(inner) -> exprContainsYield(inner)
    case EPrefix(_, inner) -> exprContainsYield(inner)
    case EBinop(_, l, r) -> exprContainsYield(l) or exprContainsYield(r)
    case EAssign(t, _, v) -> exprContainsYield(t) or exprContainsYield(v)
    case EBlock(blk) -> blockContainsYield(blk)
    case EUnsafe(blk) -> blockContainsYield(blk)
    case EIf(cond, thn, els, _) -> {
      if exprContainsYield(cond) {
        return true
      }
      if eobContainsYield(thn) {
        return true
      }
      match els {
        case Some(e2) -> eobContainsYield(e2)
        case None -> false
      }
    }
    case EMatch(scrut, arms) -> {
      if exprContainsYield(scrut) {
        return true
      }
      var i = 0
      while i < arms.count {
        if eobContainsYield(arms[i].body) {
          return true
        }
        i = i + 1
      }
      false
    }
    case ECall(fn, args) -> {
      if exprContainsYield(fn) {
        return true
      }
      var i = 0
      while i < args.count {
        val argContains = match args[i] {
          case CAPositional(e) -> exprContainsYield(e)
          case CANamed(_, e, _) -> exprContainsYield(e)
        }
        if argContains {
          return true
        }
        i = i + 1
      }
      false
    }
    case EIndex(recv, idxs) -> {
      if exprContainsYield(recv) {
        return true
      }
      var i = 0
      while i < idxs.count {
        if exprContainsYield(idxs[i]) {
          return true
        }
        i = i + 1
      }
      false
    }
    case EMember(recv, _) -> exprContainsYield(recv)
    case ETuple(exprs) -> listContainsYield(exprs)
    case EList(exprs) -> listContainsYield(exprs)
    case ETypeApp(fn, _) -> exprContainsYield(fn)
    case _ -> false
  }
}

func listContainsYield(exprs: in List[Expr]): Bool {
  var i = 0
  while i < exprs.count {
    if exprContainsYield(exprs[i]) {
      return true
    }
    i = i + 1
  }
  false
}

func eobContainsYield(eob: in ExprOrBlock): Bool {
  match eob {
    case EOBExpr(e) -> exprContainsYield(e)
    case EOBBlock(blk) -> blockContainsYield(blk)
  }
}

func blockContainsYield(blk: in Block): Bool {
  var i = 0
  while i < blk.statements.count {
    if stmtContainsYield(blk.statements[i]) {
      return true
    }
    i = i + 1
  }
  false
}

func stmtContainsYield(stmt: in Statement): Bool {
  match stmt.kind {
    case SExpr(e) -> exprContainsYield(e)
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> exprContainsYield(init)
        case LBLet(_, _, init) -> exprContainsYield(init)
        case LBVar(_, _, initOpt) -> {
          match initOpt {
            case Some(init) -> exprContainsYield(init)
            case None -> false
          }
        }
      }
    }
    case SReturn(eOpt) -> {
      match eOpt {
        case Some(e) -> exprContainsYield(e)
        case None -> false
      }
    }
    case SAssign(t, _, v) -> exprContainsYield(t) or exprContainsYield(v)
    case SThrow(e) -> exprContainsYield(e)
    case SWhile(_, cond, body) -> exprContainsYield(cond) or blockContainsYield(body)
    case SLoop(_, body) -> blockContainsYield(body)
    case SFor(_, _, iter, body) -> exprContainsYield(iter) or blockContainsYield(body)
    case SBreak(_) -> false
    case SContinue(_) -> false
    case STry(body, catches, finally_) -> {
      if blockContainsYield(body) {
        return true
      }
      var i = 0
      while i < catches.count {
        if blockContainsYield(catches[i].body) {
          return true
        }
        i = i + 1
      }
      match finally_ {
        case None -> false
        case Some(fb) -> blockContainsYield(fb)
      }
    }
    case SDefer(body) -> blockContainsYield(body)
    case SScope(_, body) -> blockContainsYield(body)
    case SInvariant(e) -> exprContainsYield(e)
    case SRule(l, r) -> exprContainsYield(l) or exprContainsYield(r)
    case SItem(_) -> false
  }
}

pub func funcBodyContainsYield(decl: in FunctionDecl): Bool {
  match decl.body {
    case Some(body) -> {
      match body {
        case FBBlock(blk) -> blockContainsYield(blk)
        case FBExpr(e) -> exprContainsYield(e)
      }
    }
    case None -> false
  }
}

// Lower a generator function body to a flat list of LInsn.
// Params are accessed as fields on `this` (slot 0); the preamble loads
// each param field into a local slot so the body can use them normally.
// The JVM type each value an async generator yields is boxed from — shared by
// the generator body's `FuncCtx.genElemTy` (EYield coerces to it) and the
// `LGenFunc.elemType` `lowerAsyncGenerator` boxes by, so the two can't drift.
func generatorElemJvmType(decl: in FunctionDecl, pkgName: in String): JvmType {
  match decl.ret {
    case Some(te) -> typeExprToJvm(te, pkgName)
    case None -> JRef(className = "java/lang/Object")
  }
}

func lowerGeneratorBody(
  decl: in FunctionDecl,
  pkgName: in String,
  genClass: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
): List[LInsn] {
  val insns: List[LInsn] = newList()
  // #2856: thread the real `moduleVals` / `opaqueTypes` maps into the generator
  // ctx so a generator body that reads a module-`val` (bare `getstatic`) or an
  // opaque-type field resolves it, instead of silently lowering to `null`.
  val ctx = makeFuncCtxForGenerator(
    pkgName,
    genClass,
    generatorElemJvmType(decl, pkgName),
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString
  )
  // #7715: see `runClosureCapturePrePassJvm` — `makeFuncCtxForGenerator`
  // starts `hoistedVarNames` empty, so a generator-body `var` that a nested
  // closure mutated got a plain slot and the closure wrote a by-value copy.
  // The body runs on its own producer thread (parked, not unwound, at each
  // `yield`), so the cell's local slot stays live across every `yield` with
  // no extra handling.
  runClosureCapturePrePassJvm(ctx, decl.body)

  // `out`/`inout` parameters on an async generator are not supported on the
  // JVM target (the place reference would be captured into a generator field
  // and written after the call that passed it has returned) — reject rather
  // than silently pass by value (#1763).
  var gpi = 0
  while gpi < decl.params.count {
    if isHolderMode(decl.params[gpi].mode) {
      panic(
        "Jvm.Codegen: `out`/`inout` parameter '" + decl.params[gpi].name + "' on async generator " + genClass +
          " is not supported on the JVM target (#1763); use a return value instead."
      )
    }
    gpi = gpi + 1
  }
  // Preamble: load each param from this.<field> into a local slot.
  // Extern/import-resolving (#5610): must match the LGenParam field descriptor
  // and the factory ctor, which resolve the same way.
  var pi = 0
  while pi < decl.params.count {
    val p = decl.params[pi]
    val paramTy = typeExprToJvmExtern(p.ty, pkgName, externTypes)
    val slot = allocSlot(ctx, p.name, paramTy)
    // load this (slot 0), then getfield, then store into slot
    insns.add(LAload(slot = 0))
    insns.add(LGetfield(owner = genClass, name = p.name, t = paramTy))
    emitStore(insns, slot, paramTy)
    pi = pi + 1
  }
  // Record each parameter's declared element / generic-instantiation /
  // unsigned-ness metadata exactly as `lowerFuncScoped` does for an ordinary
  // function (#7718).  Without it a `for x in items` over a `List[Int]`
  // parameter bound `x` as erased `Object` — the loop's
  // `indexedElemTypeOverride` narrowing had nothing to resolve against.
  val genElemTps = genericParamNames(decl.generics)
  var rdi = 0
  while rdi < decl.params.count {
    recordDeclaredElemType(ctx, decl.params[rdi].name, decl.params[rdi].ty, genElemTps)
    recordParamGenericArgs(ctx, decl.params[rdi].name, decl.params[rdi].ty, genElemTps)
    rdi = rdi + 1
  }

  // Lower the body.
  match decl.body {
    case Some(body) -> {
      match body {
        case FBBlock(block) -> lowerBlock(ctx, insns, block)
        case FBExpr(e) -> {
          lowerExpr(ctx, insns, e);
          ()
        }
      }
    }
    case None -> {
    }
  }

  insns
}

// Synthesise the static factory LFunc that constructs a generator instance.
// `public static Object name(params...) { return new GenClass(params...); }`
// This is added to LPFuncs so it lands in the same class file as main().
// ── C bindings (D158) ─────────────────────────────────────────────────────────
// A `@library("lib") extern func f(...): R = "symbol"` is a static method
// that calls the C symbol through the Foreign Function & Memory API
// (JDK 22).  The downcall handle is looked up on the first call and cached
// in a private static field, so a missing library or symbol fails at the
// call with the JDK's own error, never when the package's host class
// loads.  A `NativePtr[T]` is a `long` address in Lyric code and an
// `ADDRESS`-layout `MemorySegment` only across the downcall itself:
//
//   getstatic H.__ffi$f$n ; ifnonnull bound
//   Linker.nativeLinker() ; <lookup>.find("symbol").orElseThrow()
//   FunctionDescriptor.of(<ret layout>, <param layouts>)
//   linker.downcallHandle(segment, descriptor) ; putstatic H.__ffi$f$n
//   bound: getstatic H.__ffi$f$n ; <args> ; invokeExact ; <return>
//
// `<lookup>` is the linker's default lookup for the C library ("c") and
// `SymbolLookup.libraryLookup(System.mapLibraryName(lib), Arena.global())`
// for any other library, so `@library("webview")` finds `libwebview.so`,
// `libwebview.dylib` or `webview.dll` on the library path.  A library
// written as a file name or path (`"libm.so.6"`) skips `mapLibraryName`.
pub func cBindingCacheField(decl: in FunctionDecl): String {
  "__ffi$" + decl.name + "$" + toString(decl.params.count)
}

func isNativePtrTe(te: in TypeExpr): Bool {
  match te.kind {
    case TGenericApp(head, _) -> head.segments.count == 1 and head.segments[0] == "NativePtr"
    case TParen(inner) -> isNativePtrTe(inner)
    case _ -> false
  }
}

// The `ValueLayout` constant for a C-binding value, as "FIELD|class".
func cBindingLayout(t: in JvmType, isPtr: in Bool): String {
  if isPtr {
    return "ADDRESS|java/lang/foreign/AddressLayout"
  }
  match t {
    case JInt -> "JAVA_INT|java/lang/foreign/ValueLayout$OfInt"
    case JLong -> "JAVA_LONG|java/lang/foreign/ValueLayout$OfLong"
    case JByte -> "JAVA_BYTE|java/lang/foreign/ValueLayout$OfByte"
    // Unreachable until #7966 admits Float; the JVM layout is already right.
    case JFloat -> "JAVA_FLOAT|java/lang/foreign/ValueLayout$OfFloat"
    case JDouble -> "JAVA_DOUBLE|java/lang/foreign/ValueLayout$OfDouble"
    case _ -> panic(
      "C binding: no FFM layout for a " + typeDescriptor(t) +
        " value; the type checker admits only Int, Long, Byte, Double and NativePtr[T] (T0151)"
    )
  }
}

func pushCBindingLayout(insns: in List[LInsn], t: in JvmType, isPtr: in Bool): Unit {
  val layout = cBindingLayout(t, isPtr)
  val bar = indexOfRaw(layout, "|")
  insns.add(
    LGetstatic(
      owner = "java/lang/foreign/ValueLayout",
      name = layout.substring(0, bar),
      t = JRef(className = layout.substring(bar + 1))
    )
  )
}

pub func makeCBindingDowncall(
  decl: in FunctionDecl,
  binding: in CBinding,
  funcsClass: in String,
  pkgName: in String,
  externTypes: in Map[String, String],
): LFunc {
  val mh = JRef(className = "java/lang/invoke/MethodHandle")
  val linkerTy = JRef(className = "java/lang/foreign/Linker")
  val lookupTy = JRef(className = "java/lang/foreign/SymbolLookup")
  val segTy = JRef(className = "java/lang/foreign/MemorySegment")
  val layoutTy = JRef(className = "java/lang/foreign/MemoryLayout")
  val fdTy = JRef(className = "java/lang/foreign/FunctionDescriptor")
  val cacheField = cBindingCacheField(decl)
  val params: List[JvmType] = newList()
  val ptrs: List[Bool] = newList()
  for p in decl.params {
    params.add(typeExprToJvmExtern(p.ty, pkgName, externTypes))
    ptrs.add(isNativePtrTe(p.ty))
  }
  val ret = match decl.ret { case Some(te) -> typeExprToJvmExtern(te, pkgName, externTypes); case None -> JVoid }
  val retPtr = match decl.ret { case Some(te) -> isNativePtrTe(te); case None -> false }
  val none: List[JvmType] = newList()
  val insns: List[LInsn] = newList()
  insns.add(LGetstatic(owner = funcsClass, name = cacheField, t = mh))
  insns.add(LIfnonnull(label = "ffi_bound"))
  insns.add(
    LInvokestaticIface(owner = "java/lang/foreign/Linker", name = "nativeLinker", params = none, ret = linkerTy)
  )
  if binding.library == "c" {
    insns.add(LDup)
    insns.add(
      LInvokeinterface(
        owner = "java/lang/foreign/Linker",
        name = "defaultLookup",
        params = none,
        ret = lookupTy,
        argCount = 1
      )
    )
  } else {
    insns.add(LPushString(s = binding.library))
    // A base name gets the platform's file naming; a file name or path
    // (`libm.so.6`) goes to the dynamic loader as written.
    if indexOfRaw(binding.library, ".") < 0 and indexOfRaw(binding.library, "/") < 0 {
      val strPs: List[JvmType] = newList()
      strPs.add(JRef(className = "java/lang/String"))
      insns.add(
        LInvokestatic(
          owner = "java/lang/System",
          name = "mapLibraryName",
          params = strPs,
          ret = JRef(className = "java/lang/String")
        )
      )
    }
    val arenaTy = JRef(className = "java/lang/foreign/Arena")
    insns.add(LInvokestaticIface(owner = "java/lang/foreign/Arena", name = "global", params = none, ret = arenaTy))
    val libPs: List[JvmType] = newList()
    libPs.add(JRef(className = "java/lang/String"))
    libPs.add(arenaTy)
    insns.add(
      LInvokestaticIface(owner = "java/lang/foreign/SymbolLookup", name = "libraryLookup", params = libPs, ret = lookupTy)
    )
  }
  insns.add(LPushString(s = binding.symbol))
  val findPs: List[JvmType] = newList()
  findPs.add(JRef(className = "java/lang/String"))
  val optTy = JRef(className = "java/util/Optional")
  insns.add(
    LInvokeinterface(
      owner = "java/lang/foreign/SymbolLookup",
      name = "find",
      params = findPs,
      ret = optTy,
      argCount = 2
    )
  )
  insns.add(
    LInvokevirtual(
      owner = "java/util/Optional",
      name = "orElseThrow",
      params = none,
      ret = JRef(className = "java/lang/Object")
    )
  )
  insns.add(LCheckcast(className = "java/lang/foreign/MemorySegment"))
  val layoutArr = JArray(elem = layoutTy)
  match ret {
    case JVoid -> ()
    case _ -> pushCBindingLayout(insns, ret, retPtr)
  }
  insns.add(LIconst(v = params.count))
  insns.add(LAnewarray(className = "java/lang/foreign/MemoryLayout"))
  var i = 0
  while i < params.count {
    insns.add(LDup)
    insns.add(LIconst(v = i))
    pushCBindingLayout(insns, params[i], ptrs[i])
    insns.add(LAastore)
    i = i + 1
  }
  val fdPs: List[JvmType] = newList()
  match ret {
    case JVoid -> {
      fdPs.add(layoutArr)
      insns.add(
        LInvokestaticIface(owner = "java/lang/foreign/FunctionDescriptor", name = "ofVoid", params = fdPs, ret = fdTy)
      )
    }
    case _ -> {
      fdPs.add(layoutTy)
      fdPs.add(layoutArr)
      insns.add(LInvokestaticIface(owner = "java/lang/foreign/FunctionDescriptor", name = "of", params = fdPs, ret = fdTy))
    }
  }
  insns.add(LIconst(v = 0))
  insns.add(LAnewarray(className = "java/lang/foreign/Linker$Option"))
  val dcPs: List[JvmType] = newList()
  dcPs.add(segTy)
  dcPs.add(fdTy)
  dcPs.add(JArray(elem = JRef(className = "java/lang/foreign/Linker$Option")))
  insns.add(
    LInvokeinterface(owner = "java/lang/foreign/Linker", name = "downcallHandle", params = dcPs, ret = mh, argCount = 4)
  )
  insns.add(LPutstatic(owner = funcsClass, name = cacheField, t = mh))
  insns.add(LLabel(name = "ffi_bound"))
  insns.add(LGetstatic(owner = funcsClass, name = cacheField, t = mh))
  val exactPs: List[JvmType] = newList()
  var slot = 0
  i = 0
  while i < params.count {
    val pt = params[i]
    match pt {
      case JLong -> insns.add(LLload(slot = slot))
      case JDouble -> insns.add(LDload(slot = slot))
      case JFloat -> insns.add(LFload(slot = slot))
      case _ -> insns.add(LIload(slot = slot))
    }
    slot = slot + fieldSlotSize(pt)
    if ptrs[i] {
      val addrPs: List[JvmType] = newList()
      addrPs.add(JLong)
      insns.add(
        LInvokestaticIface(owner = "java/lang/foreign/MemorySegment", name = "ofAddress", params = addrPs, ret = segTy)
      )
      exactPs.add(segTy)
    } else {
      exactPs.add(pt)
    }
    i = i + 1
  }
  val exactRet = if retPtr { segTy } else { ret }
  insns.add(
    LInvokevirtual(owner = "java/lang/invoke/MethodHandle", name = "invokeExact", params = exactPs, ret = exactRet)
  )
  if retPtr {
    insns.add(
      LInvokeinterface(
        owner = "java/lang/foreign/MemorySegment",
        name = "address",
        params = none,
        ret = JLong,
        argCount = 1
      )
    )
  }
  match ret {
    case JVoid -> insns.add(LReturn)
    case JLong -> insns.add(LLreturn)
    case JDouble -> insns.add(LDreturn)
    case JFloat -> insns.add(LFreturn)
    case _ -> insns.add(LIreturn)
  }
  LFunc(flags = 0x0009, name = decl.name, params = params, ret = ret, insns = insns, maxStack = 0, maxLocals = 0)
}

// ── C callbacks (D229) ──────────────────────────────────────────────────────
// A Lyric closure reaches C as a pair: an upcall stub's address for the
// callback parameter and a handle for the userdata (`Lyric.Pipeline.
// pipeCBindingsToFuncs` rewrites each call site into the `__lyric_cb_*`
// intrinsics `lowerCallbackIntrinsicJvm` lowers).  Each callback parameter
// has one static trampoline method; its upcall stub is made on first use by
// `Linker.upcallStub` over a `MethodHandle` to the trampoline and bound to
// `Arena.global()`, so the stub lives as long as the process, one per
// callback parameter, like a native trampoline function.  Pointer parameters
// cross the stub as `JAVA_LONG`, which every 64-bit C ABI passes as it passes
// a pointer, so the trampoline sees the `long` a `NativePtr` is in Lyric.  The
// userdata is a key in the handle table of the shared `Lyric/Lyric$Callbacks`
// class, which keeps the closure reachable until the key is released.
// The static field caching a trampoline's upcall stub address (0 until made).
func cbStubField(decl: in FunctionDecl): String = "__cbstub$" + decl.name

func emitLoadTyped(insns: in List[LInsn], slot: in Int, t: in JvmType): Unit {
  match t {
    case JLong -> insns.add(LLload(slot = slot))
    case JDouble -> insns.add(LDload(slot = slot))
    case JFloat -> insns.add(LFload(slot = slot))
    case JRef(_) -> insns.add(LAload(slot = slot))
    case _ -> insns.add(LIload(slot = slot))
  }
}

// The trampoline C calls for one callback parameter: it looks the closure up
// by the userdata key and invokes it through the uniform `Lyric$Lambda` ABI,
// boxing each other argument and unboxing the result.  An exception escaping
// the closure terminates the JVM, as the FFM API does for every upcall: a
// panic in a C callback ends the process on every target.
pub func makeCBTrampolineJvm(
  decl: in FunctionDecl,
  slot: in Int,
  pkgName: in String,
  externTypes: in Map[String, String],
): LFunc {
  val objTy = JRef(className = "java/lang/Object")
  val params: List[JvmType] = newList()
  for p in decl.params {
    params.add(typeExprToJvmExtern(p.ty, pkgName, externTypes))
  }
  val ret = match decl.ret { case Some(te) -> typeExprToJvmExtern(te, pkgName, externTypes); case None -> JVoid }
  val slots: List[Int] = newList()
  var next = 0
  for pt in params {
    slots.add(next)
    next = next + fieldSlotSize(pt)
  }
  val insns: List[LInsn] = newList()
  insns.add(LLload(slot = slots[slot]))
  val keyPs: List[JvmType] = newList()
  keyPs.add(JLong)
  insns.add(LInvokestatic(owner = callbacksClassJvm(), name = "target", params = keyPs, ret = objTy))
  insns.add(LCheckcast(className = lambdaIfaceName()))
  insns.add(LIconst(v = params.count - 1))
  insns.add(LAnewarray(className = "java/lang/Object"))
  var k = 0
  var i = 0
  while i < params.count {
    if i != slot {
      insns.add(LDup)
      insns.add(LIconst(v = k))
      emitLoadTyped(insns, slots[i], params[i])
      boxIfNeeded(insns, params[i])
      insns.add(LAastore)
      k = k + 1
    }
    i = i + 1
  }
  val invPs: List[JvmType] = newList()
  invPs.add(JArray(elem = objTy))
  insns.add(
    LInvokeinterface(owner = lambdaIfaceName(), name = lambdaIfaceMethod(), params = invPs, ret = objTy, argCount = 2)
  )
  match ret {
    case JVoid -> {
      insns.add(LPop)
      insns.add(LReturn)
    }
    case _ -> {
      val _ = emitUnboxObjectTo(insns, ret)
      match ret {
        case JLong -> insns.add(LLreturn)
        case JDouble -> insns.add(LDreturn)
        case JFloat -> insns.add(LFreturn)
        case JByte -> {
          insns.add(LI2b)
          insns.add(LIreturn)
        }
        case _ -> insns.add(LIreturn)
      }
    }
  }
  LFunc(
    flags = ACC_PUBLIC + ACC_STATIC,
    name = decl.name,
    params = params,
    ret = ret,
    insns = insns,
    maxStack = 0,
    maxLocals = 0
  )
}

// The address of a trampoline's upcall stub, made on first use and cached in
// `cbStubField`.  Two threads racing the first use may each make a stub; both
// stay valid (the global arena never frees one), and the cache keeps one.
pub func makeCBStubGetterJvm(
  decl: in FunctionDecl,
  funcsClass: in String,
  pkgName: in String,
  externTypes: in Map[String, String],
): LFunc {
  val params: List[JvmType] = newList()
  for p in decl.params {
    params.add(typeExprToJvmExtern(p.ty, pkgName, externTypes))
  }
  val ret = match decl.ret { case Some(te) -> typeExprToJvmExtern(te, pkgName, externTypes); case None -> JVoid }
  val field = cbStubField(decl)
  val none: List[JvmType] = newList()
  val lookupTy = JRef(className = "java/lang/invoke/MethodHandles$Lookup")
  val classTy = JRef(className = "java/lang/Class")
  val strTy = JRef(className = "java/lang/String")
  val mtTy = JRef(className = "java/lang/invoke/MethodType")
  val mhTy = JRef(className = "java/lang/invoke/MethodHandle")
  val linkerTy = JRef(className = "java/lang/foreign/Linker")
  val layoutTy = JRef(className = "java/lang/foreign/MemoryLayout")
  val fdTy = JRef(className = "java/lang/foreign/FunctionDescriptor")
  val arenaTy = JRef(className = "java/lang/foreign/Arena")
  val segTy = JRef(className = "java/lang/foreign/MemorySegment")
  val insns: List[LInsn] = newList()
  insns.add(LGetstatic(owner = funcsClass, name = field, t = JLong))
  insns.add(LLconst(v = 0i64))
  insns.add(LLcmp)
  insns.add(LIfne(label = "cb_stub_made"))
  insns.add(
    LInvokestaticIface(owner = "java/lang/foreign/Linker", name = "nativeLinker", params = none, ret = linkerTy)
  )
  // MethodHandles.lookup().findStatic(lookupClass(), name, type)
  insns.add(LInvokestatic(owner = "java/lang/invoke/MethodHandles", name = "lookup", params = none, ret = lookupTy))
  insns.add(LDup)
  insns.add(
    LInvokevirtual(owner = "java/lang/invoke/MethodHandles$Lookup", name = "lookupClass", params = none, ret = classTy)
  )
  insns.add(LPushString(s = decl.name))
  insns.add(LPushString(s = buildDescriptor(params, ret)))
  insns.add(LAconstNull)
  val mtPs: List[JvmType] = newList()
  mtPs.add(strTy)
  mtPs.add(JRef(className = "java/lang/ClassLoader"))
  insns.add(
    LInvokestatic(owner = "java/lang/invoke/MethodType", name = "fromMethodDescriptorString", params = mtPs, ret = mtTy)
  )
  val fsPs: List[JvmType] = newList()
  fsPs.add(classTy)
  fsPs.add(strTy)
  fsPs.add(mtTy)
  insns.add(
    LInvokevirtual(owner = "java/lang/invoke/MethodHandles$Lookup", name = "findStatic", params = fsPs, ret = mhTy)
  )
  // The FunctionDescriptor: every pointer as JAVA_LONG (see the section note).
  match ret {
    case JVoid -> ()
    case _ -> pushCBindingLayout(insns, ret, false)
  }
  insns.add(LIconst(v = params.count))
  insns.add(LAnewarray(className = "java/lang/foreign/MemoryLayout"))
  var i = 0
  while i < params.count {
    insns.add(LDup)
    insns.add(LIconst(v = i))
    pushCBindingLayout(insns, params[i], false)
    insns.add(LAastore)
    i = i + 1
  }
  val layoutArr = JArray(elem = layoutTy)
  val fdPs: List[JvmType] = newList()
  match ret {
    case JVoid -> {
      fdPs.add(layoutArr)
      insns.add(
        LInvokestaticIface(owner = "java/lang/foreign/FunctionDescriptor", name = "ofVoid", params = fdPs, ret = fdTy)
      )
    }
    case _ -> {
      fdPs.add(layoutTy)
      fdPs.add(layoutArr)
      insns.add(LInvokestaticIface(owner = "java/lang/foreign/FunctionDescriptor", name = "of", params = fdPs, ret = fdTy))
    }
  }
  insns.add(LInvokestaticIface(owner = "java/lang/foreign/Arena", name = "global", params = none, ret = arenaTy))
  insns.add(LIconst(v = 0))
  insns.add(LAnewarray(className = "java/lang/foreign/Linker$Option"))
  val upPs: List[JvmType] = newList()
  upPs.add(mhTy)
  upPs.add(fdTy)
  upPs.add(arenaTy)
  upPs.add(JArray(elem = JRef(className = "java/lang/foreign/Linker$Option")))
  insns.add(
    LInvokeinterface(owner = "java/lang/foreign/Linker", name = "upcallStub", params = upPs, ret = segTy, argCount = 5)
  )
  insns.add(
    LInvokeinterface(
      owner = "java/lang/foreign/MemorySegment",
      name = "address",
      params = none,
      ret = JLong,
      argCount = 1
    )
  )
  insns.add(LPutstatic(owner = funcsClass, name = field, t = JLong))
  insns.add(LLabel(name = "cb_stub_made"))
  insns.add(LGetstatic(owner = funcsClass, name = field, t = JLong))
  insns.add(LLreturn)
  LFunc(
    flags = ACC_PUBLIC + ACC_STATIC,
    name = cbStubGetterName(decl.name),
    params = none,
    ret = JLong,
    insns = insns,
    maxStack = 0,
    maxLocals = 0
  )
}

// `throw new IllegalStateException(msg)`.
func emitThrowIllegalState(insns: in List[LInsn], msg: in String): Unit {
  insns.add(LNew(className = "java/lang/IllegalStateException"))
  insns.add(LDup)
  insns.add(LPushString(s = msg))
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/String"))
  insns.add(LInvokespecial(owner = "java/lang/IllegalStateException", name = "<init>", params = ps, ret = JVoid))
  insns.add(LAthrow)
}

// The shared handle table behind C callback userdata: `keep(o)` stores a
// closure under a fresh nonzero key, `target(key)` reads it back for a
// trampoline and `release(key)` removes it.  A key that is not live (released
// twice, or never kept) is an IllegalStateException.  One class per bundle,
// shared by every package like `Lyric$Lambda`, so a key kept in one package
// resolves in another.
func callbacksRuntimeItems(used: in List[String], items: in List[LPackageItem]): Unit {
  if not runtimeHelperUsed(used, callbacksClassJvm()) {
    return
  }
  val cls = callbacksClassJvm()
  val objTy = JRef(className = "java/lang/Object")
  val longObjTy = JRef(className = "java/lang/Long")
  val chm = "java/util/concurrent/ConcurrentHashMap"
  val chmTy = JRef(className = chm)
  val atomic = "java/util/concurrent/atomic/AtomicLong"
  val atomicTy = JRef(className = atomic)
  val none: List[JvmType] = newList()
  val longPs: List[JvmType] = newList()
  longPs.add(JLong)
  val objPs: List[JvmType] = newList()
  objPs.add(objTy)
  val putPs: List[JvmType] = newList()
  putPs.add(objTy)
  putPs.add(objTy)

  val tableInit: List[LInsn] = newList()
  tableInit.add(LNew(className = chm))
  tableInit.add(LDup)
  tableInit.add(LInvokespecial(owner = chm, name = "<init>", params = none, ret = JVoid))
  val nextInit: List[LInsn] = newList()
  nextInit.add(LNew(className = atomic))
  nextInit.add(LDup)
  nextInit.add(LInvokespecial(owner = atomic, name = "<init>", params = none, ret = JVoid))
  val statics: List[LStaticVal] = newList()
  statics.add(LStaticVal(name = "table", valType = chmTy, initInsns = tableInit, cache = false))
  statics.add(LStaticVal(name = "next", valType = atomicTy, initInsns = nextInit, cache = false))

  val keep: List[LInsn] = newList()
  keep.add(LGetstatic(owner = cls, name = "next", t = atomicTy))
  keep.add(LInvokevirtual(owner = atomic, name = "incrementAndGet", params = none, ret = JLong))
  keep.add(LLstore(slot = 1))
  keep.add(LGetstatic(owner = cls, name = "table", t = chmTy))
  keep.add(LLload(slot = 1))
  keep.add(LInvokestatic(owner = "java/lang/Long", name = "valueOf", params = longPs, ret = longObjTy))
  keep.add(LAload(slot = 0))
  keep.add(LInvokevirtual(owner = chm, name = "put", params = putPs, ret = objTy))
  keep.add(LPop)
  keep.add(LLload(slot = 1))
  keep.add(LLreturn)

  val target: List[LInsn] = newList()
  target.add(LGetstatic(owner = cls, name = "table", t = chmTy))
  target.add(LLload(slot = 0))
  target.add(LInvokestatic(owner = "java/lang/Long", name = "valueOf", params = longPs, ret = longObjTy))
  target.add(LInvokevirtual(owner = chm, name = "get", params = objPs, ret = objTy))
  target.add(LAstore(slot = 2))
  target.add(LAload(slot = 2))
  target.add(LIfnonnull(label = "cb_live"))
  emitThrowIllegalState(target, "C callback userdata is not a live callback: its call returned, or it was released")
  target.add(LLabel(name = "cb_live"))
  target.add(LAload(slot = 2))
  target.add(LAreturn)

  val release: List[LInsn] = newList()
  release.add(LGetstatic(owner = cls, name = "table", t = chmTy))
  release.add(LLload(slot = 0))
  release.add(LInvokestatic(owner = "java/lang/Long", name = "valueOf", params = longPs, ret = longObjTy))
  release.add(LInvokevirtual(owner = chm, name = "remove", params = objPs, ret = objTy))
  release.add(LIfnonnull(label = "cb_released"))
  emitThrowIllegalState(
    release,
    "nativeReleaseCallback: the pointer is not a kept callback (released twice, or never kept)"
  )
  release.add(LLabel(name = "cb_released"))
  release.add(LReturn)

  // keepIfClosure(o): keep(o) for a closure, 0 for anything else (a boxed
  // pointer in an erased slot).
  val keepIf: List[LInsn] = newList()
  keepIf.add(LAload(slot = 0))
  keepIf.add(LInstanceof(className = lambdaIfaceName()))
  keepIf.add(LIfne(label = "cb_closure"))
  keepIf.add(LLconst(v = 0i64))
  keepIf.add(LLreturn)
  keepIf.add(LLabel(name = "cb_closure"))
  keepIf.add(LAload(slot = 0))
  keepIf.add(LInvokestatic(owner = cls, name = "keep", params = objPs, ret = JLong))
  keepIf.add(LLreturn)
  // userdata(o, key): the key when one was kept, else the pointer `o` boxes.
  val userdata: List[LInsn] = newList()
  userdata.add(LLload(slot = 1))
  userdata.add(LLconst(v = 0i64))
  userdata.add(LLcmp)
  userdata.add(LIfeq(label = "cb_pointer"))
  userdata.add(LLload(slot = 1))
  userdata.add(LLreturn)
  userdata.add(LLabel(name = "cb_pointer"))
  userdata.add(LAload(slot = 0))
  userdata.add(LCheckcast(className = "java/lang/Long"))
  userdata.add(LInvokevirtual(owner = "java/lang/Long", name = "longValue", params = none, ret = JLong))
  userdata.add(LLreturn)
  val udPs: List[JvmType] = newList()
  udPs.add(objTy)
  udPs.add(JLong)
  // releaseIfKept(key): release(key) unless the key is 0.
  val releaseIf: List[LInsn] = newList()
  releaseIf.add(LLload(slot = 0))
  releaseIf.add(LLconst(v = 0i64))
  releaseIf.add(LLcmp)
  releaseIf.add(LIfeq(label = "cb_none"))
  releaseIf.add(LLload(slot = 0))
  releaseIf.add(LInvokestatic(owner = cls, name = "release", params = longPs, ret = JVoid))
  releaseIf.add(LLabel(name = "cb_none"))
  releaseIf.add(LReturn)

  val fns: List[LFunc] = newList()
  fns.add(
    LFunc(
      flags = ACC_PUBLIC + ACC_STATIC,
      name = "keepIfClosure",
      params = objPs,
      ret = JLong,
      insns = keepIf,
      maxStack = 0,
      maxLocals = 1
    )
  )
  fns.add(
    LFunc(
      flags = ACC_PUBLIC + ACC_STATIC,
      name = "userdata",
      params = udPs,
      ret = JLong,
      insns = userdata,
      maxStack = 0,
      maxLocals = 3
    )
  )
  fns.add(
    LFunc(
      flags = ACC_PUBLIC + ACC_STATIC,
      name = "releaseIfKept",
      params = longPs,
      ret = JVoid,
      insns = releaseIf,
      maxStack = 0,
      maxLocals = 2
    )
  )
  fns.add(
    LFunc(
      flags = ACC_PUBLIC + ACC_STATIC,
      name = "keep",
      params = objPs,
      ret = JLong,
      insns = keep,
      maxStack = 0,
      maxLocals = 3
    )
  )
  fns.add(
    LFunc(
      flags = ACC_PUBLIC + ACC_STATIC,
      name = "target",
      params = longPs,
      ret = objTy,
      insns = target,
      maxStack = 0,
      maxLocals = 3
    )
  )
  fns.add(
    LFunc(
      flags = ACC_PUBLIC + ACC_STATIC,
      name = "release",
      params = longPs,
      ret = JVoid,
      insns = release,
      maxStack = 0,
      maxLocals = 2
    )
  )
  items.add(LPFuncs(funcsClass = cls, fns = fns, staticVals = statics))
}

func makeGeneratorFactory(
  decl: in FunctionDecl,
  genClass: in String,
  pkgName: in String,
  externTypes: in Map[String, String],
): LFunc {
  val ctorParams: List[JvmType] = newList()
  var pi = 0
  while pi < decl.params.count {
    // Extern/import-resolving (#5610): the generator ctor descriptor derives
    // from LGenParam, which resolves the same way — keep them in lockstep.
    ctorParams.add(typeExprToJvmExtern(decl.params[pi].ty, pkgName, externTypes))
    pi = pi + 1
  }
  makeGeneratorFactoryOf(decl.name, genClass, ctorParams)
}

/// The static factory `name` of the generator class `genClass`, whose constructor takes `ctorParams`: it loads its arguments, constructs the
/// generator and answers it as an `Object` (an `Iterable`).
func makeGeneratorFactoryOf(name: in String, genClass: in String, ctorParams: in List[JvmType]): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LNew(className = genClass))
  insns.add(LDup)

  var slot = 0
  var pi = 0
  while pi < ctorParams.count {
    val pty = ctorParams[pi]
    match pty {
      case JLong -> {
        insns.add(LLload(slot = slot))
        slot = slot + 2
      }
      case JDouble -> {
        insns.add(LDload(slot = slot))
        slot = slot + 2
      }
      case JFloat -> {
        insns.add(LFload(slot = slot))
        slot = slot + 1
      }
      case JRef(_) -> {
        insns.add(LAload(slot = slot))
        slot = slot + 1
      }
      // JBoolean, JByte, JChar, JShort are all JVM category-1 int types;
      // iload/istore works for all of them.
      case _ -> {
        insns.add(LIload(slot = slot))
        slot = slot + 1
      }
    }
    pi = pi + 1
  }

  insns.add(LInvokespecial(owner = genClass, name = "<init>", params = ctorParams, ret = JVoid))
  insns.add(LAreturn)

  LFunc(
    flags = 0x0009,
    // ACC_PUBLIC | ACC_STATIC
    name = name,
    params = ctorParams,
    ret = JRef(className = "java/lang/Object"),
    insns = insns,
    maxStack = 0,
    // inferred from peak-stack tracking
    maxLocals = 0
  )        // inferred from slot scan
}

// ── IImpl pre-pass helpers ────────────────────────────────────────────────────
record ImplEntry {
  targetClass: String
  ifaceClass: String
  methods: List[LFunc]
}

// Convert a single-segment or multi-segment TypeExpr to a JVM binary class name.
// Used to resolve `impl Y for X` target from the AST.
//
// The non-TRef fallback used to return `pkgName + "/$unknown"` — not a
// valid JVM binary name and unreferenceable by the class loader.
// `panic` here surfaces the gap at codegen time with a clear message
// instead of letting an `interfaces` array reference a nonexistent
// class and tripping `ClassNotFoundException: pkg/$unknown` at JVM
// load time.  All `impl` targets are `TRef(path)` in practice today
// (concrete record names); a non-TRef case is a parser/AST shape
// not seen yet and we want to know about it loudly.
func typeExprToJvmClass(te: in TypeExpr, pkgName: in String): String {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        pkgName + "/" + path.segments[0]
      } else {
        segmentsToJvmPath(path.segments)
      }
    }
    // `impl[T] I for Box[T]` (#7704): generics are erased, so the methods
    // join `Box`'s one class.
    case TGenericApp(head, _) -> {
      if head.segments.count == 1 {
        pkgName + "/" + head.segments[0]
      } else {
        segmentsToJvmPath(head.segments)
      }
    }
    case _ -> panic(
      "Jvm.Codegen: `impl Y for X` target is not a TRef (path) — got an " +
        "unsupported TypeExpr shape; refusing to emit an unbindable JVM " +
        "class name.  Add a TypeExpr arm to typeExprToJvmClass if a new " +
        "impl-target shape is intended."
    )
  }
}

// Convert a ConstraintRef to a JVM binary class name.
// Used to resolve `impl Y for X` interface from the AST.  A single-segment
// name first checks `externTypes` (populated from the file's `extern type`
// declarations) so `impl JHandler for MyHandler` with
// `extern type JHandler = "io.grpc.ServerCallHandler"` resolves to the
// real JDK interface instead of a same-package `<pkg>/JHandler` guess — the
// same resolution `typeExprToJvmExtern` already applies to ordinary type
// positions (#3334).  Without this, the `implements` clause for an extern
// interface silently pointed at a nonexistent in-package class, so the JDK
// caller (e.g. grpc-java's `ServerCalls.asyncUnaryCall(...)`) could never
// dispatch into the Lyric impl (confirmed via `javap`: emits `implements
// <pkg>/JRunnable` instead of `implements java/lang/Runnable`).
func constraintRefToJvmClass(cr: in ConstraintRef, pkgName: in String, externTypes: in Map[String, String]): String {
  if cr.head.segments.count == 1 {
    match mapGet(externTypes, cr.head.segments[0]) {
      case Some(javaFqn) -> javaFqn.replace(".", "/")
      case None -> match mapGet(externTypes, "~iface~" + cr.head.segments[0]) {
        case Some(javaFqn) -> javaFqn.replace(".", "/")
        case None -> pkgName + "/" + cr.head.segments[0]
      }
    }
  } else {
    segmentsToJvmPath(cr.head.segments)
  }
}

// True iff `cr` (an `impl <cr> for …` interface reference) resolves through
// `externTypes` to a real JDK type — i.e. it is a single-segment name that
// was declared via `extern type` / `import extern`.  A multi-segment path is
// either a cross-package native Lyric interface or an explicit FQN written
// out in full; neither is validated against JDK metadata here.  Mirrors
// `implIfaceIsExternalClr` on the MSIL side (`msil/codegen.l`).
func implIfaceExternDottedFqn(cr: in ConstraintRef, externTypes: in Map[String, String]): Option[String] {
  if cr.head.segments.count == 1 {
    // `externTypes` also maps the Lyric types of the imported packages, so a bare name an
    // imported package declares as a Lyric interface (`collectFileDeclaredTypeFqns`
    // marks it) is not a JDK interface (#9069).
    if externTypes.containsKey("~lyriciface~" + cr.head.segments[0]) {
      None
    } else {
      mapGet(externTypes, cr.head.segments[0])
    }
  } else {
    None
  }
}

// Reject `impl <ExternType> for Record` at compile time when `<ExternType>`
// resolves to a JDK CLASS (concrete or abstract) rather than an interface
// (#5930).  Before this check, such a block silently emitted an `implements`
// clause against the class in the generated `.class` file — bytecode that is
// invalid per the JVM spec (only interfaces may appear in the `interfaces`
// table for an `implements` relationship) and throws
// `IncompatibleClassChangeError` at class-load time, e.g. `impl
// HttpsConfigurator for MyConfigurator` where `HttpsConfigurator` is the
// abstract JDK class `com.sun.net.httpserver.HttpsConfigurator`.
//
// Real subclassing of a concrete/abstract extern class (`super_class` +
// `invokespecial` to the chosen superclass constructor + override dispatch)
// is a genuine feature, not yet supported on the JVM target — tracked as a
// follow-up.  Silent-skips when the JDK reference index can't resolve the
// class at all (no `java.base.jmod` on disk, or a Maven/non-JDK type not on
// `LYRIC_FFI_JARS`): a build-time false positive from an unavailable
// classpath is worse than deferring the error to `TypeLoadException` at
// first use in that degraded environment, matching the established
// silent-skip convention for an unindexed FFI classpath (see F0024's
// "index empty" branch on the MSIL side).
func validateImplTargetIsInterfaceJvm(
  decl: in ImplDecl,
  pkgName: in String,
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
): Unit {
  match implIfaceExternDottedFqn(decl.iface, externTypes) {
    case None -> ()
    case Some(javaFqn) -> {
      match loadClass(autoFfi, javaFqn) {
        case None -> ()
        case Some(ci) -> {
          if not ci.isInterface {
            val targetName = typeExprToJvmClass(decl.target, pkgName).replace("/", ".")
            val pos = decl.span.startPos
            panic(
              "error[J006]: " + pos.line.toString() + ":" + pos.column.toString() + ": cannot `impl " + javaFqn + " for " +
                targetName +
                "`: '" +
                javaFqn +
                "' is a concrete or abstract JDK class, not an interface — only " +
                "interfaces can be implemented; subclassing external classes is not " +
                "yet supported on the JVM target"
            )
          }
        }
      }
    }
  }
}

// Collect a file's `extern type Alias = "java.fq.Name"` declarations into an
// alias → dotted-Java-FQN map (first-wins).  Used to resolve extern aliases in
// parameter/return descriptors so they don't fall back to `<pkg>/<Alias>`.
pub func collectExternTypesFromFile(file: in SourceFile): Map[String, String] {
  val externTypes: Map[String, String] = newMap()
  var eti = 0
  while eti < file.items.count {
    match file.items[eti].kind {
      case IExternType(decl) -> {
        if not externTypes.containsKey(decl.name) {
          externTypes.add(decl.name, decl.clrName)
        }
      }
      case _ -> ()
    }
    eti = eti + 1
  }
  externTypes
}

// True when `file` has `import Std.String` (or `import Std.String as X`) in
// scope — see `FuncCtx.importsStdString` / #6124.
func fileImportsStdString(file: in SourceFile): Bool {
  var ii = 0
  while ii < file.imports.count {
    if dottedPathOfSegments(file.imports[ii].path.segments) == "Std.String" {
      return true
    }
    ii = ii + 1
  }
  false
}

// Collect every top-level `func` item's JVM call signature from `file` into
// `into` (keyed by bare function name; first declaration of a given name
// wins).  Owner is the file's package host class.  Used to build the
// cross-package call registry so any package's call sites can resolve a
// callee's owner + descriptor.  See JvmFuncSig.
pub func collectFileSigs(file: in SourceFile, into: in Map[String, JvmFuncSig]): Unit {
  val emptySeed: Map[String, String] = newMap()
  val emptyCtorReg: Map[String, String] = newMap()
  collectFileSigsSeeded(file, into, emptySeed, emptyCtorReg)
}

// Union of a file's own `extern type` declarations and `seed` (the extern
// types of the packages it imports).  Own declarations win on alias collision.
pub func mergeExternSeed(own: in Map[String, String], seed: in Map[String, String]): Map[String, String] {
  val merged: Map[String, String] = newMap()
  for k in mapKeys(seed) {
    match mapGet(seed, k) {
      case Some(v) -> merged.add(k, v)
      case None -> ()
    }
  }
  for k2 in mapKeys(own) {
    match mapGet(own, k2) {
      case Some(v2) -> {
        merged.remove(k2)
        merged.add(k2, v2)
      }
      case None -> ()
    }
  }
  merged
}

// The full type-resolution seed for `file`'s own signature/field/codegen
// passes: `externSeed` (the extern-type + declared-type maps of every
// package `file` imports) as the base, with `file`'s OWN declared record/
// union/protected/opaque/interface/enum types layered on top ONLY where one
// actually collides by simple name with something in `externSeed` (own
// declarations win such a collision), and `file`'s own `extern type` alias
// declarations on top of that.
//
// Every one of `typeExprToJvmExtern`'s callers used to build this seed as
// plain `mergeExternSeed(collectExternTypesFromFile(file), externSeed)` —
// which only merges the file's own `extern type` ALIASES over the seed, not
// its own plain type DECLARATIONS.  A file that both imports a package and
// declares its OWN type of the identical simple name (e.g. `Std.RegexSafe`
// importing `Std.Regex` while also declaring its own `RegexError` union)
// had its own declaration silently SHADOWED by the import's same-named
// type: every bare reference to its OWN `RegexError` — including in ITS OWN
// function signatures — resolved to the imported package's class instead,
// producing a cross-package type-descriptor mismatch (wrong owning class on
// the emitted method, `ClassCastException`/`NoSuchMethodError` at runtime,
// #5976).
//
// Only a COLLIDING own declaration is added — not every own-declared type
// unconditionally — because `ctx.externTypes` (the map this seed becomes)
// is ALSO read by `lowerMethodCall`'s auto-FFI receiver gate (docs/44 m-58):
// any key present there is treated as "this EPath receiver names a foreign
// JDK type", so injecting a NON-colliding own type (say `StoreError`, which
// no import shares) made `StoreError.UserNotFound(...)` — an ordinary
// same-package qualified union-case construction — misroute through
// `lowerAutoFfiStaticCall` and panic looking it up in the JDK, instead of
// falling through to the qualified-case-construction path a few lines
// below that already handles this exact shape.  Restricting the override to
// genuine collisions keeps every non-colliding own type entirely absent from
// `externTypes`, preserving that gate's existing behaviour for the
// overwhelming common case while still fixing the #5976 collision.
pub func ownAwareExternTypes(file: in SourceFile, externSeed: in Map[String, String]): Map[String, String] {
  val ownDeclared: Map[String, String] = newMap()
  collectFileDeclaredTypeFqns(file, ownDeclared)
  val collidingOwn: Map[String, String] = newMap()
  for k in mapKeys(ownDeclared) {
    if externSeed.containsKey(k) {
      match mapGet(ownDeclared, k) {
        case Some(v) -> collidingOwn.add(k, v)
        case None -> ()
      }
    }
  }
  val merged = mergeExternSeed(collectExternTypesFromFile(file), mergeExternSeed(collidingOwn, externSeed))
  addCtorImportScope(file, merged)
  addOwnValueRecords(file, merged)
  merged
}

// The file's own value-generic records, opaque types and unions with no type
// parameter, which are non-generic classes (D173): an instance spelled
// `Vec[3]` is a generic application, so without this it would erase to
// `Object` in a signature while the type's own methods and fields name the
// class.
func addOwnValueRecords(file: in SourceFile, into: in Map[String, String]): Unit {
  val pkgDotted = dottedPathOfSegments(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IRecord(d) -> addOwnValueRecord(d.name, d.generics, pkgDotted, into)
      case IExposedRec(d) -> addOwnValueRecord(d.name, d.generics, pkgDotted, into)
      case IOpaque(d) -> if d.hasBody { addOwnValueRecord(d.name, d.generics, pkgDotted, into) }
      case IUnion(d) -> addOwnValueRecord(d.name, d.generics, pkgDotted, into)
      case _ -> ()
    }
  }
}

func addOwnValueRecord(
  name: in String,
  generics: in Option[GenericParams],
  pkgDotted: in String,
  into: in Map[String, String],
): Unit {
  val hasParams = match generics { case Some(g) -> g.params.count > 0; case None -> false }
  if hasParams and not genericsHaveTypeParamJvm(generics) and not into.containsKey(name) {
    into.add(name, pkgDotted + "." + name)
  }
}

// Records which constructor names `file`'s imports bring into scope, so a
// bare constructor call resolves the way the type checker resolved it rather
// than to whichever package registered the name first (#7378), following
// docs/01 §9.2 (D141):
// - `~ctor-import~<local>` -> `<pkg>::<Name>` for each selectively imported
//   name (`import Forms.{OutOfRange}`), which decides first;
// - `~ctor-sel~` -> comma-separated `<pkg>|<Name>` for the same names, so a
//   case of a listed union (`import Shapes.{Shape}` then `Square(...)`)
//   resolves in that package;
// - `~ctor-pkgs~` -> the JVM paths of the packages imported whole;
// - `~ctor-tpkgs~` -> the packages those reach transitively, consulted last,
//   as the checker ranks a transitive name below a direct one.
// An aliased package's names are reached qualified, a selective import's
// unlisted names not at all.  The `~` keys name no type, so type lookups
// never see them; see `ctorClassFromImports`.
func addCtorImportScope(file: in SourceFile, into: in Map[String, String]): Unit {
  var wholePkgs = ""
  var selected = ""
  val wholeDotted: List[String] = newList()
  for imp in file.imports {
    if imp.isExtern {
      continue
    }
    val pkgPath = segmentsToJvmPath(imp.path.segments)
    match imp.selector {
      case Some(sel) -> {
        val items: List[ImportItem] = match sel {
          case ISSingle(item) -> {
            val one: List[ImportItem] = newList()
            one.add(item)
            one
          }
          case ISGroup(group) -> group
        }
        for item in items {
          val local = match item.asAlias { case Some(a) -> a; case None -> item.name }
          val key = "~ctor-import~" + local
          if into.containsKey(key) {
            into.remove(key)
          }
          into.add(key, pkgPath + "::" + item.name)
          val entry = pkgPath + "|" + item.name
          selected = if selected.length == 0 { entry } else { selected + "," + entry }
        }
      }
      case None -> match imp.asAlias {
        case Some(_) -> ()
        case None -> {
          wholePkgs = if wholePkgs.length == 0 { pkgPath } else { wholePkgs + "," + pkgPath }
          wholeDotted.add(dottedPathOfSegments(imp.path.segments))
        }
      }
    }
  }
  replaceCtorScopeKey(into, "~ctor-pkgs~", wholePkgs)
  replaceCtorScopeKey(into, "~ctor-sel~", selected)
  replaceCtorScopeKey(into, "~ctor-tpkgs~", transitiveImportPathsJvm(into, wholeDotted))
}

func replaceCtorScopeKey(into: in Map[String, String], key: in String, value: in String): Unit {
  if into.containsKey(key) {
    into.remove(key)
  }
  into.add(key, value)
}

// The JVM paths of the packages `whole` reaches through their own whole imports,
// transitively, excluding `whole` itself: read from the bundle-wide
// `<Pkg>.~wimport~<Imported>` markers (`collectOriginScopeMarkers`): only
// whole imports reach further (docs/01 §9.2, D141).
pub func transitiveImportPathsJvm(markers: in Map[String, String], whole: in List[String]): String {
  val importsOf: Map[String, List[String]] = newMap()
  for k in mapKeys(markers) {
    val idx = String.indexOfRaw(k, ".~wimport~")
    if idx > 0 {
      val owner = k.substring(0, idx)
      val imported = k.substring(idx + 10)
      match mapGet(importsOf, owner) {
        case Some(lst) -> lst.add(imported)
        case None -> {
          val lst: List[String] = newList()
          lst.add(imported)
          importsOf.add(owner, lst)
        }
      }
    }
  }
  val seen: List[String] = newList()
  for w in whole {
    seen.add(w)
  }
  var paths = ""
  var qi = 0
  while qi < seen.count {
    match mapGet(importsOf, seen[qi]) {
      case Some(lst) -> {
        for r in lst {
          if not seen.contains(r) {
            seen.add(r)
            val path = r.replace(".", "/")
            paths = if paths.length == 0 { path } else { paths + "," + path }
          }
        }
      }
      case None -> ()
    }
    qi = qi + 1
  }
  paths
}

// As `collectFileSigs`, but resolving extern-type aliases against the file's
// own declarations UNION `externSeed` — the extern types of the packages the
// file imports (own declarations win).  A public signature written against an
// imported extern type (e.g. `Std.Time.now(): Instant`, where `Instant` is an
// `extern type` in `Std.TimeHost`) must resolve to the real JVM class in both
// the registered sig and the emitted descriptor, or the method links against a
// nonexistent `<pkg>/<Alias>` class at runtime.
// A function-typed record field (`f: (A) -> R`) is called like a method,
// `r.f(args)` (D-progress-952): register its RESULT under
// `fnfield:<class>.<field>` so the call site can unbox/narrow the invoked
// function's boxed result exactly as a declared function's call would.
func registerFnFieldSig(
  into: in Map[String, JvmFuncSig],
  recClass: in String,
  fieldName: in String,
  fieldTy: in TypeExpr,
  owner: in String,
  recTps: in List[String],
  externTypes: in Map[String, String],
): Unit {
  val key = "fnfield:" + recClass + "." + fieldName
  if into.containsKey(key) {
    return
  }
  match fnFieldRetTe(fieldTy) {
    case Some(r) -> {
      val noPs: List[JvmType] = newList()
      into.add(
        key,
        JvmFuncSig(
          owner = recClass,
          params = noPs,
          ret = typeExprToJvmErasedExtern(r, owner, recTps, externTypes),
          paramNames = newList(),
          paramDefaults = newList(),
          paramModes = newList(),
          refElems = newList(),
          isIface = false,
          retGenericArgs = eagerlyResolveGenericArgs(
            returnTypeGenericArgsFiltered(Some(value = r), recTps),
            owner,
            externTypes
          ),
          closureRetTy = None,
          recordRetClass = None,
          retIsSelf = false,
          retIsUnsigned = isUnsignedTypeExpr(r),
          recordRetHead = recordRetHeadOf(Some(value = r)),
          ownTypeParams = newList(),
          declParamTypeExprs = newList(),
          declRetTypeExprRaw = None,
          declRetExternTypes = newMap(),
          // Never `invoke*`'d by name — the call site reads the field's
          // VALUE then invokes it through the lambda interface (D-progress-
          // 952). Recorded for symmetry only.
          jvmMethodName = fieldName
        )
      )
    }
    case None -> ()
  }
}

func fnFieldRetTe(te: in TypeExpr): Option[TypeExpr] {
  match te.kind {
    case TFunction(_, r) -> Some(value = r)
    case TParen(inner) -> fnFieldRetTe(inner)
    case _ -> None
  }
}

// Register the module-level `val` `decl` of package `owner` in the cross-package
// registry under `val:`-prefixed keys when its emitted static-field type is
// derivable without lowering the initialiser (see the IVal arm of
// `collectFileSigsSeeded`).
pub func registerModuleValSig(
  decl: in ValDecl,
  owner: in String,
  externTypes: in Map[String, String],
  into: in Map[String, JvmFuncSig],
): Unit {
  match decl.pattern.kind {
    case PBinding(vname, _) -> {
      match moduleValRegistryType(decl, owner, externTypes) {
        case Some(vty) -> {
          val vsig = JvmFuncSig(
            owner = owner,
            params = newList(),
            ret = vty,
            paramNames = newList(),
            paramDefaults = newList(),
            paramModes = newList(),
            refElems = newList(),
            isIface = false,
            // The declared element / type arguments (#8281), so an
            // indexed or matched read of the val narrows its erased
            // `Object` element like a local with the same annotation.
            retGenericArgs = moduleValGenericArgs(decl, owner, externTypes),
            closureRetTy = None,
            recordRetClass = None,
            // A module-level `val`'s type is never `Self`.
            retIsSelf = false,
            retIsUnsigned = false,
            recordRetHead = newList(),
            ownTypeParams = newList(),
            declParamTypeExprs = newList(),
            declRetTypeExprRaw = None,
            declRetExternTypes = newMap(),
            // `getstatic`, never `invoke*` — recorded for symmetry.
            jvmMethodName = vname
          )
          val vqkey = owner + "/val:" + vname
          if not into.containsKey(vqkey) {
            into.add(vqkey, vsig)
          }
          val vbkey = "val:" + vname
          if not into.containsKey(vbkey) {
            into.add(vbkey, vsig)
          }
        }
        case None -> ()
      }
    }
    case _ -> ()
  }
}

// Register the module `val`s of `checked`, the type-checked and desugared form of
// a bundled package's file, whose declarations carry the types the checker
// inferred for unannotated values (`Lyric.TypeChecker.annotateModuleVals`).  The
// raw registration skips an unannotated non-literal `val`, so an importer
// reading `pub val answer = helper() + 1` needed an annotation (#7777); the
// declaring package emits the field at this same annotated type.
pub func registerCheckedModuleVals(
  checked: in SourceFile,
  into: in Map[String, JvmFuncSig],
  externSeed: in Map[String, String],
): Unit {
  val owner = segmentsToJvmPath(checked.packageDecl.path.segments)
  val externTypes = ownAwareExternTypes(checked, externSeed)
  for it in checked.items {
    match it.kind {
      case IVal(decl) -> registerModuleValSig(decl, owner, externTypes, into)
      case _ -> ()
    }
  }
}

// True when `file` declares a module `val` whose JVM field type the raw
// registration cannot know: a simple binding with no annotation and a
// non-literal initialiser.
pub func fileHasInferredModuleVal(file: in SourceFile): Bool {
  val noExtern: Map[String, String] = newMap()
  for it in file.items {
    match it.kind {
      case IVal(decl) -> match decl.pattern.kind {
        case PBinding(_, _) -> match moduleValRegistryType(decl, "", noExtern) {
          case Some(_) -> ()
          case None -> {
            return true
          }
        }
        case _ -> ()
      }
      case _ -> ()
    }
  }
  false
}

// A restored package's head-only `impl I for R {}` (its contract carries no
// members): register each of I's methods on R, as
// `Msil.Codegen.registerRestoredImpl` does (#1602).  Without them a call on a
// value of the concrete record type had no signature and was emitted with an
// `Object` return the producer never declared (`NoSuchMethodError`, #8667).
// I declared in `file` registers from its declaration; I declared elsewhere
// has its methods in `into` already, under its own class, and they are
// copied, so this runs after every file of the bundle is collected.
pub func registerHeadOnlyImplsJvm(
  file0: in SourceFile,
  into: in Map[String, JvmFuncSig],
  externSeed: in Map[String, String],
): Unit {
  val file = pipeCBindingsToFuncs(file0)
  val owner = segmentsToJvmPath(file.packageDecl.path.segments)
  val externTypes = ownAwareExternTypes(file, externSeed)
  for it in file.items {
    match it.kind {
      // Not gated on `implIfaceExternDottedFqn`: `externTypes` also maps the
      // imported packages' Lyric types, so it reports another package's Lyric
      // interface as extern.  A host interface has no `<class>#` keys to copy.
      case IImpl(decl) -> {
        // An impl with members of an interface declared in another package gets the interface's
        // default methods the same way (`Lyric.ImplDefaults` sees one file, #9428); the copy
        // keeps a method the type already has.
        if decl.members.count == 0 or not isSome(implIfaceDeclJvm(file, decl.iface)) {
          val tgtClass = typeExprToJvmClass(decl.target, owner)
          val implTps = genericParamNames(decl.generics)
          match implIfaceDeclJvm(file, decl.iface) {
            case Some(idecl) -> {
              for im in idecl.members {
                match im {
                  case IMSig(sig) -> registerInstanceSigErased(
                    into,
                    tgtClass,
                    sig.name,
                    sig.params,
                    sig.ret,
                    owner,
                    withOwnGenericsJvm(implTps, sig.generics),
                    externTypes
                  )
                  case IMFunc(fn) -> registerInstanceSigErased(
                    into,
                    tgtClass,
                    fn.name,
                    fn.params,
                    fn.ret,
                    owner,
                    withOwnGenericsJvm(implTps, fn.generics),
                    externTypes
                  )
                  case IMAssoc(_) -> ()
                }
              }
            }
            case None -> copyIfaceSigsToClassJvm(into, implIfaceClassJvm(decl.iface, owner, externTypes), tgtClass)
          }
          if implTargetIsFileUnionJvm(file, decl) {
            markUnionTargetSigsIfaceJvm(into, tgtClass)
          }
        }
      }
      case _ -> ()
    }
  }
}

// The JVM class of the interface an `impl` names: a qualified path as
// written, a bare name through the file's imported declared types
// (`collectFileDeclaredTypeFqns`), else the file's own package.
func implIfaceClassJvm(iface: in ConstraintRef, owner: in String, externTypes: in Map[String, String]): String {
  val segs = iface.head.segments
  if segs.count > 1 {
    return segmentsToJvmPath(segs)
  }
  val name = if segs.count == 1 { segs[0] } else { "" }
  match mapGet(externTypes, name) {
    case Some(dotted) -> String.replace(dotted, ".", "/")
    case None -> match mapGet(externTypes, "~iface~" + name) {
      case Some(dotted) -> String.replace(dotted, ".", "/")
      case None -> owner + "/" + name
    }
  }
}

// Whether the target of `decl` is a union `file` declares: such a type is a sealed interface on the JVM, so a call
// on it is an `invokeinterface` (#9470).
func implTargetIsFileUnionJvm(file: in SourceFile, decl: in ImplDecl): Bool {
  val name = match decl.target.kind {
    case TRef(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }
    case TGenericApp(h, _) -> if h.segments.count == 1 { h.segments[0] } else { "" }
    case _ -> ""
  }
  if name == "" {
    return false
  }
  for it in file.items {
    match it.kind {
      case IUnion(u) -> if u.name == name { return true }
      case _ -> ()
    }
  }
  false
}

// Every method registered under the union's class is an interface method (the union is a sealed interface).
func markUnionTargetSigsIfaceJvm(into: in Map[String, JvmFuncSig], tgtClass: in String): Unit {
  val prefix = tgtClass + "#"
  val keys: List[String] = newList()
  for k in mapKeys(into) {
    if k.startsWith(prefix) {
      keys.add(k)
    }
  }
  for k in keys {
    match mapGet(into, k) {
      case Some(sig) -> {
        into.remove(k)
        into.add(k, sig.copy(isIface = true))
      }
      case None -> ()
    }
  }
}

// Each method registered under `ifClass` (`<ifClass>#<m>` and its arity
// key), registered under `tgtClass` as an instance method of that class,
// unless `tgtClass` already has one by that key.
func copyIfaceSigsToClassJvm(into: in Map[String, JvmFuncSig], ifClass: in String, tgtClass: in String): Unit {
  val prefix = ifClass + "#"
  val keys: List[String] = newList()
  for k in mapKeys(into) {
    if k.startsWith(prefix) {
      keys.add(k)
    }
  }
  for k in keys {
    val key = tgtClass + "#" + k.substring(prefix.length, k.length - prefix.length)
    if not into.containsKey(key) {
      match mapGet(into, k) {
        case Some(sig) -> into.add(key, sig.copy(owner = tgtClass, isIface = false))
        case None -> ()
      }
    }
  }
}

// The interface an `impl` names, when `file` itself declares it.
func implIfaceDeclJvm(file: in SourceFile, iface: in ConstraintRef): Option[InterfaceDecl] {
  val segs = iface.head.segments
  if segs.count == 0 {
    return None
  }
  val name = segs[segs.count - 1]
  for it in file.items {
    match it.kind {
      case IInterface(idecl) -> if idecl.name == name { return Some(value = idecl) }
      case _ -> ()
    }
  }
  None
}

pub func collectFileSigsSeeded(
  file0: in SourceFile,
  into: in Map[String, JvmFuncSig],
  externSeed: in Map[String, String],
  // #6929: bundle-wide ctor registry, fully populated across every file in
  // the bundle by the time ANY call to this function runs (`Jvm.Bridge`
  // now sequences all `collectFileCtors` calls before any
  // `collectFileSigsSeeded` call) — consulted as a fallback when
  // `recordRetClassOf`'s same-file-only pre-scan misses a function's
  // return-type record declared in a DIFFERENT file. Empty for a caller
  // with no bundle-wide ctor concept (e.g. `collectFileSigs`'s single-file
  // convenience wrapper) — `recordRetClassOfBundle` degrades to the
  // pre-existing same-file-only behavior when given an empty map.
  ctorReg: in Map[String, String],
): Unit {
  // A `@library` extern func registers like the body-less function it is
  // lowered to (D158), so calls to it resolve before codegen converts it.
  val file = pipeCBindingsToFuncs(file0)
  val owner = segmentsToJvmPath(file.packageDecl.path.segments)
  // Resolve `extern type` parameter/return descriptors to the real JVM class
  // (e.g. `JBAOS` -> `java/io/ByteArrayOutputStream`), not `<pkg>/<Alias>`
  // (#3334).  The emitted method descriptor in `lowerFunc` resolves the same
  // way, so the registered sig and the method stay in lockstep.
  val externTypes = ownAwareExternTypes(file, externSeed)
  // #6393: same-file `alias X = ...` table so a function-typed alias
  // annotation (`func adder(n: in Int): Handler`, `Handler = (Int) -> Int`)
  // registers its return/param types exactly like the literal
  // `(Int) -> Int` form already does, instead of the erasure below falling
  // to the "user type in the same package" guess (`JRef("<owner>/Handler")`
  // — a nonexistent class, `NoClassDefFoundError` at link time).  See
  // `Lyric.BareFuncRef`'s module doc §2.
  //
  // #6413 audit: for a user file this is now redundant with
  // `Lyric.TypeAliasResolve` (#6404), which already substituted the alias
  // reference before this file ever reached codegen. KEPT anyway: this
  // function is ALSO called on raw, un-resolved STDLIB source files
  // (`Jvm.Bridge`'s `collectFileSigsSeeded(stdlibFiles[ri], ...)` in the
  // bundled-JAR build), which are deliberately never run through the
  // pre-pass — see `Lyric.TypeAliasResolve`'s module doc and
  // `docs/03-decision-log.md` D-progress-752.
  val aliasTargets = BareFuncRef.collectFuncAliasTargets(file)
  // Same-file record names for `recordRetClassOf` (#6399): a bare pre-scan of
  // every `record` item declared in this file lets the return-type
  // computation below recover a LOCAL generic record's own raw class
  // (`Box[Int]` -> `Some("<owner>/Box")`) regardless of declaration order —
  // a function may be declared before the record it returns.
  val localRecordNames: Map[String, Bool] = newMap()
  var ri = 0
  while ri < file.items.count {
    match file.items[ri].kind {
      case IRecord(rd) -> localRecordNames.add(rd.name, true)
      // #6528: `IExposedRec` carries the identical `RecordDecl` shape as
      // `IRecord` — same pre-scan, so a same-file generic `exposed record`
      // returned by a function declared earlier in the file also resolves.
      case IExposedRec(rd) -> localRecordNames.add(rd.name, true)
      case _ -> ()
    }
    ri = ri + 1
  }
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        // A specialised copy of another package's generic resolves its type
        // names in that package's scope (D-progress-967).
        val fnExternTypes = originScopedExternTypes(decl, dottedPathOfSegments(file.packageDecl.path.segments), externTypes)
        // An `out`/`inout` parameter is declared as its place reference
        // `Lyric$Ref$<K>` in the JVM descriptor (#1763, D183), so the registry
        // records that type, the place's own type (`refElems`) and the
        // declared mode; call sites read the modes to pass places by
        // reference.
        // A generic function's own type parameters erase to Object in the
        // registered sig — the previous empty list let `T` fall to the
        // in-package class guess, so an unmonomorphized call's descriptor
        // referenced the phantom `Std/Core/T` (NoClassDefFoundError at
        // link time; hit by `unwrapOr` in parse_tests).
        val sigTps = genericParamNames(decl.generics)
        // #6393: resolve each param's declared type through a function-type
        // alias before erasure — see the `aliasTargets` comment above.
        val resolvedParams = resolveParamsFuncAlias(aliasTargets, decl.params)
        val params = holderAwareParamTypes(resolvedParams, owner, false, sigTps, fnExternTypes)
        val paramNames: List[String] = newList()
        val paramDefaults: List[Option[Expr]] = newList()
        val paramModes: List[ParamMode] = newList()
        var pi = 0
        while pi < decl.params.count {
          paramNames.add(decl.params[pi].name)
          paramDefaults.add(decl.params[pi].dflt)
          paramModes.add(decl.params[pi].mode)
          pi = pi + 1
        }
        // #6393: resolve the declared return type through a function-type
        // alias too, feeding `ret`/`sigClosureRetTy` below — see the
        // `aliasTargets` comment above.  `retGenericArgs`/`recordRetClass`
        // stay on the ORIGINAL `decl.ret`: neither ever matches a bare
        // `TRef` naming a function-type alias (no generic args, no known
        // record name), so resolving through the alias there would be a
        // no-op at best.
        val resolvedRet = match decl.ret {
          case Some(te) -> Some(value = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, te))
          case None -> None
        }
        // An async generator's *factory* returns the synthesised generator
        // object (an Iterable), not its declared element type — so the call
        // site must store/use a reference, not `decl.ret` (e.g. the `Int`
        // element type).  Record Object for it; everything else uses the
        // declared return.
        val ret = if decl.isAsync and funcBodyContainsYield(decl) {
          JRef(className = "java/lang/Object")
        } else {
          match resolvedRet {
            case Some(te) -> typeExprToJvmErasedExtern(te, owner, sigTps, fnExternTypes)
            case None -> JVoid
          }
        }
        // The async-generator arm above claims `ret` for the synthesised
        // generator object, not `decl.ret` itself — closureRetTy must come
        // from the SAME source `ret` was derived from, or a generator
        // factory declared `(...) -> R` would wrongly register R as its own
        // invoke-result type.
        // Explicitly annotated: an un-annotated if/else with a bare `None`
        // arm degrades to Option<object> under the self-hosted MSIL
        // emitter's context-free lowering (#4965 family) — caught by the
        // ilverify gate as a stack-type mismatch in this very function.
        val sigClosureRetTy: Option[JvmType] = if decl.isAsync and funcBodyContainsYield(decl) {
          None
        } else {
          closureRetTypeOf(resolvedRet, owner, sigTps, fnExternTypes)
        }
        // Same generator exclusion as `sigClosureRetTy` above: the actual
        // runtime return is the synthesised generator object, not `decl.ret`,
        // so recovering a record class from `decl.ret` would be wrong there.
        val sigRecordRetClass: Option[String] = if decl.isAsync and funcBodyContainsYield(decl) {
          None
        } else {
          match recordRetClassOf(decl.ret, owner, localRecordNames) {
            case Some(cls) -> Some(value = cls)
            case None -> recordRetClassOfBundle(decl.ret, owner, ctorReg, externTypes)
          }
        }
        // #6754 (finding 1.2a): same async-generator exclusion as
        // `sigClosureRetTy`/`sigRecordRetClass` above — the synthesised
        // generator object is never `UInt`/`ULong`, only `resolvedRet` (the
        // ACTUAL declared return, alias-resolved) is.
        val sigRetIsUnsigned: Bool = if decl.isAsync and funcBodyContainsYield(decl) {
          false
        } else {
          match resolvedRet {
            case Some(te) -> isUnsignedTypeExpr(te)
            case None -> false
          }
        }
        // The raw declared parameter TypeExprs, index-aligned with
        // `paramNames` — feeds `inferGenericReturnArgsFromCallArgs`'s
        // per-parameter unification at a call site where the DECLARED return
        // depends on this function's own type params (`Option[V]` for
        // `mapGet[K, V]`), so `returnTypeGenericArgsFiltered`'s conservative
        // bail above doesn't leave every such call's match/index-bound
        // result erased to `Object` (#7337).
        val declParamTypeExprsForSig: List[TypeExpr] = newList()
        var dpi = 0
        while dpi < resolvedParams.count {
          declParamTypeExprsForSig.add(resolvedParams[dpi].ty)
          dpi = dpi + 1
        }
        val sig = JvmFuncSig(
          owner = owner,
          params = params,
          ret = ret,
          paramNames = paramNames,
          paramDefaults = paramDefaults,
          paramModes = paramModes,
          refElems = holderAwareRefElems(resolvedParams, owner, false, sigTps, fnExternTypes),
          isIface = false,
          // An async generator's call is the generated `Iterable`, whose one
          // type argument is the declared element type -- not the element
          // type's own arguments, which would narrow each `Option[Int]` a
          // `for` reads to `Integer` (#7750).
          retGenericArgs = eagerlyResolveGenericArgs(
            if decl.isAsync and funcBodyContainsYield(decl) {
              generatorIterableGenericArgs(decl.ret, sigTps)
            } else {
              returnTypeGenericArgsFiltered(decl.ret, sigTps)
            },
            owner,
            fnExternTypes
          ),
          closureRetTy = sigClosureRetTy,
          recordRetClass = sigRecordRetClass,
          // A free function's return type is never `Self` (only legal on an
          // interface/impl/record method signature) — always false here.
          retIsSelf = false,
          retIsUnsigned = sigRetIsUnsigned,
          recordRetHead = newList(),
          ownTypeParams = sigTps,
          declParamTypeExprs = declParamTypeExprsForSig,
          // Same async-generator exclusion as `sigClosureRetTy`/
          // `sigRecordRetClass`/`sigRetIsUnsigned` above: the synthesised
          // generator object is never a generic instantiation of this
          // function's own type params, only `resolvedRet` (the actual
          // declared return) is.
          declRetTypeExprRaw = if decl.isAsync and funcBodyContainsYield(decl) { None } else { resolvedRet },
          declRetExternTypes = fnExternTypes,
          // A no-op (returns `decl.name` unchanged) for a plain free
          // function; mangles a dot-named function's name into
          // `TypeName$member` — see `jvmDotMethodName`'s doc comment (#7501).
          jvmMethodName = jvmDotMethodNameFromDeclName(decl.name)
        )
        // Qualified key (`Std/Testing/assertEqualInt`) is unique across the
        // bundle, so two packages exporting the same short name (e.g.
        // `fromString` in `Std.Json` and `Std.Yaml`) no longer collide
        // silently — call sites with a qualified path resolve via this key
        // (#1680).
        val qkey = owner + "/" + decl.name
        if not into.containsKey(qkey) {
          into.add(qkey, sig)
        }
        // Arity-suffixed qualified key (`Std/Testing/assertEqualInt@2`) is
        // ALSO namespaced by `owner`, exactly like `qkey` above — never
        // visibility-gated (#7154 review follow-up): a same-name-different-
        // arity overload's qualified self-call (or cross-package call to a
        // legally-visible overload) must still land on the exact descriptor,
        // not silently fall back to whichever overload's plain `qkey` won
        // first-wins registration (`Std.String.substring`'s VerifyError
        // class, see the bare-key comment below).
        val akey = qkey + "@" + toString(decl.params.count)
        if not into.containsKey(akey) {
          into.add(akey, sig)
        }
        // Package-scoped bare keys (`owner::name`, `owner::name@arity`) are
        // registered UNCONDITIONALLY — same-package bare calls to a
        // package-private function are always legal, and `resolveGeneralFuncSig`
        // consults these before falling back to the bundle-wide bare keys
        // below (04_calls.l).
        val scopedKey = owner + "::" + decl.name
        if not into.containsKey(scopedKey) {
          into.add(scopedKey, sig)
        }
        val scopedAkey = scopedKey + "@" + toString(decl.params.count)
        if not into.containsKey(scopedAkey) {
          into.add(scopedAkey, sig)
        }
        // Bare key kept for unqualified intra-package calls (first-wins on
        // collision, matching pre-1680 behaviour for compatibility) — but ONLY
        // for a function legally callable from another package (an explicit
        // `pub`/`internal` modifier, #6853). A package-private function
        // (`visibility == None`) is reachable only within its own declaring
        // package, and that same-package path is now covered by the scoped
        // key above; registering it here too would let an unscoped bare call
        // from an UNRELATED, unimported package silently resolve to it — a
        // candidate the type checker's own `checkImportedVisibility`/T0097
        // gate would reject — mirroring the MSIL fix for the identical gap
        // (the visibility gate MSIL's former bundle-wide name map had, #6851).
        val bundleCallable = match decl.visibility { case Some(_) -> true; case None -> false }
        // Another package's bare-name overlay never re-points at a
        // package-private function (`Jvm.Bridge.overlayOwnerNamesJvm`): the
        // marker names the private overload's arity, and a name-only marker
        // counts only while no overload of the name is exported.
        val privateArityKey = owner + "/~private~" + decl.name + "@" + toString(decl.params.count)
        val privateNameKey = owner + "/~privname~" + decl.name
        val publicNameKey = owner + "/~public~" + decl.name
        if not bundleCallable and not into.containsKey(privateArityKey) {
          into.add(privateArityKey, sig)
        }
        if not bundleCallable and not into.containsKey(privateNameKey) {
          into.add(privateNameKey, sig)
        }
        if bundleCallable and not into.containsKey(publicNameKey) {
          into.add(publicNameKey, sig)
        }
        // A function, dot-named ones included, is called by its site, its
        // package-scoped key or its qualified key, so it has no bundle-wide bare
        // key (`siteDotNamedSigJvm`, `resolveGeneralFuncSig`).  Only a wire's
        // factory keeps a bare `Wire.method` key (`registerStaticWireSig`).
        // #6393: a "bareref:"-prefixed key marks `decl.name` as eligible to
        // be referenced bare as a first-class function value (`apply(double,
        // 21)`) — see `Lyric.BareFuncRef.isEligibleBareFuncRefTarget` and the
        // matching lookup at the `lowerExpr` EPath fallback
        // (`jvm/codegen/02_exprs.l`).  Reuses `sig` as-is: only its
        // `params.count` (the forwarding closure's arity) is read back.
        if BareFuncRef.isEligibleBareFuncRefTarget(decl) and not into.containsKey("bareref:" + scopedKey) {
          into.add("bareref:" + scopedKey, sig)
        }
      }
      case IProtected(decl) -> {
        // J3 M-3: register each protected entry / helper method under the
        // instance-method key `<class>#<method>` so `c.increment()` resolves to
        // the real descriptor (e.g. `()V`) instead of the `()Object` guess.
        val protClass = owner + "/" + decl.name
        val protTps = genericParamNames(decl.generics)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case PMEntry(ed) -> {
              registerInstanceSigErased(into, protClass, ed.name, ed.params, ed.ret, owner, protTps, externTypes)
            }
            case PMFunc(fn) -> {
              registerInstanceSigErased(into, protClass, fn.name, fn.params, fn.ret, owner, protTps, externTypes)
            }
            case PMField(pf) -> {
              match pf {
                case PFVar(name, ty, _, _, _, _) -> registerFieldElemSig(
                  into,
                  protClass,
                  name,
                  ty,
                  owner,
                  protTps,
                  externTypes,
                  ctorReg,
                  localRecordNames
                )
                case PFLet(name, ty, _, _, _, _) -> registerFieldElemSig(
                  into,
                  protClass,
                  name,
                  ty,
                  owner,
                  protTps,
                  externTypes,
                  ctorReg,
                  localRecordNames
                )
                case PFImmutable(f) -> registerFieldElemSig(
                  into,
                  protClass,
                  f.name,
                  f.ty,
                  owner,
                  protTps,
                  externTypes,
                  ctorReg,
                  localRecordNames
                )
              }
            }
            case _ -> ()
          }
          mi = mi + 1
        }
      }
      case IRecord(decl) -> {
        // Register record instance methods (`RMFunc`) under `<class>#<method>`
        // too, so a method call on a record receiver resolves precisely (same
        // `()Object`-guess gap as protected entries).
        val recClass = owner + "/" + decl.name
        // Generic type params erase to `Object` so the registered descriptor
        // matches what `lowerRecordMethod` emits (#2865).
        val recTps = genericParamNames(decl.generics)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case RMFunc(fn) -> {
              registerInstanceSigErased(
                into,
                recClass,
                fn.name,
                fn.params,
                fn.ret,
                owner,
                withOwnGenericsJvm(recTps, fn.generics),
                externTypes
              )
            }
            case RMField(f) -> {
              registerFieldElemSig(into, recClass, f.name, f.ty, owner, recTps, externTypes, ctorReg, localRecordNames)
              registerFnFieldSig(into, recClass, f.name, f.ty, owner, recTps, externTypes)
            }
            case _ -> ()
          }
          mi = mi + 1
        }
      }
      // #6526: `IExposedRec` carries the identical `RecordDecl` shape as
      // `IRecord` — same registration.  Missing this arm left every
      // `exposed record`'s instance methods/fields unregistered, so a
      // method call or compound-assignment on one resolved to the
      // `()Object` guess instead of the real descriptor.
      case IExposedRec(decl) -> {
        val recClass = owner + "/" + decl.name
        val recTps = genericParamNames(decl.generics)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case RMFunc(fn) -> {
              registerInstanceSigErased(
                into,
                recClass,
                fn.name,
                fn.params,
                fn.ret,
                owner,
                withOwnGenericsJvm(recTps, fn.generics),
                externTypes
              )
            }
            case RMField(f) -> {
              registerFieldElemSig(into, recClass, f.name, f.ty, owner, recTps, externTypes, ctorReg, localRecordNames)
              registerFnFieldSig(into, recClass, f.name, f.ty, owner, recTps, externTypes)
            }
            case _ -> ()
          }
          mi = mi + 1
        }
      }
      // Register the synthesised `toX` conversion method (#5956) under
      // `<wrapperClass>#toX` so `v.toInt()` on a distinct/range-subtype
      // receiver resolves through the ordinary `<class>#<method>` instance
      // dispatch (`lowerMethodCall`'s `ctx.funcSigs` lookup) instead of
      // falling through to the "no known method" fallback. `Jvm.Lowering`'s
      // `jvmDistinctConvName` picks the SAME name the emitted method carries
      // — no conversion method (and no registration) for a non-convertible
      // underlying type (`""`).
      case IDistinctType(decl) -> {
        val distClass = owner + "/" + decl.name
        val inner = typeExprToJvm(decl.underlying, owner)
        // The `$value` accessor, so a distinct value renders as its
        // underlying value when stringified (D-progress-968).
        registerInstanceSigErased(
          into,
          distClass,
          "$value",
          newList(),
          Some(value = decl.underlying),
          owner,
          newList(),
          externTypes
        )
        val convName = jvmDistinctConvName(inner)
        if convName.length > 0 {
          val noParams: List[Param] = newList()
          registerInstanceSigErased(
            into,
            distClass,
            convName,
            noParams,
            Some(value = decl.underlying),
            owner,
            newList(),
            externTypes
          )
        }
        // Static `from`/`tryFrom` construction API (#5956): registered under
        // the same `<TypeName>.<member>` dot-key `lowerMethodCall`'s existing
        // dot-named-static-call arm already dispatches through (the
        // `AppWire.bootstrap()` mechanism), so the call site needs no
        // special-casing of its own. `tryFrom`'s `retGenericArgs` —
        // pre-resolved via `eagerlyResolveGenericArgs`, exactly like a real
        // generic function's declared return (#4877) — lets
        // `scrutineeGenericArgs` recognise `Type.tryFrom(x)` as a
        // `Result[Type, String]` instantiation, so a `match`/`?`/`let`-bind
        // on it unboxes the erased `Ok`/`Err` payload back to the real
        // distinct-type class instead of leaving it `java.lang.Object` — the
        // JVM-erasure counterpart of `Lyric.Mono`'s front-end recognition of
        // this same call shape (#5841).
        val noParamNames: List[String] = newList()
        val noParamDefaults: List[Option[Expr]] = newList()
        val noParamModes: List[ParamMode] = newList()
        // #6664: register BOTH the bundle-global bare key (`<TypeName>.from`,
        // legacy first-wins shape, kept for a call site that never shadows)
        // AND a package-scoped key (`<owner>::<TypeName>.from`) — mirrors
        // `addCtorKeys`/`ctorClassFor`'s scoped-key-wins pattern that fixed
        // the identical same-simple-name collision for union cases (#5976).
        // Without the scoped key, two different packages each declaring
        // their own distinct/range-subtype named e.g. `Age` collide on the
        // bare `"Age.from"` key: whichever package's file this pre-scan
        // visits FIRST wins the bundle-wide registration, and every OTHER
        // package's `Age.from(...)`/`Age.tryFrom(...)` call site silently
        // resolves through the wrong package's class + range bounds
        // (`lowerMethodCall`'s `mapGet(ctx.funcSigs, ...)` has no way to
        // tell them apart from the bare key alone). `lowerMethodCall` now
        // consults the scoped key first via `ctx.pkgName`, so each
        // package's own call sites always resolve to their OWN type.
        val fromKey = decl.name + ".from"
        val fromParams: List[JvmType] = newList()
        fromParams.add(inner)
        val fromSig = JvmFuncSig(
          owner = distClass,
          params = fromParams,
          ret = JRef(className = distClass),
          paramNames = noParamNames,
          paramDefaults = noParamDefaults,
          paramModes = noParamModes,
          refElems = newList(),
          isIface = false,
          retGenericArgs = newList(),
          closureRetTy = None,
          recordRetClass = None,
          retIsSelf = false,
          retIsUnsigned = false,
          recordRetHead = newList(),
          ownTypeParams = newList(),
          declParamTypeExprs = newList(),
          declRetTypeExprRaw = None,
          declRetExternTypes = newMap(),
          // Lives on `distClass`, its OWN dedicated class — nothing to
          // mangle against (#7501).
          jvmMethodName = "from"
        )
        if not into.containsKey(fromKey) {
          into.add(fromKey, fromSig)
        }
        val fromScopedKey = owner + "::" + fromKey
        if not into.containsKey(fromScopedKey) {
          into.add(fromScopedKey, fromSig)
        }
        val tryFromKey = decl.name + ".tryFrom"
        val tryFromParams: List[JvmType] = newList()
        tryFromParams.add(inner)
        val selfSeg: List[String] = newList()
        selfSeg.add(decl.name)
        val selfTe = TypeExpr(kind = TRef(path = ModulePath(segments = selfSeg, span = decl.span)), span = decl.span)
        val stringSeg: List[String] = newList()
        stringSeg.add("String")
        val stringTe = TypeExpr(kind = TRef(path = ModulePath(segments = stringSeg, span = decl.span)), span = decl.span)
        val rawArgs: List[TypeExpr] = newList()
        rawArgs.add(selfTe)
        rawArgs.add(stringTe)
        val tryFromSig = JvmFuncSig(
          owner = distClass,
          params = tryFromParams,
          ret = JRef(className = "Std/Core/Result"),
          paramNames = noParamNames,
          paramDefaults = noParamDefaults,
          paramModes = noParamModes,
          refElems = newList(),
          isIface = false,
          retGenericArgs = eagerlyResolveGenericArgs(rawArgs, owner, externTypes),
          closureRetTy = None,
          recordRetClass = None,
          retIsSelf = false,
          // `Type.tryFrom(x)` is `ECall(EMember(…), …)` — same as `fromSig`.
          retIsUnsigned = false,
          recordRetHead = newList(),
          ownTypeParams = newList(),
          declParamTypeExprs = newList(),
          declRetTypeExprRaw = None,
          declRetExternTypes = newMap(),
          // Lives on `distClass`, its OWN dedicated class — nothing to
          // mangle against (#7501).
          jvmMethodName = "tryFrom"
        )
        if not into.containsKey(tryFromKey) {
          into.add(tryFromKey, tryFromSig)
        }
        val tryFromScopedKey = owner + "::" + tryFromKey
        if not into.containsKey(tryFromScopedKey) {
          into.add(tryFromScopedKey, tryFromSig)
        }
      }
      case IImpl(decl) -> {
        // Register each impl method under `<targetClass>#<methodName>` so that
        // call sites (`lowerMethodCall` J3 M-3 path) emit a precisely-typed
        // `invokevirtual` rather than the `()Object` guess (#1722).
        val tgtClass = typeExprToJvmClass(decl.target, owner)
        // #5931: an extern-interface impl registers through the impl-aware,
        // slice-narrowing path so this registration stays in lockstep with
        // what `lowerImplMethod` (below) actually emits for the SAME impl —
        // see `implTypeExprToJvm`'s doc comment.
        val isExternIfaceReg = match implIfaceExternDottedFqn(decl.iface, externTypes) {
          case Some(_) -> true
          case None -> false
        }
        // An impl for a generic target erases its type parameters like the
        // target's own methods do (#7704), matching `lowerImplMethod`.
        val implTps = genericParamNames(decl.generics)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> {
              if isExternIfaceReg {
                registerInstanceSigImplExtern(into, tgtClass, fn.name, fn.params, fn.ret, owner, externTypes)
              } else {
                registerInstanceSigErased(
                  into,
                  tgtClass,
                  fn.name,
                  fn.params,
                  fn.ret,
                  owner,
                  withOwnGenericsJvm(implTps, fn.generics),
                  externTypes
                )
              }
            }
            case IMplAssoc(_) -> ()
          }
          mi = mi + 1
        }
        if implTargetIsFileUnionJvm(file, decl) {
          markUnionTargetSigsIfaceJvm(into, tgtClass)
        }
      }
      case IInterface(decl) -> {
        // Register each interface member under `<ifaceClass>#<method>` with
        // `isIface = true` so a call on an interface-typed receiver emits
        // `invokeinterface` — the `()Object`-guess `invokevirtual` against an
        // interface owner fails class-load verification (#3687).  Params and
        // return mirror the abstract-method emission (`IInterface` arm of
        // `codegenPackageWithSigs`) exactly so the descriptors stay in lockstep.
        val ifClass = owner + "/" + decl.name
        // Generic type params, so retGenericArgs registration can guard against a
        // bare reference to the interface's OWN type parameter the same way
        // `recTps` guards `IRecord` above (#5050).
        val ifaceTps = genericParamNames(decl.generics)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMSig(sig) -> {
              registerIfaceSig(
                into,
                ifClass,
                sig.name,
                sig.params,
                sig.ret,
                owner,
                externTypes,
                withOwnGenericNames(ifaceTps, sig.generics)
              )
            }
            case IMFunc(fn) -> {
              registerIfaceSig(
                into,
                ifClass,
                fn.name,
                fn.params,
                fn.ret,
                owner,
                externTypes,
                withOwnGenericNames(ifaceTps, fn.generics)
              )
            }
            case IMAssoc(_) -> ()
          }
          mi = mi + 1
        }
      }
      case IOpaque(decl) -> {
        // Erased-Object receiver fallback (#3044): register each opaque field
        // under the `field:<name>` key (owner class + declared type) so a
        // member read on a statically-Object receiver — e.g. the match
        // binding on `tryInto()`'s `Ok` payload — can checkcast to the owner
        // and read through its `$<name>()` accessor.  First-wins on
        // cross-type field-name collisions, mirroring the MSIL
        // `fieldTokensByName` package-level reverse lookup.
        if decl.hasBody {
          val opqCls = owner + "/" + decl.name
          val opqTps = genericParamNames(decl.generics)
          var mi = 0
          while mi < decl.members.count {
            match decl.members[mi] {
              case OMField(f) -> {
                registerFieldElemSig(into, opqCls, f.name, f.ty, owner, opqTps, externTypes, ctorReg, localRecordNames)
                val fkey = "field:" + f.name
                if not into.containsKey(fkey) {
                  val fPs: List[JvmType] = newList()
                  into.add(
                    fkey,
                    JvmFuncSig(
                      owner = opqCls,
                      params = fPs,
                      // Extern-alias + generic-erasure aware (same reason as the
                      // opaque-field arm of `collectFileCasesExtern`): the
                      // accessor's declared return otherwise names `<pkg>/<Alias>`.
                      ret = typeExprToJvmErasedExtern(f.ty, owner, opqTps, externTypes),
                      paramNames = newList(),
                      paramDefaults = newList(),
                      paramModes = newList(),
                      refElems = newList(),
                      isIface = false,
                      retGenericArgs = eagerlyResolveGenericArgs(returnTypeGenericArgsFiltered(Some(f.ty), opqTps), owner, externTypes),
                      closureRetTy = None,
                      recordRetClass = None,
                      // An opaque field accessor's declared type is never `Self`.
                      retIsSelf = false,
                      retIsUnsigned = false,
                      recordRetHead = newList(),
                      ownTypeParams = newList(),
                      declParamTypeExprs = newList(),
                      declRetTypeExprRaw = None,
                      declRetExternTypes = newMap(),
                      // The call site (02_exprs.l) derives the accessor name
                      // itself, as `"$" + memberName`, so this is unused —
                      // recorded for symmetry/documentation only.
                      jvmMethodName = "$" + f.name
                    )
                  )
                }
              }
              case OMInvariant(_) -> ()
            }
            mi = mi + 1
          }
        }
      }
      case IWire(decl) -> {
        // J3 M-3: register the wire's static factory methods under the
        // `<wireShortName>.<method>` key so `AppWire.bootstrap()` /
        // `AppWire.svc()` resolve to `invokestatic <wireClass>.<method>` with the
        // real descriptor.  `bootstrap()V` runs the bindings; each exposed
        // binding gets a `()T` accessor returning its declared type.
        val wireClass = owner + "/" + decl.name
        // bootstrap(...)V: the descriptor must include every `@provided`
        // parameter's type, in declaration order — `lowerWire` emits
        // `bootstrap` with exactly these params (#5013 follow-up).  A
        // registered zero-arg signature here made `<Wire>.bootstrap(args)`
        // resolve to the wrong (nonexistent) overload at call sites, so any
        // wire with a `@provided` member threw `NoSuchMethodError` at
        // runtime despite compiling cleanly.
        val bootstrapPs: List[JvmType] = newList()
        var ppi = 0
        while ppi < decl.members.count {
          match decl.members[ppi] {
            case WMProvided(_, pty, _) -> bootstrapPs.add(typeExprToJvm(pty, owner))
            case _ -> ()
          }
          ppi = ppi + 1
        }
        registerStaticWireSig(into, decl.name, wireClass, "bootstrap", bootstrapPs, JVoid)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case WMSingleton(bname, bty, _, _) -> {
              if wireExposes(decl, bname) {
                registerStaticWireSig(into, decl.name, wireClass, bname, newList(), typeExprToJvm(bty, owner))
              }
            }
            case WMLocal(bname, btyOpt, _, _) -> {
              if wireExposes(decl, bname) {
                val rt = match btyOpt { case Some(t) -> typeExprToJvm(t, owner); case None -> JRef(className = "java/lang/Object") }
                registerStaticWireSig(into, decl.name, wireClass, bname, newList(), rt)
              }
            }
            // An exposed `@provided` member or `bind` has an accessor too (`lowerWire`, D1447).
            case WMProvided(pname, pty, _) -> {
              if wireExposes(decl, pname) {
                registerStaticWireSig(into, decl.name, wireClass, pname, newList(), typeExprToJvm(pty, owner))
              }
            }
            case WMBind(iface, _, _) -> {
              val bindName = match iface.kind { case TRef(path) -> lastSegment(path); case _ -> "__bind" }
              if wireExposes(decl, bindName) {
                registerStaticWireSig(into, decl.name, wireClass, bindName, newList(), typeExprToJvm(iface, owner))
              }
            }
            case _ -> ()
          }
          mi = mi + 1
        }
      }
      case IVal(decl) -> {
        // Register module-level `val`s in the cross-package registry so a
        // consumer package's bare reference emits `getstatic <owner>.<name>`
        // instead of the silent `aconst_null` fallback (docs/59 §4.4 — the
        // store side already panics since m-23, the load side was silent).
        // Registered under `val:`-prefixed keys (same idiom as the `field:`
        // opaque-field keys): the bare `val:<name>` key is import-aware — the
        // bridge's `importAwareRegistry` re-points `<owner>/<bare>` keys per
        // file — and `<owner>/val:<name>` is the qualified form.  Only vals
        // whose emitted static-field type is knowable WITHOUT lowering the
        // initialiser are registered (an explicit annotation, or a literal
        // init): for the rest, `prelowerModuleVals` derives the field type
        // from the lowered initialiser in the DECLARING package's context, so
        // a registry guess here would mis-descriptor the cross-package
        // `getstatic` (NoSuchFieldError at run time).  The bundle registers
        // those from the declaring package's type-checked file instead
        // (`registerCheckedModuleVals`, #7777).
        registerModuleValSig(decl, owner, externTypes, into)
      }
      case IEnum(decl) -> {
        val enumExported = match file.items[i].visibility { case Some(_) -> true; case None -> false }
        // Enum-case value/pattern resolution (docs/59 §4.4): register each
        // variant under the type-scoped `enumty:<Enum>.<Case>` key and the bare
        // `enumcase:<Case>` key (plus its `<owner>/`-qualified form so the
        // bridge's import-aware overlay re-points the bare key per file), sig
        // owner = the declaring enum's JVM class.  Mirrors the MSIL
        // `registerEnumDeclMsil` ordinal registry; on the JVM a variant is the
        // `public static final` singleton field `lowerEnum` emits, read via
        // `getstatic` and pattern-tested by reference identity.
        val enumCls = owner + "/" + decl.name
        // Package-qualified key (`enumpkg:<dotted package>.<Case>`, e.g.
        // "enumpkg:Std.Http.GET"), alongside the type-scoped `enumty:<Enum>.<Case>`
        // key above: Lyric enum cases are conventionally referenced through
        // their declaring PACKAGE, not an explicit `<EnumType>.` segment
        // (`Std.Http.GET`, not `Std.Http.HttpMethod.GET`) — mirrors MSIL's
        // `registerEnumDeclMsil` `qn = pkgName + "." + cn` key (#5769, JVM
        // parity for MSIL's #5737 fix). `owner` is the JVM slash-path
        // (`Std/Http`); the source-level dotted package name is the same
        // segments joined with `.` instead.
        val dottedPkg = owner.replace("/", ".")
        var eci = 0
        while eci < decl.cases.count {
          val ecn = decl.cases[eci].name
          val esig = JvmFuncSig(
            owner = enumCls,
            params = newList(),
            ret = JRef(className = enumCls),
            paramNames = newList(),
            paramDefaults = newList(),
            paramModes = newList(),
            refElems = newList(),
            isIface = false,
            retGenericArgs = newList(),
            closureRetTy = None,
            recordRetClass = None,
            // An enum case value's type is never `Self`.
            retIsSelf = false,
            // Keyed `enum:`/`enumcase:`-prefixed, never a bare name, and a
            // nullary case reference is `EMember`, never `ECall`.
            retIsUnsigned = false,
            recordRetHead = newList(),
            ownTypeParams = newList(),
            declParamTypeExprs = newList(),
            declRetTypeExprRaw = None,
            declRetExternTypes = newMap(),
            // `getstatic`, never `invoke*` — recorded for symmetry.
            jvmMethodName = ecn
          )
          // #6683: each tier below gets its OWN key prefix (`enumty:` /
          // `enumfull:` / `enumpkg:`) so a type-scoped, package-scoped, or
          // (package, TYPE)-scoped key can never alias one another just
          // because `dottedPkg`/`decl.name` are ordinary user-controlled
          // identifiers whose concatenation happens to collide (e.g.
          // package `Std.Http` declaring `enum Status { case Ok }` — old
          // epkey "enum:Std.Http.Ok" — versus package `Std` declaring
          // `enum Http { case Ok }` — old efkey "enum:Std.Http.Ok" too).
          // Sharing one flat "enum:" namespace meant the `not containsKey`
          // guard on one tier could silently skip registering an unrelated
          // entry in a DIFFERENT tier that happened to produce the same
          // string, with no poison/ambiguity detection at all (the #6640
          // poison mechanism only fires on a same-KEY-same-tier conflict).
          val etkey = "enumty:" + decl.name + "." + ecn
          if not into.containsKey(etkey) {
            into.add(etkey, esig)
          }
          // The bare `enumty:` key is bundle-global first-wins, so two
          // packages each declaring an enum with the SAME type name (the
          // stdlib's `Std.Log.LogLevel` and a library's own
          // `Std.Logging.LogLevel`) would share it. The `<owner>/`-qualified
          // form lets the bridge's `importAwareRegistry` re-point the bare
          // key at the enum the file actually sees, as it does for
          // `enumcase:`.
          val eqtkey = owner + "/" + etkey
          if not into.containsKey(eqtkey) {
            into.add(eqtkey, esig)
          }
          // #6640: the package-scoped key below is (package, case) only —
          // it omits the enum's own TYPE name — so two DIFFERENT enums
          // declared in the SAME package sharing a case name (e.g. `enum
          // Status { case Ok }` and `enum Health { case Ok }`) collide on
          // it, and the `not containsKey` guard silently kept whichever
          // enum registered first. Register the genuinely unambiguous
          // (package, TYPE, case)-scoped key first — always safe, since
          // `enumCls` bakes in the exact declaring class, so it can never
          // collide with another enum's entry — then guard the
          // (package, case)-only key: if it already names a DIFFERENT
          // enum, poison it (`enumVariantClassByPkg` refuses a poisoned
          // key) instead of leaving it pointed at whichever enum
          // registered first.
          val efkey = "enumfull:" + dottedPkg + "." + decl.name + "." + ecn
          if not into.containsKey(efkey) {
            into.add(efkey, esig)
          }
          val epkey = "enumpkg:" + dottedPkg + "." + ecn
          match mapGet(into, epkey) {
            case Some(existingSig) -> {
              if existingSig.owner != enumCls {
                val ambigKey = "enumpkgambig:" + dottedPkg + "." + ecn
                if not into.containsKey(ambigKey) {
                  into.add(ambigKey, esig)
                }
              }
            }
            case None -> into.add(epkey, esig)
          }
          val ebkey = "enumcase:" + ecn
          match mapGet(into, ebkey) {
            case Some(firstSig) -> {
              // A second, different enum declaring this bare case name: the
              // bare key keeps the first-registered enum, which is only a
              // sound answer where the file sees the first one.  Record the
              // collision (its `owner` lists every declaring enum class,
              // comma-separated) so a bare reference with no visible declarer
              // is T0222, not a pick by registration order
              // (`enumCaseClassBareScoped`).
              val ambigBareKey = "enumcaseambig:" + ecn
              val declaring = match mapGet(into, ambigBareKey) { case Some(prior) -> prior.owner; case None -> firstSig.owner }
              if not listContainsStr(split(declaring, ",").toList(), enumCls) {
                into.remove(ambigBareKey)
                into.add(ambigBareKey, esig.copy(owner = declaring + "," + enumCls))
              }
            }
            case None -> into.add(ebkey, esig)
          }
          val eqkey = owner + "/enumcase:" + ecn
          if not into.containsKey(eqkey) {
            into.add(eqkey, esig)
          }
          val privateCaseKey = owner + "/~privname~enumcase:" + ecn
          if not enumExported and not into.containsKey(privateCaseKey) {
            into.add(privateCaseKey, esig)
          }
          eci = eci + 1
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// The generic arguments of a module-level `val`'s explicit annotation
// (`List[String]` -> `[String]`, `slice[T]`/`array[N, T]` -> `[T]`), resolved
// in the declaring package's context; empty without an annotation.
func moduleValGenericArgs(decl: in ValDecl, owner: in String, externTypes: in Map[String, String]): List[TypeExpr] {
  match decl.ty {
    case Some(te) -> {
      val noParams: List[String] = newList()
      val viaApp = annotationGenericArgsFiltered(te, noParams)
      if viaApp.count > 0 {
        eagerlyResolveGenericArgs(viaApp, owner, externTypes)
      } else {
        val elems: List[TypeExpr] = newList()
        match te.kind {
          case TSlice(elem) -> elems.add(elem)
          case TArray(_, elem) -> elems.add(elem)
          case _ -> ()
        }
        eagerlyResolveGenericArgs(elems, owner, externTypes)
      }
    }
    case None -> newList()
  }
}

// The exact JVM static-field type a module-level `val` will be emitted with,
// when that is derivable without lowering the initialiser: the resolved
// explicit annotation, or a literal init's type (mirroring both the literal
// arm of `inferValType` and the width rule literal lowering applies).  `None`
// for an unannotated non-literal init — its field type only exists after
// `prelowerModuleVals` lowers the initialiser, so it cannot be promised to
// other packages.
func moduleValRegistryType(decl: in ValDecl, owner: in String, externTypes: in Map[String, String]): Option[JvmType] {
  match decl.ty {
    case Some(te) -> Some(value = typeExprToJvmExtern(te, owner, externTypes))
    case None -> {
      match decl.init.kind {
        case ELiteral(lit) -> {
          match lit {
            case LInt(v, suffix, _) -> {
              match suffix {
                case I64 -> Some(value = JLong)
                case U64 -> Some(value = JLong)
                case _ -> {
                  if v >= -2147483648i64 and v <= 2147483647i64 {
                    Some(value = JInt)
                  } else {
                    Some(value = JLong)
                  }
                }
              }
            }
            case LFloat(_, fsuffix, _) -> match fsuffix { case F32 -> Some(value = JFloat); case _ -> Some(value = JDouble) }
            case LBool(_) -> Some(value = JBoolean)
            case LString(_) -> Some(value = JRef(className = "java/lang/String"))
            case LTripleString(_) -> Some(value = JRef(className = "java/lang/String"))
            case LRawString(_) -> Some(value = JRef(className = "java/lang/String"))
            case LChar(_) -> Some(value = JChar)
            case LUnit -> None
          }
        }
        case _ -> None
      }
    }
  }
}

// Register the record methods `Lyric.Mono` adds after the sigs of the
// pre-middle-end sources are collected: a generic call at a generic record's
// own type parameter is specialised into a `__spec_` method of the record
// (`memberSpecCallMono`, #8271).  Without it the call resolves through the
// `()Object` guess and fails to link.
pub func registerMonoMemberSigsJvm(
  file: in SourceFile,
  owner: in String,
  into: in Map[String, JvmFuncSig],
  externTypes: in Map[String, String],
): Unit {
  for it in file.items {
    match it.kind {
      case IRecord(decl) -> {
        val recClass = owner + "/" + decl.name
        val recTps = genericParamNames(decl.generics)
        for m in decl.members {
          match m {
            case RMFunc(fn) -> if fn.name.startsWith("__spec_") {
              registerInstanceSigErased(
                into,
                recClass,
                fn.name,
                fn.params,
                fn.ret,
                owner,
                withOwnGenericsJvm(recTps, fn.generics),
                externTypes
              )
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
}

// Register an instance method's signature under the `<class>#<method>` key used
// by `lowerMethodCall` to emit a precisely-typed `invokevirtual` for in-package
// receivers (records / protected types) instead of the `()Object` guess.
func registerInstanceSig(
  into: in Map[String, JvmFuncSig],
  className: in String,
  methodName: in String,
  params: in List[Param],
  retOpt: in Option[TypeExpr],
  owner: in String,
  externTypes: in Map[String, String],
): Unit {
  // Non-generic receiver: no type params to erase.
  registerInstanceSigErased(into, className, methodName, params, retOpt, owner, newList(), externTypes)
}

// As `registerInstanceSig`, but a param/return whose type names one of
// `typeParams` erases to `java/lang/Object` (JVM has no reified generics —
// docs/44 M-1 / Q-J001).  Used for generic record instance methods so the
// registered descriptor matches the emitted method (`lowerRecordMethod` erases
// the same params), keeping the `invokevirtual` call site precise.
func registerInstanceSigErased(
  into: in Map[String, JvmFuncSig],
  className: in String,
  methodName: in String,
  params: in List[Param],
  retOpt: in Option[TypeExpr],
  owner: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): Unit {
  val filteredParams = stripLeadingSelfParam(params)
  // Use holderAwareParamTypes so out/inout params register as the place
  // reference `Lyric$Ref$<K>` in the descriptor, matching the emitted method
  // and the call site (#1763, D183).
  // Resolves through the declaring file's own `externTypes` (#5051) — a bare
  // `noExts` here pre-resolved an extern-typed param/return/generic-arg
  // (`Option[Instant]`) to the in-package guess instead of the real class.
  val ps = holderAwareParamTypes(filteredParams, owner, true, typeParams, externTypes)
  val ret = match retOpt {
    case Some(te) -> typeExprToJvmErasedExtern(te, owner, typeParams, externTypes)
    case None -> JVoid
  }
  val paramNames: List[String] = newList()
  val paramDefs: List[Option[Expr]] = newList()
  val modes: List[ParamMode] = newList()
  var pi = 0
  while pi < filteredParams.count {
    paramNames.add(filteredParams[pi].name)
    paramDefs.add(filteredParams[pi].dflt)
    modes.add(filteredParams[pi].mode)
    pi = pi + 1
  }
  // Declared return is (or paren-wraps) bare `Self` — mirrors
  // `isSelfTypeExprJvm`'s param usage below, applied to the return slot
  // (#6431). `retOpt`/`retIsSelf` are computed from the RAW (unstripped)
  // signature, matching how `retGenericArgs`/`closureRetTy` are derived
  // above; a call site substitutes this against the receiver's own known
  // concrete class rather than the erased `ret` (which stays `Object`,
  // matching the interface slot's descriptor).
  val retIsSelf = match retOpt { case Some(te) -> isSelfTypeExprJvm(te); case None -> false }
  val key = className + "#" + methodName
  addMethodSigJvm(
    into,
    key,
    JvmFuncSig(
      owner = className,
      params = ps,
      ret = ret,
      paramNames = paramNames,
      paramDefaults = paramDefs,
      paramModes = modes,
      refElems = holderAwareRefElems(filteredParams, owner, true, typeParams, externTypes),
      isIface = false,
      retGenericArgs = eagerlyResolveGenericArgs(returnTypeGenericArgsFiltered(retOpt, typeParams), owner, externTypes),
      closureRetTy = closureRetTypeOf(retOpt, owner, typeParams, externTypes),
      recordRetClass = None,
      retIsSelf = retIsSelf,
      // A distinct type's `$value` accessor carries it so stringification
      // formats a `UInt`/`ULong` underlying value unsigned (D-progress-968).
      retIsUnsigned = match retOpt { case Some(te) -> isUnsignedTypeExpr(te); case None -> false },
      recordRetHead = newList(),
      ownTypeParams = newList(),
      declParamTypeExprs = newList(),
      declRetTypeExprRaw = None,
      declRetExternTypes = newMap(),
      // `invokevirtual`/`invokeinterface` under its own plain name —
      // never a dot-named registrant, nothing to mangle.
      jvmMethodName = methodName
    )
  )
}

// Like `registerInstanceSigErased`, but for an `impl <ExternInterface> for
// X` method: resolves params/return through `implTypeExprToJvm` (#5931) so a
// `slice[Elem]` narrows to the real array type, keeping this registration in
// lockstep with what `lowerImplMethod` actually emits for the SAME `isExternIface
// = true` case — see `implTypeExprToJvm`'s doc comment for why this must
// never apply to a plain (non-extern) Lyric interface impl. An extern
// interface is never itself generic on the Lyric side, so there is no
// `typeParams` to erase against (unlike `registerInstanceSigErased`).
func registerInstanceSigImplExtern(
  into: in Map[String, JvmFuncSig],
  className: in String,
  methodName: in String,
  params: in List[Param],
  retOpt: in Option[TypeExpr],
  owner: in String,
  externTypes: in Map[String, String],
): Unit {
  val filteredParams = stripLeadingSelfParam(params)
  val ps = implParamTypesToJvm(filteredParams, owner, externTypes)
  val ret = match retOpt { case Some(te) -> implTypeExprToJvm(te, owner, externTypes); case None -> JVoid }
  val paramNames: List[String] = newList()
  val paramDefs: List[Option[Expr]] = newList()
  val modes: List[ParamMode] = newList()
  var pi = 0
  while pi < filteredParams.count {
    paramNames.add(filteredParams[pi].name)
    paramDefs.add(filteredParams[pi].dflt)
    modes.add(filteredParams[pi].mode)
    pi = pi + 1
  }
  val noTypeParams: List[String] = newList()
  val retIsSelf = match retOpt { case Some(te) -> isSelfTypeExprJvm(te); case None -> false }
  val key = className + "#" + methodName
  addMethodSigJvm(
    into,
    key,
    JvmFuncSig(
      owner = className,
      params = ps,
      ret = ret,
      paramNames = paramNames,
      paramDefaults = paramDefs,
      paramModes = modes,
      refElems = implParamRefElems(filteredParams, owner, externTypes),
      isIface = false,
      retGenericArgs = eagerlyResolveGenericArgs(
        returnTypeGenericArgsFiltered(retOpt, noTypeParams),
        owner,
        externTypes
      ),
      closureRetTy = closureRetTypeOf(retOpt, owner, noTypeParams, externTypes),
      recordRetClass = None,
      retIsSelf = retIsSelf,
      retIsUnsigned = false,
      recordRetHead = newList(),
      ownTypeParams = newList(),
      declParamTypeExprs = newList(),
      declRetTypeExprRaw = None,
      declRetExternTypes = newMap(),
      // `invokevirtual`/`invokeinterface` under its own plain name —
      // never a dot-named registrant, nothing to mangle.
      jvmMethodName = methodName
    )
  )
}

// Register a record/protected/opaque field's DECLARED `slice[Elem]` /
// `List[Elem]` element type — or a `Map[K, V]` field's VALUE type `V`
// (#5451) — under the pseudo-key `elem:<class>#<field>` (#5444, following
// the `field:` / `enum:` / `enumcase:` funcSigs-key precedents).
// `indexedElemTypeOverride`'s `EMember` / bare-self-field arms consult it so
// an indexed element read through a FIELD receiver (`self.mws[self.idx]` —
// the lyric-web `MiddlewareChain` shape; `self.sessions[id]` — a
// `Map[String, SessionData]` field, the lyric-session shape) narrows the
// erased `Object` element back to its concrete class, exactly as the
// bare-name `varGenericArgs` path already does for parameters and locals.
// The element is resolved eagerly against the DECLARING file's own
// `owner`/`externTypes` (like `retGenericArgs`, #5050), so a cross-package
// consumer reading the field sees the real class, never its own in-package
// guess.  Only genuinely-narrowing elements are registered: the declaration's
// own generic params (erase to Object), `Object` itself, and nested
// slice/List/Map elements (`JArray` — `coerceArgTo` has no Object→array
// narrowing arm, mirroring `indexedElemTypeOverride`'s caution) are all
// skipped, so a registered entry's `ret` can be applied unconditionally at
// the read site.  Only `V` is ever recorded for a Map field — `K` is never
// consulted by an indexed VALUE read, and this registry holds a single
// `JvmFuncSig.ret`, not a `[K, V]` list.
func registerFieldElemSig(
  into: in Map[String, JvmFuncSig],
  className: in String,
  fieldName: in String,
  fty: in TypeExpr,
  owner: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
  ctorReg: in Map[String, String],
  localRecordNames: in Map[String, Bool],
): Unit {
  registerFieldRecordClass(into, className, fieldName, fty, owner, externTypes, ctorReg, localRecordNames)
  val elems: List[TypeExpr] = newList()
  match fty.kind {
    case TSlice(elem) -> elems.add(elem)
    case TArray(_, elem) -> elems.add(elem)
    case TGenericApp(head, args) -> {
      if head.segments.count == 1 and lastSegment(head) == "List" and args.count == 1 {
        match args[0] {
          case TAType(inner) -> elems.add(inner)
          case TAValue(_) -> ()
        }
      } else if head.segments.count == 1 and lastSegment(head) == "Map" and args.count == 2 {
        match args[1] {
          case TAType(v) -> elems.add(v)
          case TAValue(_) -> ()
        }
      }
    }
    case TParen(inner) -> {
      registerFieldElemSig(into, className, fieldName, inner, owner, typeParams, externTypes, ctorReg, localRecordNames)
      return
    }
    case _ -> ()
  }
  if elems.count != 1 {
    return
  }
  if typeParamIndexOf(elems[0], typeParams) >= 0 {
    return
  }
  // A generic-record element (`List[DraftRow[D]]`) erases to `Object` in
  // `typeExprToJvmErasedExtern`, but its raw class is known: resolve it the
  // way a generic-record return type is resolved (#6929), so a field read on
  // an element of this field (`for r in rs.rows { r.id }`) narrows to the
  // record instead of failing J007 on an `Object` receiver (#7378).
  val elemJvm = match typeExprToJvmErasedExtern(elems[0], owner, typeParams, externTypes) {
    case JRef(erased) -> {
      if erased == "java/lang/Object" {
        match fieldElemRecordClass(elems[0], owner, ctorReg, externTypes, localRecordNames) {
          case Some(cls) -> JRef(className = cls)
          case None -> JRef(className = erased)
        }
      } else {
        JRef(className = erased)
      }
    }
    case other -> other
  }
  val usable = match elemJvm {
    case JRef(cls) -> cls != "java/lang/Object"
    case JArray(_) -> false
    case JVoid -> false
    case _ -> true
  }
  if not usable {
    return
  }
  addFieldPseudoSig(into, "elem:" + className + "#" + fieldName, className, fieldName, elemJvm)
}

// Register a field whose declared type is a generic record (`grid:
// Grid[Customer]`) under `fieldcls:<class>#<field>` with the record's class
// (#7918).  Such a field's JVM type is the erased `Object` when the record
// is declared in another package, so a read of it narrows to this class
// (`lowerExpr`'s record-field arm, `fieldClassOf`), and a field read or
// indexed element read on the value then resolves against the record.  The
// class is resolved against the DECLARING file, like `elem:` entries.
func registerFieldRecordClass(
  into: in Map[String, JvmFuncSig],
  className: in String,
  fieldName: in String,
  fty: in TypeExpr,
  owner: in String,
  externTypes: in Map[String, String],
  ctorReg: in Map[String, String],
  localRecordNames: in Map[String, Bool],
): Unit {
  match fty.kind {
    case TGenericApp(head, _) -> {
      val last = lastSegment(head)
      if head.segments.count == 1 and (last == "List" or last == "Map" or last == "Option" or last == "Result") {
        return
      }
    }
    case _ -> return
  }
  match fieldElemRecordClass(fty, owner, ctorReg, externTypes, localRecordNames) {
    case Some(cls) -> addFieldPseudoSig(
      into,
      "fieldcls:" + className + "#" + fieldName,
      className,
      fieldName,
      JRef(className = cls)
    )
    case None -> ()
  }
}

// A field pseudo-key entry (`elem:`/`fieldcls:`), consulted only for its
// `.ret`; the first registration of a key wins.
func addFieldPseudoSig(
  into: in Map[String, JvmFuncSig],
  key: in String,
  className: in String,
  fieldName: in String,
  ret: in JvmType,
): Unit {
  if into.containsKey(key) {
    return
  }
  val noPs: List[JvmType] = newList()
  val noNames: List[String] = newList()
  val noDefs: List[Option[Expr]] = newList()
  val noModes: List[ParamMode] = newList()
  val noRga: List[TypeExpr] = newList()
  into.add(
    key,
    JvmFuncSig(
      owner = className,
      params = noPs,
      ret = ret,
      paramNames = noNames,
      paramDefaults = noDefs,
      paramModes = noModes,
      refElems = newList(),
      isIface = false,
      retGenericArgs = noRga,
      closureRetTy = None,
      recordRetClass = None,
      // A field's declared element type is never `Self`.
      retIsSelf = false,
      retIsUnsigned = false,
      recordRetHead = newList(),
      ownTypeParams = newList(),
      declParamTypeExprs = newList(),
      declRetTypeExprRaw = None,
      declRetExternTypes = newMap(),
      // A pseudo-key entry consulted only for its `.ret`/generic-arg
      // fields, never `invoke*`'d — recorded for symmetry.
      jvmMethodName = fieldName
    )
  )
}

// The raw class of a generic-record field element: the bundle-wide
// constructor registry first (covers a record declared in another file or
// package), then this file's own records (`collectFileSigs`'s single-file
// path has an empty registry).
func fieldElemRecordClass(
  te: in TypeExpr,
  owner: in String,
  ctorReg: in Map[String, String],
  externTypes: in Map[String, String],
  localRecordNames: in Map[String, Bool],
): Option[String] {
  match te.kind {
    case TGenericApp(head, _) -> {
      if head.segments.count == 1 and externTypes.containsKey(head.segments[0]) {
        return None
      }
      match recordRetClassOfBundleTe(te, owner, ctorReg, externTypes) {
        case Some(cls) -> return Some(value = cls)
        case None -> ()
      }
      if head.segments.count == 1 and localRecordNames.containsKey(head.segments[0]) {
        return Some(value = owner + "/" + head.segments[0])
      }
      None
    }
    case TParen(inner) -> fieldElemRecordClass(inner, owner, ctorReg, externTypes, localRecordNames)
    case _ -> None
  }
}

/// Point the `<class>#<method>` signatures `file`'s own record, exposed
/// record, protected type, `impl` and interface methods registered (from the
/// raw parsed file, `collectFileSigsSeeded`) at `file`'s parameter defaults:
/// the middle end rewrites a default that widens into an explicit conversion
/// (#7811), and a call omitting the argument lowers the registered default
/// (#7820).  A signature is refreshed only when it is the one registered for
/// this declaration (same owner and parameter names).
pub func refreshMethodDefaultsJvm(file: in SourceFile, registry: in Map[String, JvmFuncSig]): Unit {
  val owner = segmentsToJvmPath(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IRecord(decl) -> {
        for m in decl.members {
          match m {
            case RMFunc(fn) -> refreshOneMethodDefaultsJvm(registry, owner + "/" + decl.name, fn.name, fn.params)
            case _ -> ()
          }
        }
      }
      case IExposedRec(decl) -> {
        for m in decl.members {
          match m {
            case RMFunc(fn) -> refreshOneMethodDefaultsJvm(registry, owner + "/" + decl.name, fn.name, fn.params)
            case _ -> ()
          }
        }
      }
      case IProtected(decl) -> {
        for m in decl.members {
          match m {
            case PMEntry(ed) -> refreshOneMethodDefaultsJvm(registry, owner + "/" + decl.name, ed.name, ed.params)
            case PMFunc(fn) -> refreshOneMethodDefaultsJvm(registry, owner + "/" + decl.name, fn.name, fn.params)
            case _ -> ()
          }
        }
      }
      case IImpl(decl) -> {
        val tgtClass = typeExprToJvmClass(decl.target, owner)
        for m in decl.members {
          match m {
            case IMplFunc(fn) -> refreshOneMethodDefaultsJvm(registry, tgtClass, fn.name, fn.params)
            case IMplAssoc(_) -> ()
          }
        }
      }
      case IInterface(decl) -> {
        for m in decl.members {
          match m {
            case IMSig(sig) -> refreshOneMethodDefaultsJvm(registry, owner + "/" + decl.name, sig.name, sig.params)
            case IMFunc(fn) -> refreshOneMethodDefaultsJvm(registry, owner + "/" + decl.name, fn.name, fn.params)
            case IMAssoc(_) -> ()
          }
        }
      }
      case _ -> ()
    }
  }
}

// Register an instance or interface method's signature under `key`
// (`<class>#<method>`, which the first-registered overload keeps) and under
// `key/<parameter count>`, the key a call looks up once it knows which
// overload the type checker resolved (#7828).
func addMethodSigJvm(into: in Map[String, JvmFuncSig], key: in String, sig: in JvmFuncSig): Unit {
  if not into.containsKey(key) {
    into.add(key, sig)
  }
  val arityKey = key + "/" + toString(sig.paramNames.count)
  if not into.containsKey(arityKey) {
    into.add(arityKey, sig)
  }
}

func refreshOneMethodDefaultsJvm(
  registry: in Map[String, JvmFuncSig],
  cls: in String,
  methodName: in String,
  params: in List[Param],
): Unit {
  val real = stripLeadingSelfParam(params)
  refreshMethodSigDefaultsJvm(mapGet(registry, cls + "#" + methodName + "/" + toString(real.count)), cls, real)
  refreshMethodSigDefaultsJvm(mapGet(registry, cls + "#" + methodName), cls, real)
}

// Refresh `found`'s parameter defaults from `real` when it is the method
// they declare: same owner and the same parameter names.
func refreshMethodSigDefaultsJvm(found: in Option[JvmFuncSig], cls: in String, real: in List[Param]): Unit {
  match found {
    case Some(sig) -> {
      if sig.owner != cls or sig.paramNames.count != real.count or sig.paramDefaults.count != real.count {
        return
      }
      var i = 0
      while i < real.count {
        if sig.paramNames[i] != real[i].name {
          return
        }
        i = i + 1
      }
      var k = 0
      while k < real.count {
        sig.paramDefaults[k] = real[k].dflt
        k = k + 1
      }
    }
    case None -> ()
  }
}

// Register one interface member under `<ifaceClass>#<method>` with
// `isIface = true` (#3687).  Params and return mirror the abstract-method
// emission in the `IInterface` arm of `codegenPackageWithSigs` exactly —
// `holderAwareParamTypes(erase = true, the interface's own type params)` and
// an extern-aware return — so the registered descriptor and the emitted
// interface method stay in lockstep (#5054, #5534).
// `outer` with the type parameters `own` declares appended: the names an
// interface method's signature erases to `Object` (a method-level `[U]` as
// well as the interface's own, #7791).
func withOwnGenericNames(outer: in List[String], own: in Option[GenericParams]): List[String] {
  val acc: List[String] = newList()
  for n in outer {
    acc.add(n)
  }
  for n in genericParamNames(own) {
    acc.add(n)
  }
  acc
}

func registerIfaceSig(
  into: in Map[String, JvmFuncSig],
  ifClass: in String,
  methodName: in String,
  params: in List[Param],
  retOpt: in Option[TypeExpr],
  owner: in String,
  externTypes: in Map[String, String],
  typeParams: in List[String],
): Unit {
  // An explicit `self: in Self` receiver (the D037 spelling) is the
  // dispatch receiver, never a descriptor parameter — leaving it in made
  // every `invokeinterface` call site arity-mismatch (VerifyError
  // "Attempt to pop empty stack", #5607).  Same discipline as
  // `registerInstanceSigErased` and the MSIL `stripExplicitSelfParamMsil`.
  val realParams = stripLeadingSelfParam(params)
  val ps = holderAwareParamTypes(realParams, owner, true, typeParams, externTypes)
  val ret = match retOpt {
    case Some(te) -> typeExprToJvmErasedExtern(te, owner, typeParams, externTypes)
    case None -> JVoid
  }
  val pNames: List[String] = newList()
  val pDefs: List[Option[Expr]] = newList()
  val pModes: List[ParamMode] = newList()
  var pi = 0
  while pi < realParams.count {
    pNames.add(realParams[pi].name)
    pDefs.add(realParams[pi].dflt)
    pModes.add(realParams[pi].mode)
    pi = pi + 1
  }
  // Recorded for symmetry with `registerInstanceSigErased`, even though an
  // interface-typed receiver's call-site codegen never consults it (an
  // interface method's `Self` return stays erased — `sig.isIface = true`
  // gates the call site's checkcast substitution off, #6431).
  val retIsSelf = match retOpt { case Some(te) -> isSelfTypeExprJvm(te); case None -> false }
  val key = ifClass + "#" + methodName
  addMethodSigJvm(
    into,
    key,
    JvmFuncSig(
      owner = ifClass,
      params = ps,
      ret = ret,
      paramNames = pNames,
      paramDefaults = pDefs,
      paramModes = pModes,
      refElems = holderAwareRefElems(realParams, owner, true, typeParams, externTypes),
      isIface = true,
      // Resolved eagerly against the DECLARING file's own `owner`/`externTypes`
      // (#5050), same as `collectFileSigsSeeded`/`registerInstanceSigErased` —
      // filtered against the interface's OWN generic params first so a bare
      // `T` isn't mistaken for a resolved type (mirrors the `mapGet` guard).
      retGenericArgs = eagerlyResolveGenericArgs(returnTypeGenericArgsFiltered(retOpt, typeParams), owner, externTypes),
      closureRetTy = closureRetTypeOf(retOpt, owner, typeParams, externTypes),
      recordRetClass = None,
      retIsSelf = retIsSelf,
      // Keyed `<ifaceClass>#<method>` — interface method calls are
      // `ECall(EMember(…), …)`, same as `registerInstanceSigErased`.
      retIsUnsigned = false,
      recordRetHead = newList(),
      ownTypeParams = newList(),
      declParamTypeExprs = newList(),
      declRetTypeExprRaw = None,
      declRetExternTypes = newMap(),
      // `invokeinterface` under its own plain name — never a dot-named
      // registrant, nothing to mangle.
      jvmMethodName = methodName
    )
  )
}

// Register a wire's static factory method under the `<wireShortName>.<method>`
// key consulted by `lowerMethodCall` for `AppWire.bootstrap()` / accessor calls.
func registerStaticWireSig(
  into: in Map[String, JvmFuncSig],
  wireShortName: in String,
  wireClass: in String,
  methodName: in String,
  params: in List[JvmType],
  ret: in JvmType,
): Unit {
  val key = wireShortName + "." + methodName
  if not into.containsKey(key) {
    into.add(
      key,
      JvmFuncSig(
        owner = wireClass,
        params = params,
        ret = ret,
        paramNames = newList(),
        paramDefaults = newList(),
        paramModes = newList(),
        refElems = newList(),
        isIface = false,
        retGenericArgs = newList(),
        closureRetTy = None,
        recordRetClass = None,
        // A wire's static factory/accessor return is never `Self`.
        retIsSelf = false,
        // Keyed `<wireShortName>.<method>` — called `EMember`-form
        // (`AppWire.bootstrap()`), and `ret` here is already an erased
        // `JvmType` with no declared `TypeExpr` on hand to check.
        retIsUnsigned = false,
        recordRetHead = newList(),
        ownTypeParams = newList(),
        declParamTypeExprs = newList(),
        declRetTypeExprRaw = None,
        declRetExternTypes = newMap(),
        // Lives on `wireClass`, its OWN dedicated class — nothing to
        // mangle against (#7501).
        jvmMethodName = methodName
      )
    )
  }
}

// True when `name` is listed in a `wire` block's `expose` members.
func wireExposes(decl: in WireDecl, name: in String): Bool {
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case WMExpose(en, _) -> {
        if en == name {
          return true
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

// Collect every `union` case class's field list from `file` into `into`,
// keyed by the case class JVM name (e.g. "Pkg/Union$Case").  Mirrors the
// case-class field generation in lowerUnion so the binding-site field names
// and types agree.  See JvmCaseField.
pub func collectFileCases(file: in SourceFile, into: in Map[String, List[JvmCaseField]]): Unit {
  val noExternCfc: Map[String, String] = newMap()
  collectFileCasesExtern(file, into, noExternCfc)
}

// As `collectFileCases`, but resolving field types through the file's
// extern-type table (own declarations + imported seed) so a field typed by
// an imported extern type registers the real JVM class.
pub func collectFileCasesExtern(
  file: in SourceFile,
  into: in Map[String, List[JvmCaseField]],
  externTypes: in Map[String, String],
): Unit {
  val owner = segmentsToJvmPath(file.packageDecl.path.segments)
  // #4870: same-file generic record/union names, so a case/record field
  // typed as ANOTHER same-file generic instantiation (`Box[T]`) registers its
  // raw erased class instead of the universal `Object` erasure — see
  // `typeExprToJvmErasedExternL`'s doc comment.
  val localTypeNames = collectFileLocalGenericTypeNames(file)
  // #6393: same-file `alias X = ...` table so a function-type-aliased field
  // (`record Holder { h: Handler }`) registers its binding-site field type
  // as `Object` exactly like a literal `(Int) -> Int` field already does —
  // see `Lyric.BareFuncRef`'s module doc §2.  `f.ty`'s registered type here
  // must agree with the FIELD DESCRIPTOR `lowerRecord` actually emits, or a
  // field read (`holder.h`) recovers the wrong static type.
  val aliasTargets = BareFuncRef.collectFuncAliasTargets(file)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IUnion(decl) -> {
        // A generic union's case fields (`Some(value: T)`, `Ok(value: T)`)
        // erase their type-param payloads to `Object` so the binding-site field
        // types match the `Ljava/lang/Object;` fields the class actually emits.
        val tps = genericParamNames(decl.generics)
        var ci = 0
        while ci < decl.cases.count {
          val c = decl.cases[ci]
          val caseClass = owner + "/" + decl.name + "$" + c.name
          if not into.containsKey(caseClass) {
            val flds: List[JvmCaseField] = newList()
            var fi = 0
            while fi < c.fields.count {
              match c.fields[fi] {
                case UFNamed(name, ty, _) -> flds.add(
                  JvmCaseField(
                    name = name,
                    ty = typeExprToJvmErasedExternL(
                      BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, ty),
                      owner,
                      tps,
                      externTypes,
                      localTypeNames
                    ),
                    paramIdx = typeParamIndexOf(ty, tps),
                    argParamIdx = fieldArgParamIdx(Some(value = ty), tps),
                    declTy = Some(value = ty),
                    dflt = None,
                    // #7176: FILTERED against the union's own generic type
                    // params (`tps`), never the unfiltered form — a bare
                    // reference to the union's own type param (e.g.
                    // `Branch(items: List[T])` inside `union Tree[T]`) is not
                    // a resolved type, and feeding it through unfiltered
                    // would let `EMember`'s `scrutineeGenericArgs` field-
                    // access arm (#6957) pass a bogus `T` down to
                    // `resolveConcreteTypeExpr`'s `checkcast <pkg>/T`
                    // against a nonexistent class — see
                    // `returnTypeGenericArgsFiltered`'s own doc comment.
                    genericArgs = eagerlyResolveGenericArgs(
                      returnTypeGenericArgsFiltered(
                        Some(
                          value = BareFuncRef.resolveFuncTypeAliasOrSelf(
                            aliasTargets,
                            ty
                          )
                        ),
                        tps
                      ),
                      owner,
                      externTypes
                    )
                  )
                )
                case UFPos(ty, _) -> flds.add(
                  JvmCaseField(
                    name = "field" + toString(fi),
                    ty = typeExprToJvmErasedExternL(
                      BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, ty),
                      owner,
                      tps,
                      externTypes,
                      localTypeNames
                    ),
                    paramIdx = typeParamIndexOf(ty, tps),
                    argParamIdx = fieldArgParamIdx(Some(value = ty), tps),
                    declTy = Some(value = ty),
                    dflt = None,
                    // #7176: see the UFNamed arm's comment above.
                    genericArgs = eagerlyResolveGenericArgs(
                      returnTypeGenericArgsFiltered(
                        Some(value = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, ty)),
                        tps
                      ),
                      owner,
                      externTypes
                    )
                  )
                )
              }
              fi = fi + 1
            }
            into.add(caseClass, flds)
          }
          ci = ci + 1
        }
      }
      case IRecord(decl) -> {
        val recClass = owner + "/" + decl.name
        val tps = genericParamNames(decl.generics)
        if not into.containsKey(recClass) {
          val flds: List[JvmCaseField] = newList()
          var mi = 0
          while mi < decl.members.count {
            match decl.members[mi] {
              case RMField(f) -> flds.add(
                JvmCaseField(
                  name = f.name,
                  ty = typeExprToJvmErasedExternL(
                    BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, f.ty),
                    owner,
                    tps,
                    externTypes,
                    localTypeNames
                  ),
                  paramIdx = typeParamIndexOf(f.ty, tps),
                  argParamIdx = fieldArgParamIdx(Some(value = f.ty), tps),
                  declTy = Some(value = f.ty),
                  dflt = f.dflt,
                  // #7176: see the union arms' comment above — filtered
                  // against the record's own generic type params.
                  genericArgs = eagerlyResolveGenericArgs(
                    returnTypeGenericArgsFiltered(
                      Some(value = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, f.ty)),
                      tps
                    ),
                    owner,
                    externTypes
                  )
                )
              )
              case _ -> {
              }
            }
            mi = mi + 1
          }
          into.add(recClass, flds)
        }
      }
      // #6526: `IExposedRec` carries the identical `RecordDecl` shape as
      // `IRecord` — same field-collection.  Missing this arm left
      // `recordFieldType` returning `None` for every `exposed record`
      // field, erasing reads/writes to `java.lang.Object` and panicking
      // on compound-assignment (`emitCompoundCombineJvm`'s erased-target
      // guard).
      case IExposedRec(decl) -> {
        val recClass = owner + "/" + decl.name
        val tps = genericParamNames(decl.generics)
        if not into.containsKey(recClass) {
          val flds: List[JvmCaseField] = newList()
          var mi = 0
          while mi < decl.members.count {
            match decl.members[mi] {
              case RMField(f) -> flds.add(
                JvmCaseField(
                  name = f.name,
                  ty = typeExprToJvmErasedExternL(
                    BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, f.ty),
                    owner,
                    tps,
                    externTypes,
                    localTypeNames
                  ),
                  paramIdx = typeParamIndexOf(f.ty, tps),
                  argParamIdx = fieldArgParamIdx(Some(value = f.ty), tps),
                  declTy = Some(value = f.ty),
                  dflt = f.dflt,
                  // #7176: see the union arms' comment above — filtered
                  // against the exposed record's own generic type params.
                  genericArgs = eagerlyResolveGenericArgs(
                    returnTypeGenericArgsFiltered(
                      Some(value = BareFuncRef.resolveFuncTypeAliasOrSelf(aliasTargets, f.ty)),
                      tps
                    ),
                    owner,
                    externTypes
                  )
                )
              )
              case _ -> {
              }
            }
            mi = mi + 1
          }
          into.add(recClass, flds)
        }
      }
      case IProtected(decl) -> {
        // J3 M-3: a protected type lowers to a record-shaped class (field-args
        // ctor + instance methods), so register its data fields here too —
        // otherwise `TokenBucket(...)` construction and bare field reads inside
        // entries can't resolve the field descriptors.
        val protClass = owner + "/" + decl.name
        // A generic protected type's fields erase like a generic record's
        // (#7830): a bare type parameter is `Object` with its index recorded
        // so a read through an instantiation checkcasts to the real type.
        val protTps = genericParamNames(decl.generics)
        if not into.containsKey(protClass) {
          val flds: List[JvmCaseField] = newList()
          var mi = 0
          while mi < decl.members.count {
            match decl.members[mi] {
              case PMField(pf) -> {
                match pf {
                  case PFVar(name, ty, init, _, _, _) -> flds.add(
                    JvmCaseField(
                      name = name,
                      ty = typeExprToJvmErasedExtern(ty, owner, protTps, externTypes),
                      paramIdx = typeParamIndexOf(ty, protTps),
                      argParamIdx = fieldArgParamIdx(Some(value = ty), protTps),
                      declTy = Some(value = ty),
                      dflt = init,
                      genericArgs = eagerlyResolveGenericArgs(
                        returnTypeGenericArgsFiltered(Some(value = ty), protTps),
                        owner,
                        externTypes
                      )
                    )
                  )
                  case PFLet(name, ty, init, _, _, _) -> flds.add(
                    JvmCaseField(
                      name = name,
                      ty = typeExprToJvmErasedExtern(ty, owner, protTps, externTypes),
                      paramIdx = typeParamIndexOf(ty, protTps),
                      argParamIdx = fieldArgParamIdx(Some(value = ty), protTps),
                      declTy = Some(value = ty),
                      dflt = init,
                      genericArgs = eagerlyResolveGenericArgs(
                        returnTypeGenericArgsFiltered(Some(value = ty), protTps),
                        owner,
                        externTypes
                      )
                    )
                  )
                  case PFImmutable(f) -> flds.add(
                    JvmCaseField(
                      name = f.name,
                      ty = typeExprToJvmErasedExtern(f.ty, owner, protTps, externTypes),
                      paramIdx = typeParamIndexOf(f.ty, protTps),
                      argParamIdx = fieldArgParamIdx(Some(value = f.ty), protTps),
                      declTy = Some(value = f.ty),
                      dflt = f.dflt,
                      genericArgs = eagerlyResolveGenericArgs(
                        returnTypeGenericArgsFiltered(Some(value = f.ty), protTps),
                        owner,
                        externTypes
                      )
                    )
                  )
                }
              }
              case _ -> ()
            }
            mi = mi + 1
          }
          into.add(protClass, flds)
        }
      }
      case IOpaque(decl) -> {
        // J3 M-3: an opaque type's field-args ctor lets `Counter(value = …)`
        // construct it; register its logical fields (the `$`-mangling is applied
        // only at accessor-emit time) so construction arg-ordering resolves.
        if decl.hasBody {
          val opqClass = owner + "/" + decl.name
          if not into.containsKey(opqClass) {
            val flds: List[JvmCaseField] = newList()
            var mi = 0
            while mi < decl.members.count {
              match decl.members[mi] {
                // Resolve through extern aliases + generic erasure like record
                // fields above: an opaque field typed by an imported extern
                // alias (`CompiledRegex { handle: RxHost.Regex }`) otherwise
                // registers as a nonexistent `<pkg>/<Alias>` class, and every
                // construction site checkcasts to it — NoClassDefFoundError at
                // first call (the Std.Regex-on-JVM failure shape).
                case OMField(f) -> flds.add(
                  JvmCaseField(
                    name = f.name,
                    ty = typeExprToJvmErasedExtern(f.ty, owner, genericParamNames(decl.generics), externTypes),
                    paramIdx = -1,
                    argParamIdx = newList(),
                    declTy = None,
                    dflt = f.dflt,
                    // #7176: see the union/record arms' comment above —
                    // filtered against the opaque type's own generic type
                    // params.
                    genericArgs = eagerlyResolveGenericArgs(
                      returnTypeGenericArgsFiltered(
                        Some(value = f.ty),
                        genericParamNames(decl.generics)
                      ),
                      owner,
                      externTypes
                    )
                  )
                )
                case OMInvariant(_) -> ()
              }
              mi = mi + 1
            }
            into.add(opqClass, flds)
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// Collect every constructible nominal type (record + union case) from `file`
// into `into`, keyed by its short name.  Mirrors `collectFileCases` (which is
// keyed by JVM class name); this map drives construction-call lowering, which
// resolves a head name like `Point` / `Circle` to the class to `new`.
// Register this file's NON-GENERIC declared type names (unions, records,
// protected and opaque types) as dotted class FQNs (`YamlValue` ->
// `Std.Yaml.YamlValue`), in the same value format as the extern-type maps.
// `externSeedForFile` unions these into the seed of every IMPORTING file, so
// a descriptor written against an imported Lyric type (a record field
// `node: YamlValue` in Std.JsonHost) resolves to the declaring package's
// real class instead of the in-package guess (`Std/JsonHost/YamlValue` —
// NoClassDefFoundError at first use).  Generic declarations are skipped: a
// bare reference to one erases to Object, and seeding e.g. `Option` would
// re-type every erased generic field.
// Reserved keys recording, per package, what a specialised copy of one of its
// generics needs to resolve its bare type names in the package's own scope
// (D-progress-967): `~generic~<Name>` for each generic type it declares,
// `~import~<Pkg>` for each package it imports, `~wimport~<Pkg>` for each it
// imports whole, and `~selimport~<local>` -> `<Pkg>::<Name>` for each name it
// imports selectively (D139).  `externSeedForFile` seeds them bundle-wide as
// `<Pkg>.~generic~<Name>` / `<Pkg>.~import~<Imported>` / ... like any
// package-qualified key; no type is ever named this way, so the bare keys are
// inert.  See `originScopedExternTypes`.
func collectOriginScopeMarkers(file: in SourceFile, into: in Map[String, String]): Unit {
  val pkgDotted = dottedPathOfSegments(file.packageDecl.path.segments)
  var i = 0
  while i < file.items.count {
    val genName = match file.items[i].kind {
      case IUnion(decl) -> if genericsHaveTypeParamJvm(decl.generics) { decl.name } else { "" }
      case IRecord(decl) -> if recordIsGenericJvm(decl) { decl.name } else { "" }
      case IExposedRec(decl) -> if recordIsGenericJvm(decl) { decl.name } else { "" }
      case IInterface(decl) -> match decl.generics { case Some(_) -> decl.name; case None -> "" }
      case _ -> ""
    }
    if genName.length > 0 and not into.containsKey("~generic~" + genName) {
      into.add("~generic~" + genName, pkgDotted + "." + genName)
    }
    i = i + 1
  }
  var ii = 0
  while ii < file.imports.count {
    val imp = file.imports[ii]
    if not imp.isExtern {
      val dn = dottedPathOfSegments(imp.path.segments)
      if not into.containsKey("~import~" + dn) {
        into.add("~import~" + dn, dn)
      }
      // The selectively imported names a specialised copy of this package's
      // generics resolves bare constructors through first
      // (`originScopedExternTypes`), as `addCtorImportScope` records a
      // file's own.
      match imp.selector {
        case Some(sel) -> {
          val items: List[ImportItem] = match sel {
            case ISSingle(item) -> {
              val one: List[ImportItem] = newList()
              one.add(item)
              one
            }
            case ISGroup(group) -> group
          }
          for item in items {
            val local = match item.asAlias { case Some(a) -> a; case None -> item.name }
            if not into.containsKey("~selimport~" + local) {
              into.add("~selimport~" + local, dn + "::" + item.name)
            }
          }
        }
        case None -> match imp.asAlias {
          case Some(_) -> ()
          case None -> {
            if not into.containsKey("~wimport~" + dn) {
              into.add("~wimport~" + dn, dn)
            }
          }
        }
      }
    }
    ii = ii + 1
  }
}

// `externTypes` as seen from inside a specialised copy of another package's
// generic (its `__lyric_origin`, when that differs from `pkgName`): each bare
// type name resolves as it did where the generic was written, to the types of
// the packages it imports and, winning over those, its own (D-progress-967).
// A generic type there drops a same-named bare entry, so it erases like any
// generic type instead of naming an unrelated class.
pub func originScopedExternTypes(
  decl: in FunctionDecl, pkgName: in String, externTypes: in Map[String, String]
): Map[String, String] {
  val origin = originPkgOf(decl.annotations)
  if origin.length == 0 or origin == pkgName {
    return externTypes
  }
  // The receiver classes, method-call arities and constructor import scope
  // describe the file being generated; the specialised copy's body was
  // written elsewhere, so its spans do not refer to them and its bare
  // constructor names resolve
  // in the origin package's scope: the origin itself, the names it imports
  // selectively, then the packages it imports whole (see
  // `ctorClassFromImports`).  The method-call arities its body's calls
  // resolved to were recorded in the origin's scope under
  // `<origin>|<siteKey>` (`Lyric.Pipeline.foreignMethodCallArities`), as were
  // the callees (`foreignCalleeSites`), and are seen here under their bare
  // site keys.
  val view: Map[String, String] = newMap()
  val originArity = "~arity~" + origin + "|"
  val originRecv = "~recv~" + origin + "|"
  val originCallee = "~callee~" + origin + "|"
  for k in mapKeys(externTypes) {
    if k.startsWith(originArity) {
      match mapGet(externTypes, k) {
        case Some(v) -> view.add("~arity~" + k.substring(originArity.length), v)
        case None -> ()
      }
      continue
    }
    if k.startsWith(originRecv) {
      match mapGet(externTypes, k) {
        case Some(v) -> view.add("~recv~" + k.substring(originRecv.length), v)
        case None -> ()
      }
      continue
    }
    if k.startsWith(originCallee) {
      match mapGet(externTypes, k) {
        case Some(v) -> view.add("~callee~" + k.substring(originCallee.length), v)
        case None -> ()
      }
      continue
    }
    if k.startsWith("~recv~") or k.startsWith("~arity~") or k.startsWith("~callee~") or k.startsWith("~ctor-") {
      continue
    }
    match mapGet(externTypes, k) {
      case Some(v) -> view.add(k, v)
      case None -> ()
    }
  }
  val importPrefix = origin + ".~import~"
  val wholePrefix = origin + ".~wimport~"
  val selPrefix = origin + ".~selimport~"
  var originImports = ""
  var originSelected = ""
  val originWhole: List[String] = newList()
  for ik in mapKeys(externTypes) {
    if ik.startsWith(importPrefix) {
      overlayPackageTypesJvm(view, externTypes, ik.substring(importPrefix.length))
    } else if ik.startsWith(wholePrefix) {
      val importedDotted = ik.substring(wholePrefix.length)
      originWhole.add(importedDotted)
      val importedPath = importedDotted.replace(".", "/")
      originImports = if originImports.length == 0 { importedPath } else { originImports + "," + importedPath }
    } else if ik.startsWith(selPrefix) {
      match mapGet(externTypes, ik) {
        case Some(scopedDotted) -> {
          val sep = String.indexOfRaw(scopedDotted, "::")
          if sep > 0 {
            val pkgPath = scopedDotted.substring(0, sep).replace(".", "/")
            view.add("~ctor-import~" + ik.substring(selPrefix.length), pkgPath + scopedDotted.substring(sep))
            val entry = pkgPath + "|" + scopedDotted.substring(sep + 2)
            originSelected = if originSelected.length == 0 { entry } else { originSelected + "," + entry }
          }
        }
        case None -> ()
      }
    }
  }
  view.add("~ctor-own~", origin.replace(".", "/"))
  view.add("~ctor-pkgs~", originImports)
  view.add("~ctor-sel~", originSelected)
  view.add("~ctor-tpkgs~", transitiveImportPathsJvm(externTypes, originWhole))
  overlayPackageTypesJvm(view, externTypes, origin)
  view
}

func overlayPackageTypesJvm(view: in Map[String, String], externTypes: in Map[String, String], pkg: in String): Unit {
  val prefix = pkg + "."
  for k in mapKeys(externTypes) {
    if k.startsWith(prefix) {
      val rest = k.substring(prefix.length)
      if rest.startsWith("~generic~") {
        val gname = rest.substring(9)
        if view.containsKey(gname) {
          view.remove(gname)
        }
      } else if not rest.startsWith("~") and String.indexOfRaw(rest, ".") < 0 {
        match mapGet(externTypes, k) {
          case Some(v) -> {
            if view.containsKey(rest) {
              view.remove(rest)
            }
            view.add(rest, v)
          }
          case None -> ()
        }
      }
    }
  }
}

// A record whose only generic parameters are values (`record Vec[N: Nat]`)
// is one non-generic class: its value parameters are erased (D173).
func recordIsGenericJvm(decl: in RecordDecl): Bool {
  genericsHaveTypeParamJvm(decl.generics)
}

func genericsHaveTypeParamJvm(generics: in Option[GenericParams]): Bool {
  match generics {
    case Some(g) -> {
      for p in g.params {
        match p {
          case GPType(_, _) -> return true
          case GPValue(_, _, _) -> ()
        }
      }
      false
    }
    case None -> false
  }
}

pub func collectFileDeclaredTypeFqns(file: in SourceFile, into: in Map[String, String]): Unit {
  val pkgDotted = dottedPathOfSegments(file.packageDecl.path.segments)
  collectOriginScopeMarkers(file, into)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      // A union whose only generic parameters are values is one
      // non-generic class (#8149).
      case IUnion(decl) -> {
        if not genericsHaveTypeParamJvm(decl.generics) and not into.containsKey(decl.name) {
          into.add(decl.name, pkgDotted + "." + decl.name)
        }
      }
      case IRecord(decl) -> {
        if not recordIsGenericJvm(decl) and not into.containsKey(decl.name) {
          into.add(decl.name, pkgDotted + "." + decl.name)
        }
      }
      // #6526: `IExposedRec` carries the identical `RecordDecl` shape as
      // `IRecord` — same FQN registration.
      case IExposedRec(decl) -> {
        if not recordIsGenericJvm(decl) and not into.containsKey(decl.name) {
          into.add(decl.name, pkgDotted + "." + decl.name)
        }
      }
      case IProtected(decl) -> {
        match decl.generics {
          case None -> {
            if not into.containsKey(decl.name) {
              into.add(decl.name, pkgDotted + "." + decl.name)
            }
          }
          case Some(_) -> ()
        }
      }
      case IOpaque(decl) -> {
        if decl.hasBody and not genericsHaveTypeParamJvm(decl.generics) and not into.containsKey(decl.name) {
          into.add(decl.name, pkgDotted + "." + decl.name)
        }
        // An opaque type's fields are private, read through `$<name>()`
        // accessors; another package reads them when it specialises one of
        // this package's generic functions (D173), so it must know the class
        // is opaque.  Seeded bundle-wide as `<Pkg>.~opaque~<Name>`.
        if decl.hasBody and not into.containsKey("~opaque~" + decl.name) {
          into.add("~opaque~" + decl.name, pkgDotted + "." + decl.name)
        }
      }
      case IInterface(decl) -> {
        if not into.containsKey("~lyriciface~" + decl.name) {
          into.add("~lyriciface~" + decl.name, pkgDotted + "." + decl.name)
        }
        // Interfaces are emitted as real JVM interfaces; a consumer's
        // interface-typed binding (`bucket: StorageBucket` in a test module)
        // otherwise carries the in-package guess.
        // Keyed by the package as well, so the TIR lowering can tell that a class is an interface (D993); a generic interface is
        // one too (a parameter of type `Holder[Int]` and a call through it, which the descriptor spells `Object`, docs/70 phase 5b).
        if not into.containsKey("~ifaceK~" + pkgDotted + "." + decl.name) {
          into.add("~ifaceK~" + pkgDotted + "." + decl.name, pkgDotted + "." + decl.name)
        }
        match decl.generics {
          case None -> {
            if not into.containsKey(decl.name) {
              into.add(decl.name, pkgDotted + "." + decl.name)
            }
          }
          // A generic interface erases in every signature (a bare reference to one is `Object`),
          // so it is not seeded under its bare name; `impl Holder[Int] for X` finds its class
          // under `~iface~` (`implIfaceClassJvm`, #7791).
          case Some(_) -> {
            if not into.containsKey("~iface~" + decl.name) {
              into.add("~iface~" + decl.name, pkgDotted + "." + decl.name)
            }
          }
        }
      }
      // A distinct/range-subtype type is emitted as its own wrapper class
      // (`LPDistinctType`); without this a consumer's parameter or binding of
      // a dependency's distinct type named the in-package guess
      // (`<consumerPkg>/Cents`) and failed with NoClassDefFoundError
      // (D-progress-968).
      case IDistinctType(decl) -> {
        match decl.generics {
          case None -> {
            if not into.containsKey(decl.name) {
              into.add(decl.name, pkgDotted + "." + decl.name)
            }
          }
          case Some(_) -> ()
        }
      }
      case IEnum(decl) -> {
        // Enums are emitted as real JVM classes (`lowerEnum`); without this a
        // consumer's enum-typed parameter / binding / field descriptor named
        // the in-package guess (`<consumerPkg>/HttpMethod`), which fails
        // linking with NoClassDefFoundError at first use (#5609 item 3 —
        // the variant-value registry (`enum:` keys) was already
        // cross-package, but the TYPE name itself never resolved).
        if not into.containsKey(decl.name) {
          into.add(decl.name, pkgDotted + "." + decl.name)
        }
        // Synthetic keys (`~enumK~`, `~ifaceK~`, `~opaque~`) share this map with the type names: the `~` cannot start an identifier.
        if not into.containsKey("~enumK~" + pkgDotted + "." + decl.name) {
          into.add("~enumK~" + pkgDotted + "." + decl.name, pkgDotted + "." + decl.name)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// Collect this file's own record/exposed-record/union declaration names
// (GENERIC or not, unlike `collectFileDeclaredTypeFqns` which deliberately
// skips generics), keyed by bare short name.  Used by `typeExprToJvmErasedExternL`
// (#4870) to resolve a same-file generic-record-typed union case / record
// field (`Branch(left: Box[T], …)` inside `union Tree[T]`) to its raw erased
// class instead of the universal `Object` erasure `typeExprToJvm`'s
// `TGenericApp` arm otherwise falls back to.  Mirrors `recordRetClassOf`'s
// `localRecordNames` pre-scan (#6399) — see that function's doc comment for
// why this stays scoped to same-file declarations.
pub func collectFileLocalGenericTypeNames(file: in SourceFile): Map[String, Bool] {
  val into: Map[String, Bool] = newMap()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IRecord(decl) -> {
        if not into.containsKey(decl.name) {
          into.add(decl.name, true)
        }
      }
      case IExposedRec(decl) -> {
        if not into.containsKey(decl.name) {
          into.add(decl.name, true)
        }
      }
      case IUnion(decl) -> {
        if not into.containsKey(decl.name) {
          into.add(decl.name, true)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  into
}

func dottedPathOfSegments(segments: in List[String]): String {
  var out2 = ""
  var i = 0
  while i < segments.count {
    if i > 0 {
      out2 = out2 + "."
    }
    out2 = out2 + segments[i]
    i = i + 1
  }
  out2
}

pub func collectFileCtors(file: in SourceFile, into: in Map[String, String]): Unit {
  val owner = segmentsToJvmPath(file.packageDecl.path.segments)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IRecord(decl) -> {
        addCtorKeys(into, owner, decl.name, owner + "/" + decl.name)
      }
      // #6526: `IExposedRec` carries the identical `RecordDecl` shape as
      // `IRecord` — same ctor registration.  Missing this arm left every
      // `exposed record`'s constructor unregistered, so `Holder(value =
      // ...)` resolved to the bogus `()Object`-guess descriptor instead of
      // the real `<init>` — `NoSuchMethodError` at runtime.
      case IExposedRec(decl) -> {
        addCtorKeys(into, owner, decl.name, owner + "/" + decl.name)
      }
      case IUnion(decl) -> {
        var ci = 0
        while ci < decl.cases.count {
          val c = decl.cases[ci]
          val caseCls = owner + "/" + decl.name + "$" + c.name
          addCtorKeys(into, owner, c.name, caseCls)
          // Also register the union-name-qualified key (`<Union>$<Case>`,
          // e.g. "YamlError$InvalidDocument") so `resolveCaseClassJvm` can
          // resolve an imported union's in-package-guessed static class to
          // its REAL declaring package's case class via a single `ctors`
          // lookup instead of a linear scan over every registered case class
          // (#4802) — same first-wins semantics as the bare/scoped keys above.
          addCtorKeys(into, owner, decl.name + "$" + c.name, caseCls)
          ci = ci + 1
        }
      }
      case IProtected(decl) -> {
        // J3 M-3: protected types are constructed like records (`TokenBucket(…)`).
        addCtorKeys(into, owner, decl.name, owner + "/" + decl.name)
      }
      case IOpaque(decl) -> {
        // J3 M-3: opaque types are constructed like records (`Counter(value=…)`).
        if decl.hasBody {
          addCtorKeys(into, owner, decl.name, owner + "/" + decl.name)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// Register a constructable type under its bare name (bundle-global, first
// wins — the legacy single-package shape), a package-scoped key
// (`<owner>::<name>`), and a package-DOTTED-qualified key (`<dotted
// owner>.<name>`, e.g. "IfacePkg.Text").  `ctorClassFor` tries the scoped
// key first, so a package's OWN case wins over a same-named case another
// bundled package registered earlier (`InvalidDocument` exists in both
// `Std.Xml`'s XmlError and `Std.Yaml`'s YamlError — the bare first-wins
// entry gave Yaml's code Xml's class: NoClassDefFoundError at runtime).
// The dotted-qualified key lets a CALL SITE that spells out the declaring
// package (`IfacePkg.Text(value = ...)`, parsed as a flat multi-segment
// `EPath`) resolve to the real declaring class even when some OTHER
// bundled package registered the same bare case/record name first (#5455):
// `lowerGeneralStaticCall` looks up the full dotted path before falling
// back to the bare bundle-global entry.
func addCtorKeys(into: in Map[String, String], owner: in String, name: in String, cls: in String): Unit {
  if not into.containsKey(name) {
    into.add(name, cls)
  }
  val scopedKey = owner + "::" + name
  if not into.containsKey(scopedKey) {
    into.add(scopedKey, cls)
  }
  val dottedKey = owner.replace("/", ".") + "." + name
  if not into.containsKey(dottedKey) {
    into.add(dottedKey, cls)
  }
}

// ── Distinct/range-subtype static factories (#5956) ──────────────────────────
// JVM counterpart of `Msil.Codegen.foldRangeBound`/`mkDistinctTypeIR`: folds a
// distinct/range-subtype declaration's range clause into concrete bounds so
// the synthesised `from`/`tryFrom` factories (`Jvm.Lowering.lowerDistinctType`)
// can emit a real bounds check, and so `Jvm.Codegen.lowerMethodCall` can
// recognise a `TypeName.from(x)` / `TypeName.tryFrom(x)` call site.
record JvmRangeBoundVal {
  ok: Bool
  isFloat: Bool
  l: Long
  d: Double
}

// The folded bounds of a range-refined config field (#7229) — mirrors
// `Msil.Codegen.configFieldRange`, including the range text in the G0004
// message.
record JvmConfigFieldRange {
  hasMin: Bool
  hasMax: Bool
  upperExclusive: Bool
  minI: Long
  maxI: Long
  minF: Double
  maxF: Double
  desc: String
}

func jvmRangeBoundText(b: in JvmRangeBoundVal): String {
  if b.isFloat {
    b.d.toString()
  } else {
    b.l.toString()
  }
}

// The base type's name for a config field's G0003 message: `Int` for both
// `Int` and `Int range 1 ..= 5`.
func configFieldTypeLabelJvm(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> if path.segments.count > 0 { path.segments[path.segments.count - 1] } else { "value" }
    case TRefined(path, _) -> if path.segments.count > 0 { path.segments[path.segments.count - 1] } else { "value" }
    case _ -> "value"
  }
}

func configFieldRangeJvm(te: in TypeExpr): JvmConfigFieldRange {
  val none = JvmConfigFieldRange(
    hasMin = false,
    hasMax = false,
    upperExclusive = false,
    minI = 0i64,
    maxI = 0i64,
    minF = 0.0,
    maxF = 0.0,
    desc = ""
  )
  match te.kind {
    case TRefined(_, rb) -> {
      val zero = JvmRangeBoundVal(ok = true, isFloat = false, l = 0i64, d = 0.0)
      val (lo, hi, hasMin, hasMax, excl) = match rb {
        case RBClosed(loE, hiE) -> (
          foldRangeBoundJvm(loE),
          foldRangeBoundJvm(hiE),
          true,
          true,
          false
        )
        case RBHalfOpen(loE, hiE, _) -> (
          foldRangeBoundJvm(loE),
          foldRangeBoundJvm(hiE),
          true,
          true,
          true
        )
        case RBLowerOpen(hiE) -> (zero, foldRangeBoundJvm(hiE), false, true, false)
        case RBUpperOpen(loE) -> (foldRangeBoundJvm(loE), zero, true, false, false)
      }
      if not lo.ok or not hi.ok {
        panic("Jvm.Codegen ICE: config range bound is not a literal — the type checker (G0009) should have rejected this")
      }
      val desc = if hasMin and hasMax {
        "[" + jvmRangeBoundText(lo) + ", " + jvmRangeBoundText(hi) + (if excl { ")" } else { "]" })
      } else if hasMin {
        "(at least " + jvmRangeBoundText(lo) + ")"
      } else {
        "(at most " + jvmRangeBoundText(hi) + ")"
      }
      JvmConfigFieldRange(
        hasMin = hasMin,
        hasMax = hasMax,
        upperExclusive = excl,
        minI = lo.l,
        maxI = hi.l,
        minF = if lo.isFloat { lo.d } else { lo.l.toDouble() },
        maxF = if hi.isFloat { hi.d } else { hi.l.toDouble() },
        desc = desc
      )
    }
    case _ -> none
  }
}

func foldRangeBoundJvm(e: in Expr): JvmRangeBoundVal {
  val failVal = JvmRangeBoundVal(ok = false, isFloat = false, l = 0i64, d = 0.0)
  match e.kind {
    case ELiteral(lit) -> {
      match lit {
        case LInt(v, _, _) -> JvmRangeBoundVal(ok = true, isFloat = false, l = v, d = 0.0)
        case LFloat(v, _, _) -> JvmRangeBoundVal(ok = true, isFloat = true, l = 0i64, d = v)
        case _ -> failVal
      }
    }
    case EPrefix(op, operand) -> {
      match op {
        case PreNeg -> {
          val inner = foldRangeBoundJvm(operand)
          if inner.ok {
            JvmRangeBoundVal(ok = true, isFloat = inner.isFloat, l = 0i64 - inner.l, d = 0.0 - inner.d)
          } else {
            failVal
          }
        }
        case _ -> failVal
      }
    }
    case _ -> failVal
  }
}

// `UInt`/`ULong` have no distinct JVM primitive (`typeExprToJvm` erases both
// to `JInt`/`JLong`, #6661), so `LDistinctType.isUnsigned` can't be derived
// from the erased `JvmType` alone — it's read off the SOURCE `TypeExpr`
// before erasure, at `mkJvmDistinctTypeIR`'s call site below.
func isUnsignedNumericBaseType(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> {
      val seg = lastSegment(path)
      seg == "UInt" or seg == "ULong"
    }
    case _ -> false
  }
}

func mkJvmDistinctNoRange(wrapperClass: in String, inner: in JvmType, isUnsigned: in Bool): LDistinctType {
  LDistinctType(
    wrapperClass = wrapperClass,
    underlyingType = inner,
    hasRange = false,
    rangeIsFloat = false,
    minI = 0i64,
    maxI = 0i64,
    minF = 0.0,
    maxF = 0.0,
    upperExclusive = false,
    isUnsigned = isUnsigned
  )
}

func mkJvmDistinctRanged(
  wrapperClass: in String,
  inner: in JvmType,
  loE: in Expr,
  hiE: in Expr,
  upperExcl: in Bool,
  isUnsigned: in Bool,
): LDistinctType {
  val lo = foldRangeBoundJvm(loE)
  val hi = foldRangeBoundJvm(hiE)
  // #6661: `Float` (`JFloat`) is floating-point too — it was excluded here
  // (only `JDouble` counted), so a `Float`-backed range subtype folded its
  // bounds into the WRONG field pair (`minI`/`maxI`, always 0 for a
  // non-integer literal bound) and `Jvm.Lowering.emitJvmDistinctBoundsToFail`
  // then took the plain-int comparison branch against a 32-bit `float`
  // argument loaded via `fload` — a verifier type mismatch (unverifiable
  // bytecode), not merely a wrong bound.
  val isFloatInner = match inner { case JDouble -> true; case JFloat -> true; case _ -> false }
  if lo.ok and hi.ok {
    val loF = if lo.isFloat { lo.d } else { lo.l.toDouble() }
    val hiF = if hi.isFloat { hi.d } else { hi.l.toDouble() }
    LDistinctType(
      wrapperClass = wrapperClass,
      underlyingType = inner,
      hasRange = true,
      rangeIsFloat = isFloatInner,
      minI = lo.l,
      maxI = hi.l,
      minF = loF,
      maxF = hiF,
      upperExclusive = upperExcl,
      isUnsigned = isUnsigned
    )
  } else {
    mkJvmDistinctNoRange(wrapperClass, inner, isUnsigned)
  }
}

// Build the distinct-type IR item, folding any range clause to integer/float
// bounds for the synthesised `from`/`tryFrom` validation.  Mirrors
// `Msil.Codegen.mkDistinctTypeIR` exactly, including the `isUnsigned` field
// (same fold, same no-range fallback for an unrecognised `RangeBound`
// variant, #3116) — MSIL's `MDistinctType.isUnsigned` mirrors this one now
// that `UInt`/`ULong` have a real MSIL representation (`MInt`/`MLong`
// erasure, #6756).
pub func mkJvmDistinctTypeIR(
  wrapperClass: in String,
  inner: in JvmType,
  rangeClause: in Option[RangeBound],
  isUnsigned: in Bool,
): LDistinctType {
  match rangeClause {
    case Some(rb) -> {
      match rb {
        case RBClosed(loE, hiE) -> mkJvmDistinctRanged(wrapperClass, inner, loE, hiE, false, isUnsigned)
        case RBHalfOpen(loE, hiE, _) -> mkJvmDistinctRanged(wrapperClass, inner, loE, hiE, true, isUnsigned)
        case _ -> mkJvmDistinctNoRange(wrapperClass, inner, isUnsigned)
      }
    }
    case None -> mkJvmDistinctNoRange(wrapperClass, inner, isUnsigned)
  }
}

// Collect every module-level `val NAME [: T] = expr` binding from `file` into
// `into`, keyed by `NAME` with its JVM field type.  Drives bare-name reads of
// module-level vals (lowered to `getstatic <hostClass>.<name>`).  Only the
// simple `PBinding` form participates; destructuring module-level vals emit no
// host field and so are not registered (m-2).
pub func collectFileVals(file: in SourceFile, owner: in String, into: in Map[String, JvmType]): Unit {
  val noExtern: Map[String, String] = newMap()
  collectFileValsExtern(file, owner, into, noExtern)
}

// As `collectFileVals`, but resolving a module val's declared type through the
// file's extern-type table so `val rdr: JBufferedReader = …` carries the real
// JVM class (`java/io/BufferedReader`) instead of the in-package
// `<pkg>/JBufferedReader` guess (NoClassDefFoundError at <clinit>).
pub func collectFileValsExtern(
  file: in SourceFile,
  owner: in String,
  into: in Map[String, JvmType],
  externTypes: in Map[String, String],
): Unit {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IVal(decl) -> {
        match decl.pattern.kind {
          case PBinding(name, _) -> {
            if not into.containsKey(name) {
              val vty = match decl.ty {
                case Some(te) -> typeExprToJvmExtern(te, owner, externTypes)
                case None -> inferValType(decl.init, owner)
              }
              into.add(name, vty)
            }
          }
          case _ -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// The opaque classes of other packages of the bundle (`~opaque~` keys of
// `collectFileDeclaredTypeFqns`), whose fields a specialised copy of one of
// their generic functions reads.
func addSeededOpaqueClasses(externTypes: in Map[String, String], into: in Map[String, Bool]): Unit {
  for k in mapKeys(externTypes) {
    if String.indexOfRaw(k, "~opaque~") >= 0 {
      match mapGet(externTypes, k) {
        case Some(fqn) -> {
          val cls = fqn.replace(".", "/")
          if not into.containsKey(cls) {
            into.add(cls, true)
          }
        }
        case None -> ()
      }
    }
  }
}

// The classes of the interfaces or enums of other packages of the bundle (`~ifaceK~` / `~enumK~` keys of
// `collectFileDeclaredTypeFqns`), as the JVM class names the TIR lowering asks about (D993).
func seededKindClasses(
  externTypes: in Map[String, String], marker: in String, own: in Map[String, Bool]
): Map[String, Bool] {
  val res: Map[String, Bool] = newMap()
  for k in mapKeys(own) {
    res.add(k, true)
  }
  for k in mapKeys(externTypes) {
    if String.indexOfRaw(k, marker) == 0 {
      match mapGet(externTypes, k) {
        case Some(fqn) -> res.add(fqn.replace(".", "/"), true)
        case None -> ()
      }
    }
  }
  res
}

// Collect every `opaque type` declaration's JVM class name into `into` (value
// is always `true`).  Drives accessor-routed field reads on opaque receivers.
pub func collectFileOpaque(file: in SourceFile, owner: in String, into: in Map[String, Bool]): Unit {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IOpaque(decl) -> {
        if decl.hasBody {
          val cls = owner + "/" + decl.name
          if not into.containsKey(cls) {
            into.add(cls, true)
          }
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// Collect every `config { … }` block's field types (docs/25-config-blocks.md,
// #3228) into `into`, keyed `"<BlockName>/<fieldName>"`.  Drives qualified
// reads (`Settings.port`) resolving to `getstatic <owner>/<BlockName>.<field>`
// — see `FuncCtx.configFieldTypes`.  By the time codegen sees the file,
// `Lyric.WireExpand` has already materialised every `config … from …`
// template instantiation and hoisted every wire-embedded config instance out
// to a top-level `IConfig` item with a concrete field list (docs/58 §12), so
// this pre-pass only needs to walk `file.items` once, exactly like
// `collectFileValsExtern` — no template/`from` resolution happens here.
// Config field types are restricted to Bool/Int/Long/Float/Double/String
// (G0009), so `typeExprToJvm` (no extern-type resolution needed) is enough.
pub func collectFileConfigFieldTypes(file: in SourceFile, owner: in String, into: in Map[String, JvmType]): Unit {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IConfig(decl) -> {
        var fi = 0
        while fi < decl.fields.count {
          val f = decl.fields[fi]
          val key = decl.name + "/" + f.name
          if not into.containsKey(key) {
            into.add(key, typeExprToJvm(f.ty, owner))
          }
          fi = fi + 1
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// Derive the environment variable name for a config block field (D046,
// mirrors `Msil.Codegen.deriveConfigEnvVarName`):
// LYRIC_CONFIG_<PKG_UPPER>_<BLOCK_UPPER>_<FIELD_UPPER>
// Slashes in the JVM package path are replaced with underscores before
// uppercasing (the JVM `pkgName` is already slash-separated, e.g.
// "MyApp/Server", where MSIL's is dot-separated).
func deriveConfigEnvVarNameJvm(pkgName: in String, blockName: in String, fieldName: in String): String {
  val pkgUpper = pkgName.replace("/", "_").toUpper()
  val blockUpper = blockName.toUpper()
  val fieldUpper = fieldName.toUpper()
  "LYRIC_CONFIG_" + pkgUpper + "_" + blockUpper + "_" + fieldUpper
}

// Lower a config field's literal default expression into `insns`, pushing the
// value in `fieldTy`'s representation (no field store — the caller assembles
// the surrounding `putstatic`).  Mirrors `Msil.Codegen.emitConfigDefaultLiteralMsil`.
// Returns false for any non-literal shape; the type checker's G0010 guard
// rejects those before codegen, so a false return here is an ICE, not a
// diagnosable input.
func emitConfigDefaultLiteralJvm(fieldTy: in JvmType, lit: in Literal, neg: in Bool, insns: in List[LInsn]): Bool {
  match lit {
    case LInt(v0, _, _) -> {
      val v = if neg { 0i64 - v0 } else { v0 }
      match fieldTy {
        case JInt -> {
          insns.add(LIconst(v = v.toInt()))
          true
        }
        case JLong -> {
          insns.add(LLconst(v = v))
          true
        }
        case JFloat -> {
          insns.add(LFconst(v = v.toDouble()))
          true
        }
        case JDouble -> {
          insns.add(LDconst(v = v.toDouble()))
          true
        }
        case _ -> false
      }
    }
    case LFloat(f0, _, _) -> {
      val fv = if neg { 0.0 - f0 } else { f0 }
      match fieldTy {
        case JFloat -> {
          insns.add(LFconst(v = fv))
          true
        }
        case JDouble -> {
          insns.add(LDconst(v = fv))
          true
        }
        case _ -> false
      }
    }
    case LBool(bv) -> {
      match fieldTy {
        case JBoolean -> {
          if neg {
            false
          } else {
            insns.add(LIconst(v = if bv { 1 } else { 0 }))
            true
          }
        }
        case _ -> false
      }
    }
    case LString(sv) -> {
      match fieldTy {
        case JRef(cls) -> {
          if cls == "java/lang/String" and not neg {
            insns.add(LPushString(s = sv))
            true
          } else {
            false
          }
        }
        case _ -> false
      }
    }
    case _ -> false
  }
}

// True when the annotation list carries `@<headName>` (first path segment
// match).  Mirrors the MSIL backend's `hasAnnotationMsil`.
pub func hasAnnotationJvm(anns: in List[Annotation], headName: in String): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count > 0 and segs[0] == headName {
      return true
    }
    i = i + 1
  }
  false
}

// Best-effort static type of a module-level `val` initialiser without a
// declared annotation: literals map to their JVM type; everything else falls
// back to a `java/lang/Object` reference.  The field type only needs to be the
// JVM *kind* (the codegen coerces the init value to it); annotated vals (the
// common case) bypass this.
func inferValType(e: in Expr, owner: in String): JvmType {
  match e.kind {
    case ELiteral(lit) -> {
      match lit {
        case LInt(_, suffix, _) -> match suffix { case I64 -> JLong; case U64 -> JLong; case _ -> JInt }
        case LFloat(_, suffix, _) -> match suffix { case F32 -> JFloat; case _ -> JDouble }
        case LBool(_) -> JBoolean
        case LString(_) -> JRef(className = "java/lang/String")
        case LChar(_) -> JChar
        case _ -> JRef(className = "java/lang/Object")
      }
    }
    case _ -> JRef(className = "java/lang/Object")
  }
}

// Pre-lower every module-level `val NAME = init` (PBinding form) once, against
// the shared `<clinit>` ctx, and **overwrite** `moduleVals[NAME]` with the real
// field type the value carries (#2853).  `collectFileVals`'s `inferValType`
// guess disagrees with the emitted field in two cases — an F32 float literal
// (`D` vs `F`) and any non-literal init (`Object` vs the concrete type) — which
// made the bare-reference `getstatic <owner>.<name>:<desc>` mismatch the
// declared field and fail class load with `NoSuchFieldError`.  Lowering here,
// before any function body or the `<clinit>` itself, means the `getstatic`
// descriptor and the `LStaticVal` field are derived from the identical `field`
// type.  The lowered insns are cached so the `<clinit>` emission reuses them
// rather than lowering a second time (slot numbering stays consistent).
func prelowerModuleVals(
  file: in SourceFile,
  pkgName: in String,
  valInitCtx: in FuncCtx,
  moduleVals: in Map[String, JvmType],
  tir: in List[TirLower.TirUnitInput],
  tirEnv: in TirLower.TirLowerEnv,
  tirInits: in List[LFunc],
): List[LoweredModuleVal] {
  val lowered: List[LoweredModuleVal] = newList()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IVal(decl) -> {
        match decl.pattern.kind {
          case PBinding(name, _) -> {
            // The typed IR's initialiser first (D1395): a body it takes is never lowered from the AST, so one that calls a generic the
            // AST has no instance of (`skipAstMono`) needs no AST copy.  The class initialiser calls `__val_init_<name>`.
            val tirInit = if tir.count > 0 { TirLower.tirModuleValInit(tir[0], tirEnv, name) } else { None }
            match tirInit {
              case Some(f) -> {
                val callInsns: List[LInsn] = newList()
                callInsns.add(LInvokestatic(owner = valInitCtx.className, name = f.name, params = newList(), ret = f.ret))
                if moduleVals.containsKey(name) {
                  moduleVals.remove(name)
                }
                moduleVals.add(name, f.ret)
                tirInits.add(f)
                lowered.add(LoweredModuleVal(name = name, field = f.ret, insns = callInsns))
                i = i + 1
                continue
              }
              case None -> ()
            }
            val initInsns: List[LInsn] = newList()
            val valTy = lowerExpr(valInitCtx, initInsns, decl.init)
            // Resolve the declared type through the extern-type table so a
            // module val of extern type (`val rdr: JBufferedReader = …`)
            // carries the real JVM class, not the in-package guess
            // (NoClassDefFoundError at <clinit>).
            val fieldTy = match decl.ty {
              case Some(te) -> typeExprToJvmExtern(te, pkgName, valInitCtx.externTypes)
              case None -> valTy
            }
            coerceArgTo(initInsns, valTy, fieldTy)
            // Overwrite the `collectFileVals`/`inferValType` guess with the real
            // field type so bare reads emit the matching `getstatic` descriptor.
            if moduleVals.containsKey(name) {
              moduleVals.remove(name)
            }
            moduleVals.add(name, fieldTy)
            lowered.add(LoweredModuleVal(name = name, field = fieldTy, insns = initInsns))
          }
          case _ -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  lowered
}

// Look up the pre-lowered module val for `name` (#2853).  Returns the cached
// field type + init insns so the `<clinit>` emission reuses the single lowering.
func findLoweredModuleVal(cache: in List[LoweredModuleVal], name: in String): Option[LoweredModuleVal] {
  var i = 0
  while i < cache.count {
    if cache[i].name == name {
      return Some(value = cache[i])
    }
    i = i + 1
  }
  None
}

// Build the per-package `__lyric_await` helper (D119 S4 / D120): a `public
// static Object __lyric_await(Future f)` that returns `f.get()`, catching
// `ExecutionException` and rethrowing its cause so a caller's `try { await … }
// catch <TaskError>` observes the task's real exception rather than the
// executor's wrapper.  Lives in its own method frame, so its exception region
// begins with a clean operand stack — the reason `await` calls it via
// `invokestatic` instead of inlining the try/catch (see `lowerFutureGet`).
//
// `InterruptedException` (the other checked exception `Future.get()` declares) is
// intentionally not caught: it cannot arise on today's baseline, which never
// interrupts a joining thread — the deferred JEP 505 sibling-cancel-on-first-fault
// follow-up (D120) is what would introduce interruption, and it will add the
// handler alongside the cancel wiring (tracked in #5192).
// ─────────────────────────────────────────────────────────────────────────────
// Checked `Char` helpers (D-progress-1006).  A `Char` is a BMP scalar value,
// never a surrogate half (docs/01 §2.1), so `s[i]` and `.toChar()` carry a
// check.  Each is a lazily-emitted static helper (see `usedRuntimeHelpers`)
// rather than inline branches, so the call site stays branch-free whatever
// is already on the operand stack — the same reason `__lyricCount` is one.
// ─────────────────────────────────────────────────────────────────────────────
// Append `throw new <cls>(msg)` to `insns`.
func emitJvmThrowWithMessage(insns: in List[LInsn], cls: in String, msg: in String): Unit {
  insns.add(LNew(className = cls))
  insns.add(LDup)
  insns.add(LPushString(s = msg))
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/String"))
  insns.add(LInvokespecial(owner = cls, name = "<init>", params = ps, ret = JVoid))
  insns.add(LAthrow)
}

// `static Object[] __lyricRefArray(Object[] src, Object[] proto)`: `src` copied into an array of `proto`'s class (D1422): the boxed array a Lyric
// `slice[T]` is, as the `T[]` of an `impl` member of a host interface that returns one.
func makeRefArrayHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LAload(slot = 1))
  insns.add(LInvokevirtual(owner = "java/lang/Object", name = "getClass", params = newList(), ret = JRef(className = "java/lang/Class")))
  val cp: List[JvmType] = newList()
  cp.add(JArray(elem = JRef(className = "java/lang/Object")))
  cp.add(JInt)
  cp.add(JRef(className = "java/lang/Class"))
  insns.add(LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = cp, ret = JArray(elem = JRef(className = "java/lang/Object"))))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = JRef(className = "java/lang/Object")))
  ps.add(JArray(elem = JRef(className = "java/lang/Object")))
  LFunc(flags = 0x0009, name = "__lyricRefArray", params = ps, ret = JArray(elem = JRef(className = "java/lang/Object")), insns = insns, maxStack = 4, maxLocals = 2)
}

// `static Object[] __lyricBoxBytes(byte[] src)`: the `byte[]` a host passes to an `impl` member as the boxed `Byte`s of a Lyric `slice[Byte]` (D1433).
func makeBoxBytesHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LAnewarray(className = "java/lang/Object"))
  insns.add(LAstoreAs(slot = 1, className = "[Ljava/lang/Object;"))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = "__bb_top"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__bb_done"))
  insns.add(LAload(slot = 1))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 2))
  insns.add(LBaload)
  val vp: List[JvmType] = newList()
  vp.add(JByte)
  insns.add(LInvokestatic(owner = "java/lang/Byte", name = "valueOf", params = vp, ret = JRef(className = "java/lang/Byte")))
  insns.add(LAastore)
  insns.add(LIload(slot = 2))
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  insns.add(LIstore(slot = 2))
  insns.add(LGoto(label = "__bb_top"))
  insns.add(LLabel(name = "__bb_done"))
  insns.add(LAload(slot = 1))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = JByte))
  LFunc(flags = 0x0009, name = "__lyricBoxBytes", params = ps, ret = JArray(elem = JRef(className = "java/lang/Object")), insns = insns, maxStack = 5, maxLocals = 3)
}

// `static Object[] __lyricBoxArr_<X>(<X>[] src)`: the primitive array a host passes to an `impl` member as the boxed elements of a Lyric
// `slice[T]` (D1435; `__lyricBoxBytes` is the `byte[]` one, D1433).
pub func boxArrHelperName(elem: in JvmType): String = "__lyricBoxArr_" + jvmTypeToDescStr(elem)

func makeBoxArrHelperFunc(elem: in JvmType): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LAnewarray(className = "java/lang/Object"))
  insns.add(LAstoreAs(slot = 1, className = "[Ljava/lang/Object;"))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = "__ba_top"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__ba_done"))
  insns.add(LAload(slot = 1))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 2))
  emitArrayLoad(insns, elem)
  boxIfNeeded(insns, elem)
  insns.add(LAastore)
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = "__ba_top"))
  insns.add(LLabel(name = "__ba_done"))
  insns.add(LAload(slot = 1))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = elem))
  LFunc(
    flags = 0x0009,
    name = boxArrHelperName(elem),
    params = ps,
    ret = JArray(elem = JRef(className = "java/lang/Object")),
    insns = insns,
    maxStack = 5,
    maxLocals = 3
  )
}

// `static <X>[] __lyricUnboxArr_<X>(Object[] src)`: the boxed elements of a Lyric `slice[T]` as the primitive array a host interface method
// returns (D1435; `__lyricToByteArray` is the `byte[]` one, D1422).
pub func unboxArrHelperName(elem: in JvmType): String = "__lyricUnboxArr_" + jvmTypeToDescStr(elem)

func makeUnboxArrHelperFunc(elem: in JvmType): LFunc {
  val arrTy = JArray(elem = elem)
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  emitNewarray(insns, elem)
  insns.add(LAstoreAs(slot = 1, className = typeDescriptor(arrTy)))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = "__ua_top"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__ua_done"))
  insns.add(LAload(slot = 1))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 2))
  insns.add(LAaload)
  coerceArgTo(insns, JRef(className = "java/lang/Object"), elem)
  emitArrayStore(insns, elem)
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = "__ua_top"))
  insns.add(LLabel(name = "__ua_done"))
  insns.add(LAload(slot = 1))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = JRef(className = "java/lang/Object")))
  LFunc(
    flags = 0x0009,
    name = unboxArrHelperName(elem),
    params = ps,
    ret = arrTy,
    insns = insns,
    maxStack = 6,
    maxLocals = 3
  )
}

// `static byte[] __lyricToByteArray(Object[] src)`: the boxed `Byte`s of a Lyric `slice[Byte]` as the `byte[]` a host interface method returns (D1422).
func makeToByteArrayHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LNewarray(typeCode = 8))
  insns.add(LAstoreAs(slot = 1, className = "[B"))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = "__tb_top"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__tb_done"))
  insns.add(LAload(slot = 1))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 2))
  insns.add(LAaload)
  insns.add(LCheckcast(className = "java/lang/Byte"))
  insns.add(LInvokevirtual(owner = "java/lang/Byte", name = "byteValue", params = newList(), ret = JByte))
  insns.add(LBastore)
  insns.add(LIload(slot = 2))
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  insns.add(LIstore(slot = 2))
  insns.add(LGoto(label = "__tb_top"))
  insns.add(LLabel(name = "__tb_done"))
  insns.add(LAload(slot = 1))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = JRef(className = "java/lang/Object")))
  LFunc(flags = 0x0009, name = "__lyricToByteArray", params = ps, ret = JArray(elem = JByte), insns = insns, maxStack = 5, maxLocals = 3)
}

// `static char __lyricCharAt(String s, int i)`: `s.charAt(i)`, throwing
// `StringIndexOutOfBoundsException` — the exception an out-of-range `i`
// already raises — when the unit is a surrogate.
func makeCharAtHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 1))
  val caPs: List[JvmType] = newList()
  caPs.add(JInt)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "charAt", params = caPs, ret = JChar))
  insns.add(LIstore(slot = 2))
  insns.add(LIload(slot = 2))
  insns.add(LIconst(v = 55296))
  insns.add(LIfIcmplt(label = "__ca_ok"))
  insns.add(LIload(slot = 2))
  insns.add(LIconst(v = 57343))
  insns.add(LIfIcmpgt(label = "__ca_ok"))
  emitJvmThrowWithMessage(insns, "java/lang/StringIndexOutOfBoundsException", Lex.stringIndexSurrogateMessage())
  insns.add(LLabel(name = "__ca_ok"))
  insns.add(LIload(slot = 2))
  insns.add(LIreturn)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/String"))
  ps.add(JInt)
  LFunc(flags = 0x0009, name = "__lyricCharAt", params = ps, ret = JChar, insns = insns, maxStack = 4, maxLocals = 3)
}

// `static char __lyricToChar(long v)`: `.toChar()` from an `Int`/`Long`,
// throwing `ArithmeticException` (the JDK's checked-narrowing failure, as in
// `Math.toIntExact`) unless `v` is a BMP scalar value.
func makeToCharHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LLload(slot = 0))
  insns.add(LLconst(v = 0i64))
  insns.add(LLcmp)
  insns.add(LIflt(label = "__tc_fail"))
  insns.add(LLload(slot = 0))
  insns.add(LLconst(v = 65535i64))
  insns.add(LLcmp)
  insns.add(LIfgt(label = "__tc_fail"))
  insns.add(LLload(slot = 0))
  insns.add(LLconst(v = 55296i64))
  insns.add(LLcmp)
  insns.add(LIflt(label = "__tc_ok"))
  insns.add(LLload(slot = 0))
  insns.add(LLconst(v = 57343i64))
  insns.add(LLcmp)
  insns.add(LIfle(label = "__tc_fail"))
  insns.add(LLabel(name = "__tc_ok"))
  insns.add(LLload(slot = 0))
  insns.add(LL2i)
  insns.add(LI2c)
  insns.add(LIreturn)
  insns.add(LLabel(name = "__tc_fail"))
  emitJvmThrowWithMessage(insns, "java/lang/ArithmeticException", Lex.toCharRangeMessage())
  val ps: List[JvmType] = newList()
  ps.add(JLong)
  LFunc(flags = 0x0009, name = "__lyricToChar", params = ps, ret = JChar, insns = insns, maxStack = 4, maxLocals = 2)
}

// `static char __lyricFfiChar(char c)`: the identity on a scalar value,
// throwing `ArithmeticException` (the checked-narrowing failure, as in
// `__lyricToChar`) when a `char` returned across the auto-FFI boundary is a
// surrogate half (#8225).
func makeFfiCharHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LIload(slot = 0))
  insns.add(LIconst(v = 55296))
  insns.add(LIfIcmplt(label = "__fc_ok"))
  insns.add(LIload(slot = 0))
  insns.add(LIconst(v = 57343))
  insns.add(LIfIcmpgt(label = "__fc_ok"))
  emitJvmThrowWithMessage(insns, "java/lang/ArithmeticException", Lex.autoFfiSurrogateCharMessage())
  insns.add(LLabel(name = "__fc_ok"))
  insns.add(LIload(slot = 0))
  insns.add(LIreturn)
  val ps: List[JvmType] = newList()
  ps.add(JChar)
  LFunc(flags = 0x0009, name = "__lyricFfiChar", params = ps, ret = JChar, insns = insns, maxStack = 4, maxLocals = 1)
}

// `static long __lyricToNat(long v)`: `.toNat()` from an `Int`/`Long`,
// throwing `ArithmeticException` on a negative value (#7661).
func makeToNatHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LLload(slot = 0))
  insns.add(LLconst(v = 0i64))
  insns.add(LLcmp)
  insns.add(LIflt(label = "__tn_fail"))
  insns.add(LLload(slot = 0))
  insns.add(LLreturn)
  insns.add(LLabel(name = "__tn_fail"))
  emitJvmThrowWithMessage(insns, "java/lang/ArithmeticException", Lex.toNatRangeMessage())
  val ps: List[JvmType] = newList()
  ps.add(JLong)
  LFunc(flags = 0x0009, name = "__lyricToNat", params = ps, ret = JLong, insns = insns, maxStack = 4, maxLocals = 2)
}

// `static long __lyricToNatD(double d)`: `.toNat()` from a `Double`.  The
// value truncates toward zero, so the bound is an exclusive -1.0 (-0.5 is a
// valid 0); NaN fails the same way a too-negative value does.
func makeToNatDoubleHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LDload(slot = 0))
  insns.add(LDconst(v = 0.0 - 1.0))
  insns.add(LDcmpl)
  insns.add(LIfle(label = "__tnd_fail"))
  insns.add(LDload(slot = 0))
  insns.add(LD2l)
  insns.add(LLreturn)
  insns.add(LLabel(name = "__tnd_fail"))
  emitJvmThrowWithMessage(insns, "java/lang/ArithmeticException", Lex.toNatRangeMessage())
  val ps: List[JvmType] = newList()
  ps.add(JDouble)
  LFunc(flags = 0x0009, name = "__lyricToNatD", params = ps, ret = JLong, insns = insns, maxStack = 4, maxLocals = 2)
}

// The primitive `array[N, T]` <-> `ArrayList` conversions (#8041).  A
// numeric `array[N, T]` is a typed Java array, but a generic record's
// `array[N, T]` field is erased to `ArrayList`, so an array crossing into or
// out of such a field is converted.  Static helpers keep the conversion loop
// out of the caller's frame, whatever is on its operand stack.
pub func arrToListHelperName(elem: in JvmType): String = "__lyricArrToList_" + jvmTypeToDescStr(elem)

pub func listToArrHelperName(elem: in JvmType): String = "__lyricListToArr_" + jvmTypeToDescStr(elem)

pub func primitiveArrayHelperElems(): List[JvmType] {
  val es: List[JvmType] = newList()
  es.add(JInt)
  es.add(JLong)
  es.add(JFloat)
  es.add(JDouble)
  es.add(JBoolean)
  es.add(JByte)
  es.add(JChar)
  es.add(JShort)
  es
}

// `static ArrayList __lyricArrToList_<X>(<X>[] a)`: the elements of `a`, boxed.
func makeArrToListHelperFunc(elem: in JvmType): LFunc {
  val listCls = "java/util/ArrayList"
  val insns: List[LInsn] = newList()
  insns.add(LNew(className = listCls))
  insns.add(LDup)
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  val ctorPs: List[JvmType] = newList()
  ctorPs.add(JInt)
  insns.add(LInvokespecial(owner = listCls, name = "<init>", params = ctorPs, ret = JVoid))
  insns.add(LAstoreAs(slot = 1, className = listCls))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = "__a2l_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__a2l_end"))
  insns.add(LAload(slot = 1))
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 2))
  emitArrayLoad(insns, elem)
  boxIfNeeded(insns, elem)
  val addPs: List[JvmType] = newList()
  addPs.add(JRef(className = "java/lang/Object"))
  insns.add(LInvokevirtual(owner = listCls, name = "add", params = addPs, ret = JBoolean))
  insns.add(LPop)
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = "__a2l_loop"))
  insns.add(LLabel(name = "__a2l_end"))
  insns.add(LAload(slot = 1))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JArray(elem = elem))
  LFunc(
    flags = 0x0009,
    name = arrToListHelperName(elem),
    params = ps,
    ret = JRef(className = listCls),
    insns = insns,
    maxStack = 5,
    maxLocals = 3
  )
}

// `static <X>[] __lyricListToArr_<X>(ArrayList l)`: the elements of `l`, unboxed.
func makeListToArrHelperFunc(elem: in JvmType): LFunc {
  val listCls = "java/util/ArrayList"
  val arrTy = JArray(elem = elem)
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  val sizePs: List[JvmType] = newList()
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = sizePs, ret = JInt))
  emitNewarray(insns, elem)
  insns.add(LAstoreAs(slot = 1, className = typeDescriptor(arrTy)))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = "__l2a_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 1))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__l2a_end"))
  insns.add(LAload(slot = 1))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LIload(slot = 2))
  val getPs: List[JvmType] = newList()
  getPs.add(JInt)
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = JRef(className = "java/lang/Object")))
  coerceArgTo(insns, JRef(className = "java/lang/Object"), elem)
  emitArrayStore(insns, elem)
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = "__l2a_loop"))
  insns.add(LLabel(name = "__l2a_end"))
  insns.add(LAload(slot = 1))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = listCls))
  LFunc(
    flags = 0x0009,
    name = listToArrHelperName(elem),
    params = ps,
    ret = arrTy,
    insns = insns,
    maxStack = 6,
    maxLocals = 3
  )
}

// `static boolean __lyricKeyEqD(double a, double b)`: D172's structural
// equality on a `Double` leaf — `a == b`, or both `NaN`.
func makeKeyEqDoubleHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LDload(slot = 0))
  insns.add(LDload(slot = 2))
  insns.add(LDcmpl)
  insns.add(LIfne(label = "__ked_ne"))
  insns.add(LIconst(v = 1))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__ked_ne"))
  insns.add(LDload(slot = 0))
  insns.add(LDload(slot = 0))
  insns.add(LDcmpl)
  insns.add(LIfeq(label = "__ked_f"))
  insns.add(LDload(slot = 2))
  insns.add(LDload(slot = 2))
  insns.add(LDcmpl)
  insns.add(LIfeq(label = "__ked_f"))
  insns.add(LIconst(v = 1))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__ked_f"))
  insns.add(LIconst(v = 0))
  insns.add(LIreturn)
  val ps: List[JvmType] = newList()
  ps.add(JDouble)
  ps.add(JDouble)
  LFunc(
    flags = 0x0009,
    name = keyEqDoubleHelperName(),
    params = ps,
    ret = JBoolean,
    insns = insns,
    maxStack = 4,
    maxLocals = 4
  )
}

// `static boolean __lyricKeyEqF(float a, float b)`: as `__lyricKeyEqD`.
func makeKeyEqFloatHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LFload(slot = 0))
  insns.add(LFload(slot = 1))
  insns.add(LFcmpl)
  insns.add(LIfne(label = "__kef_ne"))
  insns.add(LIconst(v = 1))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__kef_ne"))
  insns.add(LFload(slot = 0))
  insns.add(LFload(slot = 0))
  insns.add(LFcmpl)
  insns.add(LIfeq(label = "__kef_f"))
  insns.add(LFload(slot = 1))
  insns.add(LFload(slot = 1))
  insns.add(LFcmpl)
  insns.add(LIfeq(label = "__kef_f"))
  insns.add(LIconst(v = 1))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__kef_f"))
  insns.add(LIconst(v = 0))
  insns.add(LIreturn)
  val ps: List[JvmType] = newList()
  ps.add(JFloat)
  ps.add(JFloat)
  LFunc(
    flags = 0x0009,
    name = keyEqFloatHelperName(),
    params = ps,
    ret = JBoolean,
    insns = insns,
    maxStack = 4,
    maxLocals = 2
  )
}

// The primitive arrays `__lyricKeyEq`/`__lyricKeyHash` hand to
// `java.util.Arrays`: every typed array but `float[]`/`double[]`, whose
// elements follow D172's `NaN` and zero rule instead.
func keyEqArraysElems(): List[JvmType] {
  val es: List[JvmType] = newList()
  es.add(JInt)
  es.add(JLong)
  es.add(JBoolean)
  es.add(JByte)
  es.add(JChar)
  es.add(JShort)
  es
}

// `static boolean __lyricKeyEq(Object a, Object b)`: D172's structural
// equality on two values whose static type is a reference.  A boxed
// `Double`/`Float` follows `__lyricKeyEqD`/`__lyricKeyEqF` (`Double.equals`
// would hold `0.0` and `-0.0` unequal); a `double[]`/`float[]` or an
// `ArrayList` (an `array[N, T]` of another element type, or a `List`) is
// compared element by element under the same rules; another typed array
// through `Arrays.equals`; anything else through its own `equals`, which for
// a record or union is its structural override.
func makeKeyEqHelperFunc(owner: in String): LFunc {
  val objT = JRef(className = "java/lang/Object")
  val listCls = "java/util/ArrayList"
  val insns: List[LInsn] = newList()
  val objPs: List[JvmType] = newList()
  objPs.add(objT)
  objPs.add(objT)
  val noPs: List[JvmType] = newList()
  val getPs: List[JvmType] = newList()
  getPs.add(JInt)
  // Slot 2 (the loop index) is an `int` on every path, so every frame agrees.
  // Slots 3-7 serve the `HashSet`/`HashMap` arm and are declared here for the
  // same reason: key snapshots of `a` and `b`, the scan index, and the current
  // key of `a` and its match in `b`.
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LAconstNull)
  insns.add(LAstoreAs(slot = 3, className = listCls))
  insns.add(LAconstNull)
  insns.add(LAstoreAs(slot = 4, className = listCls))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 5))
  insns.add(LAconstNull)
  insns.add(LAstoreAs(slot = 6, className = "java/lang/Object"))
  insns.add(LAconstNull)
  insns.add(LAstoreAs(slot = 7, className = "java/lang/Object"))
  insns.add(LAload(slot = 0))
  insns.add(LAload(slot = 1))
  insns.add(LIfAcmpne(label = "__ke_ne"))
  insns.add(LIconst(v = 1))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__ke_ne"))
  insns.add(LAload(slot = 0))
  insns.add(LIfnull(label = "__ke_f"))
  insns.add(LAload(slot = 1))
  insns.add(LIfnull(label = "__ke_f"))
  // Boxed scalars.
  emitKeyEqBoxed(insns, owner, "java/lang/Double", "doubleValue", JDouble, keyEqDoubleHelperName(), "__ke_flt")
  insns.add(LLabel(name = "__ke_flt"))
  emitKeyEqBoxed(insns, owner, "java/lang/Float", "floatValue", JFloat, keyEqFloatHelperName(), "__ke_darr")
  // `double[]` / `float[]`, element by element.
  insns.add(LLabel(name = "__ke_darr"))
  emitKeyEqFloatArray(insns, owner, JDouble, keyEqDoubleHelperName(), "__ke_d", "__ke_farr")
  insns.add(LLabel(name = "__ke_farr"))
  emitKeyEqFloatArray(insns, owner, JFloat, keyEqFloatHelperName(), "__ke_fl", "__ke_list")
  // `ArrayList`, element by element through this helper.
  insns.add(LLabel(name = "__ke_list"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = listCls))
  insns.add(LIfeq(label = "__ke_set"))
  insns.add(LAload(slot = 1))
  insns.add(LInstanceof(className = listCls))
  insns.add(LIfeq(label = "__ke_f"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = listCls))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpne(label = "__ke_f"))
  insns.add(LLabel(name = "__ke_list_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpge(label = "__ke_t"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LIload(slot = 2))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = listCls))
  insns.add(LIload(slot = 2))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LInvokestatic(owner = owner, name = keyEqHelperName(), params = objPs, ret = JBoolean))
  insns.add(LIfeq(label = "__ke_f"))
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = "__ke_list_loop"))
  // `HashSet` / `HashMap`: sizes, then each member (key) of `a` against `b`.
  insns.add(LLabel(name = "__ke_set"))
  emitKeyEqHashed(insns, owner, "java/util/HashSet", false, "__ke_map")
  insns.add(LLabel(name = "__ke_map"))
  emitKeyEqHashed(insns, owner, "java/util/HashMap", true, "__ke_prim0")
  // Other typed arrays through `Arrays.equals`.
  val elems = keyEqArraysElems()
  var k = 0
  while k < elems.count {
    val arrTy = JArray(elem = elems[k])
    val arrDesc = typeDescriptor(arrTy)
    insns.add(LLabel(name = "__ke_prim" + toString(k)))
    insns.add(LAload(slot = 0))
    insns.add(LInstanceof(className = arrDesc))
    insns.add(LIfeq(label = "__ke_prim" + toString(k + 1)))
    insns.add(LAload(slot = 1))
    insns.add(LInstanceof(className = arrDesc))
    insns.add(LIfeq(label = "__ke_f"))
    insns.add(LAload(slot = 0))
    insns.add(LCheckcast(className = arrDesc))
    insns.add(LAload(slot = 1))
    insns.add(LCheckcast(className = arrDesc))
    val aPs: List[JvmType] = newList()
    aPs.add(arrTy)
    aPs.add(arrTy)
    insns.add(LInvokestatic(owner = "java/util/Arrays", name = "equals", params = aPs, ret = JBoolean))
    insns.add(LIreturn)
    k = k + 1
  }
  insns.add(LLabel(name = "__ke_prim" + toString(elems.count)))
  insns.add(LAload(slot = 0))
  insns.add(LAload(slot = 1))
  val eqPs: List[JvmType] = newList()
  eqPs.add(objT)
  insns.add(LInvokevirtual(owner = "java/lang/Object", name = "equals", params = eqPs, ret = JBoolean))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__ke_t"))
  insns.add(LIconst(v = 1))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__ke_f"))
  insns.add(LIconst(v = 0))
  insns.add(LIreturn)
  LFunc(
    flags = 0x0009,
    name = keyEqHelperName(),
    params = objPs,
    ret = JBoolean,
    insns = insns,
    maxStack = 6,
    maxLocals = 8
  )
}

// When `a` (slot 0) is a `cls` (`HashSet`, or `HashMap` when `isMap`), compare
// it with `b` (slot 1) under D172 and return; otherwise go to `next`.  Equal
// sizes, then every member (key) of `a` must have a match in `b`: the host
// lookup first, and when it misses a linear scan through `__lyricKeyEq`, since
// the host lookup holds `0.0` and `-0.0` apart.  A map's values at the matched
// keys are then compared through `__lyricKeyEq`.  Uses slots 2-7.
func emitKeyEqHashed(insns: in List[LInsn], owner: in String, cls: in String, isMap: in Bool, next: in String): Unit {
  val objT = JRef(className = "java/lang/Object")
  val listCls = "java/util/ArrayList"
  val tag = if isMap { "__ke_hm" } else { "__ke_hs" }
  val noPs: List[JvmType] = newList()
  val getPs: List[JvmType] = newList()
  getPs.add(JInt)
  val objPs: List[JvmType] = newList()
  objPs.add(objT)
  val eqPs: List[JvmType] = newList()
  eqPs.add(objT)
  eqPs.add(objT)
  val collPs: List[JvmType] = newList()
  collPs.add(JRef(className = "java/util/Collection"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = cls))
  insns.add(LIfeq(label = next))
  insns.add(LAload(slot = 1))
  insns.add(LInstanceof(className = cls))
  insns.add(LIfeq(label = "__ke_f"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = cls))
  insns.add(LInvokevirtual(owner = cls, name = "size", params = noPs, ret = JInt))
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = cls))
  insns.add(LInvokevirtual(owner = cls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpne(label = "__ke_f"))
  // Snapshot each side's members (keys) into slots 3 and 4.
  var side = 0
  while side < 2 {
    insns.add(LNew(className = listCls))
    insns.add(LDup)
    insns.add(LAload(slot = side))
    insns.add(LCheckcast(className = cls))
    if isMap {
      insns.add(LInvokevirtual(owner = cls, name = "keySet", params = noPs, ret = JRef(className = "java/util/Set")))
    }
    insns.add(LInvokespecial(owner = listCls, name = "<init>", params = collPs, ret = JVoid))
    insns.add(LAstoreAs(slot = 3 + side, className = listCls))
    side = side + 1
  }
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LLabel(name = tag + "_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 3))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpge(label = "__ke_t"))
  insns.add(LAload(slot = 3))
  insns.add(LIload(slot = 2))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LAstoreAs(slot = 6, className = "java/lang/Object"))
  insns.add(LAload(slot = 6))
  insns.add(LAstoreAs(slot = 7, className = "java/lang/Object"))
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = cls))
  insns.add(LAload(slot = 6))
  insns.add(
    LInvokevirtual(owner = cls, name = if isMap { "containsKey" } else { "contains" }, params = objPs, ret = JBoolean)
  )
  insns.add(LIfne(label = tag + "_found"))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 5))
  insns.add(LLabel(name = tag + "_scan"))
  insns.add(LIload(slot = 5))
  insns.add(LAload(slot = 4))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpge(label = "__ke_f"))
  insns.add(LAload(slot = 6))
  insns.add(LAload(slot = 4))
  insns.add(LIload(slot = 5))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LInvokestatic(owner = owner, name = keyEqHelperName(), params = eqPs, ret = JBoolean))
  insns.add(LIfne(label = tag + "_hit"))
  insns.add(LIinc(slot = 5, delta = 1))
  insns.add(LGoto(label = tag + "_scan"))
  insns.add(LLabel(name = tag + "_hit"))
  insns.add(LAload(slot = 4))
  insns.add(LIload(slot = 5))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LAstoreAs(slot = 7, className = "java/lang/Object"))
  // A scan hit that `a` itself holds was already claimed by that member, so
  // two members of `a` (`0.0` and `-0.0`) cannot share one match.
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = cls))
  insns.add(LAload(slot = 7))
  insns.add(
    LInvokevirtual(owner = cls, name = if isMap { "containsKey" } else { "contains" }, params = objPs, ret = JBoolean)
  )
  insns.add(LIfne(label = "__ke_f"))
  insns.add(LLabel(name = tag + "_found"))
  if isMap {
    insns.add(LAload(slot = 0))
    insns.add(LCheckcast(className = cls))
    insns.add(LAload(slot = 6))
    insns.add(LInvokevirtual(owner = cls, name = "get", params = objPs, ret = objT))
    insns.add(LAload(slot = 1))
    insns.add(LCheckcast(className = cls))
    insns.add(LAload(slot = 7))
    insns.add(LInvokevirtual(owner = cls, name = "get", params = objPs, ret = objT))
    insns.add(LInvokestatic(owner = owner, name = keyEqHelperName(), params = eqPs, ret = JBoolean))
    insns.add(LIfeq(label = "__ke_f"))
  }
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = tag + "_loop"))
}

// When `a` (slot 0) is a `boxCls`, return the scalar helper's verdict on it
// and `b` (slot 1), or false when `b` is not one; otherwise go to `next`.
func emitKeyEqBoxed(
  insns: in List[LInsn],
  owner: in String,
  boxCls: in String,
  unboxName: in String,
  prim: in JvmType,
  helper: in String,
  next: in String,
): Unit {
  val noPs: List[JvmType] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = boxCls))
  insns.add(LIfeq(label = next))
  insns.add(LAload(slot = 1))
  insns.add(LInstanceof(className = boxCls))
  insns.add(LIfeq(label = "__ke_f"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = boxCls))
  insns.add(LInvokevirtual(owner = boxCls, name = unboxName, params = noPs, ret = prim))
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = boxCls))
  insns.add(LInvokevirtual(owner = boxCls, name = unboxName, params = noPs, ret = prim))
  val ps: List[JvmType] = newList()
  ps.add(prim)
  ps.add(prim)
  insns.add(LInvokestatic(owner = owner, name = helper, params = ps, ret = JBoolean))
  insns.add(LIreturn)
}

// When `a` (slot 0) is a `<prim>[]`, compare it with `b` (slot 1) element by
// element through `helper`, using slot 2 as the index; otherwise go to `next`.
func emitKeyEqFloatArray(
  insns: in List[LInsn],
  owner: in String,
  prim: in JvmType,
  helper: in String,
  tag: in String,
  next: in String,
): Unit {
  val arrDesc = typeDescriptor(JArray(elem = prim))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = arrDesc))
  insns.add(LIfeq(label = next))
  insns.add(LAload(slot = 1))
  insns.add(LInstanceof(className = arrDesc))
  insns.add(LIfeq(label = "__ke_f"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LArraylength)
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LArraylength)
  insns.add(LIfIcmpne(label = "__ke_f"))
  insns.add(LLabel(name = tag + "_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__ke_t"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LIload(slot = 2))
  emitArrayLoad(insns, prim)
  insns.add(LAload(slot = 1))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LIload(slot = 2))
  emitArrayLoad(insns, prim)
  val ps: List[JvmType] = newList()
  ps.add(prim)
  ps.add(prim)
  insns.add(LInvokestatic(owner = owner, name = helper, params = ps, ret = JBoolean))
  insns.add(LIfeq(label = "__ke_f"))
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = tag + "_loop"))
}

// `static int __lyricKeyHash(Object a)`: a hash consistent with
// `__lyricKeyEq`.  Null hashes to 0; a boxed or arrayed `Double`/`Float` adds
// `0.0` before `Double.hashCode`/`Float.hashCode`, so both zeros and every
// `NaN` hash alike; an `ArrayList` folds `h*31 + hash(e)` over its elements;
// another typed array goes through `Arrays.hashCode`; anything else through
// its own `hashCode`.
func makeKeyHashHelperFunc(owner: in String): LFunc {
  val objT = JRef(className = "java/lang/Object")
  val listCls = "java/util/ArrayList"
  val insns: List[LInsn] = newList()
  val noPs: List[JvmType] = newList()
  val objPs: List[JvmType] = newList()
  objPs.add(objT)
  val getPs: List[JvmType] = newList()
  getPs.add(JInt)
  // Slot 1 (the hash) and slot 2 (the index) are `int` on every path.
  insns.add(LIconst(v = 1))
  insns.add(LIstore(slot = 1))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  // Slots 3 and 4 serve the `HashSet`/`HashMap` arm and are declared here so
  // every frame agrees: the member snapshot and the current member.
  insns.add(LAconstNull)
  insns.add(LAstoreAs(slot = 3, className = listCls))
  insns.add(LAconstNull)
  insns.add(LAstoreAs(slot = 4, className = "java/lang/Object"))
  insns.add(LAload(slot = 0))
  insns.add(LIfnonnull(label = "__kh_dbl"))
  insns.add(LIconst(v = 0))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__kh_dbl"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "java/lang/Double"))
  insns.add(LIfeq(label = "__kh_flt"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "java/lang/Double"))
  insns.add(LInvokevirtual(owner = "java/lang/Double", name = "doubleValue", params = noPs, ret = JDouble))
  emitKeyHashOfTop(insns, JDouble, owner)
  insns.add(LIreturn)
  insns.add(LLabel(name = "__kh_flt"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "java/lang/Float"))
  insns.add(LIfeq(label = "__kh_darr"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "java/lang/Float"))
  insns.add(LInvokevirtual(owner = "java/lang/Float", name = "floatValue", params = noPs, ret = JFloat))
  emitKeyHashOfTop(insns, JFloat, owner)
  insns.add(LIreturn)
  insns.add(LLabel(name = "__kh_darr"))
  emitKeyHashFloatArray(insns, owner, JDouble, "__kh_d", "__kh_farr")
  insns.add(LLabel(name = "__kh_farr"))
  emitKeyHashFloatArray(insns, owner, JFloat, "__kh_fl", "__kh_list")
  insns.add(LLabel(name = "__kh_list"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = listCls))
  insns.add(LIfeq(label = "__kh_set"))
  insns.add(LLabel(name = "__kh_list_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpge(label = "__kh_done"))
  insns.add(LIconst(v = 31))
  insns.add(LIload(slot = 1))
  insns.add(LImul)
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LIload(slot = 2))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LInvokestatic(owner = owner, name = keyHashHelperName(), params = objPs, ret = JInt))
  insns.add(LIadd)
  insns.add(LIstore(slot = 1))
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = "__kh_list_loop"))
  insns.add(LLabel(name = "__kh_set"))
  emitKeyHashHashed(insns, owner, "java/util/HashSet", false, "__kh_map")
  insns.add(LLabel(name = "__kh_map"))
  emitKeyHashHashed(insns, owner, "java/util/HashMap", true, "__kh_prim0")
  val elems = keyEqArraysElems()
  var k = 0
  while k < elems.count {
    val arrTy = JArray(elem = elems[k])
    val arrDesc = typeDescriptor(arrTy)
    insns.add(LLabel(name = "__kh_prim" + toString(k)))
    insns.add(LAload(slot = 0))
    insns.add(LInstanceof(className = arrDesc))
    insns.add(LIfeq(label = "__kh_prim" + toString(k + 1)))
    insns.add(LAload(slot = 0))
    insns.add(LCheckcast(className = arrDesc))
    val aPs: List[JvmType] = newList()
    aPs.add(arrTy)
    insns.add(LInvokestatic(owner = "java/util/Arrays", name = "hashCode", params = aPs, ret = JInt))
    insns.add(LIreturn)
    k = k + 1
  }
  insns.add(LLabel(name = "__kh_prim" + toString(elems.count)))
  insns.add(LAload(slot = 0))
  insns.add(LInvokevirtual(owner = "java/lang/Object", name = "hashCode", params = noPs, ret = JInt))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__kh_done"))
  insns.add(LIload(slot = 1))
  insns.add(LIreturn)
  LFunc(
    flags = 0x0009,
    name = keyHashHelperName(),
    params = objPs,
    ret = JInt,
    insns = insns,
    maxStack = 6,
    maxLocals = 5
  )
}

// When `a` (slot 0) is a `cls` (`HashSet`, or `HashMap` when `isMap`), return
// the sum over its members of `__lyricKeyHash(member)` (a map member also
// xors in `__lyricKeyHash` of its value), so the hash does not depend on
// iteration order and agrees with `__lyricKeyEq`'s treatment of `0.0` and
// `-0.0`; otherwise go to `next`.  Uses slots 1-4.
func emitKeyHashHashed(insns: in List[LInsn], owner: in String, cls: in String, isMap: in Bool, next: in String): Unit {
  val objT = JRef(className = "java/lang/Object")
  val listCls = "java/util/ArrayList"
  val tag = if isMap { "__kh_hm" } else { "__kh_hs" }
  val noPs: List[JvmType] = newList()
  val getPs: List[JvmType] = newList()
  getPs.add(JInt)
  val objPs: List[JvmType] = newList()
  objPs.add(objT)
  val collPs: List[JvmType] = newList()
  collPs.add(JRef(className = "java/util/Collection"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = cls))
  insns.add(LIfeq(label = next))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 1))
  insns.add(LIconst(v = 0))
  insns.add(LIstore(slot = 2))
  insns.add(LNew(className = listCls))
  insns.add(LDup)
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = cls))
  if isMap {
    insns.add(LInvokevirtual(owner = cls, name = "keySet", params = noPs, ret = JRef(className = "java/util/Set")))
  }
  insns.add(LInvokespecial(owner = listCls, name = "<init>", params = collPs, ret = JVoid))
  insns.add(LAstoreAs(slot = 3, className = listCls))
  insns.add(LLabel(name = tag + "_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 3))
  insns.add(LInvokevirtual(owner = listCls, name = "size", params = noPs, ret = JInt))
  insns.add(LIfIcmpge(label = "__kh_done"))
  insns.add(LAload(slot = 3))
  insns.add(LIload(slot = 2))
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = objT))
  insns.add(LAstoreAs(slot = 4, className = "java/lang/Object"))
  insns.add(LIload(slot = 1))
  insns.add(LAload(slot = 4))
  insns.add(LInvokestatic(owner = owner, name = keyHashHelperName(), params = objPs, ret = JInt))
  if isMap {
    insns.add(LAload(slot = 0))
    insns.add(LCheckcast(className = cls))
    insns.add(LAload(slot = 4))
    insns.add(LInvokevirtual(owner = cls, name = "get", params = objPs, ret = objT))
    insns.add(LInvokestatic(owner = owner, name = keyHashHelperName(), params = objPs, ret = JInt))
    insns.add(LIxor)
  }
  insns.add(LIadd)
  insns.add(LIstore(slot = 1))
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = tag + "_loop"))
}

// When `a` (slot 0) is a `<prim>[]`, fold its elements' hashes into slot 1
// and return it; otherwise go to `next`.
func emitKeyHashFloatArray(
  insns: in List[LInsn], owner: in String, prim: in JvmType, tag: in String, next: in String
): Unit {
  val arrDesc = typeDescriptor(JArray(elem = prim))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = arrDesc))
  insns.add(LIfeq(label = next))
  insns.add(LLabel(name = tag + "_loop"))
  insns.add(LIload(slot = 2))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LArraylength)
  insns.add(LIfIcmpge(label = "__kh_done"))
  insns.add(LIconst(v = 31))
  insns.add(LIload(slot = 1))
  insns.add(LImul)
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = arrDesc))
  insns.add(LIload(slot = 2))
  emitArrayLoad(insns, prim)
  emitKeyHashOfTop(insns, prim, owner)
  insns.add(LIadd)
  insns.add(LIstore(slot = 1))
  insns.add(LIinc(slot = 2, delta = 1))
  insns.add(LGoto(label = tag + "_loop"))
}

/// Record that this package's functions class needs the structural-equality
/// helpers (D172): a record compared field by field or a union case calls
/// them from its `equals`/`hashCode`.
func markKeyEqHelpers(used: in List[String]): Unit {
  if not runtimeHelperUsed(used, keyEqHelperName()) {
    used.add(keyEqHelperName())
  }
}

pub func erasedIndexGetHelperName(): String = "__lyricErasedIndexGet"

pub func erasedToSliceHelperName(): String = "__lyricErasedToSlice"

// `static Object[] __lyricErasedToSlice(Object v)`: a slice from a value
// whose static type is erased (#8147).  A slice is an `Object[]`; a bracket
// literal built where nothing expected a slice of it (a tuple element) is an
// `ArrayList`, copied out with `toArray()`.  The copy does not alias the
// list, which is sound because a slice read out of an immutable tuple is
// never written back through.  Anything else fails the final `checkcast`
// loudly.
func makeErasedToSliceHelperFunc(): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "java/util/ArrayList"))
  insns.add(LIfeq(label = "__ets_arr"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "java/util/ArrayList"))
  val noPs: List[JvmType] = newList()
  insns.add(
    LInvokevirtual(
      owner = "java/util/ArrayList",
      name = "toArray",
      params = noPs,
      ret = JArray(elem = JRef(className = "java/lang/Object"))
    )
  )
  insns.add(LAreturn)
  insns.add(LLabel(name = "__ets_arr"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "[Ljava/lang/Object;"))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/Object"))
  LFunc(
    flags = 0x0009,
    name = erasedToSliceHelperName(),
    params = ps,
    ret = JArray(elem = JRef(className = "java/lang/Object")),
    insns = insns,
    maxStack = 2,
    maxLocals = 1
  )
}

pub func erasedIndexSetHelperName(): String = "__lyricErasedIndexSet"

// `static Object __lyricErasedIndexGet(Object r, int i)`: `r[i]` for a receiver
// whose static type is erased (#8041), dispatching on its runtime class: an
// `ArrayList` (a `List`, or a non-numeric `array[N, T]`), a slice's
// `Object[]`, or a numeric `array[N, T]`'s typed Java array, whose element
// is boxed.  Any other class fails the final `checkcast` loudly.
func makeErasedIndexGetHelperFunc(): LFunc {
  val listCls = "java/util/ArrayList"
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "[Ljava/lang/Object;"))
  insns.add(LIfeq(label = "__eig_prim0"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "[Ljava/lang/Object;"))
  insns.add(LIload(slot = 1))
  insns.add(LAaload)
  insns.add(LAreturn)
  val elems = primitiveArrayHelperElems()
  var k = 0
  while k < elems.count {
    val arrDesc = typeDescriptor(JArray(elem = elems[k]))
    insns.add(LLabel(name = "__eig_prim" + toString(k)))
    insns.add(LAload(slot = 0))
    insns.add(LInstanceof(className = arrDesc))
    insns.add(LIfeq(label = "__eig_prim" + toString(k + 1)))
    insns.add(LAload(slot = 0))
    insns.add(LCheckcast(className = arrDesc))
    insns.add(LIload(slot = 1))
    emitArrayLoad(insns, elems[k])
    boxIfNeeded(insns, elems[k])
    insns.add(LAreturn)
    k = k + 1
  }
  insns.add(LLabel(name = "__eig_prim" + toString(elems.count)))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LIload(slot = 1))
  val getPs: List[JvmType] = newList()
  getPs.add(JInt)
  insns.add(LInvokevirtual(owner = listCls, name = "get", params = getPs, ret = JRef(className = "java/lang/Object")))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/Object"))
  ps.add(JInt)
  LFunc(
    flags = 0x0009,
    name = erasedIndexGetHelperName(),
    params = ps,
    ret = JRef(className = "java/lang/Object"),
    insns = insns,
    maxStack = 4,
    maxLocals = 2
  )
}

// `static void __lyricErasedIndexSet(Object r, int i, Object v)`: the store
// counterpart of `__lyricErasedIndexGet`.  A numeric element is unboxed
// through `java.lang.Number`, so a value boxed at a narrower width than the
// array's element (an `Int` literal written into a `Long` array) stores its
// numeric value.
func makeErasedIndexSetHelperFunc(): LFunc {
  val listCls = "java/util/ArrayList"
  val insns: List[LInsn] = newList()
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "[Ljava/lang/Object;"))
  insns.add(LIfeq(label = "__eis_prim0"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "[Ljava/lang/Object;"))
  insns.add(LIload(slot = 1))
  insns.add(LAload(slot = 2))
  insns.add(LAastore)
  insns.add(LReturn)
  val elems = primitiveArrayHelperElems()
  var k = 0
  while k < elems.count {
    val arrDesc = typeDescriptor(JArray(elem = elems[k]))
    insns.add(LLabel(name = "__eis_prim" + toString(k)))
    insns.add(LAload(slot = 0))
    insns.add(LInstanceof(className = arrDesc))
    insns.add(LIfeq(label = "__eis_prim" + toString(k + 1)))
    insns.add(LAload(slot = 0))
    insns.add(LCheckcast(className = arrDesc))
    insns.add(LIload(slot = 1))
    insns.add(LAload(slot = 2))
    emitUnboxErasedElement(insns, elems[k])
    emitArrayStore(insns, elems[k])
    insns.add(LReturn)
    k = k + 1
  }
  insns.add(LLabel(name = "__eis_prim" + toString(elems.count)))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = listCls))
  insns.add(LIload(slot = 1))
  insns.add(LAload(slot = 2))
  emitListSet(insns)
  insns.add(LReturn)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/Object"))
  ps.add(JInt)
  ps.add(JRef(className = "java/lang/Object"))
  LFunc(
    flags = 0x0009,
    name = erasedIndexSetHelperName(),
    params = ps,
    ret = JVoid,
    insns = insns,
    maxStack = 5,
    maxLocals = 3
  )
}

// Unbox the `Object` on the stack to the primitive array element `elem`.
func emitUnboxErasedElement(insns: in List[LInsn], elem: in JvmType): Unit {
  val noPs: List[JvmType] = newList()
  match elem {
    case JBoolean -> coerceArgTo(insns, JRef(className = "java/lang/Object"), JBoolean)
    case JChar -> coerceArgTo(insns, JRef(className = "java/lang/Object"), JChar)
    case JLong -> {
      insns.add(LCheckcast(className = "java/lang/Number"))
      insns.add(LInvokevirtual(owner = "java/lang/Number", name = "longValue", params = noPs, ret = JLong))
    }
    case JFloat -> {
      insns.add(LCheckcast(className = "java/lang/Number"))
      insns.add(LInvokevirtual(owner = "java/lang/Number", name = "floatValue", params = noPs, ret = JFloat))
    }
    case JDouble -> {
      insns.add(LCheckcast(className = "java/lang/Number"))
      insns.add(LInvokevirtual(owner = "java/lang/Number", name = "doubleValue", params = noPs, ret = JDouble))
    }
    case _ -> {
      insns.add(LCheckcast(className = "java/lang/Number"))
      insns.add(LInvokevirtual(owner = "java/lang/Number", name = "intValue", params = noPs, ret = JInt))
    }
  }
}

// `static String __lyricErasedToString(Object o)`: stringify a value whose
// static type is erased to `Object` (a generic payload, a lambda parameter
// typed by a type argument).  A boxed `java.lang.Byte` is always a Lyric
// `Byte`, which is unsigned: render its 0..255 value, not `Byte.toString()`'s
// signed one (#7852).  Anything else goes through `String.valueOf(Object)`
// (`Object.toString()`, or "null" for a null reference, as
// `PrintStream.println(Object)` renders it).
func makeErasedToStringHelperFunc(): LFunc {
  val strTy = JRef(className = "java/lang/String")
  val insns: List[LInsn] = newList()
  // Lyric has no null: a null in an erased slot is the `Unit` value (D271).
  insns.add(LAload(slot = 0))
  insns.add(LIfnonnull(label = "__ets_nn"))
  insns.add(LPushString(s = "()"))
  insns.add(LAreturn)
  insns.add(LLabel(name = "__ets_nn"))
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "java/lang/Byte"))
  insns.add(LIfeq(label = "__ets_obj"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "java/lang/Byte"))
  insns.add(LInvokevirtual(owner = "java/lang/Byte", name = "byteValue", params = newList(), ret = JByte))
  insns.add(LIconst(v = 255))
  insns.add(LIand)
  val ips: List[JvmType] = newList()
  ips.add(JInt)
  insns.add(LInvokestatic(owner = "java/lang/Integer", name = "toString", params = ips, ret = strTy))
  insns.add(LAreturn)
  insns.add(LLabel(name = "__ets_obj"))
  insns.add(LAload(slot = 0))
  val ops: List[JvmType] = newList()
  ops.add(JRef(className = "java/lang/Object"))
  insns.add(LInvokestatic(owner = "java/lang/String", name = "valueOf", params = ops, ret = strTy))
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/Object"))
  LFunc(
    flags = 0x0009,
    name = "__lyricErasedToString",
    params = ps,
    ret = strTy,
    insns = insns,
    maxStack = 2,
    maxLocals = 1
  )
}

// `static char __lyricToCharD(double d)`: `.toChar()` from a `Double` —
// truncate toward zero, then the `__lyricToChar` check.  The range test runs
// on the double first so NaN and values beyond `long` fail rather than
// saturating into range.
func makeToCharDoubleHelperFunc(pkgName: in String): LFunc {
  val insns: List[LInsn] = newList()
  insns.add(LDload(slot = 0))
  insns.add(LDconst(v = 0.0 - 1.0))
  insns.add(LDcmpl)
  insns.add(LIfle(label = "__tcd_fail"))
  insns.add(LDload(slot = 0))
  insns.add(LDconst(v = 65536.0))
  insns.add(LDcmpg)
  insns.add(LIfge(label = "__tcd_fail"))
  insns.add(LDload(slot = 0))
  insns.add(LD2l)
  val lps: List[JvmType] = newList()
  lps.add(JLong)
  insns.add(LInvokestatic(owner = pkgName, name = "__lyricToChar", params = lps, ret = JChar))
  insns.add(LIreturn)
  insns.add(LLabel(name = "__tcd_fail"))
  emitJvmThrowWithMessage(insns, "java/lang/ArithmeticException", Lex.toCharRangeMessage())
  val ps: List[JvmType] = newList()
  ps.add(JDouble)
  LFunc(flags = 0x0009, name = "__lyricToCharD", params = ps, ret = JChar, insns = insns, maxStack = 4, maxLocals = 2)
}

// `static String __lyricDStr(double)` and `__lyricFStr(float)`: the text of a `Double` or `Float` as .NET renders it
// (`String.valueOf` and the normalisation of #4688), as a method the TIR lowering calls where the AST lowering emits the
// sequence inline.
func makeFloatingStringHelperFunc(
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  aliasTargets: in Map[String, TypeExpr],
  isFloat: in Bool,
): LFunc {
  val strTy = JRef(className = "java/lang/String")
  val vTy = if isFloat { JFloat } else { JDouble }
  val ctx = makeFuncCtx(
    pkgName,
    pkgName,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    strTy,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    aliasTargets
  )
  allocSlot(ctx, "__fs_v", vTy)
  val insns: List[LInsn] = newList()
  emitLoad(insns, 0, vTy)
  val voPs: List[JvmType] = newList()
  voPs.add(vTy)
  insns.add(LInvokestatic(owner = "java/lang/String", name = "valueOf", params = voPs, ret = strTy))
  if isFloat {
    emitNormalizeFloatString(ctx, insns)
  } else {
    emitNormalizeDoubleString(ctx, insns)
  }
  insns.add(LAreturn)
  val ps: List[JvmType] = newList()
  ps.add(vTy)
  LFunc(
    flags = 0x0009,
    name = if isFloat { "__lyricFStr" } else { "__lyricDStr" },
    params = ps,
    ret = strTy,
    insns = insns,
    maxStack = 32,
    maxLocals = ctx.slotTicker.count
  )
}

// The `Double` and `Float` text helpers (D985), each only when a lowered function called it.  A function of their own: the
// package function that calls this is too large for the stage-0 emitter to add to without an invalid stack (ilverify).
func addFloatingStringHelpers(
  fns: in List[LFunc],
  pkgName: in String,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  externTypes: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  moduleVals: in Map[String, JvmType],
  configFieldTypes: in Map[String, JvmType],
  opaqueTypes: in Map[String, Bool],
  closureAcc: in List[LClosure],
  usedRuntimeHelpers: in List[String],
  importsStdString: in Bool,
  aliasTargets: in Map[String, TypeExpr],
): Unit {
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricDStr") {
    fns.add(
      makeFloatingStringHelperFunc(
        pkgName,
        funcSigs,
        caseFields,
        ctors,
        externTypes,
        autoFfi,
        moduleVals,
        configFieldTypes,
        opaqueTypes,
        closureAcc,
        usedRuntimeHelpers,
        importsStdString,
        aliasTargets,
        false
      )
    )
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricFStr") {
    fns.add(
      makeFloatingStringHelperFunc(
        pkgName,
        funcSigs,
        caseFields,
        ctors,
        externTypes,
        autoFfi,
        moduleVals,
        configFieldTypes,
        opaqueTypes,
        closureAcc,
        usedRuntimeHelpers,
        importsStdString,
        aliasTargets,
        true
      )
    )
  }
}

func makeAwaitHelperFunc(): LFunc {
  val objTy = JRef(className = "java/lang/Object")
  val insns: List[LInsn] = newList()
  // A value that is not a `Future` (a degenerate or already-resolved result
  // reaching an `await` through an erased `Object` slot) is returned as is.
  insns.add(LAload(slot = 0))
  insns.add(LInstanceof(className = "java/util/concurrent/Future"))
  insns.add(LIfeq(label = "aw_plain"))
  insns.add(LLabel(name = "aw_start"))
  insns.add(LAload(slot = 0))
  insns.add(LCheckcast(className = "java/util/concurrent/Future"))
  insns.add(
    LInvokeinterface(owner = "java/util/concurrent/Future", name = "get", params = newList(), ret = objTy, argCount = 1)
  )
  insns.add(LAreturn)
  insns.add(LLabel(name = "aw_end"))
  // Handler: the caught `ExecutionException` is on the stack; rethrow its cause.
  insns.add(LLabel(name = "aw_handler"))
  insns.add(
    LInvokevirtual(
      owner = "java/lang/Throwable",
      name = "getCause",
      params = newList(),
      ret = JRef(className = "java/lang/Throwable")
    )
  )
  insns.add(LAthrow)
  insns.add(LLabel(name = "aw_plain"))
  insns.add(LAload(slot = 0))
  insns.add(LAreturn)
  insns.add(
    LTryCatch(
      startLabel = "aw_start",
      endLabel = "aw_end",
      handlerLabel = "aw_handler",
      catchClass = "java/util/concurrent/ExecutionException"
    )
  )
  val ps: List[JvmType] = newList()
  ps.add(objTy)
  LFunc(flags = 0x0009, name = awaitHelperName(), params = ps, ret = objTy, insns = insns, maxStack = 0, maxLocals = 1)
}

// ─────────────────────────────────────────────────────────────────────────────
// §8b. Lambda-interface emission gate (#6113).
// ─────────────────────────────────────────────────────────────────────────────
// True when `ty` is, or (recursively) contains, a function type (`(A) -> B`).
// Syntax-only (no type-check info needed): used to decide, ahead of codegen,
// whether a package needs to emit its own `Lyric$Lambda` interface even when
// it lowers no lambda LITERAL of its own. A function whose parameter is
// itself a function type (e.g. `Std.Core.countWhere(xs, pred: (Int) ->
// Bool)`) still emits a `checkcast`/`invokeinterface` against the package's
// OWN `Lyric$Lambda` the moment that parameter is called (`lowerLambdaInvoke`
// in `04_calls.l`) — even though the closure literal that eventually flows in
// was created in a DIFFERENT (calling) package. The previous gate
// (`closureAcc.count > 0`, populated only when THIS package's own code
// lowers a lambda literal) missed every stdlib-style higher-order function
// that merely calls a caller-supplied predicate, so the interface class was
// never written to the JAR and the first call threw
// `NoClassDefFoundError: <Pkg>/Lyric$Lambda` at runtime — confirmed via
// `Std.Core.countWhere` (#6113): `core.l` declares zero lambda literals of
// its own, so `closureAcc` for that package's codegen pass was always empty.
func typeExprMentionsFunctionType(ty: in TypeExpr): Bool {
  match ty.kind {
    case TFunction(_, _) -> true
    case TGenericApp(_, args) -> {
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(inner) -> {
            if typeExprMentionsFunctionType(inner) {
              return true
            }
          }
          case TAValue(_) -> ()
        }
        i = i + 1
      }
      false
    }
    case TArray(_, element) -> typeExprMentionsFunctionType(element)
    case TSlice(element) -> typeExprMentionsFunctionType(element)
    case TTuple(types) -> {
      var i = 0
      while i < types.count {
        if typeExprMentionsFunctionType(types[i]) {
          return true
        }
        i = i + 1
      }
      false
    }
    case TNullable(inner) -> typeExprMentionsFunctionType(inner)
    case TParen(inner) -> typeExprMentionsFunctionType(inner)
    case _ -> false
  }
}

func paramsOrRetMentionFunctionType(params: in List[Param], ret: in Option[TypeExpr]): Bool {
  var i = 0
  while i < params.count {
    if typeExprMentionsFunctionType(params[i].ty) {
      return true
    }
    i = i + 1
  }
  match ret {
    case Some(t) -> typeExprMentionsFunctionType(t)
    case None -> false
  }
}

func recordDeclNeedsLambdaIface(decl: in RecordDecl): Bool {
  var mi = 0
  while mi < decl.members.count {
    match decl.members[mi] {
      case RMField(f) -> {
        if typeExprMentionsFunctionType(f.ty) {
          return true
        }
      }
      case RMFunc(fn) -> {
        if paramsOrRetMentionFunctionType(fn.params, fn.ret) {
          return true
        }
      }
      case RMInvariant(_) -> ()
    }
    mi = mi + 1
  }
  false
}

func configFieldsNeedLambdaIface(fields: in List[ConfigField]): Bool {
  var i = 0
  while i < fields.count {
    if typeExprMentionsFunctionType(fields[i].ty) {
      return true
    }
    i = i + 1
  }
  false
}

// True when any function signature this package declares mentions a
// function type. A conservative (syntax-only) over-approximation: it does
// not verify the parameter is actually ever CALLED, only that it COULD be —
// so a package with an unused function-typed field emits one harmless,
// never-instantiated interface class rather than risk missing a real one.
//
// The `match item.kind` below is deliberately EXHAUSTIVE against every
// `ItemKind` case in `parser_ast.l` — no catch-all `case _`. Each excluded
// case carries a one-line justification so a future new `ItemKind` variant
// fails to compile here (forcing a conscious decision) rather than silently
// falling through a wildcard, which is exactly how #6349 and #6350 (missed
// `IUnion`, then missed `IImpl`/`IProtected`) slipped through twice.
func fileNeedsLambdaIface(file: in SourceFile): Bool {
  // A function-type alias makes any annotation a potential lambda carrier
  // WITHOUT literally mentioning a TFunction — the per-arm scans below see
  // only the unresolved TRef, so an alias-typed field/param would get an
  // iface-referencing descriptor with no iface emitted (#6406).
  // Over-approximate: any file declaring a function-type alias gets the
  // iface (an unused alias costs one small unused interface class).
  if BareFuncRef.hasFuncAliasTargets(file) {
    return true
  }
  var i = 0
  while i < file.items.count {
    val item = file.items[i]
    match item.kind {
      case IConst(decl) -> {
        if typeExprMentionsFunctionType(decl.ty) {
          return true
        }
      }
      case IVal(decl) -> {
        match decl.ty {
          case Some(ty) -> {
            if typeExprMentionsFunctionType(ty) {
              return true
            }
          }
          case None -> ()
        }
      }
      case IFunc(decl) -> {
        if paramsOrRetMentionFunctionType(decl.params, decl.ret) {
          return true
        }
      }
      // A type alias only renames an existing type — it declares no new
      // field or parameter of its own for this scan to see. Whatever USES
      // the alias is a different item, already covered by its own arm.
      case ITypeAlias(_) -> ()
      // Same reasoning as ITypeAlias: a distinct-type wrapper renames one
      // existing type without declaring a field or parameter.
      case IDistinctType(_) -> ()
      case IRecord(decl) -> {
        if recordDeclNeedsLambdaIface(decl) {
          return true
        }
      }
      // `IExposedRec` carries the identical `RecordDecl` shape as `IRecord`
      // (docs glossary: an exposed record is the flat, host-visible twin of
      // an opaque type) — same scan.
      case IExposedRec(decl) -> {
        if recordDeclNeedsLambdaIface(decl) {
          return true
        }
      }
      // #6349: a union case payload field can itself carry a function type
      // (e.g. `case OnClick(cb: (Int) -> Bool)`). A package that only ever
      // INVOKES such a payload-extracted closure — no lambda literal, no
      // function-typed func/record-field/interface-method signature
      // anywhere else in the file — still lowers that call to
      // `invokeinterface <Pkg>/Lyric$Lambda.invoke`, reproducing the exact
      // #6113 NoClassDefFoundError via the union-payload shape instead of
      // the higher-order-function shape.
      case IUnion(decl) -> {
        var ci = 0
        while ci < decl.cases.count {
          val uc = decl.cases[ci]
          var fi = 0
          while fi < uc.fields.count {
            val fieldTy = match uc.fields[fi] { case UFNamed(_, ty, _) -> ty; case UFPos(ty, _) -> ty }
            if typeExprMentionsFunctionType(fieldTy) {
              return true
            }
            fi = fi + 1
          }
          ci = ci + 1
        }
      }
      // Enum cases (`EnumCase`) are bare tags with no associated `TypeExpr`
      // at all — unlike union cases, which carry payload fields (see the
      // `IUnion` arm above). Nothing to scan.
      case IEnum(_) -> ()
      case IOpaque(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case OMField(field) -> {
              if typeExprMentionsFunctionType(field.ty) {
                return true
              }
            }
            case OMInvariant(_) -> ()
          }
          mi = mi + 1
        }
      }
      // #6350: a `ProtectedTypeDecl` member can carry a function type via a
      // field (`PMField` — `var`/`let`/immutable), an entry method
      // (`PMEntry`), or a plain method (`PMFunc`) — mirroring the
      // `IRecord`/`IInterface` arms.
      case IProtected(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case PMField(field) -> {
              val fieldTy = match field {
                case PFVar(_, ty, _, _, _, _) -> ty
                case PFLet(_, ty, _, _, _, _) -> ty
                case PFImmutable(fd) -> fd.ty
              }
              if typeExprMentionsFunctionType(fieldTy) {
                return true
              }
            }
            case PMEntry(entryDecl) -> {
              if paramsOrRetMentionFunctionType(entryDecl.params, entryDecl.ret) {
                return true
              }
            }
            case PMFunc(fn) -> {
              if paramsOrRetMentionFunctionType(fn.params, fn.ret) {
                return true
              }
            }
            case PMInvariant(_) -> ()
          }
          mi = mi + 1
        }
      }
      case IInterface(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMSig(sig) -> {
              if paramsOrRetMentionFunctionType(sig.params, sig.ret) {
                return true
              }
            }
            case IMFunc(fn) -> {
              if paramsOrRetMentionFunctionType(fn.params, fn.ret) {
                return true
              }
            }
            case _ -> ()
          }
          mi = mi + 1
        }
      }
      // #6350: an `impl <Iface> for Type { ... }` block's own `IMplFunc`
      // members are the ONLY source of a method's signature when `<Iface>`
      // is an external/CLR interface (docs/51) — there is no corresponding
      // `IInterface` item in the same file for the `IInterface` arm above
      // to catch.
      case IImpl(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> {
              if paramsOrRetMentionFunctionType(fn.params, fn.ret) {
                return true
              }
            }
            case IMplAssoc(_) -> ()
          }
          mi = mi + 1
        }
      }
      // Wire declarations (docs/58) are expanded away by `Lyric.WireExpand`
      // before codegen runs, so an `IWire` item should not normally survive
      // to this scan — but the check is cheap and defensive in case an
      // unexpanded one ever reaches it (e.g. a future bridge path that
      // skips wire expansion).
      case IWire(decl) -> {
        if paramsOrRetMentionFunctionType(decl.params, None) {
          return true
        }
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case WMProvided(_, ty, _) -> {
              if typeExprMentionsFunctionType(ty) {
                return true
              }
            }
            case WMSingleton(_, ty, _, _) -> {
              if typeExprMentionsFunctionType(ty) {
                return true
              }
            }
            case WMScoped(_, _, ty, _, _) -> {
              if typeExprMentionsFunctionType(ty) {
                return true
              }
            }
            case WMBind(iface, _, _) -> {
              if typeExprMentionsFunctionType(iface) {
                return true
              }
            }
            case WMLocal(_, tyOpt, _, _) -> {
              match tyOpt {
                case Some(ty) -> {
                  if typeExprMentionsFunctionType(ty) {
                    return true
                  }
                }
                case None -> ()
              }
            }
            case WMContributes(iface, _, _, _, _, _, _) -> {
              if typeExprMentionsFunctionType(iface) {
                return true
              }
            }
            case WMConfigInst(cfgDecl, _) -> {
              if configFieldsNeedLambdaIface(cfgDecl.fields) {
                return true
              }
            }
            case _ -> ()
          }
          mi = mi + 1
        }
      }
      // `{ name, span }` only — nothing to scan.
      case IScopeKind(_) -> ()
      // Extern/FFI-boundary declarations describe the host (.NET/JVM) ABI;
      // any function-typed parameter there is resolved through the
      // auto-FFI / `@externTarget` bridge, never lowered to `invokeinterface
      // <Pkg>/Lyric$Lambda` — a wholly separate call-lowering path.
      case IExtern(_) -> ()
      case IExternType(_) -> ()
      // `extern func ... = "symbol"` is a native-target C-ABI declaration
      // (docs/N4 / D-N-007); its parameters describe the C calling
      // convention, not the JVM `Lyric$Lambda` closure ABI.
      case IExternFunc(_) -> ()
      // Test bodies declare no params of their own; any function value used
      // inside one is either a literal (caught by `closureAcc` when the
      // body is lowered) or flows in through an already-scanned typed
      // declaration elsewhere in the file.
      case ITest(_) -> ()
      case IProperty(decl) -> {
        var bi = 0
        while bi < decl.forAll.count {
          if typeExprMentionsFunctionType(decl.forAll[bi].ty) {
            return true
          }
          bi = bi + 1
        }
      }
      case IFixture(decl) -> {
        match decl.ty {
          case Some(ty) -> {
            if typeExprMentionsFunctionType(ty) {
              return true
            }
          }
          case None -> ()
        }
      }
      case IConfig(decl) -> {
        if configFieldsNeedLambdaIface(decl.fields) {
          return true
        }
      }
      case IAspect(decl) -> {
        if configFieldsNeedLambdaIface(decl.config) {
          return true
        }
        match decl.around {
          case Some(around) -> {
            match around.argsRow {
              case Some(rowFields) -> {
                var ri = 0
                while ri < rowFields.count {
                  if typeExprMentionsFunctionType(rowFields[ri].ty) {
                    return true
                  }
                  ri = ri + 1
                }
              }
              case None -> ()
            }
          }
          case None -> ()
        }
      }
      // Parse-error placeholder — no payload.
      case IError -> ()
    }
    i = i + 1
  }
  false
}

// Backward-compatible single-package entry: the registry carries only this
// file's own functions (enough to resolve intra-package calls — including
// void-returning ones the legacy guess mis-resolved).
pub func codegenPackage(file: in SourceFile, externSeed: in Map[String, String]): LPackage {
  val sigs: Map[String, JvmFuncSig] = newMap()
  collectFileSigs(file, sigs)
  val cases: Map[String, List[JvmCaseField]] = newMap()
  collectFileCases(file, cases)
  val ctors: Map[String, String] = newMap()
  collectFileCtors(file, ctors)
  val autoFfi = buildAutoFfiCtx()
  // #6596: single-file entry point, so its "whole build" is just this file —
  // see `Lyric.ModeChecker.computeFieldLockSafetyForBuild`'s doc comment.
  val singleFileForAudit: List[SourceFile] = newList()
  singleFileForAudit.add(file)
  val unsafeFieldLockNames: Map[String, Bool] = newMap()
  computeFieldLockSafetyForBuild(singleFileForAudit, unsafeFieldLockNames)
  codegenPackageWithSigsSeeded(file, sigs, cases, ctors, autoFfi, externSeed, unsafeFieldLockNames)
}

// Codegen a package against a pre-built call registry `funcSigs` spanning the
// whole compilation (this file's funcs plus every imported / stdlib package's).
// The multi-package bridge builds one global registry from all files and hands
// the same map to each package, so cross-package calls resolve owner + descriptor.
pub func codegenPackageWithSigs(
  file: in SourceFile,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  unsafeFieldLockNames: in Map[String, Bool],
): LPackage {
  val emptySeed: Map[String, String] = newMap()
  codegenPackageWithSigsSeeded(file, funcSigs, caseFields, ctors, autoFfi, emptySeed, unsafeFieldLockNames)
}

// As `codegenPackageWithSigs`, but resolving extern-type aliases against the
// file's own declarations UNION `externSeed` (imported packages' extern
// types; own declarations win) — see `collectFileSigsSeeded`.
pub func codegenPackageWithSigsSeeded(
  file: in SourceFile,
  funcSigs: in Map[String, JvmFuncSig],
  caseFields: in Map[String, List[JvmCaseField]],
  ctors: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  externSeed: in Map[String, String],
  // #6596: see `lowerRecord`'s matching parameter doc comment.  Defaults to
  // an empty map at every existing caller below except the ones this fix
  // updates to pass a real, whole-build-computed set.
  unsafeFieldLockNames: in Map[String, Bool],
  // docs/70 phase 4b (D930): the package's built TIR, empty unless `--via-tir` asked for it.
  tir: in List[TirLower.TirUnitInput] = newList(),
): LPackage {
  val pkgName = segmentsToJvmPath(file.packageDecl.path.segments)
  val funcsClass = pkgName
  indexByRefCallees(funcSigs)

  // #6124: whether THIS FILE has `import Std.String` in scope — see
  // `FuncCtx.importsStdString`.  Computed once per file and threaded through
  // every function/method/wire-binding lowered below.
  val importsStdString = fileImportsStdString(file)

  // Collect extern-type declarations: alias → Java FQN.
  val externTypes = ownAwareExternTypes(file, externSeed)

  // #4870: same-file generic record/union names, threaded into `lowerRecord`/
  // `lowerUnion` below so a case/record field typed as ANOTHER same-file
  // generic instantiation (`Box[T]`) is emitted with its raw erased class —
  // see `typeExprToJvmErasedExternL`'s doc comment.
  val localTypeNames = collectFileLocalGenericTypeNames(file)

  // #6393: same-file `alias X = ...` table, threaded through every function /
  // module-val FuncCtx below (mirrors `externTypes`'s own threading a few
  // lines up) — see `Lyric.BareFuncRef`'s module doc §2. #6413 audit: kept
  // for the stdlib-bundled-file gap — see `collectFileSigsSeeded`'s
  // matching comment above and D-progress-752.
  val aliasTargets = BareFuncRef.collectFuncAliasTargets(file)

  // m-2: collect the module-level `val NAME` declarations up front (name → JVM
  // type) so a bare reference to one resolves to `getstatic <hostClass>.<name>`
  // in every function of this package.
  val moduleVals: Map[String, JvmType] = newMap()
  collectFileValsExtern(file, pkgName, moduleVals, externTypes)
  // #3228: collect `config { … }` block field types up front (mirrors
  // `moduleVals` above) so a qualified read (`Settings.port`) anywhere in the
  // package resolves to `getstatic <pkgName>/<BlockName>.<fieldName>` — see
  // `FuncCtx.configFieldTypes`.
  val configFieldTypes: Map[String, JvmType] = newMap()
  collectFileConfigFieldTypes(file, pkgName, configFieldTypes)
  // J3 M-3: collect opaque-type class names so field reads on opaque receivers
  // route through the `$<name>()` accessor methods instead of a direct getfield.
  val opaqueTypes: Map[String, Bool] = newMap()
  collectFileOpaque(file, pkgName, opaqueTypes)
  addSeededOpaqueClasses(externTypes, opaqueTypes)
  val tirEnv = tirEnvOfPackage(
    tir,
    pkgName,
    funcSigs,
    caseFields,
    opaqueTypes,
    moduleVals,
    configFieldTypes,
    seededKindClasses(externTypes, "~enumK~", ownEnumClasses(file, pkgName)),
    seededKindClasses(externTypes, "~ifaceK~", ownInterfaceClasses(file, pkgName)),
    autoFfi
  )

  val fns: List[LFunc] = newList()
  val items: List[LPackageItem] = newList()
  // m-2: module-level `val NAME = expr` declarations, accumulated into the host
  // class's `<clinit>` as `public static final` fields.  All inits share one
  // FuncCtx (`valInitCtx`) so their local-slot numbering stays disjoint when the
  // initialisers are concatenated into a single `<clinit>` body.
  val staticVals: List[LStaticVal] = newList()
  // J2b closures (#2665): the package-shared closure accumulator,
  // threaded through every top-level `func` / module-`val` / `impl` / `interface`
  // FuncCtx so that an `ELambda` anywhere on those paths registers its synthesised
  // inner class here.  Drained into `LPClosureClass` items after the item loop.
  val closureAcc: List[LClosure] = newList()
  // Lazy-emission flag for `__lyricCount` (#4803): non-empty iff some function
  // in this package actually dispatches `.count`/`.length` on an erased
  // receiver (`02_exprs.l` appends a marker at the one call site that emits
  // `invokestatic __lyricCount`).  Threaded through every FuncCtx of the
  // package alongside `closureAcc`; checked below to decide whether the
  // helper method is worth emitting at all.
  val usedRuntimeHelpers: List[String] = newList()
  val valInitCtx = makeFuncCtx(
    pkgName,
    funcsClass,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    JVoid,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    aliasTargets
  )
  // #2853: lower every module-level `val` once, now, and overwrite `moduleVals`
  // with the real field type before any function (or the `<clinit>` itself) is
  // lowered — so a bare reference's `getstatic` descriptor matches the emitted
  // field.  The IVal item loop below reuses these cached insns / types.
  val tirValInits: List[LFunc] = newList()
  val loweredVals = prelowerModuleVals(file, pkgName, valInitCtx, moduleVals, tir, tirEnv, tirValInits)
  for f in tirValInits {
    fns.add(f)
  }
  drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
  var hasMain = false
  // Captured return type of the Lyric `main(): T` so the JVM wrapper can
  // emit a correctly-typed invokestatic.  `JVoid` until / unless a main is
  // observed.  An `Int` return is routed to `java.lang.System.exit(int)`
  // so the value becomes the process exit code (#3303); other category-1
  // returns are popped.
  var mainRet: JvmType = JVoid
  // True when the Lyric main takes the `argv: slice[String]` parameter —
  // the wrapper then forwards its incoming `String[]` (covariantly
  // assignable to the erased `Object[]` slice representation, #3303).
  var mainHasArgs = false

  // ── IImpl pre-pass ──────────────────────────────────────────────────────────
  // Collect all IImpl blocks before the main item loop so that when IRecord
  // is processed, its ClassFile can include the correct `implements` list.
  val implEntries: List[ImplEntry] = newList()
  var pi = 0
  while pi < file.items.count {
    match file.items[pi].kind {
      case IImpl(decl) -> {
        validateImplTargetIsInterfaceJvm(decl, pkgName, externTypes, autoFfi)
        val targetClass = typeExprToJvmClass(decl.target, pkgName)
        val ifaceClass = constraintRefToJvmClass(decl.iface, pkgName, externTypes)
        // #5931: see `implTypeExprToJvm`'s doc comment — only an EXTERN
        // interface impl needs the slice-narrowing type resolution.
        val isExternIfaceHere = match implIfaceExternDottedFqn(decl.iface, externTypes) {
          case Some(_) -> true
          case None -> false
        }
        val implFuncs: List[LFunc] = newList()
        var mi2 = 0
        while mi2 < decl.members.count {
          match decl.members[mi2] {
            case IMplFunc(fn) -> {
              // Emit each impl method as a true instance method on the target
              // class (#1722).  `lowerImplMethod` uses `makeFuncCtxInstance` so
              // `selfClass = Some(targetClass)` — bare `m()` and `self.m()` calls
              // inside the body dispatch as `invokevirtual`.  `out`/`inout` params
              // are fully supported via `setupInstanceParamSlotsAndHolders` and
              // `lowerVirtualCallWithHolders` at the call site (#1763).
              if isExternIfaceHere {
                validateExternImplMemberJvm(targetClass, fn)
              }
              val tirImpl = match tirFirstImplMethod(tir, tirEnv, pkgName, targetClass, fn, isExternIfaceHere, genericParamNames(decl.generics), externTypes) {
                case Some(f) -> f
                case None -> lowerImplMethod(
                  targetClass,
                  fn,
                  pkgName,
                  funcSigs,
                  caseFields,
                  ctors,
                  externTypes,
                  autoFfi,
                  moduleVals,
                  configFieldTypes,
                  opaqueTypes,
                  closureAcc,
                  usedRuntimeHelpers,
                  importsStdString,
                  isExternIfaceHere,
                  genericParamNames(decl.generics)
                )
              }
              drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
              implFuncs.add(tirImpl)
              if not isExternIfaceHere {
                match implBridgeJvm(targetClass, ifaceClass, tirImpl, funcSigs) {
                  case Some(bridge) -> implFuncs.add(bridge)
                  case None -> ()
                }
              } else {
                // The slot of an extern interface comes from its class
                // metadata: a generic one (`Marshaller<T>`) erases `T` to
                // `Object`, so an impl method spelling the concrete type
                // needs the same synthetic bridge a Lyric interface gets.
                match implIfaceExternDottedFqn(decl.iface, externTypes) {
                  case Some(javaFqn) -> match externIfaceSlotJvm(autoFfi, javaFqn, tirImpl) {
                    case Some(slotSig) -> match implBridgeFromSlotJvm(targetClass, tirImpl, slotSig.params, slotSig.ret) {
                      case Some(bridge) -> implFuncs.add(bridge)
                      case None -> ()
                    }
                    case None -> ()
                  }
                  case None -> ()
                }
              }
            }
            case IMplAssoc(_) -> {
            }
          }
          mi2 = mi2 + 1
        }
        implEntries.add(ImplEntry(targetClass = targetClass, ifaceClass = ifaceClass, methods = implFuncs))
      }
      case _ -> {
      }
    }
    pi = pi + 1
  }

  var i = 0
  while i < file.items.count {
    val item = file.items[i]
    match item.kind {
      case IFunc(decl) -> {
        val cbinding = cBindingTarget(decl)
        val isCBinding = match cbinding { case Some(_) -> true; case None -> false }
        if isCBinding {
          val cb = match cbinding { case Some(b) -> b; case None -> CBinding(library = "", symbol = "") }
          fns.add(makeCBindingDowncall(decl, cb, funcsClass, pkgName, externTypes))
          val noInit: List[LInsn] = newList()
          staticVals.add(
            LStaticVal(
              name = cBindingCacheField(decl),
              valType = JRef(className = "java/lang/invoke/MethodHandle"),
              initInsns = noInit,
              cache = true
            )
          )
        } else if (match cBindingTrampolineSlot(decl) { case Some(_) -> true; case None -> false }) {
          // A C callback trampoline (D229) and the getter of its upcall stub.
          val slot = match cBindingTrampolineSlot(decl) { case Some(s) -> s; case None -> 0 }
          fns.add(makeCBTrampolineJvm(decl, slot, pkgName, externTypes))
          fns.add(makeCBStubGetterJvm(decl, funcsClass, pkgName, externTypes))
          val noInit: List[LInsn] = newList()
          staticVals.add(LStaticVal(name = cbStubField(decl), valType = JLong, initInsns = noInit, cache = true))
          if not runtimeHelperUsed(usedRuntimeHelpers, callbacksClassJvm()) {
            usedRuntimeHelpers.add(callbacksClassJvm())
          }
        } else if decl.isAsync and funcBodyContainsYield(decl) {
          // Async generator: synthesise Iterable+Iterator class via lowerAsyncGenerator.
          val genClass = pkgName + "$" + decl.name + "$Gen"
          val genParams: List[LGenParam] = newList()
          var pi = 0
          while pi < decl.params.count {
            val p = decl.params[pi]
            genParams.add(LGenParam(paramName = p.name, paramType = typeExprToJvmExtern(p.ty, pkgName, externTypes)))
            pi = pi + 1
          }
          val elemTy = generatorElemJvmType(decl, pkgName)
          // The producer's body is lowered from TIR when it covers it (docs/70 phase 4b); the generator class, its fields and its
          // factory are the AST lowering's either way, so the TIR lowering must agree with their types.
          val tirBody: Option[List[LInsn]] = if tir.count > 0 {
            val gpTys: List[JvmType] = newList()
            for gp in genParams {
              gpTys.add(gp.paramType)
            }
            TirLower.tirTryGenerator(tir[0], tirEnv, decl.name, decl.params.count, genClass, gpTys, elemTy)
          } else {
            None
          }
          val bodyInsns = match tirBody {
            case Some(b) -> {
              drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
              b
            }
            case None -> lowerGeneratorBody(
              decl,
              pkgName,
              genClass,
              funcSigs,
              caseFields,
              ctors,
              externTypes,
              autoFfi,
              moduleVals,
              configFieldTypes,
              opaqueTypes,
              closureAcc,
              usedRuntimeHelpers,
              importsStdString
            )
          }
          val genFunc = LGenFunc(
            generatorClass = genClass,
            hostClass = "",
            // pipeline adds factory to LPFuncs instead
            methodName = decl.name,
            elemType = elemTy,
            params = genParams,
            bodyInsns = bodyInsns
          )
          items.add(LPAsyncGenerator(g = genFunc))
          // Factory method lives alongside main() in the functions class.
          fns.add(makeGeneratorFactory(decl, genClass, pkgName, externTypes))
        } else {
          val chosen = match tirFirstFunc(tir, tirEnv, decl, pkgName, externTypes, aliasTargets) {
            case Some(f) -> f
            case None -> lowerFunc(
              decl,
              pkgName,
              funcsClass,
              funcSigs,
              caseFields,
              ctors,
              externTypes,
              autoFfi,
              moduleVals,
              configFieldTypes,
              opaqueTypes,
              closureAcc,
              usedRuntimeHelpers,
              importsStdString,
              aliasTargets
            )
          }
          fns.add(markHiddenExport(decl, chosen))
          drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
          if isMainFunc(decl) {
            hasMain = true
            mainHasArgs = decl.params.count == 1
            // Resolve the Lyric main's declared return type so the JVM
            // wrapper can call it with the matching descriptor.
            mainRet = match decl.ret { case Some(te) -> typeExprToJvm(te, pkgName); case None -> JVoid }
          }
        }
      }
      case IRecord(decl) -> {
        // Look up any IImpl entries for this type and inject interfaces + methods.
        val className = pkgName + "/" + decl.name
        val ifaces: List[String] = newList()
        val implFuncs: List[LFunc] = newList()
        var ei = 0
        while ei < implEntries.count {
          if implEntries[ei].targetClass == className {
            ifaces.add(implEntries[ei].ifaceClass)
            val ms = implEntries[ei].methods
            var mi3 = 0
            while mi3 < ms.count {
              implFuncs.add(ms[mi3])
              mi3 = mi3 + 1
            }
          }
          ei = ei + 1
        }
        val baseRec = lowerRecord(
          decl,
          pkgName,
          funcSigs,
          caseFields,
          ctors,
          externTypes,
          autoFfi,
          moduleVals,
          configFieldTypes,
          opaqueTypes,
          closureAcc,
          usedRuntimeHelpers,
          importsStdString,
          aliasTargets,
          unsafeFieldLockNames,
          localTypeNames,
          tir,
          [tirEnv]
        )
        val mergedMethods: List[LFunc] = newList()
        for fn in baseRec.methods.toArray() {
          mergedMethods.add(fn)
        }
        drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
        for fn in implFuncs.toArray() {
          mergedMethods.add(fn)
        }
        appendDeriveOverridesJvm(mergedMethods, baseRec.className, baseRec.fields, decl, item.annotations, usedRuntimeHelpers)
        items.add(
          LPRecord(
            rec = LRecord(
              className = baseRec.className,
              fields = baseRec.fields,
              methods = mergedMethods,
              implementsIfaces = ifaces
            )
          )
        )
      }
      case IExposedRec(decl) -> {
        // Same impl-injection logic as `IRecord` (#900): `impl Trait
        // for ExposedRec { … }` blocks targeting an exposed-record
        // type must inject `implements` clauses + method bodies into
        // the emitted ClassFile, otherwise the record carries the
        // declared interface only in source-level AST and the JVM
        // verifier rejects dispatch through `Trait`-typed slots.
        val className = pkgName + "/" + decl.name
        val ifaces: List[String] = newList()
        val implFuncs: List[LFunc] = newList()
        var ei = 0
        while ei < implEntries.count {
          if implEntries[ei].targetClass == className {
            ifaces.add(implEntries[ei].ifaceClass)
            val ms = implEntries[ei].methods
            var mi3 = 0
            while mi3 < ms.count {
              implFuncs.add(ms[mi3])
              mi3 = mi3 + 1
            }
          }
          ei = ei + 1
        }
        val baseRec = lowerRecord(
          decl,
          pkgName,
          funcSigs,
          caseFields,
          ctors,
          externTypes,
          autoFfi,
          moduleVals,
          configFieldTypes,
          opaqueTypes,
          closureAcc,
          usedRuntimeHelpers,
          importsStdString,
          aliasTargets,
          unsafeFieldLockNames,
          localTypeNames,
          tir,
          [tirEnv]
        )
        val mergedMethods: List[LFunc] = newList()
        for fn in baseRec.methods.toArray() {
          mergedMethods.add(fn)
        }
        drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
        for fn in implFuncs.toArray() {
          mergedMethods.add(fn)
        }
        appendDeriveOverridesJvm(mergedMethods, baseRec.className, baseRec.fields, decl, item.annotations, usedRuntimeHelpers)
        items.add(
          LPRecord(
            rec = LRecord(
              className = baseRec.className,
              fields = baseRec.fields,
              methods = mergedMethods,
              implementsIfaces = ifaces
            )
          )
        )
      }
      case IUnion(decl) -> {
        markKeyEqHelpers(usedRuntimeHelpers)
        // An `impl` whose target is this union: the sealed interface extends the implemented interface and holds
        // the impl's methods as default methods, which every case class inherits (#9470).
        val unionClass = pkgName + "/" + decl.name
        val unionIfaces: List[String] = newList()
        val unionImplFuncs: List[LFunc] = newList()
        for ie in implEntries.toArray() {
          if ie.targetClass == unionClass {
            unionIfaces.add(ie.ifaceClass)
            for m in ie.methods.toArray() {
              unionImplFuncs.add(m)
            }
          }
        }
        val baseUnion = lowerUnion(decl, pkgName, externTypes, aliasTargets, localTypeNames)
        items.add(LPSealedUnion(su = baseUnion.copy(implementsIfaces = unionIfaces, implMethods = unionImplFuncs)))
      }
      case IConst(_) -> {
      }
      case IVal(decl) -> {
        // m-2: module-level `val NAME = expr` → `public static final` field
        // initialised in the host class's `<clinit>` (parity with the MSIL
        // `.cctor` static-field path).  Only the simple `val NAME = …` binding
        // form participates; destructuring patterns at module scope are not
        // emitted (no MSIL counterpart either).
        match decl.pattern.kind {
          case PBinding(name, _) -> {
            // #2853: reuse the single pre-lowering (cached in `loweredVals`) so
            // the emitted field type is identical to the one `moduleVals`
            // carries for bare-reference `getstatic`.  The cache is always
            // populated for the PBinding form (same scan as here).
            match findLoweredModuleVal(loweredVals, name) {
              case Some(lv) -> staticVals.add(LStaticVal(name = name, valType = lv.field, initInsns = lv.insns, cache = false))
              case None -> ()
            }
          }
          case _ -> ()
        }
      }
      case ITypeAlias(_) -> {
      }
      case IDistinctType(decl) -> {
        val inner = typeExprToJvm(decl.underlying, pkgName)
        items.add(
          LPDistinctType(
            dt = mkJvmDistinctTypeIR(
              pkgName + "/" + decl.name,
              inner,
              decl.rangeClause,
              isUnsignedNumericBaseType(decl.underlying)
            )
          )
        )
      }
      case IEnum(decl) -> {
        val className2 = pkgName + "/" + decl.name
        val variants: List[String] = newList()
        var ci = 0
        while ci < decl.cases.count {
          variants.add(decl.cases[ci].name)
          ci = ci + 1
        }
        items.add(LPEnum(en = LEnumType(className = className2, variants = variants)))
      }
      case IOpaque(decl) -> {
        // J3 M-3: emit the opaque-type wrapper class plus its Java-interop
        // facade via the existing `Jvm.Lowering.lowerOpaqueType` /
        // `lowerOpaqueFacade` (driven from `LPOpaqueType`).  A body-less opaque
        // declaration (`opaque type X` with no `{ … }`) has no fields to wrap,
        // so it contributes no class — matching the MSIL `hasBody` guard.
        // A `@projectable` opaque lowers like any other: its view record and
        // `toView`/`tryInto` are ordinary declarations (`Lyric.Projectable`).
        if decl.hasBody {
          val oFields: List[LOpaqueField] = newList()
          var ofi = 0
          while ofi < decl.members.count {
            match decl.members[ofi] {
              // Extern-alias + generic-erasure aware so the emitted field /
              // `$<name>()` accessor descriptor names the real JVM class
              // (matches the `collectFileCasesExtern` opaque arm).
              case OMField(f) -> oFields.add(
                LOpaqueField(
                  name = f.name,
                  fieldType = typeExprToJvmErasedExtern(
                    f.ty,
                    pkgName,
                    genericParamNames(decl.generics),
                    externTypes
                  ),
                  isMutable = f.isMutable
                )
              )
              case OMInvariant(_) -> ()
            }
            ofi = ofi + 1
          }
          items.add(LPOpaqueType(ot = LOpaqueType(className = pkgName + "/" + decl.name, fields = oFields)))
        }
      }
      case IProtected(decl) -> {
        // J3 M-3: emit a record-shaped class via `buildProtected` (an
        // `LPRecord`).  Field members become private data fields; each `entry`
        // / helper `func` becomes an instance method whose bare field
        // references resolve through `selfClass` (slot 0 = `this`).  Each
        // member is a `synchronized` method, so entries are mutually
        // exclusive (#7363).  An `impl Iface for <this type>` block's methods
        // were moved into the type as entries by the contract elaborator
        // (#7457), so the impl entry carries no methods of its own — only
        // the `implements` clause is taken from it.
        val protIfaces: List[String] = newList()
        val protClassName = pkgName + "/" + decl.name
        var pei = 0
        while pei < implEntries.count {
          if implEntries[pei].targetClass == protClassName {
            protIfaces.add(implEntries[pei].ifaceClass)
          }
          pei = pei + 1
        }
        items.add(
          buildProtected(
            decl,
            pkgName,
            funcSigs,
            caseFields,
            ctors,
            externTypes,
            autoFfi,
            moduleVals,
            configFieldTypes,
            opaqueTypes,
            closureAcc,
            usedRuntimeHelpers,
            importsStdString,
            protIfaces,
            tir,
            tirEnv
          )
        )
        drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
      }
      case IInterface(decl) -> {
        // Emit a JVM interface ClassFile: one abstract method per IMSig member.
        val ifClassName = pkgName + "/" + decl.name
        val abstractMethods: List[MethodInfo] = newList()
        val concreteFuncs: List[LFunc] = newList()
        val emptyAttrs: List[Attribute] = newList()
        // The interface's own generic params must erase here exactly as they
        // do in registerIfaceSig, or the emitted abstract descriptor and the
        // registered call-site descriptor diverge (#5534).
        val ifaceEmitTps = genericParamNames(decl.generics)
        var imi = 0
        while imi < decl.members.count {
          match decl.members[imi] {
            case IMSig(sig) -> {
              // Strip an explicit `self: in Self` receiver exactly as
              // `registerIfaceSig` does — the emitted abstract descriptor
              // and the registered call-site descriptor must stay in
              // lockstep (#5607, same invariant as #5534).
              val sigRealParams = stripLeadingSelfParam(sig.params)
              val sigEmitTps = withOwnGenericNames(ifaceEmitTps, sig.generics)
              val params = holderAwareParamTypes(sigRealParams, pkgName, true, sigEmitTps, externTypes)
              val ret = match sig.ret {
                case Some(te) -> typeExprToJvmErasedExtern(te, pkgName, sigEmitTps, externTypes)
                case None -> JVoid
              }
              val desc = buildDescriptor(params, ret)
              abstractMethods.add(makeMethodInfo(ACC_PUBLIC + ACC_ABSTRACT, sig.name, desc, emptyAttrs))
            }
            case IMFunc(fn) -> {
              // #3604: an interface default method (a body-bearing `IMFunc`,
              // as opposed to the abstract `IMSig` case above) must be emitted
              // as a true non-static instance method (slot 0 = `this`, flags
              // 0x0001) via `lowerImplMethod` — exactly as an `impl` method is
              // — because `registerIfaceSig` registers it under
              // `<ifClass>#<method>` with `isIface = true`, so every call site
              // dispatches via `invokeinterface` (#3687).  `invokeinterface`
              // requires the target to be a non-static instance method;
              // `lowerFunc` (the static/free-function codegen path, flags
              // 0x0009, `setupStaticParamSlotsAndHolders` with slot 0 = the
              // first parameter) produced a static method here, so any call
              // through the interface-typed dispatch path threw
              // `IncompatibleClassChangeError` at class load — most visibly
              // for `out`/`inout` params (`setupInstanceParamSlotsAndHolders`
              // vs `setupStaticParamSlotsAndHolders` differ in slot 0
              // semantics), but the static/instance mismatch itself is
              // unconditional. `lowerImplMethod` also strips a leading
              // explicit `self: in Self` receiver — the same
              // `stripLeadingSelfParam` discipline `registerIfaceSig` already
              // applies (#5607) — so the emitted descriptor stays in lockstep
              // with the registered call-site descriptor.
              val tirDefault = tirFirstInterfaceDefault(tir, tirEnv, pkgName, decl.name, fn, ifaceEmitTps, externTypes)
              drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
              concreteFuncs.add(
                match tirDefault {
                  case Some(f) -> f
                  case None -> lowerImplMethod(
                  ifClassName,
                  fn,
                  pkgName,
                  funcSigs,
                  caseFields,
                  ctors,
                  externTypes,
                  autoFfi,
                  moduleVals,
                  configFieldTypes,
                  opaqueTypes,
                  closureAcc,
                  usedRuntimeHelpers,
                  importsStdString,
                  // A Lyric `interface`'s own default-method body is never an
                  // extern-interface impl (#5931's `implTypeExprToJvm`
                  // narrowing only applies to a real `impl <Extern> for X`).
                  false,
                  // The interface's own type parameters erase to `Object` in
                  // the default method's descriptor exactly as the abstract
                  // methods' do (`ifaceEmitTps`, #9441).
                  ifaceEmitTps
                )
                }
              )
            }
            case IMAssoc(_) -> {
            }
          }
          imi = imi + 1
        }
        items.add(
          LPInterface(
            iface = LInterface(className = ifClassName, abstractMethods = abstractMethods, concreteFuncs = concreteFuncs)
          )
        )
      }
      case IImpl(_) -> {
      }   // handled by pre-pass above
      case IWire(decl) -> {
        // J3 M-3: emit a final DI factory class via the existing
        // `Jvm.Lowering.lowerWire` (driven from `LPWire`): one private static
        // field per binding, a private ctor, a `bootstrap()V` that initialises
        // the bindings in declaration order, and a public static accessor per
        // exposed binding.
        items.add(
          LPWire(
            w = buildWire(
              decl,
              pkgName,
              funcSigs,
              caseFields,
              ctors,
              externTypes,
              autoFfi,
              moduleVals,
              configFieldTypes,
              opaqueTypes,
              closureAcc,
              usedRuntimeHelpers,
              importsStdString,
              tir,
              tirEnv
            )
          )
        )
      }
      case IScopeKind(_) -> {
      }
      case IExtern(_) -> {
      }
      case IExternType(_) -> {
      }
      case IExternFunc(decl) -> {
        // A `@library` extern func was lowered to a downcall method before
        // codegen (D158); one without a library is T0149 off native, so
        // reaching here means the checker was bypassed.
        panic(
          "extern func '" + decl.name + "' names no @library, so the JVM has no library to bind \"" + decl.symbol +
            "\" from (T0149)"
        )
      }
      case ITest(_) -> {
      }
      case IProperty(_) -> {
      }
      case IFixture(_) -> {
      }
      case IConfig(decl) -> {
        // #3228: `config { … }` block (D046 / docs/25-config-blocks.md) — JVM
        // parity with the MSIL `.cctor` static-field path
        // (`Msil.Codegen`/`Msil.Lowering.lowerMConfig`).  Emits a static-field
        // holder class (`ACC_PUBLIC + ACC_SUPER`; the MSIL side additionally
        // marks its twin `sealed`, immaterial here since the class is never
        // instantiated or subclassed — access is purely via `getstatic`)
        // named `<pkgName>/<BlockName>` with one `public static final` field
        // per config field, populated by a synthesised `<clinit>` that reads
        // each field's env var and falls back to the declared default (or
        // aborts with exit code 78 for a required field).  Empty blocks emit
        // nothing, matching `Msil.Codegen`'s guard.  Field types are the
        // same map `collectFileConfigFieldTypes` seeded into
        // `configFieldTypes` above, so a qualified read anywhere in the
        // package sees the exact same JVM type as the field this emits.
        if decl.fields.count > 0 {
          val cfgFields: List[LConfigField] = newList()
          var cfi = 0
          while cfi < decl.fields.count {
            val cf = decl.fields[cfi]
            val fTy = typeExprToJvm(cf.ty, pkgName)
            val envVarName = deriveConfigEnvVarNameJvm(pkgName, decl.name, cf.name)
            val hasDefault = match cf.default { case Some(_) -> true; case None -> false }
            val defaultInsnsList: List[LInsn] = newList()
            if hasDefault {
              match cf.default {
                case Some(defExpr) -> {
                  val lowered = match defExpr.kind {
                    case ELiteral(lit) -> emitConfigDefaultLiteralJvm(fTy, lit, false, defaultInsnsList)
                    case EPrefix(op, inner) -> match op {
                      case PreNeg -> match inner.kind {
                        case ELiteral(lit2) -> emitConfigDefaultLiteralJvm(
                          fTy,
                          lit2,
                          true,
                          defaultInsnsList
                        )
                        case _ -> false
                      }
                      case _ -> false
                    }
                    case _ -> false
                  }
                  if not lowered {
                    // A silent fall-through here leaves the field at its
                    // zero-initialised value regardless of the declared
                    // default; the front-end's G0010 guard rejects these
                    // shapes before codegen (mirrors the MSIL ICE panic).
                    panic(
                      "Jvm.Codegen ICE: config default for '" + decl.name + "." + cf.name +
                        "' is not a literal of the declared type — the type checker (G0010) should have rejected this"
                    )
                  }
                }
                case None -> ()
              }
            }
            val requiredMsg = if hasDefault {
              ""
            } else {
              "error: required config field " + decl.name + "." + cf.name + " (env var " + envVarName + ") is not set"
            }
            val parseMsg = "error: config field " + decl.name + "." + cf.name + " (env var " + envVarName + ") is not a valid " +
              configFieldTypeLabelJvm(cf.ty) +
              " (G0003)"
            val cr = configFieldRangeJvm(cf.ty)
            cfgFields.add(
              LConfigField(
                name = cf.name,
                fieldType = fTy,
                envVarName = envVarName,
                hasDefault = hasDefault,
                defaultInsns = defaultInsnsList,
                requiredErrMsg = requiredMsg,
                parseErrMsg = parseMsg,
                hasMin = cr.hasMin,
                hasMax = cr.hasMax,
                upperExclusive = cr.upperExclusive,
                minI = cr.minI,
                maxI = cr.maxI,
                minF = cr.minF,
                maxF = cr.maxF,
                rangeErrMsg = if cr.hasMin or cr.hasMax {
                  "error: config field " + decl.name + "." + cf.name + " (env var " + envVarName + ") is outside its range " + cr.desc
                } else {
                  ""
                }
              )
            )
            cfi = cfi + 1
          }
          items.add(LPConfig(ns = pkgName, blockName = decl.name, fields = cfgFields))
        }
      }
      case IAspect(_) -> {
      }
      case IError -> {
      }
    }
    i = i + 1
  }

  // If there's a `main(): T` function, add a JVM-main wrapper that accepts
  // String[] and delegates to the Lyric main().  The wrapper has to call the
  // Lyric main with its actual return descriptor (e.g. `()I` for `Int`,
  // `()V` for `Unit`) — otherwise the JVM raises NoSuchMethodError.  Any
  // non-void return value is dropped (POP/POP2) before returning; exposing
  // it as a process exit code is a follow-up via java.lang.System.exit.
  if hasMain {
    // Guard against Long/Double `main` returns: the wrapper would need
    // category-2 `POP2` to discard them, and the generator only emits
    // category-1 `LPop` today.  Emitting `LPop` against a 2-slot value
    // would leave the stack unbalanced and trigger a JVM `VerifyError`
    // at class load.  Refuse to compile rather than silently produce a
    // broken class file; the source program can wrap the value in an
    // `Int` return (the idiomatic exit-code shape) or `Unit`.
    // bridge.l::mainReturns2SlotType pre-validates literal Long/Double
    // return-type identifiers via J001 before reaching codegenPackage,
    // but only catches the bare name; a type alias such as
    // `type MyLong = Long` resolves to JLong here and trips these
    // panics rather than J001.  See follow-up to widen
    // mainReturns2SlotType to the resolved slot type.
    match mainRet {
      case JLong -> panic(
        "Jvm.Codegen: `func main(): Long` is not supported on the JVM target — wrap the result in `Int` or `Unit`"
      )
      case JDouble -> panic(
        "Jvm.Codegen: `func main(): Double` is not supported on the JVM target — wrap the result in `Int` or `Unit`"
      )
      case _ -> ()
    }
    val jvmMainParams: List[JvmType] = newList()
    jvmMainParams.add(JArray(elem = JRef(className = "java/lang/String")))
    val jvmMainInsns: List[LInsn] = newList()
    val lyricMainPs: List[JvmType] = newList()
    // #7513: rebind System.out/err to UTF-8 PrintStreams before any program
    // code — including the argv stash below — can run. See
    // `emitConsoleUtf8Setup`'s doc.
    emitConsoleUtf8Setup(jvmMainInsns)
    // #5377: stash the incoming argv into the package-independent holder
    // class BEFORE any other program code runs, regardless of whether the
    // Lyric `main` itself declares an `argv` parameter — `Std.Environment
    // .args()` must observe the real argv even when `main()` takes none.
    // See `LPRuntimeArgsHolder`'s doc in `Jvm.Lowering` and the matching
    // `getstatic` read in `lowerBuiltinOrStaticCall` (`04_calls.l`).
    jvmMainInsns.add(LAload(slot = 0))
    jvmMainInsns.add(
      LPutstatic(
        owner = "__LyricJvmRuntime",
        name = "commandLineArgs",
        t = JArray(elem = JRef(className = "java/lang/String"))
      )
    )
    if mainHasArgs {
      // Forward the JVM `String[]` argv to the Lyric main's erased
      // `slice[String]` parameter (`Object[]`) — legal by JVM array
      // covariance, no copy needed (#3303).
      lyricMainPs.add(JArray(elem = JRef(className = "java/lang/Object")))
      jvmMainInsns.add(LAload(slot = 0))
    }
    jvmMainInsns.add(LInvokestatic(owner = funcsClass, name = "main", params = lyricMainPs, ret = mainRet))
    // An `Int` return becomes the process exit code via
    // `java.lang.System.exit(int)` (#3303) — branchless, so the wrapper
    // needs no StackMapTable.  The Long/Double 2-slot cases are rejected
    // above; every other non-void return is category-1 and popped.
    match mainRet {
      case JVoid -> ()
      case JInt -> {
        val exitPs: List[JvmType] = newList()
        exitPs.add(JInt)
        jvmMainInsns.add(LInvokestatic(owner = "java/lang/System", name = "exit", params = exitPs, ret = JVoid))
      }
      case _ -> jvmMainInsns.add(LPop)
    }
    jvmMainInsns.add(LReturn)
    val jvmMain = LFunc(
      flags = 0x0009,
      name = "main",
      params = jvmMainParams,
      ret = JVoid,
      insns = jvmMainInsns,
      maxStack = 2,
      maxLocals = 1
    )
    fns.add(jvmMain)
    // #5377: exactly one entry point exists per runnable JVM bundle (this
    // `hasMain` branch), so the holder class is emitted exactly once too —
    // no cross-package duplicate-class risk.
    items.add(LPRuntimeArgsHolder(className = "__LyricJvmRuntime", fieldName = "commandLineArgs"))
  }

  // The functions only the TIR has (the equality functions of records) are lowered from it: the item loop above walks the AST.  They are lowered before the helper functions below are emitted, since a body may call a helper
  // (`__lyricListToArr_*`, ...) only it asks for.
  if tir.count > 0 {
    for tf in TirLower.tirOnlyFunctions(tir[0], tirEnv) {
      fns.add(tf)
    }
    for gi in tirEnv.generatorInstances {
      val ctorTys: List[JvmType] = newList()
      for gp in gi.params {
        ctorTys.add(gp.paramType)
      }
      items.add(
        LPAsyncGenerator(
          g = LGenFunc(
            generatorClass = gi.genClass,
            hostClass = "",
            methodName = gi.method,
            elemType = gi.elem,
            params = gi.params,
            bodyInsns = gi.insns
          )
        )
      )
      fns.add(makeGeneratorFactoryOf(gi.method, gi.genClass, ctorTys))
    }
    drainTirEmitted(tirEnv, closureAcc, usedRuntimeHelpers)
  }

  // `__lyricCount(Object)I` — the erased-receiver `.count`/`.length`
  // dispatch as a synthesised static helper.  Emitting the runtime-class
  // branches INLINE at the member-access site broke verification whenever
  // the access ran with values already stacked (`i < pairs.count` in a
  // while condition evaluates the dispatch with `i` on the stack, and the
  // StackMapTable declares an empty stack at every branch target).  A
  // static call is branch-free at the call site; the helper's own frames
  // start from an empty stack.  Every arm returns directly, so there is
  // no join.  Lazily emitted (#4803): `usedRuntimeHelpers` only names it
  // when some function in this package actually emitted a call to it
  // (`02_exprs.l`'s erased-receiver `.count`/`.length` dispatch), so a
  // package that never exercises that path carries no dead ~40-byte helper.
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricCount") {
    val lcInsns: List[LInsn] = newList()
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LInstanceof(className = "java/util/Collection"))
    lcInsns.add(LIfeq(label = "__lc_map"))
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LCheckcast(className = "java/util/Collection"))
    val lcColPs: List[JvmType] = newList()
    lcInsns.add(
      LInvokeinterface(owner = "java/util/Collection", name = "size", params = lcColPs, ret = JInt, argCount = 1)
    )
    lcInsns.add(LIreturn)
    lcInsns.add(LLabel(name = "__lc_map"))
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LInstanceof(className = "java/util/Map"))
    lcInsns.add(LIfeq(label = "__lc_str"))
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LCheckcast(className = "java/util/Map"))
    val lcMapPs: List[JvmType] = newList()
    lcInsns.add(LInvokeinterface(owner = "java/util/Map", name = "size", params = lcMapPs, ret = JInt, argCount = 1))
    lcInsns.add(LIreturn)
    lcInsns.add(LLabel(name = "__lc_str"))
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LInstanceof(className = "java/lang/String"))
    lcInsns.add(LIfeq(label = "__lc_arr"))
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LCheckcast(className = "java/lang/String"))
    val lcLenPs: List[JvmType] = newList()
    lcInsns.add(LInvokevirtual(owner = "java/lang/String", name = "length", params = lcLenPs, ret = JInt))
    lcInsns.add(LIreturn)
    // Last resort: a boxed slice (`Object[]`).  Anything else fails the
    // checkcast loudly rather than yielding a wrong value.
    lcInsns.add(LLabel(name = "__lc_arr"))
    lcInsns.add(LAload(slot = 0))
    lcInsns.add(LCheckcast(className = "[Ljava/lang/Object;"))
    lcInsns.add(LArraylength)
    lcInsns.add(LIreturn)
    val lcParams: List[JvmType] = newList()
    lcParams.add(JRef(className = "java/lang/Object"))
    fns.add(
      LFunc(
        flags = 0x0009,
        name = "__lyricCount",
        params = lcParams,
        ret = JInt,
        insns = lcInsns,
        maxStack = 2,
        maxLocals = 1
      )
    )
  }

  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricRefArray") {
    fns.add(makeRefArrayHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricBoxBytes") {
    fns.add(makeBoxBytesHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricToByteArray") {
    fns.add(makeToByteArrayHelperFunc())
  }
  // Checked `Char` helpers (D-progress-1006), each only when called.
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricCharAt") {
    fns.add(makeCharAtHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricToChar") or runtimeHelperUsed(usedRuntimeHelpers, "__lyricToCharD") {
    fns.add(makeToCharHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricToCharD") {
    fns.add(makeToCharDoubleHelperFunc(funcsClass))
  }
  addFloatingStringHelpers(
    fns,
    pkgName,
    funcSigs,
    caseFields,
    ctors,
    externTypes,
    autoFfi,
    moduleVals,
    configFieldTypes,
    opaqueTypes,
    closureAcc,
    usedRuntimeHelpers,
    importsStdString,
    aliasTargets
  )
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricFfiChar") {
    fns.add(makeFfiCharHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricToNat") {
    fns.add(makeToNatHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricToNatD") {
    fns.add(makeToNatDoubleHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, "__lyricErasedToString") {
    fns.add(makeErasedToStringHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, erasedToSliceHelperName()) {
    fns.add(makeErasedToSliceHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, keyEqHelperName()) {
    fns.add(makeKeyEqHelperFunc(funcsClass))
    fns.add(makeKeyHashHelperFunc(funcsClass))
    fns.add(makeKeyEqDoubleHelperFunc())
    fns.add(makeKeyEqFloatHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, erasedIndexGetHelperName()) {
    fns.add(makeErasedIndexGetHelperFunc())
  }
  if runtimeHelperUsed(usedRuntimeHelpers, erasedIndexSetHelperName()) {
    fns.add(makeErasedIndexSetHelperFunc())
  }
  for pe in primitiveArrayHelperElems() {
    if runtimeHelperUsed(usedRuntimeHelpers, arrToListHelperName(pe)) {
      fns.add(makeArrToListHelperFunc(pe))
    }
    if runtimeHelperUsed(usedRuntimeHelpers, boxArrHelperName(pe)) {
      fns.add(makeBoxArrHelperFunc(pe))
    }
    if runtimeHelperUsed(usedRuntimeHelpers, unboxArrHelperName(pe)) {
      fns.add(makeUnboxArrHelperFunc(pe))
    }
    if runtimeHelperUsed(usedRuntimeHelpers, listToArrHelperName(pe)) {
      fns.add(makeListToArrHelperFunc(pe))
    }
  }

  // `__lyricUnwrapOr(Object, Object)Object` — Std.Core's generic
  // `unwrapOr(Option[T], T): T` as a synthesised helper.  Generic
  // functions are never emitted as JVM methods, and a call the
  // monomorphizer cannot specialise linked against a phantom
  // descriptor (see the `__lyricCount` note above for why the
  // branches must live in a helper, not inline at the call site).
  val uoInsns: List[LInsn] = newList()
  uoInsns.add(LAload(slot = 0))
  uoInsns.add(LInstanceof(className = "Std/Core/Option$Some"))
  uoInsns.add(LIfeq(label = "__uo_dflt"))
  uoInsns.add(LAload(slot = 0))
  uoInsns.add(LCheckcast(className = "Std/Core/Option$Some"))
  uoInsns.add(LGetfield(owner = "Std/Core/Option$Some", name = "value", t = JRef(className = "java/lang/Object")))
  uoInsns.add(LAreturn)
  uoInsns.add(LLabel(name = "__uo_dflt"))
  uoInsns.add(LAload(slot = 1))
  uoInsns.add(LAreturn)
  val uoParams: List[JvmType] = newList()
  uoParams.add(JRef(className = "java/lang/Object"))
  uoParams.add(JRef(className = "java/lang/Object"))
  fns.add(
    LFunc(
      flags = 0x0009,
      name = "__lyricUnwrapOr",
      params = uoParams,
      ret = JRef(className = "java/lang/Object"),
      insns = uoInsns,
      maxStack = 2,
      maxLocals = 2
    )
  )

  // Structured concurrency (D119 S4 / D120): emit the `__lyric_await` helper on
  // the host class whenever this package synthesized any closure.  A `Future`
  // (what `await` joins via the helper) can only originate from a `spawn` inside
  // a `scope { }`, which always appends a `Callable` closure to `closureAcc` —
  // so a non-empty accumulator is a sound (never-missing) signal that the helper
  // may be needed.  A package with only lambdas emits an unused helper (six
  // instructions over always-present JDK types); harmless.
  // Every package also joins a `Task[T]` handle that reached it through an
  // erased `Object` slot (a parameter from another package), so the helper is
  // always present.
  fns.add(makeAwaitHelperFunc())

  if runtimeHelperUsed(usedRuntimeHelpers, tupleClassHelperName()) {
    items.add(LPRecord(rec = buildTupleClassRecord(funcsClass)))
  }
  items.add(LPFuncs(funcsClass = funcsClass, fns = fns, staticVals = staticVals))

  // J2b closures (#2665): drain the accumulated lambda closures into package
  // items, and — if any lambda was emitted, OR this package's own signatures
  // call through a function type it never itself instantiates (#6113,
  // `fileNeedsLambdaIface`) — add the one shared functional interface
  // `<pkg>/Lyric$Lambda` they all implement
  // (`invoke([Ljava/lang/Object;)Ljava/lang/Object;`).
  if closureAcc.count > 0 or fileNeedsLambdaIface(file) or runtimeHelperUsed(usedRuntimeHelpers, callbacksClassJvm()) {
    val ifaceName = lambdaIfaceName()
    val ifaceParams: List[JvmType] = newList()
    ifaceParams.add(JArray(elem = JRef(className = "java/lang/Object")))
    val ifaceDesc = buildDescriptor(ifaceParams, JRef(className = "java/lang/Object"))
    val ifaceAttrs: List[Attribute] = newList()
    val ifaceAbstract: List[MethodInfo] = newList()
    ifaceAbstract.add(makeMethodInfo(ACC_PUBLIC + ACC_ABSTRACT, lambdaIfaceMethod(), ifaceDesc, ifaceAttrs))
    val ifaceConcrete: List[LFunc] = newList()
    items.add(
      LPInterface(
        iface = LInterface(className = ifaceName, abstractMethods = ifaceAbstract, concreteFuncs = ifaceConcrete)
      )
    )
    var li = 0
    while li < closureAcc.count {
      items.add(LPClosureClass(c = closureAcc[li]))
      li = li + 1
    }
  }
  // The `out`/`inout` place-reference interfaces this package's code uses
  // (`markRefIface`, D183), shared across the bundle like `Lyric$Lambda`.
  refIfaceItems(usedRuntimeHelpers, items)
  // The C callback handle table (D229), shared across the bundle likewise.
  callbacksRuntimeItems(usedRuntimeHelpers, items)

  LPackage(packageName = pkgName, items = items)
}

// Append the `Lyric/Lyric$Ref$<K>` interface for each kind `<K>` in `used`:
// `get()` returns the place's value and `set(v)` writes it, typed by
// `refValueTypeForKind`.
func refIfaceItems(used: in List[String], items: in List[LPackageItem]): Unit {
  val kinds = ["Z", "B", "C", "S", "I", "J", "F", "D", "L"]
  var ki = 0
  while ki < kinds.length {
    val kind = kinds[ki]
    val name = refIfaceNameForKind(kind)
    if runtimeHelperUsed(used, name) {
      val valTy = refValueTypeForKind(kind)
      val noAttrs: List[Attribute] = newList()
      val noPs: List[JvmType] = newList()
      val setPs: List[JvmType] = newList()
      setPs.add(valTy)
      val abstractMethods: List[MethodInfo] = newList()
      abstractMethods.add(makeMethodInfo(ACC_PUBLIC + ACC_ABSTRACT, "get", buildDescriptor(noPs, valTy), noAttrs))
      abstractMethods.add(makeMethodInfo(ACC_PUBLIC + ACC_ABSTRACT, "set", buildDescriptor(setPs, JVoid), noAttrs))
      val noConcrete: List[LFunc] = newList()
      items.add(
        LPInterface(iface = LInterface(className = name, abstractMethods = abstractMethods, concreteFuncs = noConcrete))
      )
    }
    ki = ki + 1
  }
}
