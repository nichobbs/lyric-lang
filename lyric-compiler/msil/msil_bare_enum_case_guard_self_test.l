//! msil_bare_enum_case_guard_self_test.l - codegen-level regression test for
//! the scope resolution of a bare enum case in the MSIL backend (docs/01 §9.2,
//! #8648).
//!
//! A bare enum case (`Error`, no `Enum.` prefix, no expected enum type) is
//! resolved by scope: the current package's own enum, else an enum of an
//! imported package.  Picking the first-registered one read another enum's
//! ordinal without a word, because registration order differs between a bundle
//! and its restored dependencies (#8648).  A case several enums declare of
//! which none is visible is T0222, reported by the type checker
//! (`typechecker_self_test.l`, `testdata/reject/bare_enum_case_ambiguous_hidden`),
//! so it never reaches this resolver.
//!
//! This test registers two same-case enums straight into a `CodegenCtx` and
//! calls the resolver every bare-case lowering site uses.
//!
//! Run in CI via native `lyric test` (imports `Msil.Codegen`, resolved by
//! linking the already-compiled compiler DLLs as restored deps):
//!
//!   lyric test --target dotnet lyric-compiler/msil/msil_bare_enum_case_guard_self_test.l
@test_module
package Msil.BareEnumCaseGuardSelfTest

import Msil.Codegen
import Msil.Lowering
import Lyric.Lexer
import Lyric.Parser
import Std.Core
import Std.Collections
import Std.Testing

func spanAt(line: in Int, col: in Int): Span {
  val p = Position(offset = line * 100 + col, line = line, column = col)
  Span(startPos = p, endPos = p)
}

func enumDecl(name: in String, caseNames: in List[String]): EnumDecl {
  val cases: List[EnumCase] = newList()
  for c in caseNames {
    cases.add(EnumCase(docComments = newList(), annotations = newList(), name = c, span = spanAt(1, 1)))
  }
  EnumDecl(name = name, cases = cases, span = spanAt(1, 1))
}

// `GuardA.Mood { Calm, Error }` registers before `GuardB.Sev { Error, Warning }`:
// `Error` is 1 in the first and 0 in the second.
func ctxWithTwoErrorEnums(): CodegenCtx {
  val cctx = newCodegenCtx("GuardApp", newList(), newList(), 1, 0)
  registerEnumDeclMsil(cctx, "GuardA", enumDecl("Mood", ["Calm", "Error"]))
  registerEnumDeclMsil(cctx, "GuardB", enumDecl("Sev", ["Error", "Warning"]))
  cctx
}

func funcIn(pkg: in String): FuncCtx {
  makeFuncCtxMsil(pkg, pkg + ".Program", "main", 0, MVoid)
}

test "the current package's own enum wins" {
  val cctx = ctxWithTwoErrorEnums()
  val ord = resolveBareEnumCaseOrdinalByScope(cctx, funcIn("GuardB"), "Error")
  assertEqualInt(unwrapOr(ord, -1), 0, "Sev.Error")
  val other = ctxWithTwoErrorEnums()
  val ordA = resolveBareEnumCaseOrdinalByScope(other, funcIn("GuardA"), "Error")
  assertEqualInt(unwrapOr(ordA, -1), 1, "Mood.Error")
}

test "an imported package's enum is visible, not the first registered" {
  val cctx = ctxWithTwoErrorEnums()
  val imports: List[String] = newList()
  imports.add("GuardB")
  cctx.pkgImports.add("GuardApp", imports)
  val ord = resolveBareEnumCaseOrdinalByScope(cctx, funcIn("GuardApp"), "Error")
  assertEqualInt(unwrapOr(ord, -1), 0, "Sev.Error through the import, though Mood registered first")
}

test "a case only one enum declares is never ambiguous" {
  val cctx = ctxWithTwoErrorEnums()
  val calm = resolveBareEnumCaseOrdinalByScope(cctx, funcIn("GuardApp"), "Calm")
  val warning = resolveBareEnumCaseOrdinalByScope(cctx, funcIn("GuardApp"), "Warning")
  assertEqualInt(unwrapOr(calm, -1), 0, "Mood.Calm")
  assertEqualInt(unwrapOr(warning, -1), 1, "Sev.Warning")
}

test "a package registered twice is one declarer, not an ambiguity" {
  val cctx = newCodegenCtx("GuardApp", newList(), newList(), 1, 0)
  registerEnumDeclMsil(cctx, "GuardA", enumDecl("Mood", ["Calm", "Error"]))
  registerEnumDeclMsil(cctx, "GuardA", enumDecl("Mood", ["Calm", "Error"]))
  val ord = resolveBareEnumCaseOrdinalByScope(cctx, funcIn("GuardApp"), "Error")
  assertEqualInt(unwrapOr(ord, -1), 1, "Mood.Error")
}
