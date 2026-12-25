//! llvm/ir.l — LLVM `.ll` textual IR data model and serialiser (N0.3).
//!
//! Defines the instruction set (`NInsn`), function/global/package shapes,
//! and renders them as clang-acceptable textual IR.  The shapes follow
//! docs/native-plan/02-architecture.md with these corrections, applied because
//! the plan's sketches would render invalid IR:
//!
//!   * Binary-op operands render the type once (`add i32 %a, 1`), not
//!     per-operand as the plan's N0.3 acceptance line sketched
//!     (`add i32 %a, i32 1` is not valid LLVM syntax).
//!   * `NStore`, `NSwitch`, and value-returning `NRet` carry the operand
//!     type explicitly — locals have no intrinsic type, so the sketch
//!     shapes could not be rendered for non-literal operands.
//!   * Call arguments / GEP indices / phi incoming edges are small
//!     records (`NArg`, `NSwitchCase`, `NPhiIncoming`) rather than raw
//!     tuples, keeping match sites self-describing.
//!
//! Formatting: instructions indent two spaces, labels sit at column 0,
//! one blank line between function definitions, `target datalayout` /
//! `target triple` at the top.
package Lyric.LlvmIr

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Char as Ch
import Lyric.LlvmTypes

// ── Instruction operand shapes ───────────────────────────────────────────────
pub record NArg {
  ty: NType
  value: NValue
  /// Parameter attributes at the call (`byval(%T) align 8`, `sret(%T)`),
  /// which must match the callee's declaration (C ABI, #8009).
  attrs: String = ""
}

pub record NSwitchCase {
  matchVal: Long
  label: String
}

pub record NPhiIncoming {
  value: NValue
  label: String
}

// ── Instructions ─────────────────────────────────────────────────────────────
pub union NInsn {
  // Terminators
  case NRetVoid
  case NRet(ty: NType, value: NValue)
  case NBr(label: String)
  case NCondBr(cond: NValue, thenLabel: String, elseLabel: String)
  case NSwitch(ty: NType, scrutinee: NValue, defaultLabel: String, cases: List[NSwitchCase])
  case NUnreachable

  // Memory
  case NAlloca(dest: String, ty: NType)
  case NLoad(dest: String, ty: NType, ptr: NValue)
  case NStore(ty: NType, value: NValue, ptr: NValue)
  case NGEP(dest: String, ty: NType, ptr: NValue, indices: List[NArg])
  /// `%dest = sizeof(ty)` as an `i64`, computed by LLVM from the target
  /// datalayout (`ptrtoint (T* getelementptr (T, T* null, i32 1) to i64)`),
  /// so allocation sizes follow the target's pointer width and alignment.
  case NSizeOf(dest: String, ty: NType)
  /// `%dest = insertvalue aggTy agg, elemTy elem, index`: a copy of the
  /// first-class aggregate `agg` with field `index` replaced.  By-value
  /// records (docs/67 §4.2) are built from `undef` through a chain of these.
  case NInsertValue(dest: String, aggTy: NType, agg: NValue, elemTy: NType, elem: NValue, index: Int)
  /// `%dest = extractvalue aggTy agg, index`: field `index` of a first-class
  /// aggregate.
  case NExtractValue(dest: String, aggTy: NType, agg: NValue, index: Int)

  // Integer arithmetic
  case NAdd(dest: String, ty: NType, a: NValue, b: NValue)
  case NSub(dest: String, ty: NType, a: NValue, b: NValue)
  case NMul(dest: String, ty: NType, a: NValue, b: NValue)
  case NSDiv(dest: String, ty: NType, a: NValue, b: NValue)
  case NSRem(dest: String, ty: NType, a: NValue, b: NValue)
  /// Unsigned division/remainder — Byte arithmetic (#4628).
  case NUDiv(dest: String, ty: NType, a: NValue, b: NValue)
  case NURem(dest: String, ty: NType, a: NValue, b: NValue)

  // Float arithmetic
  // Floating-point operations on `ty`, `NDouble` or `NFloat` (D155).
  case NFAdd(dest: String, ty: NType, a: NValue, b: NValue)
  case NFSub(dest: String, ty: NType, a: NValue, b: NValue)
  case NFMul(dest: String, ty: NType, a: NValue, b: NValue)
  case NFDiv(dest: String, ty: NType, a: NValue, b: NValue)
  case NFRem(dest: String, ty: NType, a: NValue, b: NValue)
  case NFNeg(dest: String, ty: NType, a: NValue)

  // Bitwise
  case NShl(dest: String, ty: NType, a: NValue, b: NValue)
  case NAShr(dest: String, ty: NType, a: NValue, b: NValue)
  /// Logical (zero-filling) right shift — Byte is unsigned (#4628).
  case NLShr(dest: String, ty: NType, a: NValue, b: NValue)
  case NAnd(dest: String, ty: NType, a: NValue, b: NValue)
  case NOr(dest: String, ty: NType, a: NValue, b: NValue)
  case NXor(dest: String, ty: NType, a: NValue, b: NValue)

  // Comparison
  case NICmp(dest: String, pred: ICmpPred, ty: NType, a: NValue, b: NValue)
  case NFCmp(dest: String, pred: FCmpPred, ty: NType, a: NValue, b: NValue)

  // Conversion
  case NSExt(dest: String, fromTy: NType, value: NValue, toTy: NType)
  case NZExt(dest: String, fromTy: NType, value: NValue, toTy: NType)
  case NTrunc(dest: String, fromTy: NType, value: NValue, toTy: NType)
  case NBitcast(dest: String, fromTy: NType, value: NValue, toTy: NType)
  case NSIToFP(dest: String, fromTy: NType, value: NValue, toTy: NType)
  case NFPToSI(dest: String, fromTy: NType, value: NValue, toTy: NType)
  // `float` -> `double` (exact) and `double` -> `float` (round to nearest even).
  case NFPExt(dest: String, value: NValue)
  case NFPTrunc(dest: String, value: NValue)
  case NPtrToInt(dest: String, fromTy: NType, value: NValue, toTy: NType)
  case NIntToPtr(dest: String, fromTy: NType, value: NValue, toTy: NType)

  // Calls.  `fn` is usually NGlobal for direct calls, NLocal for
  // indirect calls through a loaded function pointer.  An empty `dest`
  // discards the result (the call is emitted without a name).
  case NCall(dest: String, retTy: NType, fn: NValue, args: List[NArg])
  case NCallVoid(fn: NValue, args: List[NArg])

  // SSA merge
  case NPhi(dest: String, ty: NType, incoming: List[NPhiIncoming])

  // Basic-block marker (renders as `name:` at column 0)
  case NLabel(name: String)

  // `; text` — debugging aid; carries no semantics.
  case NComment(text: String)
}

// ── Functions / globals / package ────────────────────────────────────────────
pub record NParam {
  name: String
  ty: NType
  /// Parameter attributes (`byval(%T) align 8`, `sret(%T) align 4`) for a
  /// C-ABI declaration (#8009).
  attrs: String = ""
}

pub record NFunc {
  name: String
  params: List[NParam]
  retTy: NType
  isPublic: Bool
  /// true = `declare` only (extern func / runtime intrinsics)
  isExtern: Bool
  body: List[NInsn]
  /// e.g. "nounwind"; rendered after the parameter list
  attributes: List[String]
  /// The linkage words of a separately compiled build (`hidden`, `weak_odr`); "" derives them from `isPublic`.
  linkage: String = ""
}

/// A global constant.  The initializer (and its type, which for string
/// literals includes the inline `[N x i8]` data array) is pre-rendered
/// by the codegen's typed helpers; `emitGlobal` only assembles the line.
pub record NGlobalDef {
  name: String
  /// e.g. "private unnamed_addr constant"
  linkage: String
  tyStr: String
  initStr: String
  align: Int
}

pub record NTypeDefn {
  name: String
  fields: List[NType]
}

pub record NPackage {
  name: String
  triple: String
  types: List[NTypeDefn]
  globals: List[NGlobalDef]
  functions: List[NFunc]
  externDecls: List[NFunc]
  /// Library names from `@nativeLib` annotations, threaded to the
  /// linker invocation (N4.3 / N6.1).
  nativeLibs: List[String]
  /// Source function and module-global symbols to the package that declares them; anything absent is a per-module
  /// helper.  `exported` holds those another module may name (docs/76 N-P0).
  owners: Map[String, String] = newMap()
  exported: Map[String, Bool] = newMap()
}

// ── Datalayout selection ─────────────────────────────────────────────────────
/// The `target datalayout` string for a Phase 1 triple (D-N-008).
/// macOS layouts use Mach-O mangling (`m:o`) — including x86-64, where
/// the plan's "same as Linux" note would mis-mangle symbols — and Windows
/// layouts COFF mangling (`m:w`, docs/67 G9; clang 18's
/// x86_64-pc-windows-msvc layout).
pub func datalayoutForTriple(triple: in String): String {
  val isApple = Str.contains(triple, "apple")
  val isWindows = Str.contains(triple, "windows")
  if Str.startsWith(triple, "x86_64") {
    if isWindows {
      "e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
    } else if isApple {
      "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-f80:128-n8:16:32:64-S128"
    } else {
      "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-f80:128-n8:16:32:64-S128"
    }
  } else if Str.startsWith(triple, "aarch64") or Str.startsWith(triple, "arm64") {
    if isApple {
      "e-m:o-i64:64-i128:128-n32:64-S128"
    } else {
      "e-m:e-i8:8:32-i16:16:32-i64:64-i128:128-n32:64-S128"
    }
  } else if Str.startsWith(triple, "wasm32") {
    // Pinned (rather than left to clang) so the 4-byte-pointer assumption
    // behind `ptrBytesForTriple` is explicit; matches clang 18's wasm32 layout.
    "e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-n32:64-S128-ni:1:10:20"
  } else {
    // Unknown triple: emit no datalayout line and let clang derive it
    // from the triple.  Signalled by the empty string.
    ""
  }
}

// ── Escaping ─────────────────────────────────────────────────────────────────
func byteToHex2(b: in Int): String {
  val digits = "0123456789ABCDEF"
  Str.substring(digits, b / 16, 1) + Str.substring(digits, b % 16, 1)
}

/// Render raw bytes as the body of a `c"..."` array constant.  Printable
/// ASCII (except `"` and `\`) passes through; everything else escapes as
/// `\XX` uppercase hex, which is the only escape form `.ll` accepts.
/// Pieces accumulate into a list joined once at the end — per-byte `+`
/// concatenation is quadratic on large string literals (#4629).
pub func escapeIrBytes(bytes: in slice[Byte]): String {
  val pieces: List[String] = newList()
  var i = 0
  while i < bytes.length {
    val b = bytes[i].toInt()
    if b >= 32 and b <= 126 and b != 34 and b != 92 {
      pieces.add("" + Ch.fromInt(b))
    } else {
      pieces.add("\\" + byteToHex2(b))
    }
    i = i + 1
  }
  Str.joinList("", pieces)
}

// ── Rendering ────────────────────────────────────────────────────────────────
func icmpPredString(p: in ICmpPred): String {
  match p {
    case IEq -> "eq"
    case INe -> "ne"
    case ISlt -> "slt"
    case ISle -> "sle"
    case ISgt -> "sgt"
    case ISge -> "sge"
    case IUlt -> "ult"
    case IUle -> "ule"
    case IUgt -> "ugt"
    case IUge -> "uge"
  }
}

func fcmpPredString(p: in FCmpPred): String {
  match p {
    case FOeq -> "oeq"
    case FOne -> "one"
    case FOlt -> "olt"
    case FOle -> "ole"
    case FOgt -> "ogt"
    case FOge -> "oge"
    case FUne -> "une"
  }
}

func isUnitNType(t: in NType): Bool {
  match t {
    case NVoid -> true
    case _ -> false
  }
}

func renderArgs(args: in List[NArg]): String {
  var acc = ""
  var i = 0
  while i < args.count {
    if i > 0 {
      acc = acc + ", "
    }
    if isUnitNType(args[i].ty) {
      acc = acc + "i8 undef"
    } else if args[i].attrs.length > 0 {
      acc = acc + nTypeToIrString(args[i].ty) + " " + args[i].attrs + " " + nValueOperandString(args[i].value)
    } else {
      acc = acc + nValueTypedString(args[i].ty, args[i].value)
    }
    i = i + 1
  }
  acc
}

func renderBin(op: in String, dest: in String, ty: in NType, a: in NValue, b: in NValue): String {
  "  %" + quoteIrIdent(dest) + " = " + op + " " + nTypeToIrString(ty) + " " + nValueOperandString(a) + ", " +
    nValueOperandString(b)
}

func renderFBin(op: in String, dest: in String, ty: in NType, a: in NValue, b: in NValue): String {
  "  %" + quoteIrIdent(dest) + " = " + op + " " + nTypeToIrString(ty) + " " + nValueOperandString(a) + ", " +
    nValueOperandString(b)
}

func renderConv(op: in String, dest: in String, fromTy: in NType, value: in NValue, toTy: in NType): String {
  "  %" + quoteIrIdent(dest) + " = " + op + " " + nTypeToIrString(fromTy) + " " + nValueOperandString(value) + " to " +
    nTypeToIrString(toTy)
}

/// A float-to-signed-integer conversion, saturating: an out-of-range value
/// clamps to the target's minimum or maximum and NaN gives 0, which is what
/// .NET (9 and later) and the JVM do.  A plain `fptosi` yields poison there
/// (#8375).  `Lyric.LlvmCodegen.runtimeDecls` declares the intrinsics.
func renderFPToSISat(dest: in String, fromTy: in NType, value: in NValue, toTy: in NType): String {
  "  %" + quoteIrIdent(dest) + " = call " + nTypeToIrString(toTy) + " @" + fpToSISatIntrinsic(fromTy, toTy) + "(" +
    nTypeToIrString(fromTy) +
    " " +
    nValueOperandString(value) +
    ")"
}

/// `llvm.fptosi.sat.<int>.<float>` for one conversion's operand types.
pub func fpToSISatIntrinsic(fromTy: in NType, toTy: in NType): String {
  val fromSuffix = match fromTy { case NFloat -> "f32"; case _ -> "f64" }
  "llvm.fptosi.sat." + nTypeToIrString(toTy) + "." + fromSuffix
}

/// Render one instruction (or label / comment) as its `.ll` line.
pub func emitInsn(i: in NInsn): String {
  match i {
    case NRetVoid -> "  ret void"
    case NRet(ty, value) -> "  ret " + nValueTypedString(ty, value)
    case NBr(label) -> "  br label %" + quoteIrIdent(label)
    case NCondBr(cond, thenLabel, elseLabel) -> {
      "  br i1 " + nValueOperandString(cond) + ", label %" + quoteIrIdent(thenLabel) + ", label %" + quoteIrIdent(elseLabel)
    }
    case NSwitch(ty, scrutinee, defaultLabel, cases) -> {
      var acc = "  switch " + nTypeToIrString(ty) + " " + nValueOperandString(scrutinee) + ", label %" +
        quoteIrIdent(defaultLabel) +
        " ["
      var ci = 0
      while ci < cases.count {
        acc = acc + " " + nTypeToIrString(ty) + " " + cases[ci].matchVal.toString() + ", label %" +
          quoteIrIdent(cases[ci].label)
        ci = ci + 1
      }
      acc + " ]"
    }
    case NUnreachable -> "  unreachable"
    case NAlloca(dest, ty) -> "  %" + quoteIrIdent(dest) + " = alloca " + nTypeToIrString(ty)
    case NLoad(dest, ty, ptr) -> {
      "  %" + quoteIrIdent(dest) + " = load " + nTypeToIrString(ty) + ", " + nTypeToIrString(ty) + "* " +
        nValueOperandString(ptr)
    }
    case NStore(ty, value, ptr) -> {
      "  store " + nValueTypedString(ty, value) + ", " + nTypeToIrString(ty) + "* " + nValueOperandString(ptr)
    }
    case NGEP(dest, ty, ptr, indices) -> {
      "  %" + quoteIrIdent(dest) + " = getelementptr inbounds " + nTypeToIrString(ty) + ", " + nTypeToIrString(ty) + "* " +
        nValueOperandString(ptr) +
        ", " +
        renderArgs(indices)
    }
    case NSizeOf(dest, ty) -> {
      "  %" + quoteIrIdent(dest) + " = ptrtoint " + nTypeToIrString(ty) + "* getelementptr (" + nTypeToIrString(ty) + ", " +
        nTypeToIrString(ty) +
        "* null, i32 1) to i64"
    }
    case NInsertValue(dest, aggTy, agg, elemTy, elem, index) -> {
      "  %" + quoteIrIdent(dest) + " = insertvalue " + nValueTypedString(aggTy, agg) + ", " +
        nValueTypedString(elemTy, elem) +
        ", " +
        index.toString()
    }
    case NExtractValue(dest, aggTy, agg, index) -> {
      "  %" + quoteIrIdent(dest) + " = extractvalue " + nValueTypedString(aggTy, agg) + ", " + index.toString()
    }
    case NAdd(dest, ty, a, b) -> renderBin("add", dest, ty, a, b)
    case NSub(dest, ty, a, b) -> renderBin("sub", dest, ty, a, b)
    case NMul(dest, ty, a, b) -> renderBin("mul", dest, ty, a, b)
    case NSDiv(dest, ty, a, b) -> renderBin("sdiv", dest, ty, a, b)
    case NSRem(dest, ty, a, b) -> renderBin("srem", dest, ty, a, b)
    case NUDiv(dest, ty, a, b) -> renderBin("udiv", dest, ty, a, b)
    case NURem(dest, ty, a, b) -> renderBin("urem", dest, ty, a, b)
    case NFAdd(dest, ty, a, b) -> renderFBin("fadd", dest, ty, a, b)
    case NFSub(dest, ty, a, b) -> renderFBin("fsub", dest, ty, a, b)
    case NFMul(dest, ty, a, b) -> renderFBin("fmul", dest, ty, a, b)
    case NFDiv(dest, ty, a, b) -> renderFBin("fdiv", dest, ty, a, b)
    case NFRem(dest, ty, a, b) -> renderFBin("frem", dest, ty, a, b)
    case NFNeg(dest, ty, a) -> "  %" + quoteIrIdent(dest) + " = fneg " + nTypeToIrString(ty) + " " +
      nValueOperandString(a)
    case NShl(dest, ty, a, b) -> renderBin("shl", dest, ty, a, b)
    case NAShr(dest, ty, a, b) -> renderBin("ashr", dest, ty, a, b)
    case NLShr(dest, ty, a, b) -> renderBin("lshr", dest, ty, a, b)
    case NAnd(dest, ty, a, b) -> renderBin("and", dest, ty, a, b)
    case NOr(dest, ty, a, b) -> renderBin("or", dest, ty, a, b)
    case NXor(dest, ty, a, b) -> renderBin("xor", dest, ty, a, b)
    case NICmp(dest, pred, ty, a, b) -> renderBin("icmp " + icmpPredString(pred), dest, ty, a, b)
    case NFCmp(dest, pred, ty, a, b) -> renderFBin("fcmp " + fcmpPredString(pred), dest, ty, a, b)
    case NSExt(dest, fromTy, value, toTy) -> renderConv("sext", dest, fromTy, value, toTy)
    case NZExt(dest, fromTy, value, toTy) -> renderConv("zext", dest, fromTy, value, toTy)
    case NTrunc(dest, fromTy, value, toTy) -> renderConv("trunc", dest, fromTy, value, toTy)
    case NBitcast(dest, fromTy, value, toTy) -> renderConv("bitcast", dest, fromTy, value, toTy)
    case NSIToFP(dest, fromTy, value, toTy) -> renderConv("sitofp", dest, fromTy, value, toTy)
    case NFPToSI(dest, fromTy, value, toTy) -> renderFPToSISat(dest, fromTy, value, toTy)
    case NFPExt(dest, value) -> renderConv("fpext", dest, NFloat, value, NDouble)
    case NFPTrunc(dest, value) -> renderConv("fptrunc", dest, NDouble, value, NFloat)
    case NPtrToInt(dest, fromTy, value, toTy) -> renderConv("ptrtoint", dest, fromTy, value, toTy)
    case NIntToPtr(dest, fromTy, value, toTy) -> renderConv("inttoptr", dest, fromTy, value, toTy)
    case NCall(dest, retTy, fn, args) -> {
      (if dest.length == 0 { "  call " } else { "  %" + quoteIrIdent(dest) + " = call " }) + nTypeToIrString(retTy) + " " +
        nValueOperandString(fn) +
        "(" +
        renderArgs(args) +
        ")"
    }
    case NCallVoid(fn, args) -> "  call void " + nValueOperandString(fn) + "(" + renderArgs(args) + ")"
    case NPhi(dest, ty, incoming) -> {
      var acc = "  %" + quoteIrIdent(dest) + " = phi " + nTypeToIrString(ty) + " "
      var pi = 0
      while pi < incoming.count {
        if pi > 0 {
          acc = acc + ", "
        }
        acc = acc + "[ " + nValueOperandString(incoming[pi].value) + ", %" + quoteIrIdent(incoming[pi].label) + " ]"
        pi = pi + 1
      }
      acc
    }
    case NLabel(name) -> quoteIrIdent(name) + ":"
    case NComment(text) -> "  ; " + text
  }
}

/// Emit a named struct type definition: `%Name = type { i32, i8* }`.
/// A field-less definition renders as an opaque type (`type {}`).
pub func emitTypeDefn(name: in String, fields: in List[NType]): String {
  if fields.count == 0 {
    "%" + quoteIrIdent(name) + " = type {}"
  } else {
    "%" + quoteIrIdent(name) + " = type " + nStructBodyString(fields)
  }
}

/// Emit a global constant line.
pub func emitGlobal(g: in NGlobalDef): String {
  var line = "@" + quoteIrIdent(g.name) + " = " + g.linkage + " " + g.tyStr +
    (if g.initStr.length > 0 { " " + g.initStr } else { "" })
  if g.align > 0 {
    line = line + ", align " + g.align.toString()
  }
  line
}

func renderParams(params: in List[NParam], withNames: in Bool): String {
  var acc = ""
  var i = 0
  while i < params.count {
    if i > 0 {
      acc = acc + ", "
    }
    acc = acc + nTypeToIrString(unitOperandType(params[i].ty))
    if params[i].attrs.length > 0 {
      acc = acc + " " + params[i].attrs
    }
    if withNames {
      acc = acc + " %" + quoteIrIdent(params[i].name)
    }
    i = i + 1
  }
  acc
}

/// Emit a `declare` line for an extern function.
pub func emitFuncDecl(f: in NFunc): String {
  val vis = if f.linkage.length > 0 { f.linkage + " " } else { "" }
  var line = "declare " + vis + nTypeToIrString(f.retTy) + " @" + quoteIrIdent(f.name) + "(" +
    renderParams(f.params, false) +
    ")"
  var ai = 0
  while ai < f.attributes.count {
    line = line + " " + f.attributes[ai]
    ai = ai + 1
  }
  line
}

/// Emit a full `define ... { ... }` block.
pub func emitFuncDefn(f: in NFunc): String {
  val linkage = if f.linkage.length > 0 { f.linkage + " " } else if f.isPublic { "" } else { "internal " }
  var head = "define " + linkage + nTypeToIrString(f.retTy) + " @" + quoteIrIdent(f.name) + "(" +
    renderParams(f.params, true) +
    ")"
  var ai = 0
  while ai < f.attributes.count {
    head = head + " " + f.attributes[ai]
    ai = ai + 1
  }
  val lines: List[String] = newList()
  // A bare `comdat` names the group after the function, which the module must declare.
  if f.attributes.contains("comdat") {
    lines.add("$" + quoteIrIdent(f.name) + " = comdat any")
  }
  lines.add(head + " {")
  var i = 0
  while i < f.body.count {
    lines.add(emitInsn(f.body[i]))
    i = i + 1
  }
  lines.add("}")
  Str.joinList("\n", lines)
}

/// Emit the whole module: header, type definitions, globals, extern
/// declarations, then function definitions separated by blank lines.
pub func emitModule(pkg: in NPackage): String {
  val lines: List[String] = newList()
  lines.add("; ModuleID = '" + pkg.name + "'")
  val layout = datalayoutForTriple(pkg.triple)
  if layout.length > 0 {
    lines.add("target datalayout = \"" + layout + "\"")
  }
  if pkg.triple.length > 0 {
    lines.add("target triple = \"" + pkg.triple + "\"")
  }
  lines.add("")
  var ti = 0
  while ti < pkg.types.count {
    lines.add(emitTypeDefn(pkg.types[ti].name, pkg.types[ti].fields))
    ti = ti + 1
  }
  if pkg.types.count > 0 {
    lines.add("")
  }
  var gi = 0
  while gi < pkg.globals.count {
    lines.add(emitGlobal(pkg.globals[gi]))
    gi = gi + 1
  }
  if pkg.globals.count > 0 {
    lines.add("")
  }
  var ei = 0
  while ei < pkg.externDecls.count {
    lines.add(emitFuncDecl(pkg.externDecls[ei]))
    ei = ei + 1
  }
  if pkg.externDecls.count > 0 {
    lines.add("")
  }
  var fi = 0
  while fi < pkg.functions.count {
    lines.add(emitFuncDefn(pkg.functions[fi]))
    lines.add("")
    fi = fi + 1
  }
  Str.joinList("\n", lines)
}

// ── Separate compilation (docs/76 N-P0) ──────────────────────────────────────
/// The names after `@` in rendered IR: every symbol `text` may refer to.
func symbolRefs(text: in String): List[String] {
  val refs: List[String] = newList()
  // Splitting at `@` visits only the text that follows one.
  val parts = Str.split(text, "@")
  var i = 1
  while i < parts.length {
    val part = parts[i]
    var j = 0
    if part.length > 0 and Str.substring(part, 0, 1) == "\"" {
      j = 1
      while j < part.length and Str.substring(part, j, 1) != "\"" {
        j = j + 1
      }
      refs.add(Str.substring(part, 1, j - 1))
    } else {
      while j < part.length and isIrNameChar(Str.substring(part, j, 1)) {
        j = j + 1
      }
      refs.add(Str.substring(part, 0, j))
    }
    i = i + 1
  }
  refs
}

/// The names the rendered definition of `f` refers to.
pub func symbolsReferencedBy(f: in NFunc): List[String] {
  symbolRefs(emitFuncDefn(f))
}

func isIrNameChar(c: in String): Bool {
  Str.indexOf("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.$-", c) != None
}

/// One of the objects `pkg` splits into (docs/76 §3).  A symbol owned by a package in `elsewhere` (or, when
/// `onlyMine` is non-empty, outside it) is only declared here; the others are defined, `hidden` when another
/// object may name them.  Definitions nothing reachable refers to are dropped, so an object never refers to a
/// symbol no object defines.  `exportAll` makes every owned definition visible to the other objects: the program
/// holds the standard library's definitions, which a prebuilt library may name.
pub func partitionNativePackage(
  pkg: in NPackage,
  onlyMine: in Map[String, Bool],
  elsewhere: in Map[String, Bool],
  exportAll: in Bool,
): NPackage {
  val library = onlyMine.count > 0
  val fnByName: Map[String, NFunc] = newMap()
  val globalByName: Map[String, NGlobalDef] = newMap()
  val roots: List[String] = newList()
  val defined: Map[String, Bool] = newMap()
  for f in pkg.functions {
    fnByName[f.name] = f
    val (mine, visible) = ownedPlace(pkg, f.name, onlyMine, elsewhere, exportAll)
    if mine {
      defined[f.name] = true
      if visible or (not library and f.isPublic) or f.linkage == "weak_odr" {
        roots.add(f.name)
      }
    }
  }
  for g in pkg.globals {
    globalByName[g.name] = g
    val (mine, visible) = ownedPlace(pkg, g.name, onlyMine, elsewhere, exportAll)
    if mine {
      defined[g.name] = true
      if visible {
        roots.add(g.name)
      }
    }
  }
  val live: Map[String, Bool] = newMap()
  val declared: Map[String, Bool] = newMap()
  var i = 0
  while i < roots.count {
    live[roots[i]] = true
    i = i + 1
  }
  i = 0
  while i < roots.count {
    val name = roots[i]
    i = i + 1
    val text = match mapGet(fnByName, name) {
      case Some(f) -> emitFuncDefn(f)
      case None -> match mapGet(globalByName, name) { case Some(g) -> emitGlobal(g); case None -> "" }
    }
    for r in symbolRefs(text) {
      if defined.containsKey(r) {
        if not live.containsKey(r) {
          live[r] = true
          roots.add(r)
        }
      } else if fnByName.containsKey(r) or globalByName.containsKey(r) {
        declared[r] = true
      }
    }
  }
  val functions: List[NFunc] = newList()
  val globals: List[NGlobalDef] = newList()
  val externDecls: List[NFunc] = newList()
  for d in pkg.externDecls {
    externDecls.add(d)
  }
  val noBody: List[NInsn] = newList()
  val noAttrs: List[String] = newList()
  for f in pkg.functions {
    if live.containsKey(f.name) {
      val (_, visible) = ownedPlace(pkg, f.name, onlyMine, elsewhere, exportAll)
      functions.add(if visible { f.copy(linkage = "hidden") } else { f })
    } else if declared.containsKey(f.name) {
      externDecls.add(f.copy(isExtern = true, body = noBody, attributes = noAttrs, linkage = "hidden"))
    }
  }
  for g in pkg.globals {
    if live.containsKey(g.name) {
      val (_, visible) = ownedPlace(pkg, g.name, onlyMine, elsewhere, exportAll)
      globals.add(if visible { g.copy(linkage = "hidden global") } else { g })
    } else if declared.containsKey(g.name) {
      globals.add(g.copy(linkage = "external hidden global", initStr = ""))
    }
  }
  pkg.copy(globals = globals, functions = functions, externDecls = externDecls)
}

/// Whether this object defines `name`, and whether another object may name the definition.
func ownedPlace(
  pkg: in NPackage,
  name: in String,
  onlyMine: in Map[String, Bool],
  elsewhere: in Map[String, Bool],
  exportAll: in Bool,
): (Bool, Bool) {
  match mapGet(pkg.owners, name) {
    case Some(owner) -> {
      val mine = if onlyMine.count > 0 { onlyMine.containsKey(owner) } else { not elsewhere.containsKey(owner) };
      (mine, mine and (exportAll or pkg.exported.containsKey(name)))
    }
    case None -> (true, false)
  }
}

/// `pkg` with a reference to the runtime ABI symbol its object was compiled for, so linking it against an
/// incompatible `lyric_rt` fails (docs/76 §6).
pub func withRuntimeAbiReference(pkg: in NPackage): NPackage {
  val globals: List[NGlobalDef] = newList()
  for g in pkg.globals {
    globals.add(g)
  }
  val symbol = "lyric_rt_abi_v" + runtimeAbiVersion.toString()
  globals.add(NGlobalDef(name = symbol, linkage = "external constant", tyStr = "i32", initStr = "", align = 4))
  globals.add(
    NGlobalDef(
      name = "llvm.used",
      linkage = "appending global",
      tyStr = "[1 x i8*]",
      initStr = "[i8* bitcast (i32* @" + symbol + " to i8*)], section \"llvm.metadata\"",
      align = 0
    )
  )
  pkg.copy(globals = globals)
}

/// The `LYRIC_RT_ABI` of `lyric-rt/include/lyric_rt.h` this code generator targets (docs/76 §6).
pub val runtimeAbiVersion: Int = 1

/// The version of what this code generator does that a prebuilt library's consumer depends on (docs/76 §4.1): the
/// layouts it computes, the retain and release convention, vtable slot order and symbol naming.  Bump it for any
/// change to those; libraries compiled for another version are refused (B0067).
pub val nativeAbiVersion: Int = 1

/// `pkg` with every defined function marked for AddressSanitizer: clang instruments an `.ll` input only where the
/// function says so.
pub func withAddressSanitizer(pkg: in NPackage): NPackage {
  val functions: List[NFunc] = newList()
  for f in pkg.functions {
    val attributes: List[String] = newList()
    for a in f.attributes {
      attributes.add(a)
    }
    attributes.add("sanitize_address")
    functions.add(f.copy(attributes = attributes))
  }
  pkg.copy(functions = functions)
}
