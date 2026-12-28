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
