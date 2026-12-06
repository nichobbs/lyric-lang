//! verifier_iface/iface_callee.l - imported contracts from a package interface (docs/70 §10.3, D1181).
//!
//! `lyric prove` reads a dependency's `requires:` and `ensures:` clauses from its package interface
//! (`Lyric.Iface`, format 9) instead of from its source.  The clauses are typed TIR; the verifier
//! translates `Lyric.Parser` expressions, so each clause is converted back to one, over the function's
//! parameter names, and the function is admitted exactly as a source function is (`importedCallee`).
//! A function whose contract cannot be recorded or converted is not admitted: its callers get no
//! facts from it, and a precondition is never treated as absent (`IfContracts.complete`).
package Lyric.VerifierIface

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Parser as Px
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir as TirT
import Lyric.Iface
import Lyric.ModeChecker.{ImportedMeta, ImportedFnMeta}

/// A function's name and how many parameters it declares.
pub record IfaceFnArity {
  pub name: String
  pub paramCount: Int
}

/// The functions of one package, read from its interface: the converted public functions with a
/// complete contract (the verifier admits among them, `importedCallee`), every public function's name and
/// arity (a bare name's ambiguity), and the names whose postcondition a `@proof_required` caller may
/// assume (`postconditionAssumed`).
pub record InterfaceContracts {
  pub name: String
  pub callees: List[FunctionDecl]
  pub functions: List[IfaceFnArity]
  pub trusted: List[String]
  /// The package's verification level, as `levelStringToMode` spells it.
  pub level: String = "runtime_checked"
  /// Every public function with its own level and purity: what V0002 is decided from (D1182).
  pub fnLevels: List[IfaceFnLevel] = newList()
}

/// A public function's own verification level (the package's, or `axiom`) and whether it is `@pure`.
pub record IfaceFnLevel {
  pub name: String
  pub level: String
  pub pure: Bool
}

/// The level of `v` as the mode checker spells it.
pub func ifVerifString(v: in IfVerif): String {
  match v {
    case IfRuntimeChecked -> "runtime_checked"
    case IfProofRequired -> "proof_required"
    case IfProofRequiredUnsafe -> "proof_required_unsafe"
    case IfProofRequiredChecked -> "proof_required_checked"
    case IfAxiom -> "axiom"
  }
}

pub func emptyInterfaceContracts(name: in String): InterfaceContracts {
  InterfaceContracts(name = name, callees = newList(), functions = newList(), trusted = newList())
}

/// Whether a caller may assume the postcondition of a callee of this level and proof status.
///
/// This is the one place the question of docs/70 Q-TIR-002 is decided: may a `@proof_required` caller
/// assume the postcondition of a `RuntimeChecked` callee?  The owner has not ruled, so the conservative
/// answer is in force: a `@proof_required` caller assumes the postcondition only of a callee that was
/// proven (`IfPProven`) or is an axiom; any other caller assumes every postcondition, which is sound
/// for partial correctness (execution cannot continue past a violated `ensures:`).
pub func postconditionAssumed(callerProofRequired: in Bool, level: in IfVerif, proof: in IfProof): Bool {
  if not callerProofRequired {
    return true
  }
  match proof {
    case IfPProven(_, _) -> true
    case IfPAxiom -> true
    case IfPNone -> match level { case IfAxiom -> true; case _ -> false }
  }
}

/// `fn` as a caller at the given level may use it: the `ensures:` clauses are dropped when the
/// postcondition is not assumed (`postconditionAssumed`); the preconditions always remain.
pub func calleeForCaller(fn: in FunctionDecl, assumed: in Bool): FunctionDecl {
  if assumed {
    return fn
  }
  val kept: List[ContractClause] = newList()
  for c in fn.contracts {
    match c {
      case CCEnsures(_, _) -> ()
      case _ -> kept.add(c)
    }
  }
  fn.copy(contracts = kept)
}

func ifaceSpan(): Span {
  noSourceSpan()
}

func pathOf(name: in String): ModulePath {
  val segs: List[String] = newList()
  segs.add(name)
  ModulePath(segments = segs, span = ifaceSpan())
}

func typeRef(name: in String): TypeExpr {
  TypeExpr(kind = TRef(path = pathOf(name)), span = ifaceSpan())
}

func primName(k: in TPrimKind): Option[String] {
  match k {
    case TPBool -> Some(value = "Bool")
    case TPByte -> Some(value = "Byte")
    case TPInt -> Some(value = "Int")
    case TPLong -> Some(value = "Long")
    case TPUInt -> Some(value = "UInt")
    case TPULong -> Some(value = "ULong")
    case TPFloat -> Some(value = "Float")
    case TPDouble -> Some(value = "Double")
    case TPString -> Some(value = "String")
    case _ -> None
  }
}

func tyToTypeExpr(t: in Ty, tparams: in List[String]): Option[TypeExpr] {
  match t {
    case TPrim(kind) -> match primName(kind) { case Some(n) -> Some(value = typeRef(n)); case None -> None }
    case TParam(_, index) -> if index >= 0 and index < tparams.count {
      Some(value = typeRef(tparams[index]))
    } else {
      None
    }
    case TirT.TSlice(element) -> match tyToTypeExpr(element, tparams) {
      case Some(e) -> Some(
        value = TypeExpr(kind = Px.TSlice(element = e), span = ifaceSpan())
      )
      case None -> None
    }
    case _ -> None
  }
}

func mkExpr(kind: in ExprKind): Expr {
  Expr(kind = kind, span = ifaceSpan())
}

func intSuffixOf(t: in Ty): IntSuffix {
  match t {
    case TPrim(kind) -> match kind {
      case TPLong -> I64
      case TPUInt -> U32
      case TPULong -> U64
      case TPByte -> U8
      case _ -> NoIntSuffix
    }
    case _ -> NoIntSuffix
  }
}

func litToExpr(l: in TLit, ty: in Ty): Option[Expr] {
  match l {
    case TLInt(v) -> Some(value = mkExpr(ELiteral(lit = LInt(value = v, suffix = intSuffixOf(ty), raw = ""))))
    case TLBool(b) -> Some(value = mkExpr(ELiteral(lit = LBool(value = b))))
    case TLString(s) -> Some(value = mkExpr(ELiteral(lit = LString(text = s))))
    case TLUnit -> Some(value = mkExpr(ELiteral(lit = LUnit)))
    case _ -> None
  }
}

func binopOf(op: in IntrinsicOp): Option[BinOp] {
  match op {
    case IoAdd -> Some(value = BAdd)
    case IoSub -> Some(value = BSub)
    case IoMul -> Some(value = BMul)
    case IoDiv -> Some(value = BDiv)
    case IoMod -> Some(value = BMod)
    case IoEq -> Some(value = BEq)
    case IoNeq -> Some(value = BNeq)
    case IoLt -> Some(value = BLt)
    case IoLte -> Some(value = BLte)
    case IoGt -> Some(value = BGt)
    case IoGte -> Some(value = BGte)
    case _ -> None
  }
}

/// A clause's value is the expression itself under these conversions, which change a representation and
/// no value the verifier reasons about.
func conversionIsTransparent(k: in ConvKind): Bool {
  match k {
    case CvWiden(_) -> true
    case CvUnrefine -> true
    case CvRangeCheck -> true
    case CvWrapDistinct(_) -> true
    case CvUnwrapDistinct(_) -> true
    case _ -> false
  }
}

func exprsToAst(es: in List[TExpr], names: in Map[Int, String]): Option[List[Expr]] {
  val res: List[Expr] = newList()
  for e in es {
    match exprToAst(e, names) {
      case Some(x) -> res.add(x)
      case None -> return None
    }
  }
  Some(value = res)
}

func quantifierToAst(
  isForall: in Bool,
  binders: in List[LocalDecl],
  wh: in Option[TExpr],
  body: in TExpr,
  names: in Map[Int, String],
): Option[Expr] {
  val bs: List[PropertyBinder] = newList()
  for b in binders {
    val te = match tyToTypeExpr(b.ty, newList()) { case Some(t) -> t; case None -> return None }
    names.add(b.id.id, b.name)
    bs.add(PropertyBinder(name = b.name, ty = te, span = ifaceSpan()))
  }
  var guard: Option[Expr] = None
  match wh {
    case Some(w) -> match exprToAst(w, names) { case Some(g) -> { guard = Some(value = g) }; case None -> return None }
    case None -> ()
  }
  val bd = match exprToAst(body, names) { case Some(x) -> x; case None -> return None }
  if isForall {
    Some(value = mkExpr(EForall(binders = bs, whereExpr = guard, body = bd, bodyForm = QBodyBraced)))
  } else {
    Some(value = mkExpr(EExists(binders = bs, whereExpr = guard, body = bd, bodyForm = QBodyBraced)))
  }
}

/// A recorded clause as a parser expression over the parameters' names, or `None` for a form with no
/// source equivalent the verifier translates.
pub func exprToAst(e: in TExpr, names: in Map[Int, String]): Option[Expr] {
  match e.kind {
    case XLit(l) -> litToExpr(l, e.ty)
    case XLocal(l) -> match mapGet(names, l.id) {
      case Some(n) -> Some(value = mkExpr(EPath(path = pathOf(n))))
      case None -> None
    }
    case XResult -> Some(value = mkExpr(EResult))
    case XOld(inner) -> match exprToAst(inner, names) {
      case Some(x) -> Some(value = mkExpr(EOld(inner = x)))
      case None -> None
    }
    case XField(recv, f) -> match exprToAst(recv, names) {
      case Some(x) -> Some(value = mkExpr(EMember(receiver = x, memberName = f.name)))
      case None -> None
    }
    case XConvert(k, inner) -> if conversionIsTransparent(k) { exprToAst(inner, names) } else { None }
    case XIf(c, t, el) -> {
      val ce = match exprToAst(c, names) { case Some(x) -> x; case None -> return None }
      val te = match exprToAst(t, names) { case Some(x) -> x; case None -> return None }
      var ee: Option[ExprOrBlock] = None
      match el {
        case Some(x) -> match exprToAst(x, names) {
          case Some(y) -> {
            ee = Some(value = EOBExpr(expr = y))
          }
          case None -> return None
        }
        case None -> ()
      }
      Some(value = mkExpr(EIf(cond = ce, thenBranch = EOBExpr(expr = te), elseBranch = ee, thenForm = true)))
    }
    case XShort(op, lhs, rhs) -> {
      val l = match exprToAst(lhs, names) { case Some(x) -> x; case None -> return None }
      val r = match exprToAst(rhs, names) { case Some(x) -> x; case None -> return None }
      val bo = match op { case ShAnd -> BAnd; case ShOr -> BOr; case ShImplies -> BImplies; case ShCoalesce -> BCoalesce }
      Some(value = mkExpr(EBinop(op = bo, lhs = l, rhs = r)))
    }
    case XIndex(recv, idx, _) -> {
      val r = match exprToAst(recv, names) { case Some(x) -> x; case None -> return None }
      val i = match exprToAst(idx, names) { case Some(x) -> x; case None -> return None }
      val ix: List[Expr] = newList()
      ix.add(i)
      Some(value = mkExpr(EIndex(receiver = r, indices = ix)))
    }
    case XCall(Intrinsic(op), args) -> {
      val operands: List[TExpr] = newList()
      for a in args {
        match a {
          case TArgIn(v) -> operands.add(v)
          case _ -> return None
        }
      }
      val xs = match exprsToAst(operands, names) { case Some(x) -> x; case None -> return None }
      match op {
        case IoNeg -> if xs.count == 1 { Some(value = mkExpr(EPrefix(op = PreNeg, operand = xs[0]))) } else { None }
        case IoNot -> if xs.count == 1 { Some(value = mkExpr(EPrefix(op = PreNot, operand = xs[0]))) } else { None }
        case _ -> match binopOf(op) {
          case Some(bo) -> if xs.count == 2 {
            Some(value = mkExpr(EBinop(op = bo, lhs = xs[0], rhs = xs[1])))
          } else {
            None
          }
          case None -> None
        }
      }
    }
    case XForall(binders, wh, body) -> quantifierToAst(true, binders, wh, body, names)
    case XExists(binders, wh, body) -> quantifierToAst(false, binders, wh, body, names)
    case _ -> None
  }
}

func declName(d: in IfDecl): String {
  val seg = d.path.segments[d.path.segments.count - 1]
  var i = 0
  while i < seg.length {
    if seg.substring(i, 1) == "(" {
      return seg.substring(0, i)
    }
    i = i + 1
  }
  seg
}

/// A declaration as the function the verifier applies, or `None` when it is not a plain public function
/// with a complete contract over types the verifier admits.
func functionOfDecl(d: in IfDecl): Option[FunctionDecl] {
  match d.detail {
    case IfDFunc(tps, ps, ret, isAsync, _, isPure, isGenerator) -> {
      if d.kind != IfKFunc or d.vis != IfPublic or isAsync or isGenerator {
        return None
      }
      val c = match d.contracts { case Some(x) -> x; case None -> return None }
      if not c.complete or c.paramLocals.count != ps.count {
        return None
      }
      val tnames: List[String] = newList()
      val gps: List[GenericParam] = newList()
      for tp in tps {
        match tp.valueTy {
          case Some(_) -> return None
          case None -> ()
        }
        tnames.add(tp.name)
        gps.add(GPType(name = tp.name, span = ifaceSpan()))
      }
      val params: List[Param] = newList()
      val names: Map[Int, String] = newMap()
      var k = 0
      while k < ps.count {
        match ps[k].mode {
          case TMIn -> ()
          case _ -> return None
        }
        val te = match tyToTypeExpr(ps[k].ty, tnames) { case Some(t) -> t; case None -> return None }
        names.add(c.paramLocals[k], ps[k].name)
        params.add(
          Param(
            mode = PMIn,
            modeExplicit = false,
            name = ps[k].name,
            ty = te,
            dflt = None,
            annotations = newList(),
            span = ifaceSpan()
          )
        )
        k = k + 1
      }
      val rt = match tyToTypeExpr(ret, tnames) { case Some(t) -> t; case None -> return None }
      val clauses: List[ContractClause] = newList()
      for cl in c.pre {
        match exprToAst(cl.expr, names) {
          case Some(x) -> clauses.add(CCRequires(expr = x, span = ifaceSpan()))
          case None -> return None
        }
      }
      for cl in c.post {
        match exprToAst(cl.expr, names) {
          case Some(x) -> clauses.add(CCEnsures(expr = x, span = ifaceSpan()))
          case None -> ()
        }
      }
      val anns: List[Annotation] = newList()
      if isPure {
        anns.add(Annotation(name = pathOf("pure"), args = newList(), span = ifaceSpan()))
      }
      val generics: Option[GenericParams] = if gps.count > 0 {
        Some(value = GenericParams(params = gps, span = ifaceSpan(), legacyPrefixForm = false))
      } else {
        None
      }
      Some(
        value = FunctionDecl(
          docComments = newList(),
          annotations = anns,
          visibility = Some(value = VisPub(span = ifaceSpan())),
          isAsync = false,
          name = declName(d),
          generics = generics,
          params = params,
          ret = Some(value = rt),
          whereClause = None,
          contracts = clauses,
          body = None,
          span = ifaceSpan()
        )
      )
    }
    case _ -> None
  }
}

/// The functions of `i` a proof of a file that imports its package can use, before the verifier's own
/// admission (`importedCallee`).  A name two functions of the
/// package share (overloads) is left out: which one a call reaches is the checker's to say, and the
/// verifier would pick one.
pub func interfaceContractsOf(i: in Iface): InterfaceContracts {
  val res = InterfaceContracts(
    name = i.header.pkg,
    callees = newList(),
    functions = newList(),
    trusted = newList(),
    level = ifVerifString(i.header.verification),
    fnLevels = newList()
  )
  val counts: Map[String, Int] = newMap()
  for d in i.decls {
    match d.detail {
      case IfDFunc(_, _, _, _, _, _, _) -> if d.kind == IfKFunc and d.vis == IfPublic {
        val n = declName(d)
        counts.add(n, (match mapGet(counts, n) { case Some(c) -> c; case None -> 0 }) + 1)
        match d.detail {
          case IfDFunc(_, ps, _, _, _, isPure, _) -> {
            res.functions.add(IfaceFnArity(name = n, paramCount = ps.count))
            res.fnLevels.add(IfaceFnLevel(name = n, level = ifVerifString(d.level), pure = isPure))
          }
          case _ -> ()
        }
      }
      case _ -> ()
    }
  }
  for d in i.decls {
    if (match mapGet(counts, declName(d)) { case Some(c) -> c == 1; case None -> false }) and d.kind == IfKFunc {
      match functionOfDecl(d) {
        case Some(fn) -> {
          res.callees.add(fn)
          if postconditionAssumed(true, d.level, d.proof) {
            res.trusted.add(fn.name)
          }
        }
        case None -> ()
      }
    }
  }
  res
}

/// What the mode checker needs of the package whose interface is `i`: the package's level and each public
/// function's own level and purity, so V0001 and V0002 are decided per function (docs/70 §10.3, D1182).
pub func importedMetaOf(i: in Iface): ImportedMeta {
  val fns: List[ImportedFnMeta] = newList()
  for d in i.decls {
    if d.kind == IfKFunc and d.vis == IfPublic {
      match d.detail {
        case IfDFunc(_, _, _, _, _, isPure, _) -> fns.add(
          ImportedFnMeta(
            name = declName(d),
            level = ifVerifString(d.level),
            pure = isPure
          )
        )
        case _ -> ()
      }
    }
  }
  ImportedMeta(
    name = i.header.pkg,
    level = ifVerifString(i.header.verification),
    functions = fns,
    perFunction = true,
    selected = newList()
  )
}

/// `importedMetaOf` for each of the packages `names` that has an encoded interface in `ifaces` (the
/// interfaces a build holds, by package name).  A package with none, or whose interface cannot be read,
/// is left out: it is then checked by its package level, as before.
pub func importedMetasOfBytes(names: in List[String], ifaces: in Map[String, slice[Byte]]): List[ImportedMeta] {
  val metas: List[ImportedMeta] = newList()
  val seen: Map[String, Bool] = newMap()
  for n in names {
    if seen.containsKey(n) {
      continue
    }
    seen.add(n, true)
    match mapGet(ifaces, n) {
      case Some(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
        case Ok(i) -> metas.add(importedMetaOf(i))
        case Err(_) -> ()
      }
      case None -> ()
    }
  }
  metas
}
