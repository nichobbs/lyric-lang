//! iface_dump.l - the text form of a package interface, printed by
//! `lyric interface dump` (docs/70 §9.6).
//!
//! The dump is total over the model: two interfaces with the same dump are the
//! same interface, which is what the producer's round-trip check (I0005)
//! compares.  It lists the canonical form, so it does not depend on the order
//! a producer collected declarations in.
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Math as Math
import Lyric.Symbols
import Lyric.Tir

func joinList(xs: in List[String], sep: in String): String {
  var buf = ""
  var i = 0
  while i < xs.count {
    if i > 0 {
      buf = buf + sep
    }
    buf = buf + xs[i]
    i = i + 1
  }
  buf
}

func symText(it: in DefPathInterner, s: in SymbolId): String {
  if isBuiltinSymbol(s) {
    "builtin#" + toString(0 - s.id)
  } else {
    match defPathKeyOf(it, s) {
      case Some(k) -> k
      case None -> "?" + toString(s.id)
    }
  }
}

func tysText(it: in DefPathInterner, xs: in List[Ty]): String {
  val parts: List[String] = newList()
  for x in xs {
    parts.add(tyText(it, x))
  }
  joinList(parts, ", ")
}

func optLongText(v: in Option[Long]): String {
  match v {
    case None -> "_"
    case Some(n) -> toString(n)
  }
}

/// `t` as text, naming declarations by their DefPath key.
pub func tyText(it: in DefPathInterner, t: in Ty): String {
  match t {
    case TPrim(k) -> primKindName(k)
    case TTuple(xs) -> "(" + tysText(it, xs) + ")"
    case TNullable(inner) -> tyText(it, inner) + "?"
    case TFunc(ps, ret, isAsync) -> {
      val parts: List[String] = newList()
      for p in ps {
        parts.add(modeName(p.mode) + " " + tyText(it, p.ty))
      };
      (if isAsync then "async " else "") + "(" + joinList(parts, ", ") + ") -> " + tyText(it, ret)
    }
    case TArray(len, elem) -> {
      val l = match len {
        case ALKnown(n) -> toString(n)
        case ALParam(owner, index) -> symText(it, owner) + "#" + toString(index)
        case ALUnsized -> "_"
      }
      "array[" + l + ", " + tyText(it, elem) + "]"
    }
    case TSlice(elem) -> "slice[" + tyText(it, elem) + "]"
    case TNamed(sym, args) -> if args.count == 0 {
      symText(it, sym)
    } else {
      symText(it, sym) + "[" + tysText(it, args) + "]"
    }
    case TParam(owner, index) -> "param " + symText(it, owner) + "#" + toString(index)
    case TRefined(u, lo, hi, inc, lf, hf) -> tyText(it, u) + " range " +
      (
        match lf {
          case Some(d) -> "bits:" + toString(Math.doubleToBits(d))
          case None -> optLongText(lo)
        }
      ) +
      (if inc then " ..= " else " ..< ") +
      (
        match hf {
          case Some(d) -> "bits:" + toString(Math.doubleToBits(d))
          case None -> optLongText(hi)
        }
      )
    case TLen(n) -> "len " + toString(n)
    case TNever -> "Never"
    case TException -> "Exception"
    case TExtern(h) -> "extern " + h.name + (if h.args.count == 0 then "" else "[" + tysText(it, h.args) + "]")
  }
}

func litText(l: in TLit): String {
  match l {
    case TLInt(v) -> toString(v)
    case TLFloat(v) -> "bits:" + toString(Math.doubleToBits(v))
    case TLChar(cp) -> "char:" + toString(cp)
    case TLString(s) -> "\"" + s + "\""
    case TLBool(b) -> if b then "true" else "false"
    case TLUnit -> "()"
  }
}

func convText(it: in DefPathInterner, k: in ConvKind): String {
  match k {
    case CvWiden(to) -> "widen " + primKindName(to)
    case CvWrapDistinct(s) -> "wrap " + symText(it, s)
    case CvUnwrapDistinct(s) -> "unwrap " + symText(it, s)
    case CvRangeCheck(_) -> "rangecheck"
    case CvUnrefine -> "unrefine"
    case CvUpcast(s) -> "upcast " + symText(it, s)
    case CvBoxToHost(h) -> "box " + tyText(it, TExtern(host = h))
    case CvFromHost -> "fromhost"
    case CvToSlice -> "toslice"
    case CvToList -> "tolist"
    case CvLiftNullable -> "lift"
    case CvNullableToOption -> "to-option"
    case CvFromNever -> "fromnever"
    case CvCovariant -> "covariant"
    case CvCallback -> "callback"
    case CvClosureAsPointer -> "closure-as-pointer"
    case CvLongToNat -> "long-to-nat"
    case CvNeverFn -> "never-fn"
    case CvUserdataSlot -> "userdata-slot"
    case CvReinterpret -> "reinterpret"
    case CvErase -> "erase"
    case CvUnerase -> "unerase"
  }
}

func intrinsicText(op: in IntrinsicOp): String {
  match op {
    case IoBuiltin(name) -> "builtin " + name
    case IoTryFrom -> "tryFrom"
    case IoWire(owner, member) -> "wire " + owner + "." + member
    case _ -> "op" + toString(intrinsicCode(op))
  }
}

func memberText(it: in DefPathInterner, m: in HostMemberRef): String {
  val ps: List[String] = newList()
  for p in m.params {
    ps.add(modeName(p.mode) + " " + tyText(it, p.ty))
  }
  tyText(it, TExtern(host = m.owner)) + "." + m.name + "#" + toString(hostKindCode(m.kind)) +
    (if m.isStatic then " static" else "") +
    "(" +
    joinList(ps, ", ") +
    "): " +
    tyText(it, m.ret) +
    (if m.omitted > 0 then " omitting " + toString(m.omitted) else "") +
    (if m.typeArgs.count > 0 then " at [" + tysText(it, m.typeArgs) + "]" else "")
}

/// A default expression as text: every field the codec records, with its type.
pub func exprText(it: in DefPathInterner, e: in TExpr): String {
  exprTextIn(it, newMap(), e)
}

/// `exprText` with the names of the locals a contract clause reads, by `LocalId.id` (a producer's ids and a
/// decoded interface's slots print alike).  A quantifier's variables are added as it is met.
func exprTextIn(it: in DefPathInterner, names: in Map[Int, String], e: in TExpr): String {
  val body = match e.kind {
    case XLit(l) -> litText(l)
    case XLocal(l) -> match mapGet(names, l.id) {
      case Some(n) -> "local " + n
      case None -> "local #" + toString(l.id)
    }
    case XResult -> "result"
    case XOld(inner) -> "old (" + exprTextIn(it, names, inner) + ")"
    case XField(recv, f) -> "field " + f.name + "#" + toString(f.index) + " of " + symText(it, f.owner) +
      " (" +
      exprTextIn(it, names, recv) +
      ")"
    case XIf(c, t, el) -> {
      val e2 = match el { case Some(x) -> " else " + exprTextIn(it, names, x); case None -> "" }
      "if " + exprTextIn(it, names, c) + " then " + exprTextIn(it, names, t) + e2
    }
    case XShort(op, lhs, rhs) -> {
      val o = match op { case ShAnd -> "and"; case ShOr -> "or"; case ShImplies -> "implies"; case ShCoalesce -> "??" }
      "(" + exprTextIn(it, names, lhs) + " " + o + " " + exprTextIn(it, names, rhs) + ")"
    }
    case XIndex(recv, idx, how) -> {
      val h = match how {
        case IkArray -> "array"
        case IkSlice -> "slice"
        case IkString -> "string"
        case IkList -> "list"
        case IkMap -> "map"
        case _ -> "?"
      }
      "index " + h + " (" + exprTextIn(it, names, recv) + ")[" + exprTextIn(it, names, idx) + "]"
    }
    case XForall(binders, wh, bd) -> quantifierText(it, names, "forall", binders, wh, bd)
    case XExists(binders, wh, bd) -> quantifierText(it, names, "exists", binders, wh, bd)
    case XGlobal(s, targs) -> "global " + symText(it, s) + "[" + tysText(it, targs) + "]"
    case XValueParam(o, i) -> "value-param " + symText(it, o) + "#" + toString(i)
    case XArrayCopy(inner) -> "array-copy (" + exprTextIn(it, names, inner) + ")"
    case XZeroValue(zt) -> "zero-value " + tyText(it, zt)
    case XCall(callee, args) -> {
      val c = match callee {
        case Direct(s, targs) -> "call " + symText(it, s) + "[" + tysText(it, targs) + "]"
        case Extern(m) -> "extern " + memberText(it, m)
        case Intrinsic(op) -> "intrinsic " + intrinsicText(op)
        case _ -> "callee?"
      }
      c + "(" + argsTextIn(it, names, args) + ")"
    }
    case XConstruct(s, fields) -> "new " + symText(it, s) + "(" + exprsTextIn(it, names, fields) + ")"
    case XConvert(k, inner) -> "convert " + convText(it, k) + " (" + exprTextIn(it, names, inner) + ")"
    case XListLit(elems) -> "list [" + exprsTextIn(it, names, elems) + "]"
    case XTuple(elems) -> "tuple (" + exprsTextIn(it, names, elems) + ")"
    case _ -> "expr?"
  }
  "{" + body + " : " + tyText(it, e.ty) + "}"
}

func quantifierText(
  it: in DefPathInterner,
  names: in Map[Int, String],
  word: in String,
  binders: in List[LocalDecl],
  wh: in Option[TExpr],
  body: in TExpr,
): String {
  val bs: List[String] = newList()
  for b in binders {
    names.add(b.id.id, b.name)
    bs.add(b.name + ": " + tyText(it, b.ty))
  }
  val w2 = match wh { case Some(x) -> " where " + exprTextIn(it, names, x); case None -> "" }
  word + " " + joinList(bs, ", ") + w2 + " -> " + exprTextIn(it, names, body)
}

func exprsTextIn(it: in DefPathInterner, names: in Map[Int, String], xs: in List[TExpr]): String {
  val parts: List[String] = newList()
  for x in xs {
    parts.add(exprTextIn(it, names, x))
  }
  joinList(parts, ", ")
}

func argsTextIn(it: in DefPathInterner, names: in Map[Int, String], args: in List[TArg]): String {
  val parts: List[String] = newList()
  for a in args {
    match a {
      case TArgIn(v) -> parts.add(exprTextIn(it, names, v))
      case TArgOut(_) -> parts.add("<out>")
      case TArgInout(_) -> parts.add("<inout>")
    }
  }
  joinList(parts, ", ")
}

func clausesText(
  it: in DefPathInterner,
  paramNames: in List[String],
  c: in IfContracts,
  cs: in List[IfClause],
  word: in String,
): List[String] {
  val lines: List[String] = newList()
  for cl in cs {
    val names: Map[Int, String] = newMap()
    var k = 0
    while k < c.paramLocals.count and k < paramNames.count {
      names.add(c.paramLocals[k], paramNames[k])
      k = k + 1
    }
    lines.add("      " + word + " " + cl.text + " = " + exprTextIn(it, names, cl.expr))
  }
  lines
}

func proofText(p: in IfProof): String {
  match p {
    case IfPNone -> "unproven"
    case IfPProven(verifier, goalHash) -> "proven by " + verifier + " (goals " + goalHash + ")"
    case IfPAxiom -> "axiom"
  }
}

func defaultText(it: in DefPathInterner, hasDefault: in Bool, dflt: in Option[TExpr]): String {
  if not hasDefault {
    return ""
  }
  match dflt {
    case Some(d) -> " = " + exprText(it, d)
    case None -> " = <default>"
  }
}

func typeParamsText(it: in DefPathInterner, ps: in List[TTypeParam]): String {
  if ps.count == 0 {
    return ""
  }
  val parts: List[String] = newList()
  for p in ps {
    var t = p.name
    match p.valueTy {
      case Some(vt) -> {
        t = t + ": value " + tyText(it, vt)
      }
      case None -> {
        if p.bounds.count > 0 {
          val bs: List[String] = newList()
          for b in p.bounds {
            bs.add(tyText(it, b))
          }
          t = t + ": " + joinList(bs, " + ")
        }
      }
    }
    parts.add(t)
  }
  "[" + joinList(parts, ", ") + "]"
}

func fieldsText(it: in DefPathInterner, fs: in List[IfField]): String {
  val parts: List[String] = newList()
  for f in fs {
    parts.add(
      (if f.mutable then "var " else "") + f.name + ": " + tyText(it, f.ty) + defaultText(it, f.hasDefault, f.dflt)
    )
  }
  "(" + joinList(parts, ", ") + ")"
}

func detailText(it: in DefPathInterner, d: in IfDetail): String {
  match d {
    case IfDNone -> ""
    case IfDFunc(tps, ps, ret, isAsync, isAxiom, isPure, isGenerator) -> {
      val parts: List[String] = newList()
      for p in ps {
        parts.add(p.name + ": " + modeName(p.mode) + " " + tyText(it, p.ty) + defaultText(it, p.hasDefault, p.dflt))
      }
      var flags = ""
      if isAsync {
        flags = flags + " async"
      }
      if isGenerator {
        flags = flags + " generator"
      }
      if isAxiom {
        flags = flags + " @axiom"
      }
      if isPure {
        flags = flags + " @pure"
      }
      typeParamsText(it, tps) + "(" + joinList(parts, ", ") + "): " + tyText(it, ret) + flags
    }
    case IfDRecord(tps, fs) -> typeParamsText(it, tps) + fieldsText(it, fs)
    case IfDType(tps) -> typeParamsText(it, tps)
    case IfDAlias(tps, underlying) -> typeParamsText(it, tps) + " = " + tyText(it, underlying)
    case IfDCase(fs) -> fieldsText(it, fs)
    case IfDValue(ty, mutable, value) -> {
      val v = match value { case None -> ""; case Some(l) -> " = " + litText(l) };
      (if mutable then " var" else "") + ": " + tyText(it, ty) + v
    }
    case IfDExtern(tps, host) -> typeParamsText(it, tps) + " = " + host
    case IfDImpl(tps, iface, target) -> typeParamsText(it, tps) + " " + tyText(it, iface) + " for " + tyText(it, target)
    case IfDTemplate(source, _, _, file, line) -> " template " + file + ":" + toString(line) + " {\n" + source + "}"
  }
}

func attrsText(a: in IfAttrs): String {
  var s = "attrs #" + toString(a.position)
  if a.isRef {
    s = s + " ref"
  }
  if a.isForeign {
    s = s + " foreign"
  }
  if a.sendable {
    s = s + " sendable"
  }
  if a.isIo {
    s = s + " io"
  }
  if a.inBody {
    s = s + " in-body"
  }
  if a.isEntry {
    s = s + " entry"
  }
  if a.derives.count > 0 {
    s = s + " derive(" + joinList(a.derives, ", ") + ")"
  }
  if a.externTarget.length > 0 {
    s = s + " externTarget=" + a.externTarget
  }
  if a.externHint.length > 0 {
    s = s + " " + a.externHint
  }
  if a.declName.length > 0 {
    s = s + " name=" + a.declName
  }
  if a.clrQuoted {
    s = s + " quoted"
  }
  if a.arityAppended {
    s = s + " arity"
  }
  if a.layoutSensitive {
    s = s + " layout-sensitive"
  }
  if a.symbol.length > 0 {
    s = s + " symbol=" + a.symbol
  }
  if a.stability.length > 0 {
    s = s + " stability=" + a.stability
  }
  if a.retSpelling.length > 0 {
    s = s + " returns=" + a.retSpelling
  }
  s
}

/// The text of `i`, one line per fact, in canonical order.  `it` names the
/// declarations the types refer to.
pub func dumpIface(i: in Iface, it: in DefPathInterner): String {
  val c = canonicalIface(i)
  val lines: List[String] = newList()
  lines.add("interface " + c.header.pkg + " (format " + toString(c.header.formatVersion) + ")")
  lines.add("verification: " + ifVerifName(c.header.verification))
  lines.add("targets: " + joinList(c.header.targets, ", "))
  if c.header.formatVersion >= 11 {
    lines.add("verifier: " + (if c.header.verifier == "" then "none" else c.header.verifier))
  }
  if c.header.formatVersion >= 14 {
    lines.add(
      "compiler: " + c.header.compilerBuild + " (" +
        (if c.header.compilerBuildId == "" then "unknown build" else c.header.compilerBuildId) +
        ")"
    )
  }
  if c.header.formatVersion >= 17 {
    lines.add("features: " + joinList(c.header.features, ", "))
    lines.add("defines: " + joinList(c.header.defines, ", "))
  }
  lines.add("annotations: " + joinList(c.header.consumerAnnotations, ", "))
  lines.add("reexports: " + joinList(c.reexports, ", "))
  if c.header.formatVersion >= 16 {
    lines.add("version: " + c.header.packageVersion)
    lines.add("imports: " + joinList(c.imports, ", "))
    lines.add("whole imports: " + joinList(c.wholeImports, ", "))
    lines.add("selected imports: " + joinList(c.selectedImports, ", "))
  }
  lines.add("built against (" + toString(c.header.builtAgainst.count) + "):")
  for b in c.header.builtAgainst {
    lines.add("  " + b.pkg + " " + b.version + " " + b.hash)
  }
  lines.add("declarations (" + toString(c.decls.count) + "):")
  for d in c.decls {
    lines.add("  " + ifVisName(d.vis) + " " + ifKindName(d.kind) + " " + defPathKey(d.path) + detailText(it, d.detail))
    if c.header.formatVersion >= 10 {
      lines.add("      " + attrsText(d.attrs))
    }
    if c.header.formatVersion >= 11 {
      match d.invariants {
        case Some(v) -> {
          if not v.complete {
            lines.add("      invariants incomplete")
          }
          val names: Map[Int, String] = newMap()
          names.add(v.selfLocal, "self")
          for cl in v.clauses {
            lines.add("      invariant " + cl.text + " = " + exprTextIn(it, names, cl.expr))
          }
        }
        case None -> ()
      }
    }
    match d.detail {
      case IfDFunc(_, ps, _, _, _, _, _) -> {
        if c.header.formatVersion >= 9 {
          lines.add("      level " + ifVerifName(d.level) + ", " + proofText(d.proof))
          match d.contracts {
            case Some(cs) -> {
              val pnames: List[String] = newList()
              if cs.paramLocals.count > ps.count {
                pnames.add("self")
              }
              for p in ps {
                pnames.add(p.name)
              }
              if not cs.complete {
                lines.add("      contract incomplete")
              }
              for ln in clausesText(it, pnames, cs, cs.pre, "requires") {
                lines.add(ln)
              }
              for ln in clausesText(it, pnames, cs, cs.post, "ensures") {
                lines.add(ln)
              }
            }
            case None -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  if c.header.formatVersion >= 13 {
    lines.add("linkage (" + toString(c.linkage.count) + " table(s)):")
    for t in c.linkage {
      lines.add("  " + t.target + " (" + toString(t.entries.count) + "):")
      for e in t.entries {
        lines.add(
          "    " + ifLinkKindName(e.kind) + " " + e.key + " => " + e.owner + "::" + e.name + " [" + e.shape + "] flags " +
            toString(e.flags)
        )
      }
    }
  }
  joinList(lines, "\n") + "\n"
}
