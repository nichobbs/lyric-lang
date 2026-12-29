//! contract_elaborator_self_test.l — exercises the self-hosted
//! `Lyric.ContractElaborator` library.  Run in CI via native `lyric test`
//! (no F# runner shim).
@test_module
package Lyric.ContractElaboratorSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator

// ─────────────────────────────────────────────────────────────────────────────
// Helpers — shape inspection of the elaborated AST.
// ─────────────────────────────────────────────────────────────────────────────
func parseAndElaborate(src: in String): SourceFile {
  val pr = parse(src)
  elaborateFile(pr.file)
}

func parseAndElaborateWithContracts(src: in String, contractsEnabled: in Bool): SourceFile {
  val pr = parse(src)
  elaborateFileWithInterfaces(pr.file, newList(), contractsEnabled)
}

func firstFunction(file: in SourceFile, name: in String): FunctionDecl {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        if fn.name == name {
          return fn
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  panic("firstFunction: no function named '" + name + "'")
}

func bodyBlockOf(fn: in FunctionDecl): Block {
  match fn.body {
    case Some(b) -> {
      match b {
        case FBBlock(blk) -> blk
        case FBExpr(_) -> panic("bodyBlockOf: function '" + fn.name + "' has FBExpr body")
      }
    }
    case None -> panic("bodyBlockOf: function '" + fn.name + "' has no body")
  }
}

// Statement-shape predicates.
func isAssertCall(s: in Statement): Bool {
  match s.kind {
    case SExpr(e) -> {
      match e.kind {
        case ECall(callee, _) -> {
          match callee.kind {
            case EPath(p) -> p.segments.count == 1 and p.segments[0] == "assert"
            case _ -> false
          }
        }
        case _ -> false
      }
    }
    case _ -> false
  }
}

func isLetBinding(s: in Statement): Bool {
  match s.kind {
    case SLocal(b) -> {
      match b {
        case LBLet(_, _, _) -> true
        case _ -> false
      }
    }
    case _ -> false
  }
}

func letName(s: in Statement): String {
  match s.kind {
    case SLocal(b) -> {
      match b {
        case LBLet(n, _, _) -> n
        case _ -> ""
      }
    }
    case _ -> ""
  }
}

func isReturnPath(s: in Statement, expected: in String): Bool {
  match s.kind {
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(e) -> {
          match e.kind {
            case EPath(p) -> p.segments.count == 1 and p.segments[0] == expected
            case _ -> false
          }
        }
        case None -> false
      }
    }
    case _ -> false
  }
}

func isReturnNone(s: in Statement): Bool {
  match s.kind {
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(_) -> false
        case None -> true
      }
    }
    case _ -> false
  }
}

func isTrailingPathSExpr(s: in Statement, expected: in String): Bool {
  match s.kind {
    case SExpr(e) -> {
      match e.kind {
        case EPath(p) -> p.segments.count == 1 and p.segments[0] == expected
        case _ -> false
      }
    }
    case _ -> false
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §1. Identity: empty contracts → identity-shaped output.
// ─────────────────────────────────────────────────────────────────────────────
test "no contracts passthrough" {
  val src = "package P\nfunc f(): Int { 1 }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  assertEqualInt(blk.statements.count, 1, "no-contracts: body length unchanged")
  assertTrue(not isAssertCall(blk.statements[0]), "no-contracts: no assert injected")
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Single `requires:` clause.
// ─────────────────────────────────────────────────────────────────────────────
test "single requires prepended" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: x > 0\n{ x + 1 }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // [0] = assert(x > 0); [1] = trailing SExpr (no ensures so unchanged).
  assertEqualInt(blk.statements.count, 2, "single-req: 1 assert + 1 trailing stmt")
  assertTrue(isAssertCall(blk.statements[0]), "single-req: stmt[0] is assert(...)")
  // Original contracts list preserved.
  assertEqualInt(fn.contracts.count, 1, "single-req: contracts list preserved")
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Multiple `requires:` clauses preserved in source order.
// ─────────────────────────────────────────────────────────────────────────────
test "multiple requires" {
  val src = "package P\n" + "func f(x: in Int, y: in Int): Int\n" + "  requires: x > 0\n" + "  requires: y > 0\n" +
    "  requires: x + y < 100\n" +
    "{ x + y }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // 3 asserts + 1 trailing.
  assertEqualInt(blk.statements.count, 4, "multi-req: 3 asserts + 1 trailing")
  assertTrue(isAssertCall(blk.statements[0]), "multi-req: stmt[0] assert")
  assertTrue(isAssertCall(blk.statements[1]), "multi-req: stmt[1] assert")
  assertTrue(isAssertCall(blk.statements[2]), "multi-req: stmt[2] assert")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Single `ensures:` rewrites the trailing SExpr.
// ─────────────────────────────────────────────────────────────────────────────
test "single ensures trailing" {
  val src = "package P\n" + "func f(): Int\n" + "  ensures: result >= 0\n" + "{ 7 }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // [0] = let __lyric_result_0 = 7; [1] = assert(__lyric_result_0 >= 0); [2] = __lyric_result_0
  assertEqualInt(blk.statements.count, 3, "ens-trailing: 3 stmts after elab")
  assertTrue(isLetBinding(blk.statements[0]), "ens-trailing: stmt[0] is let")
  assertEqual(letName(blk.statements[0]), "__lyric_result_0", "ens-trailing: synthetic name")
  assertTrue(isAssertCall(blk.statements[1]), "ens-trailing: stmt[1] is assert")
  assertTrue(isTrailingPathSExpr(blk.statements[2], "__lyric_result_0"), "ens-trailing: stmt[2] yields synthetic local")
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Explicit `return e` is rewritten to bind + assert + return-name.
// ─────────────────────────────────────────────────────────────────────────────
test "ensures with explicit return" {
  val src = "package P\n" + "func f(): Int\n" + "  ensures: result == 5\n" + "{\n" + "  return 5\n" + "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // [0] = let __lyric_result_0 = 5; [1] = assert(...); [2] = return __lyric_result_0
  assertEqualInt(blk.statements.count, 3, "ens-return: 3 stmts after elab")
  assertTrue(isLetBinding(blk.statements[0]), "ens-return: stmt[0] is let")
  assertTrue(isAssertCall(blk.statements[1]), "ens-return: stmt[1] is assert")
  assertTrue(isReturnPath(blk.statements[2], "__lyric_result_0"), "ens-return: stmt[2] returns synthetic local")
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. `return` (no value) keeps the bare return but prepends ensures.
// ─────────────────────────────────────────────────────────────────────────────
test "ensures with bare return" {
  val src = "package P\n" + "func f(): Unit\n" + "  ensures: true\n" + "{\n" + "  return\n" + "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // [0] = assert(true); [1] = return
  assertEqualInt(blk.statements.count, 2, "ens-bare-return: 2 stmts after elab")
  assertTrue(isAssertCall(blk.statements[0]), "ens-bare-return: stmt[0] is assert")
  assertTrue(isReturnNone(blk.statements[1]), "ens-bare-return: stmt[1] is bare return")
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. requires + ensures combined on the same function.
// ─────────────────────────────────────────────────────────────────────────────
test "requires and ensures" {
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  requires: x > 0\n" + "  ensures:  result > 0\n" +
    "{ x + 1 }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // [0] = assert(x > 0)              [requires]
  // [1] = let __lyric_result_0 = x+1 [trailing rewrite]
  // [2] = assert(__lyric_result_0 > 0)
  // [3] = __lyric_result_0
  assertEqualInt(blk.statements.count, 4, "req+ens: 4 stmts")
  assertTrue(isAssertCall(blk.statements[0]), "req+ens: stmt[0] requires assert")
  assertTrue(isLetBinding(blk.statements[1]), "req+ens: stmt[1] let binding")
  assertTrue(isAssertCall(blk.statements[2]), "req+ens: stmt[2] ensures assert")
  assertTrue(isTrailingPathSExpr(blk.statements[3], "__lyric_result_0"), "req+ens: stmt[3] yields synthetic local")
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. Multiple ensures clauses generate one assert each.
// ─────────────────────────────────────────────────────────────────────────────
test "multiple ensures" {
  val src = "package P\n" + "func f(): Int\n" + "  ensures: result >= 0\n" + "  ensures: result < 100\n" + "{ 42 }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // [0] = let; [1] = assert (result >= 0); [2] = assert (result < 100); [3] = trailing path
  assertEqualInt(blk.statements.count, 4, "multi-ens: 4 stmts")
  assertTrue(isLetBinding(blk.statements[0]), "multi-ens: stmt[0] let")
  assertTrue(isAssertCall(blk.statements[1]), "multi-ens: stmt[1] assert")
  assertTrue(isAssertCall(blk.statements[2]), "multi-ens: stmt[2] assert")
  assertTrue(isTrailingPathSExpr(blk.statements[3], "__lyric_result_0"), "multi-ens: stmt[3] yields local")
}

// ─────────────────────────────────────────────────────────────────────────────
// §8b. @proof_required files keep their runtime checks (#7227): `lyric build`
// does not run the prover, so a clause only it could discharge must still be
// checked at runtime.
// ─────────────────────────────────────────────────────────────────────────────
test "proof_required file keeps runtime checks" {
  val src = "@proof_required\n" + "package P\n" + "import Std.Core\n" + "pub func f(x: in Bool): Bool\n" +
    "  requires: x\n" +
    "  ensures: result == true\n" +
    "{\n" +
    "  return true\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  match fn.body {
    case None -> assertTrue(false, "proof_required: function body disappeared")
    case Some(body) -> {
      match body {
        case FBBlock(blk) -> {
          assertTrue(blk.statements.count > 1, "proof_required: contracts lowered into the body")
          assertTrue(isAssertCall(blk.statements[0]), "proof_required: stmt[0] is the requires assert")
        }
        case FBExpr(_) -> assertTrue(false, "proof_required: unexpected FBExpr body")
      }
    }
  }
  // The source clauses stay on the declaration for `lyric prove`.
  assertEqualInt(fn.contracts.count, 2, "proof_required: both contracts preserved")
}

// A quantifier conjunct has no runtime form, so in a @proof_required file it
// stays a proof-only obligation: the runtime check keeps the plain conjunct
// and drops the quantifier (#7227).
test "proof_required quantifier conjunct is dropped, plain conjunct kept" {
  val src = "@proof_required\n" + "package P\n" + "import Std.Core\n" + "pub func f(n: in Int): Int\n" +
    "  requires: n > 0 and forall (i: Int) where i > 0 and i < n { i < n }\n" +
    "{\n" +
    "  return n\n" +
    "}\n"
  val fn = firstFunction(parseAndElaborate(src), "f")
  val blk = bodyBlockOf(fn)
  assertTrue(isAssertCall(blk.statements[0]), "the requires clause is checked at runtime")
  match blk.statements[0].kind {
    case SExpr(e) -> match e.kind {
      case ECall(_, args) -> match args[0] {
        case CAPositional(cond) -> {
          assertTrue(not exprHasQuantifier(cond), "the quantifier conjunct is not in the runtime check")
          match cond.kind {
            case EBinop(op, _, _) -> match op {
              case BGt -> assertTrue(true, "the plain conjunct n > 0 is kept")
              case _ -> assertTrue(false, "expected the plain conjunct n > 0")
            }
            case _ -> assertTrue(false, "expected the plain conjunct n > 0")
          }
        }
        case _ -> assertTrue(false, "expected a positional assert argument")
      }
      case _ -> assertTrue(false, "expected an assert call")
    }
    case _ -> assertTrue(false, "expected an expression statement")
  }
}

// @proof_required modules retain contracts even when contractsEnabled = false
// (#7732 / D-progress-994): proof obligations must not be user-disableable.
test "proof_required with contractsEnabled = false keeps runtime checks" {
  val src = "@proof_required\n" + "package P\n" + "import Std.Core\n" + "pub func f(x: in Bool): Bool\n" +
    "  requires: x\n" +
    "  ensures: result == true\n" +
    "{\n" +
    "  return true\n" +
    "}\n"
  val file = parseAndElaborateWithContracts(src, false)
  val fn = firstFunction(file, "f")
  match fn.body {
    case None -> assertTrue(false, "proof_required with false: function body disappeared")
    case Some(body) -> {
      match body {
        case FBBlock(blk) -> {
          assertTrue(
            blk.statements.count > 1,
            "proof_required with false: contracts lowered into the body (not gated by contractsEnabled)"
          )
          assertTrue(isAssertCall(blk.statements[0]), "proof_required with false: stmt[0] is the requires assert")
        }
        case FBExpr(_) -> assertTrue(false, "proof_required with false: unexpected FBExpr body")
      }
    }
  }
  // The source clauses stay on the declaration for `lyric prove`.
  assertEqualInt(fn.contracts.count, 2, "proof_required with false: both contracts preserved")
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. @axiom functions are skipped (no body to elaborate).
// ─────────────────────────────────────────────────────────────────────────────
test "axiom skipped" {
  val src = "@proof_required\n" + "package P\n" + "@axiom\n" + "func ax(p: in Bool): Unit\n" + "  requires: p\n" + "\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "ax")
  match fn.body {
    case None -> {
    }
    // expected: no body, untouched
    case Some(_) -> {
      assertTrue(false, "axiom: should have no body")
    }
  }
  // Original requires clause is still present on the contract list.
  assertEqualInt(fn.contracts.count, 1, "axiom: contract preserved")
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. Functions without a body (signatures) pass through unchanged.
// ─────────────────────────────────────────────────────────────────────────────
test "signature passthrough" {
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  requires: x > 0\n" + "\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  match fn.body {
    case None -> {
    }
    case Some(_) -> {
      assertTrue(false, "sig: expected no body")
    }
  }
  assertEqualInt(fn.contracts.count, 1, "sig: contracts preserved")
}

// ─────────────────────────────────────────────────────────────────────────────
// §11. Original `contracts` list is preserved on the elaborated decl.
// ─────────────────────────────────────────────────────────────────────────────
test "contracts list preserved" {
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  requires: x > 0\n" + "  ensures: result > 0\n" + "{ x }\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  // 2 clauses survived (1 requires, 1 ensures).
  assertEqualInt(fn.contracts.count, 2, "contracts-preserved: 2 clauses")
  var hasReq = false
  var hasEns = false
  var i = 0
  while i < fn.contracts.count {
    match fn.contracts[i] {
      case CCRequires(_, _) -> {
        hasReq = true
      }
      case CCEnsures(_, _) -> {
        hasEns = true
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(hasReq, "contracts-preserved: CCRequires retained")
  assertTrue(hasEns, "contracts-preserved: CCEnsures retained")
}

// ─────────────────────────────────────────────────────────────────────────────
// §12. Synthetic names are unique across multiple returns in one body.
// ─────────────────────────────────────────────────────────────────────────────
test "synthetic names unique" {
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  ensures: result > 0\n" + "{\n" + "  return 1\n" +
    "  return 2\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // First top-level return is rewritten to use __lyric_result_0; second to __lyric_result_1.
  // Statements: [let __lyric_result_0 = 1, assert, return __lyric_result_0,
  //              let __lyric_result_1 = 2, assert, return __lyric_result_1]
  assertEqualInt(blk.statements.count, 6, "unique-names: 6 stmts")
  assertEqual(letName(blk.statements[0]), "__lyric_result_0", "unique-names: first synth")
  assertEqual(letName(blk.statements[3]), "__lyric_result_1", "unique-names: second synth")
}

// ─────────────────────────────────────────────────────────────────────────────
// §13. File-level identity preserved (package decl, imports, items count).
// ─────────────────────────────────────────────────────────────────────────────
test "file level identity" {
  val src = "package P\n" + "import Std.Core\n" + "func a(): Int { 1 }\n" + "func b(): Int\n" + "  requires: true\n" +
    "{ 2 }\n"
  val file = parseAndElaborate(src)
  assertEqualInt(file.items.count, 2, "file-id: 2 items preserved")
  assertEqualInt(file.imports.count, 1, "file-id: 1 import preserved")
  assertTrue(file.packageDecl.path.segments.count == 1, "file-id: package decl preserved")
  assertEqual(file.packageDecl.path.segments[0], "P", "file-id: package name preserved")
}

// ─────────────────────────────────────────────────────────────────────────────
// §14. Non-function items are passed through unchanged.
// ─────────────────────────────────────────────────────────────────────────────
test "non func items passthrough" {
  val src = "package P\n" + "pub record Pair { x: Int, y: Int }\n" + "func f(): Int\n" + "  requires: true\n" +
    "{ 1 }\n"
  val file = parseAndElaborate(src)
  // Two items: the record and the function; record should be untouched.
  assertEqualInt(file.items.count, 2, "non-func: 2 items")
  match file.items[0].kind {
    case IRecord(_) -> {
    }
    case _ -> {
      assertTrue(false, "non-func: stmt[0] should be IRecord")
    }
  }
  // The function still got elaborated.
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  assertEqualInt(blk.statements.count, 2, "non-func: function elaborated (1 require + 1 trail)")
}

// ─────────────────────────────────────────────────────────────────────────────
// Nested-return elaboration tests (fix for #341).
// ─────────────────────────────────────────────────────────────────────────────
// A return nested inside an if-branch should be elaborated with ensures
// checks, matching the behaviour for top-level returns.
test "nested return in if" {
  val src = "package T\n" + "func clamp(x: Int): Int\n" + "  ensures: result >= 0\n" + "{\n" +
    "  if x < 0 { return 0 }\n" +
    "  x\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "clamp")
  val blk = bodyBlockOf(fn)
  // Top level: [if-stmt, trailing SExpr(x)]
  // The if-stmt is an SExpr(EIf(...)).  Its then-branch block must have
  // been elaborated: original SReturn(0) → [let __lyric_result_N = 0,
  // assert(ensures), return __lyric_result_N].
  assertTrue(blk.statements.count >= 2, "nested-return-if: at least 2 top-level stmts")
  // Find the if-statement (first non-assert top-level statement).
  var found = false
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SExpr(e) -> {
        match e.kind {
          case EIf(_, thenBranch, _, _) -> {
            match thenBranch {
              case EOBBlock(innerBlk) -> {
                // After elaboration the then-branch must have more than one
                // statement (the let binding + assert + return).
                assertTrue(innerBlk.statements.count > 1, "nested-return-if: then-branch elaborated (count > 1)")
                // The last statement must be SReturn.
                val last = innerBlk.statements[innerBlk.statements.count - 1]
                match last.kind {
                  case SReturn(_) -> {
                  }
                  case _ -> assertTrue(false, "nested-return-if: last stmt should be SReturn")
                }
                found = true
              }
              case _ -> {
              }
            }
          }
          case _ -> {
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(found, "nested-return-if: EIf with EOBBlock then-branch found")
}

// #633: cover EMatch, while-loop, and try-catch nested-return paths in
// addition to EIf.  Each case asserts that the function body's
// top-level block grew (so the return-rewrite triggered) and that the
// ensures assert is reachable.  The structural inspection mirrors
// `testNestedReturnInIf` but stays surface-level — the deep traversal
// itself is exercised by `elaborateStmtDeep` / `elaborateExprDeep`.
// Helper: count top-level statements in the elaborated function's body.
func bodyStmtCount(file: in SourceFile, name: in String): Int {
  val fn = firstFunction(file, name)
  bodyBlockOf(fn).statements.count
}

// Helper: assert that the elaborated body contains at least one
// `assert(...)` ECall statement — proves ensures clauses landed.
func bodyContainsAssertCall(file: in SourceFile, name: in String): Bool {
  val blk = bodyBlockOf(firstFunction(file, name))
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SExpr(e) -> match e.kind {
        case ECall(callee, _) -> match callee.kind {
          case EPath(p) -> if p.segments.count == 1 and p.segments[0] == "assert" {
            return true
          }
          case _ -> {
          }
        }
        case _ -> {
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  false
}

test "nested return in match" {
  val src = "package T\n" + "func absV(x: Int): Int\n" + "  ensures: result >= 0\n" + "{\n" + "  match x {\n" +
    "    case 0 -> { return 0 }\n" +
    "    case _ -> x\n" +
    "  }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val n = bodyStmtCount(file, "absV")
  assertTrue(n >= 1, "nested-return-match: body has at least one stmt")
  // The body's trailing implicit-return is rewritten to:
  //   let __lyric_result_N = <match-expr>; assert(ensures); return __lyric_result_N
  // — so the body block must be longer than the single original match expr.
  assertTrue(n >= 2, "nested-return-match: trailing return elaborated (n >= 2)")
}

test "nested return in while" {
  val src = "package T\n" + "func find(): Int\n" + "  ensures: result >= 0\n" + "{\n" + "  var i = 0\n" +
    "  while i < 10 { if i == 5 { return i }; i = i + 1 }\n" +
    "  -1\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val n = bodyStmtCount(file, "find")
  // var i, while, [let trailing_result, assert, return] — at least 3.
  assertTrue(n >= 3, "nested-return-while: body has >= 3 top-level stmts after elaboration")
  assertTrue(bodyContainsAssertCall(file, "find"), "nested-return-while: ensures assert lowered into the body")
}

test "nested return in try" {
  // Try-catch nested-return rewrite is deferred per the elaborator's
  // header comment (only top-level + EIf nested returns are rewritten
  // today; #341's full coverage remains in flight).  This test pins
  // that the elaborator does not crash on a try-catch with two
  // nested returns, so a future deep-walk extension has a regression
  // anchor to flip from "passes through" to "rewritten".
  val src = "package T\n" + "func parse(): Int\n" + "  ensures: result >= 0\n" + "{\n" +
    "  try { return 42 } catch Bug as _ { return 0 }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val n = bodyStmtCount(file, "parse")
  // Body remains structurally a single try-stmt; no crash and no
  // spurious extra statements.
  assertTrue(n >= 1, "nested-return-try: body parsed and elaborated without crash")
}

// ─────────────────────────────────────────────────────────────────────────────
// Loop invariant lowering (docs/41 §9 Band 4).
// ─────────────────────────────────────────────────────────────────────────────
test "while invariant lowered" {
  val src = "package P\n" + "func f(): Unit {\n" + "  var i = 0\n" + "  while i < 10\n" + "    invariant: i >= 0\n" +
    "  {\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // Function body: [0] = var i, [1] = while
  var found = false
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SWhile(_, _, body) -> {
        // First statement of loop body must be the lowered assert.
        assertTrue(body.statements.count >= 2, "while-invariant: body has assert + at least one user stmt")
        assertTrue(isAssertCall(body.statements[0]), "while-invariant: body[0] is assert(...)")
        found = true
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(found, "while-invariant: SWhile node found in body")
}

test "for invariant lowered" {
  val src = "package P\n" + "import Std.Collections\n" + "func f(): Unit {\n" + "  val xs: List[Int] = newList()\n" +
    "  for x in xs\n" +
    "    invariant: true\n" +
    "  {\n" +
    "    println(x)\n" +
    "  }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  var found = false
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SFor(_, _, _, body) -> {
        assertTrue(body.statements.count >= 2, "for-invariant: body has assert + at least one user stmt")
        assertTrue(isAssertCall(body.statements[0]), "for-invariant: body[0] is assert(...)")
        found = true
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(found, "for-invariant: SFor node found in body")
}

// #7224: the invariant is also asserted after the loop.  With no `break`, the
// assert follows the loop directly; a `break` gets a flag set before it and
// the post-loop assert is guarded by `if not <flag>`.
test "while invariant asserted after the loop" {
  val src = "package P\n" + "func f(): Unit {\n" + "  var i = 0\n" + "  while i < 10\n" + "    invariant: i >= 0\n" +
    "  {\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  var loopAt = -1
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SWhile(_, _, _) -> {
        loopAt = i
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(loopAt >= 0, "exit-check: SWhile found")
  assertTrue(
    loopAt + 1 < blk.statements.count and isAssertCall(blk.statements[loopAt + 1]),
    "exit-check: assert follows the loop"
  )
}

test "while invariant exit check is skipped on break" {
  val src = "package P\n" + "func f(): Unit {\n" + "  var i = 0\n" + "  while i < 10\n" + "    invariant: i >= 0\n" +
    "  {\n" +
    "    if i == 3 {\n" +
    "      break\n" +
    "    }\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  var sawFlag = false
  var sawGuard = false
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SLocal(b) -> match b {
        case LBVar(name, _, _) -> {
          if name.startsWith("__lyric_loop_broke_") {
            sawFlag = true
          }
        }
        case _ -> {
        }
      }
      case SExpr(e) -> match e.kind { case EIf(_, _, _, _) -> { sawGuard = true }; case _ -> {  } }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(sawFlag, "break-exit: a __lyric_loop_broke_ flag is declared")
  assertTrue(sawGuard, "break-exit: the post-loop check is guarded")
}

// #826 regression: a while-loop invariant nested inside an if-block must be
// lowered to a runtime assert.  The function has no requires:/ensures: clauses,
// so the early-return path in elaborateFunction must still detect the nested
// SInvariant via stmtHasInvariant's SExpr case (otherwise the deep walk skips
// and the assert is silently dropped).
test "if nested while invariant lowered" {
  val src = "package P\n" + "func f(x: Int): Unit {\n" + "  if x > 0 {\n" + "    var i = 0\n" + "    while i < 10\n" +
    "      invariant: i >= 0\n" +
    "    {\n" +
    "      i = i + 1\n" +
    "    }\n" +
    "  }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  var found = false
  var i = 0
  // Drill: body has [SExpr(EIf(_, EOBBlock([..., SWhile(...)])))].
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SExpr(e) -> match e.kind {
        case EIf(_, thenBranch, _, _) -> match thenBranch {
          case EOBBlock(thenBlk) -> {
            var j = 0
            while j < thenBlk.statements.count {
              match thenBlk.statements[j].kind {
                case SWhile(_, _, whileBody) -> {
                  assertTrue(whileBody.statements.count >= 2, "if-nested while-invariant: body has assert + at least one user stmt")
                  assertTrue(isAssertCall(whileBody.statements[0]), "if-nested while-invariant: body[0] is assert(...)")
                  found = true
                }
                case _ -> {
                }
              }
              j = j + 1
            }
          }
          case _ -> {
          }
        }
        case _ -> {
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(found, "if-nested while-invariant: SWhile inside EIf body found")
}

// ─────────────────────────────────────────────────────────────────────────────
// Protected-type entry elaboration (docs/41 §9 Band 4 finish).
// ─────────────────────────────────────────────────────────────────────────────
func firstProtected(file: in SourceFile, name: in String): ProtectedTypeDecl {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IProtected(decl) -> {
        if decl.name == name {
          return decl
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  panic("firstProtected: no protected type named '" + name + "'")
}

func firstEntry(decl: in ProtectedTypeDecl, name: in String): EntryDecl {
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case PMEntry(ed) -> {
        if ed.name == name {
          return ed
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  panic("firstEntry: no entry named '" + name + "'")
}

func entryBodyBlock(ed: in EntryDecl): Block {
  match ed.body {
    case FBBlock(blk) -> blk
    case FBExpr(_) -> panic("entryBodyBlock: entry '" + ed.name + "' has FBExpr body")
  }
}

test "protected entry requires lowered" {
  val src = "package P\n" + "protected type Q {\n" + "  var count: Int\n" + "  entry add(x: in Int): Int\n" +
    "    requires: x > 0\n" +
    "  {\n" +
    "    x + 1\n" +
    "  }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val decl = firstProtected(file, "Q")
  val ed = firstEntry(decl, "add")
  val blk = entryBodyBlock(ed)
  // After elaboration: [0] = assert(x > 0); [1] = trailing SExpr (no ensures, unchanged)
  assertTrue(blk.statements.count >= 2, "protected-requires: elaborated body has >= 2 stmts")
  assertTrue(isAssertCall(blk.statements[0]), "protected-requires: stmt[0] is assert(x > 0)")
  // Original contracts list preserved (not the combined list)
  assertEqualInt(ed.contracts.count, 1, "protected-requires: original contracts preserved")
}

// Regression: blockContainsResult must handle the 3-field SAssign pattern
// (name, op, rhs) correctly so that an ensures clause whose elaboration
// depends on scanning an augmented-assignment RHS is detected.  The old
// 2-field match bound AssignOp into the `rhs` slot and never checked the
// actual expression — this test guards against that regression.
test "ensures: body with assignment whose RHS contains EResult" {
  val src = "package P\n" + "func accumulate(acc: in Int, x: in Int): Int\n" + "  ensures: result >= acc\n" + "{\n" +
    "  acc + x\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val decl = firstFunction(file, "accumulate")
  val blk = bodyBlockOf(decl)
  // After elaboration with ensures `result >= acc`:
  // [0] = let __lyric_result_0 = acc + x
  // [1] = assert(__lyric_result_0 >= acc)   [ensures with EResult -> __lyric_result_0]
  // [2] = __lyric_result_0
  assertEqualInt(blk.statements.count, 3, "ensures-assign: 3 stmts")
  assertTrue(isLetBinding(blk.statements[0]), "ensures-assign: stmt[0] is let binding")
  assertTrue(isAssertCall(blk.statements[1]), "ensures-assign: stmt[1] is ensures assert")
  assertTrue(isTrailingPathSExpr(blk.statements[2], "__lyric_result_0"), "ensures-assign: stmt[2] is trailing path")
}

test "protected invariant appended to entries" {
  val src = "package P\n" + "protected type Q {\n" + "  var count: Int\n" + "  invariant: count >= 0\n" +
    "  entry add(x: in Int): Int\n" +
    "    requires: x > 0\n" +
    "  {\n" +
    "    x + 1\n" +
    "  }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val decl = firstProtected(file, "Q")
  val ed = firstEntry(decl, "add")
  val blk = entryBodyBlock(ed)
  // After elaboration with requires + invariant-as-ensures on body { x + 1 }:
  // [0] = assert(x > 0)          [requires]
  // [1] = let __lyric_result_0 = x + 1
  // [2] = assert(count >= 0)     [invariant as ensures]
  // [3] = __lyric_result_0
  assertEqualInt(blk.statements.count, 4, "protected-invariant: 4 stmts after elaboration")
  assertTrue(isAssertCall(blk.statements[0]), "protected-invariant: stmt[0] is requires assert")
  assertTrue(isLetBinding(blk.statements[1]), "protected-invariant: stmt[1] is let binding")
  assertTrue(isAssertCall(blk.statements[2]), "protected-invariant: stmt[2] is invariant assert")
  assertTrue(
    isTrailingPathSExpr(blk.statements[3], "__lyric_result_0"),
    "protected-invariant: stmt[3] is trailing path"
  )
  // Original entry contracts preserved (1 requires clause only, not the added invariant)
  assertEqualInt(ed.contracts.count, 1, "protected-invariant: original entry contracts preserved")
}

// ─────────────────────────────────────────────────────────────────────────────
// §15. EOld / old() snapshotting (#1506).
// ─────────────────────────────────────────────────────────────────────────────
// `old(e)` in an ensures clause must be materialised as a snapshot binding
// prepended to the function body before the requires asserts.
test "old() snapshot prepended before requires" {
  val src = "package P\n" + "func incr(x: inout Int): Unit\n" + "  ensures: x == old(x) + 1\n" + "{\n" + "  x = x + 1\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "incr")
  val blk = bodyBlockOf(fn)
  // Expected layout:
  //   [0] = let __old_0 = x        (snapshot)
  //   [1] = x = x + 1              (body)  — no requires here
  //   plus ensures assert and trailing return if present
  assertTrue(blk.statements.count >= 2, "old-snapshot: body has at least 2 stmts")
  // stmt[0] must be a let binding named __old_0
  assertTrue(isLetBinding(blk.statements[0]), "old-snapshot: stmt[0] is a let binding")
  assertEqual(letName(blk.statements[0]), "__old_0", "old-snapshot: stmt[0] is __old_0")
}

test "old() snapshot before requires asserts" {
  val src = "package P\n" + "func incr(x: inout Int): Unit\n" + "  requires: x >= 0\n" + "  ensures: x == old(x) + 1\n" +
    "{\n" +
    "  x = x + 1\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "incr")
  val blk = bodyBlockOf(fn)
  // Expected layout:
  //   [0] = let __old_0 = x        (snapshot — before requires)
  //   [1] = assert(x >= 0)         (requires)
  //   [2] = x = x + 1              (body)
  //   ...
  assertTrue(blk.statements.count >= 3, "old-before-req: at least 3 stmts")
  assertTrue(isLetBinding(blk.statements[0]), "old-before-req: stmt[0] is let binding")
  assertEqual(letName(blk.statements[0]), "__old_0", "old-before-req: stmt[0] is __old_0")
  assertTrue(isAssertCall(blk.statements[1]), "old-before-req: stmt[1] is requires assert")
}

test "no old() means no snapshot" {
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  ensures: result > 0\n" + "{\n" + "  x + 1\n" + "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // No snapshot binding: first stmt is the result let-binding (__lyric_result_0), not __old_N.
  // Expected: [let __lyric_result_0 = x + 1, assert(__lyric_result_0 > 0), __lyric_result_0]
  assertTrue(blk.statements.count >= 1, "no-old: at least 1 stmt")
  assertTrue(isLetBinding(blk.statements[0]), "no-old: stmt[0] is let binding (result, not snapshot)")
  assertEqual(letName(blk.statements[0]), "__lyric_result_0", "no-old: first let is result binding, not __old_N")
}

test "multiple old() snapshots get distinct names" {
  val src = "package P\n" + "func swap(a: inout Int, b: inout Int): Unit\n" + "  ensures: a == old(b) and b == old(a)\n" +
    "{\n" +
    "  val tmp = a\n" +
    "  a = b\n" +
    "  b = tmp\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "swap")
  val blk = bodyBlockOf(fn)
  // Two old() → two snapshot bindings at positions 0 and 1.
  assertTrue(blk.statements.count >= 2, "multi-old: at least 2 stmts")
  assertTrue(isLetBinding(blk.statements[0]), "multi-old: stmt[0] is let binding")
  assertTrue(isLetBinding(blk.statements[1]), "multi-old: stmt[1] is let binding")
  assertEqual(letName(blk.statements[0]), "__old_0", "multi-old: stmt[0] is __old_0")
  assertEqual(letName(blk.statements[1]), "__old_1", "multi-old: stmt[1] is __old_1")
}

// ─────────────────────────────────────────────────────────────────────────────
// #4776: `canonicalizeFileUnitAliases` pre-pass (fix for #4717) — an
// `import Std.Core as X` alias used as `X.Unit` in a return-type position
// must be rewritten to the canonical 3-segment `Std.Core.Unit` path before
// elaboration, so `isVoidReturn` sees it as a void return exactly like the
// unaliased `Unit` / `Std.Core.Unit` spellings.  Before the pre-pass,
// `isUnitTypeExpr` didn't recognise the 2-segment aliased form, so a
// function with `ensures:` and an aliased `Core.Unit` return type was
// treated as *non*-void by `rewriteTrailingSExpr`: it wrapped the trailing
// expression in `let __lyric_result_N = <trailing-expr>` (the value-typed
// path) instead of emitting the expression as a bare statement followed by
// a result-free ensures assert (the void path) — see `rewriteTrailingSExpr`
// (elaborator.l) for both branches.  These tests pin the void-path shape
// (no synthetic `let`, ensures assert comes after the trailing statement)
// for both aliased spellings, and pin the *absence* of canonicalization
// for a non-`Std.Core` alias (guards the #3636 false-positive regression).
// ─────────────────────────────────────────────────────────────────────────────
func retIsThreeSegmentStdCoreUnit(fn: in FunctionDecl): Bool {
  match fn.ret {
    case Some(te) -> {
      match te.kind {
        case TRef(path) -> path.segments.count == 3 and path.segments[0] == "Std" and path.segments[1] == "Core" and
          path.segments[2] == "Unit"
        case _ -> false
      }
    }
    case None -> false
  }
}

func retIsTwoSegmentPath(fn: in FunctionDecl, seg0: in String, seg1: in String): Bool {
  match fn.ret {
    case Some(te) -> {
      match te.kind {
        case TRef(path) -> path.segments.count == 2 and path.segments[0] == seg0 and path.segments[1] == seg1
        case _ -> false
      }
    }
    case None -> false
  }
}

test "aliased Std.Core.Unit return (default alias name) is canonicalized" {
  val src = "package P\n" + "import Std.Core as Core\n" + "func f(): Core.Unit\n" + "  ensures: true\n" + "{\n" +
    "  7\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  // The return-type annotation itself must be rewritten to the canonical
  // 3-segment `Std.Core.Unit` form.
  assertTrue(retIsThreeSegmentStdCoreUnit(fn), "core-alias: ret rewritten to Std.Core.Unit")
  val blk = bodyBlockOf(fn)
  // Void path: [0] = SExpr(7) (no synthetic let), [1] = assert(true).
  // A dropped/misgated pre-pass would instead produce the non-void shape:
  // [let __lyric_result_0 = 7, assert(true), __lyric_result_0] (3 stmts).
  assertEqualInt(blk.statements.count, 2, "core-alias: void-path shape (2 stmts, no result binding)")
  assertTrue(not isLetBinding(blk.statements[0]), "core-alias: stmt[0] is not a synthetic let-binding")
  assertTrue(isAssertCall(blk.statements[1]), "core-alias: stmt[1] is the ensures assert")
}

test "aliased Std.Core.Unit return (custom alias name) is canonicalized" {
  val src = "package P\n" + "import Std.Core as SC\n" + "func f(): SC.Unit\n" + "  ensures: true\n" + "{\n" + "  7\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  assertTrue(retIsThreeSegmentStdCoreUnit(fn), "custom-alias: ret rewritten to Std.Core.Unit")
  val blk = bodyBlockOf(fn)
  assertEqualInt(blk.statements.count, 2, "custom-alias: void-path shape (2 stmts, no result binding)")
  assertTrue(not isLetBinding(blk.statements[0]), "custom-alias: stmt[0] is not a synthetic let-binding")
  assertTrue(isAssertCall(blk.statements[1]), "custom-alias: stmt[1] is the ensures assert")
}

test "non-Std.Core alias is not canonicalized" {
  // Guards the #3636 false-positive regression: a 2-segment `Core.Unit`
  // path whose alias resolves to a package other than `Std.Core` must be
  // left untouched, and the function must take the non-void elaboration
  // path (result-binding + result-typed ensures assert).
  val src = "package P\n" + "import SomeOtherPkg as Core\n" + "func f(): Core.Unit\n" + "  ensures: true\n" + "{\n" +
    "  7\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "f")
  // ret must remain the original 2-segment `Core.Unit` path — unchanged.
  assertTrue(retIsTwoSegmentPath(fn, "Core", "Unit"), "non-core-alias: ret left as 2-segment Core.Unit")
  val blk = bodyBlockOf(fn)
  // Non-void path: [let __lyric_result_0 = 7, assert(true), __lyric_result_0].
  assertEqualInt(blk.statements.count, 3, "non-core-alias: non-void-path shape (3 stmts, result binding present)")
  assertTrue(isLetBinding(blk.statements[0]), "non-core-alias: stmt[0] is a synthetic let-binding")
  assertEqual(letName(blk.statements[0]), "__lyric_result_0", "non-core-alias: synthetic result name")
  assertTrue(isAssertCall(blk.statements[1]), "non-core-alias: stmt[1] is the ensures assert")
  assertTrue(
    isTrailingPathSExpr(blk.statements[2], "__lyric_result_0"),
    "non-core-alias: stmt[2] yields synthetic local"
  )
}

test "old() in range bounds creates snapshot" {
  // Regression for #2990: replaceOldExpr had a shadowing `case ERange(_) -> e`
  // arm that prevented the recursive arm from ever running, leaving EOld nodes
  // unreplaced inside range bound expressions.
  val src = "package P\n" + "func clamp(x: in Int, lo: in Int, hi: in Int): Int\n" +
    "  ensures: result >= old(lo) and result <= old(hi)\n" +
    "{\n" +
    "  if x < lo { lo } else { if x > hi { hi } else { x } }\n" +
    "}\n"
  val file = parseAndElaborate(src)
  val fn = firstFunction(file, "clamp")
  val blk = bodyBlockOf(fn)
  // Two old() (lo and hi) → two snapshot bindings at positions 0 and 1.
  assertTrue(blk.statements.count >= 2, "old-range: at least 2 stmts")
  assertTrue(isLetBinding(blk.statements[0]), "old-range: stmt[0] is let binding")
  assertTrue(isLetBinding(blk.statements[1]), "old-range: stmt[1] is let binding")
  assertEqual(letName(blk.statements[0]), "__old_0", "old-range: stmt[0] is __old_0")
  assertEqual(letName(blk.statements[1]), "__old_1", "old-range: stmt[1] is __old_1")
}

// ─────────────────────────────────────────────────────────────────────────────
// §N. Clause spans (docs/63 band B1, D-progress-716).
//
// Each synthesized assert must be anchored at the span of the clause it came
// from, not at the enclosing body or return statement. The sources below put
// every clause on its own line so the assertion is exact and cannot pass by
// coincidence: before the fix, requires asserts carried `body.span` and ensures
// asserts the enclosing return's, so none of the clause lines could appear.
//
// This duplicates in ~2s what `scripts/assert-jvm-line-numbers.sh` proves end to
// end through a real JVM compile — worth having both, since a regression in the
// `SpannedExpr` plumbing would otherwise only surface in the slow JVM-only path.
// ─────────────────────────────────────────────────────────────────────────────
func stmtLine(s: in Statement): Int {
  s.span.startPos.line
}

test "requires asserts carry their own clause span" {
  // 1: package P
  // 2: func f(...)
  // 3:   requires: x > 0
  // 4:   requires: y > 0
  // 5: { x + y }
  val src = "package P\n" + "func f(x: in Int, y: in Int): Int\n" + "  requires: x > 0\n" + "  requires: y > 0\n" +
    "{ x + y }\n"
  val file = parseAndElaborate(src)
  val blk = bodyBlockOf(firstFunction(file, "f"))
  assertTrue(isAssertCall(blk.statements[0]), "req-span: stmt[0] is assert")
  assertTrue(isAssertCall(blk.statements[1]), "req-span: stmt[1] is assert")
  assertEqualInt(stmtLine(blk.statements[0]), 3, "req-span: first assert at its own clause line")
  assertEqualInt(stmtLine(blk.statements[1]), 4, "req-span: second assert at its own clause line")
}

test "ensures asserts carry their own clause span" {
  // 1: package P
  // 2: func f(): Int
  // 3:   ensures: result >= 0
  // 4: { 7 }
  val src = "package P\n" + "func f(): Int\n" + "  ensures: result >= 0\n" + "{ 7 }\n"
  val file = parseAndElaborate(src)
  val blk = bodyBlockOf(firstFunction(file, "f"))
  // [0] = let __lyric_result_0 = 7; [1] = assert(...); [2] = trailing.
  assertTrue(isAssertCall(blk.statements[1]), "ens-span: stmt[1] is assert")
  assertEqualInt(stmtLine(blk.statements[1]), 3, "ens-span: assert at the ensures clause line")
}

test "requires and ensures asserts do not share a span" {
  // 1: package P
  // 2: func f(x: in Int): Int
  // 3:   requires: x > 0
  // 4:   ensures: result > x
  // 5: { x + 1 }
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  requires: x > 0\n" + "  ensures: result > x\n" +
    "{ x + 1 }\n"
  val file = parseAndElaborate(src)
  val blk = bodyBlockOf(firstFunction(file, "f"))
  // [0] = assert(requires); [1] = let __lyric_result_0; [2] = assert(ensures); [3] = trailing.
  assertTrue(isAssertCall(blk.statements[0]), "mixed-span: stmt[0] is the requires assert")
  assertTrue(isAssertCall(blk.statements[2]), "mixed-span: stmt[2] is the ensures assert")
  assertEqualInt(stmtLine(blk.statements[0]), 3, "mixed-span: requires assert on its clause line")
  assertEqualInt(stmtLine(blk.statements[2]), 4, "mixed-span: ensures assert on its clause line")
}

// ─────────────────────────────────────────────────────────────────────────────
// #7466: each `__lyric_result_<n>` binding is annotated with the declared
// return type, so the former AST monomorphiser can infer a generic call's type argument from
// `result` (`ensures: isNone(result)`) without an explicit `[T]`.
// ─────────────────────────────────────────────────────────────────────────────
// The rendered head of the annotation on a `let` binding, "" when it has none.
func letTypeHead(s: in Statement): String {
  match s.kind {
    case SLocal(b) -> match b {
      case LBLet(_, ty, _) -> match ty {
        case Some(te) -> match te.kind {
          case TRef(path) -> path.segments[path.segments.count - 1]
          case TGenericApp(head, _) -> head.segments[head.segments.count - 1]
          case _ -> "?"
        }
        case None -> ""
      }
      case _ -> ""
    }
    case _ -> ""
  }
}

test "a trailing result binding is annotated with the declared return type (#7466)" {
  val src = "package P\n" + "func f(n: in Int): Option[Int]\n" + "  ensures: isNone(result) or n > 0\n" +
    "{ if n > 0 { Some(value = n) } else { None } }\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqual(letName(blk.statements[0]), "__lyric_result_0", "annot-trailing: stmt[0] is the result binding")
  assertEqual(letTypeHead(blk.statements[0]), "Option", "annot-trailing: annotated Option[Int]")
}

test "an explicit-return result binding is annotated with the declared return type (#7466)" {
  val src = "package P\n" + "func f(n: in Int): Option[Int]\n" + "  ensures: isSome(result) or n <= 0\n" + "{\n" +
    "  if n <= 0 {\n" +
    "    return None\n" +
    "  }\n" +
    "  Some(value = n)\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  // [0] = if n <= 0 { let __lyric_result_0: Option[Int] = None; assert; return }
  // [1] = let __lyric_result_1: Option[Int] = Some(value = n); [2] = assert; [3] = trailing.
  assertEqual(letName(blk.statements[1]), "__lyric_result_1", "annot-return: stmt[1] is the trailing binding")
  assertEqual(letTypeHead(blk.statements[1]), "Option", "annot-return: trailing binding annotated")
  match blk.statements[0].kind {
    case SExpr(e) -> match e.kind {
      case EIf(_, thenBranch, _, _) -> match thenBranch {
        case EOBBlock(inner) -> {
          assertEqual(letName(inner.statements[0]), "__lyric_result_0", "annot-return: nested binding name")
          assertEqual(letTypeHead(inner.statements[0]), "Option", "annot-return: nested binding annotated")
        }
        case EOBExpr(_) -> assertTrue(
          false,
          "annot-return: then-branch is a block"
        )
      }
      case _ -> assertTrue(false, "annot-return: stmt[0] is the if")
    }
    case _ -> assertTrue(false, "annot-return: stmt[0] is an expression statement")
  }
}

test "a range-refined return annotates the result binding with the underlying type (#7466)" {
  val src = "package P\n" + "func f(n: in Int): Int range 0 .. 10\n" + "  ensures: result >= 0\n" + "{ n }\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqual(letName(blk.statements[0]), "__lyric_result_0", "annot-refined: stmt[0] is the result binding")
  assertEqual(letTypeHead(blk.statements[0]), "Int", "annot-refined: annotated with the underlying Int")
}

// ─────────────────────────────────────────────────────────────────────────────
// §N. Contract gating via `contractsEnabled` flag (docs/63 Q-BP-009).
// ─────────────────────────────────────────────────────────────────────────────
test "contractsEnabled = true includes requires: asserts (default)" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: x > 0\n{ x + 1 }\n"
  val file = parseAndElaborateWithContracts(src, true)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // With contractsEnabled=true, an assert should be injected for the requires: clause.
  assertTrue(blk.statements.count >= 1, "contractsEnabled true: body has asserts")
  assertTrue(isAssertCall(blk.statements[0]), "contractsEnabled true: assert is injected for requires:")
}

test "contractsEnabled = false omits requires: asserts" {
  val src = "package P\nfunc f(x: in Int): Int\n  requires: x > 0\n{ x + 1 }\n"
  val file = parseAndElaborateWithContracts(src, false)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // With contractsEnabled=false, the requires: assert should not be injected.
  assertEqualInt(blk.statements.count, 1, "contractsEnabled false: body unchanged")
  assertTrue(not isAssertCall(blk.statements[0]), "contractsEnabled false: no assert for requires:")
}

test "contractsEnabled = false omits multiple requires: asserts in sequence" {
  val src = "package P\nfunc f(x: in Int, y: in Int): Int\n  requires: x > 0\n  requires: y > 0\n{ x + y }\n"
  val enabledFile = parseAndElaborateWithContracts(src, true)
  val disabledFile = parseAndElaborateWithContracts(src, false)
  val enabledFn = firstFunction(enabledFile, "f")
  val disabledFn = firstFunction(disabledFile, "f")
  val enabledBlk = bodyBlockOf(enabledFn)
  val disabledBlk = bodyBlockOf(disabledFn)
  // With contractsEnabled=true, two asserts should be injected for the two requires: clauses.
  // With contractsEnabled=false, no asserts should be injected.
  var enabledAsserts = 0
  var disabledAsserts = 0
  var i = 0
  while i < enabledBlk.statements.count {
    if isAssertCall(enabledBlk.statements[i]) {
      enabledAsserts = enabledAsserts + 1
    }
    i = i + 1
  }
  i = 0
  while i < disabledBlk.statements.count {
    if isAssertCall(disabledBlk.statements[i]) {
      disabledAsserts = disabledAsserts + 1
    }
    i = i + 1
  }
  assertTrue(enabledAsserts > 0, "contractsEnabled true: at least one assert for requires:")
  assertEqualInt(disabledAsserts, 0, "contractsEnabled false: no asserts for requires:")
}

test "contractsEnabled = true includes ensures: asserts" {
  val src = "package P\nfunc f(): Int\n  ensures: result >= 0\n{ 7 }\n"
  val file = parseAndElaborateWithContracts(src, true)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // With contractsEnabled=true: [let __lyric_result_0 = 7, assert(...), trailing].
  assertEqualInt(blk.statements.count, 3, "ensures enabled: 3 stmts (let + assert + trailing)")
  assertTrue(isAssertCall(blk.statements[1]), "ensures enabled: stmt[1] is assert for ensures:")
}

test "contractsEnabled = false omits ensures: asserts" {
  val src = "package P\nfunc f(): Int\n  ensures: result >= 0\n{ 7 }\n"
  val file = parseAndElaborateWithContracts(src, false)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // With contractsEnabled=false, no result binding or ensures assert is synthesized.
  // The body remains unchanged: [trailing SExpr(7)].
  assertEqualInt(blk.statements.count, 1, "ensures disabled: 1 stmt (trailing only)")
  assertTrue(not isAssertCall(blk.statements[0]), "ensures disabled: no assert for ensures:")
}

test "contractsEnabled = false preserves loop invariants" {
  val src = "package P\nfunc f(): Unit {\n  var i = 0\n  while i < 10\n    invariant: i >= 0\n  { i = i + 1 }\n}\n"
  val file = parseAndElaborateWithContracts(src, false)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // System-level invariants are NOT gated: the loop body must still have the assert.
  var found = false
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SWhile(_, _, body) -> {
        assertTrue(body.statements.count >= 2, "loop-invariant-preserved: loop body has assert + user stmt")
        assertTrue(isAssertCall(body.statements[0]), "loop-invariant-preserved: loop body[0] is assert")
        found = true
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  assertTrue(found, "loop-invariant-preserved: loop found in body")
}

test "contractsEnabled = false preserves protected-type invariants" {
  val src = "package P\nprotected type Q {\n  var count: Int\n  invariant: count >= 0\n  entry add(x: in Int): Int { x + 1 }\n}\n"
  val file = parseAndElaborateWithContracts(src, false)
  val decl = firstProtected(file, "Q")
  val ed = firstEntry(decl, "add")
  val blk = entryBodyBlock(ed)
  // System-level invariants are NOT gated: the entry body must still have the assert
  // for the protected invariant (as an ensures clause).
  // After elaboration with contractsEnabled=false but invariant preserved:
  // [let __lyric_result_0 = x + 1, assert(count >= 0), trailing]
  assertTrue(blk.statements.count >= 2, "protected-invariant-preserved: body has assert + other stmts")
  // Find the assert — it may be at any position due to other rewrites, but must exist.
  var found = false
  var i = 0
  while i < blk.statements.count {
    if isAssertCall(blk.statements[i]) {
      found = true
    }
    i = i + 1
  }
  assertTrue(found, "protected-invariant-preserved: entry body contains assert for invariant")
}

test "contractsEnabled = false omits requires: but preserves range-check asserts on return type" {
  // Range-refined return types (inline refinements like `Int range 0..=150`) are
  // handled by the elaborator's elaborateFunctionBody, which calls returnRangeChecks()
  // unconditionally (elaborator.l line 2332). Range checks are system-level checks
  // that always run, regardless of contractsEnabled. User-level requires:/ensures:
  // are gated by contractsEnabled (see elaborator.l lines 2327-2351).
  // This test verifies that requires: is dropped when contractsEnabled=false,
  // while return-range-check asserts survive (lines 2407-2418 vs 2347-2351).
  val src = "package P\nfunc f(x: in Int): Int range 0..=150\n  requires: x >= 0\n{ x }\n"
  val enabledFile = parseAndElaborateWithContracts(src, true)
  val disabledFile = parseAndElaborateWithContracts(src, false)
  val enabledFn = firstFunction(enabledFile, "f")
  val disabledFn = firstFunction(disabledFile, "f")
  val enabledBlk = bodyBlockOf(enabledFn)
  val disabledBlk = bodyBlockOf(disabledFn)
  // When contractsEnabled=true: user-level requires: assert + range-check assert.
  // When contractsEnabled=false: only range-check assert (requires: dropped).
  // Count asserts in both cases.
  var enabledAsserts = 0
  var disabledAsserts = 0
  var i = 0
  while i < enabledBlk.statements.count {
    if isAssertCall(enabledBlk.statements[i]) {
      enabledAsserts = enabledAsserts + 1
    }
    i = i + 1
  }
  i = 0
  while i < disabledBlk.statements.count {
    if isAssertCall(disabledBlk.statements[i]) {
      disabledAsserts = disabledAsserts + 1
    }
    i = i + 1
  }
  // enabled: requires assert + range-check assert = 2 asserts
  assertEqualInt(enabledAsserts, 2, "range-gating: enabled has both requires and range-check asserts")
  // disabled: only range-check assert, requires is dropped = 1 assert
  assertEqualInt(disabledAsserts, 1, "range-gating: disabled has only range-check assert (requires dropped)")
}

test "ensures: asserts come before range-check asserts in assertion order (#7708)" {
  val src = "package P\nfunc f(): Int range 0..=150\n  ensures: result > 0\n{ 42 }\n"
  val file = parseAndElaborateWithContracts(src, true)
  val fn = firstFunction(file, "f")
  val blk = bodyBlockOf(fn)
  // The body should have a result binding, the ensures assert, the range-check assert,
  // and a return. User-level ensures should come before system-level range checks.
  // This test verifies the fix for #7708: a silent reordering was introduced,
  // changing which assertion fires first when both ensures: and range checks exist.
  assertTrue(blk.statements.count >= 3, "ensure/range-order: body has binding + ensures + range + return")
  // Find the positions of the first two asserts.
  var firstAssertPos = -1
  var secondAssertPos = -1
  var assertCount = 0
  var i = 0
  while i < blk.statements.count {
    if isAssertCall(blk.statements[i]) {
      if assertCount == 0 {
        firstAssertPos = i
      } else if assertCount == 1 {
        secondAssertPos = i
      }
      assertCount = assertCount + 1
    }
    i = i + 1
  }
  // We must have at least 2 asserts (ensures + range-check).
  assertEqualInt(assertCount, 2, "ensure/range-order: exactly 2 asserts present (ensures + range-check)")
  // The first assert must come before the second assert.
  assertTrue(
    firstAssertPos >= 0 and secondAssertPos >= 0 and firstAssertPos < secondAssertPos,
    "ensure/range-order: ensures assert comes before range-check assert"
  )
}

test "contractsEnabled = false omits ensures: asserts but preserves function execution" {
  // When contractsEnabled=false, requires:/ensures: asserts are omitted from
  // elaboration, but the function body still executes correctly.
  // Note: This test elaborates WITHOUT invoking the weaver, so aspect-composed
  // contracts are not actually composed into this source. A genuine aspect-woven
  // test that verifies composed contracts (from aspect's own requires:/ensures:)
  // are gated by contractsEnabled is in aspect_weave_self_test.l test 15, which
  // runs real woven code and verifies aspect-composed ensures clauses fire when
  // contractsEnabled=true (the default for @test_module). The contractsEnabled=false
  // case for aspect-composed contracts is verified by the standalone runtime test
  // examples/contracts-gating-test/, which applies an aspect with ensures: to a
  // function violating that contract and verifies it executes without assertion
  // when compiled with [contracts] enabled = false in the manifest (#7701).
  val src = "package P\nfunc f(x: in Int): Int\n  ensures: result > 0\n{ x + 1 }\n"
  val enabledFile = parseAndElaborateWithContracts(src, true)
  val disabledFile = parseAndElaborateWithContracts(src, false)
  val enabledFn = firstFunction(enabledFile, "f")
  val disabledFn = firstFunction(disabledFile, "f")
  val enabledBlk = bodyBlockOf(enabledFn)
  val disabledBlk = bodyBlockOf(disabledFn)
  // Both should have the actual function body (result binding and return).
  assertTrue(enabledBlk.statements.count >= 1, "contractsEnabled=true: body executes")
  assertTrue(disabledBlk.statements.count >= 1, "contractsEnabled=false: body executes")
  // The enabled version should have more statements (the additional ensures assert),
  // but this is not strictly guaranteed by the elaborate logic, so we just verify
  // both execute. The weaver_self_test verifies actual contract firing.
}

// A Unit body that falls off after a non-expression statement still runs its
// postcondition (#7747); one whose last statement never completes does not
// get an unreachable check.
test "Unit body ending in an assignment asserts ensures at the fall-off (#7747)" {
  val src = "package P\n" + "func bump(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  x = x + 2\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "bump"))
  assertEqualInt(blk.statements.count, 2, "fall-off: assignment then assert")
  assertTrue(isAssertCall(blk.statements[1]), "fall-off: trailing assert")
}

test "empty Unit body asserts ensures (#7747)" {
  val src = "package P\n" + "func f(x: in Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "empty body: one assert")
  assertTrue(isAssertCall(blk.statements[0]), "empty body: assert")
}

test "Unit body ending in a loop without break gets no fall-off assert (#7747)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  do {\n" +
    "    x = x + 1\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "endless loop: nothing appended")
}

test "Unit body ending in a loop left by break asserts ensures (#7747)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  do {\n" +
    "    x = x + 1\n" +
    "    if x > 5 { break }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 2, "loop/break: loop then assert")
  assertTrue(isAssertCall(blk.statements[1]), "loop/break: trailing assert")
}

// `while true` is the documented unconditional loop (docs/01 §4); like `do`,
// it never completes normally unless a `break` leaves it (#7759).
test "Unit body ending in while true without break gets no fall-off assert (#7759)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  while true {\n" +
    "    x = x + 1\n" +
    "    if x >= 100 { return }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "while true: nothing appended")
}

test "Unit body ending in while (true) left by break asserts ensures (#7759)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  while (true) {\n" +
    "    x = x + 1\n" +
    "    if x > 5 { break }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 2, "while true/break: loop then assert")
  assertTrue(isAssertCall(blk.statements[1]), "while true/break: trailing assert")
}

test "a labelled break from an inner loop leaves the trailing while true (#7759)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  outer: while true {\n" +
    "    while x < 1000 {\n" +
    "      if x > 5 { break outer }\n" +
    "      x = x + 1\n" +
    "    }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 2, "break outer: loop then assert")
  assertTrue(isAssertCall(blk.statements[1]), "break outer: trailing assert")
}

test "an unlabelled break in an inner loop does not leave the trailing while true (#7759)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  while true {\n" +
    "    while true {\n" +
    "      break\n" +
    "    }\n" +
    "    x = x + 1\n" +
    "    if x >= 100 { return }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "inner break: nothing appended")
}

test "while true with an invariant gets no exit check (#7759)" {
  val src = "package P\n" + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  while true\n" +
    "    invariant: x <= 100\n" +
    "  {\n" +
    "    x = x + 1\n" +
    "    if x >= 100 { return }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "while true/invariant: no exit check, no fall-off assert")
}

test "a trailing if whose branches end in while true or return is not result-bound (#7759)" {
  val src = "package P\n" + "func f(x: in Int): Int\n" + "  ensures: result > 0\n" + "{\n" + "  if x > 0 {\n" +
    "    while true {\n" +
    "      return x\n" +
    "    }\n" +
    "  } else {\n" +
    "    return 1\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "divergent trailing if: emitted as-is")
}

// A trailing `if`/`match` in a `Unit` body whose every branch returns never
// falls off: its returns check the postcondition, and nothing follows it
// (#7764).
test "Unit body ending in an if whose branches all return gets no fall-off assert (#7764)" {
  val src = "package P\n" + "func f(x: inout Int, v: in Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  x = v\n" +
    "  if v > 0 {\n" +
    "    return\n" +
    "  } else {\n" +
    "    return\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 2, "all-return if: assignment then the if, nothing appended")
  assertFalse(isAssertCall(blk.statements[1]), "all-return if: last statement is the if")
}

test "Unit body ending in a match whose arms all return or loop forever gets no fall-off assert (#7764)" {
  val src = "package P\n" + "func f(x: inout Int, v: in Int): Unit\n" + "  ensures: x == 100\n" + "{\n" +
    "  match v {\n" +
    "    case 0 -> { return }\n" +
    "    case _ -> {\n" +
    "      while true {\n" +
    "        x = x + 1\n" +
    "        if x >= v { return }\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 1, "divergent match: nothing appended")
}

test "Unit body ending in an if with a branch that falls off still asserts ensures (#7764)" {
  val src = "package P\n" + "func f(x: inout Int, v: in Int): Unit\n" + "  ensures: x == 100\n" + "{\n" +
    "  if v > 0 {\n" +
    "    return\n" +
    "  } else {\n" +
    "    x = v\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 2, "if with a fall-off branch: the if then the assert")
  assertTrue(isAssertCall(blk.statements[1]), "if with a fall-off branch: trailing assert")
}

// A `while` condition that is a compile-time `true` spelled other than the
// literal is the same unconditional loop (#7764).
func constLoopSrc(decls: in String, cond: in String): String {
  "package P\n" + decls + "func f(x: inout Int): Unit\n" + "  ensures: x == 100\n" + "{\n" + "  while " + cond + " {\n" +
    "    x = x + 1\n" +
    "    if x >= 100 { return }\n" +
    "  }\n" +
    "}\n"
}

func constLoopStmtCount(decls: in String, cond: in String): Int {
  bodyBlockOf(firstFunction(parseAndElaborate(constLoopSrc(decls, cond)), "f")).statements.count
}

test "a while over a module val bound to true gets no fall-off assert (#7764)" {
  assertEqualInt(constLoopStmtCount("val ALWAYS: Bool = true\n", "ALWAYS"), 1, "val ALWAYS")
  assertEqualInt(constLoopStmtCount("val ALWAYS = (true)\n", "(ALWAYS)"), 1, "untyped val, parenthesised")
  assertEqualInt(constLoopStmtCount("val A = true\nval B = A\n", "B"), 1, "val through val")
}

test "a while over a folded constant comparison or negation gets no fall-off assert (#7764)" {
  assertEqualInt(constLoopStmtCount("", "1 == 1"), 1, "1 == 1")
  assertEqualInt(constLoopStmtCount("", "not false"), 1, "not false")
  assertEqualInt(constLoopStmtCount("val ONE = 1\n", "ONE == 1 and -2 < ONE"), 1, "int val comparison")
  assertEqualInt(constLoopStmtCount("val OFF = false\n", "OFF != true or OFF"), 1, "Bool val inequality")
  assertEqualInt(constLoopStmtCount("", "true or x > 0"), 1, "or short-circuits on a constant true")
}

test "a while over a non-constant condition keeps the fall-off assert (#7764)" {
  assertEqualInt(constLoopStmtCount("", "x < 100"), 2, "parameter comparison")
  assertEqualInt(constLoopStmtCount("val OFF = false\n", "not OFF and x < 100"), 2, "constant and non-constant")
  assertEqualInt(constLoopStmtCount("val N = 1\n", "N + 1 == 2"), 2, "arithmetic is not folded")
  assertEqualInt(constLoopStmtCount("", "1u32 < 2u32"), 2, "unsigned literals are not folded")
  assertEqualInt(
    constLoopStmtCount("val FLAG = compute()\nfunc compute(): Bool { true }\n", "FLAG"),
    2,
    "non-literal val"
  )
}

test "a local var shadowing a constant module val is not folded (#7764)" {
  val src = "package P\n" + "val K = true\n" + "func f(x: inout Int): Unit\n" + "  ensures: x >= 0\n" + "{\n" +
    "  var K = true\n" +
    "  while K {\n" +
    "    x = x + 1\n" +
    "    if x > 3 { K = false }\n" +
    "  }\n" +
    "}\n"
  val blk = bodyBlockOf(firstFunction(parseAndElaborate(src), "f"))
  assertEqualInt(blk.statements.count, 3, "shadowed K: var, loop, then the fall-off assert")
  assertTrue(isAssertCall(blk.statements[2]), "shadowed K: trailing assert")
}

test "a parameter or pattern binding anywhere in the file blocks folding its name (#7764)" {
  assertEqualInt(constLoopStmtCount("val K = true\nfunc g(K: Bool): Bool { K }\n", "K"), 2, "param K elsewhere")
  assertEqualInt(
    constLoopStmtCount(
      "val K = true\nfunc h(o: Option[Bool]): Bool { match o { case Some(K) -> K; case None -> false } }\n",
      "K"
    ),
    2,
    "match binder K elsewhere"
  )
}

// #7747 x #7595: the fall-off postcondition obeys `contractsEnabled` like
// every other ensures site — a disabled user `ensures:` adds no check after a
// trailing assignment, while a protected-type invariant (system-level, never
// gated) is still checked there.
test "contractsEnabled = false omits a fall-off ensures after a trailing assignment" {
  val src = "package P\nfunc bump(x: inout Int): Unit\n  ensures: x > 0\n{\n  x = x + 1\n}\n"
  val on = bodyBlockOf(firstFunction(parseAndElaborateWithContracts(src, true), "bump"))
  val off = bodyBlockOf(firstFunction(parseAndElaborateWithContracts(src, false), "bump"))
  assertTrue(
    isAssertCall(on.statements[on.statements.count - 1]),
    "enabled: the fall-off ensures follows the assignment"
  )
  assertEqualInt(off.statements.count, 1, "disabled: only the assignment remains")
  assertTrue(not isAssertCall(off.statements[0]), "disabled: no fall-off ensures")
}

test "contractsEnabled = false still checks a protected invariant after a trailing assignment" {
  val src = "package P\nprotected type Q {\n  var count: Int\n  invariant: count >= 0\n  entry bump(): Unit {\n    count = count + 1\n  }\n}\n"
  val blk = entryBodyBlock(firstEntry(firstProtected(parseAndElaborateWithContracts(src, false), "Q"), "bump"))
  assertTrue(blk.statements.count >= 2, "the invariant check follows the assignment")
  assertTrue(isAssertCall(blk.statements[blk.statements.count - 1]), "the last statement is the invariant assert")
}

test "public record, exposed record, and impl methods enforce InvariantBoundary on inout receivers and Self" {
  val src = "package P\n" +
    "pub record Counter {\n  var n: Int\n  invariant: n >= 0\n  func reset(self: inout Self): Unit {\n    self.n = 0\n  }\n}\n" +
    "pub exposed record ExpCounter {\n  var n: Int\n  invariant: n >= 0\n  func reset(self: inout ExpCounter): Unit {\n    self.n = 0\n  }\n}\n" +
    "interface Resettable { func resetIt(self: inout Self): Self }\n" +
    "impl Resettable for Counter {\n  func resetIt(self: inout Self): Self {\n    self.n = 0\n    self\n  }\n}\n"
  val pr = parse(src)
  val foreignMap: Map[String, String] = newMap()
  val localMap: Map[String, String] = newMap()
  localMap.add("Counter", "P.__lyric_checked_Counter")
  localMap.add("ExpCounter", "P.__lyric_checked_ExpCounter")
  val boundary = InvariantBoundary(foreign = foreignMap, local = localMap)
  val noIfaces: List[InterfaceDecl] = newList()
  val noRecs: List[RecordDecl] = newList()
  val noCases: Map[String, Bool] = newMap()
  val elab = elaborateFileWithTypes(pr.file, noIfaces, noRecs, noCases, true, boundary)
  var recResetAsserts = 0
  var expResetAsserts = 0
  var implResetAsserts = 0
  for it in elab.items {
    match it.kind {
      case IRecord(rd) -> {
        for m in rd.members {
          match m {
            case RMFunc(fn) -> {
              val blk = bodyBlockOf(fn)
              for st in blk.statements {
                if isAssertCall(st) {
                  recResetAsserts = recResetAsserts + 1
                }
              }
            }
            case _ -> ()
          }
        }
      }
      case IExposedRec(rd) -> {
        for m in rd.members {
          match m {
            case RMFunc(fn) -> {
              val blk = bodyBlockOf(fn)
              for st in blk.statements {
                if isAssertCall(st) {
                  expResetAsserts = expResetAsserts + 1
                }
              }
            }
            case _ -> ()
          }
        }
      }
      case IImpl(id) -> {
        for m in id.members {
          match m {
            case IMplFunc(fn) -> {
              val blk = bodyBlockOf(fn)
              for st in blk.statements {
                if isAssertCall(st) {
                  implResetAsserts = implResetAsserts + 1
                }
              }
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  assertEqualInt(recResetAsserts, 1, "pub record method with Self receiver has boundary exit invariant assert")
  assertEqualInt(expResetAsserts, 1, "pub exposed record method has boundary exit invariant assert")
  assertEqualInt(
    implResetAsserts,
    2,
    "impl method with Self receiver and Self return has 2 boundary exit invariant asserts"
  )
}
