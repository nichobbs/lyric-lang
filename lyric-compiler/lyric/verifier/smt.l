//! verifier/smt.l — SMT-LIB v2.6 emitter for the Lyric-VC IR.
//!
//! Targets Z3 by default; CVC5 consumes the same output.
//! (docs/15-phase-4-proof-plan.md §7.2)
//!
//! Mirrors compiler/src/Lyric.Verifier/Smt.fs.
package Lyric.Verifier

import Std.Core
import Std.Collections
import Std.String

// ─────────────────────────────────────────────────────────────────────────────
// §1. Sort and identifier rendering.
// ─────────────────────────────────────────────────────────────────────────────
pub func smtRenderSort(s: in Sort): String {
  match s {
    case SBool -> "Bool"
    case SInt -> "Int"
    case SBitVec(w) -> "(_ BitVec " + intToString(w) + ")"
    // IEEE 754 binary floating point (#8141); a `Real` would prove NaN and
    // infinity false.  A goal over the 32-bit sort never reaches the solver
    // (`floatProblem`): its width differs between targets.
    case SFloat32 -> "Float32"
    case SFloat64 -> "Float64"
    case SString -> "String"
    case SDatatype(name, args) -> {
      if args.count == 0 {
        name
      } else {
        // The standard library's `Result` and `Option` are the preamble's
        // datatypes, under names no source type can take (#8108).
        val head = if isResultSort(s) or isOptionSort(s) { "Lyric!" + name } else { name }
        var output = "(" + head
        var i = 0
        while i < args.count {
          output = output + " " + smtRenderSort(args[i])
          i = i + 1
        }
        output + ")"
      }
    }
    case SSlice(e) -> smtSeqSort(e)
    case SArray(e) -> smtSeqSort(e)
    case SBuffer(e) -> smtSeqSort(e)
    case SUninterp(n) -> smtSanitize(n)
  }
}

// An array or slice is its length and its elements, the preamble's
// `Lyric!Seq` (#8394).  The length is part of the value, not a function of
// the elements: over an element type with one value (`Unit`) every SMT
// array is the same array, so a length computed from it would make two
// sequences of different lengths contradictory.
func smtSeqSort(element: in Sort): String {
  "(Lyric!Seq " + smtRenderSort(element) + ")"
}

// Replace every char but letters, digits, `_`, `.` and `!` with an
// underscore.  `!` never occurs in a Lyric identifier, so the names the
// verifier synthesizes with it (`x!7`, `lyric!tdiv`) stay apart from every
// source name (#8101).
pub func smtSanitize(s: in String): String {
  var result = ""
  var i = 0
  while i < s.length {
    match charAt(s, i) {
      case Some(c) -> {
        if isLetter(c) or isDigit(c) or c == '_' or c == '.' or c == '!' {
          result = result + charToString(c)
        } else {
          result = result + "_"
        }
      }
      case None -> {
      }
    }
    i = i + 1
  }
  result
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Literal and term rendering.
// ─────────────────────────────────────────────────────────────────────────────
// Render a Double as an SMT-LIB `Float64` literal, rounded to nearest-even
// from its exact decimal expansion.
// The rounding argument is a Real, which needs a decimal point ("1.0", not
// "1": a bare integer is an Int) and no exponent, so a whole-valued or
// scientific-notation string is expanded to fixed-point.
func smtRenderFloat(f: in Double): String {
  val s = doubleToString(f)
  if s == "NaN" {
    "(_ NaN 11 53)"
  } else if s == "Infinity" {
    "(_ +oo 11 53)"
  } else if s == "-Infinity" {
    "(_ -oo 11 53)"
  } else if s.startsWith("-") {
    "(fp.neg ((_ to_fp 11 53) RNE " + expandToDecimal(s.substring(1)) + "))"
  } else {
    "((_ to_fp 11 53) RNE " + expandToDecimal(s) + ")"
  }
}

// True when the character at position `i` in `s` equals `expected`.
func charIs(s: in String, i: in Int, expected: in Char): Bool {
  match charAt(s, i) {
    case Some(c) -> c == expected
    case None -> false
  }
}

// Decimal digit value of a Char (0..9); returns 0 for non-digits.
func digitCharVal(c: in Char): Int {
  if c == '0' {
    0
  } else if c == '1' {
    1
  } else if c == '2' {
    2
  } else if c == '3' {
    3
  } else if c == '4' {
    4
  } else if c == '5' {
    5
  } else if c == '6' {
    6
  } else if c == '7' {
    7
  } else if c == '8' {
    8
  } else if c == '9' {
    9
  } else {
    0
  }
}

// Convert a float string (possibly in scientific notation) to SMT-LIB Real
// fixed-point form.  Returns the input unchanged when it already has a decimal
// point and no exponent.
func expandToDecimal(s: in String): String {
  var ePos = -1
  var i = 0
  while i < s.length {
    match charAt(s, i) {
      case Some(c) -> {
        if c == 'E' or c == 'e' {
          ePos = i
        }
      }
      case None -> {
      }
    }
    i = i + 1
  }
  if ePos < 0 {
    if s.contains(".") {
      s
    } else {
      s + ".0"
    }
  } else {
    val mPart = s.substring(0, ePos)
    val ePart = s.substring(ePos + 1)
    val negM = mPart.length > 0 and charIs(mPart, 0, '-')
    val mAbs = if negM { mPart.substring(1) } else { mPart }
    val prefix = if negM { "-" } else { "" }
    var dotAt = -1
    var k = 0
    while k < mAbs.length {
      if charIs(mAbs, k, '.') {
        dotAt = k
      }
      k = k + 1
    }
    val digits = if dotAt >= 0 { mAbs.substring(0, dotAt) + mAbs.substring(dotAt + 1) } else { mAbs }
    val decFromLeft = if dotAt >= 0 { dotAt } else { mAbs.length }
    val eNeg = ePart.length > 0 and charIs(ePart, 0, '-')
    val eStart = if ePart.length > 0 and (charIs(ePart, 0, '+') or charIs(ePart, 0, '-')) { 1 } else { 0 }
    var expVal = 0
    var ei = eStart
    while ei < ePart.length {
      match charAt(ePart, ei) {
        case Some(c) -> {
          expVal = expVal * 10 + digitCharVal(c)
        }
        case None -> {
        }
      }
      ei = ei + 1
    }
    val newDec = if eNeg { decFromLeft - expVal } else { decFromLeft + expVal }
    shiftDecimal(prefix, digits, newDec)
  }
}

func shiftDecimal(prefix: in String, digits: in String, decPos: in Int): String {
  if decPos <= 0 {
    var zeros = ""
    var z = 0
    while z < -decPos {
      zeros = zeros + "0"
      z = z + 1
    }
    prefix + "0." + zeros + digits
  } else if decPos >= digits.length {
    var zeros = ""
    var z = 0
    while z < decPos - digits.length {
      zeros = zeros + "0"
      z = z + 1
    }
    prefix + digits + zeros + ".0"
  } else {
    prefix + digits.substring(0, decPos) + "." + digits.substring(decPos)
  }
}

func smtRenderLit(lit: in Lit): String {
  match lit {
    case VLBool(true) -> "true"
    case VLBool(false) -> "false"
    case VLInt(n) -> {
      if n < 0i64 {
        "(- " + longMagnitudeToString(n) + ")"
      } else {
        longToString(n)
      }
    }
    case VLBitVec(bits, w) -> "(_ bv" + unsignedLongToString(bits) + " " + intToString(w) + ")"
    case VLFloat(f) -> smtRenderFloat(f)
    case VLString(s) -> "\"" + s.replace("\"", "\"\"") + "\""
    case VLUnit -> "Lyric!unit"
  }
}

// The SMT-LIB operator for an arithmetic or ordering builtin over
// `(_ BitVec n)` operands (#7848).  `UInt`/`ULong`/`Byte` are unsigned, so
// ordering, division and remainder use the unsigned bitvector forms; `+`,
// `-`, `*` and negation are the modular `bvadd`/`bvsub`/`bvmul`/`bvneg`.
// `None` for a builtin whose spelling is the same for every sort.
func bitVecOpName(op: in Builtin): Option[String] {
  match op {
    case BOpAdd -> Some(value = "bvadd")
    case BOpSub -> Some(value = "bvsub")
    case BOpMul -> Some(value = "bvmul")
    case BOpDiv -> Some(value = "bvudiv")
    case BOpMod -> Some(value = "bvurem")
    case BOpNeg -> Some(value = "bvneg")
    case BOpLt -> Some(value = "bvult")
    case BOpLte -> Some(value = "bvule")
    case BOpGt -> Some(value = "bvugt")
    case BOpGte -> Some(value = "bvuge")
    case _ -> None
  }
}

// Lyric's signed `/` and `%` truncate toward zero on every target (`-7 / 2
// == -3`, `-7 % 2 == -1`), but SMT-LIB's `div`/`mod` are Euclidean (`(div
// (- 7) 2)` is `-4`), so signed integer division renders through these
// preamble definitions instead (#7870).  The names contain `!`, which no
// Lyric identifier does, and every name the verifier synthesizes with a `!`
// ends in a counter (`freshName`), so nothing else can collide with them.
val smtTruncDivName: String = "lyric!tdiv"

val smtTruncRemName: String = "lyric!trem"

// A zero divisor delegates to the solver's own `div`/`mod`, which SMT-LIB
// leaves unspecified per dividend, so division by zero stays as
// unconstrained as it was under the plain `div`/`mod` rendering.
func smtTruncDivDefinitions(): String {
  val absQuot = "(div (abs a) (abs b))"
  val tdiv = "(ite (= b 0) (div a 0) (ite (= (>= a 0) (>= b 0)) " + absQuot + " (- " + absQuot + ")))"
  val trem = "(ite (= b 0) (mod a 0) (- a (* b (" + smtTruncDivName + " a b))))"
  smtDefineIntBinary(smtTruncDivName, tdiv) + smtDefineIntBinary(smtTruncRemName, trem)
}

func smtDefineIntBinary(name: in String, body: in String): String {
  "(define-fun " + name + " ((a Int) (b Int)) Int " + body + ")\n"
}

func signedIntOpName(op: in Builtin): Option[String] {
  match op {
    case BOpDiv -> Some(value = smtTruncDivName)
    case BOpMod -> Some(value = smtTruncRemName)
    case _ -> None
  }
}

// The operator a builtin renders as, chosen by its first operand's sort:
// the bitvector form over a bitvector, the truncating definitions for
// signed integer `/` and `%`, otherwise its display name.
func smtOpName(op: in Builtin, args: in List[Term]): String {
  val special: Option[String] = if args.count == 0 {
    None
  } else {
    match sortOf(args[0]) {
      case SBitVec(_) -> bitVecOpName(op)
      case SInt -> signedIntOpName(op)
      case _ -> None
    }
  }
  match special {
    case Some(name) -> name
    case None -> builtinDisplay(op)
  }
}

pub func sortIsFloat(s: in Sort): Bool {
  match s {
    case SFloat32 -> true
    case SFloat64 -> true
    case _ -> false
  }
}

// The `FloatingPoint` operator for a builtin over floats, or "" when the
// builtin has none (`%`: `fp.rem` is the IEEE remainder, not the truncating
// one `%` computes).
func fpOpName(op: in Builtin): String {
  match op {
    case BOpAdd -> "fp.add"
    case BOpSub -> "fp.sub"
    case BOpMul -> "fp.mul"
    case BOpDiv -> "fp.div"
    case BOpRealDiv -> "fp.div"
    case BOpNeg -> "fp.neg"
    case BOpLt -> "fp.lt"
    case BOpLte -> "fp.leq"
    case BOpGt -> "fp.gt"
    case BOpGte -> "fp.geq"
    case BOpEq -> "fp.eq"
    case BOpNeq -> "fp.eq"
    case _ -> ""
  }
}

// Arithmetic rounds to nearest-even; `==` and `!=` are IEEE (`NaN != NaN`),
// not the structural `=`.
func smtRenderFloatOp(op: in Builtin, args: in List[Term]): String {
  val name = fpOpName(op)
  val rounds = match op {
    case BOpAdd -> true
    case BOpSub -> true
    case BOpMul -> true
    case BOpDiv -> true
    case BOpRealDiv -> true
    case _ -> false
  }
  var output = "(" + name
  if rounds {
    output = output + " RNE"
  }
  var i = 0
  while i < args.count {
    output = output + " " + smtRenderTerm(args[i])
    i = i + 1
  }
  output = output + ")"
  match op {
    case BOpNeq -> "(not " + output + ")"
    case _ -> output
  }
}

pub func smtRenderTerm(t: in Term): String {
  match t {
    case TVar(name, _) -> smtSanitize(name)
    case TLit(lit, _) -> smtRenderLit(lit)
    case TBuiltin(BOpZeroExtend(bits), args) -> {
      if args.count == 1 {
        "((_ zero_extend " + intToString(bits) + ") " + smtRenderTerm(args[0]) + ")"
      } else {
        "(zero_extend)"
      }
    }
    case TBuiltin(op, args) -> {
      if args.count >= 1 and sortIsFloat(sortOf(args[0])) and fpOpName(op).length > 0 {
        smtRenderFloatOp(op, args)
      } else if (builtinEq(op, BOpNot) or builtinEq(op, BOpNeg)) and args.count == 1 {
        "(" + smtOpName(op, args) + " " + smtRenderTerm(args[0]) + ")"
      } else if builtinEq(op, BOpSliceLength) and args.count == 1 {
        "(Seq!len " + smtRenderTerm(args[0]) + ")"
      } else if builtinEq(op, BOpSliceIndex) and args.count == 2 {
        "(select (Seq!elems " + smtRenderTerm(args[0]) + ") " + smtRenderTerm(args[1]) + ")"
      } else if builtinEq(op, BOpSliceStore) and args.count == 3 {
        // Qualified by its sort, which z3 resolves only at an instance it
        // has seen (`collectMonadSortsInSort`).
        val seq = smtRenderTerm(args[0])
        "((as Seq!mk " + smtRenderSort(sortOf(args[0])) + ") (Seq!len " + seq + ") (store (Seq!elems " + seq + ") " +
          smtRenderTerm(args[1]) +
          " " +
          smtRenderTerm(args[2]) +
          "))"
      } else {
        var output = "(" + smtOpName(op, args)
        var i = 0
        while i < args.count {
          output = output + " " + smtRenderTerm(args[i])
          i = i + 1
        }
        output + ")"
      }
    }
    case TApp(name, args, retSort) -> {
      if isMonadFunction(name) {
        smtRenderMonadApp(name, args, retSort)
      } else if args.count == 1 and name.startsWith("!is!") {
        "((_ is " + smtSanitize(name.substring(4, name.length - 4)) + ") " + smtRenderTerm(args[0]) + ")"
      } else if args.count == 0 {
        smtSanitize(name)
      } else {
        var output = "(" + smtSanitize(name)
        var i = 0
        while i < args.count {
          output = output + " " + smtRenderTerm(args[i])
          i = i + 1
        }
        output + ")"
      }
    }
    case TLet(bindings, body) -> {
      var binds = ""
      var i = 0
      while i < bindings.count {
        val b = bindings[i]
        if i > 0 {
          binds = binds + " "
        }
        binds = binds + "(" + smtSanitize(b.name) + " " + smtRenderTerm(b.term) + ")"
        i = i + 1
      }
      "(let (" + binds + ") " + smtRenderTerm(body) + ")"
    }
    case TIte(c, a, b) -> {
      "(ite " + smtRenderTerm(c) + " " + smtRenderTerm(a) + " " + smtRenderTerm(b) + ")"
    }
    case TForall(binders, _, body) -> {
      var bs = ""
      var i = 0
      while i < binders.count {
        if i > 0 {
          bs = bs + " "
        }
        bs = bs + "(" + smtSanitize(binders[i].name) + " " + smtRenderSort(binders[i].sort) + ")"
        i = i + 1
      }
      "(forall (" + bs + ") " + smtRenderTerm(body) + ")"
    }
    case TExists(binders, body) -> {
      var bs = ""
      var i = 0
      while i < binders.count {
        if i > 0 {
          bs = bs + " "
        }
        bs = bs + "(" + smtSanitize(binders[i].name) + " " + smtRenderSort(binders[i].sort) + ")"
        i = i + 1
      }
      "(exists (" + bs + ") " + smtRenderTerm(body) + ")"
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Free variable collection.
// ─────────────────────────────────────────────────────────────────────────────
// Collect all free TVar occurrences in a term (deduplicated by name).
// Quantifier binders are scoped correctly: variables bound by forall/exists
// are not emitted as declare-const, even if they share a name with a free
// variable elsewhere in the term.
pub func collectFreeVars(t: in Term): List[VarRef] {
  val seen: Map[String, Bool] = newMap()
  val result: List[VarRef] = newList()
  collectVarsIn(t, seen, result)
  result
}

pub record VarRef {
  pub name: String
  pub sort: Sort
}

func collectVarsIn(t: in Term, seen: in Map[String, Bool], output: in List[VarRef]): Unit {
  match t {
    case TVar(name, sort) -> {
      if not seen.containsKey(name) {
        seen.add(name, true)
        output.add(VarRef(name = name, sort = sort))
      }
    }
    case TLit(_, _) -> {
    }
    case TBuiltin(_, args) -> {
      var i = 0
      while i < args.count {
        collectVarsIn(args[i], seen, output)
        i = i + 1
      }
    }
    case TApp(_, args, _) -> {
      var i = 0
      while i < args.count {
        collectVarsIn(args[i], seen, output)
        i = i + 1
      }
    }
    case TLet(bindings, body) -> {
      var i = 0
      while i < bindings.count {
        collectVarsIn(bindings[i].term, seen, output)
        i = i + 1
      }
      collectVarsIn(body, seen, output)
    }
    case TIte(c, a, b) -> {
      collectVarsIn(c, seen, output)
      collectVarsIn(a, seen, output)
      collectVarsIn(b, seen, output)
    }
    case TForall(binders, triggers, body) -> {
      // Collect into a fresh scope with binders pre-marked so they are not
      // treated as free variables.  Any genuinely-free variables found in
      // the body or triggers are then merged into the outer seen/output.
      val innerSeen: Map[String, Bool] = newMap()
      var i = 0
      while i < binders.count {
        innerSeen.add(binders[i].name, true)
        i = i + 1
      }
      val innerOut: List[VarRef] = newList()
      i = 0
      while i < triggers.count {
        var j = 0
        while j < triggers[i].count {
          collectVarsIn(triggers[i][j], innerSeen, innerOut)
          j = j + 1
        }
        i = i + 1
      }
      collectVarsIn(body, innerSeen, innerOut)
      i = 0
      while i < innerOut.count {
        val v = innerOut[i]
        if not seen.containsKey(v.name) {
          seen.add(v.name, true)
          output.add(v)
        }
        i = i + 1
      }
    }
    case TExists(binders, body) -> {
      val innerSeen: Map[String, Bool] = newMap()
      var i = 0
      while i < binders.count {
        innerSeen.add(binders[i].name, true)
        i = i + 1
      }
      val innerOut: List[VarRef] = newList()
      collectVarsIn(body, innerSeen, innerOut)
      i = 0
      while i < innerOut.count {
        val v = innerOut[i]
        if not seen.containsKey(v.name) {
          seen.add(v.name, true)
          output.add(v)
        }
        i = i + 1
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Symbol declaration rendering.
// ─────────────────────────────────────────────────────────────────────────────
func smtRenderSymbol(sym: in SymbolDecl): String {
  match sym {
    case DeclUserFun(name, paramSorts, resultSort) -> {
      var paramText = ""
      var i = 0
      while i < paramSorts.count {
        if i > 0 {
          paramText = paramText + " "
        }
        paramText = paramText + smtRenderSort(paramSorts[i])
        i = i + 1
      }
      "(declare-fun " + smtSanitize(name) + " (" + paramText + ") " + smtRenderSort(resultSort) + ")"
    }
    case DeclDatatype(name, ctors, params) -> {
      var ctorText = ""
      var i = 0
      while i < ctors.count {
        val ctor = ctors[i]
        if i > 0 {
          ctorText = ctorText + " "
        }
        if ctor.fields.count == 0 {
          ctorText = ctorText + "(" + smtSanitize(ctor.name) + ")"
        } else {
          var fieldText = ""
          var j = 0
          while j < ctor.fields.count {
            if j > 0 {
              fieldText = fieldText + " "
            }
            fieldText = fieldText + "(" + smtSanitize(ctor.fields[j].name) + " " + smtRenderSort(ctor.fields[j].sort) + ")"
            j = j + 1
          }
          ctorText = ctorText + "(" + smtSanitize(ctor.name) + " " + fieldText + ")"
        }
        i = i + 1
      }
      if params.count == 0 {
        "(declare-datatypes ((" + smtSanitize(name) + " 0)) ((" + ctorText + ")))"
      } else {
        // A generic record (#8340): one parametric datatype stands for every
        // instantiation, as the preamble's `Result`/`Option` do.
        var parText = ""
        var pi = 0
        while pi < params.count {
          if pi > 0 {
            parText = parText + " "
          }
          parText = parText + smtSanitize(params[pi])
          pi = pi + 1
        }
        "(declare-datatypes ((" + smtSanitize(name) + " " + intToString(params.count) + ")) ((par (" + parText + ") (" +
          ctorText +
          "))))"
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Goal rendering (standalone file).
// ─────────────────────────────────────────────────────────────────────────────
pub func smtRenderPreamble(): String {
  "(set-logic ALL)\n(set-option :produce-models true)\n(declare-datatypes ((Lyric!Unit 0)) (((Lyric!unit))))\n" +
    smtMonadDatatypes() +
    smtSeqDatatype() +
    smtTruncDivDefinitions()
}

// Arrays and slices (#8394): see `smtSeqSort`.
func smtSeqDatatype(): String {
  "(declare-datatypes ((Lyric!Seq 1)) ((par (T) ((Seq!mk (Seq!len Int) (Seq!elems (Array Int T)))))))\n"
}

// `Result[T, E]` and `Option[T]` (#8108).
func smtMonadDatatypes(): String {
  "(declare-datatypes ((Lyric!Option 1) (Lyric!Result 2)) " +
    "((par (T) ((Option!None) (Option!Some (Option!value T)))) " +
    "(par (T E) ((Result!Ok (Result!value T)) (Result!Err (Result!error E))))))\n"
}

// An application of one of the preamble's `Result`/`Option` functions: a
// case test is `(_ is C)`, and a constructor is qualified by its sort,
// which its arguments alone do not fix.
func smtRenderMonadApp(name: in String, args: in List[Term], retSort: in Sort): String {
  var argText = ""
  var i = 0
  while i < args.count {
    argText = argText + " " + smtRenderTerm(args[i])
    i = i + 1
  }
  if name == "Result!isOk" {
    "((_ is Result!Ok)" + argText + ")"
  } else if name == "Option!isSome" {
    "((_ is Option!Some)" + argText + ")"
  } else if name == "Result!Ok" or name == "Result!Err" or name == "Option!Some" or name == "Option!None" {
    val qualified = "(as " + name + " " + smtRenderSort(retSort) + ")"
    if args.count == 0 {
      qualified
    } else {
      "(" + qualified + argText + ")"
    }
  } else {
    "(" + name + argText + ")"
  }
}

// True for sort names that are already declared by the SMT-LIB theory or by
// the verifier's preamble — never re-declare them.
func isBuiltinSortName(name: in String): Bool {
  name == "Bool" or name == "Int" or name == "Real" or name == "Float32" or name == "Float64" or name == "String" or
    name == unitSortName() or
    name == "Option" or
    name == "Array"
}

// Walk a sort, collecting every uninterpreted sort into `seen`/`out` as
// `<name> <arity>`: an SDatatype the goal does not declare and SUninterp.
// A generic type is an uninterpreted sort of its arity, applied to its
// arguments; the standard library's `Result`/`Option` are the preamble's
// datatypes (#8108).
func collectSortNames(s: in Sort, seen: in Map[String, Bool], outList: in List[String]): Unit {
  match s {
    case SBool -> ()
    case SInt -> ()
    case SBitVec(_) -> ()
    case SFloat32 -> ()
    case SFloat64 -> ()
    case SString -> ()
    case SDatatype(name, args) -> {
      if args.count == 0 {
        if not isBuiltinSortName(name) and not seen.containsKey(name) {
          seen.add(name, true)
          outList.add(name + " 0")
        }
      } else {
        var i = 0
        while i < args.count {
          collectSortNames(args[i], seen, outList)
          i = i + 1
        }
        val preambleDatatype = isResultSort(s) or isOptionSort(s)
        if not preambleDatatype and not isBuiltinSortName(name) and not seen.containsKey(name) {
          seen.add(name, true)
          outList.add(name + " " + intToString(args.count))
        }
      }
    }
    case SSlice(e) -> collectSortNames(e, seen, outList)
    case SArray(e) -> collectSortNames(e, seen, outList)
    case SBuffer(e) -> collectSortNames(e, seen, outList)
    case SUninterp(name) -> {
      val sanitized = smtSanitize(name)
      if not isBuiltinSortName(sanitized) and not seen.containsKey(sanitized) {
        seen.add(sanitized, true)
        outList.add(sanitized + " 0")
      }
    }
  }
}

// Walk a term, collecting (a) every sort referenced (via sort positions on
// TVar/TLit, retSort on TApp, and binder sorts on TForall/TExists), and (b)
// every TApp call site that names a function not declared in `knownFuncs`.
// TApp call sites become declare-fun emissions so Z3 doesn't reject the use
// of an undeclared constant (#3843).
record TAppRef {
  name: String
  paramSorts: List[Sort]
  resultSort: Sort
}

func collectFromTerm(
  t: in Term,
  knownFuncs: in Map[String, Bool],
  seenSorts: in Map[String, Bool],
  outSorts: in List[String],
  seenFuncs: in Map[String, Bool],
  outFuncs: in List[TAppRef],
): Unit {
  match t {
    case TVar(_, s) -> collectSortNames(s, seenSorts, outSorts)
    case TLit(_, s) -> collectSortNames(s, seenSorts, outSorts)
    case TBuiltin(_, args) -> {
      var i = 0
      while i < args.count {
        collectFromTerm(args[i], knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
        i = i + 1
      }
    }
    case TApp(name, args, retSort) -> {
      collectSortNames(retSort, seenSorts, outSorts)
      var i = 0
      while i < args.count {
        collectFromTerm(args[i], knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
        i = i + 1
      }
      val sanitized = smtSanitize(name)
      if not isMonadFunction(name) and not knownFuncs.containsKey(sanitized) and not seenFuncs.containsKey(sanitized) {
        seenFuncs.add(sanitized, true)
        val paramSorts: List[Sort] = newList()
        var j = 0
        while j < args.count {
          paramSorts.add(sortOf(args[j]))
          j = j + 1
        }
        outFuncs.add(TAppRef(name = name, paramSorts = paramSorts, resultSort = retSort))
      }
    }
    case TLet(bindings, body) -> {
      var bi = 0
      while bi < bindings.count {
        collectFromTerm(bindings[bi].term, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
        bi = bi + 1
      }
      collectFromTerm(body, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
    }
    case TIte(c, a, b) -> {
      collectFromTerm(c, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
      collectFromTerm(a, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
      collectFromTerm(b, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
    }
    case TForall(binders, _, body) -> {
      var i = 0
      while i < binders.count {
        collectSortNames(binders[i].sort, seenSorts, outSorts)
        i = i + 1
      }
      collectFromTerm(body, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
    }
    case TExists(binders, body) -> {
      var i = 0
      while i < binders.count {
        collectSortNames(binders[i].sort, seenSorts, outSorts)
        i = i + 1
      }
      collectFromTerm(body, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)
    }
  }
}

// The constructor and selector names the goal's datatypes declare.
func datatypeFunctionNames(symbols: in List[SymbolDecl]): Map[String, Bool] {
  val names: Map[String, Bool] = newMap()
  var i = 0
  while i < symbols.count {
    match symbols[i] {
      case DeclDatatype(_, ctors, _) -> {
        var c = 0
        while c < ctors.count {
          if not names.containsKey(ctors[c].name) {
            names.add(ctors[c].name, true)
            names.add("!is!" + ctors[c].name, true)
          }
          var f = 0
          while f < ctors[c].fields.count {
            if not names.containsKey(ctors[c].fields[f].name) {
              names.add(ctors[c].fields[f].name, true)
            }
            f = f + 1
          }
          c = c + 1
        }
      }
      case DeclUserFun(_, _, _) -> ()
    }
    i = i + 1
  }
  names
}

// `t` with each uninterpreted function applied at more than one signature
// split into one function per signature: the first keeps its name, each
// later one is `<name>!sig<k>`.  A datatype's own functions are left alone.
func separateSignatures(t: in Term, datatypeFuncs: in Map[String, Bool]): Term {
  val firstSig: Map[String, String] = newMap()
  val renamed: Map[String, String] = newMap()
  val counts: Map[String, Int] = newMap()
  renameApps(t, datatypeFuncs, firstSig, renamed, counts)
}

func appSignature(args: in List[Term], ret: in Sort): String {
  var sig = "("
  var i = 0
  while i < args.count {
    sig = sig + smtRenderSort(sortOf(args[i])) + " "
    i = i + 1
  }
  sig + ") " + smtRenderSort(ret)
}

func renameApps(
  t: in Term,
  datatypeFuncs: in Map[String, Bool],
  firstSig: in Map[String, String],
  renamed: in Map[String, String],
  counts: in Map[String, Int],
): Term {
  match t {
    case TVar(_, _) -> t
    case TLit(_, _) -> t
    case TBuiltin(op, args) -> TBuiltin(op = op, args = renameAppList(args, datatypeFuncs, firstSig, renamed, counts))
    case TApp(name, args, retSort) -> {
      val newArgs = renameAppList(args, datatypeFuncs, firstSig, renamed, counts)
      if datatypeFuncs.containsKey(name) or isMonadFunction(name) {
        TApp(name = name, args = newArgs, retSort = retSort)
      } else {
        val sig = appSignature(newArgs, retSort)
        val key = name + " " + sig
        val finalName = match mapGet(firstSig, name) {
          case None -> {
            firstSig.add(name, sig)
            name
          }
          case Some(first) -> {
            if first == sig {
              name
            } else {
              match mapGet(renamed, key) {
                case Some(n) -> n
                case None -> {
                  val k = match mapGet(counts, name) { case Some(c) -> c + 1; case None -> 1 }
                  if counts.containsKey(name) {
                    val dropped = counts.remove(name)
                  }
                  counts.add(name, k)
                  val fresh = name + "!sig" + intToString(k)
                  renamed.add(key, fresh)
                  fresh
                }
              }
            }
          }
        }
        TApp(name = finalName, args = newArgs, retSort = retSort)
      }
    }
    case TLet(bindings, body) -> {
      val nb: List[TermBinding] = newList()
      var i = 0
      while i < bindings.count {
        nb.add(
          TermBinding(name = bindings[i].name, term = renameApps(bindings[i].term, datatypeFuncs, firstSig, renamed, counts))
        )
        i = i + 1
      }
      TLet(bindings = nb, body = renameApps(body, datatypeFuncs, firstSig, renamed, counts))
    }
    case TIte(c, a, b) -> TIte(
      cond = renameApps(c, datatypeFuncs, firstSig, renamed, counts),
      thenT = renameApps(a, datatypeFuncs, firstSig, renamed, counts),
      elseT = renameApps(b, datatypeFuncs, firstSig, renamed, counts)
    )
    case TForall(binders, triggers, body) -> TForall(
      binders = binders,
      triggers = triggers,
      body = renameApps(body, datatypeFuncs, firstSig, renamed, counts)
    )
    case TExists(binders, body) -> TExists(
      binders = binders,
      body = renameApps(body, datatypeFuncs, firstSig, renamed, counts)
    )
  }
}

func renameAppList(
  xs: in List[Term],
  datatypeFuncs: in Map[String, Bool],
  firstSig: in Map[String, String],
  renamed: in Map[String, String],
  counts: in Map[String, Int],
): List[Term] {
  val out2: List[Term] = newList()
  var i = 0
  while i < xs.count {
    out2.add(renameApps(xs[i], datatypeFuncs, firstSig, renamed, counts))
    i = i + 1
  }
  out2
}

// The `reached` datatypes of `symbols`, each after the ones its fields name:
// the solver rejects a field of a datatype declared later.  Otherwise the
// order of `symbols` is kept; a datatype's own name and a mutual cycle are
// not reordered.
func dependencyOrdered(symbols: in List[SymbolDecl], reached: in Map[String, Bool]): List[SymbolDecl] {
  val byName: Map[String, SymbolDecl] = newMap()
  for sym in symbols {
    match sym {
      case DeclDatatype(name, _, _) -> if reached.containsKey(name) and not byName.containsKey(name) {
        byName.add(name, sym)
      }
      case DeclUserFun(_, _, _) -> ()
    }
  }
  val ordered: List[SymbolDecl] = newList()
  val visited: Map[String, Bool] = newMap()
  for sym in symbols {
    match sym {
      case DeclDatatype(name, _, _) -> addAfterDependencies(name, byName, visited, ordered)
      case DeclUserFun(_, _, _) -> ()
    }
  }
  ordered
}

func addAfterDependencies(
  name: in String, byName: in Map[String, SymbolDecl], visited: in Map[String, Bool], ordered: in List[SymbolDecl]
): Unit {
  if visited.containsKey(name) or not byName.containsKey(name) {
    return
  }
  visited.add(name, true)
  val sym = match mapGet(byName, name) {
    case Some(s) -> s
    case None -> return
  }
  match sym {
    case DeclDatatype(_, ctors, _) -> {
      val named: Map[String, Bool] = newMap()
      for c in ctors {
        for f in c.fields {
          datatypeNamesInSort(f.sort, named)
        }
      }
      for dep in mapKeys(named) {
        addAfterDependencies(dep, byName, visited, ordered)
      }
    }
    case DeclUserFun(_, _, _) -> ()
  }
  ordered.add(sym)
}

// The names of the datatypes of `symbols` that `claim` reaches: those a
// sort in it names, and, transitively, those their fields' sorts name.
func reachedDatatypes(symbols: in List[SymbolDecl], claim: in Term): Map[String, Bool] {
  val names: Map[String, Bool] = newMap()
  datatypeNamesInTerm(claim, names)
  var changed = true
  while changed {
    changed = false
    for sym in symbols {
      match sym {
        case DeclDatatype(dtName, ctors, _) -> {
          if names.containsKey(dtName) {
            for c in ctors {
              for f in c.fields {
                val before = mapCount(names)
                datatypeNamesInSort(f.sort, names)
                if mapCount(names) != before {
                  changed = true
                }
              }
            }
          }
        }
        case DeclUserFun(_, _, _) -> ()
      }
    }
  }
  names
}

func mapCount(m: in Map[String, Bool]): Int {
  mapKeys(m).count
}

func datatypeNamesInSort(s: in Sort, names: in Map[String, Bool]): Unit {
  match s {
    case SDatatype(n, args) -> {
      if not names.containsKey(n) {
        names.add(n, true)
      }
      for a in args {
        datatypeNamesInSort(a, names)
      }
    }
    case SSlice(e) -> datatypeNamesInSort(e, names)
    case SArray(e) -> datatypeNamesInSort(e, names)
    case SBuffer(e) -> datatypeNamesInSort(e, names)
    case _ -> ()
  }
}

func datatypeNamesInTerm(t: in Term, names: in Map[String, Bool]): Unit {
  match t {
    case TVar(_, srt) -> datatypeNamesInSort(srt, names)
    case TLit(_, srt) -> datatypeNamesInSort(srt, names)
    case TBuiltin(_, args) -> {
      for a in args {
        datatypeNamesInTerm(a, names)
      }
    }
    case TApp(_, args, retSort) -> {
      datatypeNamesInSort(retSort, names)
      for a in args {
        datatypeNamesInTerm(a, names)
      }
    }
    case TLet(bindings, body) -> {
      for b in bindings {
        datatypeNamesInTerm(b.term, names)
      }
      datatypeNamesInTerm(body, names)
    }
    case TIte(c, a, b) -> {
      datatypeNamesInTerm(c, names)
      datatypeNamesInTerm(a, names)
      datatypeNamesInTerm(b, names)
    }
    case TForall(binders, _, body) -> {
      for b in binders {
        datatypeNamesInSort(b.sort, names)
      }
      datatypeNamesInTerm(body, names)
    }
    case TExists(binders, body) -> {
      for b in binders {
        datatypeNamesInSort(b.sort, names)
      }
      datatypeNamesInTerm(body, names)
    }
  }
}

// Render a goal as a self-contained SMT-LIB v2.6 file.
pub func smtRenderGoal(g: in Goal): String {
  var output = smtRenderPreamble()
  output = output + "; goal: " + g.label + "\n"
  output = output + "; kind: " + goalKindDisplay(g.kind) + "\n"

  // Build the claim: hypotheses => conclusion.  Every uninterpreted
  // function is declared from its applications in the claim itself, so
  // none is missed; one name applied at two signatures (a call cut at a
  // recursive default with fewer arguments, a field read at two receiver
  // sorts) becomes two functions (#8102).
  val datatypeFuncs = datatypeFunctionNames(g.symbols)
  val claim = separateSignatures(goalAsImplication(g), datatypeFuncs)

  // Collect (1) every uninterpreted sort name and (2) every TApp call site
  // whose function isn't already declared by a symbol.  Walking happens
  // before symbol/declare-const emission so the sort declarations land first
  // and every later use resolves cleanly (#3843).  `knownFuncs` seeds the
  // function-collector with the symbols already in g.symbols so we don't
  // double-declare a registered callee.
  val knownFuncs: Map[String, Bool] = newMap()
  var si = 0
  while si < g.symbols.count {
    match g.symbols[si] {
      case DeclUserFun(_, _, _) -> ()
      case DeclDatatype(_, dtCtors, _) -> {
        // (declare-datatypes ...) defines both the constructor and each
        // field selector — record them as "known" so the unknown-TApp
        // scanner below doesn't redeclare them via declare-fun (#3843).
        var dci = 0
        while dci < dtCtors.count {
          val dctor = dtCtors[dci]
          val cKey = smtSanitize(dctor.name)
          if not knownFuncs.containsKey(cKey) {
            knownFuncs.add(cKey, true)
            knownFuncs.add(smtSanitize("!is!" + dctor.name), true)
          }
          var dfi = 0
          while dfi < dctor.fields.count {
            val fKey = smtSanitize(dctor.fields[dfi].name)
            if not knownFuncs.containsKey(fKey) {
              knownFuncs.add(fKey, true)
            }
            dfi = dfi + 1
          }
          dci = dci + 1
        }
      }
    }
    si = si + 1
  }
  val seenSorts: Map[String, Bool] = newMap()
  val outSorts: List[String] = newList()
  val seenFuncs: Map[String, Bool] = newMap()
  val outFuncs: List[TAppRef] = newList()
  // Seed seenSorts with every datatype name registered in g.symbols, since
  // (declare-datatypes ...) declares its own sort — emitting an extra
  // (declare-sort X 0) for the same name is a redefinition error in z3.
  var sd = 0
  while sd < g.symbols.count {
    match g.symbols[sd] {
      case DeclDatatype(dtName, _, _) -> {
        val dtKey = smtSanitize(dtName)
        if not seenSorts.containsKey(dtKey) {
          seenSorts.add(dtKey, true)
        }
      }
      case _ -> ()
    }
    sd = sd + 1
  }
  // Include declared symbols in the sort-collection scan so a callee's
  // param/result sort, and a record field's (`xs: List[Int]`), gets
  // declared.
  var sj = 0
  while sj < g.symbols.count {
    match g.symbols[sj] {
      case DeclUserFun(_, pSorts, rSort) -> {
        var pi = 0
        while pi < pSorts.count {
          collectSortNames(pSorts[pi], seenSorts, outSorts)
          pi = pi + 1
        }
        collectSortNames(rSort, seenSorts, outSorts)
      }
      case DeclDatatype(_, dtCtors, dtParams) -> {
        // A parametric datatype's own sort parameters are bound by its
        // `par`, never declared (#8340); no other sort is spelt like one.
        for p in dtParams {
          val pKey = smtSanitize(p)
          if not seenSorts.containsKey(pKey) {
            seenSorts.add(pKey, true)
          }
        }
        var ci = 0
        while ci < dtCtors.count {
          var fi = 0
          while fi < dtCtors[ci].fields.count {
            collectSortNames(dtCtors[ci].fields[fi].sort, seenSorts, outSorts)
            fi = fi + 1
          }
          ci = ci + 1
        }
      }
    }
    sj = sj + 1
  }
  collectFromTerm(claim, knownFuncs, seenSorts, outSorts, seenFuncs, outFuncs)

  // Emit (declare-sort X 0) for each unknown sort name.
  var k = 0
  while k < outSorts.count {
    output = output + "(declare-sort " + outSorts[k] + ")\n"
    k = k + 1
  }

  // Emit the datatype declarations the claim reaches — a sort it names, or
  // one a reached datatype's fields name — so a declaration no obligation
  // of this goal needs never makes its query malformed (#8340); functions
  // are declared from the claim.
  val reached = reachedDatatypes(g.symbols, claim)
  for sym in dependencyOrdered(g.symbols, reached) {
    output = output + smtRenderSymbol(sym) + "\n"
  }

  // Emit (declare-fun ...) for each TApp callsite whose function wasn't
  // already declared by a symbol.  Without this Z3 reports the call as an
  // unknown constant ("unknown constant Amount (Int)") and the whole proof
  // attempt aborts before sat/unsat (#3843).
  k = 0
  while k < outFuncs.count {
    val fr = outFuncs[k]
    var paramText = ""
    var pi = 0
    while pi < fr.paramSorts.count {
      if pi > 0 {
        paramText = paramText + " "
      }
      paramText = paramText + smtRenderSort(fr.paramSorts[pi])
      pi = pi + 1
    }
    output = output + "(declare-fun " + smtSanitize(fr.name) + " (" + paramText + ") " + smtRenderSort(fr.resultSort) +
      ")\n"
    k = k + 1
  }

  // z3 resolves a qualified constructor of a parametric datatype, such as
  // `(as Result!Ok (Lyric!Result Int String))`, only at a sort instance it
  // has already seen: name each `Result`/`Option` instance first (#8108),
  // and each instance of a generic record, whose constructor z3 4.8 does
  // not otherwise resolve even unqualified (#8340).
  val monadSorts: List[Sort] = newList()
  val monadSeen: Map[String, Bool] = newMap()
  collectMonadSortsInTerm(claim, monadSeen, monadSorts)
  k = 0
  while k < monadSorts.count {
    output = output + "(declare-const lyric!inst!" + intToString(k) + " " + smtRenderSort(monadSorts[k]) + ")\n"
    k = k + 1
  }

  // Collect free variables and emit declare-const.
  val freeVarList = collectFreeVars(claim)
  var i = 0
  while i < freeVarList.count {
    val v = freeVarList[i]
    output = output + "(declare-const " + smtSanitize(v.name) + " " + smtRenderSort(v.sort) + ")\n"
    i = i + 1
  }

  output = output + "(assert (not " + smtRenderTerm(claim) + "))\n"
  output = output + "(check-sat)\n"
  output = output + "(get-model)\n"
  output
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. Char helpers (needed by sanitizeIdent).
// ─────────────────────────────────────────────────────────────────────────────
func isLetter(c: in Char): Bool {
  (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')
}

func isDigit(c: in Char): Bool {
  c >= '0' and c <= '9'
}

func charToString(c: in Char): String {
  c.toString()
}

// Every `Result`/`Option` sort instance a term uses, nested ones first.
func collectMonadSortsInTerm(t: in Term, seen: in Map[String, Bool], outSorts: in List[Sort]): Unit {
  match t {
    case TVar(_, srt) -> collectMonadSortsInSort(srt, seen, outSorts)
    case TLit(_, srt) -> collectMonadSortsInSort(srt, seen, outSorts)
    case TBuiltin(_, args) -> collectMonadSortsInTerms(args, seen, outSorts)
    case TApp(_, args, retSort) -> {
      collectMonadSortsInTerms(args, seen, outSorts)
      collectMonadSortsInSort(retSort, seen, outSorts)
    }
    case TLet(bindings, body) -> {
      var i = 0
      while i < bindings.count {
        collectMonadSortsInTerm(bindings[i].term, seen, outSorts)
        i = i + 1
      }
      collectMonadSortsInTerm(body, seen, outSorts)
    }
    case TIte(c, a, b) -> {
      collectMonadSortsInTerm(c, seen, outSorts)
      collectMonadSortsInTerm(a, seen, outSorts)
      collectMonadSortsInTerm(b, seen, outSorts)
    }
    case TForall(binders, _, body) -> {
      var i = 0
      while i < binders.count {
        collectMonadSortsInSort(binders[i].sort, seen, outSorts)
        i = i + 1
      }
      collectMonadSortsInTerm(body, seen, outSorts)
    }
    case TExists(binders, body) -> {
      var i = 0
      while i < binders.count {
        collectMonadSortsInSort(binders[i].sort, seen, outSorts)
        i = i + 1
      }
      collectMonadSortsInTerm(body, seen, outSorts)
    }
  }
}

func collectMonadSortsInTerms(ts: in List[Term], seen: in Map[String, Bool], outSorts: in List[Sort]): Unit {
  var i = 0
  while i < ts.count {
    collectMonadSortsInTerm(ts[i], seen, outSorts)
    i = i + 1
  }
}

func collectMonadSortsInSort(srt: in Sort, seen: in Map[String, Bool], outSorts: in List[Sort]): Unit {
  match srt {
    case SDatatype(_, args) -> {
      var i = 0
      while i < args.count {
        collectMonadSortsInSort(args[i], seen, outSorts)
        i = i + 1
      }
      // Every applied sort: a generic record's parametric datatype needs
      // its instance named too, before z3 4.8 resolves its constructor
      // (#8340); a constant of an uninterpreted applied sort is harmless.
      if args.count > 0 {
        val key = smtRenderSort(srt)
        if not seen.containsKey(key) {
          seen.add(key, true)
          outSorts.add(srt)
        }
      }
    }
    case SSlice(e) -> collectSeqInstance(srt, e, seen, outSorts)
    case SArray(e) -> collectSeqInstance(srt, e, seen, outSorts)
    case SBuffer(e) -> collectSeqInstance(srt, e, seen, outSorts)
    case _ -> ()
  }
}

// A sequence's `Lyric!Seq` instance, for its qualified constructor.  An
// array and a slice of one element sort are the same instance.
func collectSeqInstance(srt: in Sort, element: in Sort, seen: in Map[String, Bool], outSorts: in List[Sort]): Unit {
  collectMonadSortsInSort(element, seen, outSorts)
  val key = smtRenderSort(srt)
  if not seen.containsKey(key) {
    seen.add(key, true)
    outSorts.add(srt)
  }
}
