//! tir_verify_self_test.l - Lyric.Tir.Verify (docs/70 §6.4, D323).
//!
//! Builds well-formed and ill-formed TIR by hand and checks that each rule
//! fires on exactly the node that breaks it, and that well-formed TIR,
//! including a generic call at an instantiation, is accepted.
@test_module
package Lyric.TirVerifySelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Verify

func sym(n: in Int): SymbolId {
  SymbolId(id = n)
}

func nid(n: in Int): NodeId {
  NodeId(id = n)
}

func ex(n: in Int, ty: in Ty, kind: in TExprKind): TExpr {
  TExpr(id = nid(n), ty = ty, span = noSourceSpan(), kind = kind)
}

func lit(n: in Int, v: in Long): TExpr {
  ex(n, tyInt(), XLit(lit = TLInt(value = v)))
}

func str(n: in Int): TExpr {
  ex(n, tyString(), XLit(lit = TLString(text = "s")))
}

func local(id: in Int, name: in String, ty: in Ty, mutable: in Bool): LocalDecl {
  LocalDecl(id = LocalId(id = id), name = name, ty = ty, mutable = mutable)
}

func tys(a: in Ty): List[Ty] {
  val xs: List[Ty] = newList()
  xs.add(a)
  xs
}

func pty(t: in Ty): TParamTy {
  TParamTy(mode = TMIn, ty = t)
}

func sigOf(tp: in Int, ps: in List[TParamTy], ret: in Ty): TSig {
  TSig(typeParamCount = tp, params = ps, ret = ret, isAsync = false)
}

func funcEntry(s: in Int, sg: in TSig): TSymEntry {
  TSymEntry(
    sym = sym(s),
    kind = TSkFunc,
    typeParamCount = sg.typeParamCount,
    sig = Some(sg),
    fields = newList(),
    ty = None,
    mutable = false
  )
}

func fnDecl(s: in Int, tparams: in Int, params: in List[TParamDecl], ret: in Ty, body: in TExpr): TFnDecl {
  val tps: List[TTypeParam] = newList()
  var i = 0
  while i < tparams {
    tps.add(TTypeParam(name = "T", bounds = newList(), valueTy = None))
    i = i + 1
  }
  TFnDecl(
    sym = sym(s),
    typeParams = tps,
    params = params,
    ret = ret,
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(body),
    span = noSourceSpan()
  )
}

func param(l: in LocalDecl): TParamDecl {
  TParamDecl(local = l, mode = TMIn, dflt = None)
}

func params1(l: in LocalDecl): List[TParamDecl] {
  val xs: List[TParamDecl] = newList()
  xs.add(param(l))
  xs
}

func pkgOf(entries: in List[TSymEntry], fns: in List[TFnDecl]): TPackage {
  TPackage(name = "P", symbols = entries, funcs = fns)
}

func oneFn(entries: in List[TSymEntry], f: in TFnDecl): List[VerifyDiag] {
  val fns: List[TFnDecl] = newList()
  fns.add(f)
  verifyPackage(pkgOf(entries, fns), newList())
}

func rulesOf(ds: in List[VerifyDiag]): String {
  var s = ""
  for d in ds {
    if s != "" {
      s = s + ","
    }
    s = s + d.rule
  }
  s
}

func call(n: in Int, ty: in Ty, callee: in Callee, args: in List[TArg]): TExpr {
  ex(n, ty, XCall(callee = callee, args = args))
}

func argsOf(a: in TExpr): List[TArg] {
  val xs: List[TArg] = newList()
  xs.add(TArgIn(value = a))
  xs
}

/// func f(x: Int): Int = x
func identityInt(): TFnDecl {
  val x = local(1, "x", tyInt(), false)
  fnDecl(10, 0, params1(x), tyInt(), ex(2, tyInt(), XLocal(local = x.id)))
}

/// Entries: g(Int): Int (symbol 11) and id[T](T): T (symbol 12).
func entries(): List[TSymEntry] {
  val es: List[TSymEntry] = newList()
  val ps: List[TParamTy] = newList()
  ps.add(pty(tyInt()))
  es.add(funcEntry(11, sigOf(0, ps, tyInt())))
  val tp = TParam(owner = sym(12), index = 0)
  val ps2: List[TParamTy] = newList()
  ps2.add(pty(tp))
  es.add(funcEntry(12, sigOf(1, ps2, tp)))
  es.add(funcEntry(10, sigOf(0, ps, tyInt())))
  es
}

test "a well-formed identity function verifies clean" {
  assertEqualInt(oneFn(entries(), identityInt()).count, 0, "no diagnostics")
}

test "a generic call at an instantiation verifies clean" {
  val x = local(1, "x", tyInt(), false)
  val c = call(2, tyInt(), Direct(sym = sym(12), typeArgs = tys(tyInt())), argsOf(ex(3, tyInt(), XLocal(local = x.id))))
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))), "", "id[Int](x)")
}

func tyNat(): Ty {
  TPrim(kind = TPNat)
}

/// func f[T, N: Nat](): Nat = body, symbol 10.
func valueGenericFn(body: in TExpr): TFnDecl {
  val tps: List[TTypeParam] = newList()
  tps.add(TTypeParam(name = "T", bounds = newList(), valueTy = None))
  tps.add(TTypeParam(name = "N", bounds = newList(), valueTy = Some(value = tyNat())))
  TFnDecl(
    sym = sym(10),
    typeParams = tps,
    params = newList(),
    ret = tyNat(),
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(body),
    span = noSourceSpan()
  )
}

func arr3(): Ty {
  TArray(len = ALKnown(n = 3), element = tyInt())
}

func arrFn(body: in TExpr): TFnDecl {
  val a = local(1, "a", arr3(), false)
  fnDecl(10, 0, params1(a), arr3(), body)
}

test "an array copy of an array read verifies clean" {
  val a = local(1, "a", arr3(), false)
  val copy = ex(2, arr3(), XArrayCopy(inner = ex(3, arr3(), XLocal(local = a.id))))
  assertEqual(rulesOf(oneFn(entries(), arrFn(copy))), "", "a copy of an array")
}

test "an array copy of another type or of a non-array is reported" {
  val a = local(1, "a", arr3(), false)
  val other = TArray(len = ALKnown(n = 4), element = tyInt())
  val wrong = ex(2, other, XArrayCopy(inner = ex(3, arr3(), XLocal(local = a.id))))
  assertTrue(rulesOf(oneFn(entries(), arrFn(wrong))).contains("array-copy"), "a copy changes the type")
  val x = local(1, "x", tyInt(), false)
  val scalar = ex(2, tyInt(), XArrayCopy(inner = ex(3, tyInt(), XLocal(local = x.id))))
  val f = fnDecl(10, 0, params1(x), tyInt(), scalar)
  assertTrue(rulesOf(oneFn(entries(), f)).contains("array-copy"), "an Int is not an array")
}

test "a zero value of an array type verifies clean, of another type or node type is reported" {
  val ok = ex(2, arr3(), XZeroValue(ty = arr3()))
  assertEqual(rulesOf(oneFn(entries(), arrFn(ok))), "", "an array zero")
  val mismatch = ex(2, arr3(), XZeroValue(ty = TArray(len = ALKnown(n = 4), element = tyInt())))
  assertTrue(rulesOf(oneFn(entries(), arrFn(mismatch))).contains("zero-value"), "node type differs")
  val x = local(1, "x", tyInt(), false)
  val scalar = ex(2, tyInt(), XZeroValue(ty = tyInt()))
  assertTrue(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), scalar))).contains("zero-value"), "an Int")
}

test "a value parameter read of the function's own value parameter verifies clean" {
  val body = ex(2, tyNat(), XValueParam(owner = sym(10), index = 1))
  assertEqual(rulesOf(oneFn(entries(), valueGenericFn(body))), "", "N read as Nat")
}

test "a value parameter read of the wrong type is reported" {
  val body = ex(2, tyInt(), XValueParam(owner = sym(10), index = 1))
  assertTrue(rulesOf(oneFn(entries(), valueGenericFn(body))).contains("value-param"), "Int is not Nat")
}

test "reading a type parameter as a value is reported" {
  val body = ex(2, tyNat(), XValueParam(owner = sym(10), index = 0))
  assertTrue(rulesOf(oneFn(entries(), valueGenericFn(body))).contains("value-param"), "T is a type parameter")
}

test "a value parameter of another declaration or out of range is reported" {
  val other = ex(2, tyNat(), XValueParam(owner = sym(11), index = 1))
  assertTrue(rulesOf(oneFn(entries(), valueGenericFn(other))).contains("value-param"), "another owner")
  val far = ex(2, tyNat(), XValueParam(owner = sym(10), index = 5))
  assertTrue(rulesOf(oneFn(entries(), valueGenericFn(far))).contains("value-param"), "out of range")
}

test "a type parameter outside its owner's scope is not closed" {
  val x = local(1, "x", tyInt(), false)
  val body = ex(2, TParam(owner = sym(99), index = 0), XLocal(local = x.id))
  val ds = oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))
  assertTrue(rulesOf(ds).contains("closed-type"), "closed-type")
}

test "a call argument of the wrong type is reported at the call" {
  val c = call(2, tyInt(), Direct(sym = sym(11), typeArgs = newList()), argsOf(str(3)))
  val x = local(1, "x", tyInt(), false)
  val ds = oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))
  assertEqual(rulesOf(ds), "call-arg-type", "rule")
  assertEqualInt(ds[0].node.id, 2, "the call node")
}

test "a generic instantiation that does not match the argument is reported" {
  val x = local(1, "x", tyInt(), false)
  val c = call(
    2,
    tyInt(),
    Direct(sym = sym(12), typeArgs = tys(tyString())),
    argsOf(ex(3, tyInt(), XLocal(local = x.id)))
  )
  assertTrue(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))).contains("call-arg-type"),
    "id[String](Int)"
  )
}

test "a wrong number of type arguments is reported" {
  val x = local(1, "x", tyInt(), false)
  val c = call(2, tyInt(), Direct(sym = sym(12), typeArgs = newList()), argsOf(ex(3, tyInt(), XLocal(local = x.id))))
  assertTrue(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))).contains("call-type-args"),
    "missing type argument"
  )
}

test "a wrong result type is reported" {
  val c = call(2, tyString(), Direct(sym = sym(11), typeArgs = newList()), argsOf(lit(3, 1i64)))
  val x = local(1, "x", tyInt(), false)
  assertTrue(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyString(), c))).contains("call-result-type"), "result")
}

test "a callee that no package defines is reported" {
  val c = call(2, tyInt(), Direct(sym = sym(77), typeArgs = newList()), argsOf(lit(3, 1i64)))
  val x = local(1, "x", tyInt(), false)
  assertTrue(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))).contains("symbol-defined"),
    "undefined callee"
  )
}

test "a local used before it is defined is reported" {
  val x = local(1, "x", tyInt(), false)
  val ghost = local(5, "ghost", tyInt(), false)
  val ds = oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), ex(2, tyInt(), XLocal(local = ghost.id))))
  assertEqual(rulesOf(ds), "local-defined", "rule")
}

test "a NodeId used twice is reported" {
  val x = local(1, "x", tyInt(), false)
  val c = call(2, tyInt(), Direct(sym = sym(11), typeArgs = newList()), argsOf(ex(2, tyInt(), XLocal(local = x.id))))
  assertTrue(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))).contains("node-unique"), "duplicate id")
}

test "if branches must have the node's type" {
  val x = local(1, "x", tyInt(), false)
  val cond = ex(2, tyBool(), XLit(lit = TLBool(value = true)))
  val body = ex(5, tyInt(), XIf(cond = cond, thenBranch = lit(3, 1i64), elseBranch = Some(str(4))))
  assertTrue(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))).contains("branch-type"), "else branch")
}

test "a branch of type Never is allowed" {
  val x = local(1, "x", tyInt(), false)
  val cond = ex(2, tyBool(), XLit(lit = TLBool(value = true)))
  val thrower = ex(4, TNever, XLit(lit = TLUnit))
  val body = ex(5, tyInt(), XIf(cond = cond, thenBranch = lit(3, 1i64), elseBranch = Some(thrower)))
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))), "", "Never fits any type")
}

test "assigning to an immutable local is reported, to a mutable one is not" {
  val x = local(1, "x", tyInt(), false)
  val place = TPlace(ty = tyInt(), kind = PlLocal(local = x.id))
  val asg = ex(2, tyUnit(), XAssign(place = place, op = AkSet, value = lit(3, 1i64)))
  val body = ex(4, tyUnit(), XBlock(stmts = newList(), tail = Some(asg)))
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyUnit(), body))), "assign-mutable", "immutable")
  val y = local(1, "y", tyInt(), true)
  val place2 = TPlace(ty = tyInt(), kind = PlLocal(local = y.id))
  val asg2 = ex(2, tyUnit(), XAssign(place = place2, op = AkSet, value = lit(3, 1i64)))
  val body2 = ex(4, tyUnit(), XBlock(stmts = newList(), tail = Some(asg2)))
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(y), tyUnit(), body2))), "", "mutable")
}

test "a closure must capture the outer locals it uses" {
  val x = local(1, "x", tyInt(), false)
  val fty = TFunc(params = newList(), ret = tyInt(), isAsync = false)
  val inner = ex(3, tyInt(), XLocal(local = x.id))
  val lam = ex(2, fty, XLambda(params = newList(), captures = newList(), body = inner))
  assertTrue(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), fty, lam))).contains("local-captured"),
    "uncaptured use"
  )
  val caps: List[Capture] = newList()
  caps.add(Capture(local = x.id, mode = CmByValue))
  val inner2 = ex(3, tyInt(), XLocal(local = x.id))
  val lam2 = ex(2, fty, XLambda(params = newList(), captures = caps, body = inner2))
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), fty, lam2))), "", "captured use")
}

test "a function body of the wrong type is reported" {
  val x = local(1, "x", tyInt(), false)
  assertTrue(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyString(), ex(2, tyInt(), XLocal(local = x.id))))).contains(
      "branch-type"
    ),
    "body vs return type"
  )
}

test "a diagnostic renders as I0003 naming the pass and the node" {
  val c = call(2, tyInt(), Direct(sym = sym(11), typeArgs = newList()), argsOf(str(3)))
  val x = local(1, "x", tyInt(), false)
  val ds = oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), c))
  val text = renderVerifyDiag("monomorphise", ds[0])
  assertTrue(text.startsWith("I0003: pass monomorphise produced an ill-formed node #2"), "prefix")
}

func stmt(n: in Int, kind: in TStmtKind): TStmt {
  TStmt(id = nid(n), span = noSourceSpan(), kind = kind)
}

func pat(n: in Int, ty: in Ty, kind: in TPatKind): TPat {
  TPat(id = nid(n), ty = ty, span = noSourceSpan(), kind = kind)
}

func stmts1(a: in TStmt): List[TStmt] {
  val xs: List[TStmt] = newList()
  xs.add(a)
  xs
}

func stmts2(a: in TStmt, b: in TStmt): List[TStmt] {
  val xs: List[TStmt] = newList()
  xs.add(a)
  xs.add(b)
  xs
}

test "a block-local is not usable after its block ends" {
  val x = local(1, "x", tyInt(), false)
  val y = local(5, "y", tyInt(), false)
  val inner = ex(
    10,
    tyUnit(),
    XBlock(stmts = stmts1(stmt(11, TsVar(decl = y, init = Some(lit(12, 1i64))))), tail = None)
  )
  val useY = ex(13, tyInt(), XLocal(local = y.id))
  val body = ex(14, tyInt(), XBlock(stmts = stmts1(stmt(15, TsExpr(expr = inner))), tail = Some(useY)))
  assertEqual(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))),
    "local-in-scope",
    "use after the block"
  )
  val useInside = ex(
    14,
    tyInt(),
    XBlock(
      stmts = stmts1(stmt(15, TsVar(decl = y, init = Some(lit(12, 1i64))))),
      tail = Some(ex(13, tyInt(), XLocal(local = y.id)))
    )
  )
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), useInside))), "", "use inside the block")
}

test "a match-arm binding is not usable after the match" {
  val x = local(1, "x", tyInt(), false)
  val n = local(5, "n", tyInt(), false)
  val arm = TArm(
    pat = pat(20, tyInt(), TpBind(decl = n, inner = None)),
    guard = None,
    body = ex(21, tyInt(), XLocal(local = n.id))
  )
  val arms: List[TArm] = newList()
  arms.add(arm)
  val m = ex(22, tyInt(), XMatch(scrutinee = ex(23, tyInt(), XLocal(local = x.id)), arms = arms, exhaustive = true))
  assertEqual(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), m))), "", "binding used in its arm")
  val after = ex(
    24,
    tyInt(),
    XBlock(stmts = stmts1(stmt(25, TsExpr(expr = m))), tail = Some(ex(26, tyInt(), XLocal(local = n.id))))
  )
  assertEqual(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), after))),
    "local-in-scope",
    "binding used after the match"
  )
}

test "a let initialiser cannot use the binding it introduces" {
  val x = local(1, "x", tyInt(), false)
  val v = local(5, "v", tyInt(), false)
  val letV = stmt(
    30,
    TsLet(
      pat = pat(31, tyInt(), TpBind(decl = v, inner = None)),
      init = ex(32, tyInt(), XLocal(local = v.id))
    )
  )
  val body = ex(33, tyInt(), XBlock(stmts = stmts1(letV), tail = Some(lit(34, 1i64))))
  assertTrue(rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))).contains("local-defined"), "val v = v")
}

test "a record pattern names fields its owner declares" {
  val x = local(1, "x", tyInt(), false)
  val rec = TNamed(sym = sym(40), args = newList())
  val fields: List[TFieldSig] = newList()
  fields.add(TFieldSig(name = "a", ty = tyInt(), mutable = false))
  val es = entries()
  es.add(
    TSymEntry(
      sym = sym(40),
      kind = TSkType,
      typeParamCount = 0,
      sig = None,
      fields = fields,
      ty = None,
      mutable = false
    )
  )
  val fp: List[TFieldPat] = newList()
  fp.add(TFieldPat(field = FieldRef(owner = sym(40), name = "b", index = 0), pat = pat(41, tyInt(), TpWild)))
  val arm = TArm(pat = pat(42, rec, TpRecord(sym = sym(40), fields = fp)), guard = None, body = lit(43, 1i64))
  val arms: List[TArm] = newList()
  arms.add(arm)
  val scrut = ex(44, rec, XConstruct(sym = sym(40), fields = newList()))
  val body = ex(45, tyInt(), XMatch(scrutinee = scrut, arms = arms, exhaustive = true))
  assertTrue(
    rulesOf(oneFn(es, fnDecl(10, 0, params1(x), tyInt(), body))).contains("field-exists"),
    "field name differs from the declaration"
  )
}

test "a constructor pattern on a case with no signature is reported" {
  val x = local(1, "x", tyInt(), false)
  val es = entries()
  es.add(
    TSymEntry(
      sym = sym(50),
      kind = TSkCase,
      typeParamCount = 0,
      sig = None,
      fields = newList(),
      ty = None,
      mutable = false
    )
  )
  val arm = TArm(pat = pat(51, tyInt(), TpCtor(sym = sym(50), args = newList())), guard = None, body = lit(52, 1i64))
  val arms: List[TArm] = newList()
  arms.add(arm)
  val body = ex(53, tyInt(), XMatch(scrutinee = ex(54, tyInt(), XLocal(local = x.id)), arms = arms, exhaustive = true))
  assertTrue(rulesOf(oneFn(es, fnDecl(10, 0, params1(x), tyInt(), body))).contains("pattern-callable"), "no signature")
}

test "a diagnostic names its function" {
  val x = local(1, "x", tyInt(), false)
  val ds = oneFn(entries(), fnDecl(10, 0, params1(x), tyString(), ex(2, tyInt(), XLocal(local = x.id))))
  assertEqualInt(ds[0].fnSym.id, 10, "the function")
  assertTrue(renderVerifyDiag("p", ds[0]).contains("(in function #10)"), "rendered")
}

func stmtsLocals(a: in LocalDecl): List[LocalDecl] {
  val xs: List[LocalDecl] = newList()
  xs.add(a)
  xs
}

// A closure's outer set is the live locals, so capturing an ended local is
// reported as undefined where the closure is created (`local-defined`), not as
// out of scope.
test "a closure cannot capture a local whose block has ended" {
  val x = local(1, "x", tyInt(), false)
  val y = local(5, "y", tyInt(), false)
  val fty = TFunc(params = newList(), ret = tyInt(), isAsync = false)
  val caps: List[Capture] = newList()
  caps.add(Capture(local = y.id, mode = CmByValue))
  val lam = ex(10, fty, XLambda(params = newList(), captures = caps, body = ex(11, tyInt(), XLocal(local = y.id))))
  val ended = ex(
    12,
    tyUnit(),
    XBlock(stmts = stmts1(stmt(13, TsVar(decl = y, init = Some(lit(14, 1i64))))), tail = None)
  )
  val body = ex(15, fty, XBlock(stmts = stmts1(stmt(16, TsExpr(expr = ended))), tail = Some(lam)))
  assertTrue(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), fty, body))).contains("local-defined"),
    "capture of an ended local"
  )
}

test "a for-loop binding is not usable after the loop" {
  val x = local(1, "x", tyInt(), false)
  val i = local(5, "i", tyInt(), false)
  val range = ex(20, tyInt(), XRange(lo = lit(26, 0i64), hi = ex(27, tyInt(), XLocal(local = x.id)), inclusive = false))
  val loop = stmt(
    21,
    TsFor(
      label = None,
      pat = pat(22, tyInt(), TpBind(decl = i, inner = None)),
      iter = range,
      body = ex(23, tyUnit(), XBlock(stmts = newList(), tail = None))
    )
  )
  val body = ex(24, tyInt(), XBlock(stmts = stmts1(loop), tail = Some(ex(25, tyInt(), XLocal(local = i.id)))))
  assertEqual(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))),
    "local-in-scope",
    "for binding after the loop"
  )
}

test "a catch binding is not usable after its clause" {
  val x = local(1, "x", tyInt(), false)
  val e = local(5, "e", TException, false)
  val clause = TCatch(
    binding = Some(e),
    exceptionType = "Err",
    body = ex(30, tyUnit(), XBlock(stmts = newList(), tail = None))
  )
  val clauses: List[TCatch] = newList()
  clauses.add(clause)
  val tryS = stmt(
    31,
    TsTry(
      body = ex(32, tyUnit(), XBlock(stmts = newList(), tail = None)),
      catches = clauses,
      finallyBody = None
    )
  )
  val useE = ex(33, TException, XLocal(local = e.id))
  val body = ex(34, TException, XBlock(stmts = stmts1(tryS), tail = Some(useE)))
  assertEqual(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), TException, body))),
    "local-in-scope",
    "catch binding after the clause"
  )
}

test "a quantifier binder is not usable after the quantifier" {
  val x = local(1, "x", tyInt(), false)
  val k = local(5, "k", tyInt(), false)
  val tru = ex(40, tyBool(), XLit(lit = TLBool(value = true)))
  val q = ex(41, tyBool(), XForall(binders = stmtsLocals(k), whereExpr = None, body = tru))
  val useK = ex(42, tyInt(), XLocal(local = k.id))
  val body = ex(43, tyInt(), XBlock(stmts = stmts1(stmt(44, TsExpr(expr = q))), tail = Some(useK)))
  assertEqual(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))),
    "local-in-scope",
    "binder after the quantifier"
  )
}

test "a scope statement binding is not usable after the scope" {
  val x = local(1, "x", tyInt(), false)
  val h = local(5, "h", tyInt(), false)
  val sc = stmt(50, TsScope(binding = Some(h), body = ex(51, tyUnit(), XBlock(stmts = newList(), tail = None))))
  val body = ex(52, tyInt(), XBlock(stmts = stmts1(sc), tail = Some(ex(53, tyInt(), XLocal(local = h.id)))))
  assertEqual(
    rulesOf(oneFn(entries(), fnDecl(10, 0, params1(x), tyInt(), body))),
    "local-in-scope",
    "scope binding after the scope"
  )
}

func boxFn(resTy: in Ty, host: in HostTypeRef): TFnDecl {
  val x = local(1, "x", tyInt(), false)
  val inner = ex(3, tyInt(), XLocal(local = x.id))
  fnDecl(10, 0, params1(x), resTy, ex(2, resTy, XConvert(kind = CvBoxToHost(host = host), inner = inner)))
}

test "a conversion to a host type has that host type; one already of it is reported" {
  val obj = HostTypeRef(name = "System.Object", args = newList())
  assertEqualInt(oneFn(entries(), boxFn(TExtern(host = obj), obj)).count, 0, "an Int boxed to object")
  assertTrue(rulesOf(oneFn(entries(), boxFn(tyInt(), obj))).contains("convert-type"), "wrong node type")
}

func covariantFn(fromTy: in Ty, toTy: in Ty): TFnDecl {
  val x = local(1, "x", fromTy, false)
  val inner = ex(3, fromTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), toTy, ex(2, toTy, XConvert(kind = CvCovariant, inner = inner)))
}

test "a covariant conversion takes a generic type to the same one at other arguments" {
  val box = SymbolId(id = 70)
  val other = SymbolId(id = 71)
  val one: List[Ty] = newList()
  one.add(tyInt())
  val two: List[Ty] = newList()
  two.add(tyString())
  assertFalse(
    rulesOf(oneFn(entries(), covariantFn(TNamed(sym = box, args = one), TNamed(sym = box, args = two)))).contains(
      "convert-type"
    ),
    "Box[Int] as Box[String] has one head"
  )
  assertTrue(
    rulesOf(oneFn(entries(), covariantFn(TNamed(sym = box, args = one), TNamed(sym = other, args = two)))).contains(
      "convert-type"
    ),
    "another declaration"
  )
  assertTrue(rulesOf(oneFn(entries(), covariantFn(tyInt(), tyString()))).contains("convert-type"), "not generic types")
}

func upcastFn(fromTy: in Ty, toTy: in Ty, iface: in SymbolId): TFnDecl {
  val x = local(1, "x", fromTy, false)
  val inner = ex(3, fromTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), toTy, ex(2, toTy, XConvert(kind = CvUpcast(iface = iface), inner = inner)))
}

test "an upcast names the interface its node's type is (D517)" {
  val iface = SymbolId(id = 72)
  val inst = SymbolId(id = 73)
  val target = TNamed(sym = SymbolId(id = 74), args = newList())
  assertFalse(
    rulesOf(oneFn(entries(), upcastFn(target, TNamed(sym = iface, args = newList()), iface))).contains("convert-type"),
    "the interface is the node's type"
  )
  assertTrue(
    rulesOf(oneFn(entries(), upcastFn(target, TNamed(sym = inst, args = newList()), iface))).contains("convert-type"),
    "the generic interface against its instance's type"
  )
  assertFalse(
    rulesOf(oneFn(entries(), upcastFn(target, TNullable(inner = TNamed(sym = inst, args = newList())), iface))).contains(
      "convert-type"
    ),
    "a node type that is not a named type is not checked"
  )
}

func callbackFn(fromTy: in Ty, toTy: in Ty): TFnDecl {
  val x = local(1, "x", fromTy, false)
  val inner = ex(3, fromTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), toTy, ex(2, toTy, XConvert(kind = CvCallback, inner = inner)))
}

func fnTy(ps: in List[Ty], ret: in Ty): Ty {
  val res: List[TParamTy] = newList()
  for p in ps {
    res.add(TParamTy(mode = TMIn, ty = p))
  }
  TFunc(params = res, ret = ret, isAsync = false)
}

test "a callback conversion adds exactly one userdata slot to a closure type" {
  val ud = TExtern(host = HostTypeRef(name = "lyric.native.NativeUserdata", args = newList()))
  val closureParams: List[Ty] = newList()
  closureParams.add(tyInt())
  val first: List[Ty] = newList()
  first.add(ud)
  first.add(tyInt())
  val noSlot: List[Ty] = newList()
  noSlot.add(tyString())
  noSlot.add(tyInt())
  assertFalse(
    rulesOf(oneFn(entries(), callbackFn(fnTy(closureParams, tyInt()), fnTy(first, tyInt())))).contains("convert-type"),
    "the slot first, as SDL3 puts it"
  )
  assertTrue(
    rulesOf(oneFn(entries(), callbackFn(fnTy(closureParams, tyInt()), fnTy(noSlot, tyInt())))).contains("convert-type"),
    "an added parameter that is not a userdata slot"
  )
  assertTrue(
    rulesOf(oneFn(entries(), callbackFn(fnTy(closureParams, tyInt()), fnTy(first, tyString())))).contains(
      "convert-type"
    ),
    "another result"
  )
}

func indexFn(idxTy: in Ty): TFnDecl {
  val x = local(1, "x", idxTy, false)
  val arr = TArray(len = ALKnown(n = 3), element = tyInt())
  val recv = ex(4, arr, XZeroValue(ty = arr))
  val idx = ex(3, idxTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), tyInt(), ex(2, tyInt(), XIndex(recv = recv, idx = idx, how = IkArray)))
}

test "a positional index must be an integer primitive of any width" {
  assertFalse(rulesOf(oneFn(entries(), indexFn(tyInt()))).contains("index-type"), "an Int index")
  assertFalse(rulesOf(oneFn(entries(), indexFn(TPrim(kind = TPLong)))).contains("index-type"), "a Long index")
  assertTrue(rulesOf(oneFn(entries(), indexFn(tyString()))).contains("index-type"), "a String index")
}

func longToNatFn(fromTy: in Ty, toTy: in Ty): TFnDecl {
  val x = local(1, "x", fromTy, false)
  val inner = ex(3, fromTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), toTy, ex(2, toTy, XConvert(kind = CvLongToNat, inner = inner)))
}

test "a Long to Nat conversion takes a Long to a Nat only" {
  val nat = TPrim(kind = TPNat)
  val long = TPrim(kind = TPLong)
  assertFalse(rulesOf(oneFn(entries(), longToNatFn(long, nat))).contains("convert-type"), "Long to Nat")
  assertTrue(rulesOf(oneFn(entries(), longToNatFn(tyInt(), nat))).contains("convert-type"), "Int to Nat")
  assertTrue(rulesOf(oneFn(entries(), longToNatFn(long, tyInt()))).contains("convert-type"), "Long to Int")
}

func userdataSlotFn(fromTy: in Ty, toTy: in Ty): TFnDecl {
  val x = local(1, "x", fromTy, false)
  val inner = ex(3, fromTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), toTy, ex(2, toTy, XConvert(kind = CvUserdataSlot, inner = inner)))
}

test "a userdata slot conversion takes one spelling of the slot to the other only" {
  val noArgs: List[Ty] = newList()
  val byteArg: List[Ty] = newList()
  byteArg.add(TPrim(kind = TPByte))
  val userdata = TExtern(host = HostTypeRef(name = "lyric.native.NativeUserdata", args = noArgs))
  val bytePtr = TExtern(host = HostTypeRef(name = "lyric.native.NativePtr`1", args = byteArg))
  assertFalse(
    rulesOf(oneFn(entries(), userdataSlotFn(bytePtr, userdata))).contains("convert-type"),
    "NativePtr[Byte] to NativeUserdata"
  )
  assertFalse(
    rulesOf(oneFn(entries(), userdataSlotFn(userdata, bytePtr))).contains("convert-type"),
    "NativeUserdata to NativePtr[Byte]"
  )
  assertTrue(
    rulesOf(oneFn(entries(), userdataSlotFn(tyInt(), userdata))).contains("convert-type"),
    "an Int is not a slot"
  )
  assertTrue(rulesOf(oneFn(entries(), userdataSlotFn(bytePtr, tyInt()))).contains("convert-type"), "not to an Int")
}

func neverFnFn(fromTy: in Ty, toTy: in Ty): TFnDecl {
  val x = local(1, "x", fromTy, false)
  val inner = ex(3, fromTy, XLocal(local = x.id))
  fnDecl(10, 0, params1(x), toTy, ex(2, toTy, XConvert(kind = CvNeverFn, inner = inner)))
}

test "a Never function used as a function of another result keeps its parameters" {
  val ps: List[Ty] = newList()
  ps.add(tyInt())
  val other: List[Ty] = newList()
  other.add(tyString())
  val unit = TPrim(kind = TPUnit)
  assertFalse(
    rulesOf(oneFn(entries(), neverFnFn(fnTy(ps, TNever), fnTy(ps, unit)))).contains("convert-type"),
    "same parameters"
  )
  assertFalse(
    rulesOf(oneFn(entries(), neverFnFn(fnTy(ps, TNever), fnTy(ps, tyInt())))).contains("convert-type"),
    "an Int result"
  )
  assertTrue(
    rulesOf(oneFn(entries(), neverFnFn(fnTy(ps, TNever), fnTy(other, unit)))).contains("convert-type"),
    "other parameters"
  )
  assertTrue(
    rulesOf(oneFn(entries(), neverFnFn(fnTy(ps, tyInt()), fnTy(ps, unit)))).contains("convert-type"),
    "a result that is not Never"
  )
}

func hostCallFn(omitted: in Int): TFnDecl {
  val x = local(1, "x", tyInt(), false)
  val host = HostTypeRef(name = "System.Math", args = newList())
  val ps: List[TParamTy] = newList()
  ps.add(TParamTy(mode = TMIn, ty = tyInt()))
  ps.add(TParamTy(mode = TMIn, ty = tyInt()))
  ps.add(TParamTy(mode = TMIn, ty = tyInt()))
  val member = HostMemberRef(
    owner = host,
    name = "Pad",
    kind = HMMethod,
    isStatic = true,
    params = ps,
    ret = tyInt(),
    omitted = omitted
  )
  val args: List[TArg] = newList()
  args.add(TArgIn(value = ex(3, tyInt(), XLocal(local = x.id))))
  if omitted < 2 {
    args.add(TArgIn(value = lit(4, 0)))
  }
  fnDecl(10, 0, params1(x), tyInt(), call(2, tyInt(), Extern(member = member), args))
}

test "a host call may omit trailing parameters; a count outside the signature is reported" {
  assertEqualInt(oneFn(entries(), hostCallFn(2)).count, 0, "two of three parameters omitted")
  assertTrue(rulesOf(oneFn(entries(), hostCallFn(5))).contains("host-omitted"), "more omitted than parameters")
  assertTrue(rulesOf(oneFn(entries(), hostCallFn(-1))).contains("host-omitted"), "a negative count")
}

// #7791: an impl block names a defined interface, its target and arguments are closed over its own parameters,
// and each member it lists is declared by the package.
func implOf(blockSym: in Int, iface: in Int, members: in List[SymbolId], ifaceArg: in Ty): TImplDecl {
  val args: List[Ty] = newList()
  args.add(ifaceArg)
  TImplDecl(
    sym = sym(blockSym),
    typeParams = newList(),
    target = tyInt(),
    iface = sym(iface),
    ifaceArgs = args,
    members = members,
    span = noSourceSpan()
  )
}

test "an impl whose members are declared verifies; a missing member and an unclosed argument do not (#7791)" {
  val es = entries()
  es.add(
    TSymEntry(
      sym = sym(20),
      kind = TSkType,
      typeParamCount = 1,
      sig = None,
      fields = newList(),
      ty = None,
      mutable = false
    )
  )
  val fns: List[TFnDecl] = newList()
  fns.add(identityInt())
  val ok: List[SymbolId] = newList()
  ok.add(sym(10))
  val good: List[TImplDecl] = newList()
  good.add(implOf(30, 20, ok, tyInt()))
  val pkgOk = TPackage(name = "P", symbols = es, funcs = fns, impls = good)
  assertEqualInt(verifyPackage(pkgOk, newList()).count, 0, "a closed impl with a declared member")
  val gone: List[SymbolId] = newList()
  gone.add(sym(99))
  val missing: List[TImplDecl] = newList()
  missing.add(implOf(30, 20, gone, tyInt()))
  val pkgMissing = TPackage(name = "P", symbols = es, funcs = fns, impls = missing)
  assertEqual(rulesOf(verifyPackage(pkgMissing, newList())), "impl-member", "an undeclared member")
  val open: List[TImplDecl] = newList()
  open.add(implOf(30, 20, ok, TParam(owner = sym(31), index = 0)))
  val pkgOpen = TPackage(name = "P", symbols = es, funcs = fns, impls = open)
  assertEqual(rulesOf(verifyPackage(pkgOpen, newList())), "closed-type", "an argument over another owner's parameter")
}

func moduleValOf(s: in Int, ty: in Ty, init: in TExpr): TModuleVal {
  TModuleVal(sym = sym(s), name = "V", ty = ty, isConst = false, isPub = false, init = init, span = noSourceSpan())
}

test "a module value's initialiser is verified as a body of the value's type (D1035)" {
  val es: List[TSymEntry] = newList()
  es.add(
    TSymEntry(
      sym = sym(40),
      kind = TSkVal,
      typeParamCount = 0,
      sig = None,
      fields = newList(),
      ty = Some(tyInt()),
      mutable = false
    )
  )
  val fns: List[TFnDecl] = newList()
  val good: List[TModuleVal] = newList()
  good.add(moduleValOf(40, tyInt(), lit(1, 7i64)))
  val pkgOk = TPackage(name = "P", symbols = es, funcs = fns, vals = good)
  assertEqualInt(verifyPackage(pkgOk, newList()).count, 0, "an Int initialiser of an Int value")
  val bad: List[TModuleVal] = newList()
  bad.add(moduleValOf(40, tyString(), lit(1, 7i64)))
  val pkgBad = TPackage(name = "P", symbols = es, funcs = fns, vals = bad)
  assertTrue(verifyPackage(pkgBad, newList()).count > 0, "an Int initialiser of a String value is rejected")
  val unknown: List[TModuleVal] = newList()
  unknown.add(moduleValOf(41, tyInt(), lit(1, 7i64)))
  val pkgUnknown = TPackage(name = "P", symbols = es, funcs = fns, vals = unknown)
  assertTrue(verifyPackage(pkgUnknown, newList()).count > 0, "a value with no symbol entry is rejected")
}

func generatorEntries(): List[TSymEntry] {
  val es = entries()
  es.add(funcEntry(13, TSig(typeParamCount = 0, params = newList(), ret = tyInt(), isAsync = true, isGenerator = true)))
  es
}

func genCall(n: in Int): TExpr {
  call(n, tyInt(), Direct(sym = sym(13), typeArgs = newList()), newList())
}

func forOver(iter: in TExpr, id: in Int): TFnDecl {
  val body = ex(
    id,
    tyUnit(),
    XBlock(
      stmts = stmts1(
        stmt(
          id + 1,
          TsFor(
            label = None,
            pat = pat(id + 2, tyInt(), TpWild),
            iter = iter,
            body = ex(id + 3, tyUnit(), XBlock(stmts = newList(), tail = None))
          )
        )
      ),
      tail = None
    )
  )
  fnDecl(10, 0, newList(), tyUnit(), body)
}

test "a generator's call is the iterable of a for and stands nowhere else (D1038)" {
  assertEqualInt(oneFn(generatorEntries(), forOver(genCall(20), 30)).count, 0, "a for over a generator's call")
  val outside = fnDecl(10, 0, newList(), tyInt(), genCall(40))
  assertEqual(rulesOf(oneFn(generatorEntries(), outside)), "generator-call", "a generator's call as a value")
  assertEqual(
    rulesOf(oneFn(generatorEntries(), forOver(lit(50, 3i64), 60))),
    "for-iterable",
    "a for over an Int that is not a generator's call"
  )
}

func markerBound(): Ty {
  TNamed(sym = sym(900), args = newList())
}

test "a marker bound (a symbol with no declaration) is accepted in a type parameter's bounds and nowhere else (D1310)" {
  val x = local(1, "x", tyInt(), false)
  val base = fnDecl(10, 1, params1(x), tyInt(), ex(2, tyInt(), XLocal(local = x.id)))
  val tp = TTypeParam(name = "T", bounds = tys(markerBound()), valueTy = None)
  val tps: List[TTypeParam] = newList()
  tps.add(tp)
  assertEqual(
    rulesOf(oneFn(entries(), base.copy(typeParams = tps))),
    "",
    "a bound is a symbol the bundle need not declare"
  )
  val y = local(1, "y", markerBound(), false)
  val leaked = fnDecl(10, 0, params1(y), markerBound(), ex(2, markerBound(), XLocal(local = y.id)))
  assertTrue(rulesOf(oneFn(entries(), leaked)).contains("symbol-defined"), "a parameter of a marker type is reported")
}

// ── Declarations (#8894) ───────────────────────────────────────────────────
func fieldDecl(name: in String, ty: in Ty): TFieldDecl {
  TFieldDecl(name = name, ty = ty, mutable = false, hasDefault = false)
}

func typeSym(s: in Int, tp: in Int, fields: in List[TFieldSig]): TSymEntry {
  TSymEntry(sym = sym(s), kind = TSkType, typeParamCount = tp, sig = None, fields = fields, ty = None, mutable = false)
}

func fieldSig(name: in String, ty: in Ty): TFieldSig {
  TFieldSig(name = name, ty = ty, mutable = false)
}

/// The entries of `record R[T] { a: T, b: Int }` (50), `union U { case K(n: Int) }` (51, 52) and `interface I` (53).
func declEntries(): List[TSymEntry] {
  val es: List[TSymEntry] = newList()
  val fs: List[TFieldSig] = newList()
  fs.add(fieldSig("a", TParam(owner = sym(50), index = 0)))
  fs.add(fieldSig("b", tyInt()))
  es.add(typeSym(50, 1, fs))
  es.add(typeSym(51, 0, newList()))
  val payload: List[TFieldSig] = newList()
  payload.add(fieldSig("n", tyInt()))
  val ps: List[TParamTy] = newList()
  ps.add(pty(tyInt()))
  es.add(
    TSymEntry(
      sym = sym(52),
      kind = TSkCase,
      typeParamCount = 0,
      sig = Some(sigOf(0, ps, TNamed(sym = sym(51), args = newList()))),
      fields = payload,
      ty = None,
      mutable = false
    )
  )
  es.add(typeSym(53, 0, newList()))
  es
}

func declOf(s: in Int, name: in String, kind: in TTypeKind): TTypeDecl {
  TTypeDecl(
    sym = sym(s),
    name = name,
    kind = kind,
    typeParams = newList(),
    fields = newList(),
    cases = newList(),
    members = newList(),
    derives = newList(),
    isExported = false
  )
}

func recordDecl(first: in String, second: in String): TTypeDecl {
  val tps: List[TTypeParam] = newList()
  tps.add(TTypeParam(name = "T", bounds = newList(), valueTy = None))
  val fs: List[TFieldDecl] = newList()
  fs.add(fieldDecl(first, TParam(owner = sym(50), index = 0)))
  fs.add(fieldDecl(second, tyInt()))
  declOf(50, "R", TdRecord(isExposed = false, isRef = false, isForeign = false)).copy(typeParams = tps, fields = fs)
}

func caseDecl(s: in Int, name: in String, field: in String): TCaseDecl {
  val fs: List[TFieldDecl] = newList()
  fs.add(fieldDecl(field, tyInt()))
  TCaseDecl(sym = sym(s), name = name, fields = fs)
}

func memberDecl(s: in Int, name: in String, ownParams: in Int, ret: in Ty): TMemberDecl {
  val tps: List[TTypeParam] = newList()
  var i = 0
  while i < ownParams {
    tps.add(TTypeParam(name = "U", bounds = newList(), valueTy = None))
    i = i + 1
  }
  TMemberDecl(
    sym = sym(s),
    name = name,
    typeParams = tps,
    params = newList(),
    ret = ret,
    isAsync = false,
    hasBody = false,
    isEntry = false
  )
}

func declRules(ds: in List[TTypeDecl]): String {
  rulesOf(verifyPackage(TPackage(name = "P", symbols = declEntries(), funcs = newList(), types = ds), newList()))
}

func oneDecl(d: in TTypeDecl): String {
  val ds: List[TTypeDecl] = newList()
  ds.add(d)
  declRules(ds)
}

test "a declaration agrees with its symbol's fields, in name, type and order (#8894)" {
  assertEqual(oneDecl(recordDecl("a", "b")), "", "the entry's fields")
  assertEqual(oneDecl(recordDecl("b", "a")), "field-order,field-order", "the fields swapped")
  assertEqual(oneDecl(recordDecl("a", "a")), "field-unique,field-order", "a name twice")
  val short: List[TFieldDecl] = newList()
  short.add(fieldDecl("a", TParam(owner = sym(50), index = 0)))
  assertEqual(oneDecl(recordDecl("a", "b").copy(fields = short)), "field-order", "a field missing")
  val twice: List[TTypeDecl] = newList()
  twice.add(recordDecl("a", "b"))
  twice.add(recordDecl("a", "b"))
  assertEqual(declRules(twice), "type-decl-unique", "one type declared twice")
  assertEqual(oneDecl(declOf(99, "Gone", TdUnion)), "symbol-defined", "a type with no symbol")
  assertEqual(oneDecl(declOf(52, "K", TdUnion)), "type-decl-kind", "a symbol that is no type")
}

test "a union's cases are cases of it, each with its symbol's payload (#8894)" {
  val good: List[TCaseDecl] = newList()
  good.add(caseDecl(52, "K", "n"))
  assertEqual(oneDecl(declOf(51, "U", TdUnion).copy(cases = good)), "", "its case")
  val renamed: List[TCaseDecl] = newList()
  renamed.add(caseDecl(52, "K", "m"))
  assertEqual(oneDecl(declOf(51, "U", TdUnion).copy(cases = renamed)), "field-order", "another payload name")
  val twice: List[TCaseDecl] = newList()
  twice.add(caseDecl(52, "K", "n"))
  twice.add(caseDecl(52, "K", "n"))
  assertEqual(oneDecl(declOf(51, "U", TdUnion).copy(cases = twice)), "case-unique", "a case twice")
  assertEqual(oneDecl(declOf(53, "I", TdUnion).copy(cases = good)), "case-owner", "a case of another union")
  assertEqual(oneDecl(declOf(51, "U", TdInterface).copy(cases = good)), "type-decl-shape", "an interface with cases")
}

test "a member's types are over its type's parameters and its own (#8894)" {
  val ms: List[TMemberDecl] = newList()
  ms.add(memberDecl(60, "ofType", 0, TParam(owner = sym(50), index = 0)))
  ms.add(memberDecl(61, "ofItself", 1, TParam(owner = sym(61), index = 0)))
  ms.add(memberDecl(62, "self", 0, tySelfOf(sym(50))))
  assertEqual(oneDecl(recordDecl("a", "b").copy(members = ms)), "", "both owners and Self")
  val stray: List[TMemberDecl] = newList()
  stray.add(memberDecl(60, "other", 1, TParam(owner = sym(61), index = 0)))
  assertEqual(oneDecl(recordDecl("a", "b").copy(members = stray)), "closed-type", "another member's parameter")
  val past: List[TMemberDecl] = newList()
  past.add(memberDecl(60, "past", 0, TParam(owner = sym(50), index = 1)))
  assertEqual(oneDecl(recordDecl("a", "b").copy(members = past)), "closed-type", "a parameter the type does not have")
  val unknown: List[TMemberDecl] = newList()
  unknown.add(memberDecl(60, "unknown", 0, TNamed(sym = sym(98), args = newList())))
  assertEqual(oneDecl(declOf(53, "I", TdInterface).copy(members = unknown)), "symbol-defined", "an undefined type")
}

test "an extern func has a symbol and closed types, and a config field is declared once (#8894)" {
  val good = TExternFuncDecl(
    sym = sym(70),
    name = "f",
    symbol = "c_f",
    params = newList(),
    ret = tyInt(),
    libraries = newList(),
    wasmImport = None
  )
  val fns: List[TExternFuncDecl] = newList()
  fns.add(good)
  fns.add(good.copy(sym = sym(71), symbol = ""))
  fns.add(good.copy(sym = sym(72), ret = TNamed(sym = sym(98), args = newList())))
  fns.add(good)
  val fields: List[TConfigField] = newList()
  fields.add(TConfigField(sym = sym(80), name = "port", ty = tyInt(), dflt = None))
  fields.add(TConfigField(sym = sym(80), name = "port", ty = tyInt(), dflt = None))
  val cfgs: List[TConfigDecl] = newList()
  cfgs.add(TConfigDecl(name = "Settings", fields = fields))
  val pkg = TPackage(name = "P", symbols = declEntries(), funcs = newList(), externFuncs = fns, configs = cfgs)
  assertEqual(
    rulesOf(verifyPackage(pkg, newList())),
    "extern-func-symbol,symbol-defined,extern-func-unique,config-field-unique",
    "one report per fault"
  )
}
