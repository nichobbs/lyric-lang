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
import Lyric.Resolve.{dottedDefPath, funcDefPath}
import Lyric.Parser
import Lyric.Parser as Px
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir as TirT
import Lyric.Iface
import Lyric.ModeChecker.{ImportedMeta, ImportedFnMeta, VerificationLevel, VLRuntimeChecked, VLProofRequired, VLProofRequiredUnsafe, VLProofRequiredChecked, VLAxiom, vlDominates, vlDisplay, vlIsProofRequired}
import Lyric.Tir.Walk
import Lyric.ContractElaborator.{mapExpr}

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
  /// The names of the public functions with a `requires:` clause (or a contract not recorded): a call of one
  /// the verifier cannot apply fails closed (#10383).
  pub withPre: List[String] = newList()
  /// The `pub` records, unions and enums the verifier may model, as source declarations (#10383, #10583).
  pub records: List[Item] = newList()
  /// The methods of `records`, as `Record.method`, whose postcondition a proof-required caller may not assume.
  pub untrustedMethods: List[String] = newList()
  /// The names of every type the package declares.
  pub typeNames: List[String] = newList()
  /// Every union and enum case name the package declares, once per declaration.
  pub caseNames: List[String] = newList()
  /// It re-exports other packages (`pub use`), so it may offer names this list does not have.
  pub reexportsOthers: Bool = false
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
/// This is the one place the question of docs/70 Q-TIR-002 is decided (owner ruling D1216, conservative
/// as D1181 implemented it): a `@proof_required` caller assumes the postcondition only of a callee that is
/// Proven at this verifier's version (`trustedProof`, D1188) or an axiom; any other caller assumes every
/// postcondition, which is sound for partial correctness (execution cannot continue past a violated
/// `ensures:`).
pub func postconditionAssumed(callerProofRequired: in Bool, level: in IfVerif, proof: in IfProof): Bool {
  if not callerProofRequired {
    return true
  }
  match trustedProof(proof) {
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
    case TPUnit -> Some(value = "Unit")
    case _ -> None
  }
}

func tyToTypeExpr(
  t: in Ty, tparams: in (SymbolId, Int) -> Option[String], naming: in (SymbolId) -> Option[String]
): Option[TypeExpr] {
  match t {
    case TPrim(kind) -> match primName(kind) { case Some(n) -> Some(value = typeRef(n)); case None -> None }
    case TParam(owner, index) -> match tparams(owner, index) {
      case Some(n) -> Some(value = typeRef(n))
      case None -> None
    }
    case TirT.TSlice(element) -> match tyToTypeExpr(element, tparams, naming) {
      case Some(e) -> Some(
        value = TypeExpr(kind = Px.TSlice(element = e), span = ifaceSpan())
      )
      case None -> None
    }
    case TNamed(sym, args) -> match naming(sym) {
      case Some(n) -> if args.count == 0 {
        Some(value = typeRef(n))
      } else {
        val targs: List[TypeArg] = newList()
        for a in args {
          match tyToTypeExpr(a, tparams, naming) {
            case Some(te) -> targs.add(TAType(ty = te))
            case None -> return None
          }
        }
        Some(value = TypeExpr(kind = Px.TGenericApp(head = pathOf(n), args = targs), span = ifaceSpan()))
      }
      case None -> None
    }
    case _ -> None
  }
}

func noOuterParams(): (SymbolId, Int) -> Option[String] {
  { owner: SymbolId, index: Int -> None }
}

// The type parameters `names` of the declaration that owns them, by their index.
func paramsNamed(names: in List[String]): (SymbolId, Int) -> Option[String] {
  { owner: SymbolId, index: Int -> if index >= 0 and index < names.count { Some(value = names[index]) } else { None } }
}

func mkIfaceExpr(kind: in ExprKind): Expr {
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
    case TLInt(v) -> Some(value = mkIfaceExpr(ELiteral(lit = LInt(value = v, suffix = intSuffixOf(ty), raw = ""))))
    case TLBool(b) -> Some(value = mkIfaceExpr(ELiteral(lit = LBool(value = b))))
    case TLString(s) -> Some(value = mkIfaceExpr(ELiteral(lit = LString(text = s))))
    case TLUnit -> Some(value = mkIfaceExpr(ELiteral(lit = LUnit)))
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
    case CvRangeCheck(_) -> true
    case CvWrapDistinct(_) -> true
    case CvUnwrapDistinct(_) -> true
    case _ -> false
  }
}

func exprsToAst(
  es: in List[TExpr], names: in Map[Int, String], caseOf: in (SymbolId) -> Option[CaseName]
): Option[List[Expr]] {
  val res: List[Expr] = newList()
  for e in es {
    match exprToAst(e, names, caseOf) {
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
  caseOf: in (SymbolId) -> Option[CaseName],
): Option[Expr] {
  val bs: List[PropertyBinder] = newList()
  for b in binders {
    val noParams: List[String] = newList()
    val te = match tyToTypeExpr(b.ty, paramsNamed(noParams), { sym: SymbolId -> None }) {
      case Some(t) -> t
      case None -> return None
    }
    names.add(b.id.id, b.name)
    bs.add(PropertyBinder(name = b.name, ty = te, span = ifaceSpan()))
  }
  var guard: Option[Expr] = None
  match wh {
    case Some(w) -> match exprToAst(w, names, caseOf) {
      case Some(g) -> {
        guard = Some(value = g)
      }
      case None -> return None
    }
    case None -> ()
  }
  val bd = match exprToAst(body, names, caseOf) { case Some(x) -> x; case None -> return None }
  if isForall {
    Some(value = mkIfaceExpr(EForall(binders = bs, whereExpr = guard, body = bd, bodyForm = QBodyBraced)))
  } else {
    Some(value = mkIfaceExpr(EExists(binders = bs, whereExpr = guard, body = bd, bodyForm = QBodyBraced)))
  }
}

/// A recorded clause as a parser expression over the parameters' names, or `None` for a form with no
/// source equivalent the verifier translates.
pub func exprToAst(e: in TExpr, names: in Map[Int, String], caseOf: in (SymbolId) -> Option[CaseName]): Option[Expr] {
  match e.kind {
    case XLit(l) -> litToExpr(l, e.ty)
    case XLocal(l) -> match mapGet(names, l.id) {
      case Some(n) -> Some(value = mkIfaceExpr(EPath(path = pathOf(n))))
      case None -> None
    }
    case XResult -> Some(value = mkIfaceExpr(EResult))
    case XOld(inner) -> match exprToAst(inner, names, caseOf) {
      case Some(x) -> Some(value = mkIfaceExpr(EOld(inner = x)))
      case None -> None
    }
    case XField(recv, f) -> match exprToAst(recv, names, caseOf) {
      case Some(x) -> Some(value = mkIfaceExpr(EMember(receiver = x, memberName = f.name)))
      case None -> None
    }
    case XConstruct(sym, fields) -> match caseOf(sym) {
      case Some(c) -> {
        val path = mkIfaceExpr(EPath(path = caseRefPath(c.typeName, c.caseName, ifaceSpan())))
        if fields.count == 0 {
          Some(value = path)
        } else {
          match exprsToAst(fields, names, caseOf) {
            case Some(xs) -> {
              val args: List[CallArg] = newList()
              for x in xs {
                args.add(CAPositional(expr = x))
              }
              Some(value = mkIfaceExpr(ECall(fn = path, args = args)))
            }
            case None -> None
          }
        }
      }
      case None -> None
    }
    case XConvert(k, inner) -> if conversionIsTransparent(k) { exprToAst(inner, names, caseOf) } else { None }
    case XIf(c, t, el) -> {
      val ce = match exprToAst(c, names, caseOf) { case Some(x) -> x; case None -> return None }
      val te = match exprToAst(t, names, caseOf) { case Some(x) -> x; case None -> return None }
      var ee: Option[ExprOrBlock] = None
      match el {
        case Some(x) -> match exprToAst(x, names, caseOf) {
          case Some(y) -> {
            ee = Some(value = EOBExpr(expr = y))
          }
          case None -> return None
        }
        case None -> ()
      }
      Some(value = mkIfaceExpr(EIf(cond = ce, thenBranch = EOBExpr(expr = te), elseBranch = ee, thenForm = true)))
    }
    case XShort(op, lhs, rhs) -> {
      val l = match exprToAst(lhs, names, caseOf) { case Some(x) -> x; case None -> return None }
      val r = match exprToAst(rhs, names, caseOf) { case Some(x) -> x; case None -> return None }
      val bo = match op { case ShAnd -> BAnd; case ShOr -> BOr; case ShImplies -> BImplies; case ShCoalesce -> BCoalesce }
      Some(value = mkIfaceExpr(EBinop(op = bo, lhs = l, rhs = r)))
    }
    case XIndex(recv, idx, _) -> {
      val r = match exprToAst(recv, names, caseOf) { case Some(x) -> x; case None -> return None }
      val i = match exprToAst(idx, names, caseOf) { case Some(x) -> x; case None -> return None }
      val ix: List[Expr] = newList()
      ix.add(i)
      Some(value = mkIfaceExpr(EIndex(receiver = r, indices = ix)))
    }
    case XCall(Intrinsic(op), args) -> {
      val operands: List[TExpr] = newList()
      for a in args {
        match a {
          case TArgIn(v) -> operands.add(v)
          case _ -> return None
        }
      }
      val xs = match exprsToAst(operands, names, caseOf) { case Some(x) -> x; case None -> return None }
      match op {
        case IoNeg -> if xs.count == 1 { Some(value = mkIfaceExpr(EPrefix(op = PreNeg, operand = xs[0]))) } else { None }
        case IoNot -> if xs.count == 1 { Some(value = mkIfaceExpr(EPrefix(op = PreNot, operand = xs[0]))) } else { None }
        case _ -> match binopOf(op) {
          case Some(bo) -> if xs.count == 2 {
            Some(value = mkIfaceExpr(EBinop(op = bo, lhs = xs[0], rhs = xs[1])))
          } else {
            None
          }
          case None -> None
        }
      }
    }
    case XForall(binders, wh, body) -> quantifierToAst(true, binders, wh, body, names, caseOf)
    case XExists(binders, wh, body) -> quantifierToAst(false, binders, wh, body, names, caseOf)
    case _ -> None
  }
}

// The first segment of a canonical case reference, which no source can spell.
func caseRefHead(): String {
  "!case"
}

/// The reference a contract of another package names a case by: `!case.<Type>.<Case>` (#10583).
pub func caseRefPath(typeName: in String, caseName: in String, span: in Span): ModulePath {
  val segs: List[String] = newList()
  segs.add(caseRefHead())
  segs.add(typeName)
  segs.add(caseName)
  ModulePath(segments = segs, span = span)
}

pub func isCaseRef(path: in ModulePath): Bool {
  path.segments.count == 3 and path.segments[0] == caseRefHead()
}

/// A union or enum case by the name of its type and its own.
pub record CaseName {
  pub typeName: String
  pub caseName: String
}

// The cases of the unions and enums of `i`, by def-path key: what a clause's constructed value names.
func casesOf(i: in Iface): Map[String, CaseName] {
  val res: Map[String, CaseName] = newMap()
  for d in i.decls {
    if (d.kind == IfKUnionCase or d.kind == IfKEnumCase) and d.path.segments.count == 2 {
      res.add(defPathKey(d.path), CaseName(typeName = d.path.segments[0], caseName = d.path.segments[1]))
    }
  }
  res
}

func caseNameOf(it: in DefPathInterner, cases: in Map[String, CaseName], sym: in SymbolId): Option[CaseName] {
  match defPathKeyOf(it, sym) {
    case Some(key) -> mapGet(cases, key)
    case None -> None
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
// `outer` names the type parameters of the record a method is declared in.
func functionOfDecl(
  d: in IfDecl,
  naming: in (SymbolId) -> Option[String],
  outer: in (SymbolId, Int) -> Option[String],
  caseOf: in (SymbolId) -> Option[CaseName],
): Option[FunctionDecl] {
  match d.detail {
    case IfDFunc(tps, ps, ret, isAsync, _, isPure, isGenerator) -> {
      if (d.kind != IfKFunc and d.kind != IfKMethod) or d.vis != IfPublic or isAsync or isGenerator {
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
      val own = paramsNamed(tnames)
      val tparams = { owner: SymbolId, index: Int ->
        match outer(owner, index) {
          case Some(n) -> Some(value = n)
          case None -> own(owner, index)
        }
      }
      val params: List[Param] = newList()
      val names: Map[Int, String] = newMap()
      var k = 0
      while k < ps.count {
        val mode = match ps[k].mode { case TMIn -> PMIn; case TMOut -> PMOut; case TMInout -> PMInout }
        val te = match tyToTypeExpr(ps[k].ty, tparams, naming) { case Some(t) -> t; case None -> return None }
        names.add(c.paramLocals[k], ps[k].name)
        params.add(
          Param(
            mode = mode,
            modeExplicit = false,
            name = ps[k].name,
            ty = te,
            // A default over constants alone is what a call that leaves the argument out passes (#10383); one
            // that names anything has no expression here, so such a call fails closed.
            dflt = match ps[k].dflt { case Some(e) -> exprToAst(e, newMap(), caseOf); case None -> None },
            annotations = newList(),
            span = ifaceSpan()
          )
        )
        k = k + 1
      }
      val rt = match tyToTypeExpr(ret, tparams, naming) { case Some(t) -> t; case None -> return None }
      val clauses: List[ContractClause] = newList()
      for cl in c.pre {
        match exprToAst(cl.expr, names, caseOf) {
          case Some(x) -> clauses.add(CCRequires(expr = x, span = ifaceSpan()))
          case None -> return None
        }
      }
      for cl in c.post {
        match exprToAst(cl.expr, names, caseOf) {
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
/// admission (`importedCallee`).  Overloads are
/// all listed; a call reaches one only when the verifier can tell which (`resolveOverloadedCallee`).
pub func interfaceContractsOf(i: in Iface, it: in DefPathInterner): InterfaceContracts {
  val res = InterfaceContracts(
    name = i.header.pkg,
    callees = newList(),
    functions = newList(),
    trusted = newList(),
    level = ifVerifString(i.header.verification),
    fnLevels = newList()
  )
  for d in i.decls {
    match d.detail {
      case IfDFunc(_, _, _, _, _, _, _) -> if d.kind == IfKFunc and d.vis == IfPublic {
        val n = declName(d)
        match d.detail {
          case IfDFunc(_, ps, _, _, _, isPure, _) -> {
            res.functions.add(IfaceFnArity(name = n, paramCount = ps.count))
            val preFree = match d.contracts { case Some(c) -> c.complete and c.pre.count == 0; case None -> false }
            if not preFree {
              res.withPre.add(n)
            }
            res.fnLevels.add(IfaceFnLevel(name = n, level = ifVerifString(d.level), pure = isPure))
          }
          case _ -> ()
        }
      }
      case _ -> ()
    }
  }
  // `trusted` is by name, so one overload whose postcondition may not be assumed withholds them all.
  val untrusted: Map[String, Bool] = newMap()
  for d in i.decls {
    if d.kind == IfKFunc and d.vis == IfPublic and not postconditionAssumed(true, d.level, d.proof) {
      untrusted.add(declName(d), true)
    }
  }
  val untrustedMethods: List[String] = newList()
  for d in i.decls {
    if d.kind == IfKMethod and d.path.segments.count == 2 and not postconditionAssumed(true, d.level, d.proof) {
      untrustedMethods.add(d.path.segments[0] + "." + declName(d))
    }
  }
  val named: Map[String, String] = newMap()
  val records = modelledRecords(i, it, named)
  val naming = { sym: SymbolId -> recordNameOf(it, named, sym) }
  val cases = casesOf(i)
  val caseOf = { sym: SymbolId -> caseNameOf(it, cases, sym) }
  for d in i.decls {
    if d.kind == IfKFunc {
      match functionOfDecl(d, naming, noOuterParams(), caseOf) {
        case Some(fn) -> {
          res.callees.add(fn)
          if not untrusted.containsKey(fn.name) and not res.trusted.contains(fn.name) {
            res.trusted.add(fn.name)
          }
        }
        case None -> ()
      }
    }
  }
  val types: List[String] = newList()
  for d in i.decls {
    if d.path.segments.count == 1 and declaresType(d.kind) {
      types.add(d.path.segments[0])
    }
  }
  val caseNames: List[String] = newList()
  for k in mapKeys(cases) {
    caseNames.add(cases[k].caseName)
  }
  res.copy(
    caseNames = caseNames,
    records = records,
    untrustedMethods = untrustedMethods,
    typeNames = types,
    reexportsOthers = i.reexports.count > 0
  )
}

func declaresType(k: in IfKind): Bool {
  match k {
    case IfKFunc -> false
    case IfKRecord -> true
    case IfKExposedRecord -> true
    case IfKUnion -> true
    case IfKEnum -> true
    case IfKInterface -> true
    case IfKOpaque -> true
    case IfKProtected -> true
    case IfKDistinct -> true
    case IfKAlias -> true
    case IfKExtern -> true
    case _ -> false
  }
}

func recordNameOf(it: in DefPathInterner, named: in Map[String, String], sym: in SymbolId): Option[String] {
  match defPathKeyOf(it, sym) {
    case Some(key) -> mapGet(named, key)
    case None -> None
  }
}

// The `pub` records, unions and enums of `i` the verifier may model, as source declarations, and their def-path keys in `named`:
// fields of primitive types, their own type parameters or other such records, literal or no defaults, methods
// whose signatures and preconditions have source equivalents, and no other members; unions and enums without
// type parameters whose payloads are such types.  An invariant must have a
// source equivalent over `self`.  A record whose attributes or invariants the interface does not carry is left out.
func modelledRecords(i: in Iface, it: in DefPathInterner, named: in Map[String, String]): List[Item] {
  val methods: Map[String, List[IfDecl]] = newMap()
  val withOtherMembers: Map[String, Bool] = newMap()
  for d in i.decls {
    if d.path.segments.count > 1 {
      if d.kind == IfKUnionCase or d.kind == IfKEnumCase {
        continue
      }
      val owner = d.path.segments[0]
      if d.path.segments.count == 2 and d.kind == IfKMethod {
        val known: List[IfDecl] = match mapGet(methods, owner) { case Some(ms) -> ms; case None -> newList() }
        known.add(d)
        methods[owner] = known
      } else {
        withOtherMembers[owner] = true
      }
    }
  }
  val cases = casesOf(i)
  val caseOf = { sym: SymbolId -> caseNameOf(it, cases, sym) }
  val res: List[Item] = newList()
  for d in i.decls {
    if d.path.segments.count == 1 and d.kind == IfKEnum and d.vis == IfPublic {
      res.add(enumItemOf(d, i))
      named.add(defPathKey(d.path), d.path.segments[0])
    }
  }
  var grew = true
  while grew {
    grew = false
    for d in i.decls {
      if d.path.segments.count == 1 and not named.containsKey(defPathKey(d.path)) and not withOtherMembers.containsKey(d.path.segments[0]) {
        val own: List[IfDecl] = match mapGet(methods, d.path.segments[0]) { case Some(ms) -> ms; case None -> newList() }
        val naming = { sym: SymbolId -> recordNameOf(it, named, sym) }
        val item = if d.kind == IfKUnion { unionItemOf(d, i, it, naming) } else { recordItemOf(d, own, it, naming, caseOf) }
        match item {
          case Some(item) -> {
            res.add(item)
            named.add(defPathKey(d.path), d.path.segments[0])
            grew = true
          }
          case None -> ()
        }
      }
    }
  }
  res
}

func typeItem(name: in IfDecl, kind: in ItemKind): Item {
  Item(
    docComments = newList(),
    annotations = newList(),
    visibility = Some(value = VisPub(span = ifaceSpan())),
    kind = kind,
    span = ifaceSpan()
  )
}

// The cases of the union or enum `d` of `i`, in declaration order.
func caseDecls(d: in IfDecl, i: in Iface): List[IfDecl] {
  val res: List[IfDecl] = newList()
  for c in i.decls {
    if (c.kind == IfKUnionCase or c.kind == IfKEnumCase) and c.path.segments.count == 2 and c.path.segments[0] == d.path.segments[0] {
      res.add(c)
    }
  }
  res
}

func enumItemOf(d: in IfDecl, i: in Iface): Item {
  val cases: List[EnumCase] = newList()
  for c in caseDecls(d, i) {
    cases.add(EnumCase(docComments = newList(), annotations = newList(), name = c.path.segments[1], span = ifaceSpan()))
  }
  typeItem(d, IEnum(decl = EnumDecl(name = d.path.segments[0], cases = cases, span = ifaceSpan())))
}

// `None` for a generic union or one with a payload type that has no source equivalent yet.
func unionItemOf(
  d: in IfDecl, i: in Iface, it: in DefPathInterner, naming: in (SymbolId) -> Option[String]
): Option[Item] {
  if d.vis != IfPublic {
    return None
  }
  match d.detail {
    case IfDType(tps) -> if tps.count > 0 { return None }
    case _ -> return None
  }
  val key = defPathKey(d.path)
  val name = d.path.segments[0]
  val withSelf = { sym: SymbolId ->
    match defPathKeyOf(it, sym) {
      case Some(k) -> if k == key { Some(value = name) } else { naming(sym) }
      case None -> None
    }
  }
  val cases: List[UnionCase] = newList()
  for c in caseDecls(d, i) {
    val fs = match c.detail { case IfDCase(fields) -> fields; case _ -> return None }
    val fields: List[UnionField] = newList()
    for f in fs {
      val te = match tyToTypeExpr(f.ty, noOuterParams(), withSelf) { case Some(t) -> t; case None -> return None }
      fields.add(UFNamed(name = f.name, ty = te, span = ifaceSpan()))
    }
    cases.add(
      UnionCase(
        docComments = newList(),
        annotations = newList(),
        name = c.path.segments[1],
        fields = fields,
        span = ifaceSpan()
      )
    )
  }
  Some(
    value = typeItem(
      d,
      IUnion(
        decl = UnionDecl(name = name, generics = None, whereClause = None, cases = cases, span = ifaceSpan())
      )
    )
  )
}

// The method `m` of the record `rec`, whose type parameters are `recParams`, as a source method over `self`.
func methodOfDecl(
  m: in IfDecl,
  rec: in IfDecl,
  recParams: in List[String],
  it: in DefPathInterner,
  naming: in (SymbolId) -> Option[String],
  caseOf: in (SymbolId) -> Option[CaseName],
): Option[FunctionDecl] {
  val key = defPathKey(rec.path)
  val name = rec.path.segments[0]
  val isRecord = { sym: SymbolId -> match defPathKeyOf(it, sym) { case Some(k) -> k == key; case None -> false } }
  val outer = { owner: SymbolId, index: Int ->
    if isRecord(owner) and index >= 0 and index < recParams.count {
      Some(value = recParams[index])
    } else {
      None
    }
  }
  // A method's signature may name its own record, which is not yet among the modelled ones.
  val withSelf = { sym: SymbolId -> if isRecord(sym) { Some(value = name) } else { naming(sym) } }
  val fn = match functionOfDecl(m, withSelf, outer, caseOf) { case Some(f) -> f; case None -> return None }
  val clauses: List[ContractClause] = newList()
  for c in fn.contracts {
    clauses.add(
      match c {
        case CCRequires(e, sp) -> CCRequires(expr = mapExpr(e, { x: Expr -> selfPathAsSelf(x) }), span = sp)
        case CCEnsures(e, sp) -> CCEnsures(expr = mapExpr(e, { x: Expr -> selfPathAsSelf(x) }), span = sp)
        case _ -> c
      }
    )
  }
  Some(value = fn.copy(contracts = clauses))
}

// A record's recorded invariants as members over `self`, or `None` when one has no source equivalent.
func invariantMembers(inv: in IfInvariants, caseOf: in (SymbolId) -> Option[CaseName]): Option[List[RecordMember]] {
  if not inv.complete {
    return None
  }
  val names: Map[Int, String] = newMap()
  names.add(inv.selfLocal, "self")
  val res: List[RecordMember] = newList()
  for c in inv.clauses {
    val e = match exprToAst(c.expr, names, caseOf) { case Some(x) -> x; case None -> return None }
    val own = mapExpr(e, { x: Expr -> selfPathAsSelf(x) })
    res.add(RMInvariant(inv = InvariantClause(expr = own, span = ifaceSpan())))
  }
  Some(value = res)
}

func selfPathAsSelf(e: in Expr): Expr {
  match e.kind {
    case EPath(path) -> if path.segments.count == 1 and path.segments[0] == "self" { mkIfaceExpr(ESelf) } else { e }
    case _ -> e
  }
}

func recordItemOf(
  d: in IfDecl,
  methods: in List[IfDecl],
  it: in DefPathInterner,
  naming: in (SymbolId) -> Option[String],
  caseOf: in (SymbolId) -> Option[CaseName],
): Option[Item] {
  if (d.kind != IfKRecord and d.kind != IfKExposedRecord) or d.vis != IfPublic or not d.attrs.carried {
    return None
  }
  val invariants = match d.invariants {
    case Some(inv) -> match invariantMembers(inv, caseOf) {
      case Some(ms) -> ms
      case None -> return None
    }
    case None -> return None
  }
  val (tps, fs) = match d.detail { case IfDRecord(tps, fields) -> (tps, fields); case _ -> return None }
  val recParams: List[String] = newList()
  val gps: List[GenericParam] = newList()
  for tp in tps {
    match tp.valueTy {
      case Some(_) -> return None
      case None -> ()
    }
    recParams.add(tp.name)
    gps.add(GPType(name = tp.name, span = ifaceSpan()))
  }
  val key = defPathKey(d.path)
  val ownName = d.path.segments[0]
  // A field of the record's own type has no value, so its name is not offered to the fields.
  val fieldParams = { owner: SymbolId, index: Int ->
    match defPathKeyOf(it, owner) {
      case Some(k) -> if k == key and index >= 0 and index < recParams.count {
        Some(value = recParams[index])
      } else {
        None
      }
      case None -> None
    }
  }
  val members: List[RecordMember] = newList()
  for f in fs {
    // A `var` field may change at any call that reaches the record, which the proof does not track.
    if f.mutable {
      return None
    }
    val te = match tyToTypeExpr(f.ty, fieldParams, naming) { case Some(t) -> t; case None -> return None }
    var dflt: Option[Expr] = None
    if f.hasDefault {
      match f.dflt {
        case Some(e) -> match e.kind { case XLit(l) -> { dflt = litToExpr(l, e.ty) }; case _ -> return None }
        case None -> return None
      }
      if not isSome(dflt) {
        return None
      }
    }
    members.add(
      RMField(
        field = FieldDecl(
          docComments = newList(),
          annotations = newList(),
          visibility = None,
          isMutable = f.mutable,
          name = f.name,
          ty = te,
          dflt = dflt,
          span = ifaceSpan()
        )
      )
    )
  }
  for m in methods {
    match methodOfDecl(m, d, recParams, it, naming, caseOf) {
      case Some(fn) -> members.add(RMFunc(fn = fn))
      case None -> return None
    }
  }
  for m in invariants {
    members.add(m)
  }
  val generics: Option[GenericParams] = if gps.count > 0 {
    Some(value = GenericParams(params = gps, span = ifaceSpan(), legacyPrefixForm = false))
  } else {
    None
  }
  val decl = RecordDecl(name = ownName, generics = generics, whereClause = None, members = members, span = ifaceSpan())
  Some(
    value = Item(
      docComments = newList(),
      annotations = newList(),
      visibility = Some(value = VisPub(span = ifaceSpan())),
      kind = IRecord(decl),
      span = ifaceSpan()
    )
  )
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

// ── Calls through the typed IR (docs/70 §10.3, D1185) ────────────────────────
/// The package a DefPath key (`Pkg::segments`) names.
func keyPackageOf(key: in String): String {
  var i = 0
  while i + 1 < key.length {
    if key.substring(i, 2) == "::" {
      return key.substring(0, i)
    }
    i = i + 1
  }
  ""
}

/// The name a DefPath key declares, without its package or its signature.
func keyDisplayName(key: in String): String {
  var start = 0
  var i = 0
  while i + 1 < key.length {
    if key.substring(i, 2) == "::" {
      start = i + 2
    }
    i = i + 1
  }
  var name = key.substring(start, key.length - start)
  var j = 0
  while j < name.length {
    if name.substring(j, 1) == "(" {
      name = name.substring(0, j)
      j = name.length
    }
    j = j + 1
  }
  name
}

func levelOfIfVerif(v: in IfVerif): VerificationLevel {
  match v {
    case IfRuntimeChecked -> VLRuntimeChecked
    case IfProofRequired -> VLProofRequired
    case IfProofRequiredUnsafe -> VLProofRequiredUnsafe
    case IfProofRequiredChecked -> VLProofRequiredChecked
    case IfAxiom -> VLAxiom
  }
}

/// A call of a declaration of another package: its DefPath key and where the call is.
record CrossCall {
  key: String
  span: Span
  /// The function is named as a value (passed, stored or returned) rather than called: the eventual call goes through
  /// the value, where this check cannot see it.
  asValue: Bool = false
}

/// The calls the body of `fn` makes to a declaration of a package other than `ownPkg`, and the functions of other
/// packages it names as values.  A call through an interface is the interface method's.
func crossCallsOf(fn: in TFnDecl, ownPkg: in String, it: in DefPathInterner): List[CrossCall] {
  val found: List[CrossCall] = newList()
  val body = match fn.body { case Some(b) -> b; case None -> return found }
  val note = { sym: SymbolId, span: Span, asValue: Bool ->
    match defPathKeyOf(it, sym) {
      case Some(key) -> {
        val pkg = keyPackageOf(key)
        if pkg != "" and pkg != ownPkg {
          found.add(CrossCall(key = key, span = span, asValue = asValue))
        }
      }
      case None -> ()
    }
  }
  val w = newWalker(
    { x: TExpr ->
      match x.kind {
        case XCall(callee, _) -> match callee {
          case Direct(sym, _) -> note(sym, x.span, false)
          case Interface(_, _, method, _) -> note(method, x.span, false)
          case _ -> ()
        }
        // A function of another package used as a value: the call through the value is the callee's call.  The
        // declaration lookup leaves out a name that is a `val` or `const`.
        case XGlobal(sym, _) -> note(sym, x.span, true)
        case _ -> ()
      }
      None
    },
    { x: TExpr -> x }
  )
  val _ = walkExpr(w, body)
  found
}

/// The DefPath keys of the functions each function of `funcs` reaches: a direct call, a call through an
/// interface (the interface method's key) and a function used as a value, of this package or another, by the
/// caller's own key.  A key that names no function is harmless to a reader that looks it up in a table of functions.
pub func callsOfFunctions(funcs: in List[TFnDecl], it: in DefPathInterner): Map[String, List[String]] {
  val res: Map[String, List[String]] = newMap()
  for fn in funcs {
    val callerKey = match defPathKeyOf(it, fn.sym) { case Some(k) -> k; case None -> continue }
    val found: List[String] = newList()
    val body = match fn.body { case Some(b) -> b; case None -> { res.add(callerKey, found); continue } }
    val note = { sym: SymbolId -> match defPathKeyOf(it, sym) { case Some(key) -> found.add(key); case None -> () } }
    val w = newWalker(
      { x: TExpr ->
        match x.kind {
          case XCall(callee, _) -> match callee {
            case Direct(sym, _) -> note(sym)
            case Interface(_, _, method, _) -> note(method)
            case _ -> ()
          }
          case XGlobal(sym, _) -> note(sym)
          case _ -> ()
        }
        None
      },
      { x: TExpr -> x }
    )
    val _ = walkExpr(w, body)
    res.add(callerKey, found)
  }
  res
}

/// An interface with its declarations by DefPath key, built once per interface.
record IfaceIndex {
  iface: Iface
  byKey: Map[String, IfDecl]
}

func indexIface(i: in Iface): IfaceIndex {
  val byKey: Map[String, IfDecl] = newMap()
  for d in i.decls {
    val k = defPathKey(d.path)
    if not byKey.containsKey(k) {
      byKey.add(k, d)
    }
  }
  // A caller names a dot-named function `Pkg::Owner.name(..)`; the interface declares it as a member of `Owner`
  // (marked, D1563), so each is also filed under the caller's name for it (#10338).
  for d in i.decls {
    match checkerKeyOfMember(defPathKey(d.path)) {
      case Some(k) -> if not byKey.containsKey(k) { byKey.add(k, d) }
      case None -> ()
    }
  }
  IfaceIndex(iface = i, byKey = byKey)
}

// `Pkg::Owner::name!fn(..)` as the checker names that function, `Pkg::Owner.name(..)`.  None for any other key.
func checkerKeyOfMember(key: in String): Option[String] {
  val sep = match key.indexOf("::") { case Some(i) -> i; case None -> return None }
  val head = key.substring(sep + 2, key.length - sep - 2)
  val open = paramListStart(head)
  val name = head.substring(0, open)
  val inner = match name.indexOf("::") { case Some(i) -> i; case None -> return None }
  val member = name.substring(inner + 2, name.length - inner - 2)
  if isSome(member.indexOf("::")) {
    return None
  }
  val spelled = segmentName(member)
  if spelled.length == member.length {
    return None
  }
  Some(
    value = key.substring(0, sep + 2) + name.substring(0, inner) + "." + spelled +
      head.substring(open, head.length - open)
  )
}

/// What a call to the function at DefPath key `key` of another package earns, from the interfaces a build holds
/// (`ifaces`, by package name): None for a key no interface declares as a function, else `calleeTrustOfDecl`.  Each
/// interface is read once.
pub func importedTrustFrom(ifaces: in Map[String, slice[Byte]]): (String) -> Option[CalleeTrust] {
  val decoded: Map[String, Option[IfaceIndex]] = newMap()
  { key: String ->
    val pkg = keyPackageOf(key)
    if not decoded.containsKey(pkg) {
      val parsed: Option[IfaceIndex] = match mapGet(ifaces, pkg) {
        case Some(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
          case Ok(i) -> Some(value = indexIface(i))
          case Err(_) -> None
        }
        case None -> None
      }
      decoded.add(pkg, parsed)
    }
    val known: Option[IfaceIndex] = match mapGet(decoded, pkg) { case Some(o) -> o; case None -> None }
    match known {
      case Some(index) -> match mapGet(index.byKey, key) {
        case Some(d) -> match d.detail {
          case IfDFunc(_, _, _, _, _, _, _) -> Some(value = calleeTrustOfDecl(d))
          case _ -> None
        }
        case None -> None
      }
      case None -> None
    }
  }
}

/// The DefPath key of the function `fn` declared in package `pkg`, as `Lyric.Resolve` names it: a function
/// `Type.member` is a method of `Type`.
pub func callerKeyOf(pkg: in String, fn: in FunctionDecl): String {
  var dot = -1
  var i = 0
  while i < fn.name.length and dot < 0 {
    if fn.name.substring(i, 1) == "." {
      dot = i
    }
    i = i + 1
  }
  if dot > 0 {
    defPathKey(dottedDefPath(pkg, fn.name, fn.params))
  } else {
    defPathKey(funcDefPath(pkg, fn.name, fn.params))
  }
}

/// The keys under which the level of the function `fn` of package `pkg` is filed for `crossPackageDiagnostics`:
/// `callerKeyOf`, and for a dot-named function also the checker's own key, `Pkg::Owner.name(..)`, which is what the
/// built function's symbol carries.
pub func callerLevelKeys(pkg: in String, fn: in FunctionDecl): List[String] {
  val keys: List[String] = newList()
  keys.add(callerKeyOf(pkg, fn))
  val checkers = defPathKey(funcDefPath(pkg, fn.name, fn.params))
  if checkers != keys[0] {
    keys.add(checkers)
  }
  keys
}

/// The diagnostics of the mode check followed by those of the typed-IR call check, leaving out a typed-IR
/// diagnostic for a call the mode check's name-based pass already refused: the same line and column of the same
/// file (two files of a package can share a position).
pub func mergeCallDiagnostics(modeDiags: in List[Diagnostic], tirDiags: in List[Diagnostic]): List[Diagnostic] {
  val res: List[Diagnostic] = newList()
  val refusedAt: Map[String, Bool] = newMap()
  for d in modeDiags {
    res.add(d)
    if d.code == "V0002" {
      refusedAt.add(positionKey(d.span), true)
    }
  }
  for d in tirDiags {
    if not refusedAt.containsKey(positionKey(d.span)) {
      res.add(d)
    }
  }
  res
}

func positionKey(sp: in Span): String = toString(sp.startPos.fileId) + ":" + toString(sp.startPos.line) + ":" + toString(sp.startPos.column)

/// V0002 for the calls a `@proof_required` function of the package `ownPkg` makes, in its built bodies `funcs`, to a
/// function of another package whose interface is in `ifaces` (the interfaces a build holds, by package name): the callee
/// the checker resolved, so a method call through a value and a function reached any other way are found as well as a
/// qualified name.  A callee that is not `@axiom`, `@pure` or at a level that dominates the caller's is refused.
/// `callerLevels` names the level of each function of the file by its DefPath key (`callerKeyOf`), so two overloads
/// of one name keep their own; a function it does not name has `fileLevel`.
pub func crossPackageDiagnostics(
  funcs: in List[TFnDecl],
  ownPkg: in String,
  it: in DefPathInterner,
  ifaces: in Map[String, slice[Byte]],
  callerLevels: in Map[String, VerificationLevel],
  fileLevel: in VerificationLevel,
): List[Diagnostic] {
  val diags: List[Diagnostic] = newList()
  val decoded: Map[String, Option[IfaceIndex]] = newMap()
  for fn in funcs {
    val callerKey = match defPathKeyOf(it, fn.sym) { case Some(k) -> k; case None -> "" }
    val callerName = keyDisplayName(callerKey)
    val callerLevel = match mapGet(callerLevels, callerKey) { case Some(l) -> l; case None -> fileLevel }
    if not vlIsProofRequired(callerLevel) {
      continue
    }
    for cc in crossCallsOf(fn, ownPkg, it) {
      val calleeKey = cc.key
      val span = cc.span
      val pkg = keyPackageOf(calleeKey)
      if not decoded.containsKey(pkg) {
        val parsed: Option[IfaceIndex] = match mapGet(ifaces, pkg) {
          case Some(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
            case Ok(i) -> Some(value = indexIface(i))
            case Err(msg) -> {
              diags.add(
                warningDiagnostic(
                  "W0043",
                  "the interface of package '" + pkg + "' cannot be read (" + msg +
                    "), so its functions are not checked against V0002 here",
                  span
                )
              )
              None
            }
          }
          case None -> None
        }
        decoded.add(pkg, parsed)
      }
      val known: Option[IfaceIndex] = match mapGet(decoded, pkg) { case Some(o) -> o; case None -> None }
      match known {
        case Some(index) -> {
          match mapGet(index.byKey, calleeKey) {
            case Some(d) -> match d.detail {
              case IfDFunc(_, _, _, _, _, isPure, _) -> {
                val level = levelOfIfVerif(d.level)
                if not (isPure or vlDominates(level, callerLevel)) {
                  diags.add(
                    errorDiagnostic(
                      "V0002",
                      "proof-required function '" + callerName + "' may not call '" + pkg + "." + keyDisplayName(calleeKey) + "' (" +
                        vlDisplay(level) +
                        (if cc.asValue then ") through a function value" else ")") +
                        "; upgrade the callee, mark it @axiom or @pure, or shift the caller to @runtime_checked",
                      span
                    )
                  )
                }
              }
              case _ -> ()
            }
            case None -> ()
          }
        }
        case _ -> ()
      }
    }
  }
  diags
}
