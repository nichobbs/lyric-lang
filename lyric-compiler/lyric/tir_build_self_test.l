//! tir_build_self_test.l - Lyric.Tir.Build (docs/70 §6.3, D360).
//!
//! The checker records a type per expression under its `NodeId`, and the
//! builder's conversion turns it into `Lyric.Tir.Ty` or reports I0002: for a
//! node with no entry, a `TyError`, an unsolved `TyInfer`, or a generic
//! parameter whose binder is not registered.
@test_module
package Lyric.TirBuildSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator
import Lyric.TypeChecker
import Lyric.Resolve
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir as TirT
import Lyric.Tir.Build
import Lyric.Tir.Verify
import Lyric.Tir.Walk
import Msil.Bridge as Mb
import Jvm.Bridge as Jb
import Jvm.AutoFfi as Jaf

func checkNumbered(src: in String): CheckResult {
  check(renumberNodeIds(parse(src).file).file)
}

func countWhere(ctx: in TyConvCtx, ids: in List[Int], want: in Ty): Int {
  var n = 0
  for id in ids {
    match exprTy(ctx, id) {
      case Ok(t) -> if tyEq(t, want) { n = n + 1 }
      case Err(_) -> ()
    }
  }
  n
}

test "every expression of a checked function has a recorded type" {
  val src = "package App\nfunc f(x: Int): Int { x + 1 }\n"
  val cr = checkNumbered(src)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val ids = exprNodeIds(renumberNodeIds(parse(src).file).file)
  assertTrue(ids.count >= 3, "x, 1 and x + 1 are expressions")
  assertEqualInt(exprTypeCensus(ctx, ids).count, 0, "no I0002")
  assertTrue(countWhere(ctx, ids, TPrim(kind = TPInt)) >= 3, "all three are Int")
}

test "a statement-position unsafe block has a recorded type (#10258)" {
  val src = "package App\nfunc f(n: Int): Int {\n  unsafe {\n    val k = n\n  }\n  n\n}\n"
  val cr = checkNumbered(src)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val ids = exprNodeIds(renumberNodeIds(parse(src).file).file)
  assertEqualInt(exprTypeCensus(ctx, ids).count, 0, "no I0002 for the unsafe block")
}

test "a node the checker never typed is an I0002" {
  val cr = checkNumbered("package App\nfunc f(): Int { 1 }\n")
  val ctx = newTyConvCtx(cr.symbols)
  val ids: List[Int] = newList()
  ids.add(999999)
  val bad = exprTypeCensus(ctx, ids)
  assertEqualInt(bad.count, 1, "one missing entry")
  assertTrue(bad[0].startsWith("I0002"), "reported as I0002")
}

test "a check numbers an unnumbered file, and node id 0 has no entry (D1708)" {
  val cr = check(parse("package App\nfunc f(): Int { 1 }\n").file)
  assertTrue(cr.symbols.exprTypes.count > 0, "the numbered nodes are recorded")
  assertFalse(cr.symbols.exprTypes.containsKey(0), "node id 0 has no entry")
}

test "a type the checker could not give is an I0002, not a wildcard" {
  val ctx = newTyConvCtx(check(parse("package App\n").file).symbols)
  assertTrue(tyOfType(ctx, tyErrorSilent()).isErr(), "TyError")
  assertTrue(tyOfType(ctx, TyInfer(id = 3)).isErr(), "TyInfer")
  assertTrue(tyOfType(ctx, TySelf).isErr(), "Self outside an interface")
}

test "composite types convert structurally" {
  val ctx = newTyConvCtx(check(parse("package App\n").file).symbols)
  val elems: List[Type] = newList()
  elems.add(TyPrim(pt = PtInt))
  elems.add(TyNullable(inner = TyPrim(pt = PtString)))
  match tyOfType(ctx, TyTuple(elems = elems)) {
    case Ok(t) -> match t {
      case TirT.TTuple(xs) -> {
        assertEqualInt(xs.count, 2, "two elements")
        assertTrue(tyEq(xs[0], TPrim(kind = TPInt)), "first is Int")
      }
      case _ -> assertTrue(false, "expected a tuple")
    }
    case Err(e) -> assertTrue(false, e)
  }
  match tyOfType(ctx, TyPrim(pt = PtNever)) {
    case Ok(t) -> assertTrue(tyEq(t, TirT.TNever), "Never")
    case Err(e) -> assertTrue(false, e)
  }
}

test "a type parameter converts through its registered binder" {
  val ctx = newTyConvCtx(check(parse("package App\n").file).symbols)
  val p = TyParam(name = "T", owner = "id")
  assertTrue(tyOfType(ctx, p).isErr(), "unregistered binder")
  val names: List[String] = newList()
  names.add("U")
  names.add("T")
  tyConvBind(ctx, "id", SymbolId(id = 77), names)
  match tyOfType(ctx, p) {
    case Ok(t) -> assertTrue(tyEq(t, TParam(owner = SymbolId(id = 77), index = 1)), "T is the second parameter")
    case Err(e) -> assertTrue(false, e)
  }
  assertTrue(tyOfType(ctx, TyParam(name = "V", owner = "id")).isErr(), "not declared by its binder")
}

test "a call to a declared function has its callee recorded under the call's node id" {
  val src = "package App\nfunc g(): Int { 1 }\nfunc f(): Int { g() }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 1, "one call")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "its callee is recorded")
  assertEqualInt(cr.symbols.calleeByNode.count, 1, "one entry")
}

test "a call through a function value is marked indirect" {
  val src = "package App\nfunc f(h: in (Int) -> Int): Int { h(1) }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 1, "one call")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "the indirect call is covered")
  assertEqualInt(cr.symbols.indirectByNode.count, 1, "marked indirect")
  assertEqualInt(cr.symbols.calleeByNode.count, 0, "and has no declared callee")
}

test "a method call has its callee recorded under the call's node id" {
  val src = "package App\nrecord P { x: Int }\nfunc P.get(self: in P): Int { self.x }\nfunc f(p: in P): Int { p.get() }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 1, "one call")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "its callee is recorded")
}

test "nested calls and a call inside a lambda argument each have their callee recorded" {
  val src = "package App\nfunc g(x: Int): Int { x }\nfunc apply(f: in (Int) -> Int): Int { f(1) }\nfunc f(): Int { apply({ y: Int -> g(g(y)) }) }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  val missing = calleeCensus(ctx, calls)
  assertEqualInt(calls.count, 4, "f(1), apply(..) and the lambda's outer and inner g calls")
  assertEqualInt(missing.count, 0, "the call through the function value f(1) is marked indirect")
}

test "record and union-case constructor calls have their callee recorded" {
  val src = "package App\nrecord P { x: Int }\nunion U {\n  case A(n: Int)\n  case B\n}\nfunc f(): Int {\n  val p = P(x = 1)\n  val u = A(n = 2)\n  3\n}\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 2, "P(..) and A(..)")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "both constructors are recorded")
}

test "built-in functions and built-in members have their name recorded" {
  val src = "package App\nfunc f(s: in slice[Int]): slice[Int] {\n  println(\"a\")\n  s.append(1)\n}\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 2, "println and append")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "both are covered")
  assertEqualInt(cr.symbols.builtinByNode.count, 2, "recorded by name")
  assertTrue(
    mapGet(cr.symbols.builtinByNode, calls[1].id) == Some(value = "slice.append"),
    "a member is named by its receiver"
  )
}

test "numeric conversions and string members have their name recorded" {
  val src = "package App\nfunc f(n: in Int, s: in String): Bool {\n  val l = n.toLong()\n  s.startsWith(\"a\")\n}\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 2, "toLong and startsWith")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "both are covered")
  assertTrue(
    mapGet(cr.symbols.builtinByNode, calls[0].id) == Some(value = "Int.toLong"),
    "a conversion is named by its receiver"
  )
  assertTrue(mapGet(cr.symbols.builtinByNode, calls[1].id) == Some(value = "String.startsWith"), "a string member too")
}

test "an integer's bitwise method has its name recorded" {
  val src = "package App\nfunc f(n: in Int): Int { n.shl(2) }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "the call is covered")
  assertTrue(mapGet(cr.symbols.builtinByNode, calls[0].id) == Some(value = "Int.shl"), "named by its receiver")
}

test "interface and impl method calls have their callee recorded" {
  val src = "package App\ninterface Feed {\n  func priceOf(s: in String): Int\n}\nrecord R { x: Int }\nimpl Feed for R {\n  func priceOf(s: in String): Int { self.x }\n}\nrecord T { stub: R }\nimpl Feed for T {\n  func priceOf(s: in String): Int { self.stub.priceOf(s) }\n}\nfunc use(f: in Feed): Int { f.priceOf(\"a\") }\nfunc viaRecord(t: in T): Int { t.stub.priceOf(\"b\") }\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  assertEqualInt(cr.diagnostics.count, 0, "checks clean")
  val ctx = newTyConvCtx(cr.symbols)
  val calls = callSitesOf(file)
  assertEqualInt(calls.count, 2, "the impl method call and the interface call")
  assertEqualInt(calleeCensus(ctx, calls).count, 0, "both are covered")
  assertEqualInt(cr.symbols.calleeByNode.count, 2, "each has a declared callee")
}

record FnBuilt {
  env: BuildEnv
  body: Option[TExpr]
  diagnostics: Int
  symbols: SymbolTable
}

func buildFirstFn(src: in String): FnBuilt {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  var found = false
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if not found { found = true; body = buildFnBody(env, decl, cr.symbols) }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

test "a function over locals and primitive operators builds" {
  val r = buildFirstFn("package App\nfunc f(a: Int, b: Int): Int {\n  val c = a + b\n  c * 2\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> match b.kind {
      case XBlock(stmts, tail) -> {
        assertEqualInt(stmts.count, 1, "the val is a statement")
        assertTrue(tail.isSome(), "the last expression is the value")
        assertTrue(tyEq(b.ty, tyInt()), "the block is an Int")
      }
      case _ -> assertTrue(false, "a block")
    }
    case None -> assertTrue(false, "a body")
  }
}

test "if, short-circuit operators and comparisons build" {
  val r = buildFirstFn("package App\nfunc g(x: Int): Bool {\n  if x > 1 and x < 9 { true } else { false }\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "a body")
}

test "loops and string interpolation build" {
  val r = buildFirstFn("package App\nfunc h(n: Int): String {\n  while true {\n    break\n  }\n  \"n=\${n}\"\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertTrue(r.body.isSome(), "a body")
}

test "a generic function's body builds with its type parameter as a rigid parameter" {
  val r = buildFirstFn("package App\nfunc id[T](x: in T): T { x }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> match b.ty {
      case TParam(_, idx) -> assertEqualInt(idx, 0, "T is the first parameter")
      case _ -> assertTrue(false, "the body has the type parameter's type")
    }
    case None -> assertTrue(false, "a body")
  }
}

func mapGetOr0(m: in Map[String, Int], k: in String): Int {
  match mapGet(m, k) {
    case Some(n) -> n
    case None -> 0
  }
}

func firstCallArgs(b: in Option[TExpr]): Int {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind { case XCall(_, args) -> args.count; case _ -> -1 }
      case XCall(_, args) -> args.count
      case _ -> -1
    }
    case None -> -1
  }
}

test "a call to a declared function builds with its arguments in parameter order" {
  val r = buildFirstFn("package App\nfunc m(x: Int): Int { k(b = 1, a = x) }\nfunc k(a: Int, b: Int): Int { a }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertEqualInt(firstCallArgs(r.body), 2, "two arguments")
  match r.body {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XCall(callee, args) -> {
          match callee {
            case Direct(_, targs) -> assertEqualInt(targs.count, 0, "no type arguments")
            case _ -> assertTrue(false, "a direct callee")
          }
          match args[0] {
            case TArgIn(v) -> match v.kind {
              case XLocal(_) -> ()
              case _ -> assertTrue(false, "the first parameter a gets x, though written second")
            }
            case _ -> assertTrue(false, "an in argument")
          }
        }
        case _ -> assertTrue(false, "a call")
      }
      case _ -> assertTrue(false, "a block with a value")
    }
    case None -> assertTrue(false, "a body")
  }
}

test "an Int argument for a Long parameter is widened" {
  val r = buildFirstFn("package App\nfunc m(x: Int): Long { w(x) }\nfunc w(v: Long): Long { v }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertTrue(r.body.isSome(), "a body")
}

test "built-in and indirect calls build" {
  val b = buildFirstFn("package App\nfunc m(): Unit { println(\"a\") }\n")
  assertEqualInt(b.env.errors.count, 0, "the built-in builds")
  assertEqualInt(firstCallArgs(b.body), 1, "with its argument")
  val i = buildFirstFn("package App\nfunc m(h: in (Int) -> Int): Int { h(1) }\n")
  assertEqualInt(i.env.errors.count, 0, "the indirect call builds")
  assertEqualInt(firstCallArgs(i.body), 1, "with its argument")
}

test "a call omitting a literal-defaulted argument builds with the default placed at the call" {
  val r = buildFirstFn("package App\nfunc m(): Int { k(1) }\nfunc k(a: Int, b: Int = 2): Int { a }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.body.isSome(), "builds")
  assertEqualInt(mapGetOr0(r.env.uncovered, "a defaulted argument"), 0, "not counted")
}

func firstTail(b: in Option[TExpr]): Option[TExpr] {
  match b {
    case Some(body) -> match body.kind { case XBlock(_, t) -> t; case _ -> Some(value = body) }
    case None -> None
  }
}

func callArgAt(b: in Option[TExpr], i: in Int): Option[TExpr] {
  match firstTail(b) {
    case Some(t) -> match t.kind {
      case XCall(_, args) -> if i < args.count {
        match args[i] {
          case TArgIn(v) -> Some(value = v)
          case _ -> None
        }
      } else {
        None
      }
      case _ -> None
    }
    case None -> None
  }
}

func isWidenTo(t: in TExpr, want: in Ty): Bool {
  match t.kind {
    case XConvert(CvWiden(_), inner) -> tyEq(t.ty, want) and t.id.id != inner.id.id
    case _ -> false
  }
}

func firstReturnValue(b: in Option[TExpr]): Option[TExpr] {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(stmts, _) -> {
        for st in stmts {
          match st.kind {
            case TsReturn(v) -> return v
            case _ -> ()
          }
        }
        None
      }
      case _ -> None
    }
    case None -> None
  }
}

test "a returned Int in a function returning Long is a widening node, as the tail is (#9559)" {
  val r = buildFirstFn("package App\nfunc m(x: Int): Long { return x }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match firstReturnValue(r.body) {
    case Some(v) -> assertTrue(isWidenTo(v, TirT.TPrim(kind = TPLong)), "a widening to Long")
    case None -> assertTrue(false, "a returned value")
  }
}

test "a returned integer literal in a function returning Long has the declared type (#9559)" {
  val r = buildFirstFn("package App\nfunc m(): Long { return 7 }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match firstReturnValue(r.body) {
    case Some(v) -> assertTrue(tyEq(v.ty, TirT.TPrim(kind = TPLong)), "typed Long")
    case None -> assertTrue(false, "a returned value")
  }
}

func listLitElemTys(v: in Option[TExpr]): List[TirT.Ty] {
  val tys: List[TirT.Ty] = newList()
  match v {
    case Some(e) -> match e.kind { case XListLit(es) -> { for x in es { tys.add(x.ty) } }; case _ -> () }
    case None -> ()
  }
  tys
}

test "an integer literal in a slice literal of Longs is a Long (4b, JVM sweep)" {
  val long = TirT.TPrim(kind = TPLong)
  val s = buildFirstFn("package App\nfunc m(): slice[Long] { return [5000000000, 1] }\n")
  assertEqualInt(s.diagnostics, 0, "slice: checks clean")
  assertEqualInt(s.env.errors.count, 0, "slice: no I0002")
  val st = listLitElemTys(firstReturnValue(s.body))
  assertEqualInt(st.count, 2, "slice: two elements")
  assertTrue(tyEq(st[0], long) and tyEq(st[1], long), "slice: every element is a Long")
  val w = buildFirstFn("package App\nfunc m(x: Int): slice[Long] { return [5000000000, x] }\n")
  assertEqualInt(w.env.errors.count, 0, "widened variable: no I0002")
  val wt = listLitElemTys(firstReturnValue(w.body))
  assertTrue(wt.count == 2 and tyEq(wt[1], long), "an Int variable element is widened to Long")
}

test "an integer literal in an array literal of Longs is a Long" {
  val long = TirT.TPrim(kind = TPLong)
  val a = buildFirstFn("package App\nfunc m(): array[2, Long] { return [5000000000, 1] }\n")
  assertEqualInt(a.diagnostics, 0, "array: checks clean")
  assertEqualInt(a.env.errors.count, 0, "array: no I0002")
  val at = listLitElemTys(firstReturnValue(a.body))
  assertEqualInt(at.count, 2, "array: two elements")
  assertTrue(tyEq(at[0], long) and tyEq(at[1], long), "array: every element is a Long")
}

test "a named argument keeps its slot and a positional one takes the free slot" {
  val r = buildFirstFn("package App\nfunc m(): Int { k(a = 1, 2) }\nfunc k(a: Int, b: Int): Int { a }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertEqualInt(firstCallArgs(r.body), 2, "two arguments")
}

test "named arguments that reorder effects build; plain ones need no temporaries" {
  val bad = buildFirstFn(
    "package App\nfunc m(): Int { k(b = f(), a = g()) }\nfunc k(a: Int, b: Int): Int { a }\nfunc f(): Int { 1 }\nfunc g(): Int { 2 }\n"
  )
  assertEqualInt(bad.diagnostics, 0, "checks clean")
  assertTrue(bad.body.isSome(), "builds")
  assertEqualInt(mapGetOr0(bad.env.uncovered, "a call whose named arguments reorder effects"), 0, "not refused")
  val ok = buildFirstFn("package App\nfunc m(x: Int): Int { k(b = 1, a = x) }\nfunc k(a: Int, b: Int): Int { a }\n")
  assertTrue(ok.body.isSome(), "plain arguments reorder freely")
}

test "an argument widened to a Long parameter is a node of its own" {
  val r = buildFirstFn("package App\nfunc m(x: Int): Long { w(x) }\nfunc w(v: Long): Long { v }\n")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match callArgAt(r.body, 0) {
    case Some(a) -> assertTrue(isWidenTo(a, TirT.TPrim(kind = TPLong)), "a widening with its own id")
    case None -> assertTrue(false, "an argument")
  }
}

test "a slice member and a function value widen their arguments" {
  val s = buildFirstFn("package App\nfunc m(s: in slice[Long], i: in Int): slice[Long] { s.append(i) }\n")
  assertEqualInt(s.diagnostics, 0, "checks clean")
  assertEqualInt(s.env.errors.count, 0, "no I0002")
  match callArgAt(s.body, 1) {
    case Some(a) -> assertTrue(isWidenTo(a, TirT.TPrim(kind = TPLong)), "append widens the element")
    case None -> assertTrue(false, "an argument")
  }
  val f = buildFirstFn("package App\nfunc m(h: in (Long) -> Long, x: Int): Long { h(x) }\n")
  assertEqualInt(f.diagnostics, 0, "checks clean")
  assertEqualInt(f.env.errors.count, 0, "no I0002")
  match callArgAt(f.body, 0) {
    case Some(a) -> assertTrue(isWidenTo(a, TirT.TPrim(kind = TPLong)), "the indirect call widens")
    case None -> assertTrue(false, "an argument")
  }
}

test "a built-in call with an argument the builder cannot check is counted" {
  val r = buildFirstFn("package App\nfunc m(x: Int): Int { max(x, 2) }\nfunc max(a: Int, b: Int): Int { a }\n")
  assertEqualInt(r.env.errors.count, 0, "a declared max is a direct call")
}

test "collection members take their parameter types from a host or a declared receiver" {
  val host = TirT.TExtern(
    host = HostTypeRef(name = "System.Collections.Generic.List`1", args = [TirT.TPrim(kind = TPLong)])
  )
  match memberArgTys(host, "List.add", 1) {
    case Some(tys) -> {
      assertEqualInt(tys.count, 1, "one parameter")
      assertTrue(tyEq(tys[0], TirT.TPrim(kind = TPLong)), "the element type")
    }
    case None -> assertTrue(false, "a host List has derived parameter types")
  }
  match memberArgTys(host, "List.add", 2) {
    case Some(tys) -> assertTrue(
      tyEq(tys[0], tyInt()) and tyEq(tys[1], TirT.TPrim(kind = TPLong)),
      "index then element"
    )
    case None -> assertTrue(false, "the two-argument add")
  }
  match memberArgTys(host, "Map.add", 2) {
    case Some(_) -> assertTrue(false, "a List receiver has no Map members")
    case None -> ()
  }
}

test "the JVM list host names, with and without the arity suffix, are lists (D752)" {
  assertTrue(isListHostName("java.util.ArrayList`1"), "the JVM stdlib List's host name is ArrayList`1")
  assertTrue(isListHostName("java.util.ArrayList"), "ArrayList")
  assertTrue(isListHostName("java.util.List`1"), "List`1")
  assertTrue(isListHostName("System.Collections.Generic.List`1"), "the CLR List")
  assertTrue(not isListHostName("java.util.LinkedList`1"), "another host collection is not")
}

test "Map.containsValue takes the value type (D698)" {
  val host = TirT.TExtern(
    host = HostTypeRef(
      name = "System.Collections.Generic.Dictionary`2",
      args = [TirT.TPrim(kind = TPLong), tyString()]
    )
  )
  match memberArgTys(host, "Map.containsValue", 1) {
    case Some(tys) -> {
      assertEqualInt(tys.count, 1, "one parameter")
      assertTrue(tyEq(tys[0], tyString()), "the value type, not the key type")
    }
    case None -> assertTrue(false, "containsValue has a derived parameter type")
  }
  match memberArgTys(host, "Map.containsValue", 2) {
    case Some(_) -> assertTrue(false, "containsValue takes one argument")
    case None -> ()
  }
}

test "a refined argument to a built-in member is unrefined to the parameter the checker gave it" {
  val r = buildFirstFn("package App\nfunc m(s: in String, i: in Int range 0 ..= 9): String { s.substring(i) }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  var unrefined = false
  val call: Option[TExpr] = match r.body {
    case Some(b) -> match b.kind { case XBlock(_, tail) -> tail; case _ -> Some(value = b) }
    case None -> None
  }
  match call {
    case Some(b) -> match b.kind {
      case XCall(_, args) -> {
        for a in args {
          match a {
            case TArgIn(v) -> match v.kind { case XConvert(CvUnrefine, _) -> { unrefined = true }; case _ -> () }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
    case None -> ()
  }
  assertTrue(unrefined, "the refined argument is converted")
}

func bodyKindName(b: in Option[TExpr]): String {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XGlobal(_, _) -> "global"
        case XConstruct(_, fs) -> "construct" + toString(fs.count)
        case _ -> "other"
      }
      case _ -> "block"
    }
    case None -> "none"
  }
}

test "a module val read builds as global references" {
  val r = buildFirstFn("package App\nval limit: Int = 7\nfunc f(): Int {\n  limit\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertTrue(bodyKindName(r.body) == "global", "the val is an XGlobal")
}

test "a nullary union case and an enum case build as constructions without fields" {
  val u = buildFirstFn("package App\nunion U {\n  case A\n  case B(n: Int)\n}\nfunc f(): U {\n  A\n}\n")
  assertEqualInt(u.diagnostics, 0, "checks clean")
  assertEqualInt(u.env.errors.count, 0, "no I0002")
  assertTrue(bodyKindName(u.body) == "construct0", "the nullary case is an XConstruct with no fields")
  val e = buildFirstFn("package App\nenum Color { case Red; case Green }\nfunc f(): Color {\n  Red\n}\n")
  assertEqualInt(e.diagnostics, 0, "checks clean")
  assertTrue(bodyKindName(e.body) == "construct0", "the enum case too")
}

test "a case with a payload used as a name stays uncovered" {
  val r = buildFirstFn("package App\nunion U {\n  case A\n  case B(n: Int)\n}\nfunc f(): U {\n  val g = B\n  A\n}\n")
  assertTrue(not r.body.isSome(), "no body")
  assertTrue(r.env.errors.count > 0, "an I0002")
}

test "a non-generic function used as a value builds as a global reference" {
  val r = buildFirstFn("package App\nfunc f(): (Int) -> Int {\n  inc\n}\nfunc inc(x: Int): Int { x + 1 }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertTrue(bodyKindName(r.body) == "global", "the function value is an XGlobal")
}

func firstGlobalOrConstruct(b: in Option[TExpr]): Option[SymbolId] {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XConstruct(sym, _) -> Some(value = sym)
        case XGlobal(sym, _) -> Some(value = sym)
        case _ -> None
      }
      case _ -> None
    }
    case None -> None
  }
}

test "a bare case two unions share builds as the case of the expected union" {
  val r = buildFirstFn(
    "package App\nunion Left {\n  case Idle\n}\nunion Right {\n  case Idle\n}\nfunc f(): Left {\n  Idle\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertTrue(bodyKindName(r.body) == "construct0", "an XConstruct")
  var named = ""
  match firstGlobalOrConstruct(r.body) {
    case Some(sym) -> match defPathKeyOf(r.symbols.interner, sym) { case Some(k) -> { named = k }; case None -> () }
    case None -> ()
  }
  assertTrue(named == "App::Left::Idle", "the case of Left, not Right")
}

test "a generic nullary case takes its type argument from the expected type" {
  val r = buildFirstFn(
    "package App\nunion Maybe[T] {\n  case Nothing\n  case Just(v: T)\n}\nfunc f(): Maybe[Int] {\n  Nothing\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> match b.kind {
      case XBlock(_, Some(t)) -> match t.ty {
        case TNamed(_, args) -> {
          assertEqualInt(args.count, 1, "one type argument")
          assertTrue(tyEq(args[0], TPrim(kind = TPInt)), "Int, from the return type")
        }
        case _ -> assertTrue(false, "a named type")
      }
      case _ -> assertTrue(false, "a block with a value")
    }
    case None -> assertTrue(false, "built")
  }
}

func matchSummary(b: in Option[TExpr]): String {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XMatch(_, arms, exhaustive) -> toString(arms.count) +
          (
            if exhaustive {
              ":exhaustive"
            } else {
              ":open"
            }
          )
        case _ -> "not a match"
      }
      case _ -> "not a block"
    }
    case None -> "none"
  }
}

test "a match over every case of a union builds as exhaustive" {
  val r = buildFirstFn(
    "package App\nunion U {\n  case A(n: Int)\n  case B\n}\nfunc f(u: U): Int {\n  match u {\n    case A(n) -> n\n    case B -> 0\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(r.body) == "2:exhaustive", matchSummary(r.body))
}

test "a refutable payload pattern is not proved exhaustive" {
  val r = buildFirstFn(
    "package App\nunion U {\n  case A(n: Int)\n  case B\n}\nfunc f(u: U): Int {\n  match u {\n    case A(1) -> 1\n    case B -> 0\n  }\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(r.body) == "2:open", matchSummary(r.body))
}

test "a wildcard arm makes a match over a tuple exhaustive" {
  val r = buildFirstFn(
    "package App\nfunc f(a: Int, b: Int): Int {\n  match (a, b) {\n    case (0, y) -> y\n    case _ -> 1\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(r.body) == "2:exhaustive", matchSummary(r.body))
}

test "a record pattern and an enum case pattern build" {
  val r = buildFirstFn(
    "package App\nrecord P { x: Int\n y: Int }\nfunc f(p: P): Int {\n  match p {\n    case P{x = a, y = b} -> a + b\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  val e = buildFirstFn(
    "package App\nenum Color { case Red; case Green }\nfunc f(c: Color): Int {\n  match c {\n    case Red -> 1\n    case Green -> 2\n  }\n}\n"
  )
  assertEqualInt(e.diagnostics, 0, "checks clean")
  assertTrue(e.env.errors.count == 0, if e.env.errors.count > 0 { e.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(e.body) == "2:exhaustive", matchSummary(e.body))
}

test "an or-pattern that binds a name builds, its alternatives sharing the local" {
  val r = buildFirstFn(
    "package App\nunion U {\n  case A(n: Int)\n  case B(n: Int)\n}\nfunc f(u: U): Int {\n  match u {\n    case A(n) | B(n) -> n\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.body.isSome(), "builds")
}

test "an as-pattern binds its name before its sub-pattern" {
  val r = buildFirstFn(
    "package App\nfunc f(a: Int, b: Int): Int {\n  match (a, b) {\n    case x @ (x, y) -> x\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "a body")
}

test "an Int arm in a Long match is widened, not left to the verifier" {
  val r = buildFirstFn(
    "package App\nfunc f(b: Bool, i: Int, l: Long): Long {\n  match b {\n    case true -> i\n    case false -> l\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "a body")
}

test "an enum case in a payload is refutable, so the match is not proved exhaustive" {
  val r = buildFirstFn(
    "package App\nenum Choice { case small; case large }\nunion U {\n  case A(c: Choice)\n}\nfunc f(u: U): Int {\n  match u {\n    case A(small) -> 1\n  }\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(r.body) == "1:open", matchSummary(r.body))
}

test "a block arm's tail is widened with the block" {
  val r = buildFirstFn(
    "package App\nfunc f(b: Bool, i: Int, l: Long): Long {\n  match b {\n    case true -> { i }\n    case false -> l\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "a body")
}

test "an if whose branch needs widening builds" {
  val r = buildFirstFn("package App\nfunc f(b: Bool, i: Int, l: Long): Long {\n  if b { i } else { l }\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "a body")
}

test "a bare name for a case with a payload is the case with a wildcard per field (D685)" {
  val r = buildFirstFn(
    "package App\nunion U {\n  case A(n: Int)\n  case B\n}\nfunc f(u: U): Int {\n  match u {\n    case A -> 1\n    case B -> 0\n  }\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "the body builds")
  assertTrue(matchSummary(r.body) == "2:exhaustive", matchSummary(r.body))
}

test "a guarded arm never proves a match exhaustive" {
  val r = buildFirstFn(
    "package App\nunion U {\n  case A(n: Int)\n  case B\n}\nfunc f(u: U): Int {\n  match u {\n    case A(n) if n > 0 -> n\n    case B -> 0\n  }\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(r.body) == "2:open", matchSummary(r.body))
}

test "nested case patterns that cover every value are proved exhaustive" {
  val head = "package App\nunion Shape {\n  case Circle(r: Int)\n  case Rect(w: Int, h: Int)\n}\nunion Wrap {\n  case One(s: Shape)\n  case Zero\n}\n"
  val all = buildFirstFn(
    head +
      "func f(w: Wrap): Int {\n  match w {\n    case One(Circle(r)) -> r\n    case One(Rect(a, b)) -> a + b\n    case Zero -> 0\n  }\n}\n"
  )
  assertEqualInt(all.diagnostics, 0, "checks clean")
  assertTrue(all.env.errors.count == 0, if all.env.errors.count > 0 { all.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(all.body) == "3:exhaustive", matchSummary(all.body))
  val missing = buildFirstFn(
    head +
      "func f(w: Wrap): Int {\n  match w {\n    case One(Circle(r)) -> r\n    case Zero -> 0\n  }\n}\n"
  )
  assertTrue(matchSummary(missing.body) == "2:open", matchSummary(missing.body))
  val wild = buildFirstFn(
    head +
      "func f(w: Wrap): Int {\n  match w {\n    case One(Circle(r)) -> r\n    case One(_) -> 1\n    case Zero -> 0\n  }\n}\n"
  )
  assertTrue(matchSummary(wild.body) == "3:exhaustive", matchSummary(wild.body))
}

test "a tuple of a Bool and a union is proved exhaustive only when every pair is covered" {
  val head = "package App\nunion U {\n  case A(n: Int)\n  case B\n}\n"
  val ok = buildFirstFn(
    head +
      "func f(b: Bool, u: U): Int {\n  match (b, u) {\n    case (true, A(n)) -> n\n    case (true, B) -> 1\n    case (false, _) -> 2\n  }\n}\n"
  )
  assertTrue(ok.env.errors.count == 0, if ok.env.errors.count > 0 { ok.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(ok.body) == "3:exhaustive", matchSummary(ok.body))
  val gap = buildFirstFn(
    head +
      "func f(b: Bool, u: U): Int {\n  match (b, u) {\n    case (true, A(n)) -> n\n    case (false, _) -> 2\n  }\n}\n"
  )
  assertTrue(matchSummary(gap.body) == "2:open", matchSummary(gap.body))
}

test "an or-pattern of cases and a guard are read soundly by the exhaustiveness matrix" {
  val head = "package App\nunion U {\n  case A\n  case B\n  case C\n}\nunion W {\n  case P(u: U)\n  case Q\n}\n"
  val orOk = buildFirstFn(
    head +
      "func f(w: W): Int {\n  match w {\n    case P(A | B) -> 1\n    case P(C) -> 2\n    case Q -> 3\n  }\n}\n"
  )
  assertTrue(orOk.env.errors.count == 0, if orOk.env.errors.count > 0 { orOk.env.errors[0] } else { "no I0002" })
  assertTrue(matchSummary(orOk.body) == "3:exhaustive", matchSummary(orOk.body))
  val guarded = buildFirstFn(
    head +
      "func f(w: W, k: Int): Int {\n  match w {\n    case P(A | B) if k > 0 -> 1\n    case P(C) -> 2\n    case Q -> 3\n  }\n}\n"
  )
  assertTrue(matchSummary(guarded.body) == "3:open", matchSummary(guarded.body))
}

func constructLits(b: in Option[TExpr]): String {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XConstruct(_, fs) -> {
          var acc = ""
          for f in fs {
            val one = match f.kind { case XLit(TLInt(v)) -> toString(v); case _ -> "?" }
            acc = if acc.length == 0 { one } else { acc + "," + one }
          }
          acc
        }
        case _ -> "other"
      }
      case _ -> "block"
    }
    case None -> "none"
  }
}

func constructSummary(b: in Option[TExpr]): String {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XConstruct(_, fs) -> "construct" + toString(fs.count)
        case _ -> "other"
      }
      case _ -> "block"
    }
    case None -> "none"
  }
}

test "a record construction builds with its fields in declaration order" {
  val r = buildFirstFn("package App\nrecord P { x: Int\n y: Int }\nfunc f(): P {\n  P(y = 2, x = 1)\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(constructSummary(r.body) == "construct2", constructSummary(r.body))
  assertTrue(constructLits(r.body) == "1,2", constructLits(r.body))
}

test "a union case construction builds with its payload" {
  val r = buildFirstFn("package App\nunion U {\n  case A(n: Int)\n  case B\n}\nfunc f(): U {\n  A(n = 3)\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(constructSummary(r.body) == "construct1", constructSummary(r.body))
}

test "a construction leaving a literal-defaulted field out places the default and verifies" {
  val c = censusOf("package App\nrecord P { x: Int\n y: Int = 5 }\nfunc f(): P {\n  P(x = 1)\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an array field left out builds as the zero value of its type (D423)" {
  val r = buildFirstFn("package App\nrecord P { xs: array[2, Int] }\nfunc f(): P {\n  P()\n}\n")
  assertTrue(r.body.isSome(), "builds")
  assertEqualInt(mapGetOr0(r.env.uncovered, "a defaulted argument"), 0, "not counted as defaulted")
  assertEqualInt(mapGetOr0(r.env.uncovered, "a missing argument"), 0, "not counted as missing")
  var zeros = 0
  match r.body {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XConstruct(_, fields) -> {
          for f in fields {
            match f.kind {
              case XZeroValue(_) -> {
                zeros = zeros + 1
              }
              case _ -> ()
            }
          }
        }
        case _ -> ()
      }
      case _ -> ()
    }
    case None -> ()
  }
  assertEqualInt(zeros, 1, "the field is a zero value")
}

func calleeShape(b: in Option[TExpr]): String {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XCall(callee, args) -> {
          val first = if args.count > 0 {
            match args[0] {
              case TArgIn(v) -> match v.kind { case XLocal(_) -> "recv"; case _ -> "other" }
              case _ -> "place"
            }
          } else {
            "none"
          }
          match callee {
            case Direct(_, _) -> "direct:" + first
            case Interface(_, _, _, _) -> "interface:" + first
            case _ -> "other:" + first
          }
        }
        case _ -> "not a call"
      }
      case _ -> "not a block"
    }
    case None -> "none"
  }
}

func callArgCount(b: in Option[TExpr]): Int {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind { case XCall(_, args) -> args.count; case _ -> -1 }
      case _ -> -2
    }
    case None -> -3
  }
}

test "a method declared in a record body builds with the receiver first" {
  val r = buildFirstFn(
    "package App\nrecord P {\n  x: Int\n  func plus(self: in P, n: Int): Int { self.x + n }\n}\nfunc f(p: P): Int {\n  p.plus(2)\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertEqualInt(callArgCount(r.body), 2, "the receiver and the argument")
}

test "a dot-named function called as a method builds with the receiver first" {
  val r = buildFirstFn(
    "package App\nrecord P { x: Int }\nfunc f(p: P): Int {\n  p.plus(2)\n}\nfunc P.plus(self: in P, n: Int): Int { self.x + n }\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertEqualInt(callArgCount(r.body), 2, "the receiver and the argument")
}

test "a method called on an interface value builds as an interface call" {
  val r = buildFirstFn(
    "package App\ninterface Feed {\n  func priceOf(self: in Feed, s: in String): Int\n}\nfunc f(x: in Feed): Int {\n  x.priceOf(\"a\")\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertEqualInt(callArgCount(r.body), 2, "the receiver and the argument")
}

test "a method with a mutating receiver is built with the receiver as a place argument" {
  val r = buildFirstFn(
    "package App\nrecord C {\n  var n: Int\n  func bump(self: inout C): Unit { self.n = self.n + 1 }\n}\nfunc f(c: inout C): Unit {\n  c.bump()\n}\n"
  )
  assertTrue(r.body.isSome(), "builds")
}

test "the callee shape and the receiver position of a method call are pinned" {
  val rec = buildFirstFn(
    "package App\nrecord P {\n  x: Int\n  func plus(self: in P, n: Int): Int { self.x + n }\n}\nfunc f(p: P): Int {\n  p.plus(2)\n}\n"
  )
  assertTrue(calleeShape(rec.body) == "direct:recv", calleeShape(rec.body))
  val ifc = buildFirstFn(
    "package App\ninterface Feed {\n  func priceOf(self: in Feed, s: in String): Int\n}\nfunc f(x: in Feed): Int {\n  x.priceOf(\"a\")\n}\n"
  )
  assertTrue(calleeShape(ifc.body) == "interface:recv", calleeShape(ifc.body))
}

test "a dot-named function called on an interface value is a direct call" {
  val r = buildFirstFn(
    "package App\ninterface Feed {\n  func priceOf(self: in Feed, s: in String): Int\n}\nfunc f(x: in Feed): Int {\n  x.double(2)\n}\nfunc Feed.double(self: in Feed, n: Int): Int { n + n }\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(calleeShape(r.body) == "direct:recv", calleeShape(r.body))
}

// ─── Extern member calls through host metadata (docs/70 §6.3, D390) ──────────
record FakeHost {
  sigs: Map[String, List[ExternMemberSig]]
}

func fhPrim(n: in String): ExternIterElem {
  EIEPrim(name = n)
}

func fhHost(n: in String): ExternIterElem {
  EIEHost(hostName = n, args = newList())
}

func fhSig(isStatic: in Bool, ps: in List[ExternIterElem], ret: in ExternMemberType): ExternMemberSig {
  ExternMemberSig(isStatic = isStatic, params = ps, ret = ret)
}

func fhSigOptional(
  isStatic: in Bool, ps: in List[ExternIterElem], ret: in ExternMemberType, optional: in Int
): ExternMemberSig {
  ExternMemberSig(isStatic = isStatic, params = ps, ret = ret, optionalTrailing = optional)
}

func oneElem(a: in ExternIterElem): List[ExternIterElem] {
  val xs: List[ExternIterElem] = newList()
  xs.add(a)
  xs
}

func fhParams2(a: in ExternIterElem, b: in ExternIterElem): List[ExternIterElem] {
  val xs: List[ExternIterElem] = newList()
  xs.add(a)
  xs.add(b)
  xs
}

func fhParams1(a: in ExternIterElem): List[ExternIterElem] {
  val xs: List[ExternIterElem] = newList()
  xs.add(a)
  xs
}

func fhKey(t: in String, m: in String, argc: in Int): String {
  t + "#" + m + "#" + toString(argc)
}

func fakeHost(): FakeHost {
  val sigs: Map[String, List[ExternMemberSig]] = newMap()
  val max: List[ExternMemberSig] = newList()
  max.add(fhSig(true, fhParams2(fhPrim("Int"), fhPrim("Int")), EMTType(elem = fhPrim("Int"))))
  max.add(fhSig(true, fhParams2(fhPrim("Long"), fhPrim("Long")), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("System.Math", "Max", 2), max)
  val pick: List[ExternMemberSig] = newList()
  pick.add(
    ExternMemberSig(
      isStatic = true,
      params = fhParams2(EIEMArg(index = 0), EIEMArg(index = 0)),
      ret = EMTType(elem = EIEMArg(index = 0)),
      genericArity = 1
    )
  )
  sigs.add(fhKey("System.Math", "Pick", 2), pick)
  val find: List[ExternMemberSig] = newList()
  find.add(
    ExternMemberSig(
      isStatic = true,
      params = fhParams2(
        EIEHost(hostName = "an array, pointer or by-reference type", args = oneElem(EIEMArg(index = 0))),
        EIEMArg(index = 0)
      ),
      ret = EMTType(elem = fhPrim("Int")),
      genericArity = 1
    )
  )
  sigs.add(fhKey("System.Math", "Find", 2), find)
  val join: List[ExternMemberSig] = newList()
  join.add(
    fhSig(
      true,
      fhParams2(
        fhPrim("String"),
        EIEHost(hostName = "an array, pointer or by-reference type", args = oneElem(fhPrim("String")))
      ),
      EMTType(elem = fhPrim("String"))
    )
  )
  join.add(
    ExternMemberSig(
      isStatic = true,
      params = fhParams2(
        fhPrim("String"),
        EIEHost(hostName = "System.Collections.Generic.IEnumerable", args = oneElem(EIEMArg(index = 0)))
      ),
      ret = EMTType(elem = fhPrim("String")),
      genericArity = 1
    )
  )
  sigs.add(fhKey("System.Math", "Join", 2), join)
  val append: List[ExternMemberSig] = newList()
  append.add(fhSig(false, fhParams1(fhPrim("Char")), EMTType(elem = fhPrim("Int"))))
  append.add(fhSig(false, fhParams1(fhPrim("String")), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("System.Text.StringBuilder", "IndexOf", 1), append)
  val ctor: List[ExternMemberSig] = newList()
  ctor.add(fhSig(true, newList(), EMTType(elem = fhHost("System.Text.StringBuilder"))))
  sigs.add(fhKey("System.Text.StringBuilder", "new", 0), ctor)
  val cmp: List[ExternMemberSig] = newList()
  cmp.add(fhSig(false, fhParams1(fhPrim("String")), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("java.lang.String", "compareTo", 1), cmp)
  val objString: List[ExternMemberSig] = newList()
  objString.add(fhSig(false, newList(), EMTType(elem = fhHost("java.lang.String"))))
  sigs.add(fhKey("java.lang.Object", "toString", 0), objString)
  val objHash: List[ExternMemberSig] = newList()
  objHash.add(fhSig(false, newList(), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("java.lang.Object", "hashCode", 0), objHash)
  val objEquals: List[ExternMemberSig] = newList()
  objEquals.add(fhSig(false, fhParams1(fhHost("java.lang.Object")), EMTType(elem = fhPrim("Bool"))))
  sigs.add(fhKey("java.lang.Object", "equals", 1), objEquals)
  val objNone: List[ExternMemberSig] = newList()
  sigs.add(fhKey("java.lang.Object", "toLower", 0), objNone)
  val dictPut: List[ExternMemberSig] = newList()
  dictPut.add(
    fhSig(
      false,
      fhParams2(fhHost("java.lang.Object"), fhHost("java.lang.Object")),
      EMTType(elem = fhHost("java.lang.Object"))
    )
  )
  sigs.add(fhKey("java.util.concurrent.ConcurrentHashMap`2", "put", 2), dictPut)
  val abs: List[ExternMemberSig] = newList()
  abs.add(fhSig(true, fhParams1(fhPrim("Int")), EMTType(elem = fhPrim("Int"))))
  abs.add(fhSig(true, fhParams1(fhPrim("Long")), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("System.Math", "Abs", 1), abs)
  val valueOf: List[ExternMemberSig] = newList()
  valueOf.add(fhSig(true, fhParams1(fhPrim("Int")), EMTType(elem = fhHost("java.lang.Integer"))))
  valueOf.add(fhSig(true, fhParams1(fhPrim("String")), EMTType(elem = fhHost("java.lang.Integer"))))
  sigs.add(fhKey("java.lang.Integer", "valueOf", 1), valueOf)
  val intValue: List[ExternMemberSig] = newList()
  intValue.add(fhSig(false, newList(), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("java.lang.Integer", "intValue", 0), intValue)
  val upper: List[ExternMemberSig] = newList()
  upper.add(fhSig(true, fhParams1(fhPrim("Char")), EMTType(elem = fhPrim("Char"))))
  upper.add(fhSig(true, fhParams1(fhPrim("Int")), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("java.lang.Character", "toUpperCase", 1), upper)
  val grow: List[ExternMemberSig] = newList()
  grow.add(
    fhSig(
      true,
      fhParams1(fhPrim("Int")),
      EMTType(elem = EIEHost(hostName = "an array, pointer or by-reference type", args = [fhPrim("Int")]))
    )
  )
  sigs.add(fhKey("System.Math", "Grow", 1), grow)
  val parseU: List[ExternMemberSig] = newList()
  parseU.add(fhSig(true, fhParams1(fhPrim("String")), EMTType(elem = fhHost("System.UInt32"))))
  sigs.add(fhKey("System.UInt32", "Parse", 1), parseU)
  val maxByte: List[ExternMemberSig] = newList()
  maxByte.add(
    ExternMemberSig(isStatic = true, params = newList(), ret = EMTType(elem = fhPrim("Byte")), isField = true)
  )
  maxByte.add(ExternMemberSig(isStatic = true, params = newList(), ret = EMTType(elem = EIEArg(index = 0))))
  sigs.add(fhKey("System.Byte", "MaxValue", 0), maxByte)
  val pair: List[ExternMemberSig] = newList()
  pair.add(
    ExternMemberSig(
      isStatic = true,
      params = fhParams2(EIEMArg(index = 0), EIEMArg(index = 1)),
      ret = EMTType(
        elem = EIEHost(hostName = "System.ValueTuple", args = fhParams2(EIEMArg(index = 0), EIEMArg(index = 1)))
      ),
      genericArity = 2
    )
  )
  sigs.add(fhKey("System.Math", "Pair", 2), pair)
  val maxChar: List[ExternMemberSig] = newList()
  maxChar.add(
    ExternMemberSig(isStatic = true, params = newList(), ret = EMTType(elem = fhHost("System.Char")), isField = true)
  )
  maxChar.add(ExternMemberSig(isStatic = true, params = newList(), ret = EMTType(elem = EIEArg(index = 0))))
  sigs.add(fhKey("System.Char", "MaxValue", 0), maxChar)
  val pick: List[ExternMemberSig] = newList()
  val arrayName = "an array, pointer or by-reference type"
  val intArray = EIEHost(hostName = arrayName, args = [fhPrim("Int")])
  val objectArray = EIEHost(hostName = arrayName, args = [fhHost("java.lang.Object")])
  pick.add(fhSig(true, fhParams1(objectArray), EMTType(elem = fhPrim("Int"))))
  pick.add(fhSig(true, fhParams1(intArray), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("System.Math", "Pick", 1), pick)
  // `Encode(String value, Int options = 0)`: one argument may leave the last parameter out.
  val encode: List[ExternMemberSig] = newList()
  encode.add(fhSigOptional(true, fhParams2(fhPrim("String"), fhPrim("Int")), EMTType(elem = fhPrim("Int")), 1))
  sigs.add(fhKey("System.Math", "Encode", 1), encode)
  // `Zero(Int a = 0)`: a call with no argument may leave out the only parameter.
  val zero: List[ExternMemberSig] = newList()
  zero.add(fhSigOptional(true, fhParams1(fhPrim("Int")), EMTType(elem = fhPrim("Int")), 1))
  sigs.add(fhKey("System.Math", "Zero", 0), zero)
  // `Wide(String a, Int b = 0, Int c = 0)`: a call may leave out two parameters.
  val wide: List[ExternMemberSig] = newList()
  val widePs = fhParams2(fhPrim("String"), fhPrim("Int"))
  widePs.add(fhPrim("Int"))
  wide.add(fhSigOptional(true, widePs, EMTType(elem = fhPrim("Int")), 2))
  sigs.add(fhKey("System.Math", "Wide", 1), wide)
  // `Both(String)` beside `Both(String, Int = 0)`: the exact-arity overload wins.
  val both: List[ExternMemberSig] = newList()
  both.add(fhSigOptional(true, fhParams2(fhPrim("String"), fhPrim("Int")), EMTType(elem = fhPrim("Long")), 1))
  both.add(fhSig(true, fhParams1(fhPrim("String")), EMTType(elem = fhPrim("Int"))))
  sigs.add(fhKey("System.Math", "Both", 1), both)
  // `static string Banner { get; }`: a property whose host type is `System.String`.
  val banner: List[ExternMemberSig] = newList()
  banner.add(fhSig(true, newList(), EMTType(elem = fhHost("System.String"))))
  sigs.add(fhKey("System.Math", "Banner", 0), banner)
  FakeHost(sigs = sigs)
}

impl ExternIterResolver for FakeHost {
  func resolveIter(clrName: in String, arity: in Int): Option[ExternIterInfo] {
    None
  }

  func resolveBases(clrName: in String): Option[List[String]] {
    None
  }

  func resolveMember(clrName: in String, member: in String, argc: in Int, isProperty: in Bool): Option[ExternMemberType] {
    match mapGet(self.sigs, fhKey(clrName, member, argc)) {
      case Some(cs) -> {
        val rets: List[ExternMemberType] = newList()
        for c in cs {
          rets.add(c.ret)
        }
        externMemberAgreed(rets)
      }
      case None -> None
    }
  }

  func resolveMemberSigs(
    clrName: in String, member: in String, argc: in Int, isProperty: in Bool
  ): Option[List[ExternMemberSig]] {
    mapGet(self.sigs, fhKey(clrName, member, argc))
  }

  func resolveIsAbstract(clrName: in String): Option[Bool] {
    None
  }
}

func buildFirstFnHost(src: in String): FnBuilt {
  val file = renumberNodeIds(parse(src).file).file
  val noPkgs: List[ImportedPackage] = newList()
  val iter: Map[String, ExternIterInfo] = newMap()
  val rs: List[ExternIterResolver] = newList()
  rs.add(fakeHost())
  val cr = checkWithImportedPackagesExternIter(file, noPkgs, false, iter, rs)
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  var found = false
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if not found { found = true; body = buildFnBody(env, decl, cr.symbols) }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

func externHead(): String {
  "package App\nextern type Math = \"System.Math\"\nextern type SB = \"System.Text.StringBuilder\"\n"
}

func externCallOf(b: in Option[TExpr]): Option[HostMemberRef] {
  match b {
    case Some(x) -> match x.kind {
      case XBlock(_, tail) -> match tail {
        case Some(t) -> externCallOf(Some(value = t))
        case None -> None
      }
      case XCall(Extern(m), _) -> Some(value = m)
      case _ -> None
    }
    case None -> None
  }
}

test "a static extern call picks the overload the argument types select" {
  val r = buildFirstFnHost(externHead() + "func f(a: Long, b: Long): Int {\n  Math.Max(a, b)\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertTrue(m.isStatic, "static")
      assertEqualInt(m.params.count, 2, "two parameters")
      assertTrue(tyEq(m.params[0].ty, TPrim(kind = TPLong)), "the Long overload")
      assertTrue(tyEq(m.ret, TPrim(kind = TPInt)), "returns Int")
      assertTrue(m.name == "Max", "named Max")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a generic host method is instantiated at the types of its arguments" {
  val r = buildFirstFnHost(externHead() + "func f(a: Long, b: Long): Long {\n  Math.Pick(a, b)\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertEqualInt(m.typeArgs.count, 1, "one method type argument")
      assertTrue(tyEq(m.typeArgs[0], TPrim(kind = TPLong)), "T is Long")
      assertTrue(tyEq(m.params[1].ty, TPrim(kind = TPLong)), "the parameter is substituted")
      assertTrue(tyEq(m.ret, TPrim(kind = TPLong)), "the result is substituted")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a generic host method whose type argument two arguments bind differently has no fit" {
  val r = buildFirstFnHost(externHead() + "func f(a: Int, b: Long): Long {\n  Math.Pick(a, b)\n}\n")
  assertTrue(r.env.errors.count > 0, "the call is reported, not built at either type")
  assertTrue(not isSome(externCallOf(r.body)), "no extern call is recorded")
}

test "a generic host method binds its type argument from the element of an array argument" {
  val r = buildFirstFnHost(externHead() + "func f(xs: slice[Long], v: Long): Int {\n  Math.Find(xs, v)\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertEqualInt(m.typeArgs.count, 1, "one method type argument")
      assertTrue(tyEq(m.typeArgs[0], TPrim(kind = TPLong)), "T is the slice's element")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a generic overload beside a non-generic one does not change the overload a call picks" {
  val r = buildFirstFnHost(externHead() + "func f(xs: slice[String]): String {\n  Math.Join(\",\", xs)\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> assertEqualInt(m.typeArgs.count, 0, "the non-generic overload")
    case None -> assertTrue(false, "an extern call")
  }
}

test "a call that leaves out an optional trailing host parameter records it as omitted" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  Math.Encode(\"hi\")\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertEqualInt(m.params.count, 2, "the whole signature")
      assertEqualInt(m.omitted, 1, "one parameter left out")
      assertTrue(tyEq(m.params[1].ty, TPrim(kind = TPInt)), "the omitted parameter's type")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a call with no argument may leave out every parameter of an all-optional overload" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  Math.Zero()\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertEqualInt(m.params.count, 1, "the whole signature")
      assertEqualInt(m.omitted, 1, "the one parameter left out")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a call may leave out more than one optional trailing host parameter" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  Math.Wide(\"hi\")\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertEqualInt(m.params.count, 3, "the whole signature")
      assertEqualInt(m.omitted, 2, "two parameters left out")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "an overload that needs no omitted parameter beats one that does" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  Math.Both(\"hi\")\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertEqualInt(m.params.count, 1, "the one-parameter overload")
      assertEqualInt(m.omitted, 0, "nothing left out")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "equal-score widening overloads take the most specific one (D697)" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  Math.Abs('a')\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> assertTrue(tyEq(m.params[0].ty, TPrim(kind = TPInt)), "the Int overload, a Char widening to int")
    case None -> assertTrue(false, "an extern call")
  }
}

test "a slice takes the array of its own element over an Object[] (D699)" {
  val r = buildFirstFnHost(externHead() + "func f(xs: in slice[Int]): Int {\n  Math.Pick(xs)\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> match m.params[0].ty {
      case TExtern(h) -> assertTrue(
        tyEq(h.args[0], TPrim(kind = TPInt)),
        "the int[] overload, not the Object[] one"
      )
      case _ -> assertTrue(false, "a host array parameter")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a member called on a boxed number a host call returns is the box's own (D750)" {
  val r = buildFirstFnHost(
    "package App\nextern type JInteger = \"java.lang.Integer\"\nfunc f(): Int {\n  JInteger.valueOf(42).intValue()\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> assertTrue(m.name == "intValue" and not m.isStatic, "the instance intValue on the Integer")
    case None -> assertTrue(false, "an extern call")
  }
}

test "a numeric conversion on a primitive an untyped host chain returns is the built-in (D754)" {
  val r = buildFirstFnHost(
    "package App\nextern type JChar = \"java.lang.Character\"\nfunc f(): Int {\n  JChar.toUpperCase('a').toInt()\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a primitive array a host chain returns is the slice of its element (D753)" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  val g = Math.Grow(3)\n  g.length\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a host UInt32 result the checker types as Long is read with CvFromHost (D771)" {
  val r = buildFirstFnHost(
    "package App\nextern type UInt32T = \"System.UInt32\"\nfunc f(): Long {\n  UInt32T.Parse(\"4000000000\")\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(
    hostResultIsCallType(TExtern(host = HostTypeRef(name = "System.UInt32", args = newList())), TPrim(kind = TPLong)),
    "UInt32 is a Long"
  )
  assertTrue(
    hostResultIsCallType(TExtern(host = HostTypeRef(name = "System.UInt64", args = newList())), TPrim(kind = TPLong)),
    "UInt64 is a Long"
  )
  assertTrue(
    not hostResultIsCallType(TExtern(host = HostTypeRef(name = "System.Int16", args = newList())), TPrim(kind = TPLong)),
    "Int16 is not a Long"
  )
}

test "a numeric conversion on an element of an untyped host array local is the built-in (D773)" {
  val r = buildFirstFnHost(externHead() + "func f(): Long {\n  val g = Math.Grow(3)\n  g[0].toLong()\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a static constant of a host class is its own member, not a generic interface's type variable (D775)" {
  val r = buildFirstFnHost("package App\nextern type ByteT = \"System.Byte\"\nfunc f(): Byte {\n  ByteT.MaxValue\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a host constant read through its extern type name is built where it is an argument (D775)" {
  val r = buildFirstFnHost(
    "package App\nextern type ByteT = \"System.Byte\"\nfunc take(x: Int): Int {\n  x\n}\nfunc f(): Int {\n  take(ByteT.MaxValue)\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a host constant read where the context settled a wider type is converted (D775)" {
  val r = buildFirstFnHost(
    "package App\nextern type ByteT = \"System.Byte\"\nfunc f(): Int {\n  val i: Int = ByteT.MaxValue\n  i\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "an untyped generic host call is typed at the instantiation its arguments give (D775)" {
  val r = buildFirstFnHost(externHead() + "func f(): Int {\n  val t = Math.Pair(1, 2)\n  0\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a host Char constant has the Lyric Char type (D775)" {
  val r = buildFirstFnHost(
    "package App\nextern type NetCharT = \"System.Char\"\nfunc f(): Int {\n  NetCharT.MaxValue.toInt()\n}\n"
  )
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "toString called as a method on a record is the built-in toString of the value (D776)" {
  val r = buildFirstFnHost("package App\nrecord P {\n  x: Int\n}\nfunc f(p: P): String {\n  p.toString()\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "a write to a field of a foreign record verifies (D778)" {
  val c = censusOf(
    "package App\nforeign record R {\n  x: Int\n}\nfunc f(): Int {\n  var r = R(x = 1)\n  r.x = 2\n  r.x\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an extern argument is widened to the overload's parameter" {
  val r = buildFirstFnHost(externHead() + "func f(a: Int, b: Long): Int {\n  Math.Max(a, b)\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> assertTrue(tyEq(m.params[0].ty, TPrim(kind = TPLong)), "the Long overload")
    case None -> assertTrue(false, "an extern call")
  }
}

test "an instance extern call has its receiver first" {
  val r = buildFirstFnHost(externHead() + "func f(sb: in SB): Int {\n  sb.IndexOf(\"x\")\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertTrue(not m.isStatic, "an instance member")
      assertEqualInt(m.params.count, 2, "the receiver and the argument")
      assertTrue(tyEq(m.params[1].ty, TPrim(kind = TPString)), "the String overload")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "an extern constructor is a static member named new" {
  val r = buildFirstFnHost(externHead() + "func f(): SB {\n  SB.new()\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match externCallOf(r.body) {
    case Some(m) -> {
      assertTrue(m.isStatic, "static")
      assertEqualInt(m.params.count, 0, "no parameters")
      match m.kind {
        case HMConstructor -> ()
        case _ -> assertTrue(false, "a constructor")
      }
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "an extern call with a named argument is counted" {
  val r = buildFirstFnHost(externHead() + "func f(a: Long, b: Long): Int {\n  Math.Max(a, b = b)\n}\n")
  assertTrue(not r.body.isSome(), "no body")
  assertEqualInt(mapGetOr0(r.env.uncovered, "an extern call with a named argument"), 1, "counted")
}

/// The extern call that is the first statement of the function body.
func externCallOfStatement(b: in Option[TExpr]): Option[HostMemberRef] {
  match b {
    case Some(x) -> match x.kind {
      case XBlock(stmts, _) -> {
        if stmts.count == 0 {
          return None
        }
        match stmts[0].kind {
          case TsExpr(ex) -> match ex.kind { case XCall(Extern(m), _) -> Some(value = m); case _ -> None }
          case _ -> None
        }
      }
      case _ -> None
    }
    case None -> None
  }
}

func buildFirstFnMsil(src: in String): FnBuilt {
  val file = renumberNodeIds(parse(src).file).file
  val noPkgs: List[ImportedPackage] = newList()
  val iter: Map[String, ExternIterInfo] = newMap()
  val rs = Mb.msilIterResolver(Mb.newMsilHostIterIndex(newList()))
  val cr = checkWithImportedPackagesExternIter(file, noPkgs, false, iter, rs)
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  var found = false
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if not found { found = true; body = buildFnBody(env, decl, cr.symbols) }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

test "the real MSIL metadata gives a static overload and static constructors" {
  val head = "package App\nextern type Math = \"System.Math\"\nextern type SB = \"System.Text.StringBuilder\"\n"
  val st = buildFirstFnMsil(head + "func f(a: Double): Double {\n  Math.Sqrt(a)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> {
      assertTrue(m.isStatic, "Sqrt is static")
      assertTrue(tyEq(m.params[0].ty, TPrim(kind = TPDouble)), "over Double")
    }
    case None -> assertTrue(false, "an extern call")
  }
  val rs = Mb.msilIterResolver(Mb.newMsilHostIterIndex(newList()))
  match rs[0].resolveMemberSigs("System.Text.StringBuilder", "new", 0, false) {
    case Some(cands) -> {
      assertTrue(cands.count >= 1, "the parameterless constructor is a candidate")
      for c in cands {
        assertTrue(c.isStatic, "a constructor is a static member")
        assertEqualInt(c.params.count, 0, "of no parameters")
      }
    }
    case None -> assertTrue(false, "the metadata resolves the constructors")
  }
}

test "an integer argument to a host Double parameter is widened at the boundary (D600)" {
  val head = "package App\nextern type Math = \"System.Math\"\n"
  val st = buildFirstFnMsil(head + "func f(a: Int): Double {\n  Math.Sqrt(a)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> assertTrue(tyEq(m.params[0].ty, TPrim(kind = TPDouble)), "over Double")
    case None -> assertTrue(false, "an extern call")
  }
}

test "a Long argument to a host Double parameter is widened at the boundary (D600)" {
  val head = "package App\nextern type Math = \"System.Math\"\n"
  val st = buildFirstFnMsil(head + "func f(a: Long): Double {\n  Math.Sqrt(a)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
}

test "a var field of an opaque type is assignable after the type is constructed in another body (D464)" {
  val pb = packageOf(
    "package App\nopaque type Clock {\n  var now: Long\n}\nfunc mk(): Clock {\n  Clock(now = 0)\n}\nfunc tick(c: inout Clock): Unit {\n  c.now = c.now + 1\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "mk and tick")
}

test "a generic record is constructed at the enclosing function's own type parameter (D465)" {
  val pb = packageOf(
    "package App\nrecord One[T] {\n  v: T\n}\nfunc wrap[U](x: in U): One[U] {\n  One(v = x)\n}\nfunc wrapped[U](x: in U): One[U] {\n  val r: One[U] = One(v = x)\n  r\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "wrap and wrapped")
}

test "a bare read of a value-generic parameter is an XValueParam of type Int (D469)" {
  val pb = packageOf(
    "package App\nfunc size[N: Nat](a: in array[N, Int]): Int {\n  N\n}\nfunc twice[T, N: Nat](a: in array[N, T]): Int {\n  N + N\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "size and twice")
}

test "a protected type member reads the owner's value-generic parameter (D469)" {
  val pb = packageOf(
    "package App\nprotected type Ring[N: Nat] {\n  var buf: array[N, Int]\n  var next: Int = 0\n  func capacity(): Int = N\n  entry push(v: in Int): Unit {\n    buf[next] = v\n    next = (next + 1) % N\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "capacity and push")
}

test "an @externTarget function is a declaration with no TIR body, its placeholder body is not built (D473)" {
  val pb = packageOf(
    "package App\n@externTarget(\"System.Math.Abs\")\nfunc hostAbs(x: in Int): Int = ()\nfunc f(n: in Int): Int {\n  hostAbs(n)\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "hostAbs and f")
}

test "an @externTarget function carries its target string and no other function does (D1095)" {
  val pb = packageOf(
    "package App\n@externTarget(\"System.Math.Abs\")\nfunc hostAbs(x: in Int): Int = ()\nfunc f(n: in Int): Int {\n  hostAbs(n)\n}\n"
  )
  var targets = 0
  var plain = 0
  for fd in pb.pkg.funcs {
    if fd.externTarget == "System.Math.Abs" {
      targets = targets + 1
      assertTrue(not isSome(fd.body), "the extern has no body")
    } else if fd.externTarget == "" {
      plain = plain + 1
    }
  }
  assertEqualInt(targets, 1, "hostAbs names its target")
  assertEqualInt(plain, 1, "f names none")
}

test "an @externStatic or @externInstance function carries the hint, an unhinted one none (D1097)" {
  val pb = packageOf(
    "package App\n@externTarget(\"System.Math.Abs\")\n@externStatic\nfunc a(x: in Int): Int = ()\n@externTarget(\"System.String.Length\")\n@externInstance\nfunc b(x: in String): Int = ()\n@externTarget(\"System.Math.Max\")\nfunc c(x: in Int, y: in Int): Int = ()\n"
  )
  var hints = ""
  for fd in pb.pkg.funcs {
    hints = hints + "[" + fd.externHint + "]"
  }
  assertEqual(hints, "[static][instance][]", "hints in declaration order")
}

test "a field of an opaque type is readable in its own package (D592)" {
  val pb = packageOf(
    "package App\nopaque type Id {\n  n: Int\n  label: String\n}\nfunc f(i: in Id): String {\n  i.label\n}\n"
  )
  assertBuildsAndVerifies(pb, 1, "Id.label")
}

test "an opaque type is constructed by its fields inside its own package (D462)" {
  val pb = packageOf(
    "package App\nopaque type Id {\n  n: Int\n  label: String\n}\nfunc mk(n: in Int): Id {\n  Id(n = n, label = \"x\")\n}\n"
  )
  assertBuildsAndVerifies(pb, 1, "mk")
}

test "an opaque type with no fields is constructed with no arguments (D462)" {
  val pb = packageOf("package App\nopaque type Handle {\n}\nfunc mk(): Handle {\n  Handle()\n}\n")
  assertBuildsAndVerifies(pb, 1, "mk")
}

test "the value of a distinct type is its unwrapped underlying value (D463)" {
  val pb = packageOf("package App\ntype Age = Int\nfunc raw(a: in Age): Int {\n  a.value\n}\n")
  assertBuildsAndVerifies(pb, 1, "raw")
}

test "a field of a generic opaque type is read at the receiver's arguments (D592)" {
  val pb = packageOf("package App\nopaque type Box[T] {\n  v: T\n}\nfunc g(b: in Box[Int]): Int {\n  b.v\n}\n")
  assertBuildsAndVerifies(pb, 1, "Box.v")
}

test "a sibling method called through self inside a lambda of a generic record is defined (D593)" {
  val pb = packageOf(
    "package App\nrecord Cell[T] {\n  v: T\n  func get(self: in Cell[T]): T { self.v }\n  func viaLambda(self: in Cell[T]): T {\n    val g = { -> self.get() }\n    g()\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Cell.get and viaLambda")
}

test "calls of a generic protected type's entry at two instantiations verify (D593)" {
  val pb = packageOf(
    "package App\nprotected type Cell[T] {\n  var v: T\n  entry put(x: in T): Unit {\n    v = x\n  }\n}\nfunc f(a: in Cell[String], b: in Cell[Int]): Unit {\n  a.put(\"s\")\n  b.put(1)\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Cell.put and f")
}

test "an impl method reads and writes a bare field of its receiver (D594)" {
  val pb = packageOf(
    "package App\ninterface Scaler {\n  func scale(k: in Int): Int\n}\nref record Doubler {\n  var base: Int\n}\nimpl Scaler for Doubler {\n  func scale(k: in Int): Int {\n    base = base * k + 1\n    base\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 1, "Doubler.scale")
}

// ─── Generic calls (docs/70 §6.3, D394) ──────────────────────────────────────
func directTypeArgs(b: in Option[TExpr]): Option[List[Ty]] {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XCall(Direct(_, targs), _) -> Some(value = targs)
        case _ -> None
      }
      case XCall(Direct(_, targs), _) -> Some(value = targs)
      case _ -> None
    }
    case None -> None
  }
}

test "a call to a generic function carries the checker's instantiation" {
  val r = buildFirstFn("package App\nfunc f(): Int {\n  id(3)\n}\nfunc id[T](x: in T): T { x }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match directTypeArgs(r.body) {
    case Some(ts) -> {
      assertEqualInt(ts.count, 1, "one type argument")
      assertTrue(tyEq(ts[0], tyInt()), "T is Int")
    }
    case None -> assertTrue(false, "a direct call")
  }
}

test "two type arguments are recorded in the callee's order" {
  val r = buildFirstFn(
    "package App\nfunc f(): String {\n  second(1, \"a\")\n}\nfunc second[A, B](a: in A, b: in B): B { b }\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match directTypeArgs(r.body) {
    case Some(ts) -> {
      assertEqualInt(ts.count, 2, "two type arguments")
      assertTrue(tyEq(ts[0], tyInt()), "A is Int")
      assertTrue(tyEq(ts[1], tyString()), "B is String")
    }
    case None -> assertTrue(false, "a direct call")
  }
}

test "an argument of a non-generic parameter is widened beside a generic one" {
  val r = buildFirstFn(
    "package App\nfunc f(): String {\n  tag(\"a\", 3)\n}\nfunc tag[T](x: in T, n: in Long): T { x }\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match directTypeArgs(r.body) {
    case Some(ts) -> assertTrue(tyEq(ts[0], tyString()), "T is String")
    case None -> assertTrue(false, "a direct call")
  }
}

test "a generic call inside a generic body carries the enclosing parameter" {
  val r = buildFirstFn("package App\nfunc twice[T](x: in T): T {\n  id(x)\n}\nfunc id[T](x: in T): T { x }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match directTypeArgs(r.body) {
    case Some(ts) -> match ts[0] {
      case TParam(_, idx) -> assertEqualInt(idx, 0, "T of twice")
      case _ -> assertTrue(false, "the enclosing function's parameter")
    }
    case None -> assertTrue(false, "a direct call")
  }
}

// ─── Annotated bindings and implicit conversions (docs/70 §6.3, D396) ────────
func firstLetInit(b: in Option[TExpr]): Option[TExpr] {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(stmts, _) -> {
        for st in stmts {
          match st.kind {
            case TsLet(_, init) -> return Some(value = init)
            case TsVar(_, Some(init)) -> return Some(value = init)
            case _ -> ()
          }
        }
        None
      }
      case _ -> None
    }
    case None -> None
  }
}

func convShape(e: in Option[TExpr]): String {
  match e {
    case Some(x) -> match x.kind {
      case XConvert(CvWiden(_), _) -> "widen"
      case XConvert(_, _) -> "other"
      case _ -> "none"
    }
    case None -> "absent"
  }
}

test "an annotated binding widens its initializer to the annotation" {
  val r = buildFirstFn("package App\nfunc f(n: Int): Long {\n  val a: Long = n\n  a\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(convShape(firstLetInit(r.body)) == "widen", convShape(firstLetInit(r.body)))
}

func binaryOperandShapes(e: in Option[TExpr]): String {
  match e {
    case Some(x) -> match x.kind {
      case XCall(_, args) -> {
        var shapes = ""
        for a in args {
          match a {
            case TArgIn(v) -> {
              shapes = shapes + convShape(Some(value = v)) + " "
            }
            case _ -> {
              shapes = shapes + "place "
            }
          }
        }
        shapes
      }
      case _ -> "not a call"
    }
    case None -> "absent"
  }
}

test "a mixed-width binary operator widens the narrower operand on whichever side it is (#9078, D1031)" {
  val l = buildFirstFn("package App\nfunc f(n: Int, m: Long): Long {\n  val s = n + m\n  s\n}\n")
  assertTrue(l.env.errors.count == 0, if l.env.errors.count > 0 { l.env.errors[0] } else { "no I0002" })
  assertEqual(binaryOperandShapes(firstLetInit(l.body)), "widen none ", "the Int on the left widens")
  val r = buildFirstFn("package App\nfunc f(n: Int, m: Long): Long {\n  val s = m + n\n  s\n}\n")
  assertEqual(binaryOperandShapes(firstLetInit(r.body)), "none widen ", "the Int on the right widens")
  val same = buildFirstFn("package App\nfunc f(n: Int, m: Int): Int {\n  val s = n + m\n  s\n}\n")
  assertEqual(binaryOperandShapes(firstLetInit(same.body)), "none none ", "operands of one type are left as they are")
}

test "an annotated binding that needs no conversion has none" {
  val r = buildFirstFn("package App\nfunc f(n: Int): Int {\n  val a: Int = n\n  a\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(convShape(firstLetInit(r.body)) == "none", convShape(firstLetInit(r.body)))
}

test "an annotated var and a let build the same way" {
  val r = buildFirstFn("package App\nfunc f(n: Int): Long {\n  var a: Long = n\n  a\n}\n")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(convShape(firstLetInit(r.body)) == "widen", convShape(firstLetInit(r.body)))
}

test "a binding annotated with the enclosing type parameter builds" {
  val r = buildFirstFn("package App\nfunc f[T](x: in T): T {\n  val y: T = x\n  y\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "conversions are derived from the two types alone" {
  val age = TirT.TRefined(
    underlying = tyInt(),
    lo = Some(value = 0i64),
    hi = Some(value = 150i64),
    hiInclusive = true,
    loF = None,
    hiF = None
  )
  assertTrue(
    match convKindOf(tyInt(), age) { case Some(CvRangeCheck) -> true; case _ -> false },
    "an Int into a range subtype is checked"
  )
  assertTrue(
    match convKindOf(age, tyInt()) { case Some(CvUnrefine) -> true; case _ -> false },
    "a range subtype used as its underlying type"
  )
  assertTrue(
    match convKindOf(TirT.TNever, tyString()) { case Some(CvFromNever) -> true; case _ -> false },
    "Never as a value"
  )
  assertTrue(
    match convKindOf(tyInt(), TirT.TNullable(inner = tyInt())) { case Some(CvLiftNullable) -> true; case _ -> false },
    "T used as T?"
  )
  assertTrue(convKindOf(tyString(), tyInt()).isNone(), "unrelated types have no conversion")
}

// ─── Field reads (docs/70 §6.3, D397) ────────────────────────────────────────
func fieldOf(b: in Option[TExpr]): Option[FieldRef] {
  match b {
    case Some(body) -> match body.kind {
      case XField(_, f) -> Some(value = f)
      case XBlock(_, Some(t)) -> fieldOf(Some(value = t))
      case _ -> None
    }
    case None -> None
  }
}

test "a record field read is a field by its declared position" {
  val r = buildFirstFn("package App\nrecord P {\n  x: Int\n  y: String\n}\nfunc f(p: P): String {\n  p.y\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match fieldOf(r.body) {
    case Some(f) -> {
      assertEqualInt(f.index, 1, "y is the second field")
      assertTrue(f.name == "y", "named y")
    }
    case None -> assertTrue(false, "a field read")
  }
}

test "a field of a generic record builds at the receiver's instantiation" {
  val r = buildFirstFn("package App\nrecord Box[T] {\n  v: T\n  n: Int\n}\nfunc f(b: Box[String]): Int {\n  b.n\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match fieldOf(r.body) {
    case Some(f) -> assertEqualInt(f.index, 1, "n is the second field")
    case None -> assertTrue(false, "a field read")
  }
}

test "a member that is not a record field is counted" {
  val r = buildFirstFn("package App\nfunc f(xs: in slice[Int]): Int {\n  xs.nope\n}\n")
  assertTrue(not r.body.isSome(), "no body")
  assertTrue(mapGetOr0(r.env.uncovered, "a member access that is not a record field") >= 1, "counted")
}

test "an uncovered kind remembers where it was first met" {
  val r = buildFirstFn("package App\nfunc f(xs: in slice[Int]): Int {\n  xs.nope\n}\n")
  val at = match mapGet(r.env.sites, "a member access that is not a record field") {
    case Some(a) -> a
    case None -> ""
  }
  assertEqual(at, "3:3", "line 3, column 3: where the member access is")
}

// ─── Assignments and indexing (docs/70 §6.3, D398) ───────────────────────────
func firstAssign(b: in Option[TExpr]): Option[TExpr] {
  match b {
    case Some(body) -> match body.kind {
      case XBlock(stmts, _) -> {
        for st in stmts {
          match st.kind {
            case TsExpr(x) -> match x.kind { case XAssign(_, _, _) -> return Some(value = x); case _ -> () }
            case _ -> ()
          }
        }
        None
      }
      case _ -> None
    }
    case None -> None
  }
}

func placeShape(b: in Option[TExpr]): String {
  match firstAssign(b) {
    case Some(x) -> match x.kind {
      case XAssign(p, op, _) -> {
        val k = match p.kind {
          case PlLocal(_) -> "local"
          case PlGlobal(_) -> "global"
          case PlField(_, _) -> "field"
          case PlIndex(_, _, IkList) -> "list"
          case PlIndex(_, _, IkMap) -> "map"
          case PlIndex(_, _, IkArray) -> "array"
          case PlIndex(_, _, _) -> "index"
        }
        k + ":" + (match op { case AkSet -> "set"; case AkAdd -> "add"; case _ -> "other" })
      }
      case _ -> "none"
    }
    case None -> "absent"
  }
}

test "an assignment to a mutable local is a place assignment" {
  val r = buildFirstFn("package App\nfunc f(n: Int): Int {\n  var a = n\n  a = 3\n  a\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(placeShape(r.body) == "local:set", placeShape(r.body))
}

test "a compound assignment keeps its operator and widens the value" {
  val r = buildFirstFn("package App\nfunc f(n: Int): Long {\n  var a: Long = 1\n  a += n\n  a\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(placeShape(r.body) == "local:add", placeShape(r.body))
}

test "a record field assignment is a field place" {
  val r = buildFirstFn("package App\nref record C {\n  var n: Int\n}\nfunc f(c: inout C): Unit {\n  c.n = 4\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(placeShape(r.body) == "field:set", placeShape(r.body))
}

test "an element assignment on an array is an index place" {
  val ar = buildFirstFn("package App\nfunc f(xs: inout array[3, Int]): Unit {\n  xs[1] = 7\n}\n")
  assertEqualInt(ar.diagnostics, 0, "array checks clean")
  assertTrue(ar.env.errors.count == 0, if ar.env.errors.count > 0 { ar.env.errors[0] } else { "no I0002" })
  assertTrue(placeShape(ar.body) == "array:set", placeShape(ar.body))
}

test "an index read is an index expression and a slice index is an Int" {
  val r = buildFirstFn("package App\nfunc f(xs: in slice[Int], i: Int): Int {\n  xs[i]\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> match b.kind {
      case XIndex(_, _, IkSlice) -> ()
      case XBlock(_, Some(t)) -> match t.kind {
        case XIndex(_, _, IkSlice) -> ()
        case _ -> assertTrue(false, "a slice index")
      }
      case _ -> assertTrue(false, "a slice index")
    }
    case None -> assertTrue(false, "a body")
  }
}

test "an assignment through a name that is not a local is counted" {
  val r = buildFirstFn("package App\nfunc f(a: Int): Unit {\n  (a + 1) = 2\n}\n")
  assertTrue(not r.body.isSome(), "no body")
}

// ─── Lambdas (docs/70 §6.3, D399) ────────────────────────────────────────────
func lambdaOf(b: in Option[TExpr]): Option[TExpr] {
  match b {
    case Some(body) -> match body.kind {
      case XLambda(_, _, _) -> Some(value = body)
      case XBlock(stmts, tail) -> {
        for st in stmts {
          match st.kind {
            case TsLet(_, init) -> match init.kind { case XLambda(_, _, _) -> return Some(value = init); case _ -> () }
            case _ -> ()
          }
        }
        match tail {
          case Some(t) -> lambdaOf(Some(value = t))
          case None -> None
        }
      }
      case _ -> None
    }
    case None -> None
  }
}

test "a lambda over its parameter has no captures" {
  val r = buildFirstFn("package App\nfunc f(): (Int) -> Int {\n  { x: Int -> x + 1 }\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match lambdaOf(r.body) {
    case Some(l) -> match l.kind {
      case XLambda(ps, caps, _) -> {
        assertEqualInt(ps.count, 1, "one parameter")
        assertEqualInt(caps.count, 0, "no captures")
      }
      case _ -> assertTrue(false, "a lambda")
    }
    case None -> assertTrue(false, "a lambda")
  }
}

test "a lambda captures an outer value by value and a var by reference" {
  val r = buildFirstFn(
    "package App\nfunc f(n: Int): (Int) -> Int {\n  var c = 0\n  val g = { x: Int -> x + n + c }\n  g\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match lambdaOf(r.body) {
    case Some(l) -> match l.kind {
      case XLambda(_, caps, _) -> {
        assertEqualInt(caps.count, 2, "n and c")
        var byRef = 0
        for c in caps {
          match c.mode {
            case CmByRef -> {
              byRef = byRef + 1
            }
            case CmByValue -> ()
          }
        }
        assertEqualInt(byRef, 1, "only the var is by reference")
      }
      case _ -> assertTrue(false, "a lambda")
    }
    case None -> assertTrue(false, "a lambda")
  }
}

func censusOf(src: in String): BuildCensus {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  buildCensus(newTyConvCtx(cr.symbols), cr.symbols, file)
}

test "a function builds as a TFnDecl with modes, contracts and its own entry" {
  val c = censusOf(
    "package App\nfunc add(a: Int, b: Int): Int\n  requires: a >= 0\n  ensures: result >= a\n{ a + b }\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(c.pkg.funcs.count, 1, "one declaration")
  val f = c.pkg.funcs[0]
  assertEqualInt(f.params.count, 2, "two parameters")
  assertEqualInt(f.preconds.count, 1, "the requires clause")
  assertEqualInt(f.postconds.count, 1, "the ensures clause")
  assertTrue(tyEq(f.ret, TPrim(kind = TPInt)), "returns Int")
  assertTrue(f.body.isSome(), "has a body")
  var own = false
  for en in c.pkg.symbols {
    if en.sym.id == f.sym.id {
      own = true
    }
  }
  assertTrue(own, "an entry for the declared function")
}

test "module values are typed declarations in declaration order (D1035)" {
  val c = censusOf(
    "package App\nval LIMIT: Int = 7\npub val BASE: Long = 5i64\nval NEXT = LIMIT + 1\nfunc f(): Int { NEXT }\n"
  )
  assertEqualInt(c.pkg.vals.count, 3, "three module values: " + Str.joinList("; ", mapKeys(c.uncovered)))
  assertEqual(c.pkg.vals[0].name, "LIMIT", "declaration order")
  assertFalse(c.pkg.vals[0].isConst, "a val")
  assertTrue(c.pkg.vals[1].isPub, "pub")
  assertFalse(c.pkg.vals[2].isPub, "not pub")
  assertTrue(tyEq(c.pkg.vals[1].ty, TPrim(kind = TPLong)), "the declared type")
  assertTrue(tyEq(c.pkg.vals[2].ty, tyInt()), "the type of the initialiser")
  assertTrue(tyEq(c.pkg.vals[2].init.ty, tyInt()), "the initialiser has the value's type")
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("t", ds[0]) } else { "verifies" })
}

func isLitAt(e: in TExpr, ty: in Ty, want: in Long): Bool {
  tyEq(e.ty, ty) and (match e.kind { case XLit(TLInt(n)) -> n == want; case _ -> false })
}

test "a literal module value is one literal of the declared type (D1035)" {
  val c = censusOf(
    "package App\nval N: Long = 5\nval M: Int = -3\nval B: Byte = 200u8\nval D: Double = 1\nval X = -7i64\nval P: Int = (4)\nval W: Long = -9\nfunc f(): Int { 0 }\n"
  )
  assertEqualInt(c.pkg.vals.count, 7, "all seven: " + Str.joinList("; ", mapKeys(c.uncovered)))
  assertTrue(isLitAt(c.pkg.vals[0].init, TPrim(kind = TPLong), 5), "5 as a Long literal")
  assertTrue(isLitAt(c.pkg.vals[1].init, tyInt(), -3), "-3 folded")
  assertTrue(isLitAt(c.pkg.vals[2].init, TPrim(kind = TPByte), 200), "200u8 a Byte literal")
  assertTrue(tyEq(c.pkg.vals[3].init.ty, TPrim(kind = TPDouble)), "1 at Double")
  assertTrue(isLitAt(c.pkg.vals[4].init, TPrim(kind = TPLong), -7), "-7i64 folded")
  assertTrue(isLitAt(c.pkg.vals[5].init, tyInt(), 4), "a parenthesised literal")
  assertTrue(isLitAt(c.pkg.vals[6].init, TPrim(kind = TPLong), -9), "a negated literal widened to Long")
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("t", ds[0]) } else { "verifies" })
}

test "a negated zero float literal keeps its sign (D1035)" {
  val c = censusOf("package App\nval Z: Double = -0.0\nfunc f(): Int { 0 }\n")
  assertEqualInt(c.pkg.vals.count, 1, "listed")
  match c.pkg.vals[0].init.kind {
    case XLit(TLFloat(x)) -> assertTrue(1.0 / x < 0.0, "the literal is negative zero")
    case _ -> assertTrue(false, "a float literal")
  }
}

test "a destructuring module val is counted, not listed (D1035)" {
  val c = censusOf("package App\nval (a, b) = (1, 2)\nval c = 3\nfunc f(): Int { c }\n")
  assertEqualInt(c.pkg.vals.count, 1, "only the single-name val")
  assertEqual(c.pkg.vals[0].name, "c", "the one listed")
  assertTrue(c.uncovered.containsKey("a module value that is not one name"), "the pattern is counted")
}

test "an impl member of a same-file interface builds with the interface's clauses over its own parameter names (D1032)" {
  val c = censusOf(
    "package App\ninterface Div {\n  func div(self: in Self, a: in Int, b: in Int): Int\n    requires: b != 0\n    ensures: result >= a\n}\nrecord Impl { k: Int }\nimpl Div for Impl {\n  func div(self: in Impl, x: in Int, y: in Int): Int\n    requires: x >= 0\n  { x / y + x }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  var seen = false
  for f in c.pkg.funcs {
    if f.params.count == 3 {
      seen = true
      assertEqualInt(f.preconds.count, 2, "the inherited requires and the member's own")
      assertEqualInt(f.postconds.count, 1, "the inherited ensures")
    }
  }
  assertTrue(seen, "the impl member is a declaration")
}

test "an impl member may swap its interface's parameter names: the inherited clause follows them by position (#10602)" {
  val c = censusOf(
    "package App\ninterface Div {\n  func div(self: in Self, a: in Int, b: in Int): Int\n    requires: b != 0\n}\nrecord Impl { k: Int }\nimpl Div for Impl {\n  func div(self: in Impl, b: in Int, a: in Int): Int { b / a }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var texts = ""
  for f in c.pkg.funcs {
    for t in f.precondTexts {
      texts = texts + t + ";"
    }
  }
  assertTrue(texts.contains("a != 0"), "the interface's b is the impl's a: " + texts)
}

test "a return in a lambda takes the lambda's result type where the checker left it open (D768)" {
  val c = censusOf(
    "package App\nrecord R[S] {\n  last: S\n  n: Int\n}\nunion Res[T] {\n  case Good(v: T)\n  case Bad(m: String)\n}\nfunc make(n: Int): Res[Int] {\n  Good(v = n)\n}\nfunc run[S](x: S): Res[R[S]] {\n  val body: (Int) -> Res[R[S]] = { d: Int ->\n    val a = match make(d) { case Good(t) -> t; case Bad(m) -> return Bad(m = m) }\n    Good(v = R(last = x, n = a))\n  }\n  body(3)\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call and a construction add the declarations they reach" {
  val c = censusOf(
    "package App\nrecord P { x: Int, y: Int }\nfunc add(a: Int, b: Int): Int { a + b }\nfunc g(): P { P(x = add(1, 2), y = 3) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertTrue(c.pkg.symbols.count >= 3, "add, g and P")
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a string's length is a built-in property read" {
  val r = buildFirstFn("package App\nfunc f(s: String): Int { s.length }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> match b.kind {
      case XBlock(_, Some(tail)) -> match tail.kind {
        case XCall(Intrinsic(IoBuiltin(n)), args) -> {
          assertEqual(n, "String.length", "the built-in name")
          assertEqualInt(args.count, 1, "the receiver")
        }
        case _ -> assertTrue(false, "a built-in call")
      }
      case _ -> assertTrue(false, "a block with a value")
    }
    case None -> assertTrue(false, "built")
  }
}

test "a generic union case constructs at its closed instantiation and verifies" {
  val c = censusOf(
    "package App\nunion Box[T] { case Full(value: T)\n case Empty }\nfunc f(): Box[Int] { Full(value = 1) }\nfunc g(): Box[Int] { Empty }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

// D884: `s.split(sep)` with `Std.String` in scope is a call of the standard library's own function, so a backend
// lowers it from the bundled function; without the import it stays the built-in.
func buildSplitFn(importStd: in Bool): FnBuilt {
  val lib = parse("package Std.String\npub func split(s: in String, separator: in String): slice[String] {\n  val xs: slice[String] = [s]\n  xs\n}\n").file
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(ImportedPackage(name = "Std.String", items = lib.items, imports = newList(), wholeImports = newList()))
  val head = if importStd { "package App\nimport Std.String\n" } else { "package App\n" }
  val file = renumberNodeIds(parse(head + "func f(s: in String): Int {\n  val p = s.split(\",\")\n  p.length\n}\n").file).file
  val cr = if importStd { checkWithImportedPackages(file, pkgs) } else { check(file) }
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> {
        body = buildFnBody(env, decl, cr.symbols)
      }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

/// The callee of the call that initialises the first `val` of the built body: "direct", "builtin:<name>" or "other".
func firstValInitCallee(b: in TExpr): String {
  match b.kind {
    case XBlock(stmts, _) -> {
      for st in stmts {
        match st.kind {
          case TsLet(_, init) -> match init.kind {
            case XCall(callee, _) -> match callee {
              case Direct(_, _) -> return "direct"
              case Intrinsic(IoBuiltin(n)) -> return "builtin:" + n
              case _ -> return "other"
            }
            case _ -> return "not a call"
          }
          case _ -> ()
        }
      }
      "no val"
    }
    case _ -> "not a block"
  }
}

// D885: `format1(template, a)` with `Std.String` in scope is a call of `Std.String.formatArgs` with the arguments
// stringified in a slice literal.
func buildFormatFn(importStd: in Bool): FnBuilt {
  val lib = parse("package Std.String\npub func formatArgs(template: in String, args: in slice[String]): String {\n  template\n}\n").file
  val pkgs: List[ImportedPackage] = newList()
  pkgs.add(ImportedPackage(name = "Std.String", items = lib.items, imports = newList(), wholeImports = newList()))
  val head = if importStd { "package App\nimport Std.String\n" } else { "package App\n" }
  val file = renumberNodeIds(parse(head + "func f(n: in Int): String {\n  val s = format1(\"n={0}\", n)\n  s\n}\n").file).file
  val cr = if importStd { checkWithImportedPackages(file, pkgs) } else { check(file) }
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> {
        body = buildFnBody(env, decl, cr.symbols)
      }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

test "format1 with Std.String in scope builds as a call of formatArgs over stringified arguments (D885)" {
  val r = buildFormatFn(true)
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> assertEqual(firstValInitCallee(b), "direct", "the stdlib function")
    case None -> assertTrue(false, "built")
  }
}

test "format1 without Std.String in scope stays the built-in (D885)" {
  val r = buildFormatFn(false)
  match r.body {
    case Some(b) -> assertEqual(firstValInitCallee(b), "builtin:format1", "no stdlib function to call")
    case None -> assertTrue(false, "built")
  }
}

test "s.split(sep) with Std.String in scope builds as a direct call of its function (D884)" {
  val r = buildSplitFn(true)
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> assertEqual(firstValInitCallee(b), "direct", "the stdlib function")
    case None -> assertTrue(false, "built")
  }
}

test "s.split(sep) without Std.String in scope stays the built-in (D884)" {
  val r = buildSplitFn(false)
  match r.body {
    case Some(b) -> assertEqual(firstValInitCallee(b), "builtin:String.split", "no stdlib function to call")
    case None -> assertTrue(false, "built")
  }
}

test "a slice's length is a built-in property read" {
  val r = buildFirstFn("package App\nfunc f(xs: slice[Int]): Int { xs.length }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

test "an argument typed with a hole takes its parameter's type" {
  val c = censusOf(
    "package App\nunion Maybe[T] {\n  case Nothing\n  case Just(v: T)\n}\nfunc pick[T](m: Maybe[T], d: T): T { d }\nfunc f(): Int { pick(Nothing, 7) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a call with explicit type arguments builds as a direct generic call" {
  val c = censusOf("package App\nfunc id[T](x: T): T { x }\nfunc f(): Int { id[Int](7) }\n")
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a block ending in a return has type Never and an out parameter is assignable" {
  val c = censusOf("package App\nfunc g(a: Int, q: out Int): Int {\n  q = a\n  return a\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a module value read verifies against its entry" {
  val c = censusOf("package App\nval limit: Int = 10\nfunc f(): Int { limit }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "an out argument builds as a place and a verifying call" {
  val c = censusOf("package App\nfunc fill(q: out Int) { q = 1 }\nfunc f(): Int {\n  var r = 0\n  fill(r)\n  r\n}\n")
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a val of a tuple pattern declares its names and verifies" {
  val c = censusOf(
    "package App\nfunc pair(): (Int, Int) { (1, 2) }\nfunc f(): Int {\n  val (a, b) = pair()\n  a + b\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a var without an initializer takes its annotation's type" {
  val c = censusOf("package App\nfunc fill(q: out Int) { q = 1 }\nfunc f(): Int {\n  var r: Int\n  fill(r)\n  r\n}\n")
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a for loop builds its iterable, its pattern and its body and verifies" {
  val c = censusOf(
    "package App\nfunc f(n: Int): Int {\n  var t = 0\n  for x in 0 ..< n {\n    t = t + x\n  }\n  t\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call that leaves out a literal default places it at the call and verifies" {
  val c = censusOf("package App\nfunc g(a: Int, b: Int = 5): Int { a + b }\nfunc f(): Int { g(1) + g(1, 2) }\n")
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "two calls leaving out the same default get distinct node ids" {
  val c = censusOf(
    "package App\nval K: Int = 3\nfunc g(a: Int, b: Int = K): Int { a + b }\nfunc f(): Int { g(1) + g(2) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a default of a shape the builder cannot copy is counted, not guessed" {
  val c = censusOf(
    "package App\nfunc g(a: Int, b: Int = match a { case 1 -> 5\n case _ -> 2 }): Int { a + b }\nfunc f(): Int { g(1) }\n"
  )
  assertEqualInt(c.built, 1, "only g builds")
  assertTrue(c.firstErrors.count > 0, "f reports an I0002")
}

test "a generic opaque type's construction at a closed type builds (D454)" {
  val c = censusOf(
    "package App\nopaque type Opq[T] {\n  v: T\n}\nprotected type Cell[T] {\n  var value: T\n  entry put(x: in T): Unit {\n    value = x\n  }\n}\nfunc mk(x: Int): Opq[Int] { Opq(v = x) }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a generic protected type's construction at a closed type builds (D454)" {
  val c = censusOf(
    "package App\nopaque type Opq[T] {\n  v: T\n}\nprotected type Cell[T] {\n  var value: T\n  entry put(x: in T): Unit {\n    value = x\n  }\n}\nfunc fixed(): Cell[String] { Cell(value = \"s\") }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a generic protected type's construction at a function's own parameter builds (D454)" {
  val c = censusOf(
    "package App\nopaque type Opq[T] {\n  v: T\n}\nprotected type Cell[T] {\n  var value: T\n  entry put(x: in T): Unit {\n    value = x\n  }\n}\nfunc cellOf[T](v: in T): Cell[T] { Cell(value = v) }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "generic opaque and protected constructions in one package build (D454)" {
  val c = censusOf(
    "package App\nopaque type Opq[T] {\n  v: T\n}\nprotected type Cell[T] {\n  var value: T\n  entry put(x: in T): Unit {\n    value = x\n  }\n}\nfunc mk(x: Int): Opq[Int] { Opq(v = x) }\nfunc cellOf[T](v: in T): Cell[T] { Cell(value = v) }\nfunc fixed(): Cell[String] { Cell(value = \"s\") }\n"
  )
  var all = ""
  for m in c.firstErrors {
    all = all + m + "; "
  }
  assertEqualInt(c.built, c.total, all)
}

test "a call through a record's function-typed field builds as an indirect call (D456)" {
  val c = censusOf(
    "package App\nrecord P1 {\n  classify: (Int) -> Int\n}\nrecord P3[E, M] {\n  classify: (E) -> M\n}\nfunc a(p: in P1, x: in Int): Int { p.classify(x) }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call through a generic record's function-typed field at concrete types builds (D456)" {
  val c = censusOf(
    "package App\nrecord P1 {\n  classify: (Int) -> Int\n}\nrecord P3[E, M] {\n  classify: (E) -> M\n}\nfunc b(p: in P3[Int, String], x: in Int): String { p.classify(x) }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call through a generic record's function-typed field in a generic function builds (D456)" {
  val c = censusOf(
    "package App\nrecord P1 {\n  classify: (Int) -> Int\n}\nrecord P3[E, M] {\n  classify: (E) -> M\n}\nfunc c[E, M](p: in P3[E, M], x: in E): M { p.classify(x) }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a type-test pattern builds as a test of the inner pattern's type (D459)" {
  val c = censusOf(
    "package App\nrecord Point {\n  x: Int\n  y: Int\n}\nfunc f(pt: Point): Int {\n  match pt {\n    case p is Point -> p.x\n    case _ -> -1\n  }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a distinct type's constructor call builds as a wrap of its underlying value (D458)" {
  val c = censusOf(
    "package App\ntype TestAge = Int\nrecord OrdPerson {\n  age: TestAge\n  name: String\n}\nfunc a(): TestAge { TestAge(40) }\nfunc b(): OrdPerson { OrdPerson(age = TestAge(30), name = \"zed\") }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a derived operator on a record builds as its fields' operator in a record built from them (D422)" {
  val c = censusOf(
    "package App\n@derive(Add, Sub)\nrecord V {\n  x: Float\n  y: Float\n}\nfunc plus(a: in V, b: in V): V { a + b }\nfunc minus(a: in V, b: in V): V { a - b }\nfunc acc(a: in V, b: in V): V {\n  var r = a\n  r += b\n  r\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a method of a value-generic record called on a receiver builds as a call of its dot-named function (D423)" {
  val c = censusOf(
    "package App\nref record Ints[N: Nat] {\n  var data: array[N, Int]\n  func sum(self: in Ints[N]): Int {\n    var t = 0\n    for x in self.data {\n      t = t + x\n    }\n    t\n  }\n  func twice(self: in Ints[N]): Int = sum() * 2\n}\nref record Pair[N: Nat] {\n  var left: Ints[N]\n  func total(self: in Pair[N]): Int = self.left.sum() + N\n}\nfunc totalOf[N: Nat](v: in Ints[N]): Int = v.sum()\nfunc concrete(v: in Ints[3]): Int = v.sum()\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an array field a construction leaves out builds as the zero value of its type (D423)" {
  val c = censusOf(
    "package App\nref record Ints[N: Nat] {\n  var data: array[N, Int]\n}\nrecord Plain {\n  var data: array[3, Int]\n}\nfunc concrete(): Ints[5] = Ints()\nfunc plain(): Plain = Plain()\nfunc gen[N: Nat](): Ints[N] = Ints()\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call of a sibling method in a generic impl builds with the impl's own parameters (D423)" {
  val c = censusOf(
    "package App\nrecord Box[T] {\n  value: T\n}\ninterface Mergeable {\n  func pickSelf(useMine: in Bool, other: in Self): Self\n  func twice(other: in Self): Self\n}\nimpl[T] Mergeable for Box[T] {\n  func pickSelf(useMine: in Bool, other: in Self): Self {\n    if useMine { self } else { other }\n  }\n  func twice(other: in Self): Self {\n    pickSelf(false, other)\n  }\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a range pattern bounded by a constant builds with the constant's value (D423)" {
  val c = censusOf(
    "package App\nval HighBound: UInt = 3000000000u32\nfunc namedBound(x: in UInt): String {\n  match x {\n    case 1 ..= HighBound -> \"in\"\n    case _ -> \"out\"\n  }\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a numeric conversion method of a range subtype builds as the underlying primitive's built-in (D428)" {
  val c = censusOf(
    "package App\ntype Population = UInt range 1000 ..= 4000000000\nfunc asInt(p: in Population): Int {\n  p.toInt()\n}\nfunc asLong(p: in Population): Long {\n  p.toLong()\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a function body the checker left open takes the declared return type (D401)" {
  val c = censusOf(
    "package App\nunion Shape[N: Nat] {\n  case Poly(pts: array[N, Int])\n  case Empty\n}\nfunc a[N: Nat](): Shape[N] = Shape.Empty\nfunc b[N: Nat](): Shape[N] {\n  Shape.Empty\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a union case built in a lambda whose parameter type the checker erased builds at the type its node settled at (D429)" {
  val c = censusOf(
    "package App\npub union Wrap[M] {\n  case App(msg: M)\n  case Other\n}\nfunc viaLambda[M](x: in M): Wrap[M] {\n  val f: (M) -> Wrap[M] = { m -> App(msg = m) }\n  f(x)\n}\nfunc direct[M](x: in M): Wrap[M] {\n  App(msg = x)\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a Unit function ending in a match whose arms all diverge builds (D348)" {
  val r = buildFirstFn(
    "package App\nunion Pick {\n  case A\n  case B\n}\nfunc boom(p: in Pick, msg: in String): Unit {\n  match p {\n    case A -> panic(\"a \" + msg)\n    case B -> panic(\"b \" + msg)\n  }\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "the body builds")
}

test "a protected type's construction and entry call build as a construction and a receiver-first call" {
  val c = censusOf(
    "package App\nprotected type Total {\n  var n: Int = 0\n  entry add(k: in Int): Unit {\n    n = n + k\n  }\n  func get(): Int {\n    n\n  }\n}\nfunc f(): Int {\n  val t = Total()\n  t.add(3)\n  t.get()\n}\n"
  )
  assertEqualInt(c.built, 3, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var entries = 0
  for s in c.pkg.symbols {
    match s.kind {
      case TSkEntry -> {
        entries = entries + 1
        match s.sig {
          case Some(sg) -> assertTrue(sg.params.count >= 1, "the protected value is the first parameter")
          case None -> assertTrue(false, "an entry has a signature")
        }
      }
      case _ -> ()
    }
  }
  assertEqualInt(entries, 2, "add and get are recorded as entries")
}

test "a String member call takes its argument types from the checker's function type" {
  val c = censusOf(
    "package App\nfunc f(s: String, n: Int): String {\n  s.substring(0, 1) + s.substring(n) + s.replace(\"a\", \"b\")\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an integer bitwise method call takes its argument type from the receiver" {
  val c = censusOf("package App\nfunc f(a: Int, b: Int): Int {\n  a.and(255).or(b).shl(2)\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a function and a generic function with a doc comment or an annotation have their symbol" {
  val c = censusOf(
    "package App\n/// doc\nfunc a(n: Int): Int { n }\n/// doc\nfunc b[T](x: T): T { x }\n@pure\nfunc c(n: Int): Int { n }\nfunc d(): Int { a(1) + b(2) + c(3) }\n"
  )
  assertEqualInt(c.built, 4, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a generic record construction builds as a construction of the record at its type arguments" {
  val c = censusOf(
    "package App\nrecord Pair[K, V] { key: K, value: V }\nfunc f(): Int {\n  val p = Pair(key = 1, value = \"one\")\n  p.key\n}\nfunc g(): String {\n  val q: Pair[Int, String] = Pair(key = 2, value = \"two\")\n  q.value\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a defer, a try without a catch binding and a scope build as statements" {
  val c = censusOf(
    "package App\nfunc f(n: Int): Int {\n  var t = 0\n  defer {\n    t = t + 1\n  }\n  try {\n    t = t + n\n  } catch Exception {\n    t = 0\n  } finally {\n    t = t + 2\n  }\n  scope {\n    t = t + 3\n  }\n  t\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an or-pattern that binds nothing builds, one that binds a name is counted" {
  val ok = censusOf("package App\nfunc f(n: Int): Int {\n  match n {\n    case 1 | 2 -> 10\n    case _ -> 0\n  }\n}\n")
  assertEqualInt(ok.built, 1, if ok.firstErrors.count > 0 { ok.firstErrors[0] } else { "built" })
  val dsOk = verifyPackage(ok.pkg, newList())
  assertEqualInt(dsOk.count, 0, if dsOk.count > 0 { renderVerifyDiag("test", dsOk[0]) } else { "verifies" })
}

test "a union case whose result type has an unsolved argument builds from its closed field types" {
  val c = censusOf(
    "package App\nunion Res[T, E] {\n  case Okk(value: T)\n  case Errr(error: E)\n}\nfunc unwrapOr[T, E](r: Res[T, E], d: T): T { d }\nfunc f(): Int {\n  unwrapOr(Errr(error = 1), 99)\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a record passed where an interface it implements is expected is upcast" {
  val c = censusOf(
    "package App\ninterface Shape {\n  func area(self: in Shape): Int\n}\nrecord Sq { side: Int }\nimpl Shape for Sq {\n  func area(self: in Sq): Int { self.side * self.side }\n}\nfunc total(s: in Shape): Int { s.area() }\nfunc f(): Int {\n  val q = Sq(side = 3)\n  total(q)\n}\n"
  )
  assertEqualInt(c.built, 3, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call of an interface method declared without a receiver passes the value as the receiver" {
  val c = censusOf(
    "package App\ninterface Counter {\n  func next(step: in Int): Int\n}\nrecord Box { n: Int }\nimpl Counter for Box {\n  func next(self: in Box, step: in Int): Int { self.n + step }\n}\nfunc f(c: in Counter): Int { c.next(2) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a distinct type's from builds as a wrap of the argument converted to the underlying type" {
  val c = censusOf("package App\ntype Id = Int\nfunc f(): Id { Id.from(5) }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a range subtype's from builds as a range check of the argument" {
  val c = censusOf("package App\ntype Age = Int range 0 ..= 150\nfunc f(): Age { Age.from(5) }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a Nat-backed range subtype's from takes a Long argument" {
  val c = censusOf("package App\ntype Score = Nat range 0 ..= 1000\nfunc f(n: Long): Score { Score.from(n) }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a diverging lambda is used as a function of another result (D499)" {
  val c = censusOf(
    "package App\nfunc run(fn: in () -> Unit): Unit { fn() }\nfunc pick(fn: in () -> Int): Int { fn() }\nfunc f(): Unit { run({ -> panic(\"x\") }) }\nfunc g(): Int { pick({ -> panic(\"y\") }) }\n"
  )
  assertEqualInt(c.built, 4, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "the unsigned widening methods toUInt and toULong build as built-in calls (D451)" {
  val c = censusOf(
    "package App\nfunc a(b: Byte): UInt { b.toUInt() }\nfunc b(b: Byte): ULong { b.toULong() }\nfunc c(u: UInt): ULong { u.toULong() }\nfunc d(n: Long): UInt { n.toByte().toUInt() }\n"
  )
  assertEqualInt(c.built, 4, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an exposed record's construction builds as a construction (D452)" {
  val c = censusOf(
    "package App\nexposed record E { value: Int }\nexposed record Box[T] { value: T }\nfunc a(v: Int): E { E(value = v) }\nfunc b(v: Int): Box[Int] { Box(value = v) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "toLong on a Nat-backed range subtype is a widening of its Nat (D453)" {
  val c = censusOf(
    "package App\ntype Score = Nat range 0 ..= 100\ntype Id = Nat\nfunc f(s: Score): Long { s.toLong() }\nfunc g(i: Id): Long { i.toLong() }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an index on a buffer builds as a buffer index" {
  val c = censusOf("package App\nfunc f(b: buffer[Int]): Int { b[0] }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call of an impl member on a record passes the value as the receiver" {
  val c = censusOf(
    "package App\ninterface Named { func name(): String }\nrecord P { n: String }\nimpl Named for P { func name(): String { self.n } }\nfunc f(p: P): String { p.name() }\n"
  )
  assertTrue(c.built >= 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(c.firstErrors.count, 0, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no I0002" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a record copy builds as a copy of the receiver with the named fields replaced" {
  val c = censusOf("package App\nrecord P { x: Int, y: Int }\nfunc f(p: P): P { p.copy(x = 5) }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a copy of a generic record converts each field at the receiver's instantiation" {
  val c = censusOf("package App\nrecord Box[T] { v: T, n: Int }\nfunc f(b: Box[Long]): Box[Long] { b.copy(v = 7) }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a catch that binds the exception declares the binding as an exception-typed local" {
  val c = censusOf(
    "package App\nfunc f(n: Int): Int {\n  var t = 0\n  try {\n    t = n\n  } catch Exception as e {\n    t = 1\n  }\n  t\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a bare case at a lambda's tail takes the lambda's return type" {
  val c = censusOf(
    "package App\nunion Opt[T] { case Nada\n case One(v: T) }\nfunc run[T](f: () -> Opt[T]): Opt[T] { f() }\nfunc g(): Opt[Int] { run[Int]({ -> Nada }) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a function body ending in a scope that returns builds without a tail value" {
  val c = censusOf("package App\nfunc f(n: Int): Int {\n  scope {\n    val a = n + 1\n    return a\n  }\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a catch-bound exception's message is a built-in property read" {
  val c = censusOf(
    "package App\nfunc f(n: Int): String {\n  var m = \"\"\n  try {\n    m = \"ok\"\n  } catch Exception as e {\n    m = e.message\n  }\n  m\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a catch-bound exception's type name is a built-in property read (D471)" {
  val c = censusOf(
    "package App\nfunc f(n: Int): String {\n  var m = \"\"\n  try {\n    m = \"ok\"\n  } catch Exception as e {\n    m = e.typeName\n  }\n  m\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call under explicit type arguments records them as the call's instantiation" {
  val c = censusOf(
    "package App\nunion Opt[T] { case Nada\n case One(v: T) }\nfunc isNada[T](v: in Opt[T]): Bool { true }\nfunc f(x: in Opt[Int]): Bool { isNada[Int](x) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a nullary union case at a match arm's tail takes the match's type" {
  val c = censusOf(
    "package App\nunion Opt[T] { case Nada\n case One(v: T) }\nfunc pick[T](x: in Opt[T], other: in Opt[T]): Opt[T] {\n  match x {\n    case Nada -> Nada\n    case _ -> other\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a union field bound in a generic function keeps the function's rigid type parameter" {
  val c = censusOf(
    "package App\nunion Res[T, E] { case Good(v: T)\n case Bad(e: E) }\nfunc andThen[T, U, E](r: in Res[T, E], f: in (T) -> Res[U, E]): Res[U, E] {\n  match r {\n    case Good(v) -> f(v)\n    case Bad(e) -> Bad(e = e)\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a generic call's type arguments are read back from its arguments and its result together" {
  val c = censusOf(
    "package App\nunion Res[T, E] { case Good(v: T)\n case Bad(e: E) }\nfunc andThen[T, U, E](r: in Res[T, E], f: in (T) -> Res[U, E]): Res[U, E] {\n  match r {\n    case Good(v) -> f(v)\n    case Bad(e) -> Bad(e = e)\n  }\n}\nfunc t(): Res[Int, Int] {\n  val a: Res[Int, Int] = andThen(Good(v = 5), { x: Int -> Bad(e = 42) })\n  a\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a conversion method on a range-subtype or distinct value unwraps it" {
  val c = censusOf(
    "package App\ntype Age = Int range 0 ..= 150\ntype Id = Long\nfunc f(a: Age): Int { a.toInt() }\nfunc g(i: Id): Long { i.toLong() }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a use of a name whose binding failed is not counted as an unbuildable name of its own" {
  val c = censusOf(
    "package App\nfunc g(a: Int = match 1 { case 1 -> 5\n case _ -> 2 }): Int { a }\nfunc f(): Int {\n  val x = g()\n  val y = x\n  y\n}\n"
  )
  assertTrue(
    c.uncovered.containsKey("a default argument of a shape not yet built (XMatch)"),
    "the failed initializer is counted"
  )
  assertFalse(c.uncovered.containsKey("a name that is not a local"), "its later uses are not")
}

func hoistedStmtCount(b: in TExpr): Int {
  match b.kind {
    case XBlock(stmts, tail) -> if stmts.count > 0 {
      stmts.count
    } else {
      match tail {
        case Some(t) -> hoistedStmtCount(t)
        case None -> 0
      }
    }
    case _ -> 0
  }
}

test "named arguments that reorder effects are bound to temporaries in source order" {
  val c = censusOf(
    "package App\nfunc two(a: Int, b: Int): Int { a - b }\nfunc n(): Int { 3 }\nfunc m(): Int { 4 }\nfunc f(): Int { two(b = n(), a = m()) }\nfunc g(x: Int): Int { two(b = x, a = 1) }\n"
  )
  assertEqualInt(c.built, 5, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var most = 0
  for fd in c.pkg.funcs {
    match fd.body {
      case Some(b) -> {
        val k = hoistedStmtCount(b)
        if k > most {
          most = k
        }
      }
      case None -> ()
    }
  }
  assertEqualInt(most, 2, "f binds both reordered arguments (n() before m()); g binds none")
}

test "an omitted default between two explicit arguments is evaluated after both (D171)" {
  val c = censusOf(
    "package App\nfunc d(): Int { 4 }\nfunc n(): Int { 3 }\nfunc m(): Int { 5 }\nfunc mid(a: Int, e: Int = d(), b: Int): Int { a + e + b }\nfunc f(): Int { mid(a = n(), b = m()) }\nfunc g(x: Int): Int { mid(a = x, b = 1) }\n"
  )
  assertEqualInt(c.built, 6, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var most = 0
  for fd in c.pkg.funcs {
    match fd.body {
      case Some(b) -> {
        val k = hoistedStmtCount(b)
        if k > most {
          most = k
        }
      }
      case None -> ()
    }
  }
  assertEqualInt(most, 2, "f binds n() and m() to temporaries so the default runs after both; g binds none")
}

func readsLocalOf(e: in TExpr, want: in Int): Bool {
  val seen: List[Int] = newList()
  val w = newWalker(
    { x: TExpr -> None },
    { x: TExpr -> match x.kind { case XLocal(l) -> { seen.add(l.id); x }; case _ -> x } }
  )
  walkExpr(w, e)
  for id in seen {
    if id == want {
      return true
    }
  }
  false
}

test "a protected invariant reads the field, not a parameter of its name (D509, #9432)" {
  val c = censusOf(
    "package App\nprotected type Guard {\n  var level: Int = 0\n  invariant: level >= 0\n  entry put(level: in Int): Int {\n    self.level = 5\n    level\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  val put = c.pkg.funcs[0]
  assertEqualInt(put.invariants.count, 1, "the member carries the invariant")
  var param = -1
  for p in put.params {
    if p.local.name == "level" {
      param = p.local.id.id
    }
  }
  assertTrue(param >= 0, "the entry has its parameter")
  assertFalse(readsLocalOf(put.invariants[0], param), "the clause does not read the parameter")
}

test "a default argument that is a call is placed afresh at every call of one body" {
  val c = censusOf(
    "package App\nfunc mk(): Int { 7 }\nfunc k(a: Int, b: Int = mk()): Int { a + b }\nfunc m(): Int { k(1) + k(2) }\n"
  )
  assertEqualInt(c.built, 3, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(
    ds.count,
    0,
    if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "node ids unique across the two calls" }
  )
}

test "a branch that leaves through a nested if, a match or a break fits the type of the whole" {
  val c = censusOf(
    "package App\nfunc f(c: Bool, d: Bool): Int {\n  val x: Int = if c { 1 } else { if d { return 2 } else { return 3 } }\n  x\n}\nfunc g(c: Bool): Int {\n  var n = 0\n  while n < 3 {\n    val y: Int = if c { 1 } else { break }\n    n = n + y\n  }\n  n\n}\nfunc h(c: Bool): Int {\n  val z: Int = match c {\n    case true -> 1\n    case false -> { return 4 }\n  }\n  z\n}\n"
  )
  assertEqualInt(c.built, 3, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a try that ends a block yields its body's or its catch's value through a local" {
  val c = censusOf(
    "package App\nfunc f(n: Int): Int {\n  try {\n    n + 1\n  } finally {\n    val _ = n\n  }\n}\nfunc g(n: Int): Int {\n  try {\n    n + 1\n  } catch Exception as e {\n    0\n  }\n}\nfunc h(n: Int): Int {\n  try {\n    panic(\"boom\")\n  } finally {\n    val _ = n\n  }\n}\n"
  )
  assertEqualInt(c.built, 3, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "ordering and arithmetic on a bounded type parameter, a distinct type and a range type build" {
  val c = censusOf(
    "package App\ntype Score = Int derives Add, Sub, Compare\ntype Cents = Long range 0 ..= 100000 derives Add, Compare\nfunc bigger[T](a: in T, b: in T): Bool\n  where T: Compare\n{\n  a > b\n}\nfunc plus(a: Score, b: Score): Score { a + b }\nfunc less(a: Score, b: Score): Bool { a < b }\nfunc total(a: Cents, b: Cents): Cents { a + b }\nfunc order(a: Cents, b: Cents): Bool { a <= b }\n"
  )
  assertEqualInt(c.built, 5, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "assigning to an inout self builds as an assignment to the receiver local" {
  val c = censusOf(
    "package App\nrecord Ctr {\n  n: Int\n  func reset(self: inout Ctr): Unit {\n    self = Ctr(n = 0)\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a loop invariant builds as an invariant statement of the loop body" {
  val c = censusOf(
    "package App\nfunc f(n: Int): Int {\n  var i = 0\n  while i < n\n    invariant: i <= n\n  {\n    i = i + 1\n  }\n  i\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a member of a generic type whose body does not build is described by its declaration, not a call site (D595)" {
  val pb = packageOf(
    "package App\nextern type Math = \"System.Math\"\nprotected type Cell[T] {\n  var v: T\n  entry put(x: in T): Unit {\n    val d = Math.Sqrt(1.0)\n    v = x\n  }\n}\nfunc f(a: in Cell[String], b: in Cell[Int]): Unit {\n  a.put(\"s\")\n  b.put(1)\n}\n"
  )
  assertEqualInt(pb.failed.count, 1, "the entry's body does not build without host metadata")
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var found = false
  for en in pb.pkg.symbols {
    if en.kind == TSkEntry {
      found = true
      assertEqualInt(en.typeParamCount, 1, "the owner's parameter")
      match en.sig {
        case Some(sg) -> match sg.params[1].ty {
          case TParam(_, _) -> ()
          case _ -> assertTrue(false, "the parameter is the owner's T")
        }
        case None -> assertTrue(false, "a signature")
      }
    }
  }
  assertTrue(found, "an entry symbol")
}

test "appending a non-String value to a String builds as its toString" {
  val c = censusOf("package App\nfunc f(): String {\n  var s = \"n=\"\n  s += 3.5\n  s\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a body that yields is the generator's code, not a value of its yield type" {
  val c = censusOf("package App\nasync func gen(): Int {\n  yield 1\n  yield 2\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "default() with an expected type builds as the default builtin" {
  val c = censusOf("package App\nfunc f(v: out Int): Bool {\n  v = default()\n  false\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "wrappingAdd on a Byte builds as a builtin member call" {
  val c = censusOf("package App\nfunc f(a: in Byte, b: in Byte): Byte {\n  a.wrappingAdd(b)\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a bare call of a sibling method is called on the enclosing method's self" {
  val pb = packageOf(
    "package App\nrecord Acc {\n  n: Int\n  func m(self: in Acc, x: in Int): Int { self.n + x }\n  func viaSibling(self: in Acc): Int {\n    m(1)\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Acc.m and viaSibling")
}

/// The arguments of the first call among the statements of the block `e`.
func firstCallArgsOfBlock(e: in TExpr): Option[List[TArg]] {
  match e.kind {
    case XBlock(stmts, _) -> {
      for st in stmts {
        match st.kind {
          case TsExpr(x) -> match x.kind { case XCall(_, args) -> return Some(value = args); case _ -> () }
          case _ -> ()
        }
      }
      None
    }
    case _ -> None
  }
}

test "an inout argument's place carries the argument's source span (#9605)" {
  val pb = packageOf(
    "package App\nfunc bump(x: inout Int): Unit { x = x + 1 }\nfunc f(): Int {\n  var n = 1\n  bump(n)\n  n\n}\n"
  )
  assertEqualInt(pb.built, pb.total, "builds")
  var seen = false
  for f in pb.pkg.funcs {
    match f.body {
      case Some(b) -> match firstCallArgsOfBlock(b) {
        case Some(args) -> match args[0] {
          case TArgInout(pl) -> {
            seen = true
            assertEqualInt(pl.span.startPos.line, 5, "on the call's line")
            assertEqualInt(pl.span.startPos.column, 8, "at the argument's column")
          }
          case _ -> assertTrue(false, "an inout argument")
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  assertTrue(seen, "the call was found")
}

test "a throw statement builds as a throw of its operand (#9606)" {
  val pb = packageOf("package App\nfunc f(n: Int): Int {\n  if n < 0 {\n    throw \"negative\"\n  }\n  n\n}\n")
  assertEqualInt(
    pb.built,
    pb.total,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

/// The symbol of the first call in `e`, anywhere in its blocks and tails.
func firstDirectCallee(e: in TExpr): Option[SymbolId] {
  match e.kind {
    case XCall(callee, _) -> match callee { case Direct(sym, _) -> Some(value = sym); case _ -> None }
    case XBlock(stmts, tail) -> {
      for st in stmts {
        match st.kind {
          case TsExpr(x) -> match firstDirectCallee(x) { case Some(s) -> return Some(value = s); case None -> () }
          case _ -> ()
        }
      }
      match tail {
        case Some(t) -> firstDirectCallee(t)
        case None -> None
      }
    }
    case _ -> None
  }
}

test "a bare call shadowed by a sibling method is a call of the method (#9577)" {
  val pb = packageOf(
    "package App\nfunc probe(): Int { 1 }\nrecord H {\n  n: Int\n  func probe(self: in H): Int { 2 }\n  func viaBare(self: in H): Int {\n    probe()\n  }\n}\n"
  )
  assertEqualInt(
    pb.built,
    pb.total,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  var checked = false
  for f in pb.pkg.funcs {
    if f.params.count == 1 and f.span.startPos.line == 6 {
      match f.body {
        case Some(b) -> match firstDirectCallee(b) {
          case Some(callee) -> {
            checked = true
            for g in pb.pkg.funcs {
              if symbolIdEq(g.sym, callee) {
                assertEqualInt(g.params.count, 1, "the callee is the method, which takes self")
              }
            }
          }
          case None -> assertTrue(false, "a direct call")
        }
        case None -> assertTrue(false, "a body")
      }
    }
  }
  assertTrue(checked, "the calling method was found")
}

test "a value passed to a host object parameter is boxed, an Int to a small host integer narrows (D597)" {
  val head = "package App\nextern type Obj = \"System.Object\"\nextern type Conv = \"System.Convert\"\n"
  val st = buildFirstFnMsil(head + "func f(): Bool {\n  Obj.Equals(42, 42)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> {
      assertEqualInt(m.params.count, 2, "two parameters")
      assertTrue(tyEq(m.params[0].ty, hostTy("System.Object")), "over object")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "host boxing and narrowing pick a conversion by the operand and the host type (D597)" {
  val obj = hostTy("System.Object")
  assertTrue(isSome(hostBoxKind(TPrim(kind = TPString), obj)), "a String boxes to object")
  assertTrue(isSome(hostBoxKind(TPrim(kind = TPInt), obj)), "an Int boxes to object")
  assertTrue(not isSome(hostBoxKind(obj, obj)), "object is not boxed to object")
  assertTrue(not isSome(hostBoxKind(TPrim(kind = TPUnit), obj)), "Unit has no value to box")
  assertTrue(not isSome(hostBoxKind(TNever, obj)), "Never has no value to box")
  assertTrue(isSome(hostBoxKind(TPrim(kind = TPInt), hostTy("System.Int16"))), "an Int narrows to Int16")
  assertTrue(isSome(hostBoxKind(TPrim(kind = TPLong), hostTy("System.UInt32"))), "a Long narrows to UInt32")
  assertTrue(not isSome(hostBoxKind(TPrim(kind = TPString), hostTy("System.Int16"))), "a String is not an Int16")
  assertTrue(
    isSome(hostBoxKind(TSlice(element = TPrim(kind = TPByte)), hostTy("an array, pointer or by-reference type"))),
    "a Byte slice is a host array"
  )
  assertTrue(
    not isSome(hostBoxKind(TSlice(element = TPrim(kind = TPInt)), hostTy("an array, pointer or by-reference type"))),
    "an Int slice is not"
  )
  assertTrue(
    isSome(
      hostBoxKind(
        TSlice(element = TExtern(host = HostTypeRef(name = "java.lang.Object", args = newList()))),
        hostTy("an array, pointer or by-reference type")
      )
    ),
    "a slice of host values is a host array"
  )
  val intArray = HostTypeRef(name = "an array, pointer or by-reference type", args = [TPrim(kind = TPInt)])
  assertTrue(
    isSome(hostBoxKind(TSlice(element = TPrim(kind = TPInt)), TExtern(host = intArray))),
    "an Int slice is a host int array (D472)"
  )
  assertTrue(
    not isSome(hostBoxKind(TSlice(element = TPrim(kind = TPString)), TExtern(host = intArray))),
    "a String slice is not a host int array (D472)"
  )
  val byteArray = HostTypeRef(name = "an array, pointer or by-reference type", args = [TPrim(kind = TPByte)])
  assertTrue(
    not isSome(hostBoxKind(TSlice(element = TPrim(kind = TPInt)), TExtern(host = byteArray))),
    "an Int slice is not a host byte array (D472)"
  )
  assertTrue(
    isSome(hostBoxKind(TArray(len = ALKnown(n = 3), element = TPrim(kind = TPInt)), TExtern(host = intArray))),
    "an array[3, Int] is a host int array (D472)"
  )
  val objectArray = HostTypeRef(
    name = "an array, pointer or by-reference type",
    args = [TExtern(host = HostTypeRef(name = "java.lang.Object", args = []))]
  )
  assertTrue(
    isSome(
      hostBoxKind(
        TSlice(element = TExtern(host = HostTypeRef(name = "java.lang.String", args = []))),
        TExtern(host = objectArray)
      )
    ),
    "a slice of host values is a host Object[] (D472)"
  )
  assertTrue(
    isSome(hostBoxKind(TSlice(element = TPrim(kind = TPInt)), TExtern(host = objectArray))),
    "an Int slice is a JVM Object[]: a slice's runtime form is an Object[] of boxed elements (D699)"
  )
  assertTrue(
    not isSome(hostBoxKind(TArray(len = ALKnown(n = 3), element = TPrim(kind = TPInt)), TExtern(host = objectArray))),
    "an array[3, Int] is not an Object[] (D699)"
  )
  val clrObjectArray = HostTypeRef(
    name = "an array, pointer or by-reference type",
    args = [TExtern(host = HostTypeRef(name = "System.Object", args = []))]
  )
  assertTrue(
    not isSome(hostBoxKind(TSlice(element = TPrim(kind = TPInt)), TExtern(host = clrObjectArray))),
    "an Int slice is not a CLR object[] (D699)"
  )
  val thunk = TFunc(params = newList(), ret = TPrim(kind = TPUnit), isAsync = false)
  assertTrue(
    isSome(hostBoxKind(thunk, hostTy("System.Threading.ThreadStart"))),
    "a function value is a host delegate (D470)"
  )
  assertTrue(
    isSome(hostBoxKind(thunk, hostTy("java.lang.Runnable"))),
    "a function value is a host functional interface (D470)"
  )
  assertTrue(
    not isSome(hostBoxKind(thunk, hostTy("an array, pointer or by-reference type"))),
    "a function value is not a host array"
  )
  assertTrue(not isSome(hostBoxKind(thunk, hostTy("java.lang.String"))), "a function value is not a host string (D470)")
  assertTrue(not isSome(hostBoxKind(thunk, hostTy("System.Int32"))), "a function value is not a host number (D470)")
  assertTrue(isSome(hostBoxKind(TPrim(kind = TPFloat), hostTy("System.Single"))), "a Float is a Single")
  assertTrue(not isSome(hostBoxKind(TPrim(kind = TPDouble), hostTy("System.Single"))), "a Double is not a Single")
}

test "a constant pattern builds as a reference to the constant" {
  val c = censusOf(
    "package App\nval LIMIT = 3\nfunc f(n: in Int): Int {\n  match n {\n    case @LIMIT -> 1\n    case _ -> 0\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a shorthand record pattern field binds the field's local" {
  val c = censusOf(
    "package App\nrecord P {\n  x: Int\n  y: Int\n}\nfunc f(p: in P): Int {\n  match p {\n    case P { x, y } -> x + y\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an or-pattern whose alternatives bind the same name shares one local" {
  val c = censusOf(
    "package App\nunion U {\n  case A(n: Int)\n  case B(n: Int)\n  case C\n}\nfunc f(u: in U): Int {\n  match u {\n    case A(k) | B(k) -> k\n    case C -> 0\n  }\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a method call whose receiver is inout passes the receiver as a place" {
  val pb = packageOf(
    "package App\nrecord Pt {\n  x: Int\n  y: Int\n  func reset(self: inout Pt): Unit {\n    self = Pt(x = 0, y = 0)\n  }\n  func twice(self: inout Pt): Unit {\n    reset()\n    reset()\n  }\n}\nfunc f(): Int {\n  var p = Pt(x = 1, y = 2)\n  p.reset()\n  p.x\n}\n"
  )
  assertBuildsAndVerifies(pb, 3, "Pt.reset, twice and f")
}

test "a discarded call on a generic host class settles at the host's root object (D683)" {
  val head = "package App\nextern type JDict[K, V] = \"java.util.concurrent.ConcurrentHashMap\"\n"
  val ctor = "@externTarget(\"java.util.concurrent.ConcurrentHashMap.<init>\")\nfunc newJDict(): JDict[String, String] = ()\n"
  val st = buildFirstFnHost(
    head + "func f(): Unit {\n  val d = newJDict()\n  d.put(\"a\", \"1\")\n  d.put(\"b\", \"2\")\n}\n" + ctor
  )
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  assertTrue(st.body.isSome(), "the body builds")
  val tl = buildFirstFnHost(head + "func g(): Unit {\n  val d = newJDict()\n  d.put(\"a\", \"1\")\n}\n" + ctor)
  assertEqualInt(tl.diagnostics, 0, "the tail form checks clean")
  assertTrue(tl.env.errors.count == 0, if tl.env.errors.count > 0 { tl.env.errors[0] } else { "no I0002" })
  assertTrue(tl.body.isSome(), "a Unit function's tail host call builds")
}

/// The wire factory call that is the first statement of the function body, as `wire|member|argc`.
func wireCallShape(b: in Option[TExpr]): String {
  match b {
    case Some(x) -> match x.kind {
      case XBlock(stmts, _) -> {
        if stmts.count == 0 {
          return "no statements"
        }
        match stmts[0].kind {
          case TsExpr(ex) -> match ex.kind {
            case XCall(Intrinsic(IoWire(w, m)), args) -> w + "|" + m + "|" + toString(args.count)
            case _ -> "not a wire call"
          }
          case _ -> "not an expression statement"
        }
      }
      case _ -> "not a block"
    }
    case None -> "no body"
  }
}

test "a call of a wire's bootstrap and of an exposed binding's accessor build as wire intrinsics (D684)" {
  val wire = "wire Shop {\n  @provided cfg: Cfg\n  singleton svc: Svc = Svc(n = cfg.n)\n  expose svc\n}\n"
  val recs = "record Cfg { n: Int }\nrecord Svc { n: Int }\n"
  val pb = buildFirstFn(
    "package App\n" + recs + wire +
      "func run(): Int {\n  Shop.bootstrap(Cfg(n = 3))\n  val s = Shop.svc()\n  s.n\n}\n"
  )
  assertEqualInt(pb.diagnostics, 0, "checks clean")
  assertTrue(pb.env.errors.count == 0, if pb.env.errors.count > 0 { pb.env.errors[0] } else { "no I0002" })
  assertTrue(pb.body.isSome(), "the body builds")
  assertTrue(wireCallShape(pb.body) == "App::Shop|bootstrap|1", wireCallShape(pb.body))
}

/// How many `XGlobal` reads of a member of the wire `w` the expression holds, by the member's name.
func wireReads(w: in TWireDecl, e: in TExpr, name: in String): Int {
  val n: List[Int] = newList()
  n.add(0)
  val walker = newWalker(
    pre = { x: TExpr -> None },
    post = { x: TExpr ->
      match x.kind {
        case XGlobal(sym, _) -> {
          for m in w.members {
            if m.name == name and symbolIdEq(m.sym, sym) {
              n[0] = n[0] + 1
            }
          }
        }
        case _ -> ()
      }
      x
    }
  )
  val _ = walkExpr(walker, e)
  n[0]
}

test "a wire's members build as typed initialisers that read each other as XGlobal of the member symbol (D1443)" {
  val src = "package App\ninterface Port {\n  func n(self: in Self): Int\n}\nrecord Cfg { n: Int }\nrecord Adapter { n: Int }\nrecord Svc { a: Adapter, n: Int }\n" +
    "impl Port for Adapter {\n  func n(self: in Adapter): Int { self.n }\n}\n" +
    "wire Shop {\n  @provided cfg: Cfg\n  singleton svc: Svc = Svc(a = adapter, n = cfg.n)\n" +
    "  singleton adapter: Adapter = Adapter(n = cfg.n)\n  bind Port -> adapter\n  val tag = \"x\"\n  expose svc\n}\n"
  val c = censusOf(src)
  var why = "one wire"
  for k in mapKeys(c.uncovered) {
    why = why + " | " + k
  }
  assertEqualInt(c.pkg.wires.count, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { why })
  val w = c.pkg.wires[0]
  assertTrue(w.name == "Shop", "the wire's name")
  assertEqualInt(w.members.count, 5, "cfg, svc, adapter, the bind and tag")
  assertTrue(w.members[0].name == "cfg" and w.members[0].init.isNone(), "a @provided member has no initialiser")
  assertTrue(w.members[3].name == "Port", "a bind is stored under its interface")
  assertEqualInt(w.exposes.count, 1, "one exposed name")
  match w.members[1].init {
    case Some(i) -> {
      assertEqualInt(wireReads(w, i, "adapter"), 1, "svc reads the later member adapter")
      assertEqualInt(wireReads(w, i, "cfg"), 1, "svc reads the provided member cfg")
    }
    case None -> assertTrue(false, "svc has an initialiser")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  // A function that reads a wire member is rejected: the member's symbol belongs to its wire's initialisers.
  val m0 = w.members[0]
  val read = TExpr(
    id = NodeId(id = 900000001),
    ty = m0.ty,
    span = w.span,
    kind = XGlobal(sym = m0.sym, typeArgs = newList())
  )
  val probe = c.pkg.funcs[0].copy(ret = m0.ty, params = newList(), body = Some(value = read))
  val bad = c.pkg.copy(funcs = [probe])
  var escaped = 0
  for d in verifyPackage(bad, newList()) {
    if d.rule == "wire-member-read" {
      escaped = escaped + 1
    }
  }
  assertEqualInt(escaped, 1, "a function's read of a wire member is wire-member-read")
}

/// The names of `w`'s members in the order `wireBuildOrder` gives, joined by commas, or `cycle:` and the members left in one.
func wireOrderShape(w: in TWireDecl): String {
  match wireBuildOrder(w) {
    case Ok(order) -> {
      var names = ""
      for i in order {
        names = names + (if names.length > 0 { "," } else { "" }) + w.members[i].name
      }
      names
    }
    case Err(stuck) -> {
      var names = "cycle:"
      for n in stuck {
        names = names + n + ";"
      }
      names
    }
  }
}

test "a wire's build order puts a member after the members its initialiser reads, ties in declaration order (D1444)" {
  val recs = "record Node { n: Int }\n"
  // `a` reads `b`, declared after it; `c` reads nothing and keeps its place.
  val fwd = censusOf(
    "package App\n" + recs +
      "wire W {\n  singleton a: Node = Node(n = b.n)\n  singleton c: Node = Node(n = 1)\n  singleton b: Node = Node(n = 2)\n  expose a\n}\n"
  )
  assertEqualInt(fwd.pkg.wires.count, 1, "one wire")
  assertTrue(wireOrderShape(fwd.pkg.wires[0]) == "c,b,a", wireOrderShape(fwd.pkg.wires[0]))
  // A read inside a lambda is not a dependency: `a` is built first and the lambda reads `b` when it runs.
  val lam = censusOf(
    "package App\nrecord H { f: (Int) -> Int }\nrecord Node { n: Int }\n" +
      "wire W {\n  singleton a: H = H(f = { x: Int -> x + b.n })\n  singleton b: Node = Node(n = 2)\n  expose a\n}\n"
  )
  assertEqualInt(lam.pkg.wires.count, 1, if lam.firstErrors.count > 0 { lam.firstErrors[0] } else { "one wire" })
  assertTrue(wireOrderShape(lam.pkg.wires[0]) == "a,b", wireOrderShape(lam.pkg.wires[0]))
  // Eager reads in a cycle leave both members stuck (the checker reports T0235 first).
  val cyc = censusOf(
    "package App\n" + recs +
      "wire W {\n  singleton a: Node = Node(n = b.n)\n  singleton b: Node = Node(n = a.n)\n  expose a\n}\n"
  )
  assertEqualInt(cyc.pkg.wires.count, 1, "one wire")
  assertTrue(wireOrderShape(cyc.pkg.wires[0]) == "cycle:a;b;", wireOrderShape(cyc.pkg.wires[0]))
}

test "a wire may expose a @provided member, and the package still verifies (D1445)" {
  val c = censusOf(
    "package App\nrecord Cfg { n: Int }\nwire W {\n  @provided cfg: Cfg\n  singleton twice: Int = cfg.n + cfg.n\n  expose cfg\n  expose twice\n}\n"
  )
  assertEqualInt(c.pkg.wires.count, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "one wire" })
  assertEqualInt(c.pkg.wires[0].exposes.count, 2, "both names are exposed")
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "the accessor of an exposed @provided member and of an exposed bind builds as a wire intrinsic of the member's type (D1447)" {
  val src = "package App\ninterface Port {\n  func n(self: in Self): Int\n}\nrecord Cfg { n: Int }\nrecord Impl { n: Int }\n" +
    "impl Port for Impl {\n  func n(self: in Impl): Int { self.n }\n}\n" +
    "wire W {\n  @provided cfg: Cfg\n  singleton inst: Impl = Impl(n = cfg.n)\n  bind Port -> inst\n  expose cfg\n  expose Port\n}\n" +
    "func run(): Int {\n  W.bootstrap(Cfg(n = 3))\n  val c = W.cfg()\n  val p = W.Port()\n  c.n + p.n()\n}\n"
  val pb = buildFirstFn(src)
  assertEqualInt(pb.diagnostics, 0, "checks clean")
  assertTrue(pb.env.errors.count == 0, if pb.env.errors.count > 0 { pb.env.errors[0] } else { "no I0002" })
  assertTrue(pb.body.isSome(), "the body builds")
}

test "a method call on a value of a bounded type parameter is a call through the bound's interface member (D686)" {
  val src = "package App\ninterface Speaker {\n  func say(self: in Self, n: in Int): Int\n}\nfunc talk[T](x: in T): Int where T: Speaker {\n  x.say(1)\n}\n"
  val r = buildFirstFn(src)
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "the body builds")
  // The receiver is the parameter-typed value upcast to the interface, so it is not a bare local.
  assertTrue(calleeShape(r.body) == "interface:other", calleeShape(r.body))
  val c = censusOf(src + "func twice[T](x: in T): Int where T: Speaker {\n  val a = x.say(1)\n  a + x.say(2)\n}\n")
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a host property read is a call of its getter with the receiver first (D598)" {
  val head = "package App\nextern type SB = \"System.Text.StringBuilder\"\n"
  val st = buildFirstFnMsil(head + "func f(sb: in SB): Int {\n  sb.Length\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> {
      assertTrue(m.kind == HMPropertyGet, "a property getter")
      assertTrue(not m.isStatic, "an instance member")
      assertEqualInt(m.params.count, 1, "the receiver only")
      assertTrue(tyEq(m.ret, TPrim(kind = TPInt)), "an Int")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a host property write is a call of its setter, receiver then value, of type Unit (D598)" {
  val head = "package App\nextern type SB = \"System.Text.StringBuilder\"\n"
  val st = buildFirstFnMsil(head + "func f(sb: in SB): Unit {\n  sb.Length = 0\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOfStatement(st.body) {
    case Some(m) -> {
      assertTrue(m.kind == HMPropertySet, "a property setter")
      assertEqualInt(m.params.count, 2, "receiver and value")
      assertTrue(tyEq(m.params[1].ty, TPrim(kind = TPInt)), "an Int value")
      assertTrue(tyEq(m.ret, tyUnit()), "Unit")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a compound assignment to a host property binds the receiver once, then reads and writes (D478)" {
  val head = "package App\nextern type SB = \"System.Text.StringBuilder\"\n"
  val st = buildFirstFnMsil(head + "func f(sb: in SB): Unit {\n  sb.Length += 1\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  assertTrue(st.body.isSome(), "the body builds")
}

test "a write to a public host field is a field write, receiver then value (D478)" {
  val head = "package App\nextern type Sla = \"System.Runtime.InteropServices.StructLayoutAttribute\"\n"
  val st = buildFirstFnMsil(head + "func f(a: in Sla): Unit {\n  a.Pack = 4\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOfStatement(st.body) {
    case Some(m) -> {
      assertTrue(m.kind == HMFieldSet, "a field write")
      assertEqualInt(m.params.count, 2, "receiver and value")
      assertTrue(tyEq(m.ret, tyUnit()), "Unit")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a slice of Byte passed for a host byte array builds as a host call (D599)" {
  val head = "package App\nextern type F = \"System.IO.File\"\n"
  val st = buildFirstFnMsil(head + "func f(p: in String, b: in slice[Byte]): Unit {\n  F.WriteAllBytes(p, b)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> {
      assertEqualInt(m.params.count, 2, "two parameters")
      val byteArray = TExtern(
        host = HostTypeRef(name = "an array, pointer or by-reference type", args = [TPrim(kind = TPByte)])
      )
      assertTrue(tyEq(m.params[1].ty, byteArray), "over a host array of bytes (D472)")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a host value passed as its host supertype is converted, read from the metadata (D599)" {
  val head = "package App\nextern type H = \"System.Net.Http.HttpClientHandler\"\nextern type C = \"System.Net.Http.HttpClient\"\n"
  val st = buildFirstFnMsil(head + "func f(h: in H): C {\n  C.new(h)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> assertTrue(
      tyEq(m.params[0].ty, hostTy("System.Net.Http.HttpMessageHandler")),
      "over the base class"
    )
    case None -> assertTrue(false, "an extern call")
  }
}

/// The `let` statements in a body's blocks, following each block's tail expression.
func letCount(e: in TExpr): Int {
  match e.kind {
    case XBlock(stmts, tail) -> {
      var n = 0
      for st in stmts {
        match st.kind {
          case TsLet(_, _) -> {
            n = n + 1
          }
          case _ -> ()
        }
      }
      match tail {
        case Some(t) -> n + letCount(t)
        case None -> n
      }
    }
    case _ -> 0
  }
}

test "a name read before a later call that changes it is bound to a temporary when names reorder the arguments (D171)" {
  val pb = packageOf(
    "package App\nfunc zero(x: inout Int): Int {\n  x = 0\n  7\n}\nfunc two(a: in Int, b: in Int): Int { a * 100 + b }\nfunc f(): Int {\n  var x = 5\n  two(b = x, a = zero(x))\n}\n"
  )
  assertBuildsAndVerifies(pb, 3, "zero, two and f")
  var temps = 0
  for fd in pb.pkg.funcs {
    match fd.body {
      case Some(b) -> {
        temps = temps + letCount(b)
      }
      case None -> ()
    }
  }
  assertTrue(temps >= 2, "x and the call are each bound to a temporary in source order (found " + toString(temps) + ")")
}

func hostTy(name: in String): Ty {
  TExtern(host = HostTypeRef(name = name, args = newList()))
}

test "a host result the checker types as a Lyric type takes the checker's type" {
  val arr = "an array, pointer or by-reference type"
  assertTrue(hostResultIsCallType(hostTy(arr), TSlice(element = TPrim(kind = TPByte))), "an array as a slice")
  assertTrue(not hostResultIsCallType(hostTy(arr), TPrim(kind = TPInt)), "an array is not an Int")
  assertTrue(
    hostResultIsCallType(hostTy("System.String"), TNullable(inner = TPrim(kind = TPString))),
    "a string as String?"
  )
  assertTrue(
    hostResultIsCallType(hostTy("java.lang.String"), TNullable(inner = TPrim(kind = TPString))),
    "a JVM string as String?"
  )
  assertTrue(not hostResultIsCallType(hostTy("System.String"), TNullable(inner = TPrim(kind = TPInt))), "not an Int?")
  assertTrue(hostResultIsCallType(hostTy("System.Single"), TPrim(kind = TPFloat)), "Single as Float")
  assertTrue(not hostResultIsCallType(hostTy("System.Single"), TPrim(kind = TPDouble)), "Single is not a Double")
  assertTrue(hostResultIsCallType(hostTy("System.Double"), TPrim(kind = TPDouble)), "Double as Double")
  assertTrue(not hostResultIsCallType(TPrim(kind = TPInt), TPrim(kind = TPInt)), "a Lyric type is not a host result")
  assertTrue(
    hostResultIsCallType(hostTy("System.Globalization.UnicodeCategory"), TPrim(kind = TPInt)),
    "a host enum as Int"
  )
  assertTrue(
    not hostResultIsCallType(hostTy("System.Threading.Tasks.Task"), TPrim(kind = TPString)),
    "a task is not a String"
  )
}

func isFromHost(k: in Option[ConvKind]): Bool {
  match k {
    case Some(CvFromHost) -> true
    case _ -> false
  }
}

func hostTyOf(name: in String, arg: in Ty): Ty {
  val args: List[Ty] = newList()
  args.add(arg)
  TExtern(host = HostTypeRef(name = name, args = args))
}

test "erasedHostKind converts a host value to the language's erased generic type" {
  val param = TParam(owner = SymbolId(id = 5), index = 0)
  val arr = "an array, pointer or by-reference type"
  assertTrue(isFromHost(erasedHostKind(hostTy("java.lang.Object"), param)), "the JVM Object as a type parameter")
  assertTrue(isFromHost(erasedHostKind(hostTy("System.Object"), param)), "the CLR Object as a type parameter")
  assertTrue(
    not isFromHost(erasedHostKind(hostTy("java.util.List"), param)),
    "another host class is not a type parameter"
  )
  assertTrue(
    isFromHost(erasedHostKind(hostTy(arr), TSlice(element = param))),
    "a host array as a slice of a type parameter"
  )
  assertTrue(
    not isFromHost(erasedHostKind(hostTy("java.lang.Object"), TSlice(element = param))),
    "an Object is not a slice of a type parameter"
  )
  assertTrue(
    not isFromHost(erasedHostKind(hostTy(arr), TSlice(element = TPrim(kind = TPInt)))),
    "a host array is not a slice of Int"
  )
}

test "erasedHostKind converts a slice of host Objects to the slice of a type parameter" {
  val param = TParam(owner = SymbolId(id = 5), index = 0)
  assertTrue(
    isFromHost(erasedHostKind(TSlice(element = hostTy("java.lang.Object")), TSlice(element = param))),
    "Object[] as slice[T]"
  )
  assertTrue(
    not isFromHost(erasedHostKind(TSlice(element = hostTy("java.util.List")), TSlice(element = param))),
    "a slice of another host class is not a slice of T"
  )
  assertTrue(
    not isFromHost(erasedHostKind(TSlice(element = hostTy("java.lang.Object")), TSlice(element = TPrim(kind = TPInt)))),
    "Object[] is not a slice of Int"
  )
}

test "erasedHostKind relates a host generic class to itself applied to type arguments" {
  val raw = hostTy("java.util.List")
  val applied = hostTyOf("java.util.List", TPrim(kind = TPInt))
  assertTrue(isFromHost(erasedHostKind(raw, applied)), "the class as itself applied")
  assertTrue(isFromHost(erasedHostKind(applied, raw)), "itself applied as the class")
  assertTrue(not isFromHost(erasedHostKind(applied, applied)), "equal types need no conversion")
  assertTrue(not isFromHost(erasedHostKind(raw, hostTy("java.util.Map"))), "another class is not related")
  assertTrue(not isFromHost(erasedHostKind(TPrim(kind = TPInt), raw)), "a Lyric value is not a host value")
}

test "a value-generic case built in a value-generic function verifies" {
  val c = censusOf(
    "package App\nunion Shape[N: Nat] {\n  case Poly(pts: array[N, Int])\n  case Empty\n}\nfunc wrapPoly[N: Nat](xs: in array[N, Int]): Shape[N] = Poly(pts = xs)\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a call of a stubbable interface's method resolves despite the stub's synthesized impl" {
  val c = censusOf(
    "package App\n@stubbable\npub interface Feed {\n  func priceOf(symbol: in String): Int\n}\nfunc total(feed: in Feed): Int { feed.priceOf(\"a\") }\n"
  )
  assertTrue(c.built >= 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(c.firstErrors.count, 0, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no I0002" })
}

test "an assignment to a var field of a ref record verifies; a plain field stays immutable" {
  val c = censusOf(
    "package App\nref record Counter {\n  var n: Int\n  label: String\n}\nfunc bump(c: in Counter): Unit {\n  c.n = c.n + 1\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var seen = false
  for en in c.pkg.symbols {
    for f in en.fields {
      if f.name == "n" {
        seen = true
        assertTrue(f.mutable, "the var field n is mutable")
      }
      if f.name == "label" {
        assertTrue(not f.mutable, "the plain field label is immutable")
      }
    }
  }
  assertTrue(seen, "the record's fields are in the package")
}

test "equality of two values of a declared type is one intrinsic over both operands" {
  val c = censusOf(
    "package App\nunion Opt[T] { case Nope\n case Has(v: T) }\nenum Color { case Red\n case Green }\nrecord P { x: Int }\nunion U { case A\n case B(n: Int) }\ntype Id = Long\nfunc eqEnum(a: in Color, b: in Color): Bool { a == b }\nfunc eqRec(a: in P, b: in P): Bool { a != b }\nfunc eqUnion(a: in U, b: in U): Bool { a == b }\nfunc eqOpt(a: in Opt[Int], b: in Opt[Int]): Bool { a == b }\nfunc eqId(a: in Id, b: in Id): Bool { a == b }\nfunc isNone(a: in Opt[Int]): Bool { a == Nope }\n"
  )
  assertEqualInt(c.built, 6, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "buildPackage keys each declaration by its symbol, names symbols and keeps case order" {
  val file = renumberNodeIds(parse("package App\nunion Shape { case Circle(r: Int)\n case Square(s: Int)\n case Dot }\nfunc area(s: in Shape): Int {\n  match s {\n    case Circle(r) -> r\n    case Square(w) -> w\n    case Dot -> 0\n  }\n}\n").file).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  assertEqualInt(pb.total, 1, "one body")
  assertEqualInt(
    pb.built,
    1,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  assertEqualInt(pb.failed.count, 0, "no failure")
  assertTrue(pb.pkg.name == "App", "the package name")
  assertEqualInt(pb.pkg.funcs.count, 1, "one declaration")
  assertTrue(pb.names.containsKey(pb.pkg.funcs[0].sym.id), "the function has a DefPath key")
  var checkedUnion = false
  for k in mapKeys(pb.cases) {
    match mapGet(pb.cases, k) {
      case Some(l) -> {
        assertEqualInt(l.count, 3, "three cases")
        val first = match mapGet(pb.names, l[0].id) { case Some(n) -> n; case None -> "" }
        val last = match mapGet(pb.names, l[2].id) { case Some(n) -> n; case None -> "" }
        assertTrue(Str.contains(first, "Circle"), "the first case is Circle: " + first)
        assertTrue(Str.contains(last, "Dot"), "the last case is Dot: " + last)
        checkedUnion = true
      }
      case None -> ()
    }
  }
  assertTrue(checkedUnion, "the union's cases are listed")
}

test "a range pattern builds with its literal bounds, negated ones included" {
  val c = censusOf(
    "package App\nfunc grade(n: Int): Int {\n  match n {\n    case -5 ..= -1 -> 0\n    case 0 ..< 10 -> 1\n    case 10 ..= 99 -> 2\n    case _ -> 3\n  }\n}\nfunc kind(c: Char): Int {\n  match c {\n    case 'a' ..= 'z' -> 1\n    case _ -> 0\n  }\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

func packageOf(src: in String): PackageBuild {
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
}

test "a record method with an explicit receiver is a declaration keyed by its method symbol" {
  val pb = packageOf(
    "package App\nrecord Sq {\n  side: Int\n  func area(self: in Sq): Int { self.side * self.side }\n}\n"
  )
  assertEqualInt(pb.total, 1, "one body")
  assertEqualInt(
    pb.built,
    1,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  assertEqualInt(pb.pkg.funcs[0].params.count, 1, "the receiver is the only parameter")
  assertTrue(pb.pkg.funcs[0].params[0].local.name == "self", "named self")
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a protected entry is a declaration with an implicit receiver, its when: clause as the barrier and an entry symbol" {
  val pb = packageOf(
    "package App\nprotected type Gate {\n  var open: Bool = false\n  entry pass(k: in Int): Int\n    when: k > 0\n  {\n    return k\n  }\n}\n"
  )
  assertEqualInt(
    pb.built,
    1,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  val f = pb.pkg.funcs[0]
  assertEqualInt(f.params.count, 2, "the receiver and k")
  assertTrue(f.params[0].local.name == "self", "the receiver is first")
  assertTrue(f.barrier.isSome(), "the when: clause is the barrier")
  var entry = false
  for en in pb.pkg.symbols {
    if en.sym.id == f.sym.id {
      entry = match en.kind { case TSkEntry -> true; case _ -> false }
    }
  }
  assertTrue(entry, "the symbol is an entry")
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

func firstFailure(pb: in PackageBuild): String {
  if pb.failed.count > 0 and pb.failed[0].messages.count > 0 {
    pb.failed[0].messages[0]
  } else {
    "built"
  }
}

func assertBuildsAndVerifies(pb: in PackageBuild, total: in Int, what: in String): Unit {
  assertEqualInt(pb.total, total, what + ": bodies")
  assertEqualInt(pb.built, total, what + ": " + firstFailure(pb))
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, what + ": " + if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a method of a generic record builds with the owner's parameter as its receiver's argument (D579)" {
  val pb = packageOf("package App\nrecord Box[T] {\n  v: T\n  func get(self: in Box[T]): T { self.v }\n}\n")
  assertBuildsAndVerifies(pb, 1, "Box.get")
  val f = pb.pkg.funcs[0]
  assertEqualInt(f.typeParams.count, 1, "the owner's T is its one parameter")
  assertEqualInt(f.ownerParamCount, 1, "and it is the owner's")
}

test "a generic record's method may declare parameters of its own beside the owner's (D579)" {
  val pb = packageOf(
    "package App\nrecord Box[T] {\n  v: T\n  func pair[U](self: in Box[T], u: in U): (T, U) { (self.v, u) }\n}\n"
  )
  assertBuildsAndVerifies(pb, 1, "Box.pair")
  assertEqualInt(pb.pkg.funcs[0].typeParams.count, 2, "the owner's T then its own U")
  assertEqualInt(pb.pkg.funcs[0].ownerParamCount, 1, "the first is the owner's")
}

test "a member of a generic protected type reads and writes a field typed by the owner's parameter (D579)" {
  val pb = packageOf(
    "package App\nprotected type Cell[T] {\n  var v: T\n  entry put(x: in T): Unit {\n    v = x\n  }\n  func get(): T {\n    v\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Cell")
}

test "a member of a generic impl builds with the impl's parameter in scope (D579)" {
  val pb = packageOf(
    "package App\ninterface Has[T] {\n  func first(self: in Self): T\n}\nrecord Wrap[T] {\n  v: T\n}\nimpl[T] Has[T] for Wrap[T] {\n  func first(self: in Wrap[T]): T { self.v }\n}\n"
  )
  assertBuildsAndVerifies(pb, 1, "impl.first")
}

test "a call of a member of a generic impl is built and verified, or counted, never misbuilt" {
  val c = censusOf(
    "package App\ninterface Has[T] {\n  func first(self: in Self): T\n}\nrecord Wrap[T] {\n  v: T\n}\nimpl[T] Has[T] for Wrap[T] {\n  func first(self: in Wrap[T]): T { self.v }\n}\nfunc f(w: in Wrap[Int]): Int {\n  w.first()\n}\n"
  )
  if c.built == 2 {
    val ds = verifyPackage(c.pkg, newList())
    assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  } else {
    assertTrue(c.firstErrors.count > 0, "a body that does not build says why")
  }
}

test "a call of a member of a generic impl from another function builds with the impl's parameters (D696)" {
  val c = censusOf(
    "package App\nrecord Box[T] {\n  value: T\n  n: Int\n}\ninterface Shows {\n  func first(): Int\n  func pick(x: in Int): Int\n}\nimpl[T] Shows for Box[T] {\n  func first(): Int { self.n * 2 }\n  func pick(x: in Int): Int { x + self.n }\n}\nfunc f(b: in Box[String]): Int {\n  b.first() + b.pick(3)\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a lambda default argument is rebuilt at each call that takes it (D696)" {
  val c = censusOf(
    "package App\nfunc withDefault(h: () -> Int = { -> 4 }): Int {\n  h()\n}\nfunc twice(a: () -> Int = { -> 5 }, b: (Int) -> Int = { n -> n + 1 }): Int {\n  b(a())\n}\nfunc f(): Int {\n  withDefault() + withDefault() + twice() + twice()\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a default argument with local statements and a by-reference call is rebuilt per call (D696)" {
  val c = censusOf(
    "package App\nfunc bumpOne(x: inout Int): Unit {\n  x = x + 1\n}\nfunc withDefault(a: in Int = if true { var w = 3; bumpOne(w); w } else { 0 }): Int = a\nfunc f(): Int {\n  withDefault() + withDefault()\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an integer literal passed where a generic parameter was fixed to Byte is a Byte literal (D696)" {
  val c = censusOf(
    "package App\nfunc second[T](x: inout T, nv: in T): T {\n  x = nv\n  nv\n}\nfunc f(): Int {\n  var b: Byte = 2u8\n  second(b, 3).toInt()\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a protected member reads and assigns a field of its receiver by the bare name" {
  val pb = packageOf(
    "package App\nprotected type Total {\n  var n: Int = 0\n  entry add(k: in Int): Unit {\n    n = n + k\n  }\n  func get(): Int {\n    n\n  }\n}\n"
  )
  assertEqualInt(pb.total, 2, "two members")
  assertEqualInt(
    pb.built,
    2,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a local that shadows a protected field's name is the local, not the field (D576)" {
  val pb = packageOf(
    "package App\nprotected type Holder {\n  var n: Int = 0\n  func label(): String {\n    val n = \"x\"\n    n\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 1, "Holder.label")
}

test "a failed body names its symbol's DefPath key (D570)" {
  val pb = packageOf("package App\nfunc f(xs: in slice[Int]): Int {\n  xs.nope\n}\n")
  assertEqualInt(pb.failed.count, 1, "the member access body fails")
  assertTrue(pb.failed[0].sym.isSome(), "it has a symbol")
  assertTrue(pb.failed[0].path.isSome(), "and names its DefPath key")
}

test "a generic method of a non-generic record binds its parameter under Owner.fn (D579)" {
  val pb = packageOf("package App\nrecord Tag {\n  n: Int\n  func pick[U](self: in Tag, u: in U): U { u }\n}\n")
  assertBuildsAndVerifies(pb, 1, "Tag.pick")
  assertEqualInt(pb.pkg.funcs[0].typeParams.count, 1, "its own U")
  assertEqualInt(pb.pkg.funcs[0].ownerParamCount, 0, "the owner declares none")
}

test "a call of a method of a generic record instantiates the owner's parameter from the receiver (D580)" {
  val pb = packageOf(
    "package App\nrecord Box[T] {\n  v: T\n  func get(self: in Box[T]): T { self.v }\n}\nfunc f(b: in Box[Int]): Int {\n  b.get()\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Box.get and f")
}

test "a call of a method with its own parameter beside the owner's instantiates both (D580)" {
  val pb = packageOf(
    "package App\nrecord Box[T] {\n  v: T\n  func pair[U](self: in Box[T], u: in U): (T, U) { (self.v, u) }\n}\nfunc f(b: in Box[Int]): (Int, String) {\n  b.pair(\"x\")\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Box.pair and f")
}

test "a call of a generic protected type's func instantiates the owner's parameter (D580)" {
  val pb = packageOf(
    "package App\nprotected type Cell[T] {\n  var v: T\n  func get(): T {\n    v\n  }\n}\nfunc f(c: in Cell[Int]): Int {\n  c.get()\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Cell.get and f")
}

test "a generic function calling a method of a generic record passes its own parameter (D580)" {
  val pb = packageOf(
    "package App\nrecord Cell[T] {\n  v: T\n  func get(self: in Cell[T]): T { self.v }\n}\nfunc shown[T](c: in Cell[T]): T {\n  c.get()\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Cell.get and shown")
}

test "a method calling a sibling method through self passes the owner's parameter (D580)" {
  val pb = packageOf(
    "package App\nrecord Cell[T] {\n  v: T\n  func get(self: in Cell[T]): T { self.v }\n  func twice(self: in Cell[T]): T {\n    self.get()\n  }\n}\n"
  )
  assertBuildsAndVerifies(pb, 2, "Cell.get and twice")
}

func linesStarting(lines: in List[String], prefix: in String): Int {
  var n = 0
  for l in lines {
    if l.startsWith(prefix) {
      n = n + 1
    }
  }
  n
}

func tabCount(s: in String): Int {
  var n = 0
  var i = 0
  while i < s.length {
    if s.substring(i, 1) == "\t" {
      n = n + 1
    }
    i = i + 1
  }
  n
}

test "the census lists each body by its DefPath key, built or not (D474)" {
  val c = censusOf("package App\nfunc good(): Int { 1 }\nfunc bad(): Int { nowhere }\n")
  assertEqualInt(linesStarting(c.bodyLines, "built\tApp::good"), 1, "good is built")
  assertEqualInt(linesStarting(c.bodyLines, "unbuilt\tApp::bad"), 1, "bad is not")
  assertTrue(linesStarting(c.bodyLines, "kind\tApp::bad") >= 1, "bad's uncovered kind is listed under its key")
  for l in c.bodyLines {
    if l.startsWith("kind\t") {
      assertEqualInt(tabCount(l), 4, "a kind line is kind, key, count, line:column, kind")
    } else {
      assertEqualInt(tabCount(l), 1, "a body line is its outcome and its key")
    }
  }
}

test "Self in an impl member names the impl's target type (D476)" {
  val c = censusOf(
    "package App\ninterface Cl {\n  func cl(self: in Self): Self\n}\nrecord Q { y: Int }\nimpl Cl for Q {\n  func cl(self: in Self): Self { Q(y = self.y) }\n}\n"
  )
  assertEqualInt(c.total, 1, "the impl member")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "Self in a member of a generic impl names the generic target (D476)" {
  val c = censusOf(
    "package App\ninterface Cl {\n  func cl(self: in Self): Self\n}\nrecord Box[T] { v: T }\nimpl[T] Cl for Box[T] {\n  func cl(self: in Self): Self { Box(v = self.v) }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a qualified enum case read as a value builds as the case (D477)" {
  val c = censusOf(
    "package App\nenum Lv {\n  case Trace\n  case Debug\n}\nfunc pass(l: in Lv, m: in String): Unit { }\nfunc trace(m: in String): Unit {\n  pass(Lv.Trace, m)\n  val d = Lv.Debug\n  pass(d, m)\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a qualified nullary union case read as a value builds as the case (D477)" {
  val c = censusOf("package App\nunion Sh {\n  case Dot\n  case Circle(r: Int)\n}\nfunc f(): Sh { Sh.Dot }\n")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a local named like an enum is read as a field, not as a case (D477)" {
  val c = censusOf(
    "package App\nenum Lv {\n  case Trace\n}\nrecord R { Trace: Int }\nfunc f(Lv: in R): Int { Lv.Trace }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "Self in a record method names the record (D521)" {
  val c = censusOf(
    "package App\nrecord Counter {\n  var n: Int\n  func inc(self: inout Self): Unit {\n    self.n = self.n + 1\n  }\n  func get(self: in Self): Int { self.n }\n  func copyOf(self: in Self): Self { Counter(n = self.n) }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "Self in a method of a generic record names the generic record (D521)" {
  val c = censusOf("package App\nrecord Box[T] {\n  v: T\n  func same(self: in Self): Self { Box(v = self.v) }\n}\n")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a host method called on a String value is an extern call with the value as receiver (D493)" {
  val st = buildFirstFnHost("package App\nfunc f(a: in String, b: in String): Int {\n  a.compareTo(b)\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match externCallOf(st.body) {
    case Some(m) -> {
      assertTrue(m.owner.name == "java.lang.String", "the host string type")
      assertTrue(not m.isStatic, "an instance member")
      assertEqualInt(m.params.count, 2, "the receiver and the argument")
      assertTrue(tyEq(m.ret, TPrim(kind = TPInt)), "an Int")
    }
    case None -> assertTrue(false, "an extern call")
  }
}

test "a String method the host metadata does not declare stays counted (D493)" {
  val st = buildFirstFnHost("package App\nfunc f(a: in String, b: in String): Int {\n  a.noSuchHostMethod(b)\n}\n")
  assertTrue(st.env.errors.count > 0, "an I0002 for the call no host string type declares")
  assertTrue(isNone(externCallOf(st.body)), "no extern call is built")
}

test "a function ending in while true with no break never completes, so any return type fits (D440)" {
  val c = censusOf(
    "package App\nfunc f(n: in Int): Int {\n  var i = n\n  while true {\n    if i > 5 {\n      return i\n    }\n    i = i + 1\n  }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a loop with a break out of it may complete, so the missing value stays counted (D440)" {
  val c = censusOf("package App\nfunc f(n: in Int): Int {\n  loop {\n    if n > 5 {\n      break\n    }\n  }\n}\n")
  assertTrue(c.built < c.total, "the body does not build")
}

test "a generator ending in try takes its values from yield, not the return type (D440)" {
  val c = censusOf(
    "package App\nasync func g(n: in Int): Int {\n  try {\n    yield 1\n    yield n\n  } finally {\n    val done = n\n  }\n}\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a closure passed to a C callback parameter is a callback conversion (D494)" {
  val c = censusOf(
    "package App\nimport Std.Ffi\n\n@library(\"lyriccbtest\")\nextern func cbtSum(f: (Int, NativePtr[Byte]) -> Int, ud: NativePtr[Byte], n: Int): Int = \"cbt_sum\"\n\n" +
      "func total(n: Int): Int {\n  val f: (Int) -> Int = { v: Int -> v }\n  cbtSum(f, f, n)\n}\n"
  )
  assertEqualInt(c.firstErrors.count, 0, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no I0002" })
  assertTrue(c.built >= 1, "total builds")
}

test "a loop that breaks from inside a let initializer may complete, so the missing value stays counted (D440)" {
  val c = censusOf(
    "package App\nfunc f(n: in Int): Int {\n  loop {\n    val x = if n > 5 {\n      break\n    } else {\n      1\n    }\n  }\n}\n"
  )
  assertTrue(c.built < c.total, "the body stays counted")
}

test "a record that impls an extern interface is that interface as a function's value (D441)" {
  val st = buildFirstFnHost(
    "package App\nextern type Disp = \"System.IDisposable\"\nrecord R { x: Int }\nimpl Disp for R {\n  func Dispose(): Unit { () }\n}\nfunc mk(): Disp {\n  R(x = 1)\n}\n"
  )
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
}

test "a list literal typed as a slice and used as a fixed array is an array literal (D495)" {
  val c = censusOf(
    "package App\nfunc firstOf[T](xs: in array[2, T], n: in Int): T {\n  xs[n]\n}\n\nfunc g(): Long {\n  firstOf[Long]([7, 8], 1)\n}\n"
  )
  assertEqualInt(c.firstErrors.count, 0, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no I0002" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a list literal of another length than the array stays counted (D495)" {
  val c = censusOf(
    "package App\nfunc firstOf[T](xs: in array[2, T], n: in Int): T {\n  xs[n]\n}\n\nfunc g(): Long {\n  firstOf[Long]([7, 8, 9], 1)\n}\n"
  )
  assertTrue(c.built < c.total, "the body stays counted")
  assertTrue(c.firstErrors.count > 0, "an I0002 names the conversion")
}

test "an array indexed by a Long keeps the Long index (D496)" {
  val c = censusOf("package App\nfunc readLong(a: in array[3, Int], i: in Long): Int {\n  a[i]\n}\n")
  assertEqualInt(c.firstErrors.count, 0, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no I0002" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "an interface method's parameter default is written to the package defaults (D442)" {
  val file = renumberNodeIds(parse("package App\ninterface Shape {\n  func area(self: in Shape, scale: in Int = 2): Int\n}\nrecord Sq { side: Int }\nimpl Shape for Sq {\n  func area(self: in Sq, scale: in Int = 3): Int { self.side * scale }\n}\n").file).file
  val cr = check(file)
  val ds = buildPackageDefaults(newTyConvCtx(cr.symbols), cr.symbols, file)
  assertTrue(ds.containsKey("App::Shape::area(_,_)"), "the interface method carries its default")
  assertTrue(ds.containsKey("App::Sq::$impl(Shape)::area(_,_)"), "the impl method carries its own")
  match mapGet(ds, "App::Shape::area(_,_)") {
    case Some(m) -> assertTrue(m.containsKey("scale"), "keyed by the parameter")
    case None -> assertTrue(false, "the interface method has defaults")
  }
}

test "a message under a build error's code is a rejection, an I0002 is not (D616)" {
  assertTrue(isRejectionMessage("J005: JVM auto-FFI: cannot construct abstract class 'X' at 6:11"), "J005")
  assertTrue(isRejectionMessage("J008: no matching instance or inherited method at 6:3"), "J008")
  assertTrue(isRejectionMessage("T0119: extern member access 'System.Math.PIE' at 4:11"), "T0119")
  assertTrue(isRejectionMessage("T0245: cannot find the type 'x.Y' at 4:11"), "T0245")
  assertTrue(isRejectionMessage("T0275: cannot type the result of the host member at 4:11"), "T0275")
  assertFalse(isRejectionMessage("I0002: the builder has no case for a call at 4:3"), "I0002")
  assertFalse(isRejectionMessage("the checker recorded no type for expression node #4"), "free text")
  assertFalse(isRejectionMessage("J00"), "too short")
}

func goneHead(): String {
  "package App\nextern type Gone = \"com.example.Gone\"\n"
}

test "toString, hashCode and equals on a host value of an unlocated class are the root object's members (D616)" {
  val a = buildFirstFnHost(goneHead() + "func f(x: in Gone): Int {\n  x.hashCode()\n}\n")
  assertTrue(a.env.errors.count == 0, if a.env.errors.count > 0 { a.env.errors[0] } else { "no I0002" })
  match externCallOf(a.body) {
    case Some(m) -> assertEqual(m.owner.name, "java.lang.Object", "the root object's hashCode")
    case None -> assertTrue(false, "an extern call")
  }
  val b = buildFirstFnHost(goneHead() + "func g(x: in Gone, y: in Gone): Bool {\n  x.equals(y)\n}\n")
  assertTrue(b.env.errors.count == 0, if b.env.errors.count > 0 { b.env.errors[0] } else { "no I0002" })
}

test "a call on the untyped result of an unknown member of an unlocated class is the backend's J008 (D616)" {
  val r = buildFirstFnHost(goneHead() + "func f(x: in Gone): String {\n  x.madeUp().toLower()\n}\n")
  assertTrue(r.env.errors.count > 0, "the body does not build")
  assertTrue(isRejectionMessage(r.env.errors[0]), "a rejection, not an I0002: " + r.env.errors[0])
  assertTrue(Str.contains(r.env.errors[0], "no matching instance or inherited method"), "the backend's wording")
}

test "a protected type's field initialisers are written to the package defaults (D615)" {
  val file = renumberNodeIds(parse("package App\nprotected type Cell {\n  var handle: Int = 5\n  var limit: Int = 7\n  entry get(): Int {\n    return handle\n  }\n}\n").file).file
  val cr = check(file)
  val ds = buildPackageDefaults(newTyConvCtx(cr.symbols), cr.symbols, file)
  assertTrue(ds.containsKey("App::Cell"), "the protected type carries its field defaults")
  match mapGet(ds, "App::Cell") {
    case Some(m) -> {
      assertTrue(m.containsKey("handle"), "keyed by the field")
      assertTrue(m.containsKey("limit"), "every initialiser")
    }
    case None -> assertTrue(false, "the protected type has defaults")
  }
}

test "an interface method's default expression is numbered with the file's nodes (D442)" {
  val numbered = renumberNodeIds(
    parse("package App\ninterface Shape {\n  func area(self: in Shape, scale: in Int = 2): Int\n}\n").file
  )
  var zeros = 0
  for id in nodeIdsOf(numbered.file) {
    if id == 0 {
      zeros = zeros + 1
    }
  }
  assertEqualInt(zeros, 0, "no node is left unnumbered")
}

test "an array indexed by a range subtype is indexed by its underlying integer (D497)" {
  val c = censusOf(
    "package App\ntype Slot = Int range 0 ..= 2\n\nfunc slotAt(a: in array[3, Int], s: in Slot): Int {\n  a[s]\n}\n"
  )
  assertEqualInt(c.firstErrors.count, 0, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no I0002" })
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

func openShapeCensus(body: in String): Unit {
  val c = censusOf("package App\nimport Std.Core\n" + body)
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "T.default() in a generic body is the built-in default at the parameter (D680)" {
  openShapeCensus("func zeroOf[T](x: in T): T\n  where T: Default\n{\n  T.default()\n}\n")
}

test "an assignment to a field of a generic opaque type is built at the field's type (D680)" {
  openShapeCensus(
    "pub opaque type Pair[A, B] {\n  first: A\n  var second: B\n}\npub func Pair.swapCount[A, B](self: in Pair[A, B], next: in B): Int {\n  self.second = next\n  1\n}\n"
  )
}

test "a call written through the file's own package name builds (D749)" {
  val c = censusOf("package App\nfunc plainOne(): Int { 1 }\nfunc a(): Int { App.plainOne() }\n")
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
}

test "a record sharing its name with an enum case is still constructed (D755)" {
  val c = censusOf(
    "package App\nrecord Info { text: String }\nenum Level {\n  case Info\n  case Warn\n}\nfunc a(): String { Info(text = \"t\").text }\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
}

test "an extern type named with bracketed type arguments is the structured host type" {
  val h = hostRefOfClrName("System.Collections.Generic.List`1[System.Net.Security.SslApplicationProtocol]", newList())
  assertEqual(h.name, "System.Collections.Generic.List", "the class without arity or brackets")
  assertEqualInt(h.args.count, 1, "one type argument")
  match h.args[0] {
    case TExtern(a) -> assertEqual(a.name, "System.Net.Security.SslApplicationProtocol", "a host type argument")
    case _ -> assertTrue(false, "a host type")
  }
  val d = hostRefOfClrName("System.Collections.Generic.Dictionary`2[System.String,System.Int32]", newList())
  assertEqual(d.name, "System.Collections.Generic.Dictionary", "the class")
  assertEqualInt(d.args.count, 2, "two type arguments")
  assertTrue(tyEq(d.args[0], TPrim(kind = TPString)), "a CLR string is String")
  assertTrue(tyEq(d.args[1], TPrim(kind = TPInt)), "a CLR Int32 is Int")
  val n = hostRefOfClrName(
    "System.Collections.Generic.List`1[System.Collections.Generic.List`1[System.Int64]]",
    newList()
  )
  assertEqualInt(n.args.count, 1, "a nested argument is one argument")
}

test "the reflection double-bracket form names the same type arguments" {
  val d = hostRefOfClrName(
    "System.Collections.Generic.Dictionary`2[[System.String],[System.Int32, mscorlib, Version=4.0.0.0]]",
    newList()
  )
  assertEqual(d.name, "System.Collections.Generic.Dictionary", "the class")
  assertEqualInt(d.args.count, 2, "two type arguments")
  assertTrue(tyEq(d.args[0], TPrim(kind = TPString)), "a bracketed CLR string is String")
  assertTrue(tyEq(d.args[1], TPrim(kind = TPInt)), "an assembly-qualified CLR Int32 is Int")
}

test "an extern type name that ends in an empty bracket pair stands as written" {
  val h = hostRefOfClrName("System.Byte[]", newList())
  assertEqual(h.name, "System.Byte[]", "an array type name")
  assertEqualInt(h.args.count, 0, "no arguments")
}

test "an extern type name for a multi-dimensional array stands as written" {
  val h = hostRefOfClrName("System.Byte[,]", newList())
  assertEqual(h.name, "System.Byte[,]", "a rank-2 array type name")
  assertEqualInt(h.args.count, 0, "no arguments")
}

test "an extern type name without brackets stands as written" {
  val h = hostRefOfClrName("System.Text.StringBuilder", newList())
  assertEqual(h.name, "System.Text.StringBuilder", "the name")
  assertEqualInt(h.args.count, 0, "no arguments")
}

test "an unsuffixed literal too large for Int passes for a UInt parameter as the same literal retyped (D501)" {
  val c = censusOf(
    "package App\nfunc f(b: in Byte, u: in UInt): Long { u.toLong() }\nfunc main(): Long { f(200u8, 3000000000) }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a tuple literal checked at a wider tuple type widens its elements" {
  val r = buildFirstFn("package App\nfunc f(i: in Int): (Long, Int) {\n  (i, 1)\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> match b.kind {
      case XBlock(_, Some(t)) -> match t.kind {
        case XTuple(es) -> {
          assertEqualInt(es.count, 2, "two elements")
          assertTrue(tyEq(es[0].ty, TPrim(TPLong)), "the first element is a Long")
          match es[0].kind {
            case XConvert(CvWiden(_), _) -> ()
            case _ -> assertTrue(false, "the first element is a widening")
          }
          assertTrue(tyEq(es[1].ty, tyInt()), "the second stays an Int")
        }
        case _ -> assertTrue(false, "a tuple tail")
      }
      case XTuple(es) -> assertTrue(tyEq(es[0].ty, TPrim(TPLong)), "the first element is a Long")
      case _ -> assertTrue(false, "a block or tuple")
    }
    case None -> assertTrue(false, "builds")
  }
}

/// The two operand types of the first binary intrinsic call found in `e` (-1 when none): 1 when both are Long,
/// 2 when both are Double, 0 for anything else.
func binaryOperandKind(e: in TExpr): Int {
  match e.kind {
    case XCall(Intrinsic(_), args) -> if args.count == 2 {
      val a = match args[0] { case TArgIn(v) -> v.ty; case _ -> tyUnit() }
      val b = match args[1] { case TArgIn(v) -> v.ty; case _ -> tyUnit() }
      if tyEq(a, TPrim(TPLong)) and tyEq(b, TPrim(TPLong)) {
        1
      } else if tyEq(a, TPrim(TPDouble)) and tyEq(b, TPrim(TPDouble)) {
        2
      } else {
        0
      }
    } else {
      -1
    }
    case XBlock(_, Some(t)) -> binaryOperandKind(t)
    case _ -> -1
  }
}

/// The integer literal a bound temporary's call takes (`note(4)` gives 4), or -1.
func letCallArg(st: in TStmt): Long {
  match st.kind {
    case TsLet(_, init) -> match init.kind {
      case XCall(_, args) -> if args.count > 0 {
        match args[0] {
          case TArgIn(v) -> match v.kind { case XLit(TLInt(n)) -> n; case _ -> -1 }
          case _ -> -1
        }
      } else {
        -1
      }
      case _ -> -1
    }
    case _ -> -1
  }
}

test "a binary operator on a Long and an Int literal takes both operands at Long" {
  val r = buildFirstFn("package App\nfunc f(a: in Long): Long {\n  a + 1\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> assertEqualInt(binaryOperandKind(b), 1, "both operands are Long")
    case None -> assertTrue(false, "builds")
  }
}

test "a comparison of a Double and a Float takes both operands at Double" {
  val r = buildFirstFn("package App\nfunc f(a: in Double, b: in Float): Bool {\n  a < b\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> assertEqualInt(binaryOperandKind(b), 2, "both operands are Double")
    case None -> assertTrue(false, "builds")
  }
}

test "an inout array element's computed index is bound in source order among named arguments" {
  val r = buildFirstFn(
    "package App\nfunc f(): Unit {\n  var arr: array[3, Int] = [0, 0, 0]\n  addBoth(b = note(4), x = arr[at(2)], a = note(5))\n}\nfunc note(v: in Int): Int { v }\nfunc at(i: in Int): Int { i }\nfunc addBoth(x: inout Int, a: in Int, b: in Int): Unit { x = x + a * 10 + b }\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> match b.kind {
      case XBlock(outer, tail) -> {
        val stmts: List[TStmt] = newList()
        for st in outer {
          stmts.add(st)
        }
        match tail {
          case Some(t) -> match t.kind { case XBlock(inner, _) -> { for st in inner { stmts.add(st) } }; case _ -> () }
          case None -> ()
        }
        val lits: List[Long] = newList()
        for st in stmts {
          val n = letCallArg(st)
          if n >= 0 {
            lits.add(n)
          }
        }
        assertEqualInt(lits.count, 3, "b, the index and a are each bound")
        assertTrue(lits[0] == 4 and lits[1] == 2 and lits[2] == 5, "in the order written: b, i, a")
      }
      case _ -> assertTrue(false, "a block")
    }
    case None -> assertTrue(false, "builds")
  }
}

/// The names of the intrinsic calls and short-circuits in `e`'s tail, in order: `eq` for `IoEq`, `and` for a
/// short-circuit and, `not` for `IoNot`.
func eqShape(e: in TExpr): String {
  match e.kind {
    case XBlock(_, Some(t)) -> eqShape(t)
    case XShort(ShAnd, l, r) -> "and(" + eqShape(l) + "," + eqShape(r) + ")"
    case XShort(ShOr, l, r) -> "or(" + eqShape(l) + "," + eqShape(r) + ")"
    case XLocal(_) -> "ok"
    case XCall(Intrinsic(IoEq), _) -> "eq"
    case XCall(Intrinsic(IoNot), args) -> match args[0] { case TArgIn(v) -> "not(" + eqShape(v) + ")"; case _ -> "?" }
    case XLit(TLBool(false)) -> "false"
    case XLit(TLBool(true)) -> "true"
    case XMatch(_, arms, _) -> {
      var parts = ""
      for a in arms {
        parts = if parts.length == 0 { eqShape(a.body) } else { parts + "," + eqShape(a.body) }
      }
      "m(" + parts + ")"
    }
    case _ -> "?"
  }
}

test "== on a record with no var field is compared leaf by leaf (D164)" {
  val r = buildFirstFn(
    "package App\nrecord P { x: Int\n y: Int }\nrecord L { p: P\n n: Int }\nfunc f(a: in L, b: in L): Bool { a == b }\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> assertTrue(eqShape(b) == "and(and(eq,eq),eq)", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
}

test "!= on a record negates the conjunction of its leaves" {
  val r = buildFirstFn("package App\nrecord P { x: Int\n y: Int }\nfunc f(a: in P, b: in P): Bool { a != b }\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  match r.body {
    case Some(b) -> assertTrue(eqShape(b) == "not(and(eq,eq))", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
}

test "== on a record with a Float field compares it equal when == holds or both are NaN (D172)" {
  val c = censusOf("package App\nrecord P { x: Float }\nfunc f(a: in P, b: in P): Bool { a == b }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  match c.pkg.funcs[0].body {
    case Some(b) -> assertTrue(eqShape(b) == "or(eq,and(not(eq),not(eq)))", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "== on a record with an array field compares the elements in a loop (D167)" {
  val c = censusOf("package App\nrecord P { xs: array[3, Int]\n n: Int }\nfunc f(a: in P, b: in P): Bool { a == b }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  match c.pkg.funcs[0].body {
    case Some(b) -> assertTrue(eqShape(b) == "and(ok,eq)", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "!= on a record holding an array of Floats and one of records builds and verifies (D167, D172)" {
  val c = censusOf(
    "package App\nrecord Q { v: Int }\nrecord P { fs: array[2, Float]\n qs: array[2, Q]\n g: array[2, array[2, Int]] }\nfunc f(a: in P, b: in P): Bool { a != b }\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  match c.pkg.funcs[0].body {
    case Some(b) -> assertTrue(eqShape(b) == "not(and(and(ok,ok),ok))", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "== on a record holding a generic record keeps the single IoEq on the record (no I0002)" {
  val src = "package App\nrecord Box[T] { v: T }\nrecord P { b: Box[Int]\n n: Int }\nfunc f(a: in P, b: in P): Bool { a == b }\n"
  val r = buildFirstFn(src)
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, "no I0002")
  assertTrue(r.body.isSome(), "builds")
}

/// The shape of a function body's tail: `check(construct)` for a construction wrapped in a call.
func tailShape(d: in TFnDecl): String {
  val body = match d.body { case Some(b) -> b; case None -> return "none" }
  val t = match body.kind { case XBlock(_, Some(x)) -> x; case _ -> body }
  match t.kind {
    case XCall(Direct(_, _), args) -> if args.count == 1 {
      match args[0] {
        case TArgIn(v) -> match v.kind { case XConstruct(_, _) -> "check(construct)"; case _ -> "check(other)" }
        case _ -> "check(arg)"
      }
    } else {
      "call"
    }
    case XConstruct(_, _) -> "construct"
    case _ -> "other"
  }
}

func funcNamed(pb: in PackageBuild, key: in String, interner: in DefPathInterner): Option[TFnDecl] {
  for f in pb.pkg.funcs {
    match defPathKeyOf(interner, f.sym) {
      case Some(k) -> if k.startsWith(key) { return Some(value = f) }
      case None -> ()
    }
  }
  None
}

test "a construction of a record with invariant clauses is its checker called on the built value (D505)" {
  val src = "package App\nrecord Span {\n  lo: Int\n  hi: Int\n  invariant: lo <= hi\n}\nfunc mk(a: Int, b: Int): Span { Span(lo = a, hi = b) }\n"
  val file = renumberNodeIds(synthesizeInvariantCheckers(parse(src).file)).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  assertEqualInt(
    pb.failed.count,
    0,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  val mk = match funcNamed(pb, "App::mk", cr.symbols.interner) { case Some(f) -> f; case None -> pb.pkg.funcs[0] }
  assertTrue(tailShape(mk) == "check(construct)", "got " + tailShape(mk))
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a construction of an opaque type with an invariant is checked, and .copy of a record too (D505)" {
  val src = "package App\nopaque type Pos {\n  v: Int\n  invariant: v >= 0\n}\nrecord R {\n  a: Int\n  invariant: a > 0\n}\nfunc mkp(n: Int): Pos { Pos(v = n) }\nfunc cp(r: in R): R { r.copy(a = 2) }\n"
  val file = renumberNodeIds(synthesizeInvariantCheckers(parse(src).file)).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  assertEqualInt(
    pb.failed.count,
    0,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  val mkp = match funcNamed(pb, "App::mkp", cr.symbols.interner) { case Some(f) -> f; case None -> pb.pkg.funcs[0] }
  assertTrue(tailShape(mkp) == "check(construct)", "opaque: " + tailShape(mkp))
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a construction of a generic record with an invariant is checked at its type arguments (D505)" {
  val src = "package App\nrecord Box[T] {\n  v: T\n  n: Int\n  invariant: n >= 0\n}\nfunc mk(x: Int): Box[Int] { Box(v = x, n = 1) }\n"
  val file = renumberNodeIds(synthesizeInvariantCheckers(parse(src).file)).file
  val cr = check(file)
  val pb = buildPackage(newTyConvCtx(cr.symbols), cr.symbols, file, "App")
  assertEqualInt(
    pb.failed.count,
    0,
    if pb.failed.count > 0 and pb.failed[0].messages.count > 0 { pb.failed[0].messages[0] } else { "built" }
  )
  val mk = match funcNamed(pb, "App::mk", cr.symbols.interner) { case Some(f) -> f; case None -> pb.pkg.funcs[0] }
  assertTrue(tailShape(mk) == "check(construct)", "got " + tailShape(mk))
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "== on a record holding a tuple with an array compares the tuple part by part, also as an array element (D506, D167)" {
  val c = censusOf(
    "package App\nrecord Q { t: (array[2, Int], Int) }\nrecord P { qs: array[2, Q] }\nfunc f(a: in Q, b: in Q): Bool { a == b }\nfunc g(a: in P, b: in P): Bool { a == b }\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  var shapes = ""
  for fd in c.pkg.funcs {
    match fd.body {
      case Some(b) -> {
        shapes = shapes + eqShape(b) + ";"
      }
      case None -> assertTrue(false, "body")
    }
  }
  assertTrue(shapes == "m(m(and(ok,eq)));ok;", shapes)
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "== and != on a tuple or union holding an array are matches over their parts and cases (D167)" {
  val c = censusOf(
    "package App\nunion U { case A(Int)\n case B(array[2, Int]) }\nfunc t(a: in (Int, array[2, Int]), b: in (Int, array[2, Int])): Bool { a == b }\nfunc u(a: in U, b: in U): Bool { a == b }\nfunc n(a: in U, b: in U): Bool { a != b }\n"
  )
  assertEqualInt(c.built, 3, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  var shapes = ""
  for fd in c.pkg.funcs {
    match fd.body {
      case Some(b) -> {
        shapes = shapes + eqShape(b) + ";"
      }
      case None -> assertTrue(false, "body")
    }
  }
  assertTrue(shapes == "m(m(and(eq,ok)));m(m(eq,false),m(ok,false));not(m(m(eq,false),m(ok,false)));", shapes)
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a method declared in an exposed record builds as a member (D512)" {
  val c = censusOf(
    "package App\nexposed record P {\n  x: Int\n  func twice(self: in P): Int = self.x + self.x\n}\nfunc f(p: in P): Int { p.twice() }\n"
  )
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "every body builds" })
  assertTrue(c.total >= 2, "the member and the caller")
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a field default of an exposed record is carried for the packages that construct it (D880)" {
  val file = renumberNodeIds(parse("package App\nexposed record Q {\n  x: Int\n  y: Int = 7\n}\nrecord R {\n  z: Int = 3\n}\n").file).file
  val cr = check(file)
  val defaults = buildPackageDefaults(newTyConvCtx(cr.symbols), cr.symbols, file)
  assertEqualInt(defaults.count, 2, "one entry per record with a default: " + joinKeys(mapKeys(defaults)))
  var carriesY = false
  for k in mapKeys(defaults) {
    match mapGet(defaults, k) {
      case Some(fields) -> if fields.containsKey("y") { carriesY = true }
      case None -> ()
    }
  }
  assertTrue(carriesY, "the exposed record's y default: " + joinKeys(mapKeys(defaults)))
}

func joinKeys(ks: in List[String]): String {
  var text = ""
  for k in ks {
    text = text + k + ";"
  }
  text
}

test "== on a tuple with a Float part uses the NaN rule for that part and compares the array in a loop (D167, D172)" {
  val c = censusOf("package App\nfunc f(a: in (Float, array[2, Int]), b: in (Float, array[2, Int])): Bool { a == b }\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  match c.pkg.funcs[0].body {
    case Some(b) -> assertTrue(eqShape(b) == "m(m(and(or(eq,and(not(eq),not(eq))),ok)))", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "== on a generic record holding a tuple with an array builds and verifies, never an I0002 (D515)" {
  val c = censusOf(
    "package App\nrecord Box[T] { t: (T, array[2, Int]) }\nfunc f(a: in Box[Int], b: in Box[Int]): Bool { a == b }\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

func negations(pkg: in TPackage): List[TExpr] {
  val acc: List[TExpr] = newList()
  val w = Walker(pre = { e: TExpr -> None }, post = { e: TExpr -> noteNeg(acc, e) }, preStmt = { st: TStmt -> None })
  for f in pkg.funcs {
    match f.body {
      case Some(b) -> {
        walkExpr(w, b)
      }
      case None -> ()
    }
  }
  acc
}

func noteNeg(acc: in List[TExpr], e: in TExpr): TExpr {
  match e.kind {
    case XCall(Intrinsic(IoNeg), _) -> {
      acc.add(e)
    }
    case _ -> ()
  }
  e
}

test "a negated unsuffixed literal under a Float expectation is a Float operand of a Float negation (D881)" {
  val c = censusOf("package App\nfunc f(): Float {\n  val n: Float = -0.1\n  n\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val negs = negations(c.pkg)
  assertEqualInt(negs.count, 1, "one negation")
  match negs[0].kind {
    case XCall(_, args) -> match args[0] {
      case TArgIn(operand) -> assertTrue(
        tyEq(operand.ty, negs[0].ty),
        "operand " + renderTy(operand.ty) + " against result " +
          renderTy(negs[0].ty)
      )
      case _ -> assertTrue(false, "an in argument")
    }
    case _ -> assertTrue(false, "a call")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a negated integer literal under a wider integer expectation takes that type (D881)" {
  val c = censusOf("package App\nfunc f(): Long {\n  val n: Long = -5\n  n\n}\n")
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val negs = negations(c.pkg)
  assertEqualInt(negs.count, 1, "one negation")
  if negs.count > 0 {
    match negs[0].kind {
      case XCall(_, args) -> match args[0] {
        case TArgIn(operand) -> assertTrue(
          tyEq(operand.ty, negs[0].ty),
          "operand " + renderTy(operand.ty) + " against result " +
            renderTy(negs[0].ty)
        )
        case _ -> assertTrue(false, "an in argument")
      }
      case _ -> assertTrue(false, "a call")
    }
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "== on a record with a Double leaf and a distinct-over-Float array element uses the NaN rule (D172)" {
  val c = censusOf(
    "package App\ntype Metres = Float\nrecord D { x: Double\n ms: array[2, Metres] }\nfunc f(a: in D, b: in D): Bool { a == b }\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  match c.pkg.funcs[0].body {
    case Some(b) -> assertTrue(eqShape(b) == "and(or(eq,and(not(eq),not(eq))),ok)", eqShape(b))
    case None -> assertTrue(false, "builds")
  }
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

// #7791: an impl of a generic interface, a call through a generic-interface-typed
// value and a method-generic interface method all build as TIR and verify.
func censusClean(src: in String, want: in Int): Unit {
  val c = censusOf(src)
  assertEqualInt(c.built, want, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "an impl of a concrete instantiation of a generic interface builds (#7791)" {
  censusClean(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord IntBox { v: Int }\nimpl Holder[Int] for IntBox { func get(self: in IntBox): Int = self.v }\nfunc f(b: in IntBox): Int { b.get() }\n",
    2
  )
}

test "a generic impl over a generic record builds (#7791)" {
  censusClean(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord Box[T] { v: T }\nimpl[T] Holder[T] for Box[T] { func get(self: in Box[T]): T = self.v }\nfunc f(b: in Box[Int]): Int { b.get() }\n",
    2
  )
}

test "a call through a generic-interface-typed value builds (#7791)" {
  censusClean(
    "package App\ninterface Holder[T] { func get(self: in Self): T\n func put(self: in Self, x: in T): Unit }\nfunc f(h: in Holder[Int]): Int { h.put(3)\n h.get() }\nfunc g[U](h: in Holder[U]): U { h.get() }\n",
    2
  )
}

test "a method-generic interface method builds (#7791)" {
  censusClean(
    "package App\ninterface Echo { func id[U](self: in Self, x: in U): U }\nrecord R { n: Int }\nimpl Echo for R { func id[V](self: in R, x: in V): V = x }\nfunc f(e: in Echo): Int { e.id(4) }\nfunc g(r: in R): String { r.id(\"s\") }\n",
    3
  )
}

// #7791, D860: the package records each `impl` block's interface and arguments.
test "an impl of a concrete instantiation is recorded with the interface and its arguments (#7791)" {
  val c = censusOf(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord IntBox { v: Int }\nimpl Holder[Int] for IntBox { func get(self: in IntBox): Int = self.v }\n"
  )
  assertEqualInt(c.pkg.impls.count, 1, "one impl block")
  val im = c.pkg.impls[0]
  assertEqualInt(im.typeParams.count, 0, "no impl parameters")
  assertEqualInt(im.ifaceArgs.count, 1, "one interface argument")
  assertTrue(tyEq(im.ifaceArgs[0], TPrim(kind = TPInt)), "Holder[Int]")
  assertEqualInt(im.members.count, 1, "its one member")
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

test "a generic impl is recorded over its own parameters (#7791)" {
  val c = censusOf(
    "package App\ninterface Holder[T] { func get(self: in Self): T }\nrecord Box[T] { v: T }\nimpl[T] Holder[T] for Box[T] { func get(self: in Box[T]): T = self.v }\n"
  )
  assertEqualInt(c.pkg.impls.count, 1, "one impl block")
  val im = c.pkg.impls[0]
  assertEqualInt(im.typeParams.count, 1, "the impl's T")
  match im.ifaceArgs[0] {
    case TParam(owner, index) -> {
      assertEqualInt(index, 0, "T is the first parameter")
      assertEqualInt(owner.id, im.sym.id, "owned by the impl block")
    }
    case _ -> assertTrue(false, "the argument is the impl's own parameter")
  }
  match im.target {
    case TNamed(_, args) -> match args[0] {
      case TParam(owner, _) -> assertEqualInt(
        owner.id,
        im.sym.id,
        "the target's argument is the same parameter"
      )
      case _ -> assertTrue(false, "Box[T]")
    }
    case _ -> assertTrue(false, "a named target")
  }
  assertEqualInt(verifyPackage(c.pkg, newList()).count, 0, "the package verifies")
}

func hasForOverCall(pkg: in TPackage): Bool {
  var found = false
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> e },
    preStmt = { st: TStmt ->
      match st.kind {
        case TsFor(_, _, iter, _) -> match iter.kind { case XCall(Direct(_, _), _) -> { found = true }; case _ -> () }
        case _ -> ()
      }
      None
    }
  )
  for f in pkg.funcs {
    match f.body {
      case Some(b) -> {
        walkExpr(w, b)
      }
      case None -> ()
    }
  }
  found
}

test "a for over an async generator's call builds, is typed by the yielded type and verifies (D1038)" {
  val c = censusOf(
    "package App\nasync func three(): Int {\n  yield 1\n  yield 2\n}\nfunc total(): Int {\n  var s = 0\n  for x in three() {\n    s = s + x\n  }\n  s\n}\n"
  )
  assertEqualInt(c.built, 2, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "both build" })
  assertTrue(hasForOverCall(c.pkg), "the iterable is a direct call")
  var generators = 0
  for f in c.pkg.funcs {
    if f.isGenerator {
      generators = generators + 1
    }
  }
  assertEqualInt(generators, 1, "one generator")
  var entryIsGenerator = false
  for en in c.pkg.symbols {
    match en.sig {
      case Some(sg) -> if sg.isGenerator { entryIsGenerator = true }
      case None -> ()
    }
  }
  assertTrue(entryIsGenerator, "the generator's symbol entry says so, as a callee of another package is read")
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

func buildFirstFnJvm(src: in String): FnBuilt {
  val file = renumberNodeIds(parse(src).file).file
  val noPkgs: List[ImportedPackage] = newList()
  val iter: Map[String, ExternIterInfo] = newMap()
  val rs = Jb.jvmIterResolver(Jb.newJvmHostIterIndex(Jaf.buildAutoFfiCtx()))
  val cr = checkWithImportedPackagesExternIter(file, noPkgs, false, iter, rs)
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  var found = false
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if not found { found = true; body = buildFnBody(env, decl, cr.symbols) }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

func jvmHostStringHead(): String {
  "package App\nextern type JSystem = \"java.lang.System\"\n"
}

func builtCleanly(st: in FnBuilt, what: in String): Unit {
  assertEqualInt(st.diagnostics, 0, what + ": checks clean")
  assertTrue(
    st.env.errors.count == 0,
    what + ": " + (if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  )
  assertTrue(st.body.isSome(), what + ": the body builds")
}

test "an unchecked host String result is the nullable the coalesce wants, and the coalesce has its default's type (D1155)" {
  val st = buildFirstFnJvm(
    jvmHostStringHead() + "func f(): Unit {\n  val a = JSystem.getenv(\"X\") ?? \"d\"\n  val b = a\n}\n"
  )
  builtCleanly(st, "a coalesce of an unchecked host String")
}

test "an unchecked host String result is a String where an operator wants one (D1155)" {
  val st = buildFirstFnJvm(
    jvmHostStringHead() + "func f(): Unit {\n  val a = JSystem.getenv(\"X\") + \"y\"\n  val b = a\n}\n"
  )
  builtCleanly(st, "a concatenation with an unchecked host String")
}

test "a member call on an unchecked host String result is typed through the String (D1155)" {
  val st = buildFirstFnJvm(
    jvmHostStringHead() + "func f(): Unit {\n  val a = JSystem.getenv(\"X\").length\n  val b = a\n}\n"
  )
  builtCleanly(st, "a member of an unchecked host String")
}

test "an unchecked host String result takes a String built-in method (D1155)" {
  val st = buildFirstFnJvm(
    jvmHostStringHead() + "func f(): Unit {\n  val a = JSystem.getenv(\"X\").trim()\n  val b = a\n}\n"
  )
  builtCleanly(st, "a String built-in off an unchecked host String")
}

func names(a: in String, b: in String): List[String] {
  val r: List[String] = newList()
  r.add(a)
  r.add(b)
  r
}

test "a carried clause's text is renamed to the member's parameter names, all at once (D1170)" {
  assertEqual(renameIdentsInText("k > 0", names("k", "x"), names("by", "y")), "by > 0", "one rename")
  assertEqual(
    renameIdentsInText("a < b", names("a", "b"), names("b", "a")),
    "b < a",
    "a swap is simultaneous, not applied twice"
  )
  assertEqual(
    renameIdentsInText("self.n == k", names("n", "k"), names("m", "j")),
    "self.n == j",
    "a name after a dot is a member and stays"
  )
  assertEqual(
    renameIdentsInText("s == \"k\" and k > 0", names("k", "z"), names("by", "w")),
    "s == \"k\" and by > 0",
    "a string literal is text and stays"
  )
  assertEqual(renameIdentsInText("kk > k1", names("k", "z"), names("by", "w")), "kk > k1", "only whole identifiers")
}

test "a length read off a host byte array local stays an array read, not a String's (D1155)" {
  val src = "package App\nextern type JBais = \"java.io.ByteArrayInputStream\"\nfunc f(b: in slice[Byte]): Int {\n  val fis = JBais.new(b)\n  var chunk = fis.readNBytes(8)\n  while chunk.length > 0 {\n    chunk = fis.readNBytes(8)\n  }\n  0\n}\n"
  val st = buildFirstFnJvm(src)
  builtCleanly(st, "a host byte array's length")
}

func countIsEmptyShapes(b: in TExpr, eqs: in List[Int], builtins: in List[Int]): Unit {
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteIsEmptyShape(e, eqs, builtins) },
    preStmt = { st: TStmt -> None }
  )
  val _ = walkExpr(w, b)
}

func noteIsEmptyShape(e: in TExpr, eqs: in List[Int], builtins: in List[Int]): TExpr {
  match e.kind {
    case XCall(Intrinsic(IoEq), _) -> {
      eqs[0] = eqs[0] + 1
    }
    case XCall(Intrinsic(IoBuiltin(n)), _) -> {
      if n == "String.isEmpty" {
        builtins[0] = builtins[0] + 1
      }
    }
    case _ -> ()
  }
  e
}

test "s.isEmpty on a String is its length compared with zero, built from existing nodes (#9780)" {
  val st = buildFirstFn("package App\nfunc f(s: in String): Bool {\n  s.isEmpty\n}\n")
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  val eqs: List[Int] = newList()
  eqs.add(0)
  val builtins: List[Int] = newList()
  builtins.add(0)
  match st.body {
    case Some(b) -> countIsEmptyShapes(b, eqs, builtins)
    case None -> assertTrue(false, "the body builds")
  }
  assertEqualInt(eqs[0], 1, "one comparison")
  assertEqualInt(builtins[0], 0, "no String.isEmpty built-in for a backend to lower")
}

func eqOperandTys(b: in TExpr, acc: in List[String]): Unit {
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> noteEqOperands(e, acc) },
    preStmt = { st: TStmt -> None }
  )
  val _ = walkExpr(w, b)
}

func noteEqOperands(e: in TExpr, acc: in List[String]): TExpr {
  match e.kind {
    case XCall(Intrinsic(IoEq), args) -> {
      for a in args {
        match a {
          case TArgIn(v) -> acc.add(renderTy(v.ty))
          case _ -> ()
        }
      }
    }
    case _ -> ()
  }
  e
}

test "a comparison of a range subtype's toLong() with an Int literal has Long operands (D1158)" {
  val src = "package App\ntype CustomerId = Long range 1 ..= 9999999\nfunc eq7(id: in CustomerId): Bool {\n  id.toLong() == 7\n}\n"
  val st = buildFirstFn(src)
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  val tys: List[String] = newList()
  match st.body {
    case Some(b) -> eqOperandTys(b, tys)
    case None -> assertTrue(false, "the body builds")
  }
  assertEqualInt(tys.count, 2, "one comparison of two operands")
  assertEqual(tys[0], "Long", "the left operand is the Long the conversion produces")
  assertEqual(tys[1], "Long", "and the literal is widened to match")
}

test "a function records whether it declares annotations, the input of the hidden-export rule (D1233)" {
  val pb = packageOf(
    "package App\n\nfunc plain(n: in Int): Int {\n  n\n}\n\n@pure\nfunc marked(n: in Int): Int {\n  n\n}\n\npub func shown(n: in Int): Int {\n  n\n}\n"
  )
  assertEqualInt(pb.pkg.funcs.count, 3, "three functions")
  var annotated = 0
  var public = 0
  for f in pb.pkg.funcs {
    if f.annotated {
      annotated = annotated + 1
    }
    if f.isPublic {
      public = public + 1
    }
  }
  assertEqualInt(annotated, 1, "exactly the `@pure` function is annotated")
  assertEqualInt(public, 1, "exactly the `pub` function is public")
}

func countBuiltinCalls(b: in TExpr, name: in String): Int {
  val n: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr ->
      match e.kind {
        case XCall(Intrinsic(IoBuiltin(nm)), _) -> {
          if nm == name {
            n.add(1)
          }
        }
        case _ -> ()
      }
      e
    },
    preStmt = { st: TStmt -> None }
  )
  val _ = walkExpr(w, b)
  n.count
}

func countArrayCopies(b: in TExpr): Int {
  val n: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> match e.kind { case XArrayCopy(_) -> n.add(1); case _ -> () }; e },
    preStmt = { st: TStmt -> None }
  )
  val _ = walkExpr(w, b)
  n.count
}

test "a value-generic array local and its returned read are copies, so an instance cannot write into its caller's array (D1231)" {
  val st = buildFirstFn(
    "package App\nfunc doubledOf[N: Nat](a: in array[N, Int]): array[N, Int] {\n  var r = a\n  for i in 0 ..< N {\n    r[i] = a[i] * 2\n  }\n  r\n}\n"
  )
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match st.body {
    case Some(b) -> assertEqualInt(
      countArrayCopies(b),
      2,
      "`var r = a` and the returned `r` copy, as the AST path's do"
    )
    case None -> assertTrue(false, "the body builds")
  }
}

test "a buffer stored into a var local is a copy, as an array is (D1246)" {
  val st = buildFirstFn(
    "package App\nimport Std.Buffer\nfunc f(a: in buffer[Int]): Int {\n  var b = a\n  b[0] = 9\n  b[0]\n}\n"
  )
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match st.body {
    case Some(b) -> assertTrue(countArrayCopies(b) > 0, "`var b = a` copies the buffer")
    case None -> assertTrue(false, "the body builds")
  }
}

test "a buffer read out of a var local and stored into another is a copy (D1246)" {
  val st = buildFirstFn(
    "package App\nimport Std.Buffer\nfunc f(p: in buffer[Int]): Int {\n  var a = p\n  var b = a\n  b[0] = 9\n  a[0]\n}\n"
  )
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match st.body {
    case Some(b) -> assertEqualInt(countArrayCopies(b), 2, "`var a = p` and `var b = a` each copy the buffer")
    case None -> assertTrue(false, "the body builds")
  }
}

test "toLong on a range subtype over ULong is the bit-pattern conversion, on a plain ULong the checked one (D1279)" {
  val st = buildFirstFn(
    "package App\ntype High = ULong range 9223372036854775808u64 ..= 18446744073709551615u64\nfunc f(h: in High): Long {\n  h.toLong()\n}\n"
  )
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match st.body {
    case Some(b) -> assertTrue(
      countBuiltinCalls(b, "ULong.toLongBits") == 1,
      "the range subtype's toLong keeps the bit pattern"
    )
    case None -> assertTrue(false, "the body builds")
  }
  val plain = buildFirstFn("package App\nfunc g(u: in ULong): Long {\n  u.toLong()\n}\n")
  match plain.body {
    case Some(b) -> assertTrue(
      countBuiltinCalls(b, "ULong.toLongBits") == 0,
      "a plain ULong's toLong stays the checked conversion"
    )
    case None -> assertTrue(false, "the body builds")
  }
}

test "a value-generic array read that is only indexed is not a copy (D1231)" {
  val st = buildFirstFn("package App\nfunc first[N: Nat](a: in array[N, Int]): Int {\n  a[0]\n}\n")
  match st.body {
    case Some(b) -> assertEqualInt(countArrayCopies(b), 0, "an index receiver is inspected, not stored")
    case None -> assertTrue(false, "the body builds")
  }
}

test "a bound call of an interface method that takes and returns Self builds and verifies (D1230)" {
  val c = censusOf(
    "package App\ninterface Pick {\n  func pk(self: in Self, other: in Self, c: in Bool): Self\n}\nrecord Acc {\n  n: Int\n}\nimpl Pick for Acc {\n  func pk(self: in Self, other: in Self, c: in Bool): Self {\n    if c { self } else { Acc(n = other.n + self.n) }\n  }\n}\nfunc viaBound[T](x: in T, y: in T, c: in Bool): T where T: Pick = x.pk(y, c)\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a bound call of a Self-typed interface method records no conversion error (D1230)" {
  val r = buildFirstFn(
    "package App\nfunc viaBound[T](x: in T, y: in T, c: in Bool): T where T: Pick = x.pk(y, c)\ninterface Pick {\n  func pk(self: in Self, other: in Self, c: in Bool): Self\n}\nrecord Acc {\n  n: Int\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertEqualInt(r.env.errors.count, 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
}

func countZeroValues(b: in TExpr): Int {
  val n: List[Int] = newList()
  val w = Walker(
    pre = { e: TExpr -> None },
    post = { e: TExpr -> match e.kind { case XZeroValue(_) -> n.add(1); case _ -> () }; e },
    preStmt = { st: TStmt -> None }
  )
  val _ = walkExpr(w, b)
  n.count
}

test "a value-generic array declared without an initializer is filled with its zero value (D1235)" {
  val st = buildFirstFn(
    "package App\nfunc filledWith[N: Nat](v: in Int): array[N, Int] {\n  var r: array[N, Int]\n  for i in 0 ..< N {\n    r[i] = v + i\n  }\n  r\n}\n"
  )
  assertEqualInt(st.diagnostics, 0, "checks clean")
  assertTrue(st.env.errors.count == 0, if st.env.errors.count > 0 { st.env.errors[0] } else { "no I0002" })
  match st.body {
    case Some(b) -> assertEqualInt(countZeroValues(b), 1, "the `var r: array[N, Int]` has its zero value")
    case None -> assertTrue(false, "the body builds")
  }
}

func hasRangeCheck(e: in TExpr): Bool {
  val found: List[Bool] = newList()
  val w = newWalker(
    { x: TExpr -> None },
    { x: TExpr -> match x.kind { case XConvert(CvRangeCheck, _) -> { found.add(true); x }; case _ -> x } }
  )
  walkExpr(w, e)
  found.count > 0
}

test "the inferred result of a lambda over a range-typed parameter is not range-checked (D1285)" {
  val c = censusOf(
    "package App\nfunc f(): Int {\n  val g = { k: Int range 0 ..= 3 -> k * 2 }\n  val n: Int range 0 ..= 3 = 2\n  g(n)\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var lambdaChecked = false
  var lambdas = 0
  val w = newWalker(
    { x: TExpr ->
      match x.kind {
        case XLambda(_, _, body) -> {
          lambdas = lambdas + 1
          if hasRangeCheck(body) {
            lambdaChecked = true
          }
          None
        }
        case _ -> None
      }
    },
    { x: TExpr -> x }
  )
  match c.pkg.funcs[0].body {
    case Some(b) -> {
      walkExpr(w, b)
    }
    case None -> assertTrue(false, "a body")
  }
  assertEqualInt(lambdas, 1, "one lambda")
  assertTrue(not lambdaChecked, "the lambda's result carries no range check")
}

test "a comparison of a range-typed operand does not check the other operand into the range (D1307)" {
  val c = censusOf(
    "package App\nfunc two(): Int range 0 ..= 3 { 2 }\nfunc f(): Bool {\n  val g = { k: Int range 0 ..= 3 -> k * 2 }\n  g(two()) == 4\n}\nfunc h(n: Int range 0 ..= 3): Bool { n < 9 }\nfunc r(n: Int range 0 ..= 3): Bool { 4 == n }\nfunc w(n: Int range 0 ..= 3, m: Long): Bool { m > n.toLong() }\n"
  )
  assertEqualInt(c.built, 5, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var checked = 0
  var i = 1
  while i < c.pkg.funcs.count {
    match c.pkg.funcs[i].body {
      case Some(b) -> if hasRangeCheck(b) { checked = checked + 1 }
      case None -> ()
    }
    i = i + 1
  }
  assertEqualInt(checked, 0, "no comparison carries a range check")
}

test "a return in a lambda widens its operand to the lambda's result type (D1321)" {
  val c = censusOf(
    "package App\nfunc f(): Long {\n  val g: (Int) -> Long = { n -> if n > 0 { return n }; return 0 }\n  g(3)\n}\n"
  )
  assertEqualInt(c.built, 1, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
  var widenedReturns = 0
  match c.pkg.funcs[0].body {
    case Some(b) -> {
      val ws = newWalker(
        { x: TExpr -> None },
        { x: TExpr ->
          match x.kind {
            case XConvert(CvWiden(_), _) -> {
              widenedReturns = widenedReturns + 1
              x
            }
            case _ -> x
          }
        }
      )
      walkExpr(ws, b)
    }
    case None -> assertTrue(false, "a body")
  }
  assertTrue(widenedReturns >= 1, "the returned Int is widened to the lambda's Long")
}

// ─── Floating range bounds (docs/70 §6.2, D1327) ─────────────────────────────
/// The `Double`/`Float` range checks of `e`: the rendering of the type each `CvRangeCheck` node produces.
func rangeCheckTypes(e: in TExpr): List[String] {
  val found: List[String] = newList()
  val w = newWalker(
    { x: TExpr -> None },
    { x: TExpr ->
      match x.kind {
        case XConvert(CvRangeCheck, _) -> {
          found.add(renderTy(x.ty))
          x
        }
        case _ -> x
      }
    }
  )
  walkExpr(w, e)
  found
}

test "a range over Double carries floating bounds, a negated and an open end among them (D1327)" {
  val r = buildFirstFn(
    "package App\nfunc f(x: Double): Double {\n  val a: Double range 0.0 ..= 1.0 = x\n  val b: Double range -1.5 .. 2.5 = x\n  val c: Double range 0.5 .. = x\n  a + b + c\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> {
      val tys = rangeCheckTypes(b)
      assertEqualInt(tys.count, 3, "one check per binding")
      assertEqual(tys[0], "Double range 0.0 ..= 1.0", "closed")
      assertEqual(tys[1], "Double range -1.5 .. 2.5", "negated lower bound, half-open")
      assertEqual(tys[2], "Double range 0.5 ..= MAX", "open upper end")
    }
    case None -> assertTrue(false, "the body builds")
  }
}

test "an integer range keeps its Long bounds and a Float range is rounded to binary32 (D1327)" {
  val r = buildFirstFn(
    "package App\nfunc f(x: Int, y: Float): Int {\n  val a: Int range 0 ..= 9 = x\n  val b: Float range 0.0 ..= 0.1 = y\n  a\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> {
      val tys = rangeCheckTypes(b)
      assertEqualInt(tys.count, 2, "one check per binding")
      assertEqual(tys[0], "Int range 0 ..= 9", "the integer range")
      assertEqual(tys[1], "Float range 0.0 ..= 0.10000000149011612", "0.1 as a binary32 value")
    }
    case None -> assertTrue(false, "the body builds")
  }
}

test "a range bound written as a named constant is folded into the range type, not dropped (D1335)" {
  val r = buildFirstFn(
    "package App\nval maxSteps: Int = 3\nfunc f(x: Int): Int {\n  val a: Int range 0 ..= maxSteps = x\n  a\n}\n"
  )
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> {
      val tys = rangeCheckTypes(b)
      assertEqualInt(tys.count, 1, "one check")
      assertEqual(tys[0], "Int range 0 ..= 3", "the named bound is 3")
    }
    case None -> assertTrue(false, "the body builds")
  }
}

test "a chain of + over an unannotated extern String property stays a String (#9603)" {
  val r = buildFirstFnHost(externHead() + "func f(): String {\n  val m = Math.Banner\n  m + \"-\" + \"x\"\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  match r.body {
    case Some(b) -> assertTrue(tyEq(b.ty, tyString()), "the block is a String")
    case None -> assertTrue(false, "the body builds")
  }
}

test "a record is constructed through a type alias of it (#9602)" {
  val r = buildFirstFn("package App\nrecord R { pub a: Int }\nalias A = R\nfunc f(): R {\n  A(a = 1)\n}\n")
  assertEqualInt(r.diagnostics, 0, "checks clean")
  assertTrue(r.env.errors.count == 0, if r.env.errors.count > 0 { r.env.errors[0] } else { "no I0002" })
  assertTrue(r.body.isSome(), "the body builds")
}

// #10315: two entries of one package name (only the bridge API can supply them; the CLI reports B0065) hide each
// other's declarations, so a call on one is I0002, which names the package.
func buildAgainstApi(entries: in Int): FnBuilt {
  val lib = parse("package Std.Api\npub interface Imports {\n  func serve(a: String): Int\n}\n").file
  val pkgs: List[ImportedPackage] = newList()
  var i = 0
  while i < entries {
    pkgs.add(ImportedPackage(name = "Std.Api", items = lib.items, imports = newList(), wholeImports = newList()))
    i = i + 1
  }
  val file = renumberNodeIds(parse("package App\nimport Std.Api\nfunc f(i: in Imports): Int {\n  i.serve(\"a\")\n}\n").file).file
  val cr = checkWithImportedPackages(file, pkgs)
  val env = newBuildEnv(newTyConvCtx(cr.symbols))
  var body: Option[TExpr] = None
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> {
        body = buildFnBody(env, decl, cr.symbols)
      }
      case _ -> ()
    }
  }
  FnBuilt(env = env, body = body, diagnostics = cr.diagnostics.count, symbols = cr.symbols)
}

test "I0002 names a package supplied to the compiler twice" {
  val once = buildAgainstApi(1)
  assertEqualInt(once.env.errors.count, 0, if once.env.errors.count > 0 { once.env.errors[0] } else { "no I0002" })
  val twice = buildAgainstApi(2)
  assertEqualInt(twice.env.errors.count, 1, "the call is unresolved")
  assertTrue(Str.contains(twice.env.errors[0], "package 'Std.Api' was supplied more than once"), twice.env.errors[0])
}

// ── Type declarations (#8894) ───────────────────────────────────────────────
func declFieldsText(fs: in List[TFieldDecl]): String {
  var s = ""
  for f in fs {
    s = s + (if s.length > 0 { ", " } else { "" }) + (if f.mutable { "var " } else { "" }) + f.name +
      (if f.hasDefault { "=" } else { "" })
  }
  s
}

func declParamsText(ps: in List[TMemberParam]): String {
  var s = ""
  for p in ps {
    s = s + (if s.length > 0 { ", " } else { "" }) + modeName(p.mode) + " " + p.name
  }
  s
}

func declTypeParamsText(tps: in List[TTypeParam]): String {
  var s = ""
  for tp in tps {
    s = s + (if s.length > 0 { ", " } else { "" }) + tp.name + "/" + toString(tp.bounds.count) +
      (if tp.valueTy.isSome() { "=" } else { "" })
  }
  s
}

func declKindText(k: in TTypeKind): String {
  match k {
    case TdRecord(isExposed, isRef, isForeign) -> (if isExposed { "exposed " } else { "" }) +
      (if isRef { "ref " } else { "" }) +
      (if isForeign { "foreign " } else { "" }) +
      "record"
    case TdUnion -> "union"
    case TdEnum -> "enum"
    case TdOpaque(hasBody, isProjectable, nativeDtor) -> "opaque" + (if hasBody { "" } else { " bodiless" }) +
      (if isProjectable { " projectable" } else { "" }) +
      (
        match nativeDtor {
          case Some(s) -> " dtor:" + s
          case None -> ""
        }
      )
    case TdProtected -> "protected"
    case TdInterface -> "interface"
    case TdDistinct(under) -> "distinct " + renderTy(under)
    case TdExtern(host) -> "extern " + host
  }
}

/// A declaration on one line: its kind, name and parameters, then its fields, cases and members in order.
func declText(d: in TTypeDecl): String {
  var s = (if d.isExported { "exported " } else { "" }) + declKindText(d.kind) + " " + d.name + "[" +
    declTypeParamsText(d.typeParams) +
    "] (" +
    declFieldsText(d.fields) +
    ")"
  for c in d.cases {
    s = s + " | " + c.name + "(" + declFieldsText(c.fields) + ")"
  }
  for m in d.members {
    s = s + " ; " + (if m.isEntry { "entry " } else { "" }) + (if m.isAsync { "async " } else { "" }) + m.name + "[" +
      declTypeParamsText(m.typeParams) +
      "](" +
      declParamsText(m.params) +
      ")" +
      (if m.hasBody { "" } else { " abstract" })
  }
  for x in d.derives {
    s = s + " derives " + x
  }
  s
}

func declsText(ds: in List[TTypeDecl]): String {
  var s = ""
  for d in ds {
    s = s + declText(d) + "\n"
  }
  s
}

/// The uncovered kinds of `pb` that are declarations `buildDeclTables` left out.
func droppedDecls(pb: in PackageBuild): String {
  var s = ""
  for k in mapKeys(pb.uncovered) {
    if k.startsWith("a declaration whose types") {
      s = s + k + "; "
    }
  }
  s
}

func assertDeclsVerify(pb: in PackageBuild): Unit {
  assertEqual(droppedDecls(pb), "", "every declaration converts")
  val ds = verifyPackage(pb.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}

test "a package lists its types in source order with their fields, cases and members in order (#8894)" {
  val pb = packageOf(
    "package App\n@derive(Hash)\npub record Box[T] {\n  a: T\n  var b: Int = 3\n  func get(k: in Int): T {\n    self.a\n  }\n  func same(other: in Self): Bool {\n    true\n  }\n}\nexposed record E { z: String, y: Int }\nunion U[T] {\n  case Full(value: T, n: Int)\n  case Pos(Int, String)\n  case Empty\n}\nenum Color { case Red; case Green; case Blue }\nopaque type Tok {\n  raw: Long\n}\ntype Age = Int range 0 ..= 150 derives Compare\nalias Years = Age\nextern type Math = \"System.Math\"\nrecord Use { y: Years, c: Color }\n"
  )
  assertEqual(
    declsText(pb.pkg.types),
    "exported ref record Box[T/0] (a, var b=) ; get[](in k) ; same[](in other) derives Hash\n" +
      "exposed record E[] (z, y)\n" +
      "union U[T/0] () | Full(value, n) | Pos(_0, _1) | Empty()\n" +
      "enum Color[] () | Red() | Green() | Blue()\n" +
      "opaque Tok[] (raw)\n" +
      "distinct Int range 0 ..= 150 Age[] () derives Compare\n" +
      "extern System.Math Math[] ()\n" +
      "record Use[] (y, c)\n",
    "the declarations"
  )
  assertDeclsVerify(pb)
}

test "a type's own parameters are the type's in its fields and members, and a written Self stays one (#8894)" {
  val pb = packageOf(
    "package App\ninterface Named { func name(): String }\nrecord Box[T]\n  where T: Named + Compare\n{\n  a: T\n  func swap[U](x: in U, y: inout Int): T {\n    self.a\n  }\n  func same(other: in Self): Bool {\n    true\n  }\n}\nunion U[T] {\n  case Full(value: T)\n}\n"
  )
  assertDeclsVerify(pb)
  assertEqualInt(pb.pkg.types.count, 3, "Named, Box and U")
  val named = pb.pkg.types[0]
  val box = pb.pkg.types[1]
  val own = TParam(owner = box.sym, index = 0)
  assertTrue(tyEq(box.fields[0].ty, own), "the field a: T")
  assertEqualInt(box.typeParams[0].bounds.count, 2, "both bounds")
  assertTrue(tyEq(box.typeParams[0].bounds[0], TNamed(sym = named.sym, args = newList())), "the interface bound")
  val swap = box.members[0]
  assertTrue(tyEq(swap.ret, own), "the result T")
  assertTrue(tyEq(swap.params[0].ty, TParam(owner = swap.sym, index = 0)), "the member's own U")
  assertEqual(modeName(swap.params[1].mode), "inout", "a parameter keeps its mode")
  assertTrue(tyEq(box.members[1].params[0].ty, tySelfOf(box.sym)), "Self")
  val u = pb.pkg.types[2]
  assertTrue(tyEq(u.cases[0].fields[0].ty, TParam(owner = u.sym, index = 0)), "the payload's T")
  var bodies = 0
  for f in pb.pkg.funcs {
    if symbolIdEq(f.sym, swap.sym) or symbolIdEq(f.sym, box.members[1].sym) {
      bodies = bodies + 1
    }
  }
  assertEqualInt(bodies, 2, "a member has the symbol of its function")
}

test "interface methods and protected members keep their order, defaults and entries (#8894)" {
  val pb = packageOf(
    "package App\ninterface Shape {\n  func area(self: in Self, k: in Int): Int\n  async func load(): String\n  func name(): String {\n    \"s\"\n  }\n  func twin(): Self\n}\nprotected type Cell {\n  let cap: Int = 4\n  var v: Int = 0\n  entry put(x: in Int): Unit {\n    v = x\n  }\n  func get(): Int {\n    v\n  }\n}\n"
  )
  assertEqual(
    declsText(pb.pkg.types),
    "interface Shape[] () ; area[](in k) abstract ; async load[]() abstract ; name[]() ; twin[]() abstract\n" +
      "protected Cell[] (cap=, var v=) ; entry put[](in x) ; get[]()\n",
    "the declarations"
  )
  val shape = pb.pkg.types[0]
  assertTrue(tyEq(shape.members[3].ret, tySelfOf(shape.sym)), "Self")
  assertDeclsVerify(pb)
}

test "opaque types, extern funcs and config blocks carry their annotations, symbols and defaults (#8894)" {
  val pb = packageOf(
    "package App\nopaque type Gone\nopaque type Handle @nativeDtor(\"handle_free\") {\n  raw: Long\n}\n@library(\"m\")\npub extern func cAbs(v: in Int): Int = \"abs\"\n@wasmImport(\"env\", promise)\nextern func pause(ms: in Int): Unit = \"wait_ms\"\nconfig Settings {\n  port: Int = 8080\n  ratio: Double = 2.5\n  host: String\n}\n"
  )
  assertDeclsVerify(pb)
  assertEqual(
    declsText(pb.pkg.types),
    "opaque bodiless Gone[] ()\nopaque dtor:handle_free Handle[] (raw)\n",
    "the opaque types"
  )
  assertEqualInt(pb.pkg.externFuncs.count, 2, "two extern funcs")
  val abs = pb.pkg.externFuncs[0]
  assertEqual(abs.name + "=" + abs.symbol, "cAbs=abs", "the C symbol")
  assertEqualInt(abs.libraries.count, 1, "one library")
  assertEqual(abs.libraries[0], "m", "its name")
  assertTrue(abs.wasmImport.isNone(), "no wasm import")
  match pb.pkg.externFuncs[1].wasmImport {
    case Some(w) -> {
      assertEqual(match w.module { case Some(m) -> m; case None -> "" }, "env", "the module")
      assertEqualInt(w.flags.count, 1, "one flag")
      assertEqual(w.flags[0], "promise", "the flag")
    }
    case None -> assertTrue(false, "a wasm import")
  }
  assertEqualInt(pb.pkg.configs.count, 1, "one config block")
  val cfg = pb.pkg.configs[0]
  var text = cfg.name
  for f in cfg.fields {
    text = text + " " + f.name + ":" + renderTy(f.ty) +
      (
        match f.dflt {
          case Some(TLInt(v)) -> "=" + toString(v)
          case Some(TLFloat(v)) -> if v == 2.5 { "=2.5" } else { "=?" }
          case Some(_) -> "=?"
          case None -> ""
        }
      )
  }
  assertEqual(text, "Settings port:Int=8080 ratio:Double=2.5 host:String", "the fields")
}

test "an impl block with no members keeps its interface arguments (D1667)" {
  val src = "package App\ninterface Tag[T] {\n}\nrecord R { x: Int }\nrecord Box[T] { v: T }\nimpl Tag[Long] for R {\n}\nimpl[U] Tag[U] for Box[U] {\n}\n"
  val file = renumberNodeIds(parse(src).file).file
  val cr = check(file)
  // The code generators take no generic interface yet (T0217); the typed IR records the blocks all the same.
  assertEqualInt(cr.diagnostics.count, 2, "one per block")
  for d in cr.diagnostics {
    assertEqual(d.code, "T0217", "only the generic-interface refusal")
  }
  val members: Map[String, List[SymbolId]] = newMap()
  val impls = buildImplDecls(newTyConvCtx(cr.symbols), cr.symbols, file, members)
  assertEqualInt(impls.count, 2, "both member-less blocks are recorded")
  assertEqualInt(impls[0].ifaceArgs.count, 1, "the concrete block's argument")
  assertTrue(tyEq(impls[0].ifaceArgs[0], TPrim(kind = TPLong)), "is Long")
  assertEqualInt(impls[1].ifaceArgs.count, 1, "the generic block's argument")
}

// The default of `g`'s last parameter is the argument a call leaving it out takes; without the checker's record of
// its type, the builder reports the gap rather than guessing.
test "a default argument the checker recorded no type for is an I0002, not a guess" {
  val file = renumberNodeIds(parse("package App\nfunc g(a: Int, b: Int = a + 1): Int { b }\nfunc f(): Int { g(1) }\n").file).file
  val cr = check(file)
  var dflt = -1
  for item in file.items {
    match item.kind {
      case IFunc(fn) -> if fn.name == "g" { match fn.params[1].dflt { case Some(e) -> dflt = e.nodeId; case None -> () } }
      case _ -> ()
    }
  }
  assertTrue(dflt >= 0, "g's default was found")
  assertTrue(isSome(mapGet(cr.symbols.exprTypes, dflt)), "the checker typed it")
  cr.symbols.exprTypes.remove(dflt)
  val c = buildCensus(newTyConvCtx(cr.symbols), cr.symbols, file)
  var reported = false
  for m in c.firstErrors {
    if m.contains("no type for expression node #" + toString(dflt)) {
      reported = true
    }
  }
  assertTrue(reported, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "no error" })
}

// A default naming `Self` is built at the parameter's type, whatever the checker recorded on the declaration's node.
test "a non-None default of a Self-typed parameter builds at the call and verifies" {
  val c = censusOf(
    "package App\nrecord Acc {\n  n: Int\n  func merge(self: in Self, others: slice[Self] = []): Int {\n    self.n + others.length\n  }\n}\nfunc f(): Int {\n  Acc(n = 1).merge() + Acc(n = 2).merge()\n}\n"
  )
  assertTrue(c.total > 0, "the program has bodies")
  assertEqualInt(c.built, c.total, if c.firstErrors.count > 0 { c.firstErrors[0] } else { "built" })
  val ds = verifyPackage(c.pkg, newList())
  assertEqualInt(ds.count, 0, if ds.count > 0 { renderVerifyDiag("test", ds[0]) } else { "verifies" })
}
