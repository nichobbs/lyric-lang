//! mono_self_test.l — exercises the self-hosted Lyric.Mono library.
//! Run in CI via native `lyric test` (no F# runner shim).
//!
//! Covers (docs/41 §9 Band 5 / #858):
//!   • Same-package specialisation via call-site inference (the
//!     existing baseline behaviour).
//!   • Value-generic specialisation via direct ETypeApp AST
//!     construction.  Lyric's surface syntax parses `f[T]` as an
//!     index expression rather than as a type-app, so value-generic
//!     call sites are exercised by building the AST node directly.
//!     The same code path activates once an explicit type-app surface
//!     ships (or once another middle-end pass synthesises ETypeApp).
//!   • Constraint validation: well-known marker constraints accept
//!     primitive substitutions silently; the diagnostic list stays
//!     empty.
//!   • Cross-package surface: `monoFileWithImports` specialises an
//!     imported generic decl into the user's compilation unit.
//!   • Worklist termination + nested generic call sites.
//!
//! Plus #349 inference improvements:
//!   • Nested generic-call return inference (outer call's type arg
//!     comes from inner call's return).
//!   • Record field projection inference (recv.field).
//!   • Non-generic same-package return chaining.
//!   • Multi-param inference mixing nested calls and literals.
@test_module
package Lyric.MonoSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.AliasRewriter
import Lyric.ContractElaborator
import Lyric.Mono
import Lyric.TypeChecker
import Lyric.Pipeline
import Lyric.TypeAliasResolve as TAR
import Lyric.BareFuncRef as BFR

// ─────────────────────────────────────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────────────────────────────────────
func runMono(src: in String): MonoResult {
  val pr = parse(src)
  monoFile(pr.file)
}

func hasFunc(file: in SourceFile, name: in String): Bool {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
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

func findFunc(file: in SourceFile, name: in String): Option[FunctionDecl] {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        if decl.name == name {
          return Some(value = decl)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  None
}

// Pull the trailing (implicit-return or explicit `return`) expression out of
// a func's body — mirrors `Lyric.Mono.lambdaBodyResultTE`'s statement-kind
// match.  Used to inspect what a call site's callee looks like AFTER mono,
// so a test can assert a call was left completely UNREWRITTEN (still names
// the original bare function, not a `__`-suffixed specialisation).
func lastStmtExprInFunc(file: in SourceFile, name: in String): Option[Expr] {
  match findFunc(file, name) {
    case None -> None
    case Some(decl) -> match decl.body {
      case None -> None
      case Some(fb) -> match fb {
        case FBExpr(e) -> Some(value = e)
        case FBBlock(blk) -> {
          if blk.statements.count == 0 {
            None
          } else {
            match blk.statements[blk.statements.count - 1].kind {
              case SExpr(e) -> Some(value = e)
              case SReturn(vOpt) -> vOpt
              case _ -> None
            }
          }
        }
      }
    }
  }
}

// The bare (single-segment) callee name of `e`, when `e` is a plain
// `ECall(EPath([name]), args)` — `None` for anything else (a specialised
// call site's callee is still a single-segment `EPath`, just under the
// mangled `__`-suffixed name, so this only needs the single-segment case).
func callFnBareName(e: in Expr): Option[String] {
  match e.kind {
    case ECall(fn, _) -> match fn.kind {
      case EPath(p) -> {
        if p.segments.count == 1 {
          Some(value = p.segments[0])
        } else {
          None
        }
      }
      case _ -> None
    }
    case _ -> None
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Synthetic-AST helpers
// ─────────────────────────────────────────────────────────────────────────────
//
// Lyric's surface syntax parses `f[T](args)` as `EIndex` followed by `ECall`,
// not as `ETypeApp`.  To exercise the value-generic + explicit-type-app
// codepath in `Lyric.Mono`, we splice a synthetic ETypeApp call into a
// parsed source's caller body.  The helpers below rebuild a SourceFile by
// substituting one function's body with a synthetic ECall(ETypeApp(...),
// []) expression.
func syntheticSpan(): Span {
  Span(startPos = Position(offset = 0, line = 1, column = 1), endPos = Position(offset = 0, line = 1, column = 1))
}

func pathExpr(name: in String): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  Expr(kind = EPath(path = ModulePath(segments = segs, span = syntheticSpan())), span = syntheticSpan())
}

func litIntExpr(value: in Long): Expr {
  Expr(kind = ELiteral(lit = LInt(value = value, suffix = NoIntSuffix, raw = "")), span = syntheticSpan())
}

func litStringExpr(text: in String): Expr {
  Expr(kind = ELiteral(lit = LString(text = text)), span = syntheticSpan())
}

func litFloatExpr(raw: in String): Expr {
  Expr(kind = ELiteral(lit = LFloat(value = 0.0, suffix = NoFloatSuffix, raw = raw)), span = syntheticSpan())
}

// Count the items in `file` whose function name starts with `prefix`.  Used to
// assert that two distinct value-generic args produced two distinct
// specialisations rather than colliding onto one (the #5502 regression).
func countFuncsWithPrefix(file: in SourceFile, prefix: in String): Int {
  var n = 0
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> if decl.name.startsWith(prefix) { n = n + 1 }
      case _ -> ()
    }
    i = i + 1
  }
  n
}

func typeRefExpr(name: in String): TypeExpr {
  val segs: List[String] = newList()
  segs.add(name)
  TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = syntheticSpan())), span = syntheticSpan())
}

// Build a synthetic `ECall(ETypeApp(EPath(fname), targs), args)` Expr.
func synthTypeAppCall(fname: in String, targs: in List[TypeArg], args: in List[CallArg]): Expr {
  val fn = pathExpr(fname)
  val typeApp = Expr(kind = ETypeApp(fn = fn, args = targs), span = syntheticSpan())
  Expr(kind = ECall(fn = typeApp, args = args), span = syntheticSpan())
}

// Replace the body of the function named `callerName` in `file` with an
// expression body containing `bodyExpr`.  All other items pass through
// unchanged.  Used to splice a synthetic ETypeApp call into a parsed
// source for value-generic testing.
func replaceCallerBody(file: in SourceFile, callerName: in String, bodyExpr: in Expr): SourceFile {
  val newItems: List[Item] = newList()
  var i = 0
  while i < file.items.count {
    val item = file.items[i]
    match item.kind {
      case IFunc(decl) -> {
        if decl.name == callerName {
          val newDecl = FunctionDecl(
            docComments = decl.docComments,
            annotations = decl.annotations,
            visibility = decl.visibility,
            isAsync = decl.isAsync,
            name = decl.name,
            generics = decl.generics,
            params = decl.params,
            ret = decl.ret,
            whereClause = decl.whereClause,
            contracts = decl.contracts,
            body = Some(value = FBExpr(expr = bodyExpr)),
            span = decl.span
          )
          newItems.add(
            Item(
              docComments = item.docComments,
              annotations = item.annotations,
              visibility = item.visibility,
              kind = IFunc(decl = newDecl),
              span = item.span
            )
          )
        } else {
          newItems.add(item)
        }
      }
      case _ -> newItems.add(item)
    }
    i = i + 1
  }
  SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = file.imports,
    items = newItems,
    span = file.span
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────────────────────
// Type-generic inference via param annotation — the existing baseline.
test "type generic inferred" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func caller(): Int { id(7) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "id__Int"), "id__Int specialisation emitted")
  assertTrue(not hasFunc(res.file, "id"), "generic id removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// Explicit ETypeApp from a synthetic AST — exercises the
// non-inference path through `rewriteExpr`.
test "type generic explicit type app" {
  val src = "package P\n" + "func empty[T](): Int { 0 }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  val targs: List[TypeArg] = newList()
  targs.add(TAType(ty = typeRefExpr("String")))
  val synthCall = synthTypeAppCall("empty", targs, newList())
  val patched = replaceCallerBody(pr.file, "caller", synthCall)

  val res = monoFile(patched)
  assertTrue(hasFunc(res.file, "empty__String"), "empty__String specialisation emitted via explicit ETypeApp")
}

// Value-generic specialisation via synthetic AST: ETypeApp carrying
// a single TAValue(LInt(3)) argument.
test "value generic explicit" {
  val src = "package P\n" + "func ones[N: Nat](): Int { 0 }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  val targs: List[TypeArg] = newList()
  targs.add(TAValue(expr = litIntExpr(3i64)))
  val synthCall = synthTypeAppCall("ones", targs, newList())
  val patched = replaceCallerBody(pr.file, "caller", synthCall)

  val res = monoFile(patched)
  assertTrue(hasFunc(res.file, "ones__V3"), "ones__V3 specialisation emitted for value-generic (key 'V' prefix)")
  assertTrue(not hasFunc(res.file, "ones"), "generic ones removed from output")
}

// Two distinct value args produce two distinct specialisations.
test "value generic distinct specs" {
  val src = "package P\n" + "func ones[N: Nat](): Int { 0 }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  // Build a synthetic block containing two ETypeApp calls: ones[3] and ones[5].
  val targs3: List[TypeArg] = newList()
  targs3.add(TAValue(expr = litIntExpr(3i64)))
  val targs5: List[TypeArg] = newList()
  targs5.add(TAValue(expr = litIntExpr(5i64)))
  val call3 = synthTypeAppCall("ones", targs3, newList())
  val call5 = synthTypeAppCall("ones", targs5, newList())

  // Splice each into a separate `caller` body and run mono twice; the
  // simpler approach is to fold both into one binop.
  val sum = Expr(kind = EBinop(op = BAdd, lhs = call3, rhs = call5), span = syntheticSpan())
  val patched = replaceCallerBody(pr.file, "caller", sum)

  val res = monoFile(patched)
  assertTrue(hasFunc(res.file, "ones__V3"), "ones__V3 emitted")
  assertTrue(hasFunc(res.file, "ones__V5"), "ones__V5 emitted")
}

// #5502 regression: two DISTINCT, equal-length String value-args must produce
// two distinct specialisations.  The pre-fix key `"s" + length` collided any
// two equal-length strings, so the second value reused the first's spec via
// `seenSpecs` — baking the wrong string constant into the emitted IL.
test "value generic distinct string specs (no key collision)" {
  val src = "package P\n" + "func tag[S: Str](): Int { 0 }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  // "ab" and "cd" are both length 2 — the exact collision the old key hit.
  val targsAb: List[TypeArg] = newList()
  targsAb.add(TAValue(expr = litStringExpr("ab")))
  val targsCd: List[TypeArg] = newList()
  targsCd.add(TAValue(expr = litStringExpr("cd")))
  val callAb = synthTypeAppCall("tag", targsAb, newList())
  val callCd = synthTypeAppCall("tag", targsCd, newList())
  val sum = Expr(kind = EBinop(op = BAdd, lhs = callAb, rhs = callCd), span = syntheticSpan())
  val patched = replaceCallerBody(pr.file, "caller", sum)

  val res = monoFile(patched)
  assertEqualInt(
    countFuncsWithPrefix(res.file, "tag__"),
    2,
    "two equal-length string args must yield two distinct specialisations, not one collided spec"
  )
  assertTrue(not hasFunc(res.file, "tag"), "generic tag removed from output")
}

// #5502 regression: two DISTINCT Float value-args must produce two distinct
// specialisations.  The pre-fix key was the constant `"f"` for every float
// literal, so all float-valued generics collided onto one spec.
test "value generic distinct float specs (no key collision)" {
  val src = "package P\n" + "func scale[F: Real](): Int { 0 }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  val targs15: List[TypeArg] = newList()
  targs15.add(TAValue(expr = litFloatExpr("1.5")))
  val targs25: List[TypeArg] = newList()
  targs25.add(TAValue(expr = litFloatExpr("2.5")))
  val call15 = synthTypeAppCall("scale", targs15, newList())
  val call25 = synthTypeAppCall("scale", targs25, newList())
  val sum = Expr(kind = EBinop(op = BAdd, lhs = call15, rhs = call25), span = syntheticSpan())
  val patched = replaceCallerBody(pr.file, "caller", sum)

  val res = monoFile(patched)
  assertEqualInt(
    countFuncsWithPrefix(res.file, "scale__"),
    2,
    "two distinct float args must yield two distinct specialisations, not one collided spec"
  )
  assertTrue(not hasFunc(res.file, "scale"), "generic scale removed from output")
}

// The substituted body of a value-generic specialisation no longer
// references the value-param name as an `EPath` leaf.
test "value generic body substituted" {
  val src = "package P\n" + "func ones[N: Nat](): Int { N }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  val targs: List[TypeArg] = newList()
  targs.add(TAValue(expr = litIntExpr(7i64)))
  val synthCall = synthTypeAppCall("ones", targs, newList())
  val patched = replaceCallerBody(pr.file, "caller", synthCall)

  val res = monoFile(patched)
  match findFunc(res.file, "ones__V7") {
    case None -> panic("ones__V7 missing")
    case Some(decl) -> {
      assertTrue(not bodyReferencesPath(decl.body, "N"), "ones__V7 body no longer references N (substitution fired)")
    }
  }
}

// True iff `body` contains any `EPath([name])` shape — used to confirm
// that value-generic substitution rewrote every leaf occurrence of the
// value parameter.
func bodyReferencesPath(body: in Option[FunctionBody], name: in String): Bool {
  match body {
    case None -> false
    case Some(fb) -> {
      match fb {
        case FBExpr(e) -> exprReferencesPath(e, name)
        case FBBlock(b) -> blockReferencesPath(b, name)
      }
    }
  }
}

func exprReferencesPath(e: in Expr, name: in String): Bool {
  match e.kind {
    case EPath(p) -> p.segments.count == 1 and p.segments[0] == name
    case EParen(inner) -> exprReferencesPath(inner, name)
    case EBinop(_, lhs, rhs) -> exprReferencesPath(lhs, name) or exprReferencesPath(rhs, name)
    case EBlock(b) -> blockReferencesPath(b, name)
    case _ -> false
  }
}

func blockReferencesPath(b: in Block, name: in String): Bool {
  var i = 0
  while i < b.statements.count {
    val st = b.statements[i]
    match st.kind {
      case SExpr(e) -> {
        if exprReferencesPath(e, name) {
          return true
        }
      }
      case SReturn(opt) -> {
        match opt {
          case Some(e) -> {
            if exprReferencesPath(e, name) {
              return true
            }
          }
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

// Mixed type + value generics: `func f[T, N: Nat](x: T): T` produces a
// mangled spec name combining both T and N substitutions.
test "mixed type and value generics" {
  val src = "package P\n" + "func repN[T, N: Nat](x: in T): T { x }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)

  val targs: List[TypeArg] = newList()
  targs.add(TAType(ty = typeRefExpr("Int")))
  targs.add(TAValue(expr = litIntExpr(4i64)))
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = litIntExpr(9i64)))
  val synthCall = synthTypeAppCall("repN", targs, args)
  val patched = replaceCallerBody(pr.file, "caller", synthCall)

  val res = monoFile(patched)
  assertTrue(hasFunc(res.file, "repN__Int__V4"), "repN__Int__V4 mangled name combines type + value args")
}

// Constraint validation: where clause with marker constraint and a
// primitive concrete type produces no diagnostic.
test "constraint primitive accepted" {
  val src = "package P\n" + "func eqCheck[T](a: in T, b: in T): Bool where T: Equals { true }\n" +
    "func caller(): Bool { eqCheck(1, 2) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "eqCheck__Int"), "eqCheck__Int specialisation emitted")
  assertEqualInt(res.diagnostics.count, 0, "primitive Int satisfies Equals marker — no diagnostics")
}

// Worklist termination + nested generic call site.
test "nested generic call chain" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func twice[T](x: in T): T { id(x) }\n" +
    "func caller(): Int { twice(42) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "twice__Int"), "twice__Int emitted")
  assertTrue(hasFunc(res.file, "id__Int"), "nested id call inside twice__Int specialises to id__Int")
}

// Cross-package surface: `monoFileWithImports` with an imported generic
// FunctionDecl specialises it in the caller's file just like a
// same-package generic.
test "cross package imported generic" {
  val callerSrc = "package Caller\n" + "func caller(): Int { idImported(11) }\n"
  val importedSrc = "package Lib\n" + "pub func idImported[T](x: in T): T { x }\n"

  val callerPr = parse(callerSrc)
  val importedPr = parse(importedSrc)

  // Pull every generic IFunc decl out of the imported file.
  val importedGen: List[FunctionDecl] = newList()
  var i = 0
  while i < importedPr.file.items.count {
    match importedPr.file.items[i].kind {
      case IFunc(decl) -> {
        match decl.generics {
          case Some(_) -> importedGen.add(decl)
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }

  val res = monoFileWithImports(callerPr.file, importedGen)
  assertTrue(
    hasFunc(res.file, "idImported__Int"),
    "cross-package idImported__Int specialisation appended to caller file"
  )
}

// Collect the generic IFunc decls of a parsed file plus the inference-only
// union-case constructor synths for its unions — the same feed the MSIL
// bridge composes via `collectStdlibGenericFuncs` + `collectStdlibUnionCtorDecls`.
func genericsAndUnionCtors(file: in SourceFile): List[FunctionDecl] {
  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        match decl.generics {
          case Some(_) -> feed.add(decl)
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  val ctors = unionCtorInferenceDecls(file.items)
  var ci = 0
  while ci < ctors.count {
    feed.add(ctors[ci])
    ci = ci + 1
  }
  feed
}

// #5604: a generic call whose only type-argument source is a UNION-CASE
// CONSTRUCTOR argument (`isSome(Some(value = 1))`) must specialise.  The
// inference-only ctor synths (`unionCtorInferenceDecls`) type the argument
// as `OptLike[Int]`, binding T — without them the call silently stayed
// generic and codegen dropped it (returning its own argument).
test "union-case ctor argument binds imported generic's type param (#5604)" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isLike(SomeLike(v = 5)) }\n"
  val libSrc = "package Lib\n" + "pub union OptLike[T] { case SomeLike(v: T)\n case NoneLike }\n" +
    "pub func isLike[T](o: in OptLike[T]): Bool { match o { case SomeLike(x) -> true\n case _ -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(hasFunc(res.file, "isLike__Int"), "isLike specialises to isLike__Int from the SomeLike(v = 5) argument")
  assertFalse(hasFunc(res.file, "SomeLike__Int"), "the inference-only ctor synth is never itself specialised")
}

// Same-file unions get the same treatment without any imported feed: the
// monomorphizer synthesises the ctor decls from the file's own IUnion items.
test "union-case ctor argument binds same-file generic's type param (#5604)" {
  val src = "package P\n" + "union BoxLike[T] { case Full(v: T)\n case Empty }\n" +
    "func pick[T](b: in BoxLike[T]): Bool { match b { case Full(x) -> true\n case _ -> false } }\n" +
    "func caller(): Bool { pick(Full(v = 3)) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "pick__Int"), "pick specialises to pick__Int from the Full(v = 3) argument")
}

// #5604: a lambda argument's ANNOTATED parameter types (and, when the body
// ends in an inferable trailing expression, its result type) bind type
// params.  `forEach([], { x: Int -> () })` / `mapOption(None, { x: Int ->
// x * 2 })` were the stdlib shapes that silently stayed generic.
test "lambda argument binds imported generic's type params (#5604)" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { mapLike(1, { y: Int -> y > 0 }) }\n"
  val libSrc = "package Lib\n" + "pub func mapLike[T, U](x: in T, f: (T) -> U): U { f(x) }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(
    hasFunc(res.file, "mapLike__Int__Bool"),
    "mapLike binds T from the lambda's annotated param and U from its body"
  )
}

// #5841: `Type.tryFrom(x)` / `Type.from(x)` are compiler-synthesised static
// factories on a distinct/range-subtype (#1501) — `recv` is a bare type NAME
// that never resolves to a value, so before this fix `inferCallReturnTE`
// could not see through the call at all.  A generic caller inferring its
// type argument from the result (`isOkLike(Age.tryFrom(25))`) then fell back
// to defaulting BOTH `T` and `E` to `Object`, producing a specialisation
// (`Object`/`Object`) that does not match the real `Result[Age, String]`
// instantiation the codegen backend actually constructs — a runtime
// mismatch at the union-match site (#5841).
test "distinct-type tryFrom feeds imported generic specialisation with the real payload type (#5841)" {
  val callerSrc = "package Caller\n" + "type Age = Int range 0 ..= 150\n" +
    "func caller(): Bool { isOkLike(Age.tryFrom(25)) }\n"
  val libSrc = "package Lib\n" +
    "pub func isOkLike[T, E](r: in Result[T, E]): Bool { match r { case Ok(_) -> true\n case Err(_) -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(
    hasFunc(res.file, "isOkLike__Age__String"),
    "Age.tryFrom(...) infers Result[Age, String] — not the Object/Object default"
  )
  assertFalse(hasFunc(res.file, "isOkLike__Object__Object"), "must not fall back to the Object/Object default")
}

test "distinct-type from feeds imported generic specialisation with the real payload type (#5841)" {
  val callerSrc = "package Caller\n" + "type Age = Int range 0 ..= 150\n" +
    "func caller(): Bool { isLike(Age.from(5)) }\n"
  val libSrc = "package Lib\n" + "pub func isLike[T](x: in T): Bool { true }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(hasFunc(res.file, "isLike__Age"), "Age.from(...) infers Age, not the Object default")
}

// #5843: two DIFFERENT cross-package functions can share a bare name (the
// bridges collect every stdlib package's non-generic `pub func`s into one
// flat inference pool regardless of what the compiled file imports, e.g.
// `Std.String.toUpper(String): String` vs `Std.Char.toUpper(Char): Char`).
// A first fix (#5843) evicted the ambiguous name from inference entirely so
// a generic caller could never guess the WRONG overload's return type and
// mis-specialise into an instantiation the runtime value never has — but
// that pushed EVERY ambiguous call onto the Object-fallback specialisation,
// which doesn't just leave the call un-specialised, it CRASHES at runtime
// against a real generic instantiation (the erased `Object`/`Object` arms
// can never match).  This supersedes that eviction with call-site overload
// resolution (#5961/#5962 preserved): when the call site's argument types
// are known, they resolve the ambiguity instead of evicting it — here the
// lambda's ANNOTATED `s: String` param uniquely matches `LibA.dup(String):
// String` (not `LibB.dup(Char): Char`), so `U` correctly specialises to
// `String`, not the erased `Object` default.
test "ambiguous cross-package function name resolves via call-site argument-type matching (#5843, supersedes eviction)" {
  val callerSrc = "package Caller\n" + "func caller(): String { mapLike2(\"hi\", { s: String -> dup(s) }) }\n"
  val libSrc = "package Lib\n" + "pub func mapLike2[T, U](x: in T, f: (T) -> U): U { f(x) }\n"
  val libASrc = "package LibA\n" + "pub func dup(s: in String): String { s + s }\n"
  val libBSrc = "package LibB\n" + "pub func dup(c: in Char): Char { c }\n"

  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val libAPr = parse(libASrc)
  val libBPr = parse(libBSrc)

  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < libPr.file.items.count {
    match libPr.file.items[i].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    i = i + 1
  }
  var ja = 0
  while ja < libAPr.file.items.count {
    match libAPr.file.items[ja].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    ja = ja + 1
  }
  var jb = 0
  while jb < libBPr.file.items.count {
    match libBPr.file.items[jb].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    jb = jb + 1
  }

  val res = monoFileWithImports(callerPr.file, feed)
  assertTrue(
    hasFunc(res.file, "mapLike2__String__String"),
    "the lambda's annotated 'String' param uniquely matches LibA.dup; U resolves to String, not the Object default"
  )
  assertFalse(
    hasFunc(res.file, "mapLike2__String__Object"),
    "a resolvable call site must not degrade to the Object fallback"
  )
  assertFalse(hasFunc(res.file, "mapLike2__String__Char"), "must never guess the wrong overload's return type")
}

// Counterpart of the above: when the call site's argument type is NOT
// knowable (an unannotated lambda param with no other type source), overload
// resolution has nothing to match against and correctly gives up — the
// generic still safely defaults to Object instead of guessing, exactly the
// #5843 degradation the eviction fix relied on.
//
// The lambda body calls `dup(w)` on a name that is never bound anywhere
// (not a lambda param, not a local) rather than reusing the lambda's own
// `T`-typed param: #5604 seeds an UNANNOTATED lambda param from the
// declared parameter type once the caller's substitution already makes it
// concrete, so `{ z -> dup(z) }` would actually still resolve `z: String`
// via `T` (already pinned by the `"hi"` argument) — a genuinely
// unresolvable argument needs a type source `T`'s pinning cannot reach.
test "ambiguous cross-package function name with an unresolvable call site still defaults to Object (#5843)" {
  val callerSrc = "package Caller\n" + "func caller(): Object { mapLike2(\"hi\", { z -> dup(w) }) }\n"
  val libSrc = "package Lib\n" + "pub func mapLike2[T, U](x: in T, f: (T) -> U): U { f(x) }\n"
  val libASrc = "package LibA\n" + "pub func dup(s: in String): String { s + s }\n"
  val libBSrc = "package LibB\n" + "pub func dup(c: in Char): Char { c }\n"

  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val libAPr = parse(libASrc)
  val libBPr = parse(libBSrc)

  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < libPr.file.items.count {
    match libPr.file.items[i].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    i = i + 1
  }
  var ja = 0
  while ja < libAPr.file.items.count {
    match libAPr.file.items[ja].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    ja = ja + 1
  }
  var jb = 0
  while jb < libBPr.file.items.count {
    match libBPr.file.items[jb].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    jb = jb + 1
  }

  val res = monoFileWithImports(callerPr.file, feed)
  assertTrue(
    hasFunc(res.file, "mapLike2__String__Object"),
    "an untyped lambda param gives overload resolution nothing to match; U safely defaults to Object instead of guessing"
  )
  assertFalse(hasFunc(res.file, "mapLike2__String__Char"), "must never guess the wrong overload's return type")
  assertFalse(hasFunc(res.file, "mapLike2__String__String"), "must never guess either overload's return type")
}

// Two imported packages declare `get` with the same parameters, so argument
// types cannot tell them apart; the caller imports only one of them.  The type
// checker resolves the call through the imports (docs/01 §9.2), and Mono must
// pick the same declaration instead of defaulting `idOf`'s `T` to `Object`
// (`Std.Yaml.getField` vs `Std.JsonValue.getField` in the stdlib bundle).
func tiedGetFeed(): List[FunctionDecl] {
  val feed: List[FunctionDecl] = newList()
  val libPr = parse("package Lib\n" + "pub func idOf[T](x: in T): T { x }\n")
  val libAPr = parse("package LibA\n" + "pub func get(k: in String): Int { 1 }\n")
  val libBPr = parse("package LibB\n" + "pub func get(k: in String): Char { 'c' }\n")
  for item in libPr.file.items {
    match item.kind {
      case IFunc(decl) -> feed.add(withOriginPkgMono(decl, "Lib"))
      case _ -> ()
    }
  }
  for item in libAPr.file.items {
    match item.kind {
      case IFunc(decl) -> feed.add(withOriginPkgMono(decl, "LibA"))
      case _ -> ()
    }
  }
  for item in libBPr.file.items {
    match item.kind {
      case IFunc(decl) -> feed.add(withOriginPkgMono(decl, "LibB"))
      case _ -> ()
    }
  }
  feed
}

test "a tie between same-named imports resolves to the package the caller imports" {
  val callerPr = parse(
    "package Caller\n" + "import Lib\n" + "import LibB\n" +
      "func caller(): Unit { val r = idOf(get(\"k\")) }\n"
  )
  val res = monoFileWithImports(callerPr.file, tiedGetFeed())
  assertTrue(hasFunc(res.file, "idOf__Char"), "the imported LibB.get fixes T = Char")
  assertFalse(hasFunc(res.file, "idOf__Int"), "the unimported LibA.get is never chosen")
}

test "a tie between same-named imports neither of which the caller imports is not guessed" {
  val callerPr = parse("package Caller\n" + "import Lib\n" + "func caller(): Unit { val r = idOf(get(\"k\")) }\n")
  val res = monoFileWithImports(callerPr.file, tiedGetFeed())
  assertFalse(hasFunc(res.file, "idOf__Char"), "no guess for LibB")
  assertFalse(hasFunc(res.file, "idOf__Int"), "no guess for LibA")
}

// The same tie inside a generic body specialised from another package: `Mid`'s
// `viaGet` was type-checked in `Mid`'s scope, so its `get` is the one `Mid`
// imports, whatever the root file imports (`Ui.Forms.formFieldAt` calling
// `Ui.Widgets.field` beside a dependency's same-named `field`).
func midFeed(midImports: in List[String]): List[FunctionDecl] {
  val feed = tiedGetFeed()
  val midPr = parse("package Mid\n" + "pub func viaGet[T](x: in T): T { val r = idOf(get(\"k\")); x }\n")
  for item in midPr.file.items {
    match item.kind {
      case IFunc(decl) -> feed.add(withOriginImportsMono(withOriginPkgMono(decl, "Mid"), midImports))
      case _ -> ()
    }
  }
  feed
}

func strList2(a: in String, b: in String): List[String] {
  val xs: List[String] = newList()
  xs.add(a)
  xs.add(b)
  xs
}

test "a tie in a specialised body resolves to the package its declaring package imports selectively" {
  val callerPr = parse(
    "package Caller\n" + "import Mid\n" + "import LibA\n" + "func caller(): Unit { val n = viaGet(1) }\n"
  )
  val res = monoFileWithImports(callerPr.file, midFeed(strList2("Lib", "LibB::get")))
  assertTrue(hasFunc(res.file, "viaGet__Int"), "the generic is specialised")
  assertTrue(hasFunc(res.file, "idOf__Char"), "Mid imports LibB.get, so T = Char")
  assertFalse(hasFunc(res.file, "idOf__Int"), "the root file's LibA import does not reach Mid's body")
}

test "a tie in a specialised body resolves to the package its declaring package imports whole" {
  val callerPr = parse("package Caller\n" + "import Mid\n" + "func caller(): Unit { val n = viaGet(1) }\n")
  val res = monoFileWithImports(callerPr.file, midFeed(strList2("Lib", "LibA")))
  assertTrue(hasFunc(res.file, "idOf__Int"), "Mid imports LibA whole, so T = Int")
  assertFalse(hasFunc(res.file, "idOf__Char"), "LibB is not imported by Mid")
}

test "a tie in a specialised body whose package imports neither candidate is not guessed" {
  val callerPr = parse(
    "package Caller\n" + "import Mid\n" + "import LibB\n" + "func caller(): Unit { val n = viaGet(1) }\n"
  )
  val noImports: List[String] = newList()
  val res = monoFileWithImports(callerPr.file, midFeed(noImports))
  assertFalse(hasFunc(res.file, "idOf__Char"), "no guess for LibB, though the root file imports it")
  assertFalse(hasFunc(res.file, "idOf__Int"), "no guess for LibA")
}

// The import keys `pipeAddGenericFuncs` records: whole imports and selected
// names, never an aliased import, an aliased item or an `import extern`.
test "pipeOriginImportsOf keeps the imports that expose bare names" {
  val pr = parse(
    "package P\n" + "import Std.Core\n" + "import Std.String as Str\n" + "import LibA.{get, put as store}\n" +
      "import LibB.{find}\n" +
      "import extern System.Net.Http.{ HttpClient }\n" +
      "func f(): Unit { }\n"
  )
  val keys = pipeOriginImportsOf(pr.file.imports)
  assertEqualInt(keys.count, 3, "Std.Core, LibA::get and LibB::find only")
  assertTrue(keys.contains("Std.Core"), "a whole import is kept")
  assertTrue(keys.contains("LibA::get"), "a selected name in a group is kept")
  assertTrue(keys.contains("LibB::find"), "a single selected name is kept")
  assertFalse(keys.contains("Std.String"), "an aliased import exposes no bare name")
  assertFalse(keys.contains("LibA::put"), "an aliased item exposes no bare name under its own")
}

// Regression pin for the real-world shape that motivated superseding blunt
// eviction with call-site overload resolution: `lyric-storage`'s
// `isOk(delete(bucket, key))` crashed at runtime because `delete` was
// ambiguous across `Std.Directory.delete(String): Result[Unit, IOError]`
// (arity 1), `Storage.delete(bucket, key): Result[Unit, StorageError]`
// (arity 2), and `Cache.delete(store, key): Unit` (arity 2) — eviction
// discarded the name entirely, so `isOk` degraded to the Object-defaulted
// `isOk__Object__Object`, which then panicked (`match not exhaustive`)
// against the real `Result[Unit, StorageError]` instance at runtime.  Here,
// an arity-1 and an arity-2 overload share the bare name `del`; a
// 2-argument call site can only mean the arity-2 overload, so ARITY ALONE
// must resolve it (before any argument-type matching is even attempted) —
// assert the resulting specialisation carries that overload's return type
// (`Result[Unit, String]`), not the Object-defaulted fallback.
test "arity alone disambiguates an ambiguous name at a 2-argument call site (storage delete shape)" {
  val callerSrc = "package Caller\n" + "record SomeRecord { tag: Int }\n" +
    "func mkRec(): SomeRecord { SomeRecord(tag = 1) }\n" +
    "func caller(): Bool { isOkLike(del(mkRec(), \"k\")) }\n"
  val libSrc = "package Lib\n" + "pub func isOkLike[T, E](r: in Result[T, E]): Bool { true }\n"
  val libASrc = "package LibA\n" + "pub func del(s: in String): Result[Unit, String] { del(s) }\n"
  val libBSrc = "package LibB\n" + "pub func del(b: in SomeRecord, k: in String): Result[Unit, String] { del(b, k) }\n"

  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val libAPr = parse(libASrc)
  val libBPr = parse(libBSrc)

  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < libPr.file.items.count {
    match libPr.file.items[i].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    i = i + 1
  }
  var ja = 0
  while ja < libAPr.file.items.count {
    match libAPr.file.items[ja].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    ja = ja + 1
  }
  var jb = 0
  while jb < libBPr.file.items.count {
    match libBPr.file.items[jb].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    jb = jb + 1
  }

  val res = monoFileWithImports(callerPr.file, feed)
  assertTrue(
    hasFunc(res.file, "isOkLike__Unit__String"),
    "a 2-argument call site can only match the arity-2 'del' overload; isOkLike specialises over Result[Unit, String]"
  )
  assertFalse(
    hasFunc(res.file, "isOkLike__Object__Object"),
    "must not degrade to the Object fallback when arity alone resolves the ambiguity"
  )
}

// Regression pin for the `lyric-validation`/`Std.Iter` shape found in a
// round-6 follow-up review: `Validation.all(errors: in slice[slice[...]]):
// slice[...]` (arity 1, NON-generic) and `Std.Iter.all[T](xs: in slice[T],
// pred: (T) -> Bool): Bool` (arity 2, GENERIC) share the bare name `all`.
// The INFERENCE-side ambiguity fix above (`resolveAmbiguousOverload`) does
// not, by itself, protect the separate Phase-2 REWRITE path: `genDecls` is a
// first-wins slot exactly like `funcDecls`, so if the GENERIC candidate
// happens to be collected first, it occupies `genDecls["all"]` — and
// `rewriteExpr`'s bare-`EPath` generic-call arm only rejected call sites with
// MORE arguments than the generic's param count (the #3627/#3677 guard),
// never FEWER, so the arity-1 `all(errors)` call slipped through, got
// "specialised" against the arity-2 generic's signature, and was rewritten
// with an argument list that doesn't match the specialisation it names —
// invalid IL at runtime.  `genDeclResolvesForCallSite` closes this by
// checking, for an ambiguous name, that THIS call site's arguments actually
// resolve (via `resolveAmbiguousOverload`) to the specific candidate sitting
// in `genDecls` before rewriting proceeds.  Feeds the GENERIC decl first so
// it wins the first-wins `genDecls` slot, exactly reproducing the reported
// collection order.
test "non-generic arity-1 sharing a name with a generic arity-2 is left unspecialised (lyric-validation/Std.Iter shape)" {
  val callerSrc = "package Caller\n" + "func caller(xs: in slice[slice[String]]): slice[String] { all(xs) }\n"
  val genLibSrc = "package Iter\n" + "pub func all[T](xs: in slice[T], pred: in (T) -> Bool): Bool { true }\n"
  val nonGenLibSrc = "package Validation\n" +
    "pub func all(errors: in slice[slice[String]]): slice[String] { errors[0] }\n"

  val callerPr = parse(callerSrc)
  val genLibPr = parse(genLibSrc)
  val nonGenLibPr = parse(nonGenLibSrc)

  // Generic first, so it wins `genDecls`' first-wins slot under "all" —
  // this ordering is exactly what exposed the bug.
  val feed: List[FunctionDecl] = newList()
  var gi = 0
  while gi < genLibPr.file.items.count {
    match genLibPr.file.items[gi].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    gi = gi + 1
  }
  var ni = 0
  while ni < nonGenLibPr.file.items.count {
    match nonGenLibPr.file.items[ni].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    ni = ni + 1
  }

  val res = monoFileWithImports(callerPr.file, feed)
  assertFalse(hasFunc(res.file, "all__String"), "must not create a bogus specialisation of the generic 'all'")
  assertFalse(hasFunc(res.file, "all__Slice_String"), "must not create a bogus specialisation of the generic 'all'")
  match lastStmtExprInFunc(res.file, "caller") {
    case None -> assertTrue(false, "caller's body must still be inspectable after mono")
    case Some(bodyExpr) -> {
      match callFnBareName(bodyExpr) {
        case None -> assertTrue(false, "caller's call site must still be a plain single-segment call")
        case Some(calleeName) -> {
          assertEqual(
            calleeName,
            "all",
            "the arity-1 call must survive completely unrewritten (still names 'all', not a '__'-suffixed specialisation) so it binds to the non-generic Validation.all at codegen"
          )
        }
      }
    }
  }
}

// A duplicate REGISTRATION of the exact same decl (e.g. the same generic
// collected via two overlapping collector passes) must not be treated as a
// name collision — only a genuinely DIFFERENT signature under the same name
// counts as ambiguous.
test "identical duplicate cross-package registration is not ambiguous" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isSomeDup(dup2(5)) }\n"
  val libSrc = "package Lib\n" + "pub func dup2(x: in Int): Int { x }\n" +
    "pub func isSomeDup[T](x: in T): Bool { true }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < libPr.file.items.count {
    match libPr.file.items[i].kind {
      case IFunc(decl) -> {
        feed.add(decl)
        // Simulate the same decl entering the pool twice (e.g. overlapping
        // stdlib-package / private-generic collectors).
        if decl.name == "dup2" {
          feed.add(decl)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  val res = monoFileWithImports(callerPr.file, feed)
  assertTrue(hasFunc(res.file, "isSomeDup__Int"), "duplicate registration of the identical decl is not ambiguity")
}

// #5961: an ambiguity between two IMPORTS must never evict a SAME-PACKAGE
// local function's entry — the local shadows every import ("same-package
// wins"), so it is exactly what the type checker resolves at the call site
// and inference must keep using it.  Before the fix, the eviction removed
// whatever occupied the name, local included, silently degrading a
// perfectly unambiguous local call to the Object fallback.
test "local function survives imported-name ambiguity eviction (#5961)" {
  val callerSrc = "package Caller\n" + "func dup(s: in String): String { s + s }\n" +
    "func caller(): String { mapLike2(\"hi\", { s: String -> dup(s) }) }\n"
  val libSrc = "package Lib\n" + "pub func mapLike2[T, U](x: in T, f: (T) -> U): U { f(x) }\n"
  val libASrc = "package LibA\n" + "pub func dup(s: in String): String { s + s }\n"
  val libBSrc = "package LibB\n" + "pub func dup(c: in Char): Char { c }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val libAPr = parse(libASrc)
  val libBPr = parse(libBSrc)
  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < libPr.file.items.count {
    match libPr.file.items[i].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    i = i + 1
  }
  var ja = 0
  while ja < libAPr.file.items.count {
    match libAPr.file.items[ja].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    ja = ja + 1
  }
  var jb = 0
  while jb < libBPr.file.items.count {
    match libBPr.file.items[jb].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    jb = jb + 1
  }
  val res = monoFileWithImports(callerPr.file, feed)
  assertTrue(
    hasFunc(res.file, "mapLike2__String__String"),
    "the local dup's String return drives inference; the imports' ambiguity must not evict the local"
  )
  assertFalse(hasFunc(res.file, "mapLike2__String__Object"), "the local call must not degrade to the Object fallback")
}

// #5962: two imported functions sharing a name whose signatures differ ONLY
// in parameter mode are a genuine ambiguity, not a duplicate — the sig key
// folds modes in, so they evict like any other conflicting pair.
test "imported functions differing only in parameter mode are ambiguous (#5962)" {
  val callerSrc = "package Caller\n" + "func caller(): Unit { val r = mapLike2(\"hi\", { s: String -> dup(s) }) }\n"
  val libSrc = "package Lib\n" + "pub func mapLike2[T, U](x: in T, f: (T) -> U): U { f(x) }\n"
  val libASrc = "package LibA\n" + "pub func dup(s: in String): String { s + s }\n"
  val libBSrc = "package LibB\n" + "pub func dup(s: inout String): String { s }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val libAPr = parse(libASrc)
  val libBPr = parse(libBSrc)
  val feed: List[FunctionDecl] = newList()
  var i = 0
  while i < libPr.file.items.count {
    match libPr.file.items[i].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    i = i + 1
  }
  var ja = 0
  while ja < libAPr.file.items.count {
    match libAPr.file.items[ja].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    ja = ja + 1
  }
  var jb = 0
  while jb < libBPr.file.items.count {
    match libBPr.file.items[jb].kind {
      case IFunc(decl) -> feed.add(decl)
      case _ -> ()
    }
    jb = jb + 1
  }
  val res = monoFileWithImports(callerPr.file, feed)
  assertFalse(
    hasFunc(res.file, "mapLike2__String__Object"),
    "mode-differing same-name imports are ambiguous; U is no longer defaulted to Object"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "the ambiguous lambda body leaves U unpinned and unrecorded: the internal M0002 (the checker reports T0224)"
  )
}

test "lambda-only argument binds type param when no other source exists (#5604)" {
  val callerSrc = "package Caller\n" + "func caller(): Int { eachLike({ z: Int -> () }) }\n"
  val libSrc = "package Lib\n" + "pub func eachLike[T](f: (T) -> Unit): Int { 0 }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(hasFunc(res.file, "eachLike__Int"), "eachLike binds T from the lambda's annotated param alone")
}

// #5604: a ctor argument whose union has type params its field does not pin
// (`isOk(Ok(value = 7))`: T pinned by the field, E not) is an unpinned type
// argument, T0224 since D335.  Written with its type arguments the call
// specialises over the exact instantiation the argument's `newobj` builds.
test "explicit type arguments specialise a partially-pinned union-ctor argument (#5604)" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isOkLike2[Int, String](MkOk(v = 7)) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk(v: T)\n case MkErr(e: E) }\n" +
    "pub func isOkLike2[T, E](r: in ResLike[T, E]): Bool { match r { case MkOk(x) -> true\n case _ -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(hasFunc(res.file, "isOkLike2__Int__String"), "isOkLike2 specialises at its written type arguments")
  assertEqualInt(diagCountCode(res.diagnostics, "T0224"), 0, "nothing is left unpinned")
}

// T0224 (D335): a type argument of an imported generic that nothing fixes is an
// error, not a specialisation at Object (docs/70 section 5.2).
test "an unpinned type argument the checker did not record is the internal M0002, with no Object specialisation" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isOkLike2(MkOk(v = 7)) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk(v: T)\n case MkErr(e: E) }\n" +
    "pub func isOkLike2[T, E](r: in ResLike[T, E]): Bool { match r { case MkOk(x) -> true\n case _ -> false } }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 1, "the unpinned E is reported once, at the call")
  assertFalse(hasFunc(res.file, "isOkLike2__Int__Object"), "the call is not specialised at Object")
}

test "an @externTarget generic is judged like a plain one, not exempt (D356)" {
  val callerSrc = "package Caller\n" + "func caller(): Int { mkThing() }\n"
  val plainLib = "package Lib\n" + "pub func mkThing[T](): Int = 0\n"
  val externLib = "package Lib\n" + "@externTarget(\"System.Collections.Generic.List`1..ctor\")\n" +
    "pub func mkThing[T](): Int = ()\n"
  val plain = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(plainLib).file))
  val hosted = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(externLib).file))
  assertEqualInt(
    diagCountCode(plain.diagnostics, "M0002"),
    1,
    "control: the same unpinned call to a plain generic is the internal M0002"
  )
  assertEqualInt(diagCountCode(hosted.diagnostics, "M0002"), 1, "an @externTarget generic is no longer exempt")
}

test "a fully pinned imported generic call has no T0224" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isOkLike2(MkOk(v = 7), 1) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk(v: T)\n case MkErr(e: E) }\n" +
    "pub func isOkLike2[T, E](r: in ResLike[T, E], e: in E): Bool { match r { case MkOk(x) -> true\n case _ -> false } }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertEqualInt(diagCountCode(res.diagnostics, "T0224"), 0, "T and E are both pinned by the arguments")
}

// #5604: a binding initialised from an imported generic call must track the
// CALL's instantiation, so a later generic call over the binding specialises
// at the instantiation the value actually carries.
test "binding from an imported generic call tracks the call's instantiation (#5604)" {
  val callerSrc = "package Caller\n" +
    "func caller(): Bool { val m = wrapIt[Int, String](MkOk(v = 5))\n isOkLike2(m) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk(v: T)\n case MkErr(e: E) }\n" +
    "pub func wrapIt[T, E](r: in ResLike[T, E]): ResLike[T, E] { r }\n" +
    "pub func isOkLike2[T, E](r: in ResLike[T, E]): Bool { match r { case MkOk(x) -> true\n case _ -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(hasFunc(res.file, "wrapIt__Int__String"), "wrapIt specialises at its written type arguments")
  assertTrue(hasFunc(res.file, "isOkLike2__Int__String"), "isOkLike2 over the binding reuses the call's instantiation")
}

test "an unconstrained imported generic call the checker did not record is the internal M0002, not an Object default (#5604, D384)" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isEmptyLike(NoneLike) }\n"
  val libSrc = "package Lib\n" + "pub union OptLike[T] { case SomeLike(v: T)\n case NoneLike }\n" +
    "pub func isEmptyLike[T](o: in OptLike[T]): Bool { match o { case NoneLike -> true\n case _ -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertFalse(hasFunc(res.file, "isEmptyLike__Object"), "isEmptyLike's unbound T is no longer defaulted to Object")
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 1, "the unbound T is reported at the call")
}

// #3705: a generic union predicate (`isErrLike`, the shape of stdlib
// `isOk`/`isErr`) is specialised over the *concrete* Result type only
// when the monomorphizer can infer the argument's type — which, for a
// cross-package call `isErrLike(makeRes())`, requires the non-generic
// callee `makeRes`'s declared return type.  Feeding the non-generic decl
// (as `collectInBundleNonGenericFuncs` now does in the MSIL bridge) is what
// turns the call into `isErrLike__Int__String`; without it the call would
// hit the type-erased generic, whose `isinst Result_Err<object,object>`
// never matches the concrete value at runtime ("Unable to cast Result_Err
// to Boolean").
test "non-generic callee return feeds cross-package union-predicate specialisation (#3705)" {
  val callerSrc = "package Caller\n" + "func caller(): Bool { isErrLike(makeRes()) }\n"
  val genericSrc = "package Lib\n" +
    "pub func isErrLike[T, E](r: in Result[T, E]): Bool { match r { case Ok(v) -> false\n case Err(c) -> true } }\n"
  val nonGenericSrc = "package Lib\n" + "pub func makeRes(): Result[Int, String] { Ok(1) }\n"

  val genericPr = parse(genericSrc)
  val nonGenericPr = parse(nonGenericSrc)

  // The generic predicate alone (mirrors the pre-fix feed).
  val genOnly: List[FunctionDecl] = newList()
  var gi = 0
  while gi < genericPr.file.items.count {
    match genericPr.file.items[gi].kind {
      case IFunc(decl) -> match decl.generics { case Some(_) -> genOnly.add(decl); case None -> () }
      case _ -> ()
    }
    gi = gi + 1
  }

  // Without the non-generic callee, the argument type can't be inferred, so
  // no CONCRETE specialisation is produced (the unbound params default to
  // Object — see the #5604 defaulting test below).
  val resNoFeed = monoFileWithImports(parse(callerSrc).file, genOnly)
  assertTrue(
    not hasFunc(resNoFeed.file, "isErrLike__Int__String"),
    "without makeRes fed, isErrLike is not specialised (call hits the erased generic)"
  )

  // With the non-generic callee fed alongside the generic, mono infers
  // makeRes(): Result[Int, String], unifies T=Int / E=String, and emits the
  // concrete specialisation.
  val withFeed: List[FunctionDecl] = newList()
  var wgi = 0
  while wgi < genOnly.count {
    withFeed.add(genOnly[wgi])
    wgi = wgi + 1
  }
  var ni = 0
  while ni < nonGenericPr.file.items.count {
    match nonGenericPr.file.items[ni].kind {
      case IFunc(decl) -> match decl.generics { case Some(_) -> (); case None -> withFeed.add(decl) }
      case _ -> ()
    }
    ni = ni + 1
  }

  val resFeed = monoFileWithImports(parse(callerSrc).file, withFeed)
  assertTrue(
    hasFunc(resFeed.file, "isErrLike__Int__String"),
    "with makeRes fed, isErrLike__Int__String specialisation is appended"
  )
}

// #3813: a generic union predicate over the result of an *interface-method*
// call (`isOkLike(b.probe())` where `b: Widget`) specialises over the
// concrete method return type only when the monomorphizer can see the
// interface decl — fed via `monoFileWithImportsAndIfaces`.  Mirrors the
// lyric-storage `isOk(bucket.exists(...))` shape that motivated #3813.
test "interface-method return feeds union-predicate specialisation (#3813)" {
  val callerSrc = "package Caller\n" + "func caller(b: in Widget): Bool { isOkLike(b.probe()) }\n"
  val genericSrc = "package Lib\n" +
    "pub func isOkLike[T, E](r: in Result[T, E]): Bool { match r { case Ok(v) -> true\n case Err(c) -> false } }\n"
  val ifaceSrc = "package Lib\n" + "pub interface Widget { func probe(): Result[Bool, String] }\n"

  val genericPr = parse(genericSrc)
  val ifacePr = parse(ifaceSrc)

  val genFeed: List[FunctionDecl] = newList()
  var gi = 0
  while gi < genericPr.file.items.count {
    match genericPr.file.items[gi].kind {
      case IFunc(decl) -> match decl.generics { case Some(_) -> genFeed.add(decl); case None -> () }
      case _ -> ()
    }
    gi = gi + 1
  }

  val ifaceFeed: List[InterfaceDecl] = newList()
  var ii = 0
  while ii < ifacePr.file.items.count {
    match ifacePr.file.items[ii].kind {
      case IInterface(decl) -> ifaceFeed.add(decl)
      case _ -> ()
    }
    ii = ii + 1
  }

  // Without the interface decl, `b.probe()`'s return type is unknown, so no
  // concrete specialisation is produced (unbound params default to Object).
  val emptyIfaces: List[InterfaceDecl] = newList()
  val resNoIface = monoFileWithImportsAndIfaces(parse(callerSrc).file, genFeed, emptyIfaces)
  assertTrue(
    not hasFunc(resNoIface.file, "isOkLike__Bool__String"),
    "without the Widget interface fed, isOkLike is not specialised"
  )

  // With the interface decl fed, mono infers b.probe(): Result[Bool, String]
  // and specialises the predicate.
  val resIface = monoFileWithImportsAndIfaces(parse(callerSrc).file, genFeed, ifaceFeed)
  assertTrue(
    hasFunc(resIface.file, "isOkLike__Bool__String"),
    "with the Widget interface fed, isOkLike__Bool__String specialisation is appended"
  )
}

// #3813 follow-up: a generic predicate over a *field projection* on an
// imported record (`isSomeLike(p.tok)` where `p: Page` and `tok:
// Option[String]`) specialises only when the cross-package record decl is fed
// via `monoFileWithImportsAndTypeDecls`.  Mirrors the lyric-storage
// `isSome(page.nextContinuationToken)` shape.
test "imported record field feeds union-predicate specialisation (#3813)" {
  val callerSrc = "package Caller\n" + "func caller(p: in Page): Bool { isSomeLike(p.tok) }\n"
  val genericSrc = "package Lib\n" +
    "pub func isSomeLike[T](o: in Option[T]): Bool { match o { case Some(v) -> true\n case None -> false } }\n"
  val recordSrc = "package Lib\n" + "pub record Page { tok: Option[String]\n truncated: Bool }\n"

  val genericPr = parse(genericSrc)
  val recordPr = parse(recordSrc)

  val genFeed: List[FunctionDecl] = newList()
  var gi = 0
  while gi < genericPr.file.items.count {
    match genericPr.file.items[gi].kind {
      case IFunc(decl) -> match decl.generics { case Some(_) -> genFeed.add(decl); case None -> () }
      case _ -> ()
    }
    gi = gi + 1
  }

  val recFeed: List[RecordDecl] = newList()
  var ri = 0
  while ri < recordPr.file.items.count {
    match recordPr.file.items[ri].kind {
      case IRecord(decl) -> recFeed.add(decl)
      case _ -> ()
    }
    ri = ri + 1
  }

  val emptyIfaces: List[InterfaceDecl] = newList()
  val emptyRecs: List[RecordDecl] = newList()

  // Without the record decl, `p.tok`'s type is unknown, so no concrete
  // specialisation is produced (unbound params default to Object).
  val resNoRec = monoFileWithImportsAndTypeDecls(parse(callerSrc).file, genFeed, emptyIfaces, emptyRecs)
  assertTrue(
    not hasFunc(resNoRec.file, "isSomeLike__String"),
    "without the Page record fed, isSomeLike is not specialised"
  )

  // With the record decl fed, mono infers p.tok: Option[String] and
  // specialises the predicate.
  val resRec = monoFileWithImportsAndTypeDecls(parse(callerSrc).file, genFeed, emptyIfaces, recFeed)
  assertTrue(
    hasFunc(resRec.file, "isSomeLike__String"),
    "with the Page record fed, isSomeLike__String specialisation is appended"
  )
}

// Identity behaviour when no generics are present: monoFile returns
// the file unchanged with an empty rewrites map.
test "no generics no op" {
  val src = "package P\n" + "func main(): Int { 0 }\n"
  val res = runMono(src)
  assertEqualInt(res.file.items.count, 1, "single non-generic item preserved")
  assertEqualInt(res.rewrites.count, 0, "no rewrites recorded")
  assertEqualInt(res.diagnostics.count, 0, "no diagnostics")
}

// Imports list passes through unchanged after monomorphisation.
test "imports preserved" {
  val src = "package P\n" + "import Std.Core\n" + "func id[T](x: in T): T { x }\n" + "func caller(): Int { id(1) }\n"
  val res = runMono(src)
  assertEqualInt(res.file.imports.count, 1, "import declarations preserved in mono output")
}

// ─────────────────────────────────────────────────────────────────────────────
// #349 inference improvements
// ─────────────────────────────────────────────────────────────────────────────
// Outer generic call's type arg comes from an inner generic call's
// return type — pre-#349 the inferer returned None for `id(7)` because
// `inferExprTE` didn't see ECall.  Post-#349 it reads
// `state.funcDecls`, finds id is generic with return T, infers T=Int
// from the literal 7, and specialises wrap to wrap__Int.
test "nested generic return inferred" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func wrap[T](y: in T): T { y }\n" +
    "func caller(): Int { wrap(id(7)) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "id__Int"), "#349 nested: id__Int specialisation present (inner)")
  assertTrue(hasFunc(res.file, "wrap__Int"), "#349 nested: wrap__Int specialisation present (outer)")
}

// Record field projection `b.value` should be inferred to the field's
// declared type via `state.recordDecls`, threading b's record type
// through the env from the un-annotated `val b = Box(...)`.
test "field projection inferred" {
  val src = "package P\n" + "record Box { value: Int }\n" + "func consume[T](x: in T): T { x }\n" +
    "func caller(): Int { val b = Box(value = 11); consume(b.value) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "consume__Int"), "#349 field: consume__Int specialisation (b.value inferred as Int)")
}

// Non-generic same-package callee return chains into the inferer.
// `origin(): Int` is non-generic, so the inferer skips unification
// and returns the declared return type directly — that feeds into
// consume's inference.
test "non generic return feeds inference" {
  val src = "package P\n" + "func consume[T](x: in T): T { x }\n" + "func origin(): Int { 0 }\n" +
    "func caller(): Int { consume(origin()) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "consume__Int"), "#349 non-generic-return: consume__Int via origin(): Int")
}

// ── Un-awaited async call return-type inference (#5727) ─────────────────────
// `inferReturnFromName` (mono.l) special-cases an `async func` callee: the
// un-awaited call's physical value is the Task/Task<T> the backend produces,
// not the function's logical `decl.ret`. For a `Unit`-returning async func
// that physical value is nameable as the bare `Task` extern type, so the
// generic callee specialises on `Task` rather than mis-inferring `T=Unit`.
test "un-awaited async call with Unit logical return infers Task (#5727)" {
  val src = "package P\n" + "func consumeAsync[T](x: in T): T { x }\n" + "async func fetchThing(): Unit { }\n" +
    "func caller(): Unit { val _ = consumeAsync(fetchThing()) }\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "consumeAsync__Task"),
    "un-awaited Unit-returning async call infers Task, not Unit (inferReturnFromName)"
  )
}

// `async func f(): Unit {}` (the explicit `Unit` spelling, `TRef(["Unit"])`)
// must count the same as the bodyless `()` spelling (`TUnit`) — both are
// checked in `inferReturnFromName`'s `isUnitRet` match.
test "un-awaited async call with explicit ': Unit' spelling also infers Task (#5727)" {
  val src = "package P\n" + "func consumeAsync2[T](x: in T): T { x }\n" + "async func fetchThing2(): Unit { }\n" +
    "func caller(): Unit { val _ = consumeAsync2(fetchThing2()) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "consumeAsync2__Task"), "explicit ': Unit' async return spelling also infers Task")
}

// A non-`Unit`-returning async func has no safely nameable physical Lyric
// type (`Task<T>` has no corresponding public generic Lyric type to report
// here), so `inferReturnFromName` degrades to `None` instead of guessing —
// the callee is left unspecialised rather than mis-inferring `T=Int`.
test "un-awaited async call with non-Unit logical return does not mis-infer (#5727)" {
  val src = "package P\n" + "func consumeAsync3[T](x: in T): T { x }\n" + "async func fetchNumber(): Int { 7 }\n" +
    "func caller(): Unit { val _ = consumeAsync3(fetchNumber()) }\n"
  val res = runMono(src)
  assertFalse(
    hasFunc(res.file, "consumeAsync3__Int"),
    "non-Unit async return must not mis-infer T=Int from the logical return type"
  )
  assertFalse(hasFunc(res.file, "consumeAsync3__Task"), "non-Unit async return must not infer T=Task either")
}

// ── if/match initializers feed bindingEnvTE (#5631) ──────────────────────────
// `bindingEnvTE` only looked through a DIRECT single-segment call initializer
// to override a (possibly misleading) `val` annotation with the callee's real
// return type (#5604's `andThenResult(...)` motivation). Extended to look
// through an `if`/`match` initializer too: every branch's tail expression is
// checked the same way, and the annotation is overridden only when every
// branch agrees on the exact same call-derived type.
test "if-initializer whose branches agree on a call-derived type overrides a differing annotation (#5631)" {
  val src = "package P\n" + "func consumeIf[T](x: in T): T { x }\n" + "func leftInt(): Int { 1 }\n" +
    "func rightInt(): Int { 2 }\n" +
    "func caller(cond: in Bool): Int {\n" +
    "  val v: String = if cond { leftInt() } else { rightInt() }\n" +
    "  consumeIf(v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "consumeIf__Int"),
    "#5631: both if/else branches call an Int-returning function, overriding the misleading String annotation"
  )
  assertFalse(
    hasFunc(res.file, "consumeIf__String"),
    "#5631: must not specialise on the annotation once every branch agrees on a differing call-derived type"
  )
}

test "match-initializer whose arms agree on a call-derived type overrides a differing annotation (#5631)" {
  val src = "package P\n" + "func consumeMatch[T](x: in T): T { x }\n" + "func fromA(): Int { 1 }\n" +
    "func fromB(): Int { 2 }\n" +
    "func fromC(): Int { 3 }\n" +
    "func caller(n: in Int): Int {\n" +
    "  val v: String = match n {\n" +
    "    case 0 -> fromA()\n" +
    "    case 1 -> fromB()\n" +
    "    case _ -> fromC()\n" +
    "  }\n" +
    "  consumeMatch(v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "consumeMatch__Int"),
    "#5631: every match arm agrees on Int, overriding the misleading String annotation"
  )
  assertFalse(hasFunc(res.file, "consumeMatch__String"), "#5631: must not specialise on the annotation on agreement")
}

test "if-initializer whose branches disagree bails to the annotation (#5631)" {
  val src = "package P\n" + "func consumeDisagree[T](x: in T): T { x }\n" + "func leftInt2(): Int { 1 }\n" +
    "func rightStr(): String { \"x\" }\n" +
    "func caller(cond: in Bool): Bool {\n" +
    "  val v: Bool = if cond { leftInt2() } else { rightStr() }\n" +
    "  consumeDisagree(v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "consumeDisagree__Bool"),
    "#5631: branches disagree (Int vs String), so the conservative default (the Bool annotation) is kept"
  )
  assertFalse(hasFunc(res.file, "consumeDisagree__Int"), "#5631: disagreement must not pick either branch's type")
  assertFalse(hasFunc(res.file, "consumeDisagree__String"), "#5631: disagreement must not pick either branch's type")
}

// ── Multi-segment qualified generic call (#2943) ──────────────────────────────
// PR #2936 added handling for `Pkg.func(arg)` where `func[T]` is a generic
// imported from `Pkg`.  Before the fix, only single-segment `func(arg)` call
// sites were picked up by the monomorphiser's genDecls lookup; multi-segment
// paths landed in the `else` branch and were never specialised.
//
// The test mirrors the `lyric-validation` integration repro:
//   `Validation.toResult(42, errors)` where `toResult[T]` is a generic from
//   package `Validation`.  The alias rewriter converts the qualified call to
//   `EPath(["Validation", "toResult"])` so the last-segment lookup in
//   `rewriteExpr` applies.
test "multi-segment qualified generic call is specialised (#2943)" {
  // Caller uses `Validation.toResult(42)` — a multi-segment qualified call
  // to an imported generic.  The alias rewriter must run first (it converts
  // the single-segment `import Validation` to the `Validation=Validation`
  // entry that rewrites `EMember(EPath(["Validation"]), "toResult")` →
  // `EPath(["Validation", "toResult"])`); then the monomorphiser looks up
  // the last segment `"toResult"` in genDecls and specialises it to
  // `toResult__Int`.
  val callerSrc = "package App\nimport Validation\nfunc caller(): Int { Validation.toResult(42) }\n"
  val importedSrc = "package Validation\npub func toResult[T](x: in T): T { x }\n"

  val callerPr = parse(callerSrc)
  val importedPr = parse(importedSrc)

  // Alias-rewrite the caller so `Validation.toResult(42)` becomes
  // `EPath(["Validation", "toResult"])(42)` — without this step the mono
  // pass sees EMember and does not reach the multi-segment `else` branch.
  val callerRewritten = rewriteFile(callerPr.file)

  val importedGen: List[FunctionDecl] = newList()
  var i = 0
  while i < importedPr.file.items.count {
    match importedPr.file.items[i].kind {
      case IFunc(decl) -> {
        match decl.generics {
          case Some(_) -> importedGen.add(decl)
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }

  val res = monoFileWithImports(callerRewritten, importedGen)
  assertTrue(hasFunc(res.file, "toResult__Int"), "#2943 multi-segment qualified: toResult__Int specialisation appended")
}

// ── Multi-segment qualified call must not be hijacked by a same-named generic
//    with fewer parameters (#3627) ────────────────────────────────────────────
// `Helper.assertEq("x", "y", "z")` passes three arguments, but the only
// `assertEq` reachable in genDecls is a one-parameter generic `assertEq[T](x)`
// (this mirrors the real collision between a package's non-generic
// `assertEq(a, b, msg): Unit` and `Std.Core.Proof.assertEq[T](x): T`).  Because
// genDecls is keyed by the bare last segment, the monomorphiser used to match
// the generic by name and rewrite the call into `assertEq__String`, stranding
// the two extra arguments on the stack -> InvalidProgramException at runtime.
// A genuine call to the generic can never supply more args than it has params,
// so the call must be left untouched for normal (non-generic) resolution.
test "multi-segment qualified call is not hijacked by a fewer-param same-named generic (#3627)" {
  val callerSrc = "package App\nimport Helper\nfunc caller(): Unit { Helper.assertEq(\"x\", \"y\", \"z\") }\n"
  val importedSrc = "package Helper\npub func assertEq[T](x: in T): T { x }\n"

  val callerPr = parse(callerSrc)
  val importedPr = parse(importedSrc)
  val callerRewritten = rewriteFile(callerPr.file)

  val importedGen: List[FunctionDecl] = newList()
  var i = 0
  while i < importedPr.file.items.count {
    match importedPr.file.items[i].kind {
      case IFunc(decl) -> {
        match decl.generics {
          case Some(_) -> importedGen.add(decl)
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }

  val res = monoFileWithImports(callerRewritten, importedGen)
  assertTrue(
    not hasFunc(res.file, "assertEq__String"),
    "#3627: a 3-arg qualified call must not be specialised against a 1-param generic"
  )
}

// The same-arity sibling of #3627: `Build.button("Add", "inc")` names
// package `Ui.Plugins.Build`'s own non-generic `button(String, String)`, but
// the only `button` in genDecls is `Ui.Widgets.button[Msg](String, Msg)`,
// which the arguments fit with `Msg = String`.  The call's qualifier names a
// different imported package than the generic's, so the call must be left
// alone; specialising it built a `View` where a `WidgetTree` was expected
// (an ArrayTypeMismatchException on dotnet).
test "a qualified call into another imported package is not hijacked by a same-arity generic" {
  val callerSrc = "package App\nimport Ui.Plugins.Build as Build\nimport Ui.Widgets\n" +
    "func caller(): Unit {\n  val t = Build.button(\"Add\", \"inc\")\n  val v = Widgets.button(\"Go\", 1)\n}\n"
  val importedSrc = "package Ui.Widgets\npub func button[Msg](label: in String, msg: in Msg): Msg { msg }\n"
  val callerRewritten = rewriteFile(parse(callerSrc).file)
  val importedGen: List[FunctionDecl] = newList()
  for item in parse(importedSrc).file.items {
    match item.kind {
      case IFunc(decl) -> importedGen.add(withOriginPkgMono(decl, "Ui.Widgets"))
      case _ -> ()
    }
  }
  val res = monoFileWithImports(callerRewritten, importedGen)
  assertTrue(hasFunc(res.file, "button__Int"), "the generic is still specialised for its own call")
  assertFalse(hasFunc(res.file, "button__String"), "Build.button is not a call to Ui.Widgets.button")
}

// Single-segment (unqualified) sibling of #3627 (#3677): the same arity guard
// applies to the unqualified-call branch of `rewriteExpr`.  An unqualified
// `assertEq("x","y","z")` (three args) must not be specialised against a
// same-file one-param generic `assertEq[T](x)` — leave it for normal resolution
// rather than emitting a broken `assertEq__String`.
test "unqualified call is not hijacked by a fewer-param same-named generic (#3677)" {
  val src = "package P\n" + "func assertEq[T](x: in T): T { x }\n" +
    "func caller(): Unit { assertEq(\"x\", \"y\", \"z\") }\n"
  val res = runMono(src)
  assertTrue(
    not hasFunc(res.file, "assertEq__String"),
    "#3677: a 3-arg unqualified call must not be specialised against a 1-param generic"
  )
}

// Mixed positional inference — one type-param inferred via nested
// generic call, the other via literal.
test "mixed inference shapes" {
  val src = "package P\n" + "func wrap[T](x: in T): T { x }\n" + "func pair[A, B](a: in A, b: in B): A { a }\n" +
    "func caller(): Int { pair(wrap(3), 9) }\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "pair__Int__Int"),
    "#349 mixed: pair__Int__Int specialisation (A from wrap(3), B from 9)"
  )
  assertTrue(hasFunc(res.file, "wrap__Int"), "#349 mixed: wrap__Int (nested) specialisation")
}

// ─────────────────────────────────────────────────────────────────────────────
// Constraint validation (docs/59 §5.2 B3) and unspecialisable-call / budget
// diagnostics (B2, B5).
// ─────────────────────────────────────────────────────────────────────────────
func diagCountCode(diags: in List[Diagnostic], code: in String): Int {
  var n = 0
  var i = 0
  while i < diags.count {
    if diags[i].code == code {
      n = n + 1
    }
    i = i + 1
  }
  n
}

// B3: a primitive that lacks the bound's marker must raise M0001 — before
// the fix `satisfiesMarker` returned true on every branch, so this
// diagnostic was unreachable.
test "where bound violated by primitive raises M0001" {
  val src = "package P\n" + "func subAll[T](a: in T, b: in T): T where T: Sub { a }\n" +
    "func caller(): String { subAll(\"x\", \"y\") }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0001"), 1, "String does not satisfy 'where T: Sub' — M0001 fires")
}

// B3: a primitive that carries the marker specialises without diagnostics.
// `Add` on Int (arithmetic) and on String (concatenation) both hold.
test "where bound satisfied by primitive proceeds" {
  val src = "package P\n" + "func addAll[T](a: in T, b: in T): T where T: Add { a }\n" +
    "func callerI(): Int { addAll(1, 2) }\n" +
    "func callerS(): String { addAll(\"x\", \"y\") }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "addAll__Int"), "Int satisfies Add — specialisation emitted")
  assertTrue(hasFunc(res.file, "addAll__String"), "String satisfies Add (concatenation) — specialisation emitted")
  assertEqualInt(diagCountCode(res.diagnostics, "M0001"), 0, "no M0001 for satisfied bounds")
}

// B3: non-primitive type arguments accept silently — mono cannot see
// `@derive(...)` lists pre-resolution; the type checker's T0108 owns them.
test "where bound on user type accepts silently" {
  val src = "package P\n" + "record Plain { value: Int }\n" + "func subAll[T](a: in T, b: in T): T where T: Sub { a }\n" +
    "func caller(p: in Plain, q: in Plain): Plain { subAll(p, q) }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0001"), 0, "user types pass silently (T0108 owns derive lists)")
  assertTrue(hasFunc(res.file, "subAll__Plain"), "specialisation still proceeds for user types")
}

// #5549 / D-progress-807: `Copyable` was speced (D034) but never
// implemented — it is not in `isKnownMarker`, so mono treats it exactly
// like an unrecognised name (silent acceptance, same as a user interface):
// the type checker's T0051 rejects the where-clause outright at
// declaration time, well before mono ever runs, so mono itself must never
// raise M0001 for it regardless of the concrete type argument.
test "Copyable where-bound is not a known marker, mono accepts silently" {
  val src = "package P\n" + "func idAll[T](a: in T, b: in T): T where T: Copyable { a }\n" +
    "func callerI(): Int { idAll(1, 2) }\n" +
    "func callerB(): Bool { idAll(true, false) }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0001"), 0, "Copyable is unknown to mono -- never M0001, on any type")
}

// B2: a call to a same-package generic whose type arguments cannot be
// inferred must raise M0002 — the generic decl is erased from the output,
// so the surviving call site would be a dangling reference at codegen
// (previously a silent runtime crash).
test "uninferable call to dropped same-package generic raises M0002" {
  val src = "package P\n" + "func pick[T](): Int { 0 }\n" + "func caller(): Int { pick() }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 1, "zero-arg call cannot infer T — M0002 fires")
}

// B2: an UNANNOTATED lambda argument cannot drive inference (no param
// types to unify, no env to type the body), so a same-package generic call
// whose only evidence is such a lambda must raise M0002 instead of
// dangling.  Annotated lambdas DO drive inference — see the #5604 tests.
test "lambda-arg call to dropped same-package generic raises M0002" {
  val src = "package P\n" + "func applyIt[T](f: in (T) -> T): Int { 0 }\n" +
    "func caller(): Int { applyIt({ x -> x }) }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 1, "lambda arg cannot drive inference — M0002 fires")
}

// The same uninferable shape against an IMPORTED generic is the checker's T0224;
// reaching the monomorphiser unrecorded it is the internal M0002 (D384), never a
// silent drop (#5604).
test "uninferable call to imported generic the checker did not record is the internal M0002 (D384)" {
  val callerSrc = "package Caller\n" + "func caller(): Int { pickImported() }\n"
  val importedSrc = "package Lib\n" + "pub func pickImported[T](): Int { 0 }\n"
  val importedPr = parse(importedSrc)
  val importedGen: List[FunctionDecl] = newList()
  var i = 0
  while i < importedPr.file.items.count {
    match importedPr.file.items[i].kind {
      case IFunc(decl) -> match decl.generics { case Some(_) -> importedGen.add(decl); case None -> () }
      case _ -> ()
    }
    i = i + 1
  }
  val res = monoFileWithImports(parse(callerSrc).file, importedGen)
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 1, "an unrecorded imported call is loud, not dropped")
}

// B2 negative: the #3677 arity-overflow shape (call has MORE args than the
// same-named generic has params) targets an unrelated function and must not
// raise M0002 either.
test "arity-overflow call to same-named generic stays silent (#3677)" {
  val src = "package P\n" + "func assertEq[T](x: in T): T { x }\n" +
    "func caller(): Unit { assertEq(\"x\", \"y\", \"z\") }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 0, "#3677 shape resolves elsewhere — no M0002")
}

// B5: unbounded recursive instantiation must terminate with M0003 instead
// of the former compiler panic.  `deepen[A,B,C]` re-instantiates itself
// with a strictly larger type in one slot per call, so the worklist grows
// without bound until the 10k budget trips.
test "specialisation budget exhaustion raises M0003 instead of panicking" {
  val src = "package P\n" + "func wrap[T](x: in T): List[T] { wrap(x) }\n" +
    "func deepen[A, B, C](a: in A, b: in B, c: in C): Int { deepen(wrap(a), b, c) + deepen(a, wrap(b), c) + deepen(a, b, wrap(c)) }\n" +
    "func caller(): Int { deepen(1, 2, 3) }\n"
  val res = runMono(src)
  assertEqualInt(diagCountCode(res.diagnostics, "M0003"), 1, "budget exhaustion surfaces as a single M0003 diagnostic")
}

// #5754: a local variable literally named `result` (legal outside a
// contract clause since the #5735 parser fix — see parser_self_test.l)
// must still flow through call-site inference and specialise like any
// other identifier reference, not silently resolve as the reserved
// `EResult` contract keyword.
test "local named result specialises correctly through a generic call (#5754)" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" +
    "func caller(): Int {\n  val result: Int = 7\n  id(result)\n}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "id__Int"), "id__Int specialisation emitted for a local named result")
  assertTrue(not hasFunc(res.file, "id"), "generic id removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6661 residual (D-progress-840): `inferLitTE` used to name an
// `i16`-suffixed literal's surrogate `TypeExpr` "Short" and a
// `u16`-suffixed literal's "UShort" — phantom names the type checker never
// produces (`typechecker_exprs.l` widens both to their 32-bit primitive:
// `I16 -> PtInt`, `U16 -> PtUInt`, since `Short`/`UShort` are not real
// Lyric types). A direct literal call argument specialises against
// whatever `inferLitTE` names, so the mismatch produced a specialisation
// keyed "Short"/"UShort" that no downstream backend (JVM's
// `isPrimitiveTypeKeyword`, MSIL's `typeExprToMsilCtx`) could erase
// correctly. Pins the corrected widening: `id(5i16)`/`id(5u16)` specialise
// to `id__Int`/`id__UInt`, matching the type checker's own literal typing.
test "i16/u16-suffixed literal call args specialise against their widened 32-bit primitive, not a phantom Short/UShort (#6661)" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func caller(): Unit {\n  id(5i16)\n  id(5u16)\n}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "id__Int"), "id(5i16) specialises to id__Int, not id__Short")
  assertTrue(hasFunc(res.file, "id__UInt"), "id(5u16) specialises to id__UInt, not id__UShort")
  assertTrue(not hasFunc(res.file, "id__Short"), "no phantom id__Short specialisation emitted")
  assertTrue(not hasFunc(res.file, "id__UShort"), "no phantom id__UShort specialisation emitted")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #5422: a `match`-pattern-bound name carried NO entry in `env` before this
// fix, so a generic call argument sourced from it (`unboxIt(x)` where `x` is
// `case SomeLike(x) -> …` on `OptLike[Box[Int]]`) could not unify its type
// parameter. `unboxIt` is an IMPORTED generic — its declaration is erased
// from the assembly, so every call site MUST specialise (see the
// `substIsComplete` fallback in `rewriteExpr`'s `EPath` call arm) — and
// without the argument's real type in `env`, the unbound `V` defaulted to
// `Object`, producing `unboxIt__Object`. Emitted MSIL/JVM codegen would then
// pass a real `Box<Int32>` into a specialisation built for `Box<Object>`:
// `InvalidCastException` at runtime (the standalone repro's `mapKeys`/`Map`
// shape). This test exercises the exact match-bound-argument mechanism at
// the `Lyric.Mono` layer, one level below the full stdlib repro.
test "match-bound union payload feeds imported generic call's type param (#5422)" {
  val callerSrc = "package Caller\n" + "func caller(): Int {\n" +
    "  val o: OptLike[Box[Int]] = SomeLike(v = Box(v = 5))\n" +
    "  match o {\n" +
    "    case SomeLike(x) -> unboxIt(x)\n" +
    "    case NoneLike -> 0\n" +
    "  }\n" +
    "}\n"
  val libSrc = "package Lib\n" + "pub record Box[U] { v: U }\n" +
    "pub union OptLike[T] { case SomeLike(v: T)\n  case NoneLike }\n" +
    "pub func unboxIt[V](b: in Box[V]): V { b.v }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  var names = ""
  var ni = 0
  while ni < res.file.items.count {
    match res.file.items[ni].kind {
      case IFunc(d) -> {
        names = names + d.name + "|"
      }
      case _ -> {
      }
    }
    ni = ni + 1
  }
  assertTrue(
    hasFunc(res.file, "unboxIt__Int"),
    "unboxIt specialises to unboxIt__Int from the match-bound SomeLike(x) argument's real Box[Int] type; got: " + names
  )
  assertFalse(
    hasFunc(res.file, "unboxIt__Object"),
    "must not silently default to the Object/Object erased-ABI fallback"
  )
}

// Same mechanism as above with a SCALAR (non-generic) match-bound payload —
// the shape closest to #5423's `Result[String, String]` (`case Ok(json) ->
// json.contains(...)`), confirmed at the `Lyric.Mono` layer: a plain `T`
// payload (not itself a generic instantiation) also binds correctly once
// tracked through the match arm.
test "match-bound scalar payload feeds imported generic call's type param (#5422)" {
  val callerSrc = "package Caller\n" + "func caller(): Bool {\n" + "  val o: OptLike[String] = SomeLike(v = \"hi\")\n" +
    "  match o {\n" +
    "    case SomeLike(x) -> checkIt(x)\n" +
    "    case NoneLike -> false\n" +
    "  }\n" +
    "}\n"
  val libSrc = "package Lib\n" + "pub union OptLike[T] { case SomeLike(v: T)\n  case NoneLike }\n" +
    "pub func checkIt[V](x: in V): Bool { true }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(
    hasFunc(res.file, "checkIt__String"),
    "checkIt specialises to checkIt__String from the match-bound argument"
  )
  assertFalse(hasFunc(res.file, "checkIt__Object"), "must not silently default to the Object erased-ABI fallback")
}

// A bare nullary-case arm (`case NoneLike -> …`) must NOT be tracked into
// `env` as if it were a fresh variable binding named "NoneLike" — regression
// guard for `bindPatternEnvMono`'s `isKnownConstructorNameMono` exclusion.
test "bare nullary-case match arm does not pollute env with a bogus binding" {
  val callerSrc = "package Caller\n" + "func caller(): Int {\n" + "  val o: OptLike[Int] = NoneLike\n" + "  match o {\n" +
    "    case SomeLike(x) -> unboxScalar(x)\n" +
    "    case NoneLike -> 0\n" +
    "  }\n" +
    "}\n"
  val libSrc = "package Lib\n" + "pub union OptLike[T] { case SomeLike(v: T)\n  case NoneLike }\n" +
    "pub func unboxScalar[V](x: in V): V { x }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertTrue(hasFunc(res.file, "unboxScalar__Int"), "the SomeLike(x) arm still infers correctly")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics from the bare NoneLike arm")
}

// #6121: a nested-block `val` that SHADOWS an outer binding of the same name
// with a DIFFERENT concrete type must specialise the generic call made from
// inside that inner scope against the SHADOW's type, not the outer binding's.
// `trackPatternEnv` used to guard its `env.add` with "only if this name isn't
// already tracked" (to dodge `Map.add`'s throw-on-duplicate-key), which meant
// the inner `val r: String` was silently NOT recorded and `env["r"]` stayed
// `Int` from the outer `val r: Int` for the rest of the inner scope. A generic
// helper called on the shadowed `r` inside the block then inferred `T = Int`
// from the stale entry and reused/collided with the OUTER call's
// specialisation instead of getting its own `T = String` one — exactly the
// "several concrete instantiations sharing one compilation unit collide"
// failure class reported in #6121 (would manifest at runtime as a
// `match not exhaustive` panic: the wrongly-specialised function's parameter
// is typed for the outer instantiation, but the real argument is the
// shadow's, a different closed generic instantiation of `Option`/etc.).
test "generic call on a shadowed val specialises against the shadow's own type, not the outer binding's (#6121)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): Int {\n" + "  val r: Int = 1\n" +
    "  if true {\n" +
    "    val r: String = \"hi\"\n" +
    "    like(r)\n" +
    "  }\n" +
    "  like(r)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Int"), "like__Int specialised for the outer (shadowed) r")
  assertTrue(hasFunc(res.file, "like__String"), "like__String specialised for the inner shadow r")
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6633 (review finding on #5422/#5423, folded into the #6121 fix): `env` is
// one mutable map threaded through the whole rewrite, so TWO SIBLING match
// arms binding the SAME variable name to DIFFERENT payload types
// (`case Circle(x) -> …` binds `x: Float`, `case Square(x) -> …` binds
// `x: Int`) must each specialise their own generic call against their OWN
// arm's type, and — the part `rewriteMatchArms`' bare `bindPatternEnvMono`
// call missed before this fix — neither binding may survive past the WHOLE
// match into the code that follows it. A `val x: String` declared BEFORE
// the match, then referenced again AFTER it, must still resolve to
// `String`, not whichever arm's binding was processed last.
test "sibling match arms sharing a name specialise independently and don't leak past the match (#6633)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" +
    "union Shape { case Circle(x: Float)\n  case Square(x: Int) }\n" +
    "func caller(s: in Shape): String {\n" +
    "  val x: String = \"outer\"\n" +
    "  match s {\n" +
    "    case Circle(x) -> like(x)\n" +
    "    case Square(x) -> like(x)\n" +
    "  }\n" +
    "  like(x)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Float"), "like__Float specialised for the Circle arm's own x")
  assertTrue(hasFunc(res.file, "like__Int"), "like__Int specialised for the Square arm's own x")
  assertTrue(
    hasFunc(res.file, "like__String"),
    "like__String specialised for the outer x after the match -- must not still see a sibling arm's leaked binding"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6665: `STry`'s body, each `catch` clause's body, and `finally` were never
// wrapped in the #6121 scope-isolation snapshot/restore — unlike an
// `if`/`match` branch or a loop body, so a `val` bound inside any of them
// leaked past the WHOLE `try` statement (nothing ever restored `env` back to
// its pre-`try` state). Each clause here shadows the SAME outer name `r`
// with a DIFFERENT type; without the fix, whichever clause runs LAST
// (`finally`) leaves its binding (`r: Bool`) sitting in `env` for the final
// `like(r)` call after the `try`, so `like__Int` — the correct
// specialisation for the real outer `r: Int` — is never produced.
test "generic calls inside try/catch/finally clause bodies are scope-isolated from each other and from the enclosing scope (#6665)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): Int {\n" + "  val r: Int = 1\n" +
    "  try {\n" +
    "    val r: String = \"hi\"\n" +
    "    like(r)\n" +
    "  } catch Bug as e1 {\n" +
    "    val r: Float = 1.5\n" +
    "    like(r)\n" +
    "  } finally {\n" +
    "    val r: Bool = true\n" +
    "    like(r)\n" +
    "  }\n" +
    "  like(r)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__String"), "like__String specialised for the val bound inside the try body")
  assertTrue(hasFunc(res.file, "like__Float"), "like__Float specialised for the val bound inside the catch body")
  assertTrue(hasFunc(res.file, "like__Bool"), "like__Bool specialised for the val bound inside the finally body")
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "like__Int specialised for the outer r after the whole try/catch/finally -- must not still see the finally body's leaked shadow"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6666: a `catch T as e` binding was never tracked into `env` at all, so a
// generic call inside the handler that referenced the bound exception by
// name (`e`) saw whatever type an OUTER binding of the same name already
// had — here the outer `val e: Int` — instead of the caught exception's own
// declared type. The binding must also be evicted once the catch body ends,
// so a reference to the same name AFTER the whole `try` (and inside the try
// body itself, a SIBLING scope) still resolves to the outer binding.
test "catch binding shadowing an outer name specialises the handler's generic call against the caught exception's own type, then is evicted (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): Int {\n" + "  val e: Int = 1\n" +
    "  try {\n" +
    "    like(e)\n" +
    "  } catch Bug as e {\n" +
    "    like(e)\n" +
    "  }\n" +
    "  like(e)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "like__Bug"),
    "like__Bug specialised for the catch binding's own (caught exception) type"
  )
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "like__Int specialised for the outer e, both inside the try body (a sibling scope) and after the whole try -- must not see the catch binding's shadow"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6666: an explicitly-typed lambda parameter was never tracked into `env`
// at all, so a generic call inside the lambda body that referenced the
// parameter by name saw whatever type an OUTER binding of the same name
// already had, instead of the parameter's own declared type. The tracked
// binding must also be evicted once the lambda body ends.
test "lambda parameter shadowing an outer binding specialises the body's generic call against the parameter's own type, then is evicted (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): Int {\n" + "  val r: Int = 1\n" +
    "  val f = { r: String -> like(r) }\n" +
    "  like(r)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__String"), "like__String specialised for the lambda parameter's own shadow of r")
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "like__Int specialised for the outer r after the lambda literal -- must not still see the parameter's leaked shadow"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6666: a `for` loop's pattern variable was never tracked into `env` at
// all, so a generic call inside the loop body that referenced the pattern
// variable by name saw whatever type an OUTER binding of the same name
// already had, instead of the iterable's own element type. The tracked
// binding must also be evicted once the loop body ends.
test "for-loop pattern variable shadowing an outer binding specialises the body's generic call against the element's own type, then is evicted (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(items: in List[String]): Int {\n" +
    "  val r: Int = 1\n" +
    "  for r in items {\n" +
    "    like(r)\n" +
    "  }\n" +
    "  like(r)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__String"), "like__String specialised for the for-loop pattern's own element type")
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "like__Int specialised for the outer r after the loop -- must not still see the loop pattern's leaked shadow"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6669: `bindPatternEnvMono`'s `PConstructor` arm used to resolve a match
// pattern's case via a bare-name lookup into `funcDecls`, which keeps only a
// FIRST-WINS representative per name — so when two DIFFERENT non-generic
// unions declare a case with the same simple name (`Tag`), matching on the
// SECOND union's value still resolved to the FIRST union's ctor synth and
// bound its (wrong) field type into `env`. Here `A.Tag` is declared first
// (`x: Int`) and `B.Tag` second (`x: String`); matching a `B`-typed
// scrutinee must specialise against `B.Tag`'s real `String` field, not
// `A.Tag`'s `Int` — the miscompile this finding describes (the runtime
// value really is a `String`; a `like__Int` specialisation would crash
// against it).
test "PConstructor field binding verifies the resolved case's owner against the scrutinee before trusting its field type (#6669)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "union A { case Tag(x: Int) }\n" +
    "union B { case Tag(x: String) }\n" +
    "func caller(b: in B): String {\n" +
    "  match b {\n" +
    "    case Tag(x) -> like(x)\n" +
    "  }\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "like__String"),
    "like specialises against B.Tag's real field type once the resolved case's owner is verified against the scrutinee"
  )
  assertTrue(
    not hasFunc(res.file, "like__Int"),
    "must not bind A.Tag's field type just because it won the first-seen funcDecls slot for the bare name 'Tag'"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6698: `rewriteBinding`'s `LBVal` arm used to add the SHADOWING binding's
// own type (`x: String` here) to `env` before rewriting its OWN
// initializer expression. A generic call inside that initializer which
// references the shadowed name (`like(x)`) must resolve `x` against the
// OUTER binding (`x: Int`) still live at the point the initializer runs at
// RUNTIME — the new `x: String` binding doesn't exist yet while its own
// initializer is evaluating. Mutating `env` first made the initializer see
// the not-yet-bound inner type instead, so the call wrongly specialised
// against `String` (`like__String`) and got rewritten to call it with the
// outer, still-`Int`-typed runtime value -- a miscompile, not a mere
// imprecision. Nothing else in this program ever binds `x` to `String` and
// then calls `like` on it, so `like__String` appearing at all is a direct
// signal of the pre-fix bug; only `like__Int` should be produced.
//
// The initializer is `like(x) + "!"` (a binop wrapping the call), not a
// bare `like(x)` -- `bindingEnvTE`'s `directCallEnvTE` fast path special-
// cases an initializer that IS itself a single call (trusting the callee's
// own real return-type inference over the annotation, #5604/#5631), and
// that path happens to run against the PRE-mutation `env` too, so a bare
// `val x: String = like(x)` accidentally reads the correct outer `x: Int`
// for env-tracking purposes regardless of the ordering bug, masking it. A
// binop-wrapped initializer bypasses that fast path entirely (`directCallEnvTE`
// only recognises a bare `ECall`), so `bindingEnvTE` falls through to the
// plain annotation (`String`) as `trackPatternEnv`'s value -- exactly the
// shape needed to observe the ordering bug in the SUBSEQUENT
// `rewriteExpr(state, env, init)` call.
test "shadowing val's own initializer resolves the shadowed name against the OUTER binding, not its own not-yet-bound type (#6698)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): String {\n" + "  val x: Int = 1\n" +
    "  if true {\n" +
    "    val x: String = like(x) + \"!\"\n" +
    "  }\n" +
    "  \"done\"\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Int"), "like__Int specialised for the outer x inside the shadowing initializer")
  assertTrue(
    not hasFunc(res.file, "like__String"),
    "must not specialise against the shadowing val's own not-yet-bound type inside its own initializer"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6698 (LBVar variant): same ordering bug, `var` form, same binop-wrapped
// initializer to bypass `directCallEnvTE`'s bare-call fast path (see the
// `LBVal` test above for why a bare `like(x)` initializer doesn't
// discriminate the bug). A shadowing `var` whose initializer references the
// outer same-named binding must resolve against the OUTER type, not the
// not-yet-assigned `var`'s own declared type.
test "shadowing var's own initializer resolves the shadowed name against the OUTER binding, not its own not-yet-bound type (#6698)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): String {\n" + "  val x: Int = 1\n" +
    "  if true {\n" +
    "    var x: String = like(x) + \"!\"\n" +
    "  }\n" +
    "  \"done\"\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "like__Int specialised for the outer x inside the shadowing var's initializer"
  )
  assertTrue(
    not hasFunc(res.file, "like__String"),
    "must not specialise against the shadowing var's own not-yet-bound type inside its own initializer"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6666 residual (item 1): an UNTYPED lambda parameter has no positive type
// this compiler stage can recover (no bidirectional inference against the
// call site's expected function type -- see the `ELambda` arm's doc comment
// in `rewriteExpr`), so the body's `like(r)` call genuinely cannot
// specialise: the worst case must be "stays imprecise" (M0002, an honest
// compile-time diagnostic), never "silently wrong" (specialising against
// whatever type an outer same-named binding happens to carry, which need
// not match the lambda's real argument type at its call site at all).  This
// case's outer `r: Int` happens to share a type with what a full
// type-checker would infer for the untyped param, so `hasFunc` alone can't
// tell the fixed and buggy behaviour apart (both would produce `like__Int`
// somewhere) -- the diagnostic count is the real signal: the untyped
// param's OWN call site must raise M0002 (proving `r` was evicted, not
// silently resolved to the outer binding), while the call AFTER the lambda
// still resolves the genuinely-outer `r` correctly.
test "untyped lambda parameter shadowing an outer binding evicts it, so the body's generic call raises M0002 instead of silently resolving to the outer type (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(): Int {\n" + "  val r: Int = 1\n" +
    "  val f = { r -> like(r) }\n" +
    "  like(r)\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "the untyped param's own shadow must be evicted, leaving its body's like(r) call genuinely unresolvable -- M0002, not a silent (possibly wrong) resolution to the outer binding"
  )
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "the outer, genuinely-Int r after the lambda literal still specialises correctly"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
}

// #6666 residual (item 2, PConstructor ambiguous-owner branch): ZERO
// owner-matching candidates (here, an explicit qualifier `Other.Tag` that
// doesn't spell ANY in-scope case's real owner) used to be a silent no-op --
// the field pattern `x` was left completely untracked, so it kept
// whatever outer binding of the same name was already sitting in `env`
// instead of being evicted as an unresolvable field.  `A.Tag`'s real field
// type is `Int`, but with the bug, `like(x)` inside the arm resolves
// against the outer `val x: String` and wrongly specialises `like__String`
// -- a genuine miscompile, since the runtime value flowing through that
// field position is never actually a `String`.
test "PConstructor pattern with zero owner-matching candidates evicts its field bindings instead of leaking the outer type (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "union A { case Tag(x: Int) }\n" +
    "func caller(a: in A): Int {\n" +
    "  val x: String = \"outer\"\n" +
    "  match a {\n" +
    "    case Other.Tag(x) -> like(x)\n" +
    "  }\n" +
    "  0\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "x must be evicted so the arm's like(x) call is genuinely unresolvable -- M0002, not a silent wrong resolution"
  )
  assertTrue(
    not hasFunc(res.file, "like__String"),
    "must not specialise against the outer x's leaked type just because the qualifier's owner couldn't be resolved"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
}

// #6666 residual (item 2, PConstructor arity-mismatch): a pattern supplying
// MORE field args than the resolved case's own declared arity used to leave
// every args-index past that arity completely untouched by the binding
// loop's `fi < ctorDecl.params.count` guard -- the extra name kept whatever
// outer binding already existed instead of being evicted as unresolvable.
// `Tag` has exactly one field (`x: Int`); the pattern here supplies two
// (`x, y`), so `y` is the mismatched-arity extra.
test "PConstructor pattern arity exceeding the resolved case's own field count evicts the extra field bindings (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "union A { case Tag(x: Int) }\n" +
    "func caller(a: in A): Int {\n" +
    "  val y: String = \"outer\"\n" +
    "  match a {\n" +
    "    case Tag(x, y) -> like(y)\n" +
    "  }\n" +
    "  0\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "y must be evicted so the arm's like(y) call is genuinely unresolvable -- M0002, not a silent wrong resolution"
  )
  assertTrue(
    not hasFunc(res.file, "like__String"),
    "must not specialise against the outer y's leaked type just because the pattern's extra field has no real arity slot"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
}

// #6666 residual (item 2, PConstructor incomplete substitution): a
// scrutinee whose inferred type names the right owner but carries no (or
// too few) generic type arguments (`b: in Box` where `Box[T]` is generic)
// makes `unifyTE` unable to bind every one of the resolved case's own type
// parameters. Before this fix, an incomplete substitution left every field
// pattern completely untouched (no `else` on the `substIsComplete` check),
// so `x` kept whatever outer binding already existed instead of being
// evicted as unresolvable -- the same "worse than tracking nothing" class
// `substIsComplete` was already guarding against on the SUCCESS path.
test "PConstructor pattern with an incomplete generic substitution evicts its field bindings instead of leaking the outer type (#6666)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "union Box[T] { case Full(x: T) }\n" +
    "func caller(b: in Box): Int {\n" +
    "  val x: String = \"outer\"\n" +
    "  match b {\n" +
    "    case Full(x) -> like(x)\n" +
    "  }\n" +
    "  0\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "x must be evicted so the arm's like(x) call is genuinely unresolvable -- M0002, not a silent wrong resolution"
  )
  assertTrue(
    not hasFunc(res.file, "like__String"),
    "must not specialise against the outer x's leaked type just because Box's own type argument couldn't be resolved from the scrutinee"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
}

// #6743: `bindPatternEnvMono` had no arm for `PRecord` (record-destructuring
// `case Shape { n } -> …` patterns) at all -- it fell through to the
// catch-all `case _ -> {}` no-op, so a field binding that SHADOWS an outer
// generic-typed local left the outer entry sitting untouched in `env` for
// the whole arm body. `s: Shape` here carries a `Bool` field `n`, shadowing
// the outer `val n: String`; before the fix `like(n)` inside the arm
// resolved `n` against the STALE outer `String` (producing `like__String`
// from inside the arm, never `like__Bool`) -- a genuine silent miscompile,
// not merely a missed optimisation, since codegen would then bind the
// arm's real `Bool` value to a specialisation typed for `String`. The
// second `like(n)` after the match must still resolve against the outer
// `String` binding, proving the field binding doesn't leak past the arm
// either (mirrors #6633's sibling-arm-leak coverage for `PConstructor`).
test "record-destructuring pattern field binding shadows an outer binding and specialises against the field's own type, not the stale outer type (#6743)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "record Shape { n: Bool }\n" +
    "func caller(s: in Shape): String {\n" +
    "  val n: String = \"outer\"\n" +
    "  match s {\n" +
    "    case Shape { n } -> like(n)\n" +
    "  }\n" +
    "  like(n)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Bool"), "like__Bool specialised for the record field's own n")
  assertTrue(
    hasFunc(res.file, "like__String"),
    "like__String specialised for the outer n after the match -- must not still see the arm's leaked field binding"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6772: `rewriteBinding`'s `LBVal` arm routed every `val` pattern through
// `trackPatternEnv`, whose catch-all (`case _ -> ()`) is a no-op for every
// pattern kind besides `PBinding` -- so a destructuring `val (k, v) = …`
// neither tracked its element types NOR evicted a stale outer binding a
// shadowed element name left in `env`. Here `pairs[0]` resolves (via
// `List[(Int, Bool)]`'s own element type) to a REAL tuple type, so each
// element must be tracked with its own concrete type -- `k` (shadowing the
// outer `String` param) against `Int`, `v` against `Bool` -- not left
// pointing at the outer `String`.
test "val-destructuring tuple pattern tracks each element's own type and evicts a shadowed outer binding (#6772)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" +
    "func caller(k: in String, pairs: in List[(Int, Bool)]): Unit {\n" +
    "  val (k, v) = pairs[0]\n" +
    "  like(k)\n" +
    "  like(v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "like__Int"),
    "like__Int specialised for the tuple's first element, shadowing the outer String k"
  )
  assertTrue(hasFunc(res.file, "like__Bool"), "like__Bool specialised for the tuple's second element v")
  assertTrue(
    not hasFunc(res.file, "like__String"),
    "must not specialise against the outer (now-shadowed) String k -- the destructured k overrides/evicts it"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6772 (eviction-only case): when the tuple initializer's type can't be
// inferred at all (an unresolvable call), `bindPatternEnvMono`'s `PTuple`
// arm has no positive element type to track for either `k` or `v` -- but
// `k` still SHADOWS the outer `String` param and must be evicted regardless,
// the same "nothing positive to add, but still evict" contract every other
// binding form in this file (`for`, `catch`, lambda params, match arms)
// already honours. Before the fix, `env["k"]` silently stayed `String` and
// `like(k)` specialised against it instead of raising M0002.
test "val-destructuring tuple pattern evicts a shadowed outer binding even when the element types can't be inferred (#6772)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(k: in String): Int {\n" +
    "  val (k, v) = unknownPair()\n" +
    "  like(k)\n" +
    "  0\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "the destructured k must be evicted, leaving like(k) genuinely unresolvable -- M0002, not a silent resolution to the outer String"
  )
  assertTrue(not hasFunc(res.file, "like__String"), "must not specialise against the stale outer String k")
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
}

// #6773: `typeExprKey`/`valueExprKey` fed a qualified (multi-segment) type
// reference's segments straight through `pathSegsKey`'s dot-joined form into
// a mangled specialisation name (`like__Foo.Bar`). JVM/MSIL identifiers
// cannot contain `.`, so the declaration-side and call-site-side renderings
// of that same string could silently diverge downstream (JVMS 4.2.2 forces
// codegen to strip to the last segment when EMITTING the method, but the
// call site's `invokestatic` used the untouched dotted string) -- a
// guaranteed name mismatch. Sanitizing in `identSafePathKey` (the single
// place a qualified path becomes part of a mangled key) means both sides
// are built from the same already-dot-free string.
test "qualified (multi-segment) type argument produces a dot-free mangled specialisation name (#6773)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(v: in Foo.Bar): Foo.Bar {\n" +
    "  like(v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "like__Foo_Bar"),
    "qualified type argument's mangled specialisation name must sanitize '.' to '_' -- JVM/MSIL identifiers can't contain a dot"
  )
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6774: `indexExprToTypeArgMono`'s whitelist (primitive / record /
// interface) was missing `state.distinctDecls` and a union-type lookup
// entirely, so an explicit type application over a union type (`f[MyUnion]`)
// failed the whitelist, `convOk` became `false`, and the call fell through
// COMPLETELY UNCHANGED -- Phase 2 still erases the generic declaration,
// leaving a dangling reference with no diagnostic ever raised.
test "explicit type application over a union type specialises instead of silently failing (#6774)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" +
    "union Shape { case Circle(r: Float)\n  case Square(s: Float) }\n" +
    "func caller(sh: in Shape): Shape {\n" +
    "  like[Shape](sh)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Shape"), "like__Shape specialised for the explicit union type argument")
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics -- the explicit type application resolved cleanly")
}

// #6774: same gap for a same-package distinct/range-subtype decl -- also
// missing from the whitelist despite `state.distinctDecls` already existing
// on `MonoState` for an unrelated purpose (the `Type.from`/`Type.tryFrom`
// static-factory special case).
test "explicit type application over a distinct type specialises instead of silently failing (#6774)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "type Age = Int range 0 ..= 150\n" +
    "func caller(a: in Age): Age {\n" +
    "  like[Age](a)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Age"), "like__Age specialised for the explicit distinct-type argument")
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6774: a MULTI-segment (qualified) type argument (`f[Pkg.Type]`) failed
// `indexExprToTypeArgMono`'s single-segment-only gate outright -- unlike a
// bare name, a dotted path can never be a local variable reference, so it
// is unambiguously a type argument here; also exercises the #6773 mangled-
// name sanitisation together with the #6774 recognition fix in one call.
test "explicit type application over a qualified (multi-segment) type specialises instead of silently failing (#6774)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(v: in Foo.Bar): Foo.Bar {\n" +
    "  like[Foo.Bar](v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Foo_Bar"), "like__Foo_Bar specialised for the explicit qualified type argument")
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #6774: an explicit type application whose type argument genuinely cannot
// be resolved (not primitive/record/interface/distinct/union) used to fall
// through `indexExprToTypeArgMono`'s failure UNCHANGED with zero diagnostic
// -- Phase 2 still erases `like`, so the surviving call site became a
// dangling reference the emitter would choke on with no compile-time
// warning at all. It must now raise M0002 instead.
test "explicit type application whose type argument can't be resolved raises M0002 instead of silently leaving a dangling call (#6774)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(v: in Int): Int {\n" +
    "  like[NoSuchType](v)\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "an unresolvable single-segment type argument must raise M0002, not silently leave a dangling call to the erased generic"
  )
  assertTrue(not hasFunc(res.file, "like__NoSuchType"), "no specialisation produced for the unresolvable type argument")
}

// #7106: `isPrimitiveName`'s whitelist was missing `Unit`, so `f[Unit](x)`
// -- which parses as `ECall(EIndex(EPath([f]), [Unit]))`, never `ETypeApp`
// -- failed `indexExprToTypeArgMono`'s primitive check like the union/distinct
// gaps #6774 fixed, and fell through UNCHANGED with no diagnostic, leaving a
// dangling `EIndex` callee that crashed JVM codegen at emission time trying
// to lower `isOk`/`like` as a bare value reference.
test "explicit type application with a Unit type argument specialises instead of leaving a dangling EIndex (#7106)" {
  val src = "package P\n" + "func like[T](x: in T): T { x }\n" + "func caller(u: in Unit): Unit {\n" +
    "  like[Unit](u)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "like__Unit"), "like__Unit specialised for the explicit Unit type argument")
  assertTrue(not hasFunc(res.file, "like"), "generic like removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics -- the explicit type application resolved cleanly")
}

// #6775: `unifyLambdaArgTE`'s `case None ->` arm (an "unseedable" lambda
// parameter, whose substituted declared type still mentions an unbound type
// parameter) did NOTHING -- unlike the sibling `Some(sty)` arm, it never
// checked whether the parameter name SHADOWED an outer binding, so that
// outer entry stayed in `env` untouched. `lambdaBodyResultTE` (called right
// after, to infer the call's return-type unification) then silently read
// the STALE outer type instead of treating the name as genuinely
// unresolved -- here, the outer `val x: String` leaking into `T`'s
// inference for `mapOnly[T](f: (T) -> T): T`, producing a wrong CLOSED
// specialisation (`mapOnly__String`) even though nothing legitimately pins
// `T` to `String` (or to anything at all).
test "unifyLambdaArgTE evicts an unseedable lambda parameter's outer shadow instead of leaking it into the call's return-type inference (#6775)" {
  val src = "package P\n" + "func mapOnly[T](f: (T) -> T): T { 0 }\n" + "func caller(): Int {\n" +
    "  val x: String = \"outer\"\n" +
    "  mapOnly({ x -> x })\n" +
    "  0\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    not hasFunc(res.file, "mapOnly__String"),
    "the lambda parameter x's own type is unresolvable (nothing pins T); it must NOT be leaked from the outer, shadowed val x: String"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "with the outer x's stale type correctly evicted, T is genuinely unresolvable -- M0002, not a silently WRONG closed specialisation"
  )
}

// The first `case v is T -> ...` arm's pattern, when `e` is a trailing
// `EMatch` expression -- `None` for any other shape.  Mirrors the file's
// own `lastStmtExprInFunc` navigation style; used by the #6776 test below
// to inspect a SPECIALISED function's own body for the type-test pattern's
// (substituted, or not) annotation.
func matchArmTypeTestName(e: in Expr): Option[String] {
  match e.kind {
    case EMatch(_, arms) -> {
      if arms.count == 0 {
        None
      } else {
        match arms[0].pattern.kind {
          case PTypeTest(_, ty) -> match ty.kind {
            case TRef(path) -> if path.segments.count > 0 {
              Some(value = path.segments[path.segments.count - 1])
            } else {
              None
            }
            case _ -> None
          }
          case _ -> None
        }
      }
    }
    case _ -> None
  }
}

// #6776: `substTypesStmt`'s `SFor` arm and `substTypesExpr`'s `EMatch` arm
// passed `pat`/`arm.pattern` through UNCHANGED, so `PatternKind`'s one
// TypeExpr-bearing shape (`PTypeTest(inner, ty)` -- the `case v is T -> …`
// runtime type-test form) never got substituted when `specializeFunc`
// rewrote a generic function's own body. A specialised copy whose body
// matches on its OWN type parameter (`case v is T -> …`) therefore kept the
// unsubstituted generic `T` literally in the specialised output -- this
// file's own header claims the pass rewrites "every TypeExpr annotation
// reachable from the body", so this was a real gap in that claim.
test "match-arm type-test pattern annotation is substituted into a specialised function's own body, not left as the unsubstituted generic parameter (#6776)" {
  val src = "package P\n" + "func describe[T](x: in Object): String {\n" + "  match x {\n" +
    "    case v is T -> \"yes\"\n" +
    "    case _ -> \"no\"\n" +
    "  }\n" +
    "}\n" +
    "func caller(): String {\n" +
    "  describe[Int](3)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "describe__Int"), "describe__Int specialised for the explicit Int type argument")
  match lastStmtExprInFunc(res.file, "describe__Int") {
    case Some(e) -> {
      val tn = match matchArmTypeTestName(e) { case Some(n) -> n; case None -> "<missing>" }
      assertEqual(
        tn,
        "Int",
        "specialised body's `case v is T ->` arm must be rewritten to `case v is Int ->`, not left as the generic T"
      )
    }
    case None -> assertTrue(false, "describe__Int should have a trailing match expression")
  }
  assertTrue(not hasFunc(res.file, "describe"), "generic describe removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// ─────────────────────────────────────────────────────────────────────────────
// #5970: the Object-defaulted fallback specialisation for an IMPORTED
// generic must not be emitted when it would crash at runtime against a real,
// differently-instantiated argument. `getRes()` — a call through a
// FUNCTION-TYPED PARAMETER — is the file's own documented "still falls
// through to un-specialised" inference gap (see the header comment above
// `package Lyric.Mono`): `inferReturnFromName` looks the callee up in
// `state.funcDecls` by bare name, and a parameter is never registered there,
// so it returns `None` exactly like the real #5970 repros (an untracked
// `File.writeText` return, a match-bound `Dictionary` in #5422) — a
// genuinely OPAQUE argument, not merely one mono hasn't gotten around to
// tracking yet. `ResLike[T, E]`'s shape mirrors `Std.Core.Result` closely
// enough to reproduce the crash: a real `ResLike<Int, String>` instance
// passed where an `Object`-defaulted `isOkLike3__Object__Object` expects
// `ResLike<Object, Object>` can never structurally match either `match` arm
// (a closed `isinst` against the wrong instantiation) — `M0004` must fire
// instead of emitting that specialisation.
test "opaque argument to an imported generic with a Result-shaped param raises M0004 instead of an Object-defaulted specialisation that would crash (#5970)" {
  val callerSrc = "package Caller\n" +
    "func caller(getRes: in () -> ResLike[Int, String]): Bool { isOkLike3(getRes()) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk2(v: T)\n case MkErr2(e: E) }\n" +
    "pub func isOkLike3[T, E](r: in ResLike[T, E]): Bool { match r { case MkOk2(x) -> true\n case _ -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertFalse(
    hasFunc(res.file, "isOkLike3__Object__Object"),
    "must not emit the Object-defaulted specialisation -- its match arms could never accept a real ResLike[Int, String] argument"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0004"),
    1,
    "an opaque argument against a Result-shaped param must raise M0004 instead of silently crashing at runtime"
  )
}

// Same opaque source, routed through an intermediate LOCAL BINDING first
// (`val m = getRes()`) instead of a direct call argument -- exercises
// `inferReturnFromName`'s mirror of the same guard (`hasOpaqueErasureUnsafeGenericParam`
// gating its own Object-defaulting fallback), confirming the binding is not
// left carrying a phantom `ResLike[Object, Object]` type that a later call
// would trust.
test "opaque binding fed into an imported generic with a Result-shaped param raises M0004 (#5970)" {
  val callerSrc = "package Caller\n" + "func caller(getRes: in () -> ResLike[Int, String]): Bool {\n" +
    "  val m = getRes()\n" +
    "  isOkLike3(m)\n" +
    "}\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk2(v: T)\n case MkErr2(e: E) }\n" +
    "pub func isOkLike3[T, E](r: in ResLike[T, E]): Bool { match r { case MkOk2(x) -> true\n case _ -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertFalse(
    hasFunc(res.file, "isOkLike3__Object__Object"),
    "the binding's own type could not be tracked either -- must not emit the crashing Object-defaulted specialisation"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0004"),
    1,
    "the untracked binding's use must raise M0004, not silently specialise against a phantom instantiation"
  )
}

// Negative: the SAME opaque-argument shape against a `slice[T]`-parametered
// imported generic (the `map`/`filter`-over-a-`List` idiom, #6141's reverted
// diagnostic false positive) must keep specialising with the Object default
// exactly as before -- `slice`/`Array` lower to a real CLR/JVM array, and
// reference-type array covariance means an `Object[]`-typed parameter
// genuinely tolerates any real reference-typed array argument. Confirms
// #5970's fix is scoped to erasure-UNSAFE shapes and does not regress this
// legitimate, pervasive usage.
test "opaque argument to an imported generic with a slice-shaped param is the internal M0002, not M0004 (#5970, D384)" {
  val callerSrc = "package Caller\n" + "func caller(getXs: in () -> slice[Int]): Unit { val r = firstLike(getXs()) }\n"
  val libSrc = "package Lib\n" + "pub func firstLike[T](xs: in slice[T]): T { xs[0] }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertFalse(
    hasFunc(res.file, "firstLike__Object"),
    "the Object default no longer applies, even to the erasure-safe slice shape"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    1,
    "the unpinned T is the internal M0002 (the checker reports T0224 in the pipeline)"
  )
  assertEqualInt(diagCountCode(res.diagnostics, "M0004"), 0, "no M0004 for the erasure-safe slice shape")
}

// #6940: a slice NESTED as a type argument INSIDE an already erasure-unsafe
// generic (`ResLike[slice[T], String]`, mirroring the pervasive
// `Result[slice[...], ...]` idiom in `http_hpack.l`/`directory.l`/`tls.l`)
// must NOT inherit the top-level array-covariance exemption that makes a
// bare `slice[T]` parameter safe (the preceding test). Array covariance only
// makes `Object[]` accept a real `Foo[]` when the array IS the parameter's
// own static type -- it does not make `ResLike<Object[], String>` accept a
// real `ResLike<Int[], String>`, since closed generic types are invariant
// over ALL of their type arguments on both MSIL and JVM. Before the fix,
// `typeArgOccursUnsafely`'s fallback re-applied the top-level exemption to
// this nested slice (via `typeExprUnsafeUnderErasure`'s `TSlice` arm), so
// `found` stayed `false` and `firstOkLike__Object` was wrongly emitted --
// reproducing the #5970 `InvalidCastException`/"match not exhaustive" crash
// class one level of nesting away from the shapes the other tests cover.
test "opaque argument to an imported generic with a Result[slice[T], String]-shaped param raises M0004 (nested slice, #6940)" {
  val callerSrc = "package Caller\n" +
    "func caller(getRes: in () -> ResLike[slice[Int], String]): Bool { firstOkLike(getRes()) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T, E] { case MkOk2(v: T)\n case MkErr2(e: E) }\n" +
    "pub func firstOkLike[T](r: in ResLike[slice[T], String]): Bool { match r { case MkOk2(_) -> true\n case MkErr2(_) -> false } }\n"
  val callerPr = parse(callerSrc)
  val libPr = parse(libSrc)
  val res = monoFileWithImports(callerPr.file, genericsAndUnionCtors(libPr.file))
  assertFalse(
    hasFunc(res.file, "firstOkLike__Object"),
    "must not emit the Object-defaulted specialisation -- a real ResLike<Int[], String> is not ResLike<Object[], String> under generic invariance"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0004"),
    1,
    "an opaque argument against a Result[slice[T], String]-shaped param must raise M0004, not silently specialise against a phantom instantiation"
  )
}

// D-progress-947: a type parameter that argument inference leaves unbound is
// taken from the type the call's position expects.  The two tests above keep
// their calls in an unannotated `val` so nothing is expected there.
test "an unbound type parameter is inferred from the enclosing return type" {
  val callerSrc = "package Caller\n" + "func caller(getXs: in () -> slice[Int]): Int { firstLike(getXs()) }\n"
  val libSrc = "package Lib\n" + "pub func firstLike[T](xs: in slice[T]): T { xs[0] }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertTrue(hasFunc(res.file, "firstLike__Int"), "T pinned by the caller's return type")
}

test "a return-only type parameter is inferred from a binding annotation" {
  val callerSrc = "package Caller\n" + "func caller(): Int { val b: Pair[Int] = empty()\n 0 }\n"
  val libSrc = "package Lib\n" + "pub record Pair[T] { n: Int }\n" + "pub func empty[T](): Pair[T] { Pair(n = 0) }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertTrue(hasFunc(res.file, "empty__Int"), "T pinned by the binding annotation")
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 0, "no M0002")
}

// A generic call passed to another generic's argument takes its type
// arguments from the outer call's expected type when the outer call's other
// arguments bind nothing: `keyed("k", paragraph("p"))` in a `View[Msg]`
// position specialised `paragraph` at `Object`, and the `View[Object]` it
// built failed with `ArrayTypeMismatchException` when stored in a
// `List[View[Msg]]` on dotnet.  The type parameter shares its name with the
// caller's union, as `Ui.Widgets`' `Msg` does.
test "a nested generic argument is inferred from the outer call's expected type" {
  val callerSrc = "package Caller\n" + "union Msg { case Other }\n" +
    "func caller(): Unit { val o: View[Msg] = keyed(\"k\", paragraph(\"p\"))\n" +
    " val kids: List[View[Msg]] = newList()\n kids.add(keyed(\"j\", keyed(\"k\", paragraph(\"q\")))) }\n"
  val libSrc = "package Lib\n" + "pub union View[Msg] { case Text(value: String)\n case Empty }\n" +
    "pub func paragraph[Msg](s: in String): View[Msg] { Text(value = s) }\n" +
    "pub func keyed[Msg](key: in String, v: in View[Msg]): View[Msg] { v }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertTrue(hasFunc(res.file, "keyed__Msg"), "keyed pinned by the binding annotation")
  assertTrue(hasFunc(res.file, "paragraph__Msg"), "paragraph pinned through keyed's expected type")
  assertFalse(hasFunc(res.file, "paragraph__Object"), "no Object-defaulted paragraph")
  assertFalse(hasFunc(res.file, "keyed__Object"), "no Object-defaulted keyed")
}

test "a qualified generic head unifies with the declaring package's bare spelling" {
  val callerSrc = "package Caller\n" + "import Lib\n" + "func caller(xs: in List[Lib.Node[Int]]): Int { count(xs) }\n"
  val libSrc = "package Lib\n" + "pub union Node[T] { case Leaf(v: T) }\n" +
    "pub func count[T](xs: in List[Node[T]]): Int { xs.count }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertTrue(hasFunc(res.file, "count__Int"), "Lib.Node[Int] binds T = Int against Node[T]")
}

test "a function reference argument binds a generic's type parameters (D-progress-951)" {
  val callerSrc = "package Caller\n" + "func pick(x: in Int): String { \"s\" }\n" +
    "func caller(xs: in List[Int]): Unit { val r = apply(pick, xs) }\n"
  val libSrc = "package Lib\n" + "pub func apply[A, B](f: (A) -> B, xs: in List[A]): List[B] { newList() }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertTrue(hasFunc(res.file, "apply__Int__String"), "A and B bound from the function reference")
}

test "an Object default under a function-typed generic result raises M0004 (D-progress-951)" {
  val callerSrc = "package Caller\n" + "func caller(xs: in List[Int]): Unit { val r = firstOk(mystery(), xs) }\n"
  val libSrc = "package Lib\n" + "pub union ResLike[T] { case Yes(v: T)\n case No }\n" +
    "pub func firstOk[A, T](f: (A) -> ResLike[T], xs: in List[A]): Bool { true }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertFalse(hasFunc(res.file, "firstOk__Int__Object"), "no Object-defaulted specialisation")
  assertTrue(diagCountCode(res.diagnostics, "M0004") > 0, "M0004 for the unsafe function-typed shape")
}

test "a nullary union case argument binds a type parameter as a value, not a function reference" {
  val callerSrc = "package Caller\n" + "union Msg { case Go\n case Stop }\n" +
    "func caller(): Unit { val r = wrap(Go) }\n"
  val libSrc = "package Lib\n" + "pub func wrap[M](m: in M): List[M] { newList() }\n"
  val callerFile = parse(callerSrc).file
  // The bridges feed every bundle package's case constructors, the caller's own included.
  val feed = genericsAndUnionCtors(parse(libSrc).file)
  val own = unionCtorInferenceDecls(callerFile.items)
  var i = 0
  while i < own.count {
    feed.add(own[i])
    i = i + 1
  }
  val res = monoFileWithImports(callerFile, feed)
  assertTrue(hasFunc(res.file, "wrap__Msg"), "M bound to Msg")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6968: `rewriteExpr`'s call-site walk treated `ERange`/`EForall`/`EExists`
// as leaves, the same gap D-progress-904 fixed for the weaver's own
// `rewriteExpr` (#6833/#6863) — a generic call site inside a range bound or
// a `forall(...)`/`exists(...)` binder's `where`/body never got rewritten to
// its specialised name, leaving a dangling reference to a generic Phase 2
// erases.
// ─────────────────────────────────────────────────────────────────────────────
test "generic call site inside a range bound is rewritten (#6968)" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func caller(): Int {\n" + "  var total = 0\n" +
    "  for i in 0 .. id(5) {\n" +
    "    total = total + i\n" +
    "  }\n" +
    "  total\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "id__Int"), "id__Int specialisation emitted for a range-bound call site")
  assertTrue(not hasFunc(res.file, "id"), "generic id removed from output")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// `requires:`/`ensures:` clauses survive contract elaboration as literal
// `EForall`/`EExists` nodes wrapped inside the elaborator's inserted
// `assert(...)` statements (the elaborator recurses into `whereExpr`/`body`
// but preserves the quantifier node itself — see
// `contract_elaborator/elaborator.l`'s own `EForall`/`EExists` arms), so a
// generic call inside a quantifier's `where`/body reaches mono's
// `rewriteExpr` the same way a plain function-body call does. Runs
// `elaborateFile` before `monoFile`, mirroring `pipeCheckAndMono`'s real
// pipeline order, so this is the actually-reachable shape rather than a
// synthetic one.
// #6968 made mono follow generic calls into a quantifier's `where` clause
// and body, because the elaborated assert used to carry the quantifier to
// codegen.  Since #7228 the elaborator drops every `and`-conjunct that
// contains a quantifier (it cannot be evaluated at runtime), so nothing is
// left to specialise and no unspecialised generic call can reach codegen.
test "a generic call inside a requires: forall(...) where clause leaves nothing to specialise (#6968, #7228)" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func caller(n: in Int): Int\n" +
    "  requires: forall(i: Int) where i < id(10) implies i >= 0\n" +
    "{ n }\n"
  val pr = parse(src)
  val elaborated = elaborateFile(pr.file)
  val res = monoFile(elaborated)
  assertTrue(not hasFunc(res.file, "id__Int"), "the quantified conjunct is dropped before mono")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

test "a generic call next to an ensures: exists(...) conjunct is still specialised (#6968, #7228)" {
  val src = "package P\n" + "func id[T](x: in T): T { x }\n" + "func caller(n: in Int): Int\n" +
    "  ensures: id(n) == n and exists(i: Int) id(n) > 0\n" +
    "{ n }\n"
  val pr = parse(src)
  val elaborated = elaborateFile(pr.file)
  val res = monoFile(elaborated)
  assertTrue(hasFunc(res.file, "id__Int"), "id__Int specialisation emitted for the kept conjunct")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

// #7161/#7210: `substTypesExpr` treated `EForall`/`EExists` as leaves, so a
// quantifier binder typed with the generic's own parameter kept the open `T`
// in the specialised copy.
func firstQuantBinderPath(file: in SourceFile, name: in String): String {
  match lastStmtExprInFunc(file, name) {
    case None -> "<none>"
    case Some(e) -> match e.kind {
      case EForall(bs, _, _, _) -> quantBinderTy(bs)
      case EExists(bs, _, _, _) -> quantBinderTy(bs)
      case _ -> "<none>"
    }
  }
}

func quantBinderTy(bs: in List[PropertyBinder]): String {
  match bs[0].ty.kind {
    case TRef(p) -> p.segments[0]
    case _ -> "<other>"
  }
}

test "a quantifier binder typed with the generic parameter is substituted (#7161, #7210)" {
  val src = "package P\n" + "func f[T](x: in T): Bool {\n" + "  forall(i: T) true\n" + "}\n" +
    "func g[T](x: in T): Bool {\n" +
    "  exists(i: T) true\n" +
    "}\n" +
    "func caller(): Bool { f(1) and g(2) }\n"
  val res = runMono(src)
  assertEqual(firstQuantBinderPath(res.file, "f__Int"), "Int", "forall binder type substituted")
  assertEqual(firstQuantBinderPath(res.file, "g__Int"), "Int", "exists binder type substituted")
}

// ─────────────────────────────────────────────────────────────────────────────
// #6891: `indexExprToTypeArgMono`'s single-segment-name whitelist recognised
// primitives, records, interfaces, distinct types, and unions as legitimate
// explicit type arguments, but not `extern type` decls -- a generic call
// instantiated with an explicit type argument that names an `extern type`
// (e.g. an SDK client type used as a `ConcurrentHashMap` value type) fell
// through as an unresolvable index expression, leaving a dangling reference
// to a generic Phase 2 erases with no diagnostic ever raised.
// ─────────────────────────────────────────────────────────────────────────────
test "generic call with an explicit extern-type type argument monomorphises (#6891)" {
  val src = "package P\n" + "extern type JMap[K, V] = \"java.util.HashMap\"\n" +
    "@externTarget(\"java.util.HashMap.<init>\")\n" +
    "func newJMap[K, V](): JMap[K, V] = ()\n" +
    "extern type JClient = \"com.example.Client\"\n" +
    "func caller(): JMap[String, JClient] { newJMap[String, JClient]() }\n"
  val res = runMono(src)
  assertTrue(
    hasFunc(res.file, "newJMap__String__JClient"),
    "specialisation emitted for an explicit extern-type type argument"
  )
  assertEqualInt(
    diagCountCode(res.diagnostics, "M0002"),
    0,
    "no dangling-reference M0002 for a call site whose type argument names an extern type"
  )
}

func recordMethodBodyHasCall(file: in SourceFile, recName: in String, callee: in String): Bool {
  for it in file.items {
    match it.kind {
      case IRecord(d) -> if d.name == recName {
        for m in d.members {
          match m {
            case RMFunc(fn) -> match fn.body {
              case Some(fb) -> match fb {
                case FBExpr(be) -> match callFnBareName(be) {
                  case Some(n) -> if n == callee { return true }
                  case None -> ()
                }
                case _ -> ()
              }
              case None -> ()
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  false
}

test "a generic call inside a record method is specialised (#8271, #8370)" {
  val src = "package P\n" + "func ident[A](x: in A): A = x\n" + "record Box {\n" + "  v: Int\n" +
    "  func echo(self: in Box): Int = ident(self.v)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "ident__Int"), "ident__Int specialisation emitted for a record method call")
  assertTrue(recordMethodBodyHasCall(res.file, "Box", "ident__Int"), "the method calls the specialisation")
}

func recordHasMethodNamed(file: in SourceFile, recName: in String, methodName: in String): Bool {
  for it in file.items {
    match it.kind {
      case IRecord(d) -> if d.name == recName {
        for m in d.members {
          match m {
            case RMFunc(fn) -> if fn.name == methodName { return true }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  false
}

test "a generic call at a generic record's own type parameter becomes a method of the record (#8271, #8370)" {
  val src = "package P\n" + "func ident[A](x: in A): A = x\n" + "record Box[T] {\n" + "  v: T\n" +
    "  func echo(self: in Box[T]): T = ident(self.v)\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
  assertTrue(not hasFunc(res.file, "ident__T"), "no top-level specialisation over the record's T")
  assertTrue(recordHasMethodNamed(res.file, "Box", "__spec_Box_ident__T"), "the specialisation is a method of Box")
}

test "a record method written without a receiver still gets one, so its call is specialised (#8271)" {
  val src = "package P\n" + "func ident[A](x: in A): A = x\n" + "record Box[T] {\n" + "  v: T\n" +
    "  func plain(x: in T): T = ident(x)\n" +
    "}\n"
  val res = runMono(src)
  assertTrue(
    recordHasMethodNamed(res.file, "Box", "__spec_Box_ident__T"),
    "the parser injects `self`, so the member specialisation is reachable"
  )
}

test "a generic call in a generic protected type's member becomes a function of the type (#8271)" {
  val src = "package P\n" + "func ident[A](x: in A): A = x\n" + "protected type Cell[T] {\n" + "  var value: T\n" +
    "  entry set(v: in T): Unit { value = ident(v) }\n" +
    "}\n"
  val res = runMono(src)
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
  assertTrue(not hasFunc(res.file, "ident__T"), "no top-level specialisation over the type's T")
  var found = false
  for it in res.file.items {
    match it.kind {
      case IProtected(d) -> {
        for m in d.members {
          match m {
            case PMFunc(fn) -> if fn.name == "__spec_Cell_ident__T" { found = true }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  assertTrue(found, "the specialisation is a function of Cell")
}

test "an enclosing type parameter as an explicit type argument is substituted (#8280)" {
  val src = "package P\n" + "func firstOf[T](xs: in array[2, T], k: in Int): T { xs[k] }\n" +
    "func t3[T](x: in T, y: in T): T { firstOf[T]([x, y], 0) }\n" +
    "func caller(): Int { t3(4, 5) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "t3__Int"), "t3 specialised")
  assertTrue(hasFunc(res.file, "firstOf__Int"), "firstOf specialised at the substituted T")
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 0, "no dangling-reference M0002")
}

test "a generic argument is inferred from a protected entry's result (#7531)" {
  val src = "package P\n" + "func noneOf[T](o: in Option[T]): Bool = true\n" + "protected type Slot {\n" +
    "  var v: Int = 0\n" +
    "  entry put(x: in Int): Option[Int] {\n" +
    "    v = x\n" +
    "    Some(value = x)\n" +
    "  }\n" +
    "  func peek(): Option[Int] { Some(value = v) }\n" +
    "}\n" +
    "func caller(s: in Slot): Bool { noneOf(s.put(1)) and noneOf(s.peek()) }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "noneOf__Int"), "noneOf specialised at Int from the entry and function results")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

test "generic call with an explicit enum, opaque or protected type argument monomorphises (#7162)" {
  val src = "package P\n" + "enum Color {\n  case Red\n  case Blue\n}\n" + "opaque type Handle { n: Int }\n" +
    "protected type Counter {\n  var n: Int = 0\n}\n" +
    "func zero[T](): Int { 0 }\n" +
    "func caller(): Int { zero[Color]() + zero[Handle]() + zero[Counter]() }\n"
  val res = runMono(src)
  assertTrue(hasFunc(res.file, "zero__Color"), "enum type argument specialised")
  assertTrue(hasFunc(res.file, "zero__Handle"), "opaque type argument specialised")
  assertTrue(hasFunc(res.file, "zero__Counter"), "protected type argument specialised")
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 0, "no dangling-reference M0002")
}

test "a generic call inside a protected member specialises with the protected fields in scope (D-progress-965)" {
  val callerSrc = "package Caller\n" + "protected type Table {\n" + "  var rows: List[Int] = newList()\n" +
    "  func firstRow(): Int {\n" +
    "    return firstLike(rows)\n" +
    "  }\n" +
    "}\n"
  val libSrc = "package Lib\n" + "pub func firstLike[T](xs: in List[T]): T { xs[0] }\n"
  val res = monoFileWithImports(parse(callerSrc).file, genericsAndUnionCtors(parse(libSrc).file))
  assertTrue(hasFunc(res.file, "firstLike__Int"), "T bound from the protected field's type")
}

// Mono binds a type parameter to the wider numeric type only as the checker
// does (D-progress-969): when the narrower binding came from a bare `T`
// parameter, in either parameter order. Two container-pinned bindings keep
// the first (#7366, #7370).
test "widened type parameter binding follows the checker's bare-T rule" {
  val bareFirst = "package P\n" + "func pick[T](d: in T, r: in Option[T]): T { d }\n" +
    "func big(): Option[Long] { None }\n" +
    "func caller(): Long { pick(0, big()) }\n"
  val r1 = runMono(bareFirst)
  assertTrue(hasFunc(r1.file, "pick__Long"), "bare T first: specialised at Long")
  assertTrue(not hasFunc(r1.file, "pick__Int"), "bare T first: no Int specialisation")
  val bareLast = "package P\n" + "func pick[T](r: in Option[T], d: in T): T { d }\n" +
    "func big(): Option[Long] { None }\n" +
    "func caller(): Long { pick(big(), 0) }\n"
  assertTrue(hasFunc(runMono(bareLast).file, "pick__Long"), "bare T last: specialised at Long")
  val bothPinned = "package P\n" + "func both[T](a: in Option[T], b: in Option[T]): Int { 0 }\n" +
    "func small(): Option[Int] { None }\n" +
    "func big(): Option[Long] { None }\n" +
    "func caller(): Int { both(small(), big()) }\n"
  val r3 = runMono(bothPinned)
  assertTrue(hasFunc(r3.file, "both__Int"), "two container bindings: the first is kept")
  assertTrue(not hasFunc(r3.file, "both__Long"), "two container bindings: no widening")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7466: a generic call on `result` in an `ensures:` clause.  The elaborator
// binds `result` to a synthetic `__lyric_result_<n>` local annotated with the
// declared return type, so the call's type argument is inferred from it even
// when the returned expression (an `if` over `Some`/`None`) says nothing
// about it.  Elaborate-then-mono, as in `pipeCheckAndMono`.
// ─────────────────────────────────────────────────────────────────────────────
func optLibGenerics(): List[FunctionDecl] {
  val libSrc = "package Lib\n" + "pub union Opt[T] { case Som(value: T)\n case Non }\n" +
    "pub func isSom[T](o: in Opt[T]): Bool { match o { case Som(_) -> true\n case _ -> false } }\n" +
    "pub func isNon[T](o: in Opt[T]): Bool { match o { case Non -> true\n case _ -> false } }\n" +
    "pub func orElse[T](o: in Opt[T], d: in T): T { match o { case Som(v) -> v\n case _ -> d } }\n"
  genericsAndUnionCtors(parse(libSrc).file)
}

func elaborateAndMonoWithOpt(callerSrc: in String): MonoResult {
  monoFileWithImports(elaborateFile(parse(callerSrc).file), optLibGenerics())
}

test "ensures: isSome(result) / isNone(result) infer T from the declared return type (#7466)" {
  val src = "package Caller\n" + "func first(s: in String): Opt[Char]\n" +
    "  ensures: (s.length > 0 and isSom(result)) or (s.length == 0 and isNon(result))\n" +
    "{ if s.length > 0 { Som(value = s[0]) } else { Non } }\n"
  val res = elaborateAndMonoWithOpt(src)
  assertTrue(hasFunc(res.file, "isSom__Char"), "isSom specialised at Char from `result`")
  assertTrue(hasFunc(res.file, "isNon__Char"), "isNon specialised at Char from `result`")
  assertEqualInt(diagCountCode(res.diagnostics, "M0004"), 0, "no M0004 for a generic call on `result`")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

test "ensures: on `result` bound by an early `return` infers T (#7466)" {
  val src = "package Caller\n" + "func pick(n: in Int): Opt[Int]\n" +
    "  ensures: isNon(result) or orElse(result, 0) > 0\n" +
    "{\n" +
    "  if n <= 0 {\n" +
    "    return Non\n" +
    "  }\n" +
    "  Som(value = n)\n" +
    "}\n"
  val res = elaborateAndMonoWithOpt(src)
  assertTrue(hasFunc(res.file, "isNon__Int"), "isNon specialised at Int")
  assertTrue(hasFunc(res.file, "orElse__Int"), "orElse specialised at Int")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

test "requires: and old(...) generic calls infer T from parameter types (#7466)" {
  val src = "package Caller\n" + "func bump(o: in Opt[Long]): Long\n" + "  requires: isSom(o)\n" +
    "  ensures: isSom(old(o)) and result > 0i64\n" +
    "{ orElse(o, 0i64) + 1i64 }\n"
  val res = elaborateAndMonoWithOpt(src)
  assertTrue(hasFunc(res.file, "isSom__Long"), "isSom specialised at Long from the parameter and its old() snapshot")
  assertTrue(hasFunc(res.file, "orElse__Long"), "orElse specialised at Long")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

test "a protected entry's ensures: on `result` infers T (#7466)" {
  val src = "package Caller\n" + "protected type Slot {\n" + "  var held: Opt[Int]\n" + "  entry take(): Opt[Int]\n" +
    "    ensures: isSom(result) or isNon(held)\n" +
    "  {\n" +
    "    held\n" +
    "  }\n" +
    "}\n"
  val res = elaborateAndMonoWithOpt(src)
  assertTrue(hasFunc(res.file, "isSom__Int"), "isSom specialised at Int from the entry's `result`")
  assertTrue(hasFunc(res.file, "isNon__Int"), "isNon specialised at Int from the protected field")
  assertEqualInt(res.diagnostics.count, 0, "no mono diagnostics")
}

test "a same-file generic on `result` in ensures: specialises without M0002 (#7466)" {
  val src = "package P\n" + "union Box[T] { case Full(v: T)\n case Empty }\n" +
    "func isFull[T](b: in Box[T]): Bool { match b { case Full(_) -> true\n case _ -> false } }\n" +
    "func make(n: in Int): Box[String]\n" +
    "  ensures: isFull(result) or n <= 0\n" +
    "{ if n > 0 { Full(v = \"x\") } else { Empty } }\n"
  val res = monoFile(elaborateFile(parse(src).file))
  assertTrue(hasFunc(res.file, "isFull__String"), "isFull specialised at String")
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 0, "no dangling-reference M0002")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7842: re-checking specialisations whose type arguments mention UInt/ULong
// ─────────────────────────────────────────────────────────────────────────────
func recheckOf(
  src: in String, specs: in List[UnsignedSpecRequest], diags: in List[Diagnostic]
): Map[String, Map[String, ArgConversionSite]] {
  val noPkgs: List[ImportedPackage] = newList()
  val noGen: List[FunctionDecl] = newList()
  recheckUnsignedSpecs(specs, parse(src).file, noPkgs, noGen, false, diags)
}

val showSrc: String = "package P\nfunc showOf[T](x: in T): String = \"\${x}\"\nfunc f(): String { showOf(4000000000u32) }\n"

test "a UInt specialisation is reported and re-checked (#7842)" {
  val mr = runMono(showSrc)
  assertEqualInt(mr.unsignedSpecs.count, 1, "showOf__UInt is reported")
  val diags: List[Diagnostic] = newList()
  val sites = recheckOf(showSrc, mr.unsignedSpecs, diags)
  assertEqualInt(diags.count, 0, "it re-checks cleanly")
  match mapGet(sites, mr.unsignedSpecs[0].specName) {
    case Some(m) -> assertEqualInt(m.count, 1, "the interpolated T is an unsigned operand")
    case None -> assertTrue(false, "sites for the specialisation")
  }
}

test "M0007 when the specialised body does not type-check (#7842)" {
  val src = "package P\nfunc asText[T](x: in T): String {\n  val s: String = x\n  s\n}\nfunc f(): String { asText(4000000000u32) }\n"
  val mr = runMono(src)
  assertEqualInt(mr.unsignedSpecs.count, 1, "asText__UInt is reported")
  val diags: List[Diagnostic] = newList()
  val sites = recheckOf(src, mr.unsignedSpecs, diags)
  assertEqualInt(diags.count, 1, "one diagnostic")
  assertEqual(diags[0].code, "M0007", "M0007")
  assertTrue(
    Str.contains(
      diags[0].message,
      "cannot specialise 'asText__UInt': with its type arguments substituted the body does not type-check (T0060"
    ),
    "message: " + diags[0].message
  )
  assertEqualInt(sites.count, 0, "no sites for a specialisation that failed")
}

test "M0007 when the declaring package is not available (#7842)" {
  val mr = runMono(showSrc)
  val req = mr.unsignedSpecs[0]
  val moved: List[UnsignedSpecRequest] = newList()
  moved.add(
    UnsignedSpecRequest(
      specName = req.specName,
      originPkg = "Missing.Pkg",
      specDecl = req.specDecl,
      subst = req.subst,
      valueSubst = req.valueSubst,
      callSpan = req.callSpan
    )
  )
  val diags: List[Diagnostic] = newList()
  val sites = recheckOf(showSrc, moved, diags)
  assertEqualInt(diags.count, 1, "one diagnostic")
  assertEqual(diags[0].code, "M0007", "M0007")
  assertTrue(
    Str.contains(diags[0].message, "package 'Missing.Pkg', which declares the generic, is not available"),
    "message: " + diags[0].message
  )
  assertEqualInt(sites.count, 0, "no sites")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7996, #8017: operators on a type parameter bounded by `Add`, `Compare`, ...
// ─────────────────────────────────────────────────────────────────────────────
val opSrc: String = "package P\n" + "type Score = Int derives Add, Compare\n" + "@derive(Add)\nrecord V2 { x: Int\n y: Int }\n" + "func sum2[T](a: in T, b: in T): T where T: Add { a + b }\n" + "func big[T](a: in T, b: in T): Bool where T: Compare { a > b }\n" + "func onScore(a: in Score, b: in Score): Score { sum2(a, b) }\n" + "func onV2(a: in V2, b: in V2): V2 { sum2(a, b) }\n" + "func onScoreCmp(a: in Score, b: in Score): Bool { big(a, b) }\n" + "func onInt(a: in Int, b: in Int): Int { sum2(a, b) }\n" + "func onIntCmp(a: in Int, b: in Int): Bool { big(a, b) }\n"

func opBoundSpecs(mr: in MonoResult): List[UnsignedSpecRequest] {
  val flagged: List[UnsignedSpecRequest] = newList()
  for ss in mr.structSpecs {
    if ss.opBound {
      flagged.add(ss)
    }
  }
  flagged
}

test "a specialisation binding an operator-bounded parameter to a named type is flagged (#7996)" {
  val mr = runMono(opSrc)
  val flagged = opBoundSpecs(mr)
  assertEqualInt(flagged.count, 3, "sum2 at Score, sum2 at V2, big at Score")
  for ss in mr.structSpecs {
    assertTrue(not Str.contains(ss.specName, "__Int"), "a scalar primitive is not flagged: " + ss.specName)
  }
}

test "an operator-bounded generic at a non-integer scalar needs no re-check (#7996)" {
  val src = "package P\nfunc sum2[T](a: in T, b: in T): T where T: Add { a + b }\nfunc f(a: in Double, b: in Double): Double { sum2(a, b) }\nfunc g(a: in String, b: in String): String { sum2(a, b) }\nfunc c[T](a: in T, b: in T): Bool where T: Compare { a < b }\nfunc h(a: in Int, b: in Int): Bool { c(a, b) }\n"
  val mr = runMono(src)
  assertEqualInt(mr.structSpecs.count, 0, "no struct specialisation")
  assertEqualInt(mr.unsignedSpecs.count, 0, "no unsigned specialisation")
}

test "an Add, Sub or Mul bound at an overflow-checked integer type is re-checked (#8532)" {
  val src = "package P\nfunc sum2[T](a: in T, b: in T): T where T: Add { a + b }\nfunc f(a: in Int, b: in Int): Int { sum2(a, b) }\nfunc g(a: in Byte, b: in Byte): Byte { sum2(a, b) }\n"
  val mr = runMono(src)
  assertEqualInt(mr.structSpecs.count, 0, "no struct specialisation")
  assertEqualInt(mr.unsignedSpecs.count, 2, "Int and Byte are re-checked")
}

test "re-checking an operator-bounded specialisation records the operators it holds (#7996)" {
  val mr = runMono(opSrc)
  val flagged = opBoundSpecs(mr)
  val diags: List[Diagnostic] = newList()
  val noPkgs: List[ImportedPackage] = newList()
  val noGen: List[FunctionDecl] = newList()
  val acc: Map[String, SpecArraySites] = newMap()
  val checked = recheckSpecs(flagged, parse(opSrc).file, noPkgs, noGen, false, diags, None, acc)
  assertEqualInt(diags.count, 0, "every specialisation re-checks cleanly")
  assertEqualInt(checked.count, 3, "three specialisations re-checked")
  var distinct = 0
  var records = 0
  for k in mapKeys(acc) {
    match mapGet(acc, k) {
      case Some(sa) -> {
        distinct = distinct + sa.distinctOps.count
        records = records + sa.recordArith.count
      }
      case None -> ()
    }
  }
  assertEqualInt(distinct, 2, "Score's + and > are distinct-type operator sites")
  assertEqualInt(records, 1, "V2's + is a record arithmetic site")
}

// #8562: an explicit alias type argument (`sum2[Count](1, 2)`) is resolved to
// the alias's target before the specialisation key is built, as an inferred
// alias argument already was, so no M0002 and the `Int` specialisation is
// emitted.
test "an explicit alias type argument specialises on the alias target (#8562)" {
  val src = "package P\nalias Count = Int\nfunc sum2[T](a: in T, b: in T): T { a }\nfunc caller(): Int { sum2[Count](1, 2) }\n"
  val pr = parse(src)
  val resolved = TAR.resolveAliasesInFile(BFR.collectFuncAliasTargets(pr.file), pr.file)
  val res = monoFile(resolved)
  assertEqualInt(diagCountCode(res.diagnostics, "M0002"), 0, "no M0002 for the alias argument")
  assertTrue(hasFunc(res.file, "sum2__Int"), "sum2__Int specialisation emitted for sum2[Count]")
}

func funcNamesWithPrefix(file: in SourceFile, prefix: in String): List[String] {
  val names: List[String] = newList()
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if decl.name.startsWith(prefix) { names.add(decl.name) }
      case _ -> ()
    }
  }
  names
}

// A non-generic function overloaded with a generic one of the same name: a call only the generic overload can
// take (`gen("a")`, the String does not fit `gen(x: Int)`) is specialised from the generic one, and a call both
// fit (`gen(5)`) still binds the non-generic one, which fills the fewest defaults (#9444).
test "a call only the generic overload of a mixed overload set takes is specialised from it (#9444)" {
  val src = "package App\nfunc gen(x: in Int): Int { 77 }\nfunc gen[T](x: in T, y: in Int = 1): Int { y * 100 }\nfunc main(): Int {\n  val a = gen(\"a\")\n  val b = gen(5)\n  a + b\n}\n"
  val res = runMono(src)
  val specs = funcNamesWithPrefix(res.file, "gen__o1")
  assertTrue(specs.count > 0, "gen(\"a\") is specialised from the generic overload")
  for sp in specs {
    assertTrue(sp.contains("String"), "the generic overload is specialised at String only: " + sp)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Specialisation names carry each type argument's whole package path (#9879)
// ─────────────────────────────────────────────────────────────────────────────
func pathTypeRef(segs: in List[String]): TypeExpr {
  TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = syntheticSpan())), span = syntheticSpan())
}

func segsOf3(a: in String, b: in String, c: in String): List[String] {
  val segs: List[String] = newList()
  segs.add(a)
  segs.add(b)
  segs.add(c)
  segs
}

func spanAtOffset(offset: in Int): Span {
  Span(
    startPos = Position(offset = offset, line = 9, column = offset + 1),
    endPos = Position(offset = offset + 3, line = 9, column = offset + 4)
  )
}

// Two types of one short name in two packages, named by their whole paths, get two specialisations.
test "specialisation name carries the whole package path" {
  val src = "package P\n" + "func box[T](x: in T): Int { 0 }\n" + "func caller(): Int { 0 }\n"
  val pr = parse(src)
  val ta: List[TypeArg] = newList()
  ta.add(TAType(ty = pathTypeRef(segsOf3("Same", "A", "Msg"))))
  val tb: List[TypeArg] = newList()
  tb.add(TAType(ty = pathTypeRef(segsOf3("Same", "B", "Msg"))))
  val both = Expr(
    kind = EBlock(
      block = Block(
        statements = [
          Statement(
            kind = SExpr(expr = synthTypeAppCall("box", ta, newList())),
            span = syntheticSpan()
          ),
          Statement(
            kind = SExpr(expr = synthTypeAppCall("box", tb, newList())),
            span = syntheticSpan()
          )
        ],
        span = syntheticSpan()
      )
    ),
    span = syntheticSpan()
  )
  val res = monoFile(replaceCallerBody(pr.file, "caller", both))
  assertTrue(hasFunc(res.file, "box__Same_A_Msg"), "box__Same_A_Msg")
  assertTrue(hasFunc(res.file, "box__Same_B_Msg"), "box__Same_B_Msg")
  assertEqualInt(countFuncsWithPrefix(res.file, "box__"), 2, "one copy per type, not one shared copy")
}

// A type argument this pass infers from a constructor call written through an import alias (`A.Msg(...)`) is spelled
// `Msg`; the type the checker resolved for the call replaces it, so the copy is named by the whole path.
test "specialisation name takes the checker's whole-path type argument" {
  val src = "package P\n" + "record Msg { n: Int }\n" + "func box[T](x: in T): Int { 0 }\n" +
    "func caller(): Int { 0 }\n"
  val pr = parse(src)
  val calleeSpan = spanAtOffset(40)
  val ctorArgs: List[CallArg] = newList()
  ctorArgs.add(CANamed(name = "n", value = litIntExpr(1i64), span = syntheticSpan()))
  val ctor = Expr(kind = ECall(fn = pathExpr("Msg"), args = ctorArgs), span = spanAtOffset(44))
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = ctor))
  val callee = Expr(
    kind = EPath(path = ModulePath(segments = singletonStr("box"), span = calleeSpan)),
    span = calleeSpan
  )
  val call = Expr(kind = ECall(fn = callee, args = args), span = spanAtOffset(40))
  val patched = replaceCallerBody(pr.file, "caller", call)

  val plain = monoFile(patched)
  assertTrue(hasFunc(plain.file, "box__Msg"), "without a checker site the inferred spelling names the copy")

  val sites: Map[String, GenericCallTypeArgsSite] = newMap()
  val targs: List[TypeExpr] = newList()
  targs.add(pathTypeRef(segsOf3("Same", "A", "Msg")))
  sites.add(
    recordCopySiteKey(calleeSpan),
    GenericCallTypeArgsSite(
      typeParams = singletonStr("T"),
      typeArgs = targs,
      rendered = "Same.A.Msg",
      conflicting = false,
      mentionsVars = false
    )
  )
  val noImports: List[FunctionDecl] = newList()
  val noIfaces: List[InterfaceDecl] = newList()
  val noRecs: List[RecordDecl] = newList()
  val res = monoFileWithLambdaTypes(
    patched,
    noImports,
    noIfaces,
    noRecs,
    newMap(),
    newMap(),
    sites,
    newMap(),
    newMap(),
    newMap()
  )
  assertTrue(hasFunc(res.file, "box__Same_A_Msg"), "the checker's whole-path argument names the copy")
  assertTrue(not hasFunc(res.file, "box__Msg"), "no copy under the short name")
}

func singletonStr(v: in String): List[String] {
  val xs: List[String] = newList()
  xs.add(v)
  xs
}

// The checker and mono keep their own copies of the operator marker names (neither package can share the other's
// helper), so a marker added to one list alone would silently disagree.
test "the operator marker lists of the checker and mono agree" {
  val ops: List[BinOp] = newList()
  ops.add(BAdd)
  ops.add(BSub)
  ops.add(BMul)
  ops.add(BDiv)
  ops.add(BMod)
  ops.add(BLt)
  ops.add(BLte)
  ops.add(BGt)
  ops.add(BGte)
  ops.add(BAnd)
  ops.add(BOr)
  ops.add(BXor)
  ops.add(BEq)
  ops.add(BNeq)
  ops.add(BCoalesce)
  ops.add(BImplies)
  val fromChecker: Map[String, Bool] = newMap()
  for op in ops {
    val m = operatorMarker(op)
    if m.length > 0 {
      fromChecker.add(m, true)
      assertTrue(isOperatorMarker(m), "mono knows the checker's marker " + m)
    }
  }
  val candidates = ["Add", "Sub", "Mul", "Div", "Mod", "Compare", "Equals", "Hash", "Default", "Plain", "Show", "Shape"]
  for name in candidates {
    assertTrue(
      isOperatorMarker(name) == fromChecker.containsKey(name),
      "mono and the checker agree on whether " + name + " is an operator marker"
    )
  }
}
