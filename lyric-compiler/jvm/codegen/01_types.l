//! jvm/codegen/01_types.l — Jvm.Codegen
//!
//! AST-to-JVM-IR lowering for the Lyric self-hosted compiler.  Walks a parsed
//! `SourceFile` (from Lyric.Parser) and produces an `LPackage` (from
//! Jvm.Lowering) suitable for further lowering to class-file bytes by
//! `Jvm.Lowering.lowerPackage`.
//!
//! The package is split across `lyric-compiler/jvm/codegen/*.l` along
//! function-group boundaries (see docs/44 J0); the files are merged into one
//! `Jvm.Codegen` package by the multi-file builtin loader.  This file holds
//! the per-function context, helpers, type mapping, and load/store/return
//! emit helpers; the remaining sections live in `02_exprs.l` (expressions),
//! `03_match.l` (match), `04_calls.l` (calls), `05_stmts.l` (statements),
//! and `06_items.l` (functions/records/unions and the `codegenPackage` entry).
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Lyric.Parser
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi

// ─────────────────────────────────────────────────────────────────────────────
// §1. Per-function codegen context.
// ─────────────────────────────────────────────────────────────────────────────
// Cross-package function-call resolution entry.  A free-function call
// (`assertEqualInt(...)`) must lower to `invokestatic <owner>.<name><desc>`
// where the owner host class and the exact JVM descriptor (param + return
// types) come from the *callee's* declaration — not the caller's package
// or the pushed argument types.  Without this, a call to an imported or
// void-returning function lowered owner=ctx.className / ret=Object, which
// fails JVM linkage (NoSuchMethodError) at the call site.  The registry is
// built once per compilation from every package's `func` items (the
// caller's own package plus all imported/stdlib packages) and threaded
// read-only through `FuncCtx.funcSigs`.  Keyed by the bare function name
// (last `package` declaring a given name wins; the stdlib's public surface
// has unique names on the call-reachable path).
pub record JvmFuncSig {
  owner: String          // JVM internal host-class name, e.g. "Std/Testing"
  params: List[JvmType]   // declared parameter types, in order
  ret: JvmType         // declared return type (JVoid for Unit)
  paramNames: List[String]              // declared parameter names (empty = unknown)
  paramDefaults: List[Option[Expr]]     // default expr per param (None = no default)
  // True when `owner` is a JVM interface (a Lyric `interface` item), so the
  // call site must emit `invokeinterface` — `invokevirtual` against an
  // interface owner fails class-load verification ("Found interface X, but
  // class was expected", #3687).  No default: a cross-package defaulted
  // construction miscompiles under the current MSIL emitter, so every
  // construction site passes it explicitly.
  isIface: Bool
  // The EXACT classfile method name a call site must `invokestatic`/
  // `invokevirtual`/`invokeinterface` to reach this function (#7501). Set
  // once, at registration time, by whichever code minted this sig's actual
  // emitted method — never recomputed or guessed at a call site. For a
  // dot-named function (`func TypeName.member(...)`, hand-written or
  // `@derive`/`@generate`-synthesised) that shares its package's host class
  // with every other function, this is `jvmDotMethodName(TypeName, member)`
  // (`TypeName$member`) — the mangle that keeps two different types'
  // same-named members from colliding on one bare name and descriptor
  // (`ClassFormatError: Duplicate method name`). For a plain free function,
  // or a synthesised PER-TYPE static that already lives on its own
  // dedicated class (a distinct/range-subtype's `from`/`tryFrom`, a wire
  // factory's accessor) with nothing to disambiguate against, this is just
  // the bare name the function is actually emitted under. Comparing a call
  // site's resolved `sig.owner` against some locally-reconstructed "expected
  // owner" to DECIDE whether to mangle is exactly the bug this field
  // replaces: `owner`/simple-class-name comparisons are usually right but
  // not always (a package whose own last path segment happens to spell the
  // same as a type it declares, which ALSO has a same-simple-name dot-named
  // function reachable only through the unqualified single-segment call
  // form, is a genuine — if narrow — false positive), and a call site must
  // never guess at something the DEFINITION SITE already knows for certain.
  // No default per the JVM-codegen no-defaulted-field rule (see `isIface`
  // above) — passed explicitly at every construction site.
  jvmMethodName: String
}

// One field of a union case class, in declaration order.  A match binding
// `case Foo(x) -> …` reads the case object's i-th field; the JVM `getfield`
// descriptor and the bound local's type must be the field's *declared* type,
// not java/lang/Object — otherwise the read mis-resolves (NoSuchFieldError)
// and the bound value verifies as Object (failing any precise-typed use).
// Built once per compilation from every `union` declaration and threaded
// read-only through `FuncCtx.caseFields`, keyed by the case class's JVM name
// (e.g. "Std/Testing/PanicTry$PtPanicked").
pub record JvmCaseField {
  name: String
  ty: JvmType
  // This field's declared default-value expression (`name: Type = expr`),
  // when the source `FieldDecl` carries one.  `None` for union-case fields
  // (no default syntax) and protected-type fields.  A construction call site that omits this
  // field falls back to lowering `dflt` instead of the JVM zero value
  // (#5908) — passed explicitly at every construction site, same reason as
  // `paramIdx` above.
  dflt: Option[Expr]
}

// If `ty` is a bare reference to one of `tps` (a generic type parameter), return
// its index; otherwise `-1`.  Used to record which case/record fields carry a
// type-parameter payload that erases to `Object` (#4877).
pub func typeParamIndexOf(ty: in TypeExpr, tps: in List[String]): Int {
  match ty.kind {
    case TRef(path) -> {
      val seg = lastSegment(path)
      var i = 0
      while i < tps.count {
        if tps[i] == seg {
          return i
        }
        i = i + 1
      }
      -1
    }
    case TParen(inner) -> typeParamIndexOf(inner, tps)
    case _ -> -1
  }
}

// The generic type arguments of a return type when it is a generic instantiation
// (`Result[Int, String]` → `[Int, String]`), else an empty list.  A `TAValue`
// (const-generic) argument makes the whole result bail to empty so a payload's
// `paramIdx` never mis-indexes into a value argument (#4877).
//
// A `slice[Elem]` return (`TSlice`) is treated the same way, yielding the
// single-element list `[Elem]` (docs/59 §4.3, #5439 class): a function
// returning `slice[Locale]` records `Elem = Locale` here exactly as
// `List[Locale]`'s `TGenericApp` arm already did, so a call-derived binding
// (`val locs = store.availableLocales()`, no explicit annotation) recovers the
// element type through the SAME `retGenericArgs` machinery
// #4938/#4877 built for match destructuring — `EIndex` then narrows
// `locs[0]` back to `Locale` instead of the erased `Object` a `slice[T]`'s
// uniform `Object[]` ABI would otherwise leave it as.  Slices are never
// matched via constructor patterns, so this addition cannot collide with the
// `paramIdx`-indexed match-destructure consumers of this same list.
pub func returnTypeGenericArgs(retOpt: in Option[TypeExpr]): List[TypeExpr] {
  match retOpt {
    case Some(te) -> {
      match te.kind {
        case TGenericApp(_, args) -> {
          val acc: List[TypeExpr] = newList()
          var i = 0
          while i < args.count {
            match args[i] {
              case TAType(ty) -> acc.add(ty)
              case TAValue(_) -> {
                return newList()
              }
            }
            i = i + 1
          }
          acc
        }
        case TSlice(elem) -> {
          val acc: List[TypeExpr] = newList()
          acc.add(elem)
          acc
        }
        case _ -> newList()
      }
    }
    case None -> newList()
  }
}

// Recursive tree-walk companion to `returnTypeGenericArgsFiltered`'s bail
// guard: a bare `TRef` at the top level isn't the only shape a function's own
// type parameter can hide behind — `Option[List[T]]` nests `T` inside a
// `TGenericApp` arg. Walks every `TypeExprKind` that can carry a nested
// `TypeExpr` so the guard is exhaustive, not just direct-`TRef`.
func containsTypeParam(te: in TypeExpr, typeParams: in List[String]): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and listContains(typeParams, path.segments[0])
    case TGenericApp(_, args) -> {
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(ty) -> {
            if containsTypeParam(ty, typeParams) {
              return true
            }
          }
          case TAValue(_) -> ()
        }
        i = i + 1
      }
      false
    }
    case TArray(_, element) -> containsTypeParam(element, typeParams)
    case TSlice(element) -> containsTypeParam(element, typeParams)
    case TTuple(types) -> {
      var i = 0
      while i < types.count {
        if containsTypeParam(types[i], typeParams) {
          return true
        }
        i = i + 1
      }
      false
    }
    case TNullable(inner) -> containsTypeParam(inner, typeParams)
    case TFunction(parameters, retTy) -> {
      var i = 0
      while i < parameters.count {
        if containsTypeParam(parameters[i], typeParams) {
          return true
        }
        i = i + 1
      }
      containsTypeParam(retTy, typeParams)
    }
    case TParen(inner) -> containsTypeParam(inner, typeParams)
    case _ -> false
  }
}

// True for the bare Lyric primitive-type keywords, whose JVM mapping is
// package-independent — left as a bare identifier by `eagerlyResolveGenericArg`
// rather than rewritten to a marker. Defined here (rather than in
// `03_match.l`, which also uses it for `resolveConcreteTypeExpr`) because
// `Jvm.Codegen`'s multi-file loader merges these files in name order and a
// file may only call a function already defined by an earlier-loaded file —
// `01_types.l` loads before `03_match.l`, so the single definition lives here
// (#5052; previously duplicated under two names since this file couldn't
// call forward into `03_match.l`'s copy).
//
// `Object` is reserved here too (#5843 JVM parity fix): `Lyric.Mono`
// defaults an imported generic's unpinned type parameter to the bare name
// `Object` when it specialises (mono.l's `singleSegPath("Object")` fill —
// see `typeExprToJvm`'s own `seg == "Object"` arm, D-progress-658, which
// already treats it as reserved "like Int / String"). Before this arm,
// `eagerlyResolveGenericArg` — the ONLY caller of this predicate that also
// rewrites a non-primitive bare `TRef` into a same-package marker — took
// the `else` branch for `Object` and guessed a phantom same-package class
// (`<pkg>/Object`), which the recorded generic arguments of a parameter then
// carried (#5956) into a monomorphized copy whose unpinned type param
// erased to `Object`: a later read of that param resolved the phantom
// class and printed/compared against its (nonexistent-at-runtime) class
// name instead of the real value, surfacing as a raw JVM-internal-name
// string (`Lyric/StdlibGenericMonoSelfTest/Object`) where a real value was
// expected. Leaving `Object` as a bare identifier here routes it back
// through `typeExprToJvm`'s existing reserved-`Object` arm instead.
//
// `UInt`/`ULong` are reserved here too (#6695): the SAME choke-point bug
// class as the `Object` fix above, but for the two unsigned integer
// primitives `typeExprToJvm` has mapped to `JInt`/`JLong` since #6661.
// Before this arm, a generic container instantiated over `UInt`/`ULong`
// (`List[UInt]`, `Option[ULong]`, …) hit `eagerlyResolveGenericArg`'s
// `else` branch — the ONLY caller that rewrites a non-primitive bare
// `TRef` into a same-package marker — and guessed a phantom class
// (`<pkg>/UInt`), which `resolveConcreteTypeExpr`/`sameTypeExprElemFallback`
// then propagated into a `checkcast`/type-argument slot expecting the real
// erased `int`/`long`: `NoClassDefFoundError` at class-load time, the exact
// #5843/#6660 failure mode this list already exists to close. `Short`/
// `UShort`/`UByte` are deliberately NOT listed: none has a real `PrimType`
// (`typechecker_types.l`), so a RANGE subtype over one now fails
// type-checking with T0091 (`Lyric.TypeChecker.isNumericPrimitiveName`,
// fixed alongside this entry, #6661 residual, docs/03 D-progress-840) —
// before that fix the same gate wrongly admitted all three, which is how
// this bug class was actually discovered: `type Age = UShort range 0 ..=
// 100` type-checked cleanly and then panicked THIS backend
// (`Jvm.Lowering.jvmVerifierTypeOfUnderlying`'s non-numeric-underlying
// defense-in-depth panic), not the generic-arg path this predicate gates.
// `Never` is likewise omitted: it parses directly to the structurally
// distinct `TNever` variant (never a `TRef` segment), so it can never
// reach this string-keyed predicate from real source.
pub func isPrimitiveTypeKeyword(seg: in String): Bool {
  seg == "Int" or seg == "Long" or seg == "Double" or seg == "Float" or seg == "Bool" or seg == "String" or
    seg == "Char" or
    seg == "Byte" or
    seg == "Nat" or
    seg == "Unit" or
    seg == "Object" or
    seg == "UInt" or
    seg == "ULong"
}

// Rewrite a single `retGenericArgs` `TypeExpr`'s bare, non-primitive `TRef`
// head into a "pre-resolved" marker: a single path segment holding the full
// slash-form JVM class name (`Shape` -> `IfaceRepro/Shape`, `Instant` ->
// `java/time/Instant`), resolved NOW against the DECLARING file's own
// `pkgName`/`externTypes` — this is the only point in the pipeline that has
// that context. A retained bare segment would otherwise be re-resolved later
// against the *caller's* context at a match site in a different file/package
// (#3613 follow-up: `Std.Time.parseOptInstant(): Option[Instant]`'s `Instant`
// resolved against a JVM self-test caller's own package produced a phantom
// class, `NoClassDefFoundError` at the `checkcast` #3613 emits). Lyric
// identifiers never contain `/`, so a single segment containing `/` is an
// unambiguous "already resolved" marker that `resolveConcreteTypeExpr` reads
// back directly, with no re-guessing against the caller's context.
// Recurses into `TGenericApp` args so a nested instantiation (`Option[Shape]`
// inside `Result[Option[Shape], String]`) carries its own pre-resolved args
// forward for a later nested match (#3613 nested-match follow-up, #4938).
func eagerlyResolveGenericArg(te: in TypeExpr, pkgName: in String, externTypes: in Map[String, String]): TypeExpr {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val seg = path.segments[0]
        if isPrimitiveTypeKeyword(seg) {
          te
        } else {
          val cls = match mapGet(externTypes, seg) {
            case Some(javaFqn) -> stripClrAritySuffix(javaFqn).replace(".", "/")
            case None -> pkgName + "/" + seg
          }
          val segs: List[String] = newList()
          segs.add(cls)
          TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = path.span)), span = te.span)
        }
      } else {
        te
      }
    }
    case TGenericApp(head, args) -> {
      val newArgs: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(inner) -> newArgs.add(TAType(ty = eagerlyResolveGenericArg(inner, pkgName, externTypes)))
          case TAValue(_) -> newArgs.add(args[i])
        }
        i = i + 1
      }
      TypeExpr(kind = TGenericApp(head = head, args = newArgs), span = te.span)
    }
    case TSlice(elem) -> {
      // A `slice[Elem]` instantiation carries its element forward pre-resolved
      // for the same reason a nested `TGenericApp` does: the consumer's
      // match-bind (`emitNormalizeErasedSlice` / `indexedElemClassOverride`,
      // #5570) must not re-guess `Elem` against the CALLER's package context.
      TypeExpr(kind = TSlice(element = eagerlyResolveGenericArg(elem, pkgName, externTypes)), span = te.span)
    }
    case TParen(inner) -> TypeExpr(
      kind = TParen(inner = eagerlyResolveGenericArg(inner, pkgName, externTypes)),
      span = te.span
    )
    case _ -> te
  }
}

// FuncCtx threads mutable state through expression and statement lowering.
// `slotTicker` and `labelTicker` are singleton lists whose `.count` is the
// current next-slot / next-label integer; `.add` advances them.
// One pending cleanup on `FuncCtx.deferStack`.
pub union DeferEntryJvm {
  // A `defer` or `finally` block, lowered again at each replay site.
  case DeferBlockJvm(block: Block)
  // `close()` the iterator held in local `itorSlot` when it is `AutoCloseable`:
  // a `for` loop over an `Iterable` left by `return` or by a labelled
  // `break`/`continue` to an enclosing loop (#7754, D143).
  case DeferCloseIterJvm(itorSlot: Int)
}

pub ref record FuncCtx {
  pkgName: String            // JVM path, e.g. "com/example/Hello"
  className: String            // host class for static methods
  slots: Map[String, Int]  // variable name → local slot
  types: Map[String, JvmType]  // variable name → JVM type
  slotTicker: List[Int]         // length = next slot index
  labelTicker: List[Int]         // length = next label index
  // Generator body context: when Some, EYield emits LYield; when None, EYield panics.
  genClass: Option[String]
  // Extern-type alias → Java FQN, e.g. "Math" → "java.lang.Math".
  externTypes: Map[String, String]
  // Auto-FFI resolution context for JDK class loading.
  autoFfi: AutoFfiCtx
  // Declared JVM return type of the function being lowered.  An explicit
  // `return e` coerces `e` to this type so the return value matches the
  // method descriptor (e.g. a plain Double literal narrows to Float).  JVoid
  // for void functions and hand-built / generator-internal contexts.
  retTy: JvmType
  // J2b closures (#2665): the package-shared accumulator of synthesised closure
  // classes.  An `ELambda` lowers to a `new <pkg>$Lambda$<n>` inner class that
  // implements the shared `<pkg>/Lyric$Lambda` functional interface
  // (`invoke([Ljava/lang/Object;)Ljava/lang/Object;`).  Each lowered closure is
  // appended here; `codegenPackageWithSigs` drains the list into `LPClosureClass`
  // package items (plus the one shared interface) after all functions are lowered.
  // The same list object is threaded through every `FuncCtx` of the package so
  // lambda-class names stay globally unique and no closure is lost.
  // `.count` doubles as the next `<pkg>$Lambda$<n>` index: `lowerLambda`
  // reserves its slot with a placeholder before lowering the body (nested
  // lambdas append to the same list) and overwrites it with the finished
  // closure.
  closureAcc: List[LClosure]
  // Lazy-emission set for the synthesised per-package static helpers (#4803):
  // the names of the helpers (`__lyricCount`, `__lyricCharAt`,
  // `__lyricToChar`, `__lyricToCharD`) some function in the package actually
  // emitted a call to, recorded via `markRuntimeHelper`.
  // `codegenPackageWithSigsSeeded` only adds a helper method to the package's
  // functions class when its name is present, so a package that never needs
  // one carries no dead code.  The same list object is threaded through every
  // `FuncCtx` of the package, mirroring `closureAcc`.
  usedRuntimeHelpers: List[String]
  // `out`/`inout` parameter bindings (#1763, D183), keyed by the parameter's
  // *value* slot (the slot `ctx.slots` maps the parameter name to): the slot
  // of the parameter's `Lyric$Ref$<K>` reference, and the place's type.  A
  // read of the value slot re-reads the place through the reference
  // (`emitLoadLocalReadThrough`) and an assignment writes the place through
  // it (`emitStoreLocalWriteThrough`).  Two parallel maps rather than a
  // `Map[Int, <record>]`, which the stage-0 bootstrap emitter mis-resolves
  // (see `ctors` above for the same hazard).  Both empty for functions with
  // no `out`/`inout` parameters.
  refParamSlot: Map[Int, Int]
  refParamElemType: Map[Int, JvmType]
  hoistedCellSlot: Map[String, Int]
  hoistedCellType: Map[String, JvmType]
  // Lexical-scope slot base (general shadowing fix, #5191): the `slotTicker`
  // high-water mark captured when the current nested block was entered (via
  // `enterBlockScope`).  `allocSlot` reuses an existing slot for a re-bound
  // name ONLY when that slot was allocated at or after this base — i.e. the
  // binding lives in the *current* block, so overwriting it is a safe
  // sequential rebind.  A name whose existing slot predates the base is a
  // binding from an *enclosing* scope; shadowing it must get a FRESH slot so
  // the enclosing binding's still-live value is never clobbered, and
  // `exitBlockScope` restores the outer name→slot mapping on block exit.  0 at
  // function entry (no enclosing block); saved/restored through `BlockScope`.
  // No default per the JVM-codegen no-defaulted-field rule; initialised `0` at
  // every construction site.
  var scopeBase: Int
  // Per-function scope undo log (general shadowing fix, #5191).  `allocSlot`
  // pushes each re-bound name's prior slot/type here via `recordScopeUndo`;
  // `exitBlockScope` replays entries back to the entering block's mark to restore
  // enclosing bindings a nested block shadowed (and drop names the block
  // introduced).  A change log rather than a whole-map snapshot — see
  // `BlockScope`.  No default per the no-defaulted-field rule; initialised
  // `newList()` at every construction site.
  scopeUndo: List[ScopeUndo]
  // #7695: the ENCLOSING generic type's own type-parameter names (a generic
  // record/union method's `Box[T]` -> `["T"]`), so a BODY-local `val`/`var`/`let`
  // annotation that bare-names one of them (`var x: T`, `val y: List[T]`)
  // erases to `Object` — the same `typeExprToJvmErasedExtern` erasure
  // `lowerRecordMethod` already applies to the method's own params/return —
  // instead of resolving `T` as a nonexistent in-package class
  // (`NoClassDefFoundError: <pkg>/T` at run time; the method's own
  // params/return/fields were already correct, only body-local annotations
  // were missed).  Empty for every non-generic-method context (top-level
  // functions, non-generic methods, generators, wire-binding inits) — same
  // "no reachable typeParams" default `aliasTargets` documents above.  No
  // default per the JVM-codegen no-defaulted-field rule; initialised
  // `newList()` at every construction site except `lowerRecordMethod`'s and
  // `lowerImplMethod`'s (an impl for a generic target, #7704), which pass
  // their own type parameters through.
  typeParams: List[String]
}

// A saved lexical scope (general shadowing fix, #5191).  A `{ … }` block is a
// lexical scope: `enterBlockScope` records the current slot high-water mark (into
// `scopeBase`) and the length of the per-function scope undo log; `exitBlockScope`
// replays the log entries pushed during the block (innermost binding first) to
// restore every enclosing name→slot / name→type mapping the block's `val`/`var`
// bindings overwrote, and drops names the block introduced.
//
// This is a CHANGE LOG (single-key map ops only via `recordScopeUndo`), NOT a
// whole-map `mapEntries` snapshot: the snapshot form both mis-monomorphised under
// the pinned F# stage-0 mint (nested-generic entry types) and, once compiled,
// corrupted the codegen dictionaries at runtime during its whole-map enumeration.
// The change log touches `slots`/`types` exactly the single-key way `allocSlot`
// already does.  The slot ticker is NOT rolled back: inner slots stay allocated
// (dead after the block) so a slot never carries two verifier types across the
// method's single uniform StackMapTable frame.
//
// `priorCellSlot`/`priorCellType` carry the name's `hoistedCellSlot`/
// `hoistedCellType` entry (#8201): a closure-captured `var` lives in a heap
// cell keyed by bare name, and every read and write looks that map up before
// the slot map, so a nested block's binding of the same name must hide the
// enclosing cell and the block's exit must bring it back.
pub record ScopeUndo {
  name: String
  priorSlot: Option[Int]
  priorType: Option[JvmType]
  priorCellSlot: Option[Int]
  priorCellType: Option[JvmType]
}

// Record `name`'s current slot/type binding on the scope undo log BEFORE
// `allocSlot` rebinds it, so `exitBlockScope` can restore the enclosing binding
// (or drop the name if it was newly introduced in the block).  The new binding
// hides any enclosing heap cell of the name; a binding that is itself a hoisted
// `var` adds its own cell after `allocSlot` returns (#8201).
pub func recordScopeUndo(ctx: in FuncCtx, name: in String): Unit {
  val priorSlot: Option[Int] = mapGet(ctx.slots, name)
  val priorType: Option[JvmType] = mapGet(ctx.types, name)
  val priorCellSlot: Option[Int] = mapGet(ctx.hoistedCellSlot, name)
  val priorCellType: Option[JvmType] = mapGet(ctx.hoistedCellType, name)
  ctx.scopeUndo.add(
    ScopeUndo(
      name = name,
      priorSlot = priorSlot,
      priorType = priorType,
      priorCellSlot = priorCellSlot,
      priorCellType = priorCellType
    )
  )
  if ctx.hoistedCellSlot.containsKey(name) {
    ctx.hoistedCellSlot.remove(name)
  }
  if ctx.hoistedCellType.containsKey(name) {
    ctx.hoistedCellType.remove(name)
  }
}

// Allocate a fresh label like "L0", "L1", …
pub func freshLabel(ctx: in FuncCtx): String {
  val n = ctx.labelTicker.count
  ctx.labelTicker.add(0)
  "L" + toString(n)
}

// Assign the next JVM local slot to `name` with type `ty`.
// Long and Double occupy two consecutive slots; all others occupy one.
// Returns the assigned slot.
//
// Re-binding a name (a shadowed local, or a repeated catch/test binding) allocates a fresh slot and overwrites the mapping, reusing the existing slot when the verifier type matches so `max_locals` stays lean (#1682).
pub func allocSlot(ctx: in FuncCtx, name: in String, ty: in JvmType): Int {
  // Log `name`'s prior binding so an enclosing scope's mapping is restored when
  // the current block exits (general shadowing fix, #5191).
  recordScopeUndo(ctx, name)
  val width = jvmTypeSlotWidth(ty)
  match mapGet(ctx.slots, name) {
    case Some(existing) -> {
      val prevTy = match mapGet(ctx.types, name) { case Some(t) -> t; case None -> ty }
      // Reuse the slot only when (a) it was allocated in the CURRENT block scope
      // (`existing >= ctx.scopeBase`) — reusing a slot from an enclosing scope
      // would clobber that still-live binding's value (the general shadowing bug,
      // #5191) — AND (b) old and new bindings frame as the same verifier type, not
      // merely the same width: a slot carrying two verifier types (a Double then a
      // Long match-arm binding) makes the join frame unmergeable.  A shadow of an
      // enclosing binding falls through to a fresh slot; `exitBlockScope` restores
      // the enclosing name→slot mapping when the block ends.
      if existing >= ctx.scopeBase and sameFrameSlotType(prevTy, ty) {
        ctx.types.remove(name)
        ctx.types.add(name, ty)
        return existing
      }
      ctx.slots.remove(name)
    }
    case None -> {
    }
  }
  val slot = ctx.slotTicker.count
  ctx.slots.add(name, slot)
  if ctx.types.containsKey(name) {
    ctx.types.remove(name)
  }
  ctx.types.add(name, ty)
  // Advance the ticker.
  ctx.slotTicker.add(0)
  if width == 2 {
    ctx.slotTicker.add(0)
  }
  slot
}

// True when two JVM types share a StackMapTable verifier slot type (mirrors Jvm.Lowering.jvmToVerifier, no cross-package dep): int-likes share; Float/Long/Double/refs/arrays need exact matches.
func sameFrameSlotType(a: in JvmType, b: in JvmType): Bool {
  match a {
    case JInt -> isIntLikeFrame(b)
    case JBoolean -> isIntLikeFrame(b)
    case JByte -> isIntLikeFrame(b)
    case JChar -> isIntLikeFrame(b)
    case JShort -> isIntLikeFrame(b)
    case JFloat -> match b { case JFloat -> true; case _ -> false }
    case JLong -> match b { case JLong -> true; case _ -> false }
    case JDouble -> match b { case JDouble -> true; case _ -> false }
    case JVoid -> match b { case JVoid -> true; case _ -> false }
    case JRef(ca) -> match b { case JRef(cb) -> ca == cb; case _ -> false }
    case JArray(ea) -> match b { case JArray(eb) -> sameFrameSlotType(ea, eb); case _ -> false }
  }
}

func isIntLikeFrame(t: in JvmType): Bool {
  match t {
    case JInt -> true
    case JBoolean -> true
    case JByte -> true
    case JChar -> true
    case JShort -> true
    case _ -> false
  }
}

// Slot width in JVM local-variable units: 2 for `JLong`/`JDouble`, 1 for
// everything else.  Mirrors ECMA JVMS §2.6.1.
func jvmTypeSlotWidth(ty: in JvmType): Int {
  match ty {
    case JLong -> 2
    case JDouble -> 2
    case _ -> 1
  }
}

// Look up the slot assigned to `name`.
pub func lookupSlot(ctx: in FuncCtx, name: in String): Option[Int] {
  mapGet(ctx.slots, name)
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Type mapping.
// ─────────────────────────────────────────────────────────────────────────────
// Return the last segment of a ModulePath.
func lastSegment(path: in ModulePath): String {
  val n = path.segments.count
  if n == 0 {
    return ""
  }
  path.segments[n - 1]
}

// The JVM classfile method name for a dot-named function (`func
// TypeName.member(...)`, written by hand or synthesised by `@generate`/
// `@derive`) — every such function is emitted as a STATIC method on the
// declaring package's shared host class, so two different types' same-named
// members (`Point.fromJson`/`Color.fromJson`, or two hand-written
// `A.create`/`B.create` with identical parameter lists) would otherwise
// collide on one bare method name and descriptor (`ClassFormatError:
// Duplicate method name`, #7501). Mangling the type into the name — JVMS
// §4.2.2 forbids a literal `.` in an unqualified name, so `$` is used
// instead, matching this backend's existing union-case-class convention
// (`Type$Case`, `lowerFuncScoped`'s companion doc comment) — keeps every
// dot-named function's classfile name unique per (type, member) pair.
//
// Called ONLY at registration time (`lowerFuncScoped`'s own definition-site
// computation, and every `JvmFuncSig` construction site that registers a
// dot-named IFunc — `collectFileSigsSeeded`'s `IFunc` arm,
// `collectDeriveFreeSigs`), which is also where the result is stashed as
// `JvmFuncSig.jvmMethodName` — see that field's own doc comment for why a
// CALL SITE must never recompute or guess this name (a synthesised per-type
// static that shares this exact `TypeName.member` lookup shape, but lives
// on its own dedicated class, is never mangled, and only the registration
// site reliably knows which case it is).
pub func jvmDotMethodName(typeName: in String, memberName: in String): String {
  typeName + "$" + memberName
}

// As `jvmDotMethodName`, but taking an already-dotted `decl.name`
// ("TypeName.member") and splitting it at the last `.` first. Returns
// `declName` unchanged when it carries no dot (a defensive fallback — every
// call site here is already gated on a dot being present, e.g.
// `isDeriveFreeName`/`lastIndexOf(decl.name, ".") -> Some(_)`).
pub func jvmDotMethodNameFromDeclName(declName: in String): String {
  match lastIndexOf(declName, ".") {
    case Some(dotIdx) -> {
      val typeName = declName.substring(0, dotIdx)
      val memberName = declName.substring(dotIdx + 1, declName.length - dotIdx - 1)
      jvmDotMethodName(typeName, memberName)
    }
    case None -> declName
  }
}

// Join path segments with a separator.
func joinSegments(segs: in List[String], sep: in String): String {
  var result = ""
  var i = 0
  while i < segs.count {
    if i > 0 {
      result = result + sep
    }
    result = result + segs[i]
    i = i + 1
  }
  result
}

// For a multi-segment `ModulePath` (`Helper.Sub.JList` — the flattened form
// `Lyric.AliasRewriter` produces for `import X as Y` + `Y.Type`, or a literal
// dotted reference), the package-qualified extern-type key
// (`<owningPkgDotted>.<shortName>`) that `Jvm.Bridge.externSeedForFile` seeds
// alongside the bare short-name key.  `None` for a single-segment (bare,
// unqualified) path — see `typeExprToJvmExtern` (#6338).
func qualifiedExternKey(path: in ModulePath): Option[String] {
  if path.segments.count < 2 {
    return None
  }
  Some(value = dottedPathOfSegments(path.segments))
}

// Collect the type-parameter names from an optional `GenericParams` list, so a
// declaration's generic params (e.g. `T`, `E` of `Result[T, E]`) can be erased
// to `java/lang/Object` rather than mis-resolved to a non-existent class.
pub func genericParamNames(g: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match g {
    case Some(gp) -> {
      var i = 0
      while i < gp.params.count {
        match gp.params[i] {
          case GPType(name, _) -> names.add(name)
          case GPValue(name, _, _) -> names.add(name)
        }
        i = i + 1
      }
    }
    case None -> ()
  }
  names
}

// As `typeExprToJvmErased`, but resolving extern-type aliases (a record field
// typed by an IMPORTED extern type — `FileStat.modifiedAt: FileTime` — must
// carry the real JVM class, not the in-package `<pkg>/<name>` guess).
pub func typeExprToJvmErasedExtern(
  te: in TypeExpr,
  pkgName: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): JvmType {
  match te.kind {
    case TRef(path) -> {
      val seg = lastSegment(path)
      if listContains(typeParams, seg) {
        JRef(className = "java/lang/Object")
      } else {
        typeExprToJvmExtern(te, pkgName, externTypes)
      }
    }
    case TParen(inner) -> typeExprToJvmErasedExtern(inner, pkgName, typeParams, externTypes)
    // D1521: a `slice[T]` over a type parameter is an `Object` slot, a `byte[]` or an `Object[]` at run time.
    case TSlice(el) -> if isTypeParamExpr(el, typeParams) {
      JRef(className = "java/lang/Object")
    } else {
      typeExprToJvmExtern(te, pkgName, externTypes)
    }
    case _ -> typeExprToJvmExtern(te, pkgName, externTypes)
  }
}

// The primitive array element of a `slice[el]` on the JVM when `el` names a scalar (D1521, D1524): `slice[Byte]` is a `byte[]`, `slice[Int]`
// and `slice[UInt]` an `int[]`, `slice[Long]`, `slice[ULong]` and `slice[Nat]` a `long[]`, `slice[Double]`, `slice[Float]`, `slice[Bool]` and
// `slice[Char]` a `double[]`, `float[]`, `boolean[]` and `char[]`; the rule `Jvm.TirLower.slicePrimElemOf` states over the typed IR.  Any other
// element (a record, a `String`, a type parameter) has none: its slice is the `Object[]` of boxed elements.
pub func slicePrimElemOfTypeExpr(te: in TypeExpr): Option[JvmType] {
  match te.kind {
    case TRef(path) -> if path.segments.count != 1 {
      None
    } else {
      val seg = lastSegment(path)
      if seg == "Byte" {
        Some(value = JByte)
      } else if seg == "Int" or seg == "UInt" {
        Some(value = JInt)
      } else if seg == "Long" or seg == "ULong" or seg == "Nat" {
        Some(value = JLong)
      } else if seg == "Double" {
        Some(value = JDouble)
      } else if seg == "Float" {
        Some(value = JFloat)
      } else if seg == "Bool" {
        Some(value = JBoolean)
      } else if seg == "Char" {
        Some(value = JChar)
      } else {
        None
      }
    }
    case TParen(inner) -> slicePrimElemOfTypeExpr(inner)
    case _ -> None
  }
}

// Whether `te` names one of the type parameters `typeParams`.
pub func isTypeParamExpr(te: in TypeExpr, typeParams: in List[String]): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and listContains(typeParams, lastSegment(path))
    case TParen(inner) -> isTypeParamExpr(inner, typeParams)
    case _ -> false
  }
}

// As `typeExprToJvmErasedExtern`, but ALSO resolving a bare `TGenericApp` head
// that names a record/union declared in THIS FILE (`localTypeNames`) to its
// raw erased class (`<pkgName>/<Head>`), mirroring Java's own raw-type erasure
// instead of the universal `java/lang/Object` `typeExprToJvm`'s `TGenericApp`
// arm otherwise falls back to (#4870).
//
// Without this, a generic union case field typed as ANOTHER generic
// instantiation using the enclosing type parameter (`Branch(left: Box[T], …)`
// inside `union Tree[T]`) registered — and was actually EMITTED, since
// `lowerRecord`/`lowerUnion` call the identical erasure helper — as
// `Ljava/lang/Object;`.  A match-bound field of a truly erased type parameter
// (`Ok(value: T)`) is CORRECTLY `Object` (no reified generics on the JVM,
// docs/44 M-1); but `Box[T]` is not itself a type parameter — it is a
// concrete, locally-declared generic record, and Java's own raw-type erasure
// resolves such a reference to the RAW CLASS (`Box`, type args erased), not
// `Object`.  Binding the field's raw class lets a subsequent field read
// (`r.item`) resolve through the ordinary (non-erased) member-access path
// instead of the erased-`Object` bundle-wide fallback.
//
// Scoped to same-FILE declarations only (mirrors `recordRetClassOf`'s
// `localRecordNames`, #6399): resolving a cross-package generic type (e.g. a
// bare `Result`/`Option` used unqualified) would require knowing its
// DECLARING package, which this per-file pass does not have — guessing wrong
// would silently corrupt an otherwise-working cross-package field. Those stay
// on the pre-existing `Object` erasure fallback.
pub func typeExprToJvmErasedExternL(
  te: in TypeExpr,
  pkgName: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
  localTypeNames: in Map[String, Bool],
): JvmType {
  unitStorageType(typeExprToJvmErasedExternLRaw(te, pkgName, typeParams, externTypes, localTypeNames))
}

/// Whether a type argument holds a scalar whose meaning its runtime carrier does not tell (`UInt`, `ULong`, `Char`, `Byte`), at any
/// depth: the written form of `Lyric.Tir.Mono`'s divergence test.
func hasDivergentTypeArg(args: in List[TypeArg]): Bool {
  for a in args {
    match a {
      case TAType(te) -> if hasDivergentTypeExpr(te) { return true }
      case TAValue(_) -> ()
    }
  }
  false
}

func hasDivergentTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> {
      val seg = lastSegment(path)
      seg == "UInt" or seg == "ULong" or seg == "Char" or seg == "Byte"
    }
    case TGenericApp(_, args) -> hasDivergentTypeArg(args)
    case TParen(inner) -> hasDivergentTypeExpr(inner)
    case TNullable(inner) -> hasDivergentTypeExpr(inner)
    case TSlice(el) -> hasDivergentTypeExpr(el)
    case TArray(_, el) -> hasDivergentTypeExpr(el)
    case TTuple(els) -> {
      for el in els {
        if hasDivergentTypeExpr(el) {
          return true
        }
      }
      false
    }
    case _ -> false
  }
}

func typeExprToJvmErasedExternLRaw(
  te: in TypeExpr,
  pkgName: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
  localTypeNames: in Map[String, Bool],
): JvmType {
  match te.kind {
    case TGenericApp(head, targs) -> {
      val isBareLocal = head.segments.count == 1 and localTypeNames.containsKey(head.segments[0])
      if isBareLocal and hasDivergentTypeArg(targs) {
        // The value may be an instance class of its own (D1540), which is not the raw class, so the slot is `Object` (#10291).
        JRef(className = "java/lang/Object")
      } else if isBareLocal {
        JRef(className = pkgName + "/" + head.segments[0])
      } else {
        typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
      }
    }
    case TParen(inner) -> typeExprToJvmErasedExternLRaw(inner, pkgName, typeParams, externTypes, localTypeNames)
    case _ -> typeExprToJvmErasedExtern(te, pkgName, typeParams, externTypes)
  }
}

func closureRetTypeOfTe(
  te: in TypeExpr,
  owner: in String,
  typeParams: in List[String],
  externTypes: in Map[String, String],
): Option[JvmType] {
  match te.kind {
    case TParen(inner) -> closureRetTypeOfTe(inner, owner, typeParams, externTypes)
    case TFunction(_, innerRet) -> Some(value = typeExprToJvmErasedExtern(innerRet, owner, typeParams, externTypes))
    case _ -> None
  }
}

// Same-file generic-record return-class recovery (#6399): resolve `retOpt`
// to `Some("<owner>/<RecordName>")` when it is a bare `TGenericApp` naming a
// record declared in THIS file (`localRecordNames`), so a direct field read
// on a plain function's call result (`func makeBox(n: Int): Box[Int]`
// followed by `makeBox(5).value`) need not fall through the erased-Object
// field-read fallback's bundle-wide `field:<name>` registry — a lookup that
// can silently collide with an unrelated type's same-named field (the exact
// `NoClassDefFoundError: Std/Http/Url` shape #6399 reports, since `Std.Http.
// Url` happens to be the first-registered opaque type with a `value` field
// anywhere in the stdlib import closure). `List`/`Map` never appear in
// `localRecordNames` (they are not user records) so need no separate
// exclusion. Anything not locally declared — including a cross-package
// generic type such as `Std.Core.Option`/`Result` — returns `None`:
// resolving those would require knowing their DECLARING package, which this
// per-file pass does not have, and guessing wrong would silently corrupt an
// otherwise-working cross-package call. `None` is the safe pre-existing
// erasure-to-`Object` fallback (#3044) for every such case.
// The head path of a generic-instantiation return type (see
// `JvmFuncSig.recordRetHead`); empty for any other shape.
pub func recordRetHeadOf(retOpt: in Option[TypeExpr]): List[String] {
  match retOpt {
    case Some(te) -> match te.kind {
      case TGenericApp(head, _) -> head.segments
      case TParen(inner) -> recordRetHeadOf(Some(value = inner))
      case _ -> newList()
    }
    case None -> newList()
  }
}

// The built-in `Task[T]` spawn handle (docs/68) is a `Future`, never
// `Std.Task`'s JVM kernel `record Task` (non-generic, so `Task[X]` cannot
// mean it).  The bundle-wide bare ctor key `Task` holds that record, so a
// `Task[X]` application must not resolve to it.  A user-declared generic
// `Task` record resolves to its own class and is untouched.
pub func kernelTaskRecordClass(): String {
  "Std/Task/Task"
}

// Unlike the MSIL `builtinTaskHeadMsil` there is no scope check here: the JVM
// side only drops a resolution that is exactly the kernel's non-generic record
// (`dropKernelTaskRecordClass`), so a user's own `Task` record, whatever its
// arity, resolves to a different class and is never affected.
func isBuiltinTaskApp(head: in ModulePath, argCount: in Int): Bool {
  head.segments.count == 1 and head.segments[0] == "Task" and argCount == 1
}

pub func dropKernelTaskRecordClass(cls: in Option[String]): Option[String] {
  match cls {
    case Some(c) -> {
      if c == kernelTaskRecordClass() {
        return None
      }
      cls
    }
    case None -> None
  }
}

// True when an extern/import alias resolution of a `Task[X]` application names
// `Std.Task`'s kernel record (dotted or slashed), which a built-in handle never is.
func isKernelTaskRecordFqn(head: in ModulePath, argCount: in Int, fqn: in String): Bool {
  isBuiltinTaskApp(head, argCount) and fqn.replace(".", "/") == kernelTaskRecordClass()
}

func dropKernelTaskRecord(head: in ModulePath, argCount: in Int, cls: in Option[String]): Option[String] {
  if isBuiltinTaskApp(head, argCount) {
    return dropKernelTaskRecordClass(cls)
  }
  cls
}

func recordRetClassOfTe(te: in TypeExpr, owner: in String, localRecordNames: in Map[String, Bool]): Option[String] {
  match te.kind {
    case TParen(inner) -> recordRetClassOfTe(inner, owner, localRecordNames)
    case TGenericApp(head, _) -> {
      if head.segments.count == 1 {
        val seg = head.segments[0]
        if localRecordNames.containsKey(seg) {
          Some(value = owner + "/" + seg)
        } else {
          None
        }
      } else {
        None
      }
    }
    case _ -> None
  }
}

func recordRetClassOfBundleTe(
  te: in TypeExpr,
  owner: in String,
  ctorReg: in Map[String, String],
  externTypes: in Map[String, String],
): Option[String] {
  match te.kind {
    case TParen(inner) -> recordRetClassOfBundleTe(inner, owner, ctorReg, externTypes)
    // A bare single-segment head naming a same-file/imported `extern type`
    // (e.g. `JDict[K, V] = "java.util.concurrent.ConcurrentHashMap"`) is
    // NEVER a Lyric record, regardless of what `ctorReg`'s bundle-wide bare
    // key happens to hold — checked BEFORE consulting `ctorReg` at all, or
    // an unrelated, differently-packaged record sharing the same bare name
    // (e.g. an unrelated `record JDict`) silently wins the bare-key lookup
    // and the extern-typed function gets a bogus `checkcast` to that
    // record's class, producing a `ClassCastException` at runtime — a real
    // regression this exact fix closes (see the decision log).
    case TGenericApp(head, targs) -> {
      if head.segments.count == 1 and externTypes.containsKey(head.segments[0]) {
        None
      } else {
        dropKernelTaskRecord(head, targs.count, recordRetClassOfBundleHead(head, owner, ctorReg))
      }
    }
    // `Lyric.Mono`'s monomorphizer can rewrite a specialised function's
    // return type to a BARE `TRef` (type args substituted away entirely,
    // since a specialisation has no generic params of its own left to
    // apply them to) rather than keeping the `TGenericApp` shape — handle
    // both so a mono-specialised copy of a cross-package generic function
    // (#6929) resolves the same way its unspecialised original does.
    case TRef(path) -> {
      // A reserved type keyword (`Unit`, `Int`, `String`, ...) always names the
      // built-in type, never a constructor that shares its spelling: a union
      // case `Unit` registers the bare ctor key `Unit`, and resolving the
      // `Unit` return type through it made the call site `checkcast` a void
      // result to the case class (J008 stackmap underflow).
      if path.segments.count == 1 and (isPrimitiveTypeKeyword(path.segments[0]) or externTypes.containsKey(path.segments[0])) {
        None
      } else {
        recordRetClassOfBundleHead(path, owner, ctorReg)
      }
    }
    case _ -> None
  }
}

// Shared by `recordRetClassOfBundleTe`'s `TGenericApp`/`TRef` arms: resolve
// a type reference's `ModulePath` head to its constructible class, either a
// bare single-segment name (via the owner-scoped-first `ctorClassForBundle`
// fallback) or a package-QUALIFIED name (`EntryPkg.Entry`, the idiomatic
// cross-package spelling) via the same DOTTED-qualified key `addCtorKeys`
// (`06_items.l`) already registers for every constructible type.
func recordRetClassOfBundleHead(head: in ModulePath, owner: in String, ctorReg: in Map[String, String]): Option[String] {
  if head.segments.count == 1 {
    ctorClassForBundle(ctorReg, owner, head.segments[0])
  } else {
    mapGet(ctorReg, joinSegments(head.segments, "."))
  }
}

// The class `name` constructs as seen from `owner`: the owner's own
// declaration first, then the bundle-wide bare name. Used at
// signature-collection time (#6929).
func ctorClassForBundle(ctorReg: in Map[String, String], owner: in String, name: in String): Option[String] {
  match mapGet(ctorReg, owner + "::" + name) {
    case Some(cls) -> Some(value = cls)
    case None -> mapGet(ctorReg, name)
  }
}

// Drop a CLR-convention arity suffix (`` `N ``) from a host type name: the
// parser canonicalises a GENERIC `extern type` alias's host name to
// `Name`<arity>` for the MSIL backend's TypeRef encoding, but a JVM binary
// name never carries one (#5458).
pub func stripClrAritySuffix(fqn: in String): String {
  var i = 0
  while i < fqn.length {
    if charAtOrReplacement(fqn, i) == '`' {
      return fqn.substring(0, i)
    }
    i = i + 1
  }
  fqn
}

// Map a Lyric TypeExpr to a JvmType, resolving an `extern type` alias (e.g.
// `JBAOS` -> `java/io/ByteArrayOutputStream`) via `externTypes` instead of the
// same-package `<pkg>/<name>` fallback `typeExprToJvm` would pick (#3334).
pub func typeExprToJvmExtern(te: in TypeExpr, pkgName: in String, externTypes: in Map[String, String]): JvmType {
  match te.kind {
    case TRef(path) -> {
      // A multi-segment path resolves through its package-qualified key
      // FIRST, bypassing the bare short-name key entirely: the bare key may
      // have been shadowed by a same-short-name LOCAL type declared in the
      // caller's own package (`ownAwareExternTypes`'s #5976 collision
      // override, correct only for a BARE unqualified reference) — a
      // qualified reference names its owning package explicitly and can
      // never legitimately mean a local type (#6338).
      match qualifiedExternKey(path) {
        case Some(qk) -> {
          match mapGet(externTypes, qk) {
            case Some(javaFqn) -> return JRef(className = stripClrAritySuffix(javaFqn).replace(".", "/"))
            case None -> ()
          }
        }
        case None -> ()
      }
      match mapGet(externTypes, lastSegment(path)) {
        case Some(javaFqn) -> JRef(className = stripClrAritySuffix(javaFqn).replace(".", "/"))
        case None -> typeExprToJvm(te, pkgName)
      }
    }
    case TGenericApp(head, targs) -> {
      // A GENERIC `extern type` alias (`JvmConcurrentDict[K, V] =
      // "java.util.concurrent.ConcurrentHashMap"`) parses as TGenericApp, so
      // the TRef arm never resolved it and every value of the alias erased to
      // `Object` — auto-FFI then had no receiver class to resolve
      // `dict.get(key)` against and the whole package failed codegen (#5458).
      // The JVM has no reified generics: the alias resolves to its raw host
      // class, type args erased.  The parser canonicalises a generic alias's
      // host name with the CLR arity suffix (`ConcurrentHashMap`2`, needed by
      // MSIL) — strip it, it is meaningless in a JVM binary name.  The bare
      // `List`/`Map` heads stay reserved for the built-in ArrayList/HashMap
      // mapping exactly as in `typeExprToJvm`'s own TGenericApp arm.
      val hseg = lastSegment(head)
      val isBareBuiltin = head.segments.count == 1 and (hseg == "List" or hseg == "Map")
      if isBareBuiltin {
        typeExprToJvm(te, pkgName)
      } else {
        // Package-qualified alias-extern generic head first — same #6338
        // rationale as the TRef arm above.
        match qualifiedExternKey(head) {
          case Some(qk) -> {
            match mapGet(externTypes, qk) {
              case Some(javaFqn) -> {
                if not isKernelTaskRecordFqn(head, targs.count, javaFqn) {
                  return JRef(className = stripClrAritySuffix(javaFqn).replace(".", "/"))
                }
              }
              case None -> ()
            }
          }
          case None -> ()
        }
        match mapGet(externTypes, hseg) {
          case Some(javaFqn) -> {
            if isKernelTaskRecordFqn(head, targs.count, javaFqn) {
              typeExprToJvm(te, pkgName)
            } else {
              JRef(className = stripClrAritySuffix(javaFqn).replace(".", "/"))
            }
          }
          case None -> typeExprToJvm(te, pkgName)
        }
      }
    }
    case TParen(inner) -> typeExprToJvmExtern(inner, pkgName, externTypes)
    case _ -> typeExprToJvm(te, pkgName)
  }
}

// Map a Lyric TypeExpr to a JvmType.
pub func typeExprToJvm(te: in TypeExpr, pkgName: in String): JvmType {
  match te.kind {
    case TUnit -> JVoid
    case TNever -> JVoid
    case TRef(path) -> {
      val seg = lastSegment(path)
      if seg == "Int" {
        JInt
      } else if seg == "Long" {
        JLong
      } else if seg == "Nat" {
        // `Nat` (non-negative Long, docs/01 §2 "Nat") has no distinct JVM
        // representation — it erases to `long`, same as `Long`. Without this
        // arm a `Nat`-typed parameter/return/field fell through to "user
        // type in the same package" (`JRef(pkgName + "/Nat")`), mismatching
        // any real consumer signature at a package boundary.
        JLong
      } else if seg == "Double" {
        JDouble
      } else if seg == "Float" {
        JFloat
      } else if seg == "Bool" {
        JBoolean
      } else if seg == "String" {
        JRef(className = "java/lang/String")
      } else if seg == "Char" {
        JChar
      } else if seg == "Byte" {
        JByte
      } else if seg == "UInt" {
        // `UInt` (32-bit unsigned, docs/01 §2.1) has no distinct JVM
        // primitive — it erases to the same two's-complement `int` an `Int`
        // uses (#6661); unsigned-aware comparison/arithmetic is the
        // consuming codegen's responsibility (see
        // `Jvm.Lowering.LDistinctType.isUnsigned` for the range-subtype
        // bounds-check case). Without this arm a `UInt`-typed
        // parameter/return/field/range-subtype-underlying fell through to
        // "user type in the same package" (`JRef(pkgName + "/UInt")`), a
        // nonexistent class (`NoClassDefFoundError` at link time).
        JInt
      } else if seg == "ULong" {
        // `ULong` (64-bit unsigned) mirrors `UInt`: erases to the same `long`
        // an `Int64`-width `Long` uses (#6661).
        JLong
      } else if seg == "Unit" {
        JVoid
      } else if seg == "Object" {
        // Mono's unconstrained-generic defaulting substitutes the bare name
        // `Object` (D-progress-658); without this arm it resolved as a
        // same-package user type (`<pkg>/Object`) and every specialised
        // signature referencing it failed class-load with
        // NoClassDefFoundError.  Reserved like `Int` / `String` above.
        JRef(className = "java/lang/Object")
      } else {
        // User-defined type in the same package.
        JRef(className = pkgName + "/" + seg)
      }
    }
    // D1521, D1524: a slice of a scalar is its primitive array; any other slice is the `Object[]` of boxed elements.
    case TSlice(el) -> match slicePrimElemOfTypeExpr(el) {
      case Some(p) -> JArray(elem = p)
      case None -> JArray(elem = JRef(className = "java/lang/Object"))
    }
    case TGenericApp(head, _) -> {
      // `List[T]` / `Map[K, V]` map to their concrete runtime class (`newList()` →
      // `ArrayList`, `newMap()` → `HashMap`) rather than generic-erased `Object`, so
      // instance dispatch (`xs.add(...)`) resolves through auto-FFI.  Restricted to
      // the bare unqualified spelling so a package-qualified user type `MyPkg.List[T]`
      // is never mis-mapped — `List` / `Map` are reserved here as the `TRef` arm
      // reserves `Int` / `String`.  All other generic heads erase to `Object`.
      val isBare = head.segments.count == 1
      val seg = lastSegment(head)
      if isBare and seg == "List" {
        JRef(className = "java/util/ArrayList")
      } else if isBare and seg == "Map" {
        JRef(className = "java/util/HashMap")
      } else if isBare and seg == "NativePtr" {
        // A C pointer crosses the foreign-function boundary as its address
        // (D158); `MemorySegment` conversion happens only at the downcall.
        JLong
      } else {
        JRef(className = "java/lang/Object")
      }
    }
    case TNullable(_) -> JRef(className = "java/lang/Object")
    case TTuple(_) -> JRef(className = "java/lang/Object")
    case TFunction(_, _) -> JRef(className = "java/lang/Object")
    // `array[N, T]` is an `ArrayList` on this target (D167), as `List[T]` is,
    // except that one of a primitive element is the typed Java array
    // (`int[]`, `float[]`, ...), which holds its elements unboxed (#8041).
    case TArray(_, element) -> if primitiveArrayElement(element) {
      JArray(elem = typeExprToJvm(element, pkgName))
    } else {
      JRef(className = "java/util/ArrayList")
    }
    // A range subtype's runtime representation is its underlying primitive
    // (e.g. `Nat range 0 ..= 1000000` is really a `long`, a `Long`-backed
    // range is a `long`) — recurse into the underlying `TRef` rather than
    // hardcoding `JInt`, which silently mis-encoded any non-`Int`-backed
    // range subtype's parameter/return/field (mirrors the MSIL
    // `typeExprToMsilCtx` `TRefined` arm, `msil/codegen.l:5378`).
    case TRefined(underlying, _) -> typeExprToJvm(TypeExpr(kind = TRef(path = underlying), span = te.span), pkgName)
    case TParen(inner) -> typeExprToJvm(inner, pkgName)
    case TSelf -> JRef(className = "java/lang/Object")
    case TError -> JRef(className = "java/lang/Object")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3b. Unsigned-operand tracking (#6748).
// ─────────────────────────────────────────────────────────────────────────────
// True when `te` names `UInt`/`ULong` — the two Lyric primitives with no
// distinct JVM representation (`typeExprToJvm`'s `UInt -> JInt` / `ULong ->
// JLong` arms).  A range subtype declared directly over one of them
// (`TRefined`) counts too, mirroring `typeExprToJvm`'s own `TRefined` arm —
// its underlying representation is exactly its base type's.
pub func isUnsignedTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> {
      val seg = lastSegment(path)
      seg == "UInt" or seg == "ULong"
    }
    case TRefined(underlying, _) -> {
      val seg = lastSegment(underlying)
      seg == "UInt" or seg == "ULong"
    }
    case TParen(inner) -> isUnsignedTypeExpr(inner)
    case _ -> false
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Load / store / return helpers.
// ─────────────────────────────────────────────────────────────────────────────
pub func emitLoad(insns: in List[LInsn], slot: in Int, ty: in JvmType): Unit {
  match ty {
    case JLong -> insns.add(LLload(slot = slot))
    case JDouble -> insns.add(LDload(slot = slot))
    case JBoolean -> insns.add(LIload(slot = slot))
    case JByte -> insns.add(LIload(slot = slot))
    case JChar -> insns.add(LIload(slot = slot))
    case JShort -> insns.add(LIload(slot = slot))
    case JInt -> insns.add(LIload(slot = slot))
    case JFloat -> insns.add(LFload(slot = slot))
    case JVoid -> insns.add(LNop)
    case JRef(_) -> insns.add(LAload(slot = slot))
    case JArray(_) -> insns.add(LAload(slot = slot))
  }
}

pub func emitStore(insns: in List[LInsn], slot: in Int, ty: in JvmType): Unit {
  match ty {
    case JLong -> insns.add(LLstore(slot = slot))
    case JDouble -> insns.add(LDstore(slot = slot))
    case JBoolean -> insns.add(LIstore(slot = slot))
    case JByte -> insns.add(LIstore(slot = slot))
    case JChar -> insns.add(LIstore(slot = slot))
    case JShort -> insns.add(LIstore(slot = slot))
    case JInt -> insns.add(LIstore(slot = slot))
    case JFloat -> insns.add(LFstore(slot = slot))
    case JVoid -> insns.add(LNop)
    // LAstoreAs (not LAstore) so the StackMapTable frames this local with its real class, not Object — else a ref used across a loop back-edge fails verification (#3307).
    case JRef(cls) -> insns.add(LAstoreAs(slot = slot, className = cls))
    case JArray(el) -> insns.add(LAstoreAs(slot = slot, className = "[" + typeDescriptor(el)))
  }
}

pub func emitReturn(insns: in List[LInsn], ty: in JvmType): Unit {
  match ty {
    case JLong -> insns.add(LLreturn)
    case JDouble -> insns.add(LDreturn)
    case JBoolean -> insns.add(LIreturn)
    case JByte -> insns.add(LIreturn)
    case JChar -> insns.add(LIreturn)
    case JShort -> insns.add(LIreturn)
    case JInt -> insns.add(LIreturn)
    case JFloat -> insns.add(LFreturn)
    case JVoid -> insns.add(LReturn)
    case JRef(_) -> insns.add(LAreturn)
    case JArray(_) -> insns.add(LAreturn)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4b. `out` / `inout` place references (#1763, D183).
// ─────────────────────────────────────────────────────────────────────────────
// An `out`/`inout` parameter refers to the caller's place itself (D183): a
// write through the parameter is a write to the place, and a write to the
// place through any other path is seen through the parameter.  The JVM has
// no interior pointers, so the place is passed as an object implementing the
// shared interface `Lyric/Lyric$Ref$<K>` — `get()` reads the place and
// `set(v)` writes it — where `<K>` is the descriptor letter of the place's
// JVM type (`L` for every reference or array type).  The caller builds one
// per argument (`Jvm.Codegen.emitPlaceRef`): for a field it reads and writes
// the field of the receiver object, for a local it reads and writes the
// local's heap cell (a local passed by reference is hoisted to a cell, like a
// local a closure captures), and an `out`/`inout` parameter passed on is
// passed as the reference it already is.  The callee reads the parameter
// through `get()` at each use (`emitLoadLocalReadThrough`) and writes it
// through `set(v)` (`emitStoreLocalWriteThrough`).  An array element is the
// one place passed by copy in and copy out (D179): the middle end has already
// rewritten it into a local by the time a call reaches the backend.
// True for the by-reference parameter modes (`out`, `inout`).  `in` (the
// default) passes by value.  Mirrors the MSIL `isByrefMode`.
pub func isHolderMode(m: in ParamMode): Bool {
  match m {
    case PMOut -> true
    case PMInout -> true
    case PMIn -> false
  }
}

// The descriptor letter of the `Lyric$Ref$<K>` interface a place of JVM type
// `elemTy` is passed as.
pub func refKind(elemTy: in JvmType): String {
  match elemTy {
    case JBoolean -> "Z"
    case JByte -> "B"
    case JChar -> "C"
    case JShort -> "S"
    case JInt -> "I"
    case JLong -> "J"
    case JFloat -> "F"
    case JDouble -> "D"
    case JRef(_) -> "L"
    case JArray(_) -> "L"
    case JVoid -> panic("Jvm.Codegen: an out/inout parameter cannot have type Unit")
  }
}

// The binary name of the shared place-reference interface for a place of JVM
// type `elemTy`.  Like `Lyric/Lyric$Lambda`, every package that needs one
// emits the identical class and the bundle keeps the first copy.
pub func refIfaceName(elemTy: in JvmType): String {
  refIfaceNameForKind(refKind(elemTy))
}

pub func refIfaceNameForKind(kind: in String): String {
  "Lyric/Lyric$Ref$" + kind
}

pub func isRefIfaceName(cls: in String): Bool {
  cls.startsWith("Lyric/Lyric$Ref$")
}

// The JVM parameter type of an `out`/`inout` parameter whose place has type
// `elemTy`.
pub func holderParamType(elemTy: in JvmType): JvmType {
  JRef(className = refIfaceName(elemTy))
}

// The type `get()` returns and `set(v)` takes: the place's own type for a
// primitive, `Object` for any reference or array type.
pub func refValueType(elemTy: in JvmType): JvmType {
  match elemTy {
    case JRef(_) -> JRef(className = "java/lang/Object")
    case JArray(_) -> JRef(className = "java/lang/Object")
    case _ -> elemTy
  }
}

pub func refValueTypeForKind(kind: in String): JvmType {
  if kind == "Z" {
    JBoolean
  } else if kind == "B" {
    JByte
  } else if kind == "C" {
    JChar
  } else if kind == "S" {
    JShort
  } else if kind == "I" {
    JInt
  } else if kind == "J" {
    JLong
  } else if kind == "F" {
    JFloat
  } else if kind == "D" {
    JDouble
  } else {
    JRef(className = "java/lang/Object")
  }
}

// Record that this package uses the place-reference interface for `elemTy`,
// so `codegenPackageWithSigsSeeded` emits it (`refIfaceItems`).
pub func markRefIface(ctx: in FuncCtx, elemTy: in JvmType): Unit {
  markRuntimeHelper(ctx, refIfaceName(elemTy))
}

// Read the place a reference refers to: consumes the reference on the stack
// and pushes the place's value as `elemTy`.  A reference-typed value is
// narrowed from the interface's `Object`; a `Byte` is masked to its canonical
// unsigned form, as every other `Byte` load is.
pub func emitRefGet(ctx: in FuncCtx, insns: in List[LInsn], elemTy: in JvmType): Unit {
  markRefIface(ctx, elemTy)
  val noPs: List[JvmType] = newList()
  insns.add(
    LInvokeinterface(
      owner = refIfaceName(elemTy),
      name = "get",
      params = noPs,
      ret = refValueType(elemTy),
      argCount = 1
    )
  )
  match elemTy {
    case JByte -> {
      insns.add(LIconst(v = 255))
      insns.add(LIand)
    }
    case JRef(cls) -> {
      if cls != "java/lang/Object" {
        insns.add(LCheckcast(className = cls))
      }
    }
    case JArray(_) -> insns.add(LCheckcast(className = typeDescriptor(elemTy)))
    case _ -> ()
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4d. Declared slice/List element types (docs/59 §4.3 #5439 class).
// ─────────────────────────────────────────────────────────────────────────────
// Load local `slot` (of type `ty`).  When `slot` is an `out`/`inout`
// parameter's value slot, the value is first re-read from the caller's place
// through the parameter's reference, since the callee may have written the
// place through another path (a field, a closure, another argument) since
// the parameter was last read (D183); the slot is refreshed with it.
pub func emitLoadLocalReadThrough(ctx: in FuncCtx, insns: in List[LInsn], slot: in Int, ty: in JvmType): Unit {
  match mapGet(ctx.refParamSlot, slot) {
    case Some(refSlot) -> {
      val elemTy = match mapGet(ctx.refParamElemType, slot) { case Some(t) -> t; case None -> ty }
      insns.add(LAload(slot = refSlot))
      emitRefGet(ctx, insns, elemTy)
      match ty {
        case JRef(cls) -> {
          if ty != elemTy and cls != "java/lang/Object" {
            insns.add(LCheckcast(className = cls))
          }
        }
        case _ -> ()
      }
      emitStore(insns, slot, ty)
    }
    case None -> ()
  }
  emitLoad(insns, slot, ty)
}

// Record that this package's code calls the synthesised static helper `name`
// (see `FuncCtx.usedRuntimeHelpers`); idempotent.
func markRuntimeHelper(ctx: in FuncCtx, name: in String): Unit {
  if not runtimeHelperUsed(ctx.usedRuntimeHelpers, name) {
    ctx.usedRuntimeHelpers.add(name)
  }
}

func runtimeHelperUsed(used: in List[String], name: in String): Bool {
  var i = 0
  while i < used.count {
    if used[i] == name {
      return true
    }
    i = i + 1
  }
  false
}
