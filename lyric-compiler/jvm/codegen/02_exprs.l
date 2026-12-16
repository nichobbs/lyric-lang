//! jvm/codegen/02_exprs.l — Jvm.Codegen: expression lowering.
//!
//! Part of the Jvm.Codegen package (split from codegen.l; see docs/44 J0).
//! lowerExpr and its comparison, boolean-condition, if/block, interpolated-string,
//! and boxing helpers.
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.String
import Lyric.Parser
// Aliased rather than plain: `Lyric.Lexer` and `Lyric.Parser` both export
// span helpers, and an unqualified import would let a future name defined in
// both resolve by registration order with no ambiguity diagnostic (#6286;
// mirrors `05_stmts.l`'s identical import).
import Lyric.Lexer as Lex
import Lyric.Lexer.{Span}
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi

func jvmSimpleTypeEq(a: in JvmType, b: in JvmType): Bool {
  match a {
    case JInt -> match b { case JInt -> true; case _ -> false }
    case JLong -> match b { case JLong -> true; case _ -> false }
    case JDouble -> match b { case JDouble -> true; case _ -> false }
    case JBoolean -> match b { case JBoolean -> true; case _ -> false }
    case JChar -> match b { case JChar -> true; case _ -> false }
    case JByte -> match b { case JByte -> true; case _ -> false }
    case JRef(ca) -> match b { case JRef(cb) -> ca == cb; case _ -> false }
    case _ -> false
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared bytecode-construction helpers for the Double normalizer below: every
// branch stores its result to a slot rather than leaving it on the stack (see
// the StackMapTable note on `emitNormalizeDoubleString`), so these operate on
// slot numbers rather than composing on the stack.
// ─────────────────────────────────────────────────────────────────────────────
// Push a String literal and store it to a fresh slot; returns the slot.
func emitLiteralSlot(ctx: in FuncCtx, insns: in List[LInsn], s: in String): Int {
  val strTy = JRef(className = "java/lang/String")
  insns.add(LPushString(s = s))
  val slot = allocSlot(ctx, "__dblstr_lit_" + freshLabel(ctx), strTy)
  emitStore(insns, slot, strTy)
  slot
}

// Join the Strings held in `slots` (in order) via StringBuilder, leaving the
// joined String on the stack.  Stack in: empty; stack out: [String].
func emitConcatSlots(ctx: in FuncCtx, insns: in List[LInsn], slots: in List[Int]): Unit {
  val strTy = JRef(className = "java/lang/String")
  insns.add(LNew(className = "java/lang/StringBuilder"))
  insns.add(LDup)
  val initPs: List[JvmType] = newList()
  insns.add(LInvokespecial(owner = "java/lang/StringBuilder", name = "<init>", params = initPs, ret = JVoid))
  val appPs: List[JvmType] = newList()
  appPs.add(strTy)
  var i = 0
  while i < slots.count {
    emitLoad(insns, slots[i], strTy)
    insns.add(
      LInvokevirtual(
        owner = "java/lang/StringBuilder",
        name = "append",
        params = appPs,
        ret = JRef(className = "java/lang/StringBuilder")
      )
    )
    i = i + 1
  }
  val tsPs: List[JvmType] = newList()
  insns.add(LInvokevirtual(owner = "java/lang/StringBuilder", name = "toString", params = tsPs, ret = strTy))
}

// `String.length()` on the String already on the stack.  Stack: [String] -> [Int].
func emitStrLen(insns: in List[LInsn]): Unit {
  val ps: List[JvmType] = newList()
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "length", params = ps, ret = JInt))
}

// `String.substring(int)` — receiver + start index already on the stack.
// Stack: [String, Int] -> [String].
func emitStrSubstringFrom(insns: in List[LInsn]): Unit {
  val ps: List[JvmType] = newList()
  ps.add(JInt)
  insns.add(
    LInvokevirtual(
      owner = "java/lang/String",
      name = "substring",
      params = ps,
      ret = JRef(className = "java/lang/String")
    )
  )
}

// `String.substring(int, int)` — receiver + begin + end already on the stack.
// Stack: [String, Int, Int] -> [String].
func emitStrSubstringRange(insns: in List[LInsn]): Unit {
  val ps: List[JvmType] = newList()
  ps.add(JInt)
  ps.add(JInt)
  insns.add(
    LInvokevirtual(
      owner = "java/lang/String",
      name = "substring",
      params = ps,
      ret = JRef(className = "java/lang/String")
    )
  )
}

// If `negSlot` (a JBoolean local) is true, prefix `bodySlot`'s String with
// "-"; otherwise copy it unchanged.  Result written to `outSlot` (may alias
// `bodySlot`).  Stack in/out: empty.
func emitApplyNegPrefix(
  ctx: in FuncCtx, insns: in List[LInsn], negSlot: in Int, bodySlot: in Int, outSlot: in Int
): Unit {
  val strTy = JRef(className = "java/lang/String")
  emitLoad(insns, negSlot, JBoolean)
  val posLabel = freshLabel(ctx)
  val doneLabel = freshLabel(ctx)
  insns.add(LIfeq(label = posLabel))
  val dashSlot = emitLiteralSlot(ctx, insns, "-")
  val pieces: List[Int] = newList()
  pieces.add(dashSlot)
  pieces.add(bodySlot)
  emitConcatSlots(ctx, insns, pieces)
  emitStore(insns, outSlot, strTy)
  insns.add(LGoto(label = doneLabel))
  insns.add(LLabel(name = posLabel))
  emitLoad(insns, bodySlot, strTy)
  emitStore(insns, outSlot, strTy)
  insns.add(LLabel(name = doneLabel))
}

// #4688: strip a trailing ".0" from the fixed-point Double string held in
// `sSlot`, so a whole-valued Double stringifies as "1500" instead of Java's
// "1500.0" — matching .NET's default `Double.ToString()`, which never emits a
// trailing ".0".  A genuine fractional part (e.g. "1500.5") is left
// untouched.  Mutates `sSlot`; stack in/out: empty.
func emitStripTrailingDotZero(ctx: in FuncCtx, insns: in List[LInsn], sSlot: in Int): Unit {
  val strTy = JRef(className = "java/lang/String")
  emitLoad(insns, sSlot, strTy)
  insns.add(LPushString(s = ".0"))
  val ewPs: List[JvmType] = newList()
  ewPs.add(strTy)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "endsWith", params = ewPs, ret = JBoolean))
  val skipLabel = freshLabel(ctx)
  val doneLabel = freshLabel(ctx)
  insns.add(LIfeq(label = skipLabel))
  // Strip: substring(0, s.length() - 2), then overwrite sSlot so the
  // operand stack is empty again before the `goto` to the merge point.
  emitLoad(insns, sSlot, strTy)
  emitStrLen(insns)
  insns.add(LIconst(v = 2))
  insns.add(LIsub)
  val lenSlot = allocSlot(ctx, "__dblstr_len_" + freshLabel(ctx), JInt)
  emitStore(insns, lenSlot, JInt)
  emitLoad(insns, sSlot, strTy)
  insns.add(LIconst(v = 0))
  emitLoad(insns, lenSlot, JInt)
  emitStrSubstringRange(insns)
  emitStore(insns, sSlot, strTy)
  insns.add(LGoto(label = doneLabel))
  insns.add(LLabel(name = skipLabel))
  insns.add(LLabel(name = doneLabel))
}

// #4688 / #5660: normalize the `String.valueOf(double)` / `Double.toString`
// result already on the stack onto .NET's default `Double.ToString()`
// rendering.  Java and .NET agree on the digits (both use a shortest
// round-trippable decimal expansion) but disagree on (a) whether a whole
// value keeps a trailing ".0" (#4688) and (b) the magnitude thresholds for
// switching to scientific ("E") notation (#5660): Java switches at
// |value| >= 1e7 or < 1e-3, .NET at |value| >= 1e17 or < 1e-4.  So a value
// can land in three different regimes:
//   1. Neither target uses scientific notation — Java's fixed-point range is
//      a strict subset of .NET's, so the #4688 trailing-".0" strip is the
//      only work needed.
//   2. Java uses scientific notation but the magnitude is still within
//      .NET's (wider) fixed-point range (1e-4 <= |value| < 1e17) — Java's
//      "D.DDDEn" digits are re-laid-out into plain decimal by shifting the
//      point per the exponent.
//   3. The magnitude is outside .NET's fixed-point range too — both targets
//      use scientific notation, but .NET's format differs from Java's (no
//      forced ".0" mantissa suffix, an explicit "+"/"-" exponent sign, and
//      the exponent zero-padded to at least 2 digits), so the digits are
//      re-assembled into .NET's own spelling.
//
// Stack in: [String]; stack out: [String].
//
// This codegen's StackMapTable frames (`lowering.l`'s per-function
// `full_frame` emission) declare an EMPTY operand stack at every branch
// target — every branchy path below stores its result to a slot before a
// `goto`/label and reloads after the merge, never leaving a value on the
// stack across one.
// `Double`: .NET's fixed-point range is -4 <= exp <= 16.
func emitNormalizeDoubleString(ctx: in FuncCtx, insns: in List[LInsn]): Unit {
  emitNormalizeFloatingString(ctx, insns, 16)
}

// `Float` (D155): `String.valueOf(float)` is the shortest round-tripping
// binary32 decimal, as `Single.ToString()` is; .NET's fixed-point range for
// binary32 is -4 <= exp <= 8, and Java's own (1e-3 <= |v| < 1e7) lies inside
// it, so the same three regimes apply.
func emitNormalizeFloatString(ctx: in FuncCtx, insns: in List[LInsn]): Unit {
  emitNormalizeFloatingString(ctx, insns, 8)
}

// Java's scientific form always has a digit after the point, so where one
// significant digit already round-trips (the smallest subnormals: 4.9E-324
// for Double.MIN_VALUE, 1.4E-45 for Float.MIN_VALUE) it prints two, while
// .NET prints the one (5E-324, 1E-45) (#7987).  For a two-digit mantissa,
// this rounds to one digit and keeps it when parsing it back gives the same
// value: `sig`/`exp` become that digit and its exponent.
func emitShortenTwoDigitMantissa(
  ctx: in FuncCtx,
  insns: in List[LInsn],
  sigSlot: in Int,
  expSlot: in Int,
  digitsMantissaSlot: in Int,
  expStrSlot: in Int,
  isFloat: in Bool,
): Unit {
  val strTy = JRef(className = "java/lang/String")
  val numTy = if isFloat { JFloat } else { JDouble }
  val skipLabel = freshLabel(ctx)

  emitLoad(insns, sigSlot, strTy)
  emitStrLen(insns)
  insns.add(LIconst(v = 2))
  insns.add(LIfIcmpne(label = skipLabel))

  val eSlot = allocSlot(ctx, "__dblstr_e_" + freshLabel(ctx), strTy)
  insns.add(LPushString(s = "E"))
  emitStore(insns, eSlot, strTy)

  // orig = parse(digitsMantissa + "E" + expStr), the magnitude.
  val origPieces: List[Int] = newList()
  origPieces.add(digitsMantissaSlot)
  origPieces.add(eSlot)
  origPieces.add(expStrSlot)
  emitConcatSlots(ctx, insns, origPieces)
  emitParseFloating(insns, isFloat)
  val origSlot = allocSlot(ctx, "__dblstr_orig_" + freshLabel(ctx), numTy)
  emitStore(insns, origSlot, numTy)

  // r = digit0 + (digit1 >= 5 ? 1 : 0)
  val rSlot = allocSlot(ctx, "__dblstr_r_" + freshLabel(ctx), JInt)
  emitSigDigitAt(insns, sigSlot, 0)
  emitStore(insns, rSlot, JInt)
  val noRoundLabel = freshLabel(ctx)
  emitSigDigitAt(insns, sigSlot, 1)
  insns.add(LIconst(v = 5))
  insns.add(LIfIcmplt(label = noRoundLabel))
  emitLoad(insns, rSlot, JInt)
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  emitStore(insns, rSlot, JInt)
  insns.add(LLabel(name = noRoundLabel))

  // A carry to 10 is 1 at the next exponent.
  val cExpSlot = allocSlot(ctx, "__dblstr_cexp_" + freshLabel(ctx), JInt)
  emitLoad(insns, expSlot, JInt)
  emitStore(insns, cExpSlot, JInt)
  val noCarryLabel = freshLabel(ctx)
  emitLoad(insns, rSlot, JInt)
  insns.add(LIconst(v = 10))
  insns.add(LIfIcmpne(label = noCarryLabel))
  insns.add(LIconst(v = 1))
  emitStore(insns, rSlot, JInt)
  emitLoad(insns, cExpSlot, JInt)
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  emitStore(insns, cExpSlot, JInt)
  insns.add(LLabel(name = noCarryLabel))

  val toStrPs: List[JvmType] = newList()
  toStrPs.add(JInt)
  val rStrSlot = allocSlot(ctx, "__dblstr_rs_" + freshLabel(ctx), strTy)
  emitLoad(insns, rSlot, JInt)
  insns.add(LInvokestatic(owner = "java/lang/Integer", name = "toString", params = toStrPs, ret = strTy))
  emitStore(insns, rStrSlot, strTy)
  val cExpStrSlot = allocSlot(ctx, "__dblstr_ces_" + freshLabel(ctx), strTy)
  emitLoad(insns, cExpSlot, JInt)
  insns.add(LInvokestatic(owner = "java/lang/Integer", name = "toString", params = toStrPs, ret = strTy))
  emitStore(insns, cExpStrSlot, strTy)

  // Keep the one-digit form only when it parses back to the same value.
  val candPieces: List[Int] = newList()
  candPieces.add(rStrSlot)
  candPieces.add(eSlot)
  candPieces.add(cExpStrSlot)
  emitConcatSlots(ctx, insns, candPieces)
  emitParseFloating(insns, isFloat)
  emitLoad(insns, origSlot, numTy)
  if isFloat {
    insns.add(LFcmpl)
  } else {
    insns.add(LDcmpl)
  }
  insns.add(LIfne(label = skipLabel))
  emitLoad(insns, rStrSlot, strTy)
  emitStore(insns, sigSlot, strTy)
  emitLoad(insns, cExpSlot, JInt)
  emitStore(insns, expSlot, JInt)
  insns.add(LLabel(name = skipLabel))
}

// Stack in: [String]; stack out: [double] or [float].
func emitParseFloating(insns: in List[LInsn], isFloat: in Bool): Unit {
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/String"))
  if isFloat {
    insns.add(LInvokestatic(owner = "java/lang/Float", name = "parseFloat", params = ps, ret = JFloat))
  } else {
    insns.add(LInvokestatic(owner = "java/lang/Double", name = "parseDouble", params = ps, ret = JDouble))
  }
}

// Pushes the decimal value of the digit at `index` of the string in `slot`.
func emitSigDigitAt(insns: in List[LInsn], slot: in Int, index: in Int): Unit {
  emitLoad(insns, slot, JRef(className = "java/lang/String"))
  insns.add(LIconst(v = index))
  val ps: List[JvmType] = newList()
  ps.add(JInt)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "charAt", params = ps, ret = JChar))
  insns.add(LIconst(v = 48))
  insns.add(LIsub)
}

func emitNormalizeFloatingString(ctx: in FuncCtx, insns: in List[LInsn], maxFixedExp: in Int): Unit {
  val strTy = JRef(className = "java/lang/String")
  val objTy = JRef(className = "java/lang/Object")

  val sSlot = allocSlot(ctx, "__dblstr_s_" + freshLabel(ctx), strTy)
  emitStore(insns, sSlot, strTy)

  // Locate Java's exponent marker 'E' (always uppercase, always present when
  // Java rendered scientific notation).
  emitLoad(insns, sSlot, strTy)
  insns.add(LIconst(v = 69)) // 'E'
  val idxPs: List[JvmType] = newList()
  idxPs.add(JInt)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "indexOf", params = idxPs, ret = JInt))
  val eIdxSlot = allocSlot(ctx, "__dblstr_eidx_" + freshLabel(ctx), JInt)
  emitStore(insns, eIdxSlot, JInt)

  val sciSourceLabel = freshLabel(ctx)
  val endLabel = freshLabel(ctx)
  emitLoad(insns, eIdxSlot, JInt)
  insns.add(LIconst(v = 0))
  insns.add(LIfIcmpge(label = sciSourceLabel))

  // ── Regime 1: Java gave fixed-point notation. ──
  emitStripTrailingDotZero(ctx, insns, sSlot)
  insns.add(LGoto(label = endLabel))

  // ── Java gave scientific notation: parse the "[-]D.DDD" mantissa and the
  // exponent, then re-derive .NET's own rendering from the digits. ──
  insns.add(LLabel(name = sciSourceLabel))

  // mantissaStr = s.substring(0, eIdx); expStr = s.substring(eIdx + 1)
  emitLoad(insns, sSlot, strTy)
  insns.add(LIconst(v = 0))
  emitLoad(insns, eIdxSlot, JInt)
  emitStrSubstringRange(insns)
  val mantissaSlot = allocSlot(ctx, "__dblstr_mant_" + freshLabel(ctx), strTy)
  emitStore(insns, mantissaSlot, strTy)

  emitLoad(insns, sSlot, strTy)
  emitLoad(insns, eIdxSlot, JInt)
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  emitStrSubstringFrom(insns)
  val expStrSlot = allocSlot(ctx, "__dblstr_expstr_" + freshLabel(ctx), strTy)
  emitStore(insns, expStrSlot, strTy)

  // exp = Integer.parseInt(expStr)
  emitLoad(insns, expStrSlot, strTy)
  val parsePs: List[JvmType] = newList()
  parsePs.add(strTy)
  insns.add(LInvokestatic(owner = "java/lang/Integer", name = "parseInt", params = parsePs, ret = JInt))
  val expSlot = allocSlot(ctx, "__dblstr_exp_" + freshLabel(ctx), JInt)
  emitStore(insns, expSlot, JInt)

  // isNeg = mantissaStr.startsWith("-")
  emitLoad(insns, mantissaSlot, strTy)
  insns.add(LPushString(s = "-"))
  val swPs: List[JvmType] = newList()
  swPs.add(strTy)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "startsWith", params = swPs, ret = JBoolean))
  val negSlot = allocSlot(ctx, "__dblstr_neg_" + freshLabel(ctx), JBoolean)
  emitStore(insns, negSlot, JBoolean)

  // digitsMantissa = isNeg ? mantissaStr.substring(1) : mantissaStr
  val digitsMantissaSlot = allocSlot(ctx, "__dblstr_dm_" + freshLabel(ctx), strTy)
  emitLoad(insns, negSlot, JBoolean)
  val notNegLabel = freshLabel(ctx)
  val dmDoneLabel = freshLabel(ctx)
  insns.add(LIfeq(label = notNegLabel))
  emitLoad(insns, mantissaSlot, strTy)
  insns.add(LIconst(v = 1))
  emitStrSubstringFrom(insns)
  emitStore(insns, digitsMantissaSlot, strTy)
  insns.add(LGoto(label = dmDoneLabel))
  insns.add(LLabel(name = notNegLabel))
  emitLoad(insns, mantissaSlot, strTy)
  emitStore(insns, digitsMantissaSlot, strTy)
  insns.add(LLabel(name = dmDoneLabel))

  // intDigitStr = digitsMantissa.substring(0, 1); fracPart = digitsMantissa.substring(2)
  emitLoad(insns, digitsMantissaSlot, strTy)
  insns.add(LIconst(v = 0))
  insns.add(LIconst(v = 1))
  emitStrSubstringRange(insns)
  val intDigitSlot = allocSlot(ctx, "__dblstr_d0_" + freshLabel(ctx), strTy)
  emitStore(insns, intDigitSlot, strTy)

  emitLoad(insns, digitsMantissaSlot, strTy)
  insns.add(LIconst(v = 2))
  emitStrSubstringFrom(insns)
  val fracPartSlot = allocSlot(ctx, "__dblstr_frac_" + freshLabel(ctx), strTy)
  emitStore(insns, fracPartSlot, strTy)

  // sigDigits = fracPart.equals("0") ? intDigitStr : (intDigitStr + fracPart)
  // (Java's shortest round-trip mantissa never carries a trailing zero
  // beyond this single mandatory placeholder digit, so no further trimming
  // of `fracPart` is needed once it is known to be non-"0".)
  emitLoad(insns, fracPartSlot, strTy)
  insns.add(LPushString(s = "0"))
  val eqPs: List[JvmType] = newList()
  eqPs.add(objTy)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "equals", params = eqPs, ret = JBoolean))
  val sigDigitsSlot = allocSlot(ctx, "__dblstr_sig_" + freshLabel(ctx), strTy)
  val fracNonZeroLabel = freshLabel(ctx)
  val sigDoneLabel = freshLabel(ctx)
  insns.add(LIfeq(label = fracNonZeroLabel))
  emitLoad(insns, intDigitSlot, strTy)
  emitStore(insns, sigDigitsSlot, strTy)
  insns.add(LGoto(label = sigDoneLabel))
  insns.add(LLabel(name = fracNonZeroLabel))
  val sigPieces: List[Int] = newList()
  sigPieces.add(intDigitSlot)
  sigPieces.add(fracPartSlot)
  emitConcatSlots(ctx, insns, sigPieces)
  emitStore(insns, sigDigitsSlot, strTy)
  insns.add(LLabel(name = sigDoneLabel))

  emitShortenTwoDigitMantissa(ctx, insns, sigDigitsSlot, expSlot, digitsMantissaSlot, expStrSlot, maxFixedExp == 8)

  // nSig = sigDigits.length()
  emitLoad(insns, sigDigitsSlot, strTy)
  emitStrLen(insns)
  val nSigSlot = allocSlot(ctx, "__dblstr_nsig_" + freshLabel(ctx), JInt)
  emitStore(insns, nSigSlot, JInt)

  // .NET's fixed-point range is -4 <= exp <= 16; outside it, .NET also uses
  // scientific notation (but in its own spelling — see the "sci" arm below).
  val sciTargetLabel = freshLabel(ctx)
  emitLoad(insns, expSlot, JInt)
  insns.add(LIconst(v = -4))
  insns.add(LIfIcmplt(label = sciTargetLabel))
  emitLoad(insns, expSlot, JInt)
  insns.add(LIconst(v = maxFixedExp))
  insns.add(LIfIcmpgt(label = sciTargetLabel))

  // ── Regime 2: reformat as plain fixed-point decimal. ──
  val bodySlot = allocSlot(ctx, "__dblstr_body_" + freshLabel(ctx), strTy)
  val negExpLabel = freshLabel(ctx)
  val fixedBodyDoneLabel = freshLabel(ctx)
  emitLoad(insns, expSlot, JInt)
  insns.add(LIconst(v = 0))
  insns.add(LIfIcmplt(label = negExpLabel))

  // exp >= 0: pointPos = exp + 1 digits precede the decimal point.
  emitLoad(insns, expSlot, JInt)
  insns.add(LIconst(v = 1))
  insns.add(LIadd)
  val pointPosSlot = allocSlot(ctx, "__dblstr_pp_" + freshLabel(ctx), JInt)
  emitStore(insns, pointPosSlot, JInt)

  val wholeNumLabel = freshLabel(ctx)
  val posExpDoneLabel = freshLabel(ctx)
  emitLoad(insns, pointPosSlot, JInt)
  emitLoad(insns, nSigSlot, JInt)
  insns.add(LIfIcmpge(label = wholeNumLabel))
  // pointPos < nSig: a genuine fractional part remains.
  emitLoad(insns, sigDigitsSlot, strTy)
  insns.add(LIconst(v = 0))
  emitLoad(insns, pointPosSlot, JInt)
  emitStrSubstringRange(insns)
  val fracHeadSlot = allocSlot(ctx, "__dblstr_p1_" + freshLabel(ctx), strTy)
  emitStore(insns, fracHeadSlot, strTy)
  emitLoad(insns, sigDigitsSlot, strTy)
  emitLoad(insns, pointPosSlot, JInt)
  emitStrSubstringFrom(insns)
  val fracTailSlot = allocSlot(ctx, "__dblstr_p2_" + freshLabel(ctx), strTy)
  emitStore(insns, fracTailSlot, strTy)
  val dotLitSlot = emitLiteralSlot(ctx, insns, ".")
  val fracPieces: List[Int] = newList()
  fracPieces.add(fracHeadSlot)
  fracPieces.add(dotLitSlot)
  fracPieces.add(fracTailSlot)
  emitConcatSlots(ctx, insns, fracPieces)
  emitStore(insns, bodySlot, strTy)
  insns.add(LGoto(label = posExpDoneLabel))
  insns.add(LLabel(name = wholeNumLabel))
  // pointPos >= nSig: pad with trailing zeros, no decimal point.
  emitLoad(insns, pointPosSlot, JInt)
  emitLoad(insns, nSigSlot, JInt)
  insns.add(LIsub)
  val zerosNeededSlot = allocSlot(ctx, "__dblstr_zn_" + freshLabel(ctx), JInt)
  emitStore(insns, zerosNeededSlot, JInt)
  insns.add(LPushString(s = "0"))
  emitLoad(insns, zerosNeededSlot, JInt)
  val repeatPs: List[JvmType] = newList()
  repeatPs.add(JInt)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "repeat", params = repeatPs, ret = strTy))
  val zerosSlot = allocSlot(ctx, "__dblstr_zeros_" + freshLabel(ctx), strTy)
  emitStore(insns, zerosSlot, strTy)
  val wholePieces: List[Int] = newList()
  wholePieces.add(sigDigitsSlot)
  wholePieces.add(zerosSlot)
  emitConcatSlots(ctx, insns, wholePieces)
  emitStore(insns, bodySlot, strTy)
  insns.add(LLabel(name = posExpDoneLabel))
  insns.add(LGoto(label = fixedBodyDoneLabel))

  insns.add(LLabel(name = negExpLabel))
  // exp in [-4, -1]: "0." followed by (-exp - 1) zeros, then the digits.
  emitLoad(insns, expSlot, JInt)
  insns.add(LIneg)
  insns.add(LIconst(v = 1))
  insns.add(LIsub)
  val zerosNeeded2Slot = allocSlot(ctx, "__dblstr_zn2_" + freshLabel(ctx), JInt)
  emitStore(insns, zerosNeeded2Slot, JInt)
  insns.add(LPushString(s = "0"))
  emitLoad(insns, zerosNeeded2Slot, JInt)
  val repeatPs2: List[JvmType] = newList()
  repeatPs2.add(JInt)
  insns.add(LInvokevirtual(owner = "java/lang/String", name = "repeat", params = repeatPs2, ret = strTy))
  val zeros2Slot = allocSlot(ctx, "__dblstr_zeros2_" + freshLabel(ctx), strTy)
  emitStore(insns, zeros2Slot, strTy)
  val zeroDotSlot = emitLiteralSlot(ctx, insns, "0.")
  val negExpPieces: List[Int] = newList()
  negExpPieces.add(zeroDotSlot)
  negExpPieces.add(zeros2Slot)
  negExpPieces.add(sigDigitsSlot)
  emitConcatSlots(ctx, insns, negExpPieces)
  emitStore(insns, bodySlot, strTy)
  insns.add(LLabel(name = fixedBodyDoneLabel))

  emitApplyNegPrefix(ctx, insns, negSlot, bodySlot, sSlot)
  insns.add(LGoto(label = endLabel))

  // ── Regime 3: outside .NET's fixed-point range too — rebuild .NET's own
  // scientific spelling ("D[.DDD]E[+-]NN", exponent zero-padded to >= 2
  // digits, no forced ".0" mantissa suffix). ──
  insns.add(LLabel(name = sciTargetLabel))
  val mantissaOutSlot = allocSlot(ctx, "__dblstr_mout_" + freshLabel(ctx), strTy)
  val multiDigitLabel = freshLabel(ctx)
  val mantissaDoneLabel = freshLabel(ctx)
  emitLoad(insns, nSigSlot, JInt)
  insns.add(LIconst(v = 1))
  insns.add(LIfIcmpgt(label = multiDigitLabel))
  emitLoad(insns, sigDigitsSlot, strTy)
  emitStore(insns, mantissaOutSlot, strTy)
  insns.add(LGoto(label = mantissaDoneLabel))
  insns.add(LLabel(name = multiDigitLabel))
  emitLoad(insns, sigDigitsSlot, strTy)
  insns.add(LIconst(v = 0))
  insns.add(LIconst(v = 1))
  emitStrSubstringRange(insns)
  val firstDigitSlot = allocSlot(ctx, "__dblstr_fd_" + freshLabel(ctx), strTy)
  emitStore(insns, firstDigitSlot, strTy)
  emitLoad(insns, sigDigitsSlot, strTy)
  insns.add(LIconst(v = 1))
  emitStrSubstringFrom(insns)
  val restDigitsSlot = allocSlot(ctx, "__dblstr_rest_" + freshLabel(ctx), strTy)
  emitStore(insns, restDigitsSlot, strTy)
  val mantDotSlot = emitLiteralSlot(ctx, insns, ".")
  val mantPieces: List[Int] = newList()
  mantPieces.add(firstDigitSlot)
  mantPieces.add(mantDotSlot)
  mantPieces.add(restDigitsSlot)
  emitConcatSlots(ctx, insns, mantPieces)
  emitStore(insns, mantissaOutSlot, strTy)
  insns.add(LLabel(name = mantissaDoneLabel))

  // expAbs = Math.abs(exp); expDigits = String.valueOf(expAbs), left-padded
  // with "0" to at least 2 digits.
  emitLoad(insns, expSlot, JInt)
  val absPs: List[JvmType] = newList()
  absPs.add(JInt)
  insns.add(LInvokestatic(owner = "java/lang/Math", name = "abs", params = absPs, ret = JInt))
  val expAbsSlot = allocSlot(ctx, "__dblstr_eabs_" + freshLabel(ctx), JInt)
  emitStore(insns, expAbsSlot, JInt)
  emitLoad(insns, expAbsSlot, JInt)
  val voPs: List[JvmType] = newList()
  voPs.add(JInt)
  insns.add(LInvokestatic(owner = "java/lang/String", name = "valueOf", params = voPs, ret = strTy))
  val expDigitsSlot = allocSlot(ctx, "__dblstr_edig_" + freshLabel(ctx), strTy)
  emitStore(insns, expDigitsSlot, strTy)
  val noPadLabel = freshLabel(ctx)
  emitLoad(insns, expDigitsSlot, strTy)
  emitStrLen(insns)
  insns.add(LIconst(v = 1))
  insns.add(LIfIcmpne(label = noPadLabel))
  val zeroPadSlot = emitLiteralSlot(ctx, insns, "0")
  val padPieces: List[Int] = newList()
  padPieces.add(zeroPadSlot)
  padPieces.add(expDigitsSlot)
  emitConcatSlots(ctx, insns, padPieces)
  emitStore(insns, expDigitsSlot, strTy)
  insns.add(LLabel(name = noPadLabel))

  // sign = exp >= 0 ? "+" : "-"
  val signSlot = allocSlot(ctx, "__dblstr_sign_" + freshLabel(ctx), strTy)
  val negSignLabel = freshLabel(ctx)
  val signDoneLabel = freshLabel(ctx)
  emitLoad(insns, expSlot, JInt)
  insns.add(LIconst(v = 0))
  insns.add(LIfIcmplt(label = negSignLabel))
  insns.add(LPushString(s = "+"))
  emitStore(insns, signSlot, strTy)
  insns.add(LGoto(label = signDoneLabel))
  insns.add(LLabel(name = negSignLabel))
  insns.add(LPushString(s = "-"))
  emitStore(insns, signSlot, strTy)
  insns.add(LLabel(name = signDoneLabel))

  val eLitSlot = emitLiteralSlot(ctx, insns, "E")
  val body2Slot = allocSlot(ctx, "__dblstr_body2_" + freshLabel(ctx), strTy)
  val sciPieces: List[Int] = newList()
  sciPieces.add(mantissaOutSlot)
  sciPieces.add(eLitSlot)
  sciPieces.add(signSlot)
  sciPieces.add(expDigitsSlot)
  emitConcatSlots(ctx, insns, sciPieces)
  emitStore(insns, body2Slot, strTy)

  emitApplyNegPrefix(ctx, insns, negSlot, body2Slot, sSlot)

  insns.add(LLabel(name = endLabel))
  emitLoad(insns, sSlot, strTy)
}

// ─────────────────────────────────────────────────────────────────────────────
// §5g. Boxing helper.
// ─────────────────────────────────────────────────────────────────────────────
// Box a primitive type sitting on the stack into its wrapper object.
func boxIfNeeded(insns: in List[LInsn], ty: in JvmType): Unit {
  match ty {
    case JInt -> insns.add(LBoxInt)
    case JLong -> insns.add(LBoxLong)
    case JDouble -> insns.add(LBoxDouble)
    case JFloat -> insns.add(LBoxFloat)
    case JBoolean -> insns.add(LBoxBool)
    case JByte -> insns.add(LBoxByte)
    case JChar -> insns.add(LBoxChar)
    case JShort -> insns.add(LBoxShort)
    case _ -> insns.add(LNop)
  }
}

// Box the value on top of the stack (statically `fromTy`) for an erased
// `Object` slot whose declared Lyric type lowers to `slotTy` (#7782): a
// collection element or key, a generic record field, a generic parameter.
// The checker lets a narrower primitive flow into a wider slot (`Int` into
// `Long`, `Byte` into `Int`), and every read of the slot unboxes it as
// `slotTy` (`checkcast java/lang/Long` for a `Long`), so boxing by the
// value's OWN type stored a `java.lang.Integer` that failed that read with
// `ClassCastException` — and, as a set element or map key, never equalled
// the same number boxed as `java.lang.Long`, so lookups silently missed.
// A primitive value headed for a different primitive slot is converted to
// the slot's type first (`coerceArgTo`'s widening arms) and boxed as it.
// `slotTy` is `JVoid` when the slot's type is unknown or erased (a type
// parameter), which leaves the value boxed as its own type, as is any
// reference value (already boxed, nothing to convert).
func boxForErasedSlot(insns: in List[LInsn], fromTy: in JvmType, slotTy: in JvmType): Unit {
  coerceScalarToSliceElem(insns, fromTy, slotTy, JRef(className = "java/lang/Object"))
}

// ─────────────────────────────────────────────────────────────────────────────
// §5j. Lambda / closure lowering (J2b, #2665).
// ─────────────────────────────────────────────────────────────────────────────
// The shared functional interface every lambda in every package implements.  A
// uniform Object[]-packing ABI (`invoke([Ljava/lang/Object;)Ljava/lang/Object;`)
// makes construction and invocation agree for any arity, with generics erased to
// `Object` (J4) — primitives are boxed in and checkcast+unboxed out.
//
// One SINGLE binary name is shared by the whole bundle (#5388/#5251): before
// this fix, each package emitted its OWN nominally-distinct `<pkg>/Lyric$Lambda`
// copy, so a closure literal written in package A and invoked through a
// function-typed parameter in package B failed its `checkcast` at the call
// site — `ClassCastException: class A$Lambda$0 cannot be cast to class
// B.Lyric$Lambda` — because A's closure implements A's own interface, not B's.
// `Std.Testing.assertPanicsWith`'s lambda-argument form hit this on every call
// (the test file and `Std.Testing` are always different packages), surfacing
// as a corrupted `Bug.message` (the CCE's own text, not the real panic
// message) rather than the more obviously-wrong CCE itself, since `catch Bug`
// maps broadly to `java/lang/Throwable` and happily caught it.
//
// The fixed name keeps a leading `Lyric/` package segment (rather than the
// unqualified default package) so `Jvm.AutoFfi.isLyricLambdaDesc`'s
// `.endsWith("/Lyric$Lambda;")` descriptor check — which recognizes a
// Lyric-closure argument without knowing which package it came from — keeps
// matching unchanged. `codegenPackageInto` (`bridge.l`) deduplicates the
// resulting duplicate `LPInterface` entries (every package that needs the
// interface still decides independently whether to emit one via
// `fileNeedsLambdaIface`/`closureAcc`, so several packages in one bundle
// legitimately try to emit the identical class) before writing the JAR.
// Zero-arg rather than taking a `pkgName` it ignores: the binary name is
// fixed (see the block comment above), so it never actually depended on a
// `pkgName` argument — every call site used to pass one anyway (including
// `bridge.l`'s `lambdaIfaceName("")`), which read as parameterized when it
// wasn't (#6741 SUGGESTION). A `pub val` reads even more directly as "this
// never varies," but a cross-package unqualified reference to a `pub val`
// (`bridge.l`'s call site) is `T0020 unknown name` under this codebase's
// current name resolution — unlike a `pub func`, which resolves fine
// unqualified across an unaliased `import Jvm.Codegen` (every OTHER call
// site here) — so this stays a function.
pub func lambdaIfaceName(): String {
  "Lyric/Lyric$Lambda"
}

pub func lambdaIfaceMethod(): String {
  "invoke"
}

// Does the package name list already contain `nm`?
func nameInList(xs: in List[String], nm: in String): Bool {
  var i = 0
  while i < xs.count {
    if xs[i] == nm {
      return true
    }
    i = i + 1
  }
  false
}

func addNameOnceJvm(xs: in List[String], nm: in String): Unit {
  if not nameInList(xs, nm) {
    xs.add(nm)
  }
}

// ── Free-variable collection over the lambda body ────────────────────────────
// `collectRefNames*` accumulate every single-segment `EPath` reference (a bare
// identifier) reachable in the body.  The capture set is the references that
// are not lambda params yet resolve to an enclosing-scope slot.  A name the
// body rebinds locally is still captured when it names an enclosing slot: the
// local binding hides it only inside its own scope, and a reference outside
// that scope (after a `for x` loop, say) reads the capture (#8345).
func collectRefNamesExpr(e: in Expr, acc: in List[String]): Unit {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        addNameOnceJvm(acc, path.segments[0])
      }
    }
    case EBinop(_, lhs, rhs) -> {
      collectRefNamesExpr(lhs, acc)
      collectRefNamesExpr(rhs, acc)
    }
    case EPrefix(_, operand) -> collectRefNamesExpr(operand, acc)
    // Parens were invisible to capture collection; the name read as null/zero (#4798).
    case EParen(inner) -> collectRefNamesExpr(inner, acc)
    case ECall(fn, args) -> {
      collectRefNamesExpr(fn, acc)
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(ex) -> collectRefNamesExpr(ex, acc)
          case CANamed(_, ex, _) -> collectRefNamesExpr(ex, acc)
        }
        i = i + 1
      }
    }
    case EMember(recv, _) -> collectRefNamesExpr(recv, acc)
    // #6304: `self` inside a lambda body is a real capture of the enclosing
    // receiver — collect it so `lambdaCaptureNamesJvm` can snapshot it into a
    // typed closure field instead of the body erroneously reading the
    // closure's own `this` (J007 "erased receiver").
    case ESelf -> {
      if not nameInList(acc, "self") {
        acc.add("self")
      }
    }
    case EIndex(recv, idxs) -> {
      collectRefNamesExpr(recv, acc)
      var i = 0
      while i < idxs.count {
        collectRefNamesExpr(idxs[i], acc)
        i = i + 1
      }
    }
    case ETypeApp(fn, _) -> collectRefNamesExpr(fn, acc)
    case EAssign(target, _, value) -> {
      collectRefNamesExpr(target, acc)
      collectRefNamesExpr(value, acc)
    }
    case EIf(cond, thenB, elseOpt, _) -> {
      collectRefNamesExpr(cond, acc)
      collectRefNamesEob(thenB, acc)
      match elseOpt {
        case Some(eb) -> collectRefNamesEob(eb, acc)
        case None -> ()
      }
    }
    case EMatch(scrut, arms) -> {
      collectRefNamesExpr(scrut, acc)
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> collectRefNamesExpr(g, acc)
          case None -> ()
        }
        collectRefNamesEob(arms[i].body, acc)
        i = i + 1
      }
    }
    case EBlock(block) -> collectRefNamesBlock(block, acc)
    case EUnsafe(block) -> collectRefNamesBlock(block, acc)
    case EAwait(inner) -> collectRefNamesExpr(inner, acc)
    case ESpawn(inner) -> collectRefNamesExpr(inner, acc)
    case ETry(inner) -> collectRefNamesExpr(inner, acc)
    case EYield(inner) -> collectRefNamesExpr(inner, acc)
    case EPropagate(inner) -> collectRefNamesExpr(inner, acc)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        collectRefNamesExpr(exprs[i], acc)
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        collectRefNamesExpr(exprs[i], acc)
        i = i + 1
      }
    }
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(ex) -> collectRefNamesExpr(ex, acc)
          case ISText(_, _) -> ()
        }
        i = i + 1
      }
    }
    case ELambda(_, lbody) -> collectRefNamesBlock(lbody, acc)
    case _ -> ()
  }
}

func collectRefNamesEob(eob: in ExprOrBlock, acc: in List[String]): Unit {
  match eob {
    case EOBExpr(ex) -> collectRefNamesExpr(ex, acc)
    case EOBBlock(b) -> collectRefNamesBlock(b, acc)
  }
}

func collectRefNamesBlock(b: in Block, acc: in List[String]): Unit {
  var i = 0
  while i < b.statements.count {
    collectRefNamesStmt(b.statements[i], acc)
    i = i + 1
  }
}

func collectRefNamesStmt(s: in Statement, acc: in List[String]): Unit {
  match s.kind {
    case SLocal(binding) -> match binding {
      case LBVal(_, _, init) -> collectRefNamesExpr(init, acc)
      case LBLet(_, _, init) -> collectRefNamesExpr(init, acc)
      case LBVar(_, _, init) -> match init {
        case Some(ie) -> collectRefNamesExpr(ie, acc)
        case None -> ()
      }
    }
    case SAssign(target, _, value) -> {
      collectRefNamesExpr(target, acc)
      collectRefNamesExpr(value, acc)
    }
    case SReturn(value) -> match value { case Some(v) -> collectRefNamesExpr(v, acc); case None -> () }
    case SThrow(ex) -> collectRefNamesExpr(ex, acc)
    case STry(body, catches, finallyOpt) -> {
      collectRefNamesBlock(body, acc)
      var i = 0
      while i < catches.count {
        collectRefNamesBlock(catches[i].body, acc)
        i = i + 1
      }
      match finallyOpt {
        case Some(fb) -> collectRefNamesBlock(fb, acc)
        case None -> ()
      }
    }
    case SDefer(body) -> collectRefNamesBlock(body, acc)
    case SScope(_, body) -> collectRefNamesBlock(body, acc)
    case SFor(_, _, iter, body) -> {
      collectRefNamesExpr(iter, acc)
      collectRefNamesBlock(body, acc)
    }
    case SWhile(_, cond, body) -> {
      collectRefNamesExpr(cond, acc)
      collectRefNamesBlock(body, acc)
    }
    case SLoop(_, body) -> collectRefNamesBlock(body, acc)
    case SInvariant(ex) -> collectRefNamesExpr(ex, acc)
    case SExpr(ex) -> collectRefNamesExpr(ex, acc)
    case SRule(lhs, rhs) -> {
      collectRefNamesExpr(lhs, acc)
      collectRefNamesExpr(rhs, acc)
    }
    case _ -> ()
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Hoisting pre-pass: detect `var` bindings referenced inside any lambda in the
// enclosing function.  These must be hoisted to heap-allocated cells so mutations
// are observed through the closure (by-ref capture, epic #1877 Stage 2).
// ─────────────────────────────────────────────────────────────────────────────
// Collect all names referenced inside any lambda in an expression.
func collectInLambdaNamesExpr(e: in Expr, acc: in List[String]): Unit {
  match e.kind {
    case ELambda(_, body) -> {
      // Walk the lambda body and collect all referenced names.
      collectRefNamesBlock(body, acc)
    }
    case ECall(fn, args) -> {
      collectInLambdaNamesExpr(fn, acc)
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case CAPositional(ex) -> collectInLambdaNamesExpr(ex, acc)
          case CANamed(_, ex, _) -> collectInLambdaNamesExpr(ex, acc)
        }
        ai = ai + 1
      }
    }
    case EBinop(_, lhs, rhs) -> {
      collectInLambdaNamesExpr(lhs, acc)
      collectInLambdaNamesExpr(rhs, acc)
    }
    case EPrefix(_, operand) -> collectInLambdaNamesExpr(operand, acc)
    case EParen(inner) -> collectInLambdaNamesExpr(inner, acc)
    case EMember(recv, _) -> collectInLambdaNamesExpr(recv, acc)
    case EIf(cond, thenB, elseOpt, _) -> {
      collectInLambdaNamesExpr(cond, acc)
      collectInLambdaNamesOrdBlock(thenB, acc)
      match elseOpt {
        case Some(eb) -> collectInLambdaNamesOrdBlock(eb, acc)
        case None -> ()
      }
    }
    case EBlock(block) -> collectInLambdaNamesBlock(block, acc)
    case EUnsafe(block) -> collectInLambdaNamesBlock(block, acc)
    case EMatch(scr, arms) -> {
      collectInLambdaNamesExpr(scr, acc)
      var ai = 0
      while ai < arms.count {
        match arms[ai].guard {
          case Some(guardExpr) -> collectInLambdaNamesExpr(guardExpr, acc)
          case None -> ()
        }
        collectInLambdaNamesOrdBlock(arms[ai].body, acc)
        ai = ai + 1
      }
    }
    case EList(exprs) -> {
      var ei = 0
      while ei < exprs.count {
        collectInLambdaNamesExpr(exprs[ei], acc)
        ei = ei + 1
      }
    }
    case ETuple(exprs) -> {
      var ei = 0
      while ei < exprs.count {
        collectInLambdaNamesExpr(exprs[ei], acc)
        ei = ei + 1
      }
    }
    case EIndex(recv, indices) -> {
      collectInLambdaNamesExpr(recv, acc)
      var ii = 0
      while ii < indices.count {
        collectInLambdaNamesExpr(indices[ii], acc)
        ii = ii + 1
      }
    }
    case EAwait(inner) -> collectInLambdaNamesExpr(inner, acc)
    case EYield(inner) -> collectInLambdaNamesExpr(inner, acc)
    case ESpawn(inner) -> collectInLambdaNamesExpr(inner, acc)
    case ETry(inner) -> collectInLambdaNamesExpr(inner, acc)
    case EPropagate(inner) -> collectInLambdaNamesExpr(inner, acc)
    case EAssign(target, _, v) -> {
      collectInLambdaNamesExpr(target, acc)
      collectInLambdaNamesExpr(v, acc)
    }
    case EInterpolated(segs) -> {
      var si = 0
      while si < segs.count {
        match segs[si] {
          case ISExpr(ex) -> collectInLambdaNamesExpr(ex, acc)
          case _ -> ()
        }
        si = si + 1
      }
    }
    case ETypeApp(fn, _) -> collectInLambdaNamesExpr(fn, acc)
    case _ -> ()
  }
}

func collectInLambdaNamesOrdBlock(ob: in ExprOrBlock, acc: in List[String]): Unit {
  match ob {
    case EOBExpr(ex) -> collectInLambdaNamesExpr(ex, acc)
    case EOBBlock(blk) -> collectInLambdaNamesBlock(blk, acc)
  }
}

func collectInLambdaNamesBlock(b: in Block, acc: in List[String]): Unit {
  var i = 0
  while i < b.statements.count {
    collectInLambdaNamesStmt(b.statements[i], acc)
    i = i + 1
  }
}

// Shared statement-level lambda-name walker, used both for nested block
// expressions (EBlock/EUnsafe, above) and for top-level function-body
// traversal (`computeHoistedVarNamesJvm` in 06_items.l). Previously
// duplicated as `collectInLambdaNamesBlockStmt`/`collectInLambdaNamesBlockBody`
// in 06_items.l, which drifted out of sync with this version (#4250, #4240) —
// keep this the single canonical traversal.
func collectInLambdaNamesStmt(s: in Statement, acc: in List[String]): Unit {
  match s.kind {
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> collectInLambdaNamesExpr(init, acc)
        case LBLet(_, _, init) -> collectInLambdaNamesExpr(init, acc)
        case LBVar(_, _, initOpt) -> {
          match initOpt {
            case Some(init) -> collectInLambdaNamesExpr(init, acc)
            case None -> ()
          }
        }
      }
    }
    case SAssign(target, _, v) -> {
      collectInLambdaNamesExpr(target, acc)
      collectInLambdaNamesExpr(v, acc)
    }
    case SReturn(eOpt) -> match eOpt { case Some(e) -> collectInLambdaNamesExpr(e, acc); case None -> () }
    case SExpr(e) -> collectInLambdaNamesExpr(e, acc)
    case SThrow(e) -> collectInLambdaNamesExpr(e, acc)
    case SWhile(_, cond, body) -> {
      collectInLambdaNamesExpr(cond, acc)
      collectInLambdaNamesBlock(body, acc)
    }
    case SLoop(_, body) -> collectInLambdaNamesBlock(body, acc)
    case SFor(_, _, iter, body) -> {
      collectInLambdaNamesExpr(iter, acc)
      collectInLambdaNamesBlock(body, acc)
    }
    case SScope(_, body) -> {
      collectInLambdaNamesBlock(body, acc)
    }
    case SDefer(body) -> {
      collectInLambdaNamesBlock(body, acc)
    }
    case STry(body, catches, finally_) -> {
      collectInLambdaNamesBlock(body, acc)
      var ci = 0
      while ci < catches.count {
        collectInLambdaNamesBlock(catches[ci].body, acc)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> collectInLambdaNamesBlock(fb, acc)
        case None -> ()
      }
    }
    case SInvariant(e) -> collectInLambdaNamesExpr(e, acc)
    case _ -> ()
  }
}

// The name of the per-package static helper that `await` on a `spawn` `Future`
// invokes (D119 S4 / D120).  Reserved `__lyric_`-prefixed, so it never collides
// with a user function.
pub func awaitHelperName(): String {
  "__lyric_await"
}
