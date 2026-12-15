//! jvm/codegen/05_stmts.l — Jvm.Codegen: statement and block lowering.
//!
//! Part of the Jvm.Codegen package (split from codegen.l; see docs/44 J0).
//! Assignment-expression lowering, statement lowering, local pattern binding,
//! try/catch lowering, and block lowering.
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Lyric.Parser
// Aliased rather than plain: `Lyric.Lexer` and `Lyric.Parser` both export
// span helpers, and an unqualified import would let a future name defined in
// both resolve by registration order with no ambiguity diagnostic (#6286).
import Lyric.Lexer as Lex
import Lyric.Lexer.{Span}
import Lyric.BareFuncRef as BareFuncRef
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi

// Emit the element-store opcode for a JVM array of element type `elem`.  Stack:
// [arrayref, index, value] → [].
func emitArrayStore(insns: in List[LInsn], elem: in JvmType): Unit {
  match elem {
    case JByte -> insns.add(LBastore)
    case JBoolean -> insns.add(LBastore)
    case JChar -> insns.add(LCastore)
    case JShort -> insns.add(LSastore)
    case JInt -> insns.add(LIastore)
    case JLong -> insns.add(LLastore)
    case JFloat -> insns.add(LFastore)
    case JDouble -> insns.add(LDastore)
    case _ -> insns.add(LAastore)
  }
}

// Emit the newarray or anewarray opcode for an array of element type `elem`.
// Stack: [count] → [array].  For primitive arrays uses newarray; for reference
// arrays uses anewarray with the class name.
func emitNewarray(insns: in List[LInsn], elem: in JvmType): Unit {
  match elem {
    case JBoolean -> insns.add(LNewarray(typeCode = 4))  // T_BOOLEAN
    case JChar -> insns.add(LNewarray(typeCode = 5))     // T_CHAR
    case JFloat -> insns.add(LNewarray(typeCode = 6))    // T_FLOAT
    case JDouble -> insns.add(LNewarray(typeCode = 7))   // T_DOUBLE
    case JByte -> insns.add(LNewarray(typeCode = 8))     // T_BYTE
    case JShort -> insns.add(LNewarray(typeCode = 9))    // T_SHORT
    case JInt -> insns.add(LNewarray(typeCode = 10))     // T_INT
    case JLong -> insns.add(LNewarray(typeCode = 11))    // T_LONG
    case JRef(className) -> insns.add(LAnewarray(className = className))
    // An array-typed ELEMENT (a hoisted heap cell for a lambda-captured
    // `var acc: slice[T]`, #5609 item 2) is a single-dimension `anewarray`
    // whose CONSTANT_Class is the element's array descriptor
    // (`[Ljava/lang/Object;`) — JVMS §6.5 anewarray accepts array classes.
    case JArray(inner) -> insns.add(LAnewarray(className = "[" + typeDescriptor(inner)))
    case JVoid -> panic("emitNewarray: cannot create array of void")
  }
}

// Emit the element-load opcode for a JVM array of element type `elem`.  Stack:
// [arrayref, index] → [value].  Used by compound index assignment.
func emitArrayLoad(insns: in List[LInsn], elem: in JvmType): Unit {
  match elem {
    case JByte -> {
      // `baload` sign-extends; mask to the canonical unsigned form (see
      // maskByteUnsigned in 04_calls.l).
      insns.add(LBaload)
      maskByteUnsigned(insns)
    }
    case JBoolean -> insns.add(LBaload)
    case JChar -> insns.add(LCaload)
    case JShort -> insns.add(LSaload)
    case JInt -> insns.add(LIaload)
    case JLong -> insns.add(LLaload)
    case JFloat -> insns.add(LFaload)
    case JDouble -> insns.add(LDaload)
    case _ -> insns.add(LAaload)
  }
}

// Replace element at index in an ArrayList: stack [list, index, value] → [].
// `set(int, Object)` returns the previous element, which we discard.
func emitListSet(insns: in List[LInsn]): Unit {
  val setPs: List[JvmType] = newList()
  setPs.add(JInt)
  setPs.add(JRef(className = "java/lang/Object"))
  insns.add(
    LInvokevirtual(
      owner = "java/util/ArrayList",
      name = "set",
      params = setPs,
      ret = JRef(className = "java/lang/Object")
    )
  )
  insns.add(LPop)
}

// Resolve a local `val`/`var`'s type ANNOTATION to a `JvmType`, same-file
// function-type alias included (#6393's `BareFuncRef.resolveFuncTypeAliasOrSelf`),
// with one addition over the general `typeExprToJvmExtern` erasure: a
// (possibly alias-resolved) `TFunction` annotation maps to the package's
// shared `Lyric$Lambda` interface, not the generic `Object` erasure
// `typeExprToJvm`'s `TFunction` arm uses for fields/params/generics.  A
// closure LITERAL is already typed this way the instant it is lowered
// (`lowerExpr`'s `ELambda` arm, `02_exprs.l`); without this override, a
// `val`/`var` declared WITH an explicit function-type annotation disagreed
// with that — its slot's tracked JvmType was the erased `Ljava/lang/Object;`
// — so reading the local back by NAME (e.g. as an auto-FFI call argument)
// reported a descriptor `emitFfiCoerce` doesn't recognize as SAM-bridgeable,
// silently skipping the adapter wrap the identical closure gets when it is
// instead passed as a literal directly at the call site (#6552).
// The declared return type of a function-typed annotation, so a call through
// the binding narrows the erased `invoke` result to it instead of leaving an
// `Object` its consumer guesses at (`f(2, 40) == 42` unboxed a `Long` as an
// `Integer`).  None for a `Unit` result or a non-function type.
func annotatedFuncValRetType(ctx: in FuncCtx, te: in TypeExpr): Option[JvmType] {
  val resolved = BareFuncRef.resolveFuncTypeAliasOrSelf(ctx.aliasTargets, te)
  match resolved.kind {
    case TFunction(_, ret) -> match ret.kind {
      case TUnit -> None
      case TRef(rp) -> if rp.segments.count == 1 and rp.segments[0] == "Unit" {
        None
      } else {
        Some(value = localAnnotatedJvmType(ctx, ret))
      }
      case _ -> Some(value = localAnnotatedJvmType(ctx, ret))
    }
    case _ -> None
  }
}

// Record a function-typed binding's declared return type (see
// `annotatedFuncValRetType`); it takes precedence over the type inferred from
// the initializer.
pub func recordAnnotatedFuncValRetType(ctx: in FuncCtx, name: in String, tyOpt: in Option[TypeExpr]): Unit {
  match tyOpt {
    case Some(te) -> match annotatedFuncValRetType(ctx, te) {
      case Some(rt) -> {
        if ctx.funcValRetTypes.containsKey(name) {
          ctx.funcValRetTypes.remove(name)
        }
        ctx.funcValRetTypes.add(name, rt)
      }
      case None -> ()
    }
    case None -> ()
  }
}

func localAnnotatedJvmType(ctx: in FuncCtx, te: in TypeExpr): JvmType {
  val resolved = BareFuncRef.resolveFuncTypeAliasOrSelf(ctx.aliasTargets, te)
  match resolved.kind {
    case TFunction(_, _) -> JRef(className = lambdaIfaceName())
    case _ -> {
      // #7695: a bare reference to the enclosing generic type's OWN
      // parameter (`var x: T` inside a `Box[T]` method) must erase to
      // `Object` via `ctx.typeParams` — same as the method's own
      // params/return already do (`lowerRecordMethod`) — instead of
      // resolving through the typeParams-blind `typeExprToJvmExtern`,
      // which treats `T` as an unqualified in-package class reference
      // (`<pkg>/T`) and crashes with `NoClassDefFoundError` at run time.
      val erased = typeExprToJvmErasedExtern(resolved, ctx.pkgName, ctx.typeParams, ctx.externTypes)
      // A generic-record annotation (`val b: Box[String] = f(...)`) would
      // otherwise erase to `Object`, and every field read on the local would
      // hit the erased-receiver path (J007, or `__lyricCount` casting the
      // record to `Object[]` for a field named `count`).  Recover the
      // record's class exactly as a parameter does (#6691); the store
      // `checkcast`s to it.
      match erased {
        case JRef(cn) -> if cn == "java/lang/Object" {
          match recordParamClassOf(resolved, ctx) {
            case Some(cls) -> JRef(className = cls)
            case None -> erased
          }
        } else {
          erased
        }
        case _ -> erased
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §6b. Try/catch lowering.
// ─────────────────────────────────────────────────────────────────────────────
// A catch arm pre-lowered into its own instruction buffer (#5850).  The
// #5805 fix tracked the expression join type as a first-value-wins mutable
// accumulator updated WHILE arm bytecode was being emitted, which made the
// outcome depend on catch-clause order: a Unit-typed, non-terminating arm
// processed before the value-producing arm silently skipped its result-slot
// store and jumped to the join — where the shared epilogue loads a slot
// that edge never wrote (VerifyError, or stale-slot garbage).  Swapping the
// clause order turned the same program into a J004 compile error.  Buffering
// each arm first lets the join type be computed from the try body plus ALL
// arms, and every Unit edge be validated, before a single store/goto
// decision is emitted.
record LoweredCatchArm {
  insns: List[LInsn]
  bodyTy: JvmType
  terminated: Bool
  handlerLabel: String
}
