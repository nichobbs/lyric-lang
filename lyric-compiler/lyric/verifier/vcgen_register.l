//! verifier/vcgen_register.l — registering the declarations of a file (callees, overloads, datatypes).
//! Part of the Lyric.Verifier vcgen split (#8160); no behaviour of its own.
package Lyric.Verifier

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.ModeChecker
import Lyric.SelfFields as SelfFields
import Lyric.VerifierIface.{InterfaceContracts, calleeForCaller}

// Register each non-generic type alias whose right-hand side is a scalar —
// a primitive, an inline range (`alias Pct = Int range 0 ..= 100`), a
// distinct or range subtype, or another such alias — under its name, so a
// value declared with the alias has the sort, width and range of what it
// names: a quantifier over `alias S = Small` ranges over `Small` (#8214).
// An alias of `Result`, `Option` or a nullable type is registered too (#8168).
// A generic alias of `Result`, `Option` or a nullable type (`alias R[T] =
// Result[T, String]`) is registered with its parameter names, and expanded
// where `R[Int]` is used (`expandGenericAlias`, #8631).
// An alias of a record, union or other named type is left as it was: its
// name is not a distinct type's, which `S(x)` would otherwise construct.
func registerScalarAliases(file: in SourceFile, distinctMap: in Map[String, TypeExpr]): Unit {
  var changed = true
  var pass = 0
  while changed and pass < 16 {
    changed = false
    var i = 0
    while i < file.items.count {
      match file.items[i].kind {
        case ITypeAlias(ad) -> {
          val isGeneric = match ad.generics { case Some(_) -> true; case None -> false }
          if not isGeneric and not distinctMap.containsKey(ad.name) and aliasNamesScalar(distinctMap, ad.rhs) {
            distinctMap.add(ad.name, ad.rhs)
            changed = true
          } else if isGeneric and not distinctMap.containsKey(genericAliasKey(ad.name)) and genericAliasIsMonad(ad.rhs) and genericAliasParamsAreTypes(ad.generics) {
            distinctMap.add(genericAliasKey(ad.name), ad.rhs)
            distinctMap.add(genericAliasParamsKey(ad.name), genericAliasParamsCarrier(ad.generics, ad.span))
            changed = true
          }
        }
        case _ -> ()
      }
      i = i + 1
    }
    pass = pass + 1
  }
}

// Map keys under which a generic alias's right-hand side and parameter names
// are kept in the file's distinct-type map; the leading `!` cannot start a
// type name.
pub func genericAliasKey(name: in String): String {
  "!galias." + name
}

pub func genericAliasParamsKey(name: in String): String {
  "!galias.params." + name
}

// Only a `Result`, `Option` or nullable right-hand side is expanded: the
// verifier models those datatypes, and a generic alias of anything else
// stays the uninterpreted type it was.
func genericAliasIsMonad(te: in TypeExpr): Bool {
  match te.kind {
    case TGenericApp(head, targs) -> head.segments.count == 1 and
      (
        head.segments[0] == "Result" and targs.count == 2 or
          head.segments[0] == "Option" and targs.count == 1
      )
    case TNullable(_) -> true
    case _ -> false
  }
}

func genericAliasParamsAreTypes(generics: in Option[GenericParams]): Bool {
  match generics {
    case Some(gp) -> {
      for g in gp.params {
        match g {
          case GPType(_, _) -> ()
          case _ -> return false
        }
      }
      true
    }
    case None -> false
  }
}

// The parameter names ride in a tuple type of single-segment names, since the
// distinct-type map holds `TypeExpr`s.
func genericAliasParamsCarrier(generics: in Option[GenericParams], span: in Span): TypeExpr {
  val tys: List[TypeExpr] = newList()
  for n in genericTypeParamNames(generics) {
    val segs: List[String] = newList()
    segs.add(n)
    tys.add(TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = span)), span = span))
  }
  TypeExpr(kind = TTuple(types = tys), span = span)
}

func aliasNamesScalar(distinctMap: in Map[String, TypeExpr], te: in TypeExpr): Bool {
  match te.kind {
    case TRefined(_, _) -> true
    // An alias of the standard library's `Result`, `Option` or a nullable
    // type has that datatype's sort: it is resolved before the sort is
    // chosen (#8168).  A user's own `Result`/`Option` is renamed apart
    // later (`unshadowMonadSort`), so it never reaches `Lyric!Result`.
    case TGenericApp(head, targs) -> head.segments.count == 1 and
      (
        head.segments[0] == "Result" and targs.count == 2 or
          head.segments[0] == "Option" and targs.count == 1
      )
    case TNullable(_) -> true
    case TRef(path) -> {
      if path.segments.count == 1 {
        val name = path.segments[0]
        isSome(primitiveSort(name)) or distinctMap.containsKey(name)
      } else {
        false
      }
    }
    case _ -> false
  }
}

// What a distinct type stands for in a proof: its underlying type, refined
// by its range when it is a range subtype (`type Port = UInt range 1 ..=
// 65535` is `UInt range 1 ..= 65535`), so a value of it carries the bound
// and a construction must establish it (#7872).
func distinctRepresentation(dt: in DistinctTypeDecl): TypeExpr {
  match dt.rangeClause {
    case Some(rb) -> match dt.underlying.kind {
      case TRef(path) -> TypeExpr(
        kind = TRefined(underlying = path, range = rb),
        span = dt.underlying.span
      )
      case _ -> dt.underlying
    }
    case None -> dt.underlying
  }
}

// Register one field of a record or protected type's datatype under its
// selector name, with its sort info: its signed width when it is an `Int` or
// `Long` (#7871), its range when it is a range subtype (#7872).
func addDatatypeField(
  dtFields: in List[DatatypeField],
  infos: in Map[String, SortInfo],
  distinctMap: in Map[String, TypeExpr],
  selector: in String,
  ty: in TypeExpr,
): Unit {
  val info = sortOfTypeExprWith(distinctMap, ty)
  dtFields.add(DatatypeField(name = selector, sort = info.sort))
  if not infos.containsKey(selector) {
    infos.add(selector, info)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Names declared more than once (#8341).
// ─────────────────────────────────────────────────────────────────────────────
// Register the file's functions in `callees` (and their declarations in
// `decls`); return the indices of the items that are not proved.  Names are
// counted over the whole package — this file's functions and
// `siblingFunctions`, the other files' — since the build merges them and
// the type checker resolves a call among all of them (#8341).
//
// A name the package declares once is reachable by its name and as
// `P.name`.  Functions of one name and different arities — overloads,
// which the language admits — are reachable only through
// `overloadCalleeKey`, each the declaration of its arity in this file: a
// call reaches the one taking exactly its argument count
// (`resolveOverloadedCallee`), and a call whose declaration of that arity
// is in another file, or that reaches one only by filling defaults, is not
// resolved and fails closed.  Each overload this file declares is proved.
// Two declarations of one name and arity in the package are a duplicate
// the type checker rejects (T0001), which reaches the verifier only when
// nothing type checked the program first (the language server): which one a
// call reaches is not known, so this file's are neither reachable nor
// proved, and each is reported.
func registerFileFunctions(
  file: in SourceFile,
  siblingFunctions: in List[FunctionArity],
  packagePrefix: in String,
  callees: in Map[String, FunctionDecl],
  decls: in List[FunctionDecl],
  diags: in List[Diagnostic],
): List[Int] {
  val unproved: List[Int] = newList()
  // How many functions the package declares of each name, and of each name
  // and arity.
  val byName: Map[String, Int] = newMap()
  val byArity: Map[String, Int] = newMap()
  for item in file.items {
    match item.kind {
      case IFunc(fn) -> {
        bumpCount(byName, fn.name)
        bumpCount(byArity, overloadCalleeKey(fn.name, fn.params.count))
      }
      case _ -> ()
    }
  }
  for sf in siblingFunctions {
    bumpCount(byName, sf.name)
    bumpCount(byArity, overloadCalleeKey(sf.name, sf.paramCount))
  }
  // Any declaration of the file stands for the siblings' in the callee table,
  // whose parameters are not known, only their count.
  var anyDecl: Option[FunctionDecl] = None
  for item in file.items {
    match item.kind {
      case IFunc(fn) -> match anyDecl { case None -> { anyDecl = Some(value = fn) }; case Some(_) -> () }
      case _ -> ()
    }
  }
  match anyDecl {
    case Some(stand) -> {
      for sf in siblingFunctions {
        if countOf(byName, sf.name) > 1 {
          addCalleeIfAbsent(callees, siblingOverloadKey(sf.name, sf.paramCount), stand)
          addCalleeIfAbsent(callees, siblingOverloadKey(packagePrefix + sf.name, sf.paramCount), stand)
        }
      }
    }
    case None -> ()
  }
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        decls.add(fn)
        val arityKey = overloadCalleeKey(fn.name, fn.params.count)
        if countOf(byName, fn.name) > 1 {
          addCalleeIfAbsent(callees, overloadedMarkerKey(fn.name), fn)
          addCalleeIfAbsent(callees, overloadedMarkerKey(packagePrefix + fn.name), fn)
        }
        if countOf(byArity, arityKey) > 1 {
          addCalleeIfAbsent(callees, siblingOverloadKey(fn.name, fn.params.count), fn)
          addCalleeIfAbsent(callees, siblingOverloadKey(packagePrefix + fn.name, fn.params.count), fn)
          unproved.add(i)
          diags.add(
            untranslatableDiag(
              "'" + fn.name + "' is declared more than once in its package with " + toString(fn.params.count) +
                " parameter(s) (T0001); no declaration of it is proved, and no call reaching one is translated",
              fn.span
            )
          )
        } else if countOf(byName, fn.name) > 1 {
          addCalleeIfAbsent(callees, arityKey, fn)
          addCalleeIfAbsent(callees, overloadCalleeKey(packagePrefix + fn.name, fn.params.count), fn)
          addOverloadDecl(callees, fn.name, fn)
          addOverloadDecl(callees, packagePrefix + fn.name, fn)
        } else {
          addCalleeIfAbsent(callees, fn.name, fn)
          addCalleeIfAbsent(callees, packagePrefix + fn.name, fn)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  unproved
}

func addCalleeIfAbsent(callees: in Map[String, FunctionDecl], key: in String, fn: in FunctionDecl): Unit {
  if not callees.containsKey(key) {
    callees.add(key, fn)
  }
}

func bumpCount(m: in Map[String, Int], key: in String): Unit {
  val n = countOf(m, key)
  if m.containsKey(key) {
    val _ = m.remove(key)
  }
  m.add(key, n + 1)
}

func countOf(m: in Map[String, Int], key: in String): Int {
  match mapGet(m, key) {
    case Some(n) -> n
    case None -> 0
  }
}

// The callee-table key of the overload of `name` taking `arity` arguments.
// `/` never occurs in a name.
func overloadCalleeKey(name: in String, arity: in Int): String {
  name + "/" + toString(arity)
}

// The callee-table key of the method `method` declared in the body of record
// `record`, which a `recv.method(...)` call reaches before any dot-named
// function (#8356).
func recordMethodCalleeKey(record: in String, method: in String): String {
  "!method/" + record + "::" + method
}

// The callee-table key present when `name` names functions of more than
// one declaration (#8341).
func overloadedMarkerKey(name: in String): String {
  "!overloaded/" + name
}

/// Whether `name` names more than one function of its package (this file's or another's), which a
/// call by that name alone cannot pick (`resolveOverloadedCallee`).
pub func calleeIsOverloaded(env: in VEnv, name: in String): Bool {
  env.callees.containsKey(overloadedMarkerKey(name))
}

// The callee-table key of the `index`th overload of `name` this file declares.
func overloadDeclKey(name: in String, index: in Int): String {
  "~overload/" + name + "/" + toString(index)
}

// The callee-table key present when the package declares a function of
// `name` taking `arity` parameters that the verifier cannot read as a
// candidate: another file's, or one of a duplicate (#8341).
func siblingOverloadKey(name: in String, arity: in Int): String {
  "~sibling/" + name + "/" + toString(arity)
}

func addOverloadDecl(callees: in Map[String, FunctionDecl], name: in String, fn: in FunctionDecl): Unit {
  var k = 0
  while callees.containsKey(overloadDeclKey(name, k)) {
    k = k + 1
  }
  callees.add(overloadDeclKey(name, k), fn)
}

// The function a call of the overloaded `name` with `args` reaches: the one
// declaration of this file that the call fits (`callDefaultsFilled`: each
// parameter it leaves out has a default, each named argument names one).
// The type checker binds a call to one of the declarations it fits by the
// rule of D210 (a call supplying every parameter first, then the fewest
// defaults filled), but only after the argument types have ruled some out,
// which the verifier cannot see: a call that fits several, or that fits one
// but may fit a declaration the verifier cannot read (another file's, a
// duplicate's, of a parameter count the call fits), is not resolved.
func resolveOverloadedCallee(env: in VEnv, name: in String, args: in List[CallArg]): Option[FunctionDecl] {
  var found: Option[FunctionDecl] = None
  var fits = 0
  var k = 0
  while env.callees.containsKey(overloadDeclKey(name, k)) {
    match mapGet(env.callees, overloadDeclKey(name, k)) {
      case Some(decl) -> {
        val names: List[String] = newList()
        val defaults: List[Bool] = newList()
        for p in decl.params {
          names.add(p.name)
          defaults.add(isSome(p.dflt))
        }
        if callDefaultsFilled(names, defaults, 0, args) >= 0 {
          fits = fits + 1
          found = Some(value = decl)
        }
      }
      case None -> ()
    }
    k = k + 1
  }
  var n = args.count
  while n <= args.count + 64 {
    if env.callees.containsKey(siblingOverloadKey(name, n)) {
      return None
    }
    n = n + 1
  }
  if fits == 1 {
    found
  } else {
    None
  }
}

// The function of this file a call of `name` with `args` reaches: the one
// declaration of that name, or the overload taking that many arguments.
func fileCallee(env: in VEnv, name: in String, args: in List[CallArg]): Option[FunctionDecl] {
  match mapGet(env.callees, name) {
    case Some(decl) -> Some(value = decl)
    case None -> if calleeIsOverloaded(env, name) { resolveOverloadedCallee(env, name, args) } else { None }
  }
}

// Register a protected type's member under `key`; two members of one key
// (one protected type's functions or entries of one name) are reachable by
// neither.  No call reaches a member through this table (a call to one
// fails closed), so the ambiguity needs no report.
func addMemberCallee(callees: in Map[String, FunctionDecl], key: in String, fn: in FunctionDecl): Unit {
  val marker = overloadedMarkerKey(key)
  if callees.containsKey(marker) {
    return ()
  }
  if callees.containsKey(key) {
    val _ = callees.remove(key)
    callees.add(marker, fn)
  } else {
    callees.add(key, fn)
  }
}

// A type name the file declares twice, at its second declaration.
record DuplicateType {
  name: String
  span: Span
}

func duplicateTypeDeclaration(file: in SourceFile): Option[DuplicateType] {
  val seen: Map[String, Bool] = newMap()
  for item in file.items {
    val declared = match item.kind {
      case ITypeAlias(d) -> d.name
      case IDistinctType(d) -> d.name
      case IRecord(d) -> d.name
      case IExposedRec(d) -> d.name
      case IUnion(d) -> d.name
      case IEnum(d) -> d.name
      case IOpaque(d) -> d.name
      case IProtected(d) -> d.name
      case IInterface(d) -> d.name
      case _ -> ""
    }
    if declared.length > 0 {
      if seen.containsKey(declared) {
        return Some(value = DuplicateType(name = declared, span = item.span))
      }
      seen.add(declared, true)
    }
  }
  None
}

// A field of a generic record (#8340): its sort read with the record's type
// parameters in scope, each then named by the datatype's sort parameter for
// it (`sortParamSorts`, in `typeParams` order).  A field whose type is not
// generic is registered as `addDatatypeField` registers it.
func addGenericDatatypeField(
  dtFields: in List[DatatypeField],
  infos: in Map[String, SortInfo],
  distinctMap: in Map[String, TypeExpr],
  selector: in String,
  ty: in TypeExpr,
  typeParams: in List[String],
  sortParamSorts: in List[Sort],
): Unit {
  if typeParams.count == 0 {
    addDatatypeField(dtFields, infos, distinctMap, selector, ty)
    return ()
  }
  val raw = sortOfTypeExprIn(distinctMap, typeParams, ty)
  val info = SortInfo(
    sort = substSortParams(raw.sort, typeParams, sortParamSorts),
    range = raw.range,
    intBits = raw.intBits
  )
  dtFields.add(DatatypeField(name = selector, sort = info.sort))
  if not infos.containsKey(selector) {
    infos.add(selector, info)
  }
}

// The key under which `fieldInfos` records the declared result sort of the
// method `method` of the record `record`, in terms of the record's sort
// parameters (#8356).  `!` keeps it apart from every field selector.
func recordMethodResultKey(record: in String, method: in String): String {
  record + "." + method + "!result"
}

// Record the result sort of each method of `rd` that declares one, read with
// the record's type parameters in scope and named by the datatype's sort
// parameters as a field's is, so a call on a value of the record sort
// `Box[Int]` instantiates it there (`instantiateRecordSort`).  A method with
// type parameters of its own, one whose result names `Self`, and a name
// declared twice with different result sorts are left out: such a call keeps
// the sort of an unmodelled value.
func addRecordMethodResults(
  rd: in RecordDecl,
  typeParams: in List[String],
  sortParamSorts: in List[Sort],
  infos: in Map[String, SortInfo],
  distinctMap: in Map[String, TypeExpr],
): Unit {
  for m in rd.members {
    match m {
      case RMFunc(fn) -> {
        val key = recordMethodResultKey(rd.name, fn.name)
        val own = genericTypeParamNames(fn.generics)
        var info = SortInfo(sort = SUninterp(name = "call"), range = RBKNone)
        match fn.ret {
          case Some(te) -> {
            if own.count == 0 and not typeNamesSelf(te) {
              val raw = sortOfTypeExprIn(distinctMap, typeParams, te)
              info = SortInfo(
                sort = substSortParams(raw.sort, typeParams, sortParamSorts),
                range = raw.range,
                intBits = raw.intBits
              )
            }
          }
          case None -> ()
        }
        if infos.containsKey(key) {
          match mapGet(infos, key) {
            case Some(prev) -> {
              if smtRenderSort(prev.sort) != smtRenderSort(info.sort) {
                infos.add(key, SortInfo(sort = SUninterp(name = "call"), range = RBKNone))
              }
            }
            case None -> ()
          }
        } else {
          infos.add(key, info)
        }
      }
      case _ -> ()
    }
  }
}

// Whether the type expression `te` mentions `Self`, or is of a kind the
// result sorts above do not read.
func typeNamesSelf(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TError -> true
    case TRef(path) -> path.segments.count == 1 and path.segments[0] == "Self"
    case TGenericApp(head, targs) -> {
      if head.segments.count == 1 and head.segments[0] == "Self" {
        return true
      }
      for ta in targs {
        match ta {
          case TAType(inner) -> {
            if typeNamesSelf(inner) {
              return true
            }
          }
          case _ -> ()
        }
      }
      false
    }
    case TArray(_, element) -> typeNamesSelf(element)
    case TSlice(element) -> typeNamesSelf(element)
    case TTuple(types) -> {
      for t in types {
        if typeNamesSelf(t) {
          return true
        }
      }
      false
    }
    case TNullable(inner) -> typeNamesSelf(inner)
    case TParen(inner) -> typeNamesSelf(inner)
    case _ -> false
  }
}

// Whether a field of the generic record `rd` has a sort that names `rd`.
func recordFieldsNameRecord(rd: in RecordDecl, typeParams: in List[String], distinctMap: in Map[String, TypeExpr]): Bool {
  for m in rd.members {
    match m {
      case RMField(fld) -> {
        if sortNamesDatatype(sortOfTypeExprIn(distinctMap, typeParams, fld.ty).sort, rd.name) {
          return true
        }
      }
      case _ -> ()
    }
  }
  false
}

func sortNamesDatatype(s: in Sort, name: in String): Bool {
  match s {
    case SDatatype(n, args) -> {
      if n == name {
        return true
      }
      for a in args {
        if sortNamesDatatype(a, name) {
          return true
        }
      }
      false
    }
    case SSlice(e) -> sortNamesDatatype(e, name)
    case SArray(e) -> sortNamesDatatype(e, name)
    case SBuffer(e) -> sortNamesDatatype(e, name)
    case _ -> false
  }
}

// The names of the type parameters of `generics` (not its value
// parameters).
func genericTypeParamNames(generics: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match generics {
    case Some(gp) -> {
      for g in gp.params {
        match g {
          case GPType(n, _) -> names.add(n)
          case _ -> ()
        }
      }
    }
    case None -> ()
  }
  names
}

// The contracts and `@pure` bodies of the public functions of the packages
// `file` imports, so a call to one (`Std.String.isEmpty(s)`) is that function
// applied to its arguments, with its facts, rather than a value of a sort the
// verifier does not know (#7532).  `Std.Core` is left to the monad models.
// The callee-table key marking a function name with a `requires:` clause.
func preconditionMarkerKey(name: in String): String {
  "!requires/" + name
}

/// Whether a call of `name` that reaches no callee would drop a precondition
/// goal: a function of that name declares a `requires:` (#10383).
pub func dropsPrecondition(env: in VEnv, name: in String): Bool {
  env.callees.containsKey(preconditionMarkerKey(name))
}

// The declaration a marker key holds: only the key is read.
pub func preconditionMarkerDecl(sp: in Span): FunctionDecl {
  FunctionDecl(
    docComments = newList(),
    annotations = newList(),
    visibility = None,
    isAsync = false,
    name = "!requires",
    generics = None,
    params = newList(),
    ret = None,
    whereClause = None,
    contracts = newList(),
    body = None,
    span = sp
  )
}

// The V0033 message of a call `dropsPrecondition` refuses.
pub func droppedPreconditionReason(name: in String): String {
  "a call to '" + name +
    "', which declares a `requires:` the verifier cannot apply here (another package or file, a parameter or result type, mode or overload it does not model), so the precondition would be skipped"
}

// Marks `names` (functions with a `requires:`) under every spelling a call
// of them may use: bare, qualified by `pkgName` or the import's alias, and
// the name a selector renames it to.
func markPreconditions(
  callees: in Map[String, FunctionDecl],
  names: in List[String],
  pkgName: in String,
  imp: in Option[ImportDecl],
  marker: in FunctionDecl,
): Unit {
  for n in names {
    addCalleeIfAbsent(callees, preconditionMarkerKey(n), marker)
    addCalleeIfAbsent(callees, preconditionMarkerKey(pkgName + "." + n), marker)
    match imp {
      case Some(i) -> {
        match i.asAlias {
          case Some(a) -> addCalleeIfAbsent(callees, preconditionMarkerKey(a + "." + n), marker)
          case None -> ()
        }
        val items: List[ImportItem] = match i.selector {
          case Some(ISSingle(item)) -> {
            val one: List[ImportItem] = newList()
            one.add(item)
            one
          }
          case Some(ISGroup(group)) -> group
          case None -> newList()
        }
        for item in items {
          if item.name == n {
            match item.asAlias {
              case Some(a) -> addCalleeIfAbsent(callees, preconditionMarkerKey(a), marker)
              case None -> ()
            }
          }
        }
      }
      case None -> ()
    }
  }
}

// Whether `fn` shares its name with another function of `decls` while one of
// them has a `requires:`: which a call reaches is the checker's to say, so
// none is applied and the call fails closed.
func ambiguousWithPre(decls: in ScopeDecls, name: in String): Bool {
  if not decls.withPre.contains(name) {
    return false
  }
  var n = 0
  for f in decls.functions {
    if f.name == name {
      n = n + 1
    }
  }
  n > 1
}

// A function is reachable by its package-qualified name, by its alias-
// qualified name when the import is renamed, and by its bare name when
// nothing else in scope, own or imported, has that name.  A function over
// `buffer[T]` is left out where `buffer` names another type in the proved
// file's scope (`bufferBuiltin` false): its signature would be read as that
// type's (#8753).
func registerImportedFunctions(
  file: in SourceFile,
  imports: in ImportScope,
  siblings: in ScopeDecls,
  packagePrefix: in String,
  marker: in FunctionDecl,
  bufferBuiltin: in Bool,
  callerProofRequired: in Bool,
  importedTypes: in List[ImportedRecord],
  callees: in Map[String, FunctionDecl],
): Unit {
  val bare: Map[String, Int] = newMap()
  for item in file.items {
    match item.kind {
      case IFunc(fn) -> bumpCount(bare, fn.name)
      case _ -> ()
    }
  }
  for sf in siblings.functions {
    bumpCount(bare, sf.name)
  }
  // The package's other files: their contracts apply as an import's do.
  val own: List[FunctionDecl] = newList()
  for fn in siblings.callees {
    own.add(fn)
  }
  for fn in siblings.privateCallees {
    own.add(fn)
  }
  val ownTypes = immutableTypesOf(file.items, siblings.typeItems)
  val ownCases = packageCases(file.items, siblings.typeItems, siblings.functions, siblings.values)
  for fn0 in own {
    val fn = resolveCaseRefs(fn0, ownCases)
    if ambiguousWithPre(siblings, fn.name) or (not bufferBuiltin and signatureNamesBuffer(fn)) or not signatureTypesKnown(fn, ownTypes) {
      continue
    }
    addCalleeIfAbsent(callees, packagePrefix + fn.name, fn)
    if countOf(bare, fn.name) == 1 {
      addCalleeIfAbsent(callees, fn.name, fn)
    }
  }
  val ownPackage = if packagePrefix.length > 0 { packagePrefix.substring(0, packagePrefix.length - 1) } else { "" }
  markPreconditions(callees, siblings.withPre, ownPackage, None, marker)
  val imported: List[ImportedFunctions] = newList()
  for imp in file.imports {
    if imp.isExtern {
      continue
    }
    val pkgName = joinPathSegments(imp.path.segments)
    for rp in imports.packages {
      if rp.name == pkgName {
        // Every function of an imported package counts towards a bare
        // name's ambiguity, an ineligible one or one of `Std.Core` as well:
        // a bare call may be meant for it.
        for sf in rp.decls.functions {
          bumpCount(bare, sf.name)
        }
        markPreconditions(callees, rp.decls.withPre, pkgName, Some(value = imp), marker)
        if pkgName != "Std.Core" {
          val cases = packageCases(rp.decls.typeItems, newList(), rp.decls.functions, rp.decls.values)
          val fns: List[FunctionDecl] = newList()
          for fn in rp.decls.callees {
            fns.add(resolveCaseRefs(fn, cases))
          }
          imported.add(ImportedFunctions(pkg = pkgName, importAlias = imp.asAlias, arities = rp.decls.functions, fns = fns))
        }
      }
    }
  }
  collectInterfaceFunctions(file, imports, callerProofRequired, bare, marker, callees, imported)
  registerPackageFunctions(imported, bufferBuiltin, bare, marker, importedTypes, callees)
}

/// The functions of one imported package as a caller may apply them, and every function it declares.
record ImportedFunctions {
  pkg: String
  importAlias: Option[String]
  arities: List[FunctionArity]
  fns: List[FunctionDecl]
}

// Registers each imported package's functions under the names a call may reach them by.  A name a package
// declares more than once is reached by its argument count (`resolveOverloadedCallee`), and a call the
// verifier cannot tell apart fails closed (#10383).
func registerPackageFunctions(
  imported: in List[ImportedFunctions],
  bufferBuiltin: in Bool,
  bare: in Map[String, Int],
  marker: in FunctionDecl,
  importedTypes: in List[ImportedRecord],
  callees: in Map[String, FunctionDecl],
): Unit {
  for ip in imported {
    val declared: Map[String, Int] = newMap()
    for sf in ip.arities {
      bumpCount(declared, sf.name)
    }
    val applied: Map[String, Int] = newMap()
    val known = modelledNames(importedTypes, ip.pkg)
    for fn in ip.fns {
      if (not bufferBuiltin and signatureNamesBuffer(fn)) or not signatureTypesKnown(fn, known) {
        continue
      }
      val overloaded = countOf(declared, fn.name) > 1
      if overloaded {
        bumpCount(applied, overloadCalleeKey(fn.name, fn.params.count))
      }
      for key in calleeSpellings(ip.pkg, ip.importAlias, fn.name, countOf(bare, fn.name) == countOf(declared, fn.name)) {
        if overloaded {
          addOverloadDecl(callees, key, fn)
        } else {
          addCalleeIfAbsent(callees, key, fn)
        }
      }
    }
    // An overload the verifier cannot read blocks the calls it might take (`resolveOverloadedCallee`).
    for sf in ip.arities {
      if countOf(declared, sf.name) > 1 {
        for key in calleeSpellings(ip.pkg, ip.importAlias, sf.name, countOf(bare, sf.name) == countOf(declared, sf.name)) {
          addCalleeIfAbsent(callees, overloadedMarkerKey(key), marker)
          val arity = overloadCalleeKey(sf.name, sf.paramCount)
          var unread = 0
          for other in ip.arities {
            if other.name == sf.name and other.paramCount == sf.paramCount {
              unread = unread + 1
            }
          }
          if countOf(applied, arity) < unread {
            addCalleeIfAbsent(callees, siblingOverloadKey(key, sf.paramCount), marker)
          }
        }
      }
    }
  }
}

// Adds the functions of the imported packages known by their interface only, with the postcondition withheld
// where the caller may not assume it (`postconditionAssumed`).  A package read from source is not read twice.
func collectInterfaceFunctions(
  file: in SourceFile,
  imports: in ImportScope,
  callerProofRequired: in Bool,
  bare: in Map[String, Int],
  marker: in FunctionDecl,
  callees: in Map[String, FunctionDecl],
  imported: in List[ImportedFunctions],
): Unit {
  for imp in file.imports {
    if imp.isExtern {
      continue
    }
    val pkgName = joinPathSegments(imp.path.segments)
    if importResolved(imports, pkgName) {
      continue
    }
    for ip in imports.interfaces {
      if ip.name == pkgName and pkgName != "Std.Core" {
        val arities: List[FunctionArity] = newList()
        for sf in ip.functions {
          bumpCount(bare, sf.name)
          arities.add(FunctionArity(name = sf.name, paramCount = sf.paramCount))
        }
        markPreconditions(callees, ip.withPre, ip.name, Some(value = imp), marker)
        val cases = packageCases(ip.records, newList(), arities, newList())
        val fns: List[FunctionDecl] = newList()
        for fn in ip.callees {
          val own = calleeForCaller(fn, not callerProofRequired or ip.trusted.contains(fn.name))
          fns.add(resolveCaseRefs(own, cases))
        }
        imported.add(ImportedFunctions(pkg = ip.name, importAlias = imp.asAlias, arities = arities, fns = fns))
      }
    }
  }
}

// The names a call may reach the function `name` of the package `pkg` by.
func calleeSpellings(pkg: in String, alias: in Option[String], name: in String, bare: in Bool): List[String] {
  val keys: List[String] = newList()
  keys.add(pkg + "." + name)
  match alias {
    case Some(a) -> keys.add(a + "." + name)
    case None -> ()
  }
  if bare {
    keys.add(name)
  }
  keys
}

// `fn`'s parameters or result mention a `buffer[...]` type.
func signatureNamesBuffer(fn: in FunctionDecl): Bool {
  for p in fn.params {
    if typeExprNamesBuffer(p.ty) {
      return true
    }
  }
  match fn.ret {
    case Some(rt) -> typeExprNamesBuffer(rt)
    case None -> false
  }
}

func typeExprNamesBuffer(te: in TypeExpr): Bool {
  match te.kind {
    case TSlice(elt) -> typeExprNamesBuffer(elt)
    case TArray(_, elt) -> typeExprNamesBuffer(elt)
    case TGenericApp(head, args) -> {
      if head.segments.count == 1 and head.segments[0] == "buffer" {
        return true
      }
      for a in args {
        match a {
          case TAType(t) -> if typeExprNamesBuffer(t) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case _ -> false
  }
}

// The names of the types `items` and `more` declare.
func declaredTypesOf(items: in List[Item], more: in List[Item]): List[String] {
  val names: List[String] = newList()
  for it in items {
    addDeclaredType(names, it)
  }
  for it in more {
    addDeclaredType(names, it)
  }
  names
}

func addDeclaredType(names: in List[String], it: in Item): Unit {
  match it.kind {
    case IRecord(d) -> names.add(d.name)
    case IExposedRec(d) -> names.add(d.name)
    case IOpaque(d) -> names.add(d.name)
    case IUnion(d) -> names.add(d.name)
    case IEnum(d) -> names.add(d.name)
    case IDistinctType(d) -> names.add(d.name)
    case _ -> ()
  }
}

// Whether every named type `fn`'s signature writes is a primitive, `Unit`, one of its type parameters or one of
// `known`: a name that could mean another declaration in the caller's scope is not applied (#10383).
func signatureTypesKnown(fn: in FunctionDecl, known: in List[String]): Bool {
  // A case named in the contract must be one of a type the proof reads as that declaration (#10583).
  if not caseRefsKnown(fn, known) {
    return false
  }
  val tparams = typeParamNames(fn)
  for p in fn.params {
    if not typeExprKnown(p.ty, tparams, known) {
      return false
    }
  }
  match fn.ret {
    case Some(rt) -> typeExprKnown(rt, tparams, known)
    case None -> true
  }
}

func typeExprKnown(te: in TypeExpr, tparams: in List[String], known: in List[String]): Bool {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count != 1 {
        return false
      }
      val n = path.segments[0]
      primitiveTypeName(te) or n == "Unit" or tparams.contains(n) or known.contains(n)
    }
    case TSlice(elt) -> typeExprKnown(elt, tparams, known)
    case TArray(_, elt) -> typeExprKnown(elt, tparams, known)
    case TGenericApp(head, args) -> {
      if head.segments.count != 1 or (head.segments[0] != "buffer" and not known.contains(head.segments[0])) {
        return false
      }
      for a in args {
        match a {
          case TAType(t) -> if not typeExprKnown(t, tparams, known) { return false }
          case TAValue(_) -> ()
        }
      }
      true
    }
    case TUnit -> true
    case _ -> false
  }
}

/// An imported package's record, union or enum the proof models as the type its name denotes.
record ImportedRecord {
  pkg: String
  name: String
  item: Item
}

func modelledNames(records: in List[ImportedRecord], pkg: in String): List[String] {
  val names: List[String] = newList()
  for r in records {
    if r.pkg == pkg {
      names.add(r.name)
    }
  }
  names
}

// The records of the packages `file` and its package import that the proof may model
// (#10383): `pub`, fields of primitive types, their own type parameters or other such
// records of the same package with literal or no defaults, under a name no other package in
// scope and no declaration of the proved package uses.  A record may have methods, each one
// the proof can apply by its contract; an invariant over its own fields is kept, and a record
// with another one, or with a method the proof cannot apply, stays unmodelled, so no call of a
// method loses its precondition.  None when a package in scope was not read, since it could
// declare any name.
func importedRecords(file: in SourceFile, pscope: in PackageScope, callerProofRequired: in Bool): List[ImportedRecord] {
  val none: List[ImportedRecord] = newList()
  if not pscope.known {
    return none
  }
  val wanted: List[String] = newList()
  wanted.add("Std.Core")
  val externNames: List[String] = newList()
  for imp in file.imports {
    if imp.isExtern {
      externNames.add(externImportName(imp))
    } else {
      wanted.add(joinPathSegments(imp.path.segments))
    }
  }
  for name in pscope.siblings.imports {
    wanted.add(name)
  }
  val packages: List[ResolvedPackage] = newList()
  val interfaces: List[InterfaceContracts] = newList()
  val seen: List[String] = newList()
  for name in wanted {
    if seen.contains(name) {
      continue
    }
    seen.add(name)
    var found = false
    for rp in pscope.imports.packages {
      if rp.name == name {
        packages.add(rp)
        found = true
      }
    }
    for ip in pscope.imports.interfaces {
      if ip.name == name {
        if ip.reexportsOthers {
          return none
        }
        interfaces.add(ip)
        found = true
      }
    }
    // The prelude is not always read; a proof without it declares nothing of it.
    if not found and name != "Std.Core" {
      return none
    }
  }
  val noItems: List[Item] = newList()
  val taken = declaredTypesOf(file.items, pscope.siblings.typeItems)
  for n in pscope.typeNames {
    taken.add(n)
  }
  for n in externNames {
    taken.add(n)
  }
  // A declaration of the proved package takes its name from an import whatever kind it is.
  for it in file.items {
    match it.kind {
      case ITypeAlias(d) -> taken.add(d.name)
      case IInterface(d) -> taken.add(d.name)
      case IProtected(d) -> taken.add(d.name)
      case _ -> ()
    }
  }
  val counts: Map[String, Int] = newMap()
  for rp in packages {
    for n in declaredTypesOf(rp.decls.typeItems, noItems) {
      bumpCount(counts, n)
    }
  }
  for ip in interfaces {
    for n in ip.typeNames {
      bumpCount(counts, n)
    }
  }
  val result: List[ImportedRecord] = newList()
  // An interface's records are source declarations too: the same admission applies, and a method's
  // postcondition is withheld as a function's is (`postconditionAssumed`).
  for ip in interfaces {
    val items: List[Item] = newList()
    for it in ip.records {
      items.add(if callerProofRequired { withoutEnsures(it, ip.untrustedMethods) } else { it })
    }
    admitRecords(ip.name, items, taken, counts, result)
  }
  for rp in packages {
    admitRecords(rp.name, rp.decls.typeItems, taken, counts, result)
  }
  result
}

// Adds to `result` the records, unions and enums of `pkg` among `items` the proof may model, each admitted
// after the types its fields, payloads and methods name.
func admitRecords(
  pkg: in String,
  items: in List[Item],
  taken: in List[String],
  counts: in Map[String, Int],
  result: in List[ImportedRecord],
): Unit {
  val admitted: List[String] = newList()
  var grew = true
  while grew {
    grew = false
    for it in items {
      match importedTypeName(it) {
        case Some(name) -> if not admitted.contains(name) and not taken.contains(name) and countOf(counts, name) == 1 and name != "Result" and name != "Option" and name != "buffer" {
          match modelledType(it, admitted) {
            case Some(modelled) -> {
              admitted.add(name)
              result.add(ImportedRecord(pkg = pkg, name = name, item = modelled))
              grew = true
            }
            case None -> ()
          }
        }
        case None -> ()
      }
    }
  }
}

// The name of a `pub` record, exposed record, union or enum without value parameters a proof may model.
func importedTypeName(it: in Item): Option[String] {
  match importedRecordDecl(it) {
    case Some(decl) -> return Some(value = decl.name)
    case None -> ()
  }
  match it.visibility {
    case Some(VisPub(_)) -> ()
    case _ -> return None
  }
  match it.kind {
    case IUnion(d) -> if match d.generics { case Some(gp) -> gp.params.count == genericTypeParamNames(d.generics).count; case None -> true } {
      Some(value = d.name)
    } else {
      None
    }
    case IEnum(d) -> Some(value = d.name)
    case _ -> None
  }
}

// The item the proof models for `it` given the types `admitted` of its package.
func modelledType(it: in Item, admitted: in List[String]): Option[Item] {
  match it.kind {
    case IEnum(_) -> Some(value = it)
    case IUnion(d) -> {
      val known: List[String] = newList()
      for a in admitted {
        known.add(a)
      }
      known.add(d.name)
      val typeParams = genericTypeParamNames(d.generics)
      for c in d.cases {
        for f in c.fields {
          val te = match f { case UFNamed(_, t, _) -> t; case UFPos(t, _) -> t }
          if not typeExprKnown(te, typeParams, known) {
            return None
          }
        }
      }
      Some(value = it)
    }
    case _ -> match importedRecordDecl(it) { case Some(decl) -> modelledImport(it, decl, admitted); case None -> None }
  }
}

// `it` with the `ensures:` clauses of the methods `untrusted` names (`Record.method`) dropped.
func withoutEnsures(it: in Item, untrusted: in List[String]): Item {
  val decl = match it.kind { case IRecord(d) -> d; case _ -> return it }
  val members: List[RecordMember] = newList()
  for m in decl.members {
    match m {
      case RMFunc(fn) -> if untrusted.contains(decl.name + "." + fn.name) {
        val kept: List[ContractClause] = newList()
        for c in fn.contracts {
          match c {
            case CCEnsures(_, _) -> ()
            case _ -> kept.add(c)
          }
        }
        members.add(RMFunc(fn = fn.copy(contracts = kept)))
      } else {
        members.add(m)
      }
      case _ -> members.add(m)
    }
  }
  it.copy(kind = IRecord(decl.copy(members = members)))
}

func externImportName(imp: in ImportDecl): String {
  match imp.asAlias {
    case Some(a) -> a
    case None -> imp.path.segments[imp.path.segments.count - 1]
  }
}

// The declaration of a `pub` record or exposed record without value parameters.
func importedRecordDecl(it: in Item): Option[RecordDecl] {
  match it.visibility {
    case Some(VisPub(_)) -> ()
    case _ -> return None
  }
  val decl = match it.kind { case IRecord(d) -> d; case IExposedRec(d) -> d; case _ -> return None }
  match decl.generics {
    case Some(gp) -> {
      for g in gp.params {
        match g {
          case GPType(_, _) -> ()
          case GPValue(_, _, _) -> return None
        }
      }
      Some(value = decl)
    }
    case None -> Some(value = decl)
  }
}

// Whether `e` reads nothing but literals and `fields`, bare or through `self`.
func overFieldsOnly(e: in Expr, fields: in Map[String, Bool]): Bool {
  match e.kind {
    case ELiteral(_) -> true
    case EPath(path) -> path.segments.count == 1 and fields.containsKey(path.segments[0])
    case EMember(receiver, name) -> match receiver.kind {
      case ESelf -> fields.containsKey(name)
      case _ -> overFieldsOnly(receiver, fields)
    }
    case EParen(inner) -> overFieldsOnly(inner, fields)
    case EPrefix(_, operand) -> overFieldsOnly(operand, fields)
    case EBinop(_, lhs, rhs) -> overFieldsOnly(lhs, fields) and overFieldsOnly(rhs, fields)
    case _ -> false
  }
}

// The record item the proof models for `decl`, its method bodies dropped, or `None` when a field or a method
// keeps it unmodelled.  `records` are the other records of its package already modelled.
func modelledImport(it: in Item, decl: in RecordDecl, records: in List[String]): Option[Item] {
  val tparams = genericTypeParamNames(decl.generics)
  val known: List[String] = newList()
  for r in records {
    known.add(r)
  }
  known.add(decl.name)
  val members: List[RecordMember] = newList()
  val fieldNames = SelfFields.recordFieldNames(decl.members)
  for m in decl.members {
    match m {
      case RMField(f) -> {
        // A `var` field may change at any call that reaches the record, which the proof does not track.
        if f.isMutable {
          return None
        }
        // Checked against `records`, not `known`: a field of the record's own type has no value.
        if not typeExprKnown(f.ty, tparams, records) {
          return None
        }
        match f.dflt {
          case Some(e) -> match e.kind { case ELiteral(_) -> (); case _ -> return None }
          case None -> ()
        }
        members.add(m)
      }
      case RMFunc(fn) -> match modelledMethod(fn, known, tparams) {
        case Some(method) -> members.add(RMFunc(fn = method))
        case None -> return None
      }
      // Only over the record's own fields: a name from its package could bind to something else here.
      case RMInvariant(inv) -> {
        if not overFieldsOnly(inv.expr, fieldNames) {
          return None
        }
        members.add(m)
      }
    }
  }
  Some(value = it.copy(kind = IRecord(decl.copy(members = members))))
}

// A method of an imported record as its caller sees it: a contract the proof can apply, or none, and no body.
func modelledMethod(fn: in FunctionDecl, known: in List[String], recordParams: in List[String]): Option[FunctionDecl] {
  val seen = if fn.contracts.count == 0 {
    withLiteralDefaults(fn)
  } else {
    match importedCallee(fn) {
      case Some(applied) -> applied
      case None -> return None
    }
  }
  val named: List[String] = newList()
  for n in known {
    named.add(n)
  }
  for p in recordParams {
    named.add(p)
  }
  if not signatureTypesKnown(seen, named) {
    return None
  }
  Some(value = seen.copy(body = None))
}

// `declaredTypesOf` without the records and opaque types that have a `var` field, or hold such a type: the proof
// does not track a change to one across a call, so a callee over one is not applied (#10383).
func immutableTypesOf(items: in List[Item], more: in List[Item]): List[String] {
  val all: List[Item] = newList()
  for it in items {
    all.add(it)
  }
  for it in more {
    all.add(it)
  }
  val mutable: List[String] = newList()
  var grew = true
  while grew {
    grew = false
    for it in all {
      val (name, changes) = match it.kind {
        case IRecord(d) -> (d.name, recordChanges(d.members, mutable))
        case IExposedRec(d) -> (d.name, recordChanges(d.members, mutable))
        case IOpaque(d) -> (d.name, opaqueChanges(d.members, mutable))
        case _ -> ("", false)
      }
      if changes and not mutable.contains(name) {
        mutable.add(name)
        grew = true
      }
    }
  }
  val result: List[String] = newList()
  for n in declaredTypesOf(items, more) {
    if not mutable.contains(n) {
      result.add(n)
    }
  }
  result
}

func recordChanges(members: in List[RecordMember], mutable: in List[String]): Bool {
  for m in members {
    match m {
      case RMField(f) -> if f.isMutable or namesAny(f.ty, mutable) { return true }
      case _ -> ()
    }
  }
  false
}

func opaqueChanges(members: in List[OpaqueMember], mutable: in List[String]): Bool {
  for m in members {
    match m {
      case OMField(f) -> if f.isMutable or namesAny(f.ty, mutable) { return true }
      case _ -> ()
    }
  }
  false
}

func namesAny(te: in TypeExpr, names: in List[String]): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and names.contains(path.segments[0])
    case TSlice(elt) -> namesAny(elt, names)
    case TArray(_, elt) -> namesAny(elt, names)
    case TGenericApp(head, args) -> {
      if head.segments.count == 1 and names.contains(head.segments[0]) {
        return true
      }
      for a in args {
        match a {
          case TAType(t) -> if namesAny(t, names) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case _ -> false
  }
}
