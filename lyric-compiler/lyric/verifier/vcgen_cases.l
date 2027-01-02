//! verifier/vcgen_cases.l — union and enum cases as datatype constructors (#10583).
//! Part of the Lyric.Verifier vcgen split.
//!
//! A union or enum whose payloads are integers, `Bool`, `String`, `Double`, value records, its own type
//! parameters or other such types is an SMT datatype with one constructor per case, so distinct cases are
//! distinct values.  A generic union is one parametric datatype, as a generic record is (#8340).  A contract of another
//! package names a case in that package's scope, so it is rewritten to the canonical reference
//! `!case.<Type>.<Case>`, which no source can spell, before the caller's scope reads it.
package Lyric.Verifier

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator as CE
import Lyric.VerifierIface.{caseRefPath, isCaseRef}

func caseCtorName(typeName: in String, caseName: in String): String {
  typeName + "!" + caseName
}

func caseSelectorName(typeName: in String, caseName: in String, field: in String): String {
  typeName + "!" + caseName + "!" + field
}

// The key under which `valueTypes` records that more than one union or enum in scope has a case `name`.
func ambiguousCaseKey(name: in String): String {
  "!ambiguouscase!" + name
}

// ─── Datatypes ───────────────────────────────────────────────────────────────
record CaseType {
  name: String
  cases: List[String]
  fieldNames: List[List[String]]
  fieldTypes: List[List[TypeExpr]]
  typeParams: List[String]
}

func caseTypeOfItem(it: in Item): Option[CaseType] {
  val cases: List[String] = newList()
  val names: List[List[String]] = newList()
  val types: List[List[TypeExpr]] = newList()
  match it.kind {
    case IEnum(d) -> {
      for c in d.cases {
        cases.add(c.name)
        val noNames: List[String] = newList()
        val noTypes: List[TypeExpr] = newList()
        names.add(noNames)
        types.add(noTypes)
      }
      val noParams: List[String] = newList()
      Some(value = CaseType(name = d.name, cases = cases, fieldNames = names, fieldTypes = types, typeParams = noParams))
    }
    case IUnion(d) -> {
      // A value generic parameter only sizes arrays (docs/01 §2.7), so it is no sort parameter: the datatype
      // serves every length, and a payload it sizes has a length the proof does not know.
      val typeParams = genericTypeParamNames(d.generics)
      for c in d.cases {
        cases.add(c.name)
        val fns: List[String] = newList()
        val tys: List[TypeExpr] = newList()
        var i = 0
        for f in c.fields {
          match f {
            case UFNamed(n, t, _) -> {
              fns.add(n)
              tys.add(t)
            }
            case UFPos(t, _) -> {
              fns.add("_" + toString(i))
              tys.add(t)
            }
          }
          i = i + 1
        }
        names.add(fns)
        types.add(tys)
      }
      Some(value = CaseType(name = d.name, cases = cases, fieldNames = names, fieldTypes = types, typeParams = typeParams))
    }
    case _ -> None
  }
}

// A payload sort a datatype may hold: its values are immutable and the proof tracks no writes to them.  A slice is
// never written (D400), and an array or buffer in a union is a value of its own (docs/01 §2.7), so each is one when
// its elements are, as is an instantiation of another declared datatype, `Option` or `Result` when its type
// arguments are.  `==` on a datatype is modelled only where `addStructuralEqualityTypes` says so.
func casePayloadSort(s: in Sort, declared: in Map[String, Bool]): Bool {
  match s {
    case SBool -> true
    case SInt -> true
    case SBitVec(_) -> true
    // `==` on a datatype holding a float or a slice stays unmodelled (`equalityModelledSort`).
    case SFloat64 -> true
    case SString -> true
    case SSlice(e) -> casePayloadSort(e, declared)
    case SArray(e) -> casePayloadSort(e, declared)
    case SBuffer(e) -> casePayloadSort(e, declared)
    case SDatatype(n, args) -> {
      if not (isOptionSort(s) or isResultSort(s) or declared.containsKey(n)) {
        return false
      }
      for a in args {
        if not casePayloadSort(a, declared) {
          return false
        }
      }
      true
    }
    case _ -> false
  }
}

// Whether a type named `name` can be declared as a datatype without taking a name the preamble or the
// standard library's `Result`/`Option` hold.
func caseTypeNameFree(name: in String): Bool {
  not isBuiltinSortName(name) and name != "Result" and name != "Option" and name != "buffer"
}

// Declares a datatype in `symbols` for each union and enum of `file` whose payloads allow it.  A payload may
// be a value record: one the verifier declares as a datatype (`registerRecordDatatype`) and no code can change
// in place, or an instantiation of a generic union or value record.  A union may hold itself, with its own type
// parameters in order, when a case of it does not; the solver rejects any other cycle (a type nested through
// another, or a different instantiation of itself), so none is declared.
func registerCaseDatatypes(
  file: in SourceFile,
  distincts: in Map[String, TypeExpr],
  symbols: in List[SymbolDecl],
  fieldInfos: in Map[String, SortInfo],
): Unit {
  val declared: Map[String, Bool] = newMap()
  val candidates: List[CaseType] = newList()
  val records: List[RecordDecl] = newList()
  val recordNames: Map[String, Bool] = newMap()
  val notValue: Map[String, Bool] = newMap()
  for it in file.items {
    match caseTypeOfItem(it) {
      case Some(ct) -> if caseTypeNameFree(ct.name) and ct.cases.count > 0 { candidates.add(ct) }
      case None -> ()
    }
    match it.kind {
      case IRecord(d) -> addValueRecordCandidate(d, records, recordNames, notValue)
      case IExposedRec(d) -> addValueRecordCandidate(d, records, recordNames, notValue)
      case _ -> ()
    }
  }
  var grew = true
  while grew {
    grew = false
    for ct in candidates {
      if declared.containsKey(ct.name) {
        continue
      }
      match caseDatatypeOf(ct, distincts, declared, fieldInfos) {
        case Some(sym) -> {
          symbols.add(sym)
          declared.add(ct.name, true)
          grew = true
        }
        case None -> ()
      }
    }
    for r in records {
      if declared.containsKey(r.name) or notValue.containsKey(r.name) {
        continue
      }
      if recordPayloadsAllowed(r, distincts, declared) {
        declared.add(r.name, true)
        grew = true
      }
    }
  }
}

// Whether every field of `d` may be a payload, a generic record's sort parameters among them.  A generic record
// whose fields name it is no datatype (`recordFieldsNameRecord`).
func recordPayloadsAllowed(d: in RecordDecl, distincts: in Map[String, TypeExpr], declared: in Map[String, Bool]): Bool {
  val typeParams = genericTypeParamNames(d.generics)
  if typeParams.count > 0 and recordFieldsNameRecord(d, typeParams, distincts) {
    return false
  }
  val withParams: Map[String, Bool] = newMap()
  for k in mapKeys(declared) {
    withParams.add(k, true)
  }
  for tp in typeParams {
    withParams.add(tp, true)
  }
  for te in recordFieldTypes(d) {
    if not casePayloadSort(sortOfTypeExprIn(distincts, typeParams, te).sort, withParams) {
      return false
    }
  }
  true
}

// Adds `d` to `records` when it is a record with no `var` field; a name any declaration of which is not one is
// left in `notValue`.
func addValueRecordCandidate(
  d: in RecordDecl,
  records: in List[RecordDecl],
  names: in Map[String, Bool],
  notValue: in Map[String, Bool],
): Unit {
  if recordHasVarField(d) or not caseTypeNameFree(d.name) {
    if not notValue.containsKey(d.name) {
      notValue.add(d.name, true)
    }
    return
  }
  if not names.containsKey(d.name) {
    names.add(d.name, true)
    records.add(d)
  }
}

func caseDatatypeOf(
  ct: in CaseType,
  distincts: in Map[String, TypeExpr],
  declared: in Map[String, Bool],
  fieldInfos: in Map[String, SortInfo],
): Option[SymbolDecl] {
  val withParams: Map[String, Bool] = newMap()
  for k in mapKeys(declared) {
    withParams.add(k, true)
  }
  val sortParams: List[String] = newList()
  val sortParamSorts: List[Sort] = newList()
  for tp in ct.typeParams {
    val sp = recordSortParamName(ct.name, tp)
    sortParams.add(sp)
    val noArgs: List[Sort] = newList()
    sortParamSorts.add(SDatatype(name = sp, args = noArgs))
    withParams.add(sp, true)
  }
  // The union at its own parameters, the one way a case may name it.
  val selfSort: Sort = SDatatype(name = ct.name, args = sortParamSorts)
  val ctors: List[DatatypeCtor] = newList()
  val selectors: List[String] = newList()
  val infos: List[SortInfo] = newList()
  var baseCase = false
  var ci = 0
  while ci < ct.cases.count {
    val fields: List[DatatypeField] = newList()
    var recursive = false
    var fi = 0
    while fi < ct.fieldTypes[ci].count {
      val raw = sortOfTypeExprIn(distincts, ct.typeParams, ct.fieldTypes[ci][fi])
      val sort = substSortParams(raw.sort, ct.typeParams, sortParamSorts)
      if smtRenderSort(sort) == smtRenderSort(selfSort) {
        recursive = true
      } else if sortNamesDatatype(sort, ct.name) or not casePayloadSort(sort, withParams) {
        return None
      }
      val selector = caseSelectorName(ct.name, ct.cases[ci], ct.fieldNames[ci][fi])
      fields.add(DatatypeField(name = selector, sort = sort))
      selectors.add(selector)
      infos.add(payloadSortInfo(raw, sort, ct.typeParams))
      fi = fi + 1
    }
    if not recursive {
      baseCase = true
    }
    ctors.add(DatatypeCtor(name = caseCtorName(ct.name, ct.cases[ci]), fields = fields))
    ci = ci + 1
  }
  if not baseCase {
    return None
  }
  var si = 0
  while si < selectors.count {
    if not fieldInfos.containsKey(selectors[si]) {
      fieldInfos.add(selectors[si], infos[si])
    }
    si = si + 1
  }
  Some(value = DeclDatatype(name = ct.name, constructors = ctors, params = sortParams))
}

// The declared facts of a case payload of the type `raw` describes, at the datatype's own sort `sort`.  The element
// type of a sequence over a type parameter is unknown: an instantiation may narrow it to a range type, which an
// element write must then be checked against.
func payloadSortInfo(raw: in SortInfo, sort: in Sort, typeParams: in List[String]): SortInfo {
  var elemKnown = raw.elem.count > 0
  for tp in typeParams {
    if elemKnown and sortNamesDatatype(raw.sort, tp) {
      elemKnown = false
    }
  }
  if elemKnown {
    return raw.copy(sort = sort)
  }
  val unknownElements: List[SortInfo] = newList()
  raw.copy(sort = sort, elemRange = RBKNone, elemIntBits = 0, elem = unknownElements)
}

// ─── Case values in the proved file's scope ──────────────────────────────────
// The constructor of the case `caseName` of the declared datatype `typeName`.
func findCaseCtor(env: in VEnv, typeName: in String, caseName: in String): Option[DatatypeCtor] {
  val wanted = caseCtorName(typeName, caseName)
  for sym in env.symbols {
    match sym {
      case DeclDatatype(name, ctors, _) -> if name == typeName {
        for c in ctors {
          if c.name == wanted {
            return Some(value = c)
          }
        }
        return None
      }
      case _ -> ()
    }
  }
  None
}

// The type whose case the bare name `caseName` reads: the only one in scope with that case, when the verifier
// read every package in scope and nothing else the file reaches by that name.
func bareCaseType(env: in VEnv, caseName: in String): Option[String] {
  if not env.valueTypes.containsKey(scopeCasesKnownKey()) or env.valueTypes.containsKey(ambiguousCaseKey(caseName)) or env.callees.containsKey(caseName) or env.distincts.containsKey(globalTypeKey(caseName)) {
    return None
  }
  var found: Option[String] = None
  for sym in env.symbols {
    match sym {
      case DeclDatatype(name, ctors, _) -> {
        for c in ctors {
          if c.name == caseCtorName(name, caseName) {
            if isSome(found) {
              return None
            }
            found = Some(value = name)
          }
        }
      }
      case _ -> ()
    }
  }
  found
}

// The value of case `caseName` of `typeName` over `args`, its payload in declaration order.
func caseTerm(typeName: in String, caseName: in String, args: in List[Term]): Term {
  val noArgs: List[Sort] = newList()
  TApp(name = caseCtorName(typeName, caseName), args = args, retSort = SDatatype(name = typeName, args = noArgs))
}

// The value of case `caseName` of `typeName` over `args`, its payload in declaration order, at the sort
// `sort`.
func caseTermOfSort(typeName: in String, caseName: in String, args: in List[Term], sort: in Sort): Term {
  TApp(name = caseCtorName(typeName, caseName), args = args, retSort = sort)
}

// The construction of the case `ctor` of `typeName` from `args`, whose terms are `terms` in argument order:
// positional arguments fill the first fields, named ones the field of that name.  A generic union's type
// arguments are those the payload gives it.  `None` when the arguments do not fit the case or leave a type
// argument open.
func constructCase(
  env: in VEnv,
  typeName: in String,
  caseName: in String,
  ctor: in DatatypeCtor,
  args: in List[CallArg],
  terms: in List[Term],
): Option[Term] {
  val paired = match pairCasePayload(ctor, args, terms) { case Some(p) -> p; case None -> return None }
  val params = recordSortParams(env, typeName)
  val bound: List[Option[Sort]] = newList()
  for _p in params {
    bound.add(None)
  }
  var fi = 0
  while fi < paired.count {
    if params.count > 0 and not matchArgSortParams(ctor.fields[fi].sort, paired[fi], params, bound) {
      return None
    }
    fi = fi + 1
  }
  val typeArgs: List[Sort] = newList()
  for b in bound {
    match b {
      case Some(sort) -> typeArgs.add(sort)
      case None -> return None
    }
  }
  val sort: Sort = SDatatype(name = typeName, args = typeArgs)
  val instance = match instantiateCtor(env, sort, ctor) { case Some(c) -> c; case None -> return None }
  // A `Some(x)` or `Ok(x)` not yet given its type takes the field's.
  val typed: List[Term] = newList()
  var i = 0
  while i < paired.count {
    val term = match coerceToSort(paired[i], instance.fields[i].sort) { case Ok(t) -> t; case Err(_) -> return None }
    if smtRenderSort(sortOf(term)) != smtRenderSort(instance.fields[i].sort) {
      return None
    }
    typed.add(term)
    i = i + 1
  }
  Some(value = caseTermOfSort(typeName, caseName, typed, sort))
}

// The terms of `args` in the order of `ctor`'s fields.
func pairCasePayload(ctor: in DatatypeCtor, args: in List[CallArg], terms: in List[Term]): Option[List[Term]] {
  if args.count != ctor.fields.count or terms.count != args.count {
    return None
  }
  var positional = 0
  for a in args {
    match a {
      case CAPositional(_) -> {
        positional = positional + 1
      }
      case CANamed(_, _, _) -> ()
    }
  }
  val res: List[Term] = newList()
  var fi = 0
  while fi < ctor.fields.count {
    var found: Option[Term] = None
    var i = 0
    var seen = 0
    while i < args.count {
      match args[i] {
        case CANamed(n, _, _) -> if fi >= positional and ctor.fields[fi].name == ctor.name + "!" + n {
          found = Some(value = terms[i])
        }
        case CAPositional(_) -> {
          if seen == fi {
            found = Some(value = terms[i])
          }
          seen = seen + 1
        }
      }
      i = i + 1
    }
    match found {
      case Some(t) -> {
        res.add(t)
      }
      case None -> return None
    }
    fi = fi + 1
  }
  Some(value = res)
}

// ─── Type names and case testers ─────────────────────────────────────────────
// The name of the test that a datatype value was built by the constructor `ctor` (`(_ is ctor)`).
func caseTesterName(ctor: in String): String {
  "!is!" + ctor
}

// The key under which `valueTypes` records that the proved file may name the union or enum `name` as `path`,
// its package or import alias before it.
func qualifiedCaseTypeKey(path: in String): String {
  "!qualtype!" + path
}

// The datatype `segments` names in the proved file: a type name, or one qualified by its package or alias.
func caseTypeOfPath(env: in VEnv, segments: in List[String], count: in Int): Option[String] {
  if count == 1 {
    return if isSome(envLookup(segments[0], env)) { None } else { Some(value = segments[0]) }
  }
  var dotted = segments[0]
  var i = 1
  while i < count {
    dotted = dotted + "." + segments[i]
    i = i + 1
  }
  if not isSome(envLookup(segments[0], env)) and env.valueTypes.containsKey(qualifiedCaseTypeKey(dotted)) {
    Some(value = segments[count - 1])
  } else {
    None
  }
}

// The datatype the expression `e` names, written as a type name, bare or qualified.
func caseTypeOfExpr(env: in VEnv, e: in Expr): Option[String] {
  val segments: List[String] = newList()
  if not dottedSegments(e, segments) {
    return None
  }
  caseTypeOfPath(env, segments, segments.count)
}

func dottedSegments(e: in Expr, into: in List[String]): Bool {
  match e.kind {
    case EPath(path) -> {
      for s in path.segments {
        into.add(s)
      }
      true
    }
    case EMember(receiver, name) -> {
      if not dottedSegments(receiver, into) {
        return false
      }
      into.add(name)
      true
    }
    case _ -> false
  }
}

// The case a `match` pattern naming `head` selects in a scrutinee of the datatype `scrutSort`: `C`, `U.C` or
// `P.U.C`.  The type checker reads a name as the scrutinee type's case before anything else (docs/01 §2.12).
func patternCase(env: in VEnv, scrutSort: in Sort, head: in List[String]): Option[DatatypeCtor] {
  val typeName = match scrutSort {
    case SDatatype(n, _) -> if env.typeParams.contains(n) { return None } else { n }
    case _ -> return None
  }
  if head.count > 1 {
    match caseTypeOfPath(env, head, head.count - 1) {
      case Some(t) -> if t != typeName { return None }
      case None -> return None
    }
  }
  match findCaseCtor(env, typeName, head[head.count - 1]) {
    case Some(ctor) -> instantiateCtor(env, scrutSort, ctor)
    case None -> None
  }
}

// `ctor` with the payload sorts it has on a value of the sort `sort`: a generic union's type parameters
// replaced by that value's type arguments.
func instantiateCtor(env: in VEnv, sort: in Sort, ctor: in DatatypeCtor): Option[DatatypeCtor] {
  val fields: List[DatatypeField] = newList()
  for f in ctor.fields {
    match instantiateRecordSort(env, sort, f.sort) {
      case Some(s) -> fields.add(DatatypeField(name = f.name, sort = s))
      case None -> return None
    }
  }
  Some(value = DatatypeCtor(name = ctor.name, fields = fields))
}

// The term testing that `subject` is the case `ctor`, and the value of its `index`th payload.
func caseTest(ctor: in DatatypeCtor, subject: in Term): Term {
  TApp(name = caseTesterName(ctor.name), args = termList1(subject), retSort = SBool)
}

func casePayloadValue(ctor: in DatatypeCtor, index: in Int, subject: in Term): Term {
  TApp(name = ctor.fields[index].name, args = termList1(subject), retSort = ctor.fields[index].sort)
}

// Whether the arms up to `idx` without a guard match every value of sort `scrutSort`, at every depth of nesting: a
// case split between arms by its payload patterns (`H(Has(v))`, `H(Nothing)`) is covered by them together (#10736).
func caseArmsComplete(env: in VEnv, scrutSort: in Sort, arms: in List[MatchArm], idx: in Int): Bool {
  val sorts: List[Sort] = newList()
  sorts.add(scrutSort)
  val rows: List[List[Pattern]] = newList()
  var i = 0
  while i <= idx {
    if isNone(arms[i].guard) {
      val row: List[Pattern] = newList()
      row.add(arms[i].pattern)
      rows.add(row)
    }
    i = i + 1
  }
  patternsCover(env, sorts, rows)
}

// How a pattern of a column narrows the values it matches: every value, one case with payload patterns, or (a literal,
// a pattern the verifier does not model) a part the check cannot count towards coverage.
union CaseHead {
  case HeadAny
  case HeadCase(name: String, args: List[Pattern])
  case HeadPartial
}

// Whether the rows of patterns, one pattern per sort, together match every tuple of values of `sorts`.  A column
// splits into its cases only when a row names one, so a recursive type is not expanded beyond the patterns written.
func patternsCover(env: in VEnv, sorts: in List[Sort], rows: in List[List[Pattern]]): Bool {
  if sorts.count == 0 {
    return rows.count > 0
  }
  val sort = sorts[0]
  val heads: List[CaseHead] = newList()
  var splits = false
  for row in rows {
    val head = caseHeadOf(env, sort, row[0])
    match head {
      case HeadCase(_, _) -> {
        splits = true
      }
      case _ -> ()
    }
    heads.add(head)
  }
  val ctors = if splits { casesOfSort(env, sort) } else { None }
  match ctors {
    case None -> {
      val rest: List[List[Pattern]] = newList()
      var i = 0
      while i < rows.count {
        match heads[i] {
          case HeadAny -> rest.add(patternsAfterFirst(rows[i]))
          case _ -> ()
        }
        i = i + 1
      }
      patternsCover(env, sortsAfterFirst(sorts), rest)
    }
    case Some(cs) -> {
      for ctor in cs {
        val fieldSorts: List[Sort] = newList()
        for f in ctor.fields {
          fieldSorts.add(f.sort)
        }
        for s in sortsAfterFirst(sorts) {
          fieldSorts.add(s)
        }
        val specialised: List[List[Pattern]] = newList()
        var i = 0
        while i < rows.count {
          val row = rows[i]
          match heads[i] {
            case HeadAny -> {
              val wild: List[Pattern] = newList()
              for f in ctor.fields {
                wild.add(Pattern(kind = PWildcard, span = row[0].span))
              }
              for p in patternsAfterFirst(row) {
                wild.add(p)
              }
              specialised.add(wild)
            }
            case HeadCase(name, args) -> if name == ctor.name and args.count == ctor.fields.count {
              val expanded: List[Pattern] = newList()
              for p in args {
                expanded.add(p)
              }
              for p in patternsAfterFirst(row) {
                expanded.add(p)
              }
              specialised.add(expanded)
            }
            case HeadPartial -> ()
          }
          i = i + 1
        }
        if not patternsCover(env, fieldSorts, specialised) {
          return false
        }
      }
      true
    }
  }
}

// The cases of a value of sort `sort`, each with the payload sorts it has there: a user union or enum, or the standard
// `Option` and `Result`.  None for a sort with no cases to enumerate.
func casesOfSort(env: in VEnv, sort: in Sort): Option[List[DatatypeCtor]] {
  val cases: List[DatatypeCtor] = newList()
  if isOptionSort(sort) or isResultSort(sort) {
    val subject = freshVar(env, "subject", sort)
    val some: List[DatatypeField] = newList()
    if isOptionSort(sort) {
      some.add(DatatypeField(name = "value", sort = sortOf(mkOptionValue(subject))))
      cases.add(DatatypeCtor(name = "Some", fields = some))
      cases.add(DatatypeCtor(name = "None", fields = newList()))
    } else {
      some.add(DatatypeField(name = "value", sort = sortOf(mkResultValue(subject))))
      val err: List[DatatypeField] = newList()
      err.add(DatatypeField(name = "error", sort = sortOf(mkResultError(subject))))
      cases.add(DatatypeCtor(name = "Ok", fields = some))
      cases.add(DatatypeCtor(name = "Err", fields = err))
    }
    return Some(value = cases)
  }
  val typeName = match sort {
    case SDatatype(n, _) -> if env.typeParams.contains(n) { return None } else { n }
    case _ -> return None
  }
  if caseCount(env, typeName) == 0 {
    return None
  }
  for sym in env.symbols {
    match sym {
      case DeclDatatype(name, ctors, _) -> if name == typeName {
        for c in ctors {
          match instantiateCtor(env, sort, c) {
            case Some(i) -> cases.add(i)
            case None -> return None
          }
        }
        return Some(value = cases)
      }
      case _ -> ()
    }
  }
  None
}

func caseHeadOf(env: in VEnv, sort: in Sort, pat: in Pattern): CaseHead {
  match pat.kind {
    case PWildcard -> HeadAny
    case PParen(inner) -> caseHeadOf(env, sort, inner)
    case PBinding(name, inner) -> {
      if isNone(inner) {
        val one: List[String] = newList()
        one.add(name)
        match patternCase(env, sort, one) {
          case Some(ctor) -> return if ctor.fields.count == 0 { HeadCase(name = ctor.name, args = newList()) } else { HeadPartial }
          case None -> ()
        }
        if name == "None" and isOptionSort(sort) {
          return HeadCase(name = "None", args = newList())
        }
      }
      if not bareNameBinds(env, sort, name) {
        return HeadPartial
      }
      match inner {
        case Some(p) -> caseHeadOf(env, sort, p)
        case None -> HeadAny
      }
    }
    case PConstructor(head, args) -> match patternCase(env, sort, head.segments) {
      case Some(ctor) -> HeadCase(name = ctor.name, args = args)
      case None -> match monadPatternParts(sort, head, args, freshVar(env, "subject", sort)) {
        case Some(parts) -> HeadCase(name = parts.caseName, args = args)
        case None -> HeadPartial
      }
    }
    case _ -> HeadPartial
  }
}

func patternsAfterFirst(row: in List[Pattern]): List[Pattern] {
  val rest: List[Pattern] = newList()
  var i = 1
  while i < row.count {
    rest.add(row[i])
    i = i + 1
  }
  rest
}

func sortsAfterFirst(sorts: in List[Sort]): List[Sort] {
  val rest: List[Sort] = newList()
  var i = 1
  while i < sorts.count {
    rest.add(sorts[i])
    i = i + 1
  }
  rest
}

func caseCount(env: in VEnv, typeName: in String): Int {
  for sym in env.symbols {
    match sym {
      case DeclDatatype(name, ctors, _) -> if name == typeName {
        return if ctors.count > 0 and ctors[0].name != name { ctors.count } else { 0 }
      }
      case _ -> ()
    }
  }
  0
}

// ─── Case references in another package's contracts ──────────────────────────
// `fn` with every name in its contracts that may read a case written as a reference: a bare one `!case..C`,
// its type found later (`resolveCaseRefs`), and a qualified one `!case.U.C`.  A parameter or quantifier
// variable is left alone.
func withCaseRefs(fn: in FunctionDecl): FunctionDecl {
  val bound: List[String] = newList()
  for p in fn.params {
    bound.add(p.name)
  }
  for c in fn.contracts {
    match clauseExpr(c) {
      case Some(e) -> collectBinders(e, bound)
      case None -> ()
    }
  }
  val rewrite = { e: Expr -> caseRefOf(e, bound) }
  val clauses: List[ContractClause] = newList()
  var changed = false
  for c in fn.contracts {
    match c {
      case CCRequires(e, sp) -> {
        changed = true
        clauses.add(CCRequires(expr = CE.mapExpr(e, rewrite), span = sp))
      }
      case CCEnsures(e, sp) -> {
        changed = true
        clauses.add(CCEnsures(expr = CE.mapExpr(e, rewrite), span = sp))
      }
      case _ -> clauses.add(c)
    }
  }
  if changed {
    fn.copy(contracts = clauses)
  } else {
    fn
  }
}

func collectBinders(e: in Expr, bound: in List[String]): Unit {
  val _ = CE.anyInExpr(
    e,
    { x: Expr ->
      match x.kind {
        case EForall(bs, _, _, _) -> {
          for b in bs {
            bound.add(b.name)
          }
        }
        case EExists(bs, _, _, _) -> {
          for b in bs {
            bound.add(b.name)
          }
        }
        case _ -> ()
      }
      false
    }
  )
}

// One node of `withCaseRefs`, its children already rewritten.
func caseRefOf(e: in Expr, bound: in List[String]): Expr {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 1 and not bound.contains(path.segments[0]) {
        return e.copy(kind = EPath(path = caseRefPath("", path.segments[0], path.span)))
      }
      if path.segments.count == 2 and not bound.contains(path.segments[0]) {
        return e.copy(kind = EPath(path = caseRefPath(path.segments[0], path.segments[1], path.span)))
      }
      e
    }
    // `U.C`: the receiver was rewritten as a bare name.
    case EMember(receiver, name) -> match receiver.kind {
      case EPath(path) -> if isCaseRef(path) and path.segments[1] == "" {
        e.copy(kind = EPath(path = caseRefPath(path.segments[2], name, path.span)))
      } else {
        e
      }
      case _ -> e
    }
    case _ -> e
  }
}

/// The unions and enums a package declares, and the other names a bare case name could mean there.
record PackageCases {
  types: List[CaseType]
  otherNames: List[String]
}

func packageCases(
  items: in List[Item], more: in List[Item], functions: in List[FunctionArity], values: in List[String]
): PackageCases {
  val types: List[CaseType] = newList()
  val others: List[String] = newList()
  for it in items {
    addPackageCase(types, others, it)
  }
  for it in more {
    addPackageCase(types, others, it)
  }
  for f in functions {
    others.add(f.name)
  }
  for v in values {
    others.add(v)
  }
  PackageCases(types = types, otherNames = others)
}

func addPackageCase(types: in List[CaseType], others: in List[String], it: in Item): Unit {
  match it.kind {
    case IVal(d) -> match simpleBindingName(d.pattern) { case Some(n) -> others.add(n); case None -> () }
    case IConst(d) -> others.add(d.name)
    // A generic union has no datatype, but its case names still collide.
    case IUnion(d) -> {
      val cases: List[String] = newList()
      for c in d.cases {
        cases.add(c.name)
      }
      val noNames: List[List[String]] = newList()
      val noTypes: List[List[TypeExpr]] = newList()
      val noParams: List[String] = newList()
      types.add(CaseType(name = d.name, cases = cases, fieldNames = noNames, fieldTypes = noTypes, typeParams = noParams))
    }
    case _ -> match caseTypeOfItem(it) { case Some(ct) -> types.add(ct); case None -> () }
  }
}

// `fn`, whose contracts `withCaseRefs` rewrote in its own package `pkg`, with each reference naming a case
// of a type of that package.  A name that is no such case, or a bare name more than one could mean, is left
// unnamed, which keeps `signatureTypesKnown` from admitting it.
func resolveCaseRefs(fn: in FunctionDecl, pkg: in PackageCases): FunctionDecl {
  val clauses: List[ContractClause] = newList()
  val unbind = { e: Expr -> withArmBindings(e, pkg) }
  val rewrite = { e: Expr -> resolvedCaseRef(e, pkg) }
  for c in fn.contracts {
    match c {
      case CCRequires(e, sp) -> clauses.add(CCRequires(expr = CE.mapExpr(CE.mapExpr(e, unbind), rewrite), span = sp))
      case CCEnsures(e, sp) -> clauses.add(CCEnsures(expr = CE.mapExpr(CE.mapExpr(e, unbind), rewrite), span = sp))
      case _ -> clauses.add(c)
    }
  }
  fn.copy(contracts = clauses)
}

// `withCaseRefs` reads every bare name as a case, but in a `match` arm a name its pattern binds is that binding:
// restores those names (and `name.field` of one) in each arm.  A name that is also a case of the package stays a case.
func withArmBindings(e: in Expr, pkg: in PackageCases): Expr {
  val (scrutinee, arms) = match e.kind { case EMatch(s, a) -> (s, a); case _ -> return e }
  val result: List[MatchArm] = newList()
  for arm in arms {
    val bound: List[String] = newList()
    collectPatternBinders(arm.pattern.kind, bound)
    val names: List[String] = newList()
    for n in bound {
      var isCase = false
      for t in pkg.types {
        if t.cases.contains(n) {
          isCase = true
        }
      }
      if not isCase {
        names.add(n)
      }
    }
    if names.count == 0 {
      result.add(arm)
    } else {
      val restore = { x: Expr -> boundName(x, names) }
      val one: List[MatchArm] = newList()
      one.add(arm)
      // `CE.mapExpr` rewrites expressions, not arm bodies or guards alone, so the arm goes through it in a `match`
      // of its own: only its names are restored, and the unit scrutinee is discarded.
      val probe = e.copy(kind = EMatch(scrutinee = e.copy(kind = ELiteral(lit = LUnit)), arms = one))
      match CE.mapExpr(probe, restore).kind {
        case EMatch(_, mapped) -> result.add(mapped[0])
        case _ -> result.add(arm)
      }
    }
  }
  e.copy(kind = EMatch(scrutinee = scrutinee, arms = result))
}

// The plain reference the case reference `e` stands for when it names one of `names`.
func boundName(e: in Expr, names: in List[String]): Expr {
  val path = match e.kind { case EPath(p) -> if isCaseRef(p) { p } else { return e }; case _ -> return e }
  val typeName = path.segments[1]
  val caseName = path.segments[2]
  val segments: List[String] = newList()
  if typeName == "" and names.contains(caseName) {
    segments.add(caseName)
    return e.copy(kind = EPath(path = ModulePath(segments = segments, span = path.span)))
  }
  if names.contains(typeName) {
    segments.add(typeName)
    val receiver = e.copy(kind = EPath(path = ModulePath(segments = segments, span = path.span)))
    return e.copy(kind = EMember(receiver = receiver, memberName = caseName))
  }
  e
}

func resolvedCaseRef(e: in Expr, pkg: in PackageCases): Expr {
  val path = match e.kind { case EPath(p) -> if isCaseRef(p) { p } else { return e }; case _ -> return e }
  val typeName = path.segments[1]
  val caseName = path.segments[2]
  var found = ""
  var count = 0
  for t in pkg.types {
    if (typeName == "" or t.name == typeName) and t.cases.contains(caseName) {
      found = t.name
      count = count + 1
    }
  }
  val resolved = if count == 1 and (typeName != "" or not pkg.otherNames.contains(caseName)) {
    found
  } else {
    "!unresolved"
  }
  e.copy(kind = EPath(path = caseRefPath(resolved, caseName, path.span)))
}

// Whether every case reference in `fn`'s contracts names a type in `known`.
func caseRefsKnown(fn: in FunctionDecl, known: in List[String]): Bool {
  for c in fn.contracts {
    match clauseExpr(c) {
      case Some(e) -> {
        val unknown = CE.anyInExpr(
          e,
          { x: Expr ->
            match x.kind {
              case EPath(p) -> isCaseRef(p) and not known.contains(p.segments[1])
              case _ -> false
            }
          }
        )
        if unknown {
          return false
        }
      }
      case None -> ()
    }
  }
  true
}
