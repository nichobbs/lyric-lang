//! derives.l — Lyric.Derives
//!
//! AST-to-AST synthesiser for `@derive(Equals)`, `@derive(Hash)`,
//! `@derive(Show)`, and `@generate(Json)` on records and distinct types.
//! Mirrors the F# synthesis in `bootstrap/src/Lyric.Parser/JsonDerive.fs`
//! and inline derive emission in `bootstrap/src/Lyric.Emitter/Emitter.fs`.
//!
//! The synthesiser appends `IFunc` items to the file's items list for each
//! annotated type.  Both MSIL and JVM bridges call this pass after the
//! contract elaborator and before codegen.
//!
//! Scope (docs/41 §9 Band 5 — #857):
//!
//!   Records / exposed records:
//!   - @derive(Equals)  → `TypeName.equals(self, other): Bool`
//!   - @derive(Hash)    → `TypeName.hash(self): Int`
//!   - @derive(Show)    → `TypeName.show(self): String`
//!   - @generate(Json)  → `TypeName.toJson(self): String`
//!                        `TypeName.fromJson(json: String): Result[TypeName, String]`
//!                        (`toJson`/`fromJson` inject an `import Std.Json` into
//!                        the file if it isn't already present — see
//!                        `deriveFileWithImports`'s `usedJson` tracking)
//!
//!   Distinct types (via `derives` list on DistinctTypeDecl):
//!   - derives Equals   → `TypeName.equals(self, other): Bool`
//!   - derives Hash     → `TypeName.hash(self): Int`
//!   - derives Show     → `TypeName.show(self): String`
//!
//!   Unions:
//!   - @derive(Equals)  → `TypeName.equals(self, other): Bool`
//!   - @derive(Hash)    → `TypeName.hash(self): Int`
//!   - @derive(Show)    → `TypeName.show(self): String`
//!   - @derive(Ord)     → `TypeName.compare(self, other): Int`
//!
//!   Enums:
//!   - @derive(Equals)  → `TypeName.equals(self, other): Bool`
//!   - @derive(Hash)    → `TypeName.hash(self): Int`
//!   - @derive(Show)    → `TypeName.show(self): String`
//!   - @derive(Ord)     → `TypeName.compare(self, other): Int`
//!
//!   @derive(Ord) on records/distinct types:
//!   - @derive(Ord)     → `TypeName.compare(self, other): Int`
//!
//! Public surface:
//!
//!   pub func deriveFile(file: in SourceFile): SourceFile
//!   pub func deriveFileWithImports(file: in SourceFile, importedItems: in List[Item]): SourceFile
//!
package Lyric.Derives

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Expand

// ─────────────────────────────────────────────────────────────────────────────
// §1. Annotation predicates.
// ─────────────────────────────────────────────────────────────────────────────
// The name an annotation argument spells: a bare `Name` or an identifier literal.
func annotationArgName(arg: in AnnotationArg): Option[String] {
  match arg {
    case ABare(nm, _) -> Some(value = nm)
    case ALiteral(AVIdent(nm, _), _) -> Some(value = nm)
    case _ -> None
  }
}

// Returns the single bare-name arg of `@outer(Name)` if present; None otherwise.
func annotationArg1(ann: in Annotation, outer: in String): Option[String] {
  if ann.name.segments.count == 1 and ann.name.segments[0] == outer and ann.args.count > 0 {
    return annotationArgName(ann.args[0])
  }
  None
}

// Every bare-name arg of `@derive(A, B)` counts, not only the first.
func hasDeriveMarker(anns: in List[Annotation], marker: in String): Bool {
  for ann in anns {
    if ann.name.segments.count == 1 and ann.name.segments[0] == "derive" {
      for arg in ann.args {
        if annotationArgName(arg) == Some(value = marker) {
          return true
        }
      }
    }
  }
  false
}

func hasGenerateMarker(anns: in List[Annotation], marker: in String): Bool {
  var i = 0
  while i < anns.count {
    match annotationArg1(anns[i], "generate") {
      case Some(nm) -> {
        if nm == marker {
          return true
        }
      }
      case None -> ()
    }
    i = i + 1
  }
  false
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. AST builder helpers.
// ─────────────────────────────────────────────────────────────────────────────
func sp(): Span {
  syntheticSpan()
}

func pathExpr(name: in String): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  mkExpr(EPath(path = ModulePath(segments = segs, span = sp())), sp())
}

func memberOf(recv: in Expr, memberName: in String): Expr {
  mkExpr(EMember(receiver = recv, memberName = memberName), sp())
}

func call1(fn: in String, arg: in Expr): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = arg))
  mkExpr(ECall(fn = pathExpr(fn), args = args), sp())
}

// `recv.methodName(a1, a2)` — used to chain `String.replace` calls when
// JSON-escaping String field values inside synthesised `toJson` bodies.
func methodCall2(recv: in Expr, methodName: in String, a1: in Expr, a2: in Expr): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = a1))
  args.add(CAPositional(expr = a2))
  val callee = mkExpr(EMember(receiver = recv, memberName = methodName), sp())
  mkExpr(ECall(fn = callee, args = args), sp())
}

func binop(op: in BinOp, lhs: in Expr, rhs: in Expr): Expr {
  mkExpr(EBinop(op = op, lhs = lhs, rhs = rhs), sp())
}

func notExpr(e: in Expr): Expr {
  mkExpr(EPrefix(op = PreNot, operand = e), sp())
}

// `recv.methodName()` — zero-arg UFCS call.
func methodCall0(recv: in Expr, methodName: in String): Expr {
  val args: List[CallArg] = newList()
  val callee = mkExpr(EMember(receiver = recv, memberName = methodName), sp())
  mkExpr(ECall(fn = callee, args = args), sp())
}

// `recv.methodName(a1)` — one-arg UFCS call.
func methodCall1(recv: in Expr, methodName: in String, a1: in Expr): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = a1))
  val callee = mkExpr(EMember(receiver = recv, memberName = methodName), sp())
  mkExpr(ECall(fn = callee, args = args), sp())
}

// `recv[idx]`
func indexExpr(recv: in Expr, idx: in Expr): Expr {
  val indices: List[Expr] = newList()
  indices.add(idx)
  mkExpr(EIndex(receiver = recv, indices = indices), sp())
}

// `Std.Json.<fn>` as a qualified path expression.
func jsonPath(fn: in String): Expr {
  val segs: List[String] = newList()
  segs.add("Std")
  segs.add("Json")
  segs.add(fn)
  mkExpr(EPath(path = ModulePath(segments = segs, span = sp())), sp())
}

func jsonCall1(fn: in String, a1: in Expr): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = a1))
  mkExpr(ECall(fn = jsonPath(fn), args = args), sp())
}

func jsonCall2(fn: in String, a1: in Expr, a2: in Expr): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = a1))
  args.add(CAPositional(expr = a2))
  mkExpr(ECall(fn = jsonPath(fn), args = args), sp())
}

func strLit(s: in String): Expr {
  mkExpr(ELiteral(lit = LString(text = s)), sp())
}

func longLitOf(n: in Long): Expr {
  mkExpr(ELiteral(lit = LInt(value = n, suffix = NoIntSuffix, raw = "")), sp())
}

func stmtLocal(name: in String, ty: in Option[TypeExpr], initExpr: in Expr): Statement {
  mkStmt(SLocal(binding = LBVar(name = name, ty = ty, init = Some(initExpr))), sp())
}

// Immutable `val name[: ty] = initExpr` — used where the binding is never
// reassigned (e.g. a decoded `fromJson` field), unlike `stmtLocal`'s `var`.
func stmtVal(name: in String, ty: in Option[TypeExpr], initExpr: in Expr): Statement {
  mkStmt(SLocal(binding = LBVal(pat = bindingPat(name), ty = ty, init = initExpr)), sp())
}

func stmtAssign(target: in Expr, value: in Expr): Statement {
  mkStmt(SAssign(target = target, op = AssEq, value = value), sp())
}

func stmtReturn(value: in Expr): Statement {
  mkStmt(SReturn(value = Some(value)), sp())
}

// A bare expression statement (e.g. a `match` used only for its `return`
// side effects in each arm).
func stmtExprOnly(e: in Expr): Statement {
  mkStmt(SExpr(expr = e), sp())
}

// `for name in iter { body }`.
func stmtForEach(name: in String, iter: in Expr, body: in Block): Statement {
  mkStmt(SFor(label = None, pat = bindingPat(name), iter = iter, body = body), sp())
}

func typeRef(name: in String): TypeExpr {
  val segs: List[String] = newList()
  segs.add(name)
  mkType(TRef(path = ModulePath(segments = segs, span = sp())), sp())
}

func sliceTypeRef(elem: in TypeExpr): TypeExpr {
  mkType(TSlice(element = elem), sp())
}

func oneList(p: in Pattern): List[Pattern] {
  val ps: List[Pattern] = newList()
  ps.add(p)
  ps
}

// A `Block` whose single statement list is exactly `stmts` (no implicit
// trailing return) — used for loop bodies and `if`-statement thens.
func blockOf(stmts: in List[Statement]): Block {
  Block(statements = stmts, span = sp())
}

// A `Block` usable in expression position (`EBlock`): `stmts` run in order,
// then `trailing` — a bare expression statement, NOT a `return` — supplies
// the block's value. Unlike `blockStmtsReturn`, this must be used only where
// the block is a sub-expression (e.g. spliced into a larger `+` chain);
// `return`ing there would exit the whole synthesised function early instead
// of yielding a value to the enclosing expression.
func blockValue(stmts: in List[Statement], trailing: in Expr): Block {
  stmts.add(stmtExprOnly(trailing))
  Block(statements = stmts, span = sp())
}

func blockValueExpr(stmts: in List[Statement], trailing: in Expr): Expr {
  mkExpr(EBlock(block = blockValue(stmts, trailing)), sp())
}

func blockReturn(expr: in Expr): Block {
  val stmts: List[Statement] = newList()
  stmts.add(stmtReturn(expr))
  Block(statements = stmts, span = sp())
}

func blockStmtsReturn(stmts: in List[Statement], trailing: in Expr): Block {
  stmts.add(stmtReturn(trailing))
  Block(statements = stmts, span = sp())
}

func emptyList[A](): List[A] {
  newList()
}

func makeParam(nm: in String, ty: in TypeExpr): Param {
  val noAnns: List[Annotation] = newList()
  // modeExplicit = false: synthesised params have no explicit mode keyword in
  // source — `in` is the default sugar, not an authored annotation.
  Param(mode = PMIn, modeExplicit = false, name = nm, ty = ty, dflt = None, annotations = noAnns, span = sp())
}

func makeFuncDecl(
  nm: in String, params: in List[Param], retTy: in TypeExpr, body: in Block, vis: in Option[Visibility]
): FunctionDecl {
  FunctionDecl(
    docComments = newList(),
    annotations = newList(),
    visibility = vis,
    isAsync = false,
    name = nm,
    generics = None,
    params = params,
    ret = Some(retTy),
    whereClause = None,
    contracts = newList(),
    body = Some(FBBlock(block = body)),
    span = sp()
  )
}

// `T` or `T[A, B]`: the type a helper derived for `typeName` takes, at the type's own parameters.
func derivedSelfType(typeName: in String, generics: in GenericParams): TypeExpr {
  val args: List[TypeArg] = newList()
  for p in generics.params {
    match p {
      case GPType(n, _) -> args.add(TAType(ty = typeRef(n)))
      case GPValue(n, _, _) -> args.add(TAValue(expr = pathExpr(n)))
    }
  }
  val segs: List[String] = newList()
  segs.add(typeName)
  TypeExpr(kind = TGenericApp(head = ModulePath(segments = segs, span = sp()), args = args), span = sp())
}

// `te` written at the type's parameters when it names the bare generic type.
func generifiedType(te: in TypeExpr, typeName: in String, generics: in GenericParams): TypeExpr {
  match te.kind {
    case TRef(path) -> if path.segments.count == 1 and path.segments[0] == typeName {
      derivedSelfType(typeName, generics)
    } else {
      te
    }
    case _ -> te
  }
}

// `where A: Compare, B: Compare` over the type parameters.
func compareBounds(generics: in GenericParams): WhereClause {
  val bounds: List[WhereBound] = newList()
  for p in generics.params {
    match p {
      case GPType(n, _) -> {
        val segs: List[String] = newList()
        segs.add("Compare")
        val constraints: List[ConstraintRef] = newList()
        constraints.add(ConstraintRef(head = ModulePath(segments = segs, span = sp()), args = newList(), span = sp()))
        bounds.add(WhereBound(name = n, constraints = constraints, span = sp()))
      }
      case GPValue(_, _, _) -> ()
    }
  }
  WhereClause(bounds = bounds, span = sp())
}

// A derived helper of a generic type is itself generic over the type's parameters (#10447); without them `self: Box` names
// no instance and the body's field reads have no type.
func generified(item: in Item, typeName: in String, generics: in Option[GenericParams], ordered: in Bool): Item {
  val g = match generics { case Some(g) -> g; case None -> return item }
  match item.kind {
    case IFunc(fd) -> {
      val params: List[Param] = newList()
      for p in fd.params {
        params.add(p.copy(ty = generifiedType(p.ty, typeName, g)))
      }
      val ret = match fd.ret { case Some(t) -> Some(value = generifiedType(t, typeName, g)); case None -> None }
      // `Ord`'s field-by-field `<` and `>` need each type parameter ordered.
      val bounds = if ordered { Some(value = compareBounds(g)) } else { fd.whereClause }
      val decl = fd.copy(generics = Some(value = g), params = params, ret = ret, whereClause = bounds)
      item.copy(kind = IFunc(decl = decl))
    }
    case _ -> item
  }
}

// Adds `item`, a helper synthesised for `typeName`, as `typeName.member`
// generic over the type's own parameters.
func addGenerified(
  synths: in List[Item],
  existingItems: in List[Item],
  item: in Item,
  typeName: in String,
  generics: in Option[GenericParams],
  ordered: in Bool,
  member: in String,
): Unit {
  addIfNew(synths, existingItems, generified(item, typeName, generics, ordered), typeName + "." + member)
}

func funcItem(fd: in FunctionDecl, vis: in Option[Visibility]): Item {
  Item(docComments = newList(), annotations = newList(), visibility = vis, kind = IFunc(decl = fd), span = sp())
}

// String concatenation at the AST level.
func strCat(lhs: in Expr, rhs: in Expr): Expr {
  binop(BAdd, lhs, rhs)
}

// ─────────────────────────────────────────────────────────────────────────────
// §2b. Pattern and match/if builder helpers.
// ─────────────────────────────────────────────────────────────────────────────
func wildcardPat(): Pattern {
  mkPat(PWildcard, sp())
}

func bindingPat(name: in String): Pattern {
  mkPat(PBinding(name = name, inner = None), sp())
}

// `PConstructor` with a single-segment head — matches `CaseName(args)`.
func ctorPat(caseName: in String, args: in List[Pattern]): Pattern {
  val segs: List[String] = newList()
  segs.add(caseName)
  mkPat(PConstructor(head = ModulePath(segments = segs, span = sp()), args = args), sp())
}

// n wildcard patterns — used for "don't care" union case fields in Ord arms.
func wildcardPats(n: in Int): List[Pattern] {
  val pats: List[Pattern] = newList()
  var i = 0
  while i < n {
    pats.add(wildcardPat())
    i = i + 1
  }
  pats
}

func mkArm(pat: in Pattern, bodyExpr: in Expr): MatchArm {
  MatchArm(pattern = pat, guard = None, body = EOBExpr(expr = bodyExpr), span = sp())
}

func mkArmBlock(pat: in Pattern, bodyBlock: in Block): MatchArm {
  MatchArm(pattern = pat, guard = None, body = EOBBlock(block = bodyBlock), span = sp())
}

func mkMatchExpr(scrutinee: in Expr, arms: in List[MatchArm]): Expr {
  mkExpr(EMatch(scrutinee = scrutinee, arms = arms), sp())
}

func boolLit(b: in Bool): Expr {
  mkExpr(ELiteral(lit = LBool(value = b)), sp())
}

// `if cond { thenBlock }` as a Statement — early-return pattern.
func stmtIf(cond: in Expr, thenBlock: in Block): Statement {
  mkStmt(
    SExpr(
      expr = mkExpr(
        EIf(cond = cond, thenBranch = EOBBlock(block = thenBlock), elseBranch = None, thenForm = false),
        sp()
      )
    ),
    sp()
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §2c. Union case binding helpers.
// ─────────────────────────────────────────────────────────────────────────────
// Generate binding names for a union case's fields, prefixed with `prefix`.
// Named fields use `prefix + fieldName`; positional fields use `prefix + "_f" + index`.
func caseBindingNames(c: in UnionCase, prefix: in String): List[String] {
  val names: List[String] = newList()
  var i = 0
  while i < c.fields.count {
    match c.fields[i] {
      case UFNamed(name, _, _) -> names.add(prefix + name)
      case UFPos(_, _) -> names.add(prefix + "_f" + toString(i))
    }
    i = i + 1
  }
  names
}

// Convert a list of binding names into `PBinding` patterns.
func caseBindingPats(names: in List[String]): List[Pattern] {
  val pats: List[Pattern] = newList()
  var i = 0
  while i < names.count {
    pats.add(bindingPat(names[i]))
    i = i + 1
  }
  pats
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Record field helpers.
// ─────────────────────────────────────────────────────────────────────────────
func collectFields(decl: in RecordDecl): List[FieldDecl] {
  val fields: List[FieldDecl] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case RMField(fd) -> {
        fields.add(fd)
      }
      case _ -> ()
    }
    i = i + 1
  }
  fields
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. @derive(Equals) synthesis.
// ─────────────────────────────────────────────────────────────────────────────
// Build `self.f == other.f and ...` for each field; `true` for empty records.
func equalsExprForFields(fields: in List[FieldDecl]): Expr {
  if fields.count == 0 {
    return mkExpr(ELiteral(lit = LBool(value = true)), sp())
  }
  var cmp = fieldEqExpr(fields[0])
  var i = 1
  while i < fields.count {
    cmp = binop(BAnd, cmp, fieldEqExpr(fields[i]))
    i = i + 1
  }
  cmp
}

// `self.f == other.f`; a `Float`/`Double` field is also equal when both are
// `NaN`, as structural equality is (D172).
func fieldEqExpr(fd: in FieldDecl): Expr = valueEqExpr(memberOf(pathExpr("self"), fd.name), memberOf(pathExpr("other"), fd.name), fd.ty)

func unionFieldTypeExpr(f: in UnionField): TypeExpr {
  match f {
    case UFNamed(_, ty, _) -> ty
    case UFPos(ty, _) -> ty
  }
}

func valueEqExpr(a: in Expr, b: in Expr, ty: in TypeExpr): Expr {
  if isFloatTypeExpr(ty) {
    val bothNan = binop(BAnd, binop(BNeq, a, a), binop(BNeq, b, b))
    mkExpr(EParen(inner = binop(BOr, binop(BEq, a, b), mkExpr(EParen(inner = bothNan), sp()))), sp())
  } else {
    binop(BEq, a, b)
  }
}

func isFloat32TypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(p) -> p.segments.count == 1 and p.segments[0] == "Float"
    case TParen(inner) -> isFloat32TypeExpr(inner)
    case _ -> false
  }
}

func isFloatTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(p) -> p.segments.count == 1 and (p.segments[0] == "Float" or p.segments[0] == "Double")
    case TParen(inner) -> isFloatTypeExpr(inner)
    case _ -> false
  }
}

// `TypeName.equals(self: in TypeName, other: in TypeName): Bool`
func synthesizeEqualsRecord(typeName: in String, decl: in RecordDecl, vis: in Option[Visibility]): Item {
  val fields = collectFields(decl)
  val body = blockReturn(equalsExprForFields(fields))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".equals", params, typeRef("Bool"), body, vis), vis)
}

// `TypeName.equals(self, other): Bool` for distinct types via the `value`
// field directly.  The lowered MDistinctType has a single `value: Inner`
// field (added in `lowerMDistinctType`); the body bypasses projection methods
// — `toInt`/`toString` are not synthesised on the lowered CLR class, and the
// F# emitter's own `equals` synthesis uses the same field-direct pattern
// (`ldfld value`).
func synthesizeEqualsDistinct(typeName: in String, vis: in Option[Visibility]): Item {
  val cmp = binop(BEq, memberOf(pathExpr("self"), "value"), memberOf(pathExpr("other"), "value"))
  val body = blockReturn(cmp)
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".equals", params, typeRef("Bool"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. @derive(Hash) synthesis.
// ─────────────────────────────────────────────────────────────────────────────
// `h * 31 + hc`, wrapping: a hash is modular arithmetic, so the checked `*` and `+` of a debug build (D163) would
// panic on it.
func mixHash(hc: in Expr): Expr {
  methodCall1(methodCall1(pathExpr("h"), "wrappingMul", longLitOf(31i64)), "wrappingAdd", hc)
}

// FNV-style: `var h: Int = 17; h = h.wrappingMul(31).wrappingAdd(hashCode(self.f)); ...`
func hashBodyForFields(fields: in List[FieldDecl]): Block {
  val stmts: List[Statement] = newList()
  stmts.add(stmtLocal("h", Some(typeRef("Int")), longLitOf(17i64)))
  var i = 0
  while i < fields.count {
    val fieldVal = memberOf(pathExpr("self"), fields[i].name)
    // `-0.0 + 0.0` is `0.0`, so a field holding either zero hashes alike, as
    // `equals` holds them equal (D172).
    val hashed = if isFloatTypeExpr(fields[i].ty) {
      val sfx = if isFloat32TypeExpr(fields[i].ty) { F32 } else { F64 }
      binop(BAdd, fieldVal, mkExpr(ELiteral(lit = LFloat(value = 0.0, suffix = sfx, raw = "")), sp()))
    } else {
      fieldVal
    }
    val hc = call1("hashCode", hashed)
    stmts.add(stmtAssign(pathExpr("h"), mixHash(hc)))
    i = i + 1
  }
  blockStmtsReturn(stmts, pathExpr("h"))
}

// `TypeName.hash(self: in TypeName): Int`
func synthesizeHashRecord(typeName: in String, decl: in RecordDecl, vis: in Option[Visibility]): Item {
  val fields = collectFields(decl)
  val body = hashBodyForFields(fields)
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".hash", params, typeRef("Int"), body, vis), vis)
}

// `TypeName.hash(self: in TypeName): Int` for distinct types.
// Same `value`-field-direct strategy as `synthesizeEqualsDistinct` (see note there).
func synthesizeHashDistinct(typeName: in String, vis: in Option[Visibility]): Item {
  val body = blockReturn(call1("hashCode", memberOf(pathExpr("self"), "value")))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".hash", params, typeRef("Int"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. @derive(Show) synthesis.
// ─────────────────────────────────────────────────────────────────────────────
// `"TypeName { f1 = " + toString(self.f1) + ", f2 = " + ... + " }"`
func showExprForFields(typeName: in String, fields: in List[FieldDecl]): Expr {
  if fields.count == 0 {
    return strLit(typeName + " {}")
  }
  var acc = strCat(
    strLit(typeName + " { " + fields[0].name + " = "),
    call1("toString", memberOf(pathExpr("self"), fields[0].name))
  )
  var i = 1
  while i < fields.count {
    acc = strCat(acc, strLit(", " + fields[i].name + " = "))
    acc = strCat(acc, call1("toString", memberOf(pathExpr("self"), fields[i].name)))
    i = i + 1
  }
  strCat(acc, strLit(" }"))
}

// `TypeName.show(self: in TypeName): String`
func synthesizeShowRecord(typeName: in String, decl: in RecordDecl, vis: in Option[Visibility]): Item {
  val fields = collectFields(decl)
  val body = blockReturn(showExprForFields(typeName, fields))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".show", params, typeRef("String"), body, vis), vis)
}

// `TypeName.show(self: in TypeName): String` for distinct types.
// Same `value`-field-direct strategy as the equals/hash synthesisers above.
func synthesizeShowDistinct(typeName: in String, vis: in Option[Visibility]): Item {
  val body = blockReturn(
    strCat(
      strCat(strLit(typeName + "("), call1("toString", memberOf(pathExpr("self"), "value"))),
      strLit(")")
    )
  )
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".show", params, typeRef("String"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. @generate(Json) synthesis.
// ─────────────────────────────────────────────────────────────────────────────
// Render a field value as a JSON string fragment.
// String fields get JSON-escaped (`\`, `"`, `\n`, `\r`, `\t` rewritten
// to their `\\`-prefixed escape sequences) and wrapped in double quotes
// so the resulting `toJson` output is valid JSON for the common escape
// classes.  The remaining C0 control characters (` `-``
// minus `\n`/`\r`/`\t`) are NOT yet escaped — that final-coverage
// follow-up needs the synthesiser to call a `__lyricJsonEscape`
// helper or `Std.Json.encodeString` so it can emit a `\uXXXX`
// sequence per remaining control byte.  Strings that happen to
// contain those bytes today produce technically-invalid JSON but
// the common chat/HTTP-message corpus avoids them.
// Primitive types use `toString`. A `slice[T]` field renders as a JSON
// array, element-by-element, recursing into this same function per element
// (#5xxx — the previous version fell through to `toString` for ANY
// non-`String` type, including `slice[T]`, producing the BCL's
// `System.Collections.Generic.List\`1[...]` debug dump instead of a JSON
// array; e.g. `GET /api/prompts`'s `slice[Prompt]` field). A bare
// non-primitive `TRef` is assumed to be another `@generate(Json)` record and
// dispatches to its own synthesised `.toJson()` rather than `toString`
// (which would likewise dump the CLR type name).
func jsonTypeNameOf(ty: in TypeExpr): String {
  match ty.kind {
    case TRef(path) -> {
      if path.segments.count > 0 {
        path.segments[path.segments.count - 1]
      } else {
        ""
      }
    }
    case _ -> ""
  }
}

func isJsonScalarPrimitiveName(name: in String): Bool {
  name == "Int" or name == "Long" or name == "Bool" or name == "Double" or name == "Float" or name == "Byte" or
    name == "Char"
}

// Wraps a `String`-typed expression in JSON-escaped double quotes:
// `"\"" + strExpr.replace(...) + "\""`.
func quoteJsonStringExpr(strExpr: in Expr): Expr {
  // strExpr
  //   .replace("\\", "\\\\")   // must be first so the \\ introduced
  //   .replace("\"", "\\\"")   //   by the next step isn't doubled
  //   .replace("\n", "\\n")
  //   .replace("\r", "\\r")
  //   .replace("\t", "\\t")
  val esc1 = methodCall2(strExpr, "replace", strLit("\\"), strLit("\\\\"))
  val esc2 = methodCall2(esc1, "replace", strLit("\""), strLit("\\\""))
  val esc3 = methodCall2(esc2, "replace", strLit("\n"), strLit("\\n"))
  val esc4 = methodCall2(esc3, "replace", strLit("\r"), strLit("\\r"))
  val esc5 = methodCall2(esc4, "replace", strLit("\t"), strLit("\\t"))
  strCat(strCat(strLit("\""), esc5), strLit("\""))
}

func jsonFieldExpr(fieldExpr: in Expr, ty: in TypeExpr): Expr {
  match ty.kind {
    case TSlice(elem) -> jsonArraySerializeExpr(fieldExpr, elem)
    case _ -> {
      val typeName = jsonTypeNameOf(ty)
      if typeName == "String" {
        quoteJsonStringExpr(fieldExpr)
      } else if typeName == "Char" {
        // Char isn't a native JSON type; encode as a one-character JSON
        // string, matching `fromJson`'s `getString(...)[0]` decode.
        quoteJsonStringExpr(call1("toString", fieldExpr))
      } else if isJsonScalarPrimitiveName(typeName) or typeName == "" {
        call1("toString", fieldExpr)
      } else {
        // Non-primitive named type: assume a record carrying its own
        // @generate(Json)-synthesised toJson.
        methodCall0(fieldExpr, "toJson")
      }
    }
  }
}

// `"[" + item0Json + "," + item1Json + ... + "]"`, built as a loop over
// `fieldExpr` rather than unrolled per-element (the slice length is only
// known at runtime). Spliced into the larger toJson expression as a
// block-expression (`EBlock`) rather than a `return`-terminated block —
// see `blockValue`'s doc comment.
func jsonArraySerializeExpr(fieldExpr: in Expr, elemTy: in TypeExpr): Expr {
  val stmts: List[Statement] = newList()
  stmts.add(stmtLocal("__json_acc", Some(typeRef("String")), strLit("[")))
  stmts.add(stmtLocal("__json_first", Some(typeRef("Bool")), boolLit(true)))
  val loopStmts: List[Statement] = newList()
  loopStmts.add(
    stmtIf(
      notExpr(pathExpr("__json_first")),
      blockOf(oneStmtList(stmtAssign(pathExpr("__json_acc"), strCat(pathExpr("__json_acc"), strLit(",")))))
    )
  )
  loopStmts.add(stmtAssign(pathExpr("__json_first"), boolLit(false)))
  loopStmts.add(
    stmtAssign(pathExpr("__json_acc"), strCat(pathExpr("__json_acc"), jsonFieldExpr(pathExpr("__json_it"), elemTy)))
  )
  stmts.add(stmtForEach("__json_it", fieldExpr, blockOf(loopStmts)))
  blockValueExpr(stmts, strCat(pathExpr("__json_acc"), strLit("]")))
}

func oneStmtList(s: in Statement): List[Statement] {
  val ss: List[Statement] = newList()
  ss.add(s)
  ss
}

// `"{\"f1\":<val1>,\"f2\":<val2>,...}"`
func toJsonExprForFields(fields: in List[FieldDecl]): Expr {
  if fields.count == 0 {
    return strLit("{}")
  }
  var acc = strCat(
    strLit("{\"" + fields[0].name + "\":"),
    jsonFieldExpr(memberOf(pathExpr("self"), fields[0].name), fields[0].ty)
  )
  var i = 1
  while i < fields.count {
    acc = strCat(acc, strLit(",\"" + fields[i].name + "\":"))
    acc = strCat(acc, jsonFieldExpr(memberOf(pathExpr("self"), fields[i].name), fields[i].ty))
    i = i + 1
  }
  strCat(acc, strLit("}"))
}

// `TypeName.toJson(self: in TypeName): String`
func synthesizeToJsonRecord(typeName: in String, decl: in RecordDecl, vis: in Option[Visibility]): Item {
  val fields = collectFields(decl)
  val body = blockReturn(toJsonExprForFields(fields))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".toJson", params, typeRef("String"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §7c. @generate(Json) fromJson synthesis.
// ─────────────────────────────────────────────────────────────────────────────
// `Err("missing field '<name>'")` — the `None` arm of a `tryGetProperty` match.
func jsonMissingFieldArm(name: in String): MatchArm {
  mkArm(mkPat(PBinding(name = "None", inner = None), sp()), call1("Err", strLit("missing field '" + name + "'")))
}

// Maps a scalar field's declared type name to the `Std.Json.get*` accessor
// that decodes it from a `JsonElement`; `""` if `typeName` isn't one of the
// scalar primitives this synthesiser understands (the caller treats that as
// "nested record").
func jsonScalarGetterFor(typeName: in String): String {
  if typeName == "String" {
    "getString"
  } else if typeName == "Int" {
    "getInt32"
  } else if typeName == "Long" {
    "getInt64"
  } else if typeName == "Bool" {
    "getBoolean"
  } else if typeName == "Double" or typeName == "Float" {
    "getDouble"
  } else if typeName == "Byte" {
    // Post-processed by `jsonDecodeScalarExpr` via `.toByte()` — `Std.Json`
    // has no dedicated byte accessor (#5729).
    "getInt32"
  } else if typeName == "Char" {
    // Post-processed by `jsonDecodeScalarExpr` via string-indexing — encoded
    // as a one-character JSON string by `jsonFieldExpr` (#5729).
    "getString"
  } else {
    ""
  }
}

// Decode a single element already bound to `elemVarName` (a `JsonElement`)
// into a value of type `elemTy`. For a nested record type this yields a
// `Result[T, String]`-typed expression the caller must unwrap; for a scalar
// it's a bare value.
func jsonScalarOrNone(typeName: in String): Bool {
  jsonScalarGetterFor(typeName).length > 0
}

// `if not Std.Json.lyricJsonIsKind(<elem>, "<Type>") { return Err(...) }`:
// a present field or element of the wrong kind is an `Err`, like a missing
// one, instead of failing the getter's precondition (#7401).
func jsonKindGuard(elemVarName: in String, typeName: in String, what: in String): Statement {
  stmtIf(
    notExpr(jsonCall2("lyricJsonIsKind", pathExpr(elemVarName), strLit(typeName))),
    blockOf(oneStmtList(stmtReturn(call1("Err", strLit(what + ": expected " + typeName)))))
  )
}

func jsonDecodeScalarExpr(elemVarName: in String, typeName: in String): Expr {
  val getterExpr = jsonCall1(jsonScalarGetterFor(typeName), pathExpr(elemVarName))
  if typeName == "Byte" {
    methodCall0(getterExpr, "toByte")
  } else if typeName == "Char" {
    indexExpr(getterExpr, longLitOf(0i64))
  } else {
    getterExpr
  }
}

// Build `var __json_slice: slice[ElemTy] = []` + a `for` loop over
// `Std.Json.enumerateArray(__e)` that decodes and appends each element,
// followed by `restExpr` — used as the `Some(__e)` arm body for a
// `slice[ElemTy]`-typed field.
func jsonSliceDecodeBlock(
  fieldName: in String, elemTy: in TypeExpr, restExpr: in Expr, jsonTypes: in Map[String, Bool]
): Block {
  val elemTypeName = jsonTypeNameOf(elemTy)
  val stmts: List[Statement] = newList()
  stmts.add(stmtLocal(fieldName, Some(sliceTypeRef(elemTy)), mkExpr(EList(exprs = newList()), sp())))
  stmts.add(stmtLocal("__json_cur", None, jsonCall1("enumerateArray", pathExpr("__e"))))
  val loopStmts: List[Statement] = newList()
  loopStmts.add(stmtVal("__json_elem", None, jsonCall1("arrayCurrent", pathExpr("__json_cur"))))
  if jsonScalarOrNone(elemTypeName) {
    loopStmts.add(jsonKindGuard("__json_elem", elemTypeName, "an element of field '" + fieldName + "'"))
    loopStmts.add(
      stmtAssign(
        pathExpr(fieldName),
        methodCall1(pathExpr(fieldName), "append", jsonDecodeScalarExpr("__json_elem", elemTypeName))
      )
    )
  } else {
    // Nested record element: decoded from the element itself by
    // `jsonNestedDecodeCall`. Decoded via match-as-statement: the `Err`
    // arm returns out of the whole `fromJson` function immediately; the `Ok`
    // arm appends the decoded element and falls through to the next
    // iteration. `slice[T].append` is non-mutating (returns a new slice,
    // docs/01-language-reference.md §2.7) — must reassign `fieldName`, not
    // discard the call's result (#5725).
    val appendArm = mkArmBlock(
      ctorPat("Ok", oneList(bindingPat("__json_ev"))),
      blockOf(
        oneStmtList(
          stmtAssign(
            pathExpr(fieldName),
            methodCall1(pathExpr(fieldName), "append", pathExpr("__json_ev"))
          )
        )
      )
    )
    val returnErrArm = mkArmBlock(
      ctorPat("Err", oneList(bindingPat("__json_em"))),
      blockOf(oneStmtList(stmtReturn(call1("Err", pathExpr("__json_em")))))
    )
    val decodeMatch = mkMatchExpr(
      jsonNestedDecodeCall(elemTypeName, "__json_elem", jsonTypes),
      matchArmPair(returnErrArm, appendArm)
    )
    loopStmts.add(stmtExprOnly(decodeMatch))
  }
  val whileLoop = mkStmt(
    SWhile(
      label = None,
      cond = jsonCall1("arrayMoveNext", pathExpr("__json_cur")),
      body = blockOf(loopStmts)
    ),
    sp()
  )
  stmts.add(whileLoop)
  blockValue(stmts, restExpr)
}

// The `Result[TypeName, String]`-typed decode of a nested record held in the
// `JsonElement` local `elemVarName` (#7347). A type known to have a
// `fromJsonElement` (see `collectJsonElementTypes`) decodes straight from the
// element, sharing the outer `fromJson`'s one parsed document. Any other type
// is decoded through its `fromJson(String)` from the element's raw text: that
// is the one entry point a hand-written decoder is guaranteed to have, so a
// nested type whose decoder this pass cannot see keeps working.
func jsonNestedDecodeCall(typeName: in String, elemVarName: in String, jsonTypes: in Map[String, Bool]): Expr {
  val hasElementDecoder = match mapGet(jsonTypes, typeName) { case Some(b) -> b; case None -> false }
  if hasElementDecoder {
    methodCall1(pathExpr(typeName), "fromJsonElement", pathExpr(elemVarName))
  } else {
    methodCall1(pathExpr(typeName), "fromJson", jsonCall1("getRawText", pathExpr(elemVarName)))
  }
}

func matchArmPair(a: in MatchArm, b: in MatchArm): List[MatchArm] {
  val arms: List[MatchArm] = newList()
  arms.add(a)
  arms.add(b)
  arms
}

// Build the `Some(__e) -> { ... }` arm body for one field, ending with
// `restExpr` (the rest of the field chain, or the final `Ok(...)` construction).
func jsonFieldDecodeBlock(
  fieldName: in String, ty: in TypeExpr, restExpr: in Expr, jsonTypes: in Map[String, Bool]
): Block {
  match ty.kind {
    case TSlice(elem) -> jsonSliceDecodeBlock(fieldName, elem, restExpr, jsonTypes)
    case _ -> {
      val typeName = jsonTypeNameOf(ty)
      val getter = jsonScalarGetterFor(typeName)
      if getter.length > 0 {
        val stmts: List[Statement] = newList()
        stmts.add(jsonKindGuard("__e", typeName, "field '" + fieldName + "'"))
        stmts.add(stmtVal(fieldName, None, jsonDecodeScalarExpr("__e", typeName)))
        blockValue(stmts, restExpr)
      } else {
        // Nested record: `jsonNestedDecodeCall` returns
        // `Result[TypeName, String]`; unwrap via a nested match, propagating a
        // decode failure with an early `Err(...)` return.
        val okArm = mkArmBlock(ctorPat("Ok", oneList(bindingPat(fieldName))), blockValue(newList(), restExpr))
        val errArm = mkArm(ctorPat("Err", oneList(bindingPat("__json_em"))), call1("Err", pathExpr("__json_em")))
        blockValue(newList(), mkMatchExpr(jsonNestedDecodeCall(typeName, "__e", jsonTypes), matchArmPair(errArm, okArm)))
      }
    }
  }
}

// `Ok(TypeName(f1 = v1, f2 = v2, ...))` — the base case once every field has
// been decoded into a same-named local.
func jsonFinalOkExpr(typeName: in String, fields: in List[FieldDecl]): Expr {
  val args: List[CallArg] = newList()
  var i = 0
  while i < fields.count {
    args.add(CANamed(name = fields[i].name, value = pathExpr(fields[i].name), span = sp()))
    i = i + 1
  }
  call1("Ok", mkExpr(ECall(fn = pathExpr(typeName), args = args), sp()))
}

// `jsonTypeNameOf` only names `TRef`-shaped types; a field/element type
// that isn't a plain named type or a `slice[T]` of one (a `TGenericApp`
// like `Option[T]`/`Result[T,E]`, a tuple, ...) has no name to build a
// `TypeName.fromJson(...)` call against. `jsonFieldDecodeBlock`'s
// nested-record fallback doesn't check for this — it would synthesize a
// call on an empty type name — so `jsonBuildFieldChain` gates on this
// first and reports D0002 instead (#5730).
//
// `Float` is excluded too: `jsonScalarGetterFor` routes it through
// `Std.Json.getDouble`, but there is no `.toFloat()` narrowing conversion
// yet (docs/01-language-reference.md §"Numeric / character conversions" —
// reserved pending backend support), so the decoded `Double` doesn't
// type-check against the declared `Float` field (T0104, #5733).
func jsonFieldTypeSupported(ty: in TypeExpr): Bool {
  match ty.kind {
    case TSlice(elem) -> jsonFieldTypeSupported(elem)
    case TRef(_) -> jsonTypeNameOf(ty) != "Float"
    case _ -> false
  }
}

// Recursively build: for each field, `match Std.Json.tryGetProperty(__root,
// "name") { None -> Err(...); Some(__e) -> <decode field, then recurse> }`,
// bottoming out at `jsonFinalOkExpr` once every field is bound.
func jsonBuildFieldChain(
  typeName: in String, fields: in List[FieldDecl], idx: in Int, jsonTypes: in Map[String, Bool]
): Expr {
  if idx >= fields.count {
    return jsonFinalOkExpr(typeName, fields)
  }
  val f = fields[idx]
  val rest = jsonBuildFieldChain(typeName, fields, idx + 1, jsonTypes)
  val decodeBlock = if jsonFieldTypeSupported(f.ty) {
    jsonFieldDecodeBlock(f.name, f.ty, rest, jsonTypes)
  } else {
    // D0002: @generate(Json) fromJson can't decode this field's type —
    // either its shape has no name to build a `TypeName.fromJson(...)` call
    // against (Option[T]/Result[T,E]/tuple/other generic application, #5730),
    // or it's `Float`, whose JSON decode would need a `Double`→`Float`
    // narrowing conversion that doesn't exist yet (#5733). Fail fast with a
    // clear runtime Err instead of synthesizing a call on an empty type name
    // or a type-mismatched local, either of which would fail to compile with
    // a confusing message (or, worse, panic the compiler itself).
    println(
      "D0002: @generate(Json) on '" + typeName + "': field '" + f.name +
        "' has a type fromJson decoding doesn't support (Option/Result/generic/tuple shapes, or Float) — decoding this field will always fail; add a custom fromJson or restructure the field (#5730, #5733)"
    )
    blockOf(
      oneStmtList(
        stmtReturn(call1("Err", strLit("field '" + f.name + "' has an unsupported type for @generate(Json) fromJson")))
      )
    )
  }
  val someArm = mkArmBlock(ctorPat("Some", oneList(bindingPat("__e"))), decodeBlock)
  val noneArm = jsonMissingFieldArm(f.name)
  mkMatchExpr(jsonCall2("tryGetProperty", pathExpr("__root"), strLit(f.name)), matchArmPair(noneArm, someArm))
}

// `Std.JsonHost.JsonElement`, the type `Std.Json` hands out, named by its
// declaring package: a bare `JsonElement` would bind to a same-named type of
// the user's own, and the JVM backend resolves a bare name only through a
// file's direct imports, which `Std.JsonHost` never is (#7357).
func jsonElementTypeRef(): TypeExpr {
  val segs: List[String] = newList()
  segs.add("Std")
  segs.add("JsonHost")
  segs.add("JsonElement")
  mkType(TRef(path = ModulePath(segments = segs, span = sp())), sp())
}

func jsonResultTypeOf(typeName: in String): TypeExpr {
  mkType(
    TGenericApp(head = ModulePath(segments = oneStrList("Result"), span = sp()), args = resultTypeArgs(typeName)),
    sp()
  )
}

// `pub func TypeName.fromJsonElement(elem: in JsonElement): Result[TypeName, String]`
//
// Decodes every field from `elem`, which belongs to a document the caller
// owns and disposes (#7347). Nested `@generate(Json)` records and slice
// elements are decoded from their child elements by the same entry point, so
// one `fromJson` call parses its body exactly once however deep the records
// nest. A non-object `elem` has no properties: the first field reports
// `missing field`, as a non-object body always has.
func synthesizeFromJsonElementRecord(
  typeName: in String,
  decl: in RecordDecl,
  vis: in Option[Visibility],
  jsonTypes: in Map[String, Bool],
): Item {
  val fields = collectFields(decl)
  val stmts: List[Statement] = newList()
  stmts.add(stmtVal("__root", None, pathExpr("elem")))
  val body = blockStmtsReturn(stmts, jsonBuildFieldChain(typeName, fields, 0, jsonTypes))
  val params: List[Param] = newList()
  params.add(makeParam("elem", jsonElementTypeRef()))
  funcItem(makeFuncDecl(typeName + ".fromJsonElement", params, jsonResultTypeOf(typeName), body, vis), vis)
}

// `fromJsonElement` for a type whose `fromJson(String)` is hand-written:
// forward the element's raw text to it, so every decode of the type — top
// level or nested — runs the author's decoder.
func synthesizeFromJsonElementViaFromJson(typeName: in String, vis: in Option[Visibility]): Item {
  val body = blockReturn(methodCall1(pathExpr(typeName), "fromJson", jsonCall1("getRawText", pathExpr("elem"))))
  val params: List[Param] = newList()
  params.add(makeParam("elem", jsonElementTypeRef()))
  funcItem(makeFuncDecl(typeName + ".fromJsonElement", params, jsonResultTypeOf(typeName), body, vis), vis)
}

// `pub func TypeName.fromJson(json: in String): Result[TypeName, String]`
//
// Parses `json` once, decodes through `TypeName.fromJsonElement` and disposes
// the document when that returns (#7347).
//
// #7098: non-JSON input must produce `Err(...)`, not crash. `parseJson`
// (a thin `hostParseJson` trampoline) throws the host's raw
// `JsonException`/`JsonReaderException` on malformed input; before this
// fix that call was spliced in uncaught, so a synthesized `fromJson`
// propagated the exception straight out of the caller instead of
// returning the `Result` its own signature promises. `tryParseJson`
// already exists for exactly this (`Std.Json`'s hand-written `try {
// Ok(hostParseJson(s)) } catch Bug as b { Err(b.message) }` wrapper) —
// so no caller sees the raw throwing parser's exception.
func synthesizeFromJsonRecord(typeName: in String, vis: in Option[Visibility]): Item {
  val okStmts: List[Statement] = newList()
  okStmts.add(
    mkStmt(SDefer(body = blockOf(oneStmtList(stmtExprOnly(jsonCall1("disposeJson", pathExpr("__doc")))))), sp())
  )
  val okArm = mkArmBlock(
    ctorPat("Ok", oneList(bindingPat("__doc"))),
    blockValue(
      okStmts,
      methodCall1(pathExpr(typeName), "fromJsonElement", jsonCall1("rootElement", pathExpr("__doc")))
    )
  )
  val errArm = mkArm(ctorPat("Err", oneList(bindingPat("__json_perr"))), call1("Err", pathExpr("__json_perr")))
  val parseMatch = mkMatchExpr(jsonCall1("tryParseJson", pathExpr("json")), matchArmPair(errArm, okArm))
  val stmts: List[Statement] = newList()
  val body = blockStmtsReturn(stmts, parseMatch)
  val params: List[Param] = newList()
  params.add(makeParam("json", typeRef("String")))
  funcItem(makeFuncDecl(typeName + ".fromJson", params, jsonResultTypeOf(typeName), body, vis), vis)
}

// Synthesise the `@generate(Json)` trio for one record. `fromJsonElement`
// holds the decoder and `fromJson` wraps it; a hand-written function of either
// name is kept, and a hand-written `fromJson` without a hand-written
// `fromJsonElement` gets a forwarding one, so nested decodes of the type still
// reach the author's decoder.
func deriveJsonRecord(
  typeName: in String,
  decl: in RecordDecl,
  vis: in Option[Visibility],
  existingItems: in List[Item],
  synths: in List[Item],
  jsonTypes: in Map[String, Bool],
) {
  addIfNew(synths, existingItems, synthesizeToJsonRecord(typeName, decl, vis), typeName + ".toJson")
  val elementName = typeName + ".fromJsonElement"
  if not funcAlreadyExists(existingItems, elementName) and not funcAlreadyExists(synths, elementName) {
    if funcAlreadyExists(existingItems, typeName + ".fromJson") {
      synths.add(synthesizeFromJsonElementViaFromJson(typeName, vis))
    } else {
      synths.add(synthesizeFromJsonElementRecord(typeName, decl, vis, jsonTypes))
    }
  }
  addIfNew(synths, existingItems, synthesizeFromJsonRecord(typeName, vis), typeName + ".fromJson")
}

// Names of the record types a synthesised decoder may call
// `TypeName.fromJsonElement` on (`true`): `@generate(Json)` records, which
// this pass gives one, and types with a hand-written `fromJsonElement`. Any
// other record maps to `false`.
func collectJsonElementTypes(items: in List[Item], into: in Map[String, Bool]) {
  var i = 0
  while i < items.count {
    val item = items[i]
    match item.kind {
      case IRecord(decl) -> {
        into[decl.name] = hasGenerateMarker(item.annotations, "Json")
      }
      case IExposedRec(decl) -> {
        into[decl.name] = hasGenerateMarker(item.annotations, "Json")
      }
      case _ -> ()
    }
    i = i + 1
  }
  val suffix = ".fromJsonElement"
  var j = 0
  while j < items.count {
    match items[j].kind {
      case IFunc(decl) -> {
        if strEndsWith(decl.name, suffix) {
          into[decl.name.substring(0, decl.name.length - suffix.length)] = true
        }
      }
      case _ -> ()
    }
    j = j + 1
  }
}

// `collectJsonElementTypes` over this file, then over the imported packages
// for names this file does not declare: a local record shadows an imported
// namesake.
func jsonElementTypesFor(fileItems: in List[Item], importedItems: in List[Item]): Map[String, Bool] {
  val own: Map[String, Bool] = newMap()
  collectJsonElementTypes(fileItems, own)
  val imported: Map[String, Bool] = newMap()
  collectJsonElementTypes(importedItems, imported)
  for k in mapKeys(imported) {
    if not own.containsKey(k) {
      match mapGet(imported, k) {
        case Some(v) -> {
          own[k] = v
        }
        case None -> ()
      }
    }
  }
  own
}

func oneStrList(s: in String): List[String] {
  val ss: List[String] = newList()
  ss.add(s)
  ss
}

func resultTypeArgs(typeName: in String): List[TypeArg] {
  val args: List[TypeArg] = newList()
  args.add(TAType(ty = typeRef(typeName)))
  args.add(TAType(ty = typeRef("String")))
  args
}

// ─────────────────────────────────────────────────────────────────────────────
// §7b. @derive(Equals/Hash/Show/Ord) for unions.
// ─────────────────────────────────────────────────────────────────────────────
// Build `Equals` for a union type.
// Outer match on `self`; for each case, inner match on `other` — same-case
// arm compares fields pairwise, wildcard arm returns `false`.
func synthesizeEqualsUnion(typeName: in String, decl: in UnionDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var ci = 0
  while ci < decl.cases.count {
    val c = decl.cases[ci]
    val selfNames = caseBindingNames(c, "_s")
    val otherNames = caseBindingNames(c, "_o")
    val selfPats = caseBindingPats(selfNames)
    val otherPats = caseBindingPats(otherNames)
    val eqExpr = if selfNames.count == 0 {
      boolLit(true)
    } else {
      var acc = valueEqExpr(pathExpr(selfNames[0]), pathExpr(otherNames[0]), unionFieldTypeExpr(c.fields[0]))
      var fi = 1
      while fi < selfNames.count {
        val next = valueEqExpr(pathExpr(selfNames[fi]), pathExpr(otherNames[fi]), unionFieldTypeExpr(c.fields[fi]))
        acc = binop(BAnd, acc, next)
        fi = fi + 1
      }
      acc
    }
    val innerArms: List[MatchArm] = newList()
    innerArms.add(mkArm(ctorPat(c.name, otherPats), eqExpr))
    innerArms.add(mkArm(wildcardPat(), boolLit(false)))
    val innerMatch = mkMatchExpr(pathExpr("other"), innerArms)
    outerArms.add(mkArm(ctorPat(c.name, selfPats), innerMatch))
    ci = ci + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".equals", params, typeRef("Bool"), body, vis), vis)
}

// Build `Hash` for a union type.
// Each case arm starts the hash at its 0-based case index, then folds field
// hash codes using the FNV-style `h = h * 31 + hashCode(field)` chain (`mixHash`).
func synthesizeHashUnion(typeName: in String, decl: in UnionDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var caseIdx = 0i64
  var ci = 0
  while ci < decl.cases.count {
    val c = decl.cases[ci]
    val names = caseBindingNames(c, "_f")
    val pats = caseBindingPats(names)
    val stmts: List[Statement] = newList()
    stmts.add(stmtLocal("h", Some(typeRef("Int")), longLitOf(caseIdx)))
    var fi = 0
    while fi < names.count {
      val hc = call1("hashCode", pathExpr(names[fi]))
      stmts.add(stmtAssign(pathExpr("h"), mixHash(hc)))
      fi = fi + 1
    }
    val armBody = blockStmtsReturn(stmts, pathExpr("h"))
    outerArms.add(mkArmBlock(ctorPat(c.name, pats), armBody))
    caseIdx = caseIdx + 1i64
    ci = ci + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".hash", params, typeRef("Int"), body, vis), vis)
}

// Build `Show` for a union type.
// Nullary cases: `"CaseName"`. Cases with fields: `"CaseName(f1, f2, ...)"`.
func synthesizeShowUnion(typeName: in String, decl: in UnionDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var ci = 0
  while ci < decl.cases.count {
    val c = decl.cases[ci]
    val names = caseBindingNames(c, "_f")
    val pats = caseBindingPats(names)
    val showExpr = if names.count == 0 {
      strLit(c.name)
    } else {
      var acc = strCat(strLit(c.name + "("), call1("toString", pathExpr(names[0])))
      var fi = 1
      while fi < names.count {
        acc = strCat(acc, strLit(", "))
        acc = strCat(acc, call1("toString", pathExpr(names[fi])))
        fi = fi + 1
      }
      strCat(acc, strLit(")"))
    }
    outerArms.add(mkArm(ctorPat(c.name, pats), showExpr))
    ci = ci + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".show", params, typeRef("String"), body, vis), vis)
}

// Build `Ord` for a union type.
// Case ordering follows declaration order. For the same case, fields are
// compared lexicographically left-to-right using `<`/`>` with early return.
func synthesizeOrdUnion(
  typeName: in String,
  decl: in UnionDecl,
  vis: in Option[Visibility],
  distincts: in Map[String, String],
): Item {
  val outerArms: List[MatchArm] = newList()
  var selfIdx = 0
  while selfIdx < decl.cases.count {
    val sc = decl.cases[selfIdx]
    // Per-field `.value` projection depths: a distinct type over an Ord primitive
    // compares through its projection chain (#3186); a genuinely non-ordered
    // field type gets D0001 before synthesizing BLt/BGt comparisons (#2969).
    val fieldHops: List[Int] = newList()
    var fwi = 0
    while fwi < sc.fields.count {
      val fwTyName = match sc.fields[fwi] {
        case UFNamed(_, fty, _) -> match fty.kind {
          case TRef(p) -> if p.segments.count > 0 {
            p.segments[p.segments.count - 1]
          } else {
            ""
          }
          case _ -> ""
        }
        case UFPos(fty, _) -> match fty.kind {
          case TRef(p) -> if p.segments.count > 0 {
            p.segments[p.segments.count - 1]
          } else {
            ""
          }
          case _ -> ""
        }
      }
      val fwHops = ordValueHops(fwTyName, distincts)
      if fwHops < 0 {
        println(
          "D0001: @derive(Ord) on '" + typeName + "' case '" + sc.name + "': field " + toString(fwi) + " has type '" +
            fwTyName +
            "' which does not support `<`/`>` operators — comparison will fail; use a custom `compare` implementation instead (#2969)"
        )
        fieldHops.add(0)
      } else {
        fieldHops.add(fwHops)
      }
      fwi = fwi + 1
    }
    val selfNames = caseBindingNames(sc, "_s")
    val selfPats = caseBindingPats(selfNames)
    val innerArms: List[MatchArm] = newList()
    var otherIdx = 0
    while otherIdx < decl.cases.count {
      val oc = decl.cases[otherIdx]
      if selfIdx == otherIdx {
        val otherNames = caseBindingNames(oc, "_o")
        val otherPats = caseBindingPats(otherNames)
        val stmts: List[Statement] = newList()
        var fi = 0
        while fi < selfNames.count {
          val sf = ordFieldAccess(pathExpr(selfNames[fi]), fieldHops[fi])
          val of_ = ordFieldAccess(pathExpr(otherNames[fi]), fieldHops[fi])
          stmts.add(stmtIf(binop(BLt, sf, of_), blockReturn(longLitOf(-1i64))))
          stmts.add(stmtIf(binop(BGt, sf, of_), blockReturn(longLitOf(1i64))))
          fi = fi + 1
        }
        val sameBody = blockStmtsReturn(stmts, longLitOf(0i64))
        innerArms.add(mkArmBlock(ctorPat(oc.name, otherPats), sameBody))
      } else {
        val sign = if selfIdx < otherIdx { longLitOf(-1i64) } else { longLitOf(1i64) }
        innerArms.add(mkArmBlock(ctorPat(oc.name, wildcardPats(oc.fields.count)), blockReturn(sign)))
      }
      otherIdx = otherIdx + 1
    }
    val innerMatch = mkMatchExpr(pathExpr("other"), innerArms)
    outerArms.add(mkArm(ctorPat(sc.name, selfPats), innerMatch))
    selfIdx = selfIdx + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".compare", params, typeRef("Int"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §7c. @derive(Equals/Hash/Show/Ord) for enums.
// ─────────────────────────────────────────────────────────────────────────────
// Enums are nullary-only unions. Patterns use unqualified case names (the
// type checker resolves them from the scrutinee type).
func synthesizeEqualsEnum(typeName: in String, decl: in EnumDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var ci = 0
  while ci < decl.cases.count {
    val c = decl.cases[ci]
    val emptyPats: List[Pattern] = newList()
    val innerArms: List[MatchArm] = newList()
    innerArms.add(mkArm(ctorPat(c.name, emptyPats), boolLit(true)))
    innerArms.add(mkArm(wildcardPat(), boolLit(false)))
    val innerMatch = mkMatchExpr(pathExpr("other"), innerArms)
    val selfPats: List[Pattern] = newList()
    outerArms.add(mkArm(ctorPat(c.name, selfPats), innerMatch))
    ci = ci + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".equals", params, typeRef("Bool"), body, vis), vis)
}

func synthesizeHashEnum(typeName: in String, decl: in EnumDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var caseIdx = 0i64
  var ci = 0
  while ci < decl.cases.count {
    val c = decl.cases[ci]
    val selfPats: List[Pattern] = newList()
    outerArms.add(mkArm(ctorPat(c.name, selfPats), longLitOf(caseIdx)))
    caseIdx = caseIdx + 1i64
    ci = ci + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".hash", params, typeRef("Int"), body, vis), vis)
}

func synthesizeShowEnum(typeName: in String, decl: in EnumDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var ci = 0
  while ci < decl.cases.count {
    val c = decl.cases[ci]
    val selfPats: List[Pattern] = newList()
    outerArms.add(mkArm(ctorPat(c.name, selfPats), strLit(c.name)))
    ci = ci + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".show", params, typeRef("String"), body, vis), vis)
}

func synthesizeOrdEnum(typeName: in String, decl: in EnumDecl, vis: in Option[Visibility]): Item {
  val outerArms: List[MatchArm] = newList()
  var selfIdx = 0
  while selfIdx < decl.cases.count {
    val sc = decl.cases[selfIdx]
    val innerArms: List[MatchArm] = newList()
    var otherIdx = 0
    while otherIdx < decl.cases.count {
      val oc = decl.cases[otherIdx]
      val resultVal = if selfIdx < otherIdx {
        longLitOf(-1i64)
      } else if selfIdx > otherIdx {
        longLitOf(1i64)
      } else {
        longLitOf(0i64)
      }
      val otherPats: List[Pattern] = newList()
      innerArms.add(mkArm(ctorPat(oc.name, otherPats), resultVal))
      otherIdx = otherIdx + 1
    }
    val innerMatch = mkMatchExpr(pathExpr("other"), innerArms)
    val selfPats: List[Pattern] = newList()
    outerArms.add(mkArm(ctorPat(sc.name, selfPats), innerMatch))
    selfIdx = selfIdx + 1
  }
  val body = blockReturn(mkMatchExpr(pathExpr("self"), outerArms))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".compare", params, typeRef("Int"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §7d. @derive(Ord) for records and distinct types.
// ─────────────────────────────────────────────────────────────────────────────
// True for the built-in types that have `<`/`>` operators in the MSIL/JVM backends.
// Custom record/union types do not have these operators; using BLt/BGt on them would
// produce a type error or wrong semantics (#2969).
func isOrdPrimitiveTypeName(name: in String): Bool {
  name == "Int" or name == "Float" or name == "String" or name == "Bool" or name == "Char" or name == "Byte" or
    name == "Long" or
    name == "Short" or
    name == "Int64" or
    name == "Double"
}

// How many `.value` projections take a field of type `name` down to an Ord
// primitive, following the file's distinct-type declarations (`type Age = Int`
// needs one hop, `type A = B` over `type B = Int` needs two); -1 when the
// chain does not end at an Ord primitive.  A distinct type lowers to a sealed
// wrapper with a single `value` field, and comparing the wrappers directly
// silently miscompiles to a reference comparison in the MSIL backend — the
// synthesised compare must go through the projection chain instead (#3186).
// The hop bound keeps a cyclic declaration (a type error reported elsewhere)
// from looping.
func ordValueHops(name: in String, distincts: in Map[String, String]): Int {
  var cur = name
  var hops = 0
  while hops < 32 {
    if isOrdPrimitiveTypeName(cur) {
      return hops
    }
    match mapGet(distincts, cur) {
      case Some(u) -> {
        cur = u
      }
      case None -> {
        return -1
      }
    }
    hops = hops + 1
  }
  -1
}

// `base.value.value...` — `hops` chained projections down to the primitive.
func ordFieldAccess(base: in Expr, hops: in Int): Expr {
  var e = base
  var i = 0
  while i < hops {
    e = memberOf(e, "value")
    i = i + 1
  }
  e
}

// Field-by-field lexicographic comparison using `<`/`>` with early return.
// A field of distinct type over an Ord primitive (`type Age = Int`) compares
// through its `.value` projection chain (#3186).  Emits D0001 for any field
// whose type is not (transitively) an Ord primitive; such fields require a
// recursive `compare` call which is not yet synthesized (#2969).
func synthesizeOrdRecord(
  typeName: in String,
  decl: in RecordDecl,
  vis: in Option[Visibility],
  distincts: in Map[String, String],
): Item {
  val fields = collectFields(decl)
  val stmts: List[Statement] = newList()
  var i = 0
  while i < fields.count {
    val fTyName = match fields[i].ty.kind {
      case TRef(path) -> if path.segments.count > 0 { path.segments[path.segments.count - 1] } else { "" }
      case _ -> ""
    }
    var hops = ordValueHops(fTyName, distincts)
    if hops < 0 {
      // D0001: @derive(Ord) on a record field that is neither an Ord primitive nor a
      // distinct type over one — `<`/`>` are not defined for custom types and the
      // comparison would miscompile to a reference comparison (#2969, #3186).
      // Recursive `compare` call synthesis is not yet implemented.
      println(
        "D0001: @derive(Ord) on '" + typeName + "': field '" + fields[i].name + "' has type '" + fTyName +
          "' which does not support `<`/`>` operators — comparison will fail; use a custom `compare` implementation instead (#2969)"
      )
      hops = 0
    }
    val sf = ordFieldAccess(memberOf(pathExpr("self"), fields[i].name), hops)
    val of_ = ordFieldAccess(memberOf(pathExpr("other"), fields[i].name), hops)
    stmts.add(stmtIf(binop(BLt, sf, of_), blockReturn(longLitOf(-1i64))))
    stmts.add(stmtIf(binop(BGt, sf, of_), blockReturn(longLitOf(1i64))))
    i = i + 1
  }
  val body = blockStmtsReturn(stmts, longLitOf(0i64))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".compare", params, typeRef("Int"), body, vis), vis)
}

// Same strategy as record Ord but through the single `value` field.
func synthesizeOrdDistinct(typeName: in String, vis: in Option[Visibility]): Item {
  val selfVal = memberOf(pathExpr("self"), "value")
  val otherVal = memberOf(pathExpr("other"), "value")
  val stmts: List[Statement] = newList()
  stmts.add(stmtIf(binop(BLt, selfVal, otherVal), blockReturn(longLitOf(-1i64))))
  stmts.add(stmtIf(binop(BGt, selfVal, otherVal), blockReturn(longLitOf(1i64))))
  val body = blockStmtsReturn(stmts, longLitOf(0i64))
  val params: List[Param] = newList()
  params.add(makeParam("self", typeRef(typeName)))
  params.add(makeParam("other", typeRef(typeName)))
  funcItem(makeFuncDecl(typeName + ".compare", params, typeRef("Int"), body, vis), vis)
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. Per-item synthesis dispatch.
// ─────────────────────────────────────────────────────────────────────────────
// Returns true when a function named `name` already exists in `items`.
func funcAlreadyExists(items: in List[Item], name: in String): Bool {
  var i = 0
  while i < items.count {
    match items[i].kind {
      case IFunc(decl) -> {
        if decl.name == name {
          return true
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

// addIfNew avoids synthesising a function that already exists in the file's
// items (idempotency: a second deriveFile call on an already-derived file
// must not duplicate the synthesised helpers).  Also checks `synths` so
// that a type with both a `derives X` clause and a `@derive(X)` annotation
// does not add the same helper twice in one pass.
func addIfNew(synths: in List[Item], existingItems: in List[Item], candidate: in Item, funcName: in String) {
  if not funcAlreadyExists(existingItems, funcName) and not funcAlreadyExists(synths, funcName) {
    synths.add(candidate)
  }
}

func deriveItem(
  item: in Item,
  existingItems: in List[Item],
  synths: in List[Item],
  distincts: in Map[String, String],
  jsonTypes: in Map[String, Bool],
) {
  val anns = item.annotations
  // Synthesised helpers inherit the parent item's visibility so that
  // `pub @derive(Equals) record Point { ... }` produces a `pub Point.equals`
  // accessible to consumer packages.  Without this, every synthesised
  // helper was package-private and cross-package UFCS calls failed
  // visibility checks (#939).
  val vis = item.visibility
  match item.kind {
    case IRecord(decl) -> {
      if hasDeriveMarker(anns, "Equals") {
        addGenerified(
          synths,
          existingItems,
          synthesizeEqualsRecord(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "equals"
        )
      }
      if hasDeriveMarker(anns, "Hash") {
        addGenerified(
          synths,
          existingItems,
          synthesizeHashRecord(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "hash"
        )
      }
      if hasDeriveMarker(anns, "Show") {
        addGenerified(
          synths,
          existingItems,
          synthesizeShowRecord(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "show"
        )
      }
      if hasDeriveMarker(anns, "Ord") {
        addGenerified(
          synths,
          existingItems,
          synthesizeOrdRecord(decl.name, decl, vis, distincts),
          decl.name,
          decl.generics,
          true,
          "compare"
        )
      }
      if hasGenerateMarker(anns, "Json") {
        deriveJsonRecord(decl.name, decl, vis, existingItems, synths, jsonTypes)
      }
    }
    case IExposedRec(decl) -> {
      if hasDeriveMarker(anns, "Equals") {
        addGenerified(
          synths,
          existingItems,
          synthesizeEqualsRecord(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "equals"
        )
      }
      if hasDeriveMarker(anns, "Hash") {
        addGenerified(
          synths,
          existingItems,
          synthesizeHashRecord(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "hash"
        )
      }
      if hasDeriveMarker(anns, "Show") {
        addGenerified(
          synths,
          existingItems,
          synthesizeShowRecord(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "show"
        )
      }
      if hasDeriveMarker(anns, "Ord") {
        addGenerified(
          synths,
          existingItems,
          synthesizeOrdRecord(decl.name, decl, vis, distincts),
          decl.name,
          decl.generics,
          true,
          "compare"
        )
      }
      if hasGenerateMarker(anns, "Json") {
        deriveJsonRecord(decl.name, decl, vis, existingItems, synths, jsonTypes)
      }
    }
    case IDistinctType(decl) -> {
      val nm = decl.name
      var di = 0
      while di < decl.derives.count {
        val marker = decl.derives[di]
        if marker == "Equals" {
          addIfNew(synths, existingItems, synthesizeEqualsDistinct(nm, vis), nm + ".equals")
        }
        if marker == "Hash" {
          addIfNew(synths, existingItems, synthesizeHashDistinct(nm, vis), nm + ".hash")
        }
        if marker == "Show" {
          addIfNew(synths, existingItems, synthesizeShowDistinct(nm, vis), nm + ".show")
        }
        if marker == "Ord" {
          addIfNew(synths, existingItems, synthesizeOrdDistinct(nm, vis), nm + ".compare")
        }
        di = di + 1
      }
      if hasDeriveMarker(anns, "Equals") {
        addIfNew(synths, existingItems, synthesizeEqualsDistinct(nm, vis), nm + ".equals")
      }
      if hasDeriveMarker(anns, "Hash") {
        addIfNew(synths, existingItems, synthesizeHashDistinct(nm, vis), nm + ".hash")
      }
      if hasDeriveMarker(anns, "Show") {
        addIfNew(synths, existingItems, synthesizeShowDistinct(nm, vis), nm + ".show")
      }
      if hasDeriveMarker(anns, "Ord") {
        addIfNew(synths, existingItems, synthesizeOrdDistinct(nm, vis), nm + ".compare")
      }
    }
    case IUnion(decl) -> {
      if hasDeriveMarker(anns, "Equals") {
        addGenerified(
          synths,
          existingItems,
          synthesizeEqualsUnion(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "equals"
        )
      }
      if hasDeriveMarker(anns, "Hash") {
        addGenerified(
          synths,
          existingItems,
          synthesizeHashUnion(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "hash"
        )
      }
      if hasDeriveMarker(anns, "Show") {
        addGenerified(
          synths,
          existingItems,
          synthesizeShowUnion(decl.name, decl, vis),
          decl.name,
          decl.generics,
          false,
          "show"
        )
      }
      if hasDeriveMarker(anns, "Ord") {
        addGenerified(
          synths,
          existingItems,
          synthesizeOrdUnion(decl.name, decl, vis, distincts),
          decl.name,
          decl.generics,
          true,
          "compare"
        )
      }
    }
    case IEnum(decl) -> {
      if hasDeriveMarker(anns, "Equals") {
        addIfNew(synths, existingItems, synthesizeEqualsEnum(decl.name, decl, vis), decl.name + ".equals")
      }
      if hasDeriveMarker(anns, "Hash") {
        addIfNew(synths, existingItems, synthesizeHashEnum(decl.name, decl, vis), decl.name + ".hash")
      }
      if hasDeriveMarker(anns, "Show") {
        addIfNew(synths, existingItems, synthesizeShowEnum(decl.name, decl, vis), decl.name + ".show")
      }
      if hasDeriveMarker(anns, "Ord") {
        addIfNew(synths, existingItems, synthesizeOrdEnum(decl.name, decl, vis), decl.name + ".compare")
      }
    }
    case _ -> ()
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. Public entry point.
// ─────────────────────────────────────────────────────────────────────────────
// Add every `type X = Underlying` declaration in `items` to `distincts` as a
// name -> underlying-head-name pair, skipping names already present.  Used to
// seed both the same-file declarations (the current file) and the cross-package
// ones (an imported package's `IDistinctType` items, #3287) so @derive(Ord)
// fields typed as a distinct type resolve through to their ordering-capable
// primitive regardless of which package the distinct type was declared in.
func collectDistinctsFromItems(items: in List[Item], distincts: in Map[String, String]) {
  var di = 0
  while di < items.count {
    match items[di].kind {
      case IDistinctType(decl) -> {
        val underlyingName = match decl.underlying.kind {
          case TRef(path) -> if path.segments.count > 0 {
            path.segments[path.segments.count - 1]
          } else {
            ""
          }
          case _ -> ""
        }
        if not distincts.containsKey(decl.name) {
          distincts.add(decl.name, underlyingName)
        }
      }
      case _ -> ()
    }
    di = di + 1
  }
}

/// Walk all items in `file`, synthesise derive helper functions for every
/// `@derive(X)` / `@generate(Json)` annotation, and return a new SourceFile
/// with the synthesised items appended after the originals.
///
/// Single-file entry point: only same-file distinct types resolve through
/// their `.value` projection chain.  Multi-package builds use
/// `deriveFileWithImports` so a `@derive(Ord)` field typed as a distinct type
/// imported from another package (e.g. `type Age = Int` exported by `Pkg`)
/// also resolves correctly instead of miscompiling to a reference comparison
/// (#3287).
pub func deriveFile(file: in SourceFile): SourceFile {
  val noImports: List[Item] = newList()
  deriveFileWithImports(file, noImports)
}

/// Like `deriveFile`, but `importedItems` carries the type-shaped items
/// (notably `IDistinctType` declarations) of every package this file imports —
/// the same item lists the type checker resolves against.  Imported distinct
/// types are folded into the same name -> underlying-head map as same-file ones
/// so `@derive(Ord)` on a record/union field whose type is a cross-package
/// distinct over an Ord primitive emits the correct `.value` projection chain
/// rather than a false D0001 plus a reference-comparison miscompile (#3287).
///
/// Note: the synthesised `self.field.value` chain is correct, but the bare
/// `Msil.Bridge` path (empty `stdlibSources`) still miscompiles a chained
/// `self.field.subfield` read in a UFCS method body to invalid IL — a
/// pre-existing codegen defect that affects hand-written methods too and is
/// orthogonal to this AST transform (tracked in #3353).
func synthsUseJson(
  // True if any synthesised item is a `@generate(Json)` decoder. Every
  // `@generate(Json)` record gets a `.fromJsonElement` (synthesised unless
  // hand-written), and one that is hand-written leaves `.fromJson` to this
  // pass, so the two suffixes cover every record that calls `Std.Json`.
  synths: in List[Item],
): Bool {
  var i = 0
  while i < synths.count {
    match synths[i].kind {
      case IFunc(decl) -> {
        if strEndsWith(decl.name, ".fromJson") or strEndsWith(decl.name, ".fromJsonElement") {
          return true
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

func strEndsWith(s: in String, suffix: in String): Bool {
  if suffix.length > s.length {
    false
  } else {
    s.substring(s.length - suffix.length, suffix.length) == suffix
  }
}

func importsStdJson(imports: in List[ImportDecl]): Bool {
  importsStdPackage(imports, "Json")
}

func importsStdPackage(imports: in List[ImportDecl], name: in String): Bool {
  var i = 0
  while i < imports.count {
    val segs = imports[i].path.segments
    if segs.count == 2 and segs[0] == "Std" and segs[1] == name {
      return true
    }
    i = i + 1
  }
  false
}

func stdJsonImportDecl(): ImportDecl {
  stdPackageImportDecl("Json")
}

func stdPackageImportDecl(name: in String): ImportDecl {
  val segs: List[String] = newList()
  segs.add("Std")
  segs.add(name)
  ImportDecl(
    path = ModulePath(segments = segs, span = sp()),
    selector = None,
    asAlias = None,
    isPubUse = false,
    isExtern = false,
    span = sp()
  )
}

pub func deriveFileWithImports(
  file: in SourceFile,
  importedItems: in List[Item],
  origins: in Map[String, Span] = newMap(),
): SourceFile {
  // Distinct-type declarations (name -> underlying type's head name).  Same-file
  // declarations win over imported ones on name collision because
  // `collectDistinctsFromItems` skips names already present and the current
  // file is folded in first.
  val distincts: Map[String, String] = newMap()
  collectDistinctsFromItems(file.items, distincts)
  collectDistinctsFromItems(importedItems, distincts)
  val jsonTypes = jsonElementTypesFor(file.items, importedItems)
  val synths: List[Item] = newList()
  // Each derived item takes spans of its own, mapped back to the type that
  // caused it (D370), so the checker can tell generated nodes apart and a
  // diagnostic in one is reported at the `@derive`.
  var i = 0
  while i < file.items.count {
    val batch: List[Item] = newList()
    deriveItem(file.items[i], file.items, batch, distincts, jsonTypes)
    if batch.count > 0 {
      val respanned = respanGenerated(file, batch, file.items[i].span, origins)
      var r = 0
      while r < respanned.count {
        synths.add(respanned[r])
        r = r + 1
      }
    }
    i = i + 1
  }
  if synths.count == 0 {
    return file
  }
  val newItems: List[Item] = newList()
  var j = 0
  while j < file.items.count {
    newItems.add(file.items[j])
    j = j + 1
  }
  var k = 0
  while k < synths.count {
    newItems.add(synths[k])
    k = k + 1
  }
  // `fromJson`/`toJson` call `Std.Json.*` — inject the import if the file
  // doesn't already have it, since the synthesiser has no way to ask the
  // user to add it themselves (#5xxx: every `@generate(Json)` consumer file
  // in cloud-agents predates this and none imports Std.Json).
  val newImports: List[ImportDecl] = newList()
  var m = 0
  while m < file.imports.count {
    newImports.add(file.imports[m])
    m = m + 1
  }
  if synthsUseJson(synths) and not importsStdJson(file.imports) {
    newImports.add(stdJsonImportDecl())
  }
  // The decoders name `Std.JsonHost.JsonElement` by its package, which the
  // checker resolves only through an import now that it sees this code (D390).
  if synthsUseJson(synths) and not importsStdPackage(file.imports, "JsonHost") {
    newImports.add(stdPackageImportDecl("JsonHost"))
  }
  file.copy(imports = newImports, items = newItems)
}
